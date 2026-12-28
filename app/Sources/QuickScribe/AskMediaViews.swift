import AVKit
import AppKit
import QuickScribeCore
import SwiftUI
import WebKit

// Pictures, video and audio inside an Ask answer.
//
// What is fetched, and when:
// - A picture whose address a tool returned or the person gave is fetched as the answer
//   appears, with no cookies and nothing kept on disk.
// - Video and audio are fetched only after the person presses play.
// - Anything from an address nobody supplied waits for a press too, and says so.

struct MediaBlockView: View {
    let items: [AskMediaItem]
    let availableWidth: CGFloat
    let isSourced: (String) -> Bool

    private var pictures: [AskMediaItem] { items.filter { $0.kind == .image } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if pictures.count == 1, let only = pictures.first {
                RemotePictureView(item: only, sourced: isSourced(only.url), maxWidth: min(availableWidth, 560), maxHeight: 380)
            } else if pictures.count > 1 {
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(pictures) { item in
                            RemotePictureView(item: item, sourced: isSourced(item.url), maxWidth: 300, maxHeight: 200)
                        }
                    }
                    .padding(.bottom, 8)
                }
                .frame(maxWidth: availableWidth, alignment: .leading)
            }
            ForEach(items.filter { $0.kind != .image }) { item in
                switch item.kind {
                case .audio:
                    AudioClipView(item: item, sourced: isSourced(item.url))
                        .frame(maxWidth: min(availableWidth, 520), alignment: .leading)
                default:
                    VideoClipView(item: item, sourced: isSourced(item.url), width: min(availableWidth, 560))
                }
            }
        }
    }
}

// MARK: - Shared pieces

private func openInBrowser(_ address: String) {
    guard let url = URL(string: address), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
    NSWorkspace.shared.open(url)
}

private func copyAddress(_ address: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(address, forType: .string)
}

private struct MediaCaption: View {
    let item: AskMediaItem

    var body: some View {
        HStack(spacing: 5) {
            if !item.title.isEmpty {
                Text(item.title).lineLimit(1)
                Text("·")
            }
            Button(item.host) { openInBrowser(item.url) }
                .buttonStyle(.plain)
                .underline()
                .help("Open \(item.url) in your browser")
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
    }
}

private let unsourcedNote = "Ask did not get this address from a tool or from you, so it may not exist."

private struct MediaMenu: ViewModifier {
    let item: AskMediaItem

    func body(content: Content) -> some View {
        content.contextMenu {
            Button("Open in Browser") { openInBrowser(item.url) }
            Button("Copy Address") { copyAddress(item.url) }
        }
    }
}

// MARK: - Pictures

@MainActor
final class AskPictureLoader: ObservableObject {
    enum Phase: Equatable {
        case idle, loading, failed
        case loaded(NSImage)
    }

    @Published private(set) var phase: Phase = .idle

    static let maxBytes = 25 * 1024 * 1024
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 80
        return cache
    }()
    /// No cookies, no saved logins, nothing written to disk.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        return URLSession(configuration: config)
    }()

    func load(_ address: String) async {
        guard phase == .idle || phase == .failed else { return }
        if let known = Self.cache.object(forKey: address as NSString) {
            phase = .loaded(known)
            return
        }
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            phase = .failed
            return
        }
        phase = .loading
        var request = URLRequest(url: url)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        do {
            let (bytes, response) = try await Self.session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  http.expectedContentLength <= Int64(Self.maxBytes) else {
                phase = .failed
                return
            }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > Self.maxBytes {
                    phase = .failed
                    return
                }
            }
            guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else {
                phase = .failed
                return
            }
            Self.cache.setObject(image, forKey: address as NSString)
            phase = .loaded(image)
        } catch {
            phase = .failed
        }
    }
}

private struct RemotePictureView: View {
    let item: AskMediaItem
    let sourced: Bool
    let maxWidth: CGFloat
    let maxHeight: CGFloat
    @StateObject private var loader = AskPictureLoader()
    @State private var asked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            switch loader.phase {
            case .loaded(let image):
                Button { openInBrowser(item.url) } label: {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: min(maxWidth, image.size.width), maxHeight: min(maxHeight, image.size.height))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)))
                }
                .buttonStyle(.plain)
                .help("Open the picture in your browser")
                .accessibilityLabel(item.title.isEmpty ? "Picture from \(item.host)" : item.title)
            case .loading:
                placeholder { ProgressView().controlSize(.small) }
            case .failed:
                placeholder {
                    Label("This picture did not load.", systemImage: "photo.badge.exclamationmark")
                    Button("Open in Browser") { openInBrowser(item.url) }.controlSize(.small)
                }
            case .idle:
                placeholder {
                    Image(systemName: "photo").font(.system(size: 20)).foregroundStyle(.secondary)
                    if !sourced {
                        Text(unsourcedNote).multilineTextAlignment(.center)
                        Button("Load Picture") {
                            asked = true
                            Task { await loader.load(item.url) }
                        }
                        .controlSize(.small)
                    }
                }
            }
            MediaCaption(item: item)
        }
        .modifier(MediaMenu(item: item))
        .task(id: item.url) {
            if sourced || asked { await loader.load(item.url) }
        }
    }

    private func placeholder<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 7, content: content)
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .padding(12)
            .frame(width: min(maxWidth, 300), height: min(maxHeight, 150))
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)))
    }
}

// MARK: - Video

private struct VideoClipView: View {
    let item: AskMediaItem
    let sourced: Bool
    let width: CGFloat
    @State private var playing = false
    @State private var player: AVPlayer?

    private var height: CGFloat { (width * 9 / 16).rounded() }
    private var siteName: String {
        switch item.kind {
        case .youtube: return "YouTube"
        case .vimeo: return "Vimeo"
        default: return item.host
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Group {
                if playing {
                    if item.kind == .video, let player {
                        VideoPlayer(player: player)
                    } else if let embed = item.embedURL {
                        EmbeddedPlayerView(embedURL: embed)
                    }
                } else {
                    Button(action: start) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.82))
                            VStack(spacing: 8) {
                                Image(systemName: "play.circle.fill").font(.system(size: 44)).foregroundStyle(.white)
                                Text(item.title.isEmpty ? "Video on \(siteName)" : item.title)
                                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.white).lineLimit(2)
                                Text(sourced ? "Plays from \(siteName) when you press play." : unsourcedNote)
                                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
                            }
                            .multilineTextAlignment(.center)
                            .padding(14)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Play \(item.title.isEmpty ? "video" : item.title) from \(siteName)")
                }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 10))

            MediaCaption(item: item)
        }
        .modifier(MediaMenu(item: item))
        .onDisappear { player?.pause() }
    }

    private func start() {
        if item.kind == .video {
            guard let url = URL(string: item.url) else { return }
            let made = AVPlayer(url: url)
            player = made
            made.play()
        }
        playing = true
    }
}

/// A site's own player (YouTube, Vimeo) in a web view that keeps nothing between uses.
private struct EmbeddedPlayerView: NSViewRepresentable {
    let embedURL: URL

    /// The page the player sits in. YouTube refuses to play without a page address to report.
    static let pageOrigin = URL(string: "https://quickscribe.invalid/")!
    static let playerHosts: Set<String> = [
        "www.youtube-nocookie.com", "www.youtube.com", "youtube.com", "player.vimeo.com", "vimeo.com",
    ]

    static func page(for embedURL: URL) -> String {
        let address = embedURL.absoluteString.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
        return """
        <!doctype html><html><head><meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}iframe{border:0;width:100%;height:100%}</style></head>
        <body><iframe src="\(address)" referrerpolicy="strict-origin-when-cross-origin"
        allow="autoplay; encrypted-media; picture-in-picture; fullscreen" allowfullscreen></iframe></body></html>
        """
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.loadHTMLString(Self.page(for: embedURL), baseURL: Self.pageOrigin)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.loadHTMLString("", baseURL: nil)   // stops the sound when the answer goes away
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            let isMainFrame = action.targetFrame?.isMainFrame ?? true
            if isMainFrame {
                // Only our own page lives in the main frame; a click on a link leaves the app.
                if url.absoluteString == "about:blank" || url.host == EmbeddedPlayerView.pageOrigin.host { return .allow }
                if action.navigationType == .linkActivated, url.scheme == "https" || url.scheme == "http" {
                    NSWorkspace.shared.open(url)
                }
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url, url.scheme == "https" || url.scheme == "http" { NSWorkspace.shared.open(url) }
            return nil
        }
    }
}

// MARK: - Audio

@MainActor
final class AskAudioPlayer: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var failed = false
    @Published var position: Double = 0
    @Published private(set) var duration: Double = 0

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var statusObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?

    var hasStarted: Bool { player != nil }

    func toggle(address: String) {
        if let player {
            if isPlaying { player.pause() } else { player.play() }
            isPlaying.toggle()
            return
        }
        guard let url = URL(string: address) else {
            failed = true
            return
        }
        let item = AVPlayerItem(url: url)
        let made = AVPlayer(playerItem: item)
        player = made
        timeObserver = made.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                self.position = time.seconds.isFinite ? time.seconds : 0
                let total = made.currentItem?.duration.seconds ?? 0
                self.duration = total.isFinite ? total : 0   // a live stream has no length
            }
        }
        statusObserver = item.observe(\.status) { [weak self] item, _ in
            let broke = item.status == .failed
            Task { @MainActor in
                guard let self, broke else { return }
                self.failed = true
                self.isPlaying = false
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.isPlaying = false
                self?.player?.seek(to: .zero)
            }
        }
        made.play()
        isPlaying = true
    }

    func seek(to seconds: Double) {
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
    }

    func stop() {
        player?.pause()
        isPlaying = false
    }

    deinit {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }
}

private struct AudioClipView: View {
    let item: AskMediaItem
    let sourced: Bool
    @StateObject private var audio = AskAudioPlayer()

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Button { audio.toggle(address: item.url) } label: {
                    Image(systemName: audio.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 30))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(audio.isPlaying ? "Pause" : "Play \(item.title.isEmpty ? "audio" : item.title)")

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title.isEmpty ? "Audio from \(item.host)" : item.title)
                        .font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if audio.failed {
                        Text("This audio did not play.").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    } else if !audio.hasStarted {
                        Text(sourced ? "Streams from \(item.host) when you press play." : unsourcedNote)
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    } else if audio.duration > 0 {
                        HStack(spacing: 8) {
                            Slider(value: Binding(get: { min(audio.position, audio.duration) }, set: { audio.seek(to: $0) }),
                                   in: 0...audio.duration)
                                .controlSize(.small)
                            Text("\(Self.clock(audio.position)) / \(Self.clock(audio.duration))")
                                .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                        }
                    } else {
                        Text(audio.isPlaying ? "Playing · \(Self.clock(audio.position))" : "Paused · \(Self.clock(audio.position))")
                            .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.1)))

            MediaCaption(item: item)
        }
        .modifier(MediaMenu(item: item))
        .onDisappear { audio.stop() }
    }

    static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds.isFinite ? seconds : 0))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}
