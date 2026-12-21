import CoreLocation
import Foundation
import QuickScribeCore

protocol AskContextProviding: Sendable {
    func resolveLocation(customOverride: String) async -> AskLocationInfo?
    func cachedLocation() -> AskLocationInfo?
    @MainActor func requestMacLocationPermission()
    @MainActor var macLocationStatusSummary: String { get }
}

/// Deterministic offline provider for tests.
struct StaticAskContextProvider: AskContextProviding {
    let location: AskLocationInfo?
    let statusSummary: String

    init(location: AskLocationInfo?, statusSummary: String = "Test location") {
        self.location = location
        self.statusSummary = statusSummary
    }

    func resolveLocation(customOverride: String) async -> AskLocationInfo? {
        let trimmed = customOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return AskLocationInfo(city: trimmed, source: "Custom location")
        }
        return location
    }

    func cachedLocation() -> AskLocationInfo? { location }
    @MainActor func requestMacLocationPermission() {}
    @MainActor var macLocationStatusSummary: String { statusSummary }
}

/// Live location resolver:
/// 1) User override in Ask Settings
/// 2) 30-minute in-memory cache
/// 3) macOS Location Services (only if already authorized)
/// 4) Silent HTTPS IP geolocation fallback (`ipwho.is`)
final class LiveAskContextProvider: NSObject, AskContextProviding, CLLocationManagerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var cached: AskLocationInfo?
    private var cachedAt: Date?
    private let cacheTTL: TimeInterval = 30 * 60
    private var manager: CLLocationManager?
    private var pendingFix: CheckedContinuation<CLLocation?, Never>?

    func cachedLocation() -> AskLocationInfo? {
        lock.lock(); defer { lock.unlock() }
        return cached
    }

    func resolveLocation(customOverride: String) async -> AskLocationInfo? {
        let trimmed = customOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return AskLocationInfo(city: trimmed, source: "Custom location")
        }

        if let existing = freshCache() {
            return existing
        }

        if await isMacLocationAuthorized() {
            if let coord = await requestOneShotCoordinate(timeout: 2.0) {
                let info = await buildLocationFromCoordinate(coord)
                storeCache(info)
                return info
            }
        }

        if let ipInfo = await fetchIPLocation(timeout: 1.8) {
            storeCache(ipInfo)
            return ipInfo
        }

        return cachedLocation()
    }

    @MainActor
    func requestMacLocationPermission() {
        if manager == nil {
            let m = CLLocationManager()
            m.delegate = self
            manager = m
        }
        manager?.requestWhenInUseAuthorization()
    }

    @MainActor
    var macLocationStatusSummary: String {
        let status = CLLocationManager().authorizationStatus
        switch status {
        case .authorizedAlways, .authorized:
            return "Mac Location Services allowed"
        case .denied, .restricted:
            return "Mac Location Services off (using approximate location)"
        case .notDetermined:
            return "Using approximate location (allow Mac Location for exact coordinates)"
        @unknown default:
            return "Using approximate location"
        }
    }

    // MARK: - CLLocationManagerDelegate

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        finishPendingFix(locations.last)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finishPendingFix(nil)
    }

    private func finishPendingFix(_ location: CLLocation?) {
        lock.lock()
        let cont = pendingFix
        pendingFix = nil
        lock.unlock()
        cont?.resume(returning: location)
    }

    // MARK: - Helpers

    private func freshCache() -> AskLocationInfo? {
        lock.lock(); defer { lock.unlock() }
        guard let cached, let cachedAt, Date().timeIntervalSince(cachedAt) < cacheTTL else {
            return nil
        }
        return cached
    }

    private func storeCache(_ info: AskLocationInfo) {
        lock.lock()
        cached = info
        cachedAt = Date()
        lock.unlock()
    }

    @MainActor
    private func isMacLocationAuthorized() -> Bool {
        let status = CLLocationManager().authorizationStatus
        return status == .authorizedAlways || status == .authorized
    }

    private func requestOneShotCoordinate(timeout: TimeInterval) async -> CLLocation? {
        await withCheckedContinuation { continuation in
            Task { @MainActor in
                if self.manager == nil {
                    let m = CLLocationManager()
                    m.delegate = self
                    m.desiredAccuracy = kCLLocationAccuracyKilometer
                    self.manager = m
                }
                self.lock.lock()
                self.pendingFix = continuation
                self.lock.unlock()
                self.manager?.requestLocation()

                Task.detached { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    self?.finishPendingFix(nil)
                }
            }
        }
    }

    private func buildLocationFromCoordinate(_ coord: CLLocation) async -> AskLocationInfo {
        let geocoder = CLGeocoder()
        if let placemark = try? await geocoder.reverseGeocodeLocation(coord).first {
            return AskLocationInfo(
                city: placemark.locality ?? placemark.subAdministrativeArea ?? "",
                region: placemark.administrativeArea ?? "",
                country: placemark.country ?? "",
                latitude: coord.coordinate.latitude,
                longitude: coord.coordinate.longitude,
                timezoneID: placemark.timeZone?.identifier ?? TimeZone.current.identifier,
                source: "Mac Location Services"
            )
        }
        if let ip = await fetchIPLocation(timeout: 1.5) {
            return AskLocationInfo(
                city: ip.city,
                region: ip.region,
                country: ip.country,
                latitude: coord.coordinate.latitude,
                longitude: coord.coordinate.longitude,
                timezoneID: TimeZone.current.identifier,
                source: "Mac Location Services"
            )
        }
        return AskLocationInfo(
            city: "",
            region: "",
            country: "",
            latitude: coord.coordinate.latitude,
            longitude: coord.coordinate.longitude,
            timezoneID: TimeZone.current.identifier,
            source: "Mac Location Services"
        )
    }

    private func fetchIPLocation(timeout: TimeInterval) async -> AskLocationInfo? {
        guard let url = URL(string: "https://ipwho.is/?fields=success,city,region,country,latitude,longitude,timezone") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["success"] as? Bool) == true else {
            return nil
        }
        let tzDict = json["timezone"] as? [String: Any]
        return AskLocationInfo(
            city: (json["city"] as? String) ?? "",
            region: (json["region"] as? String) ?? "",
            country: (json["country"] as? String) ?? "",
            latitude: json["latitude"] as? Double,
            longitude: json["longitude"] as? Double,
            timezoneID: (tzDict?["id"] as? String) ?? TimeZone.current.identifier,
            source: "Approximate location (IP)"
        )
    }
}
