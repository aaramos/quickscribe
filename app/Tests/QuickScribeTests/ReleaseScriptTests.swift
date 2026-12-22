import XCTest
@testable import QuickScribe

/// A Developer ID release opens on a stranger's Mac only when every link holds:
/// hardened runtime, Apple's timestamp, Apple's verdict actually read, the ticket
/// stapled to the app before the disk image and the zip are made from it. A link
/// dropped in an edit would show up only on someone else's Mac, after publishing,
/// so the links are pinned here.
final class ReleaseScriptTests: XCTestCase {
    private func script(_ name: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath)           // app/Tests/QuickScribeTests/ReleaseScriptTests.swift
            .deletingLastPathComponent()                    // app/Tests/QuickScribeTests
            .deletingLastPathComponent()                    // app/Tests
            .deletingLastPathComponent()                    // app
        return try String(contentsOf: app.appendingPathComponent(name), encoding: .utf8)
    }

    private func position(of needle: String, in text: String, file: StaticString = #filePath, line: UInt = #line) -> String.Index {
        guard let range = text.range(of: needle) else {
            XCTFail("missing from the script: \(needle)", file: file, line: line)
            return text.endIndex
        }
        return range.lowerBound
    }

    func testADeveloperIDBuildIsHardenedAndTimestamped() throws {
        let text = try script("build_app.sh")
        XCTAssertTrue(text.contains("\"Developer ID Application\"*) HARDENED_RUNTIME=1"),
                      "a Developer ID identity must turn the hardened runtime on by itself")
        XCTAssertTrue(text.contains("SIGN_OPTS=(--options runtime --timestamp)"),
                      "notarising needs the hardened runtime and Apple's timestamp together")
    }

    func testAnOrdinaryBuildStaysAdHocAndUnhardened() throws {
        // Anyone must still be able to build from source with no certificate.
        let text = try script("build_app.sh")
        XCTAssertTrue(text.contains("CODESIGN_IDENTITY=\"${CODESIGN_IDENTITY-}\""))
        XCTAssertTrue(text.contains("SIGN_OPTS=()"))
    }

    func testABuildWithoutACertificateIsNeverTheRealApp() throws {
        let build = try script("build_app.sh")
        XCTAssertTrue(build.contains("\"$CODESIGN_IDENTITY\" == \"-\" ]]; then TEST_APP=\"${TEST_APP:-1}\""))
        XCTAssertTrue(build.contains("BUNDLE_ID=\"local.quickscribe.test\""))
        XCTAssertTrue(try script("Sources/QuickScribe/AppInfo.swift").contains("(\"QuickScribe Test\", \"local.quickscribe.test\")"),
                      "the script and the app must agree on who a test build is")
        XCTAssertTrue(try script("make_release.sh").contains("TEST_APP=0 ./build_app.sh"))
        XCTAssertTrue(try script("rehearse_update.sh").contains("TEST_APP=0 ./build_app.sh"))
        XCTAssertEqual(AppInfo.bundleID, "local.quickscribe.native")
        XCTAssertEqual(AppInfo.rivals, ["local.quickscribe"])
    }

    func testAReleaseNeverFallsBackToAnotherCertificateSilently() throws {
        // With no Developer ID certificate the script stops. Falling back to the
        // self-made one would publish a release that every Developer ID copy refuses.
        let text = try script("make_release.sh")
        XCTAssertTrue(text.contains("FATAL: no Developer ID Application certificate in the keychain."))
        XCTAssertFalse(text.contains(":-QuickScribe Release}"), "the self-made certificate is never a default")
        XCTAssertTrue(text.contains("FATAL: a release cannot be ad-hoc signed"))
    }

    func testAppleSVerdictIsReadNotAssumed() throws {
        let text = try script("make_release.sh")
        XCTAssertTrue(text.contains("notarytool submit \"$1\" --keychain-profile \"$NOTARY_PROFILE\" --wait"))
        XCTAssertTrue(text.contains("[[ \"$out\" == *\"status: Accepted\"* ]] ||"),
                      "notarytool can exit 0 for a refused submission: the status line decides")
    }

    func testTheAppIsStapledBeforeAnythingIsPackedFromIt() throws {
        let text = try script("make_release.sh")
        let stapleApp = position(of: "xcrun stapler staple -q \"$APP\"", in: text)
        let packImage = position(of: "SKIP_BUILD=1 ./make_installer.sh", in: text)
        let signImage = position(of: "codesign --force --timestamp -s \"$CODESIGN_IDENTITY\" \"$DMG\"", in: text)
        let stapleImage = position(of: "xcrun stapler staple -q \"$DMG\"", in: text)
        let zipApp = position(of: "ditto -c -k --sequesterRsrc --keepParent \"$APP\" \"$ZIP\"", in: text)
        XCTAssertLessThan(stapleApp, packImage, "the disk image must hold the stapled app")
        XCTAssertLessThan(packImage, signImage)
        XCTAssertLessThan(signImage, stapleImage)
        XCTAssertLessThan(stapleApp, zipApp, "the in-app installer's zip must hold the stapled app")
    }

    func testGatekeeperIsAskedBeforeTheReleaseIsCalledReady() throws {
        let text = try script("make_release.sh")
        let ready = position(of: "==> ready to publish", in: text)
        XCTAssertLessThan(position(of: "spctl --assess --type execute \"$APP\"", in: text), ready)
        XCTAssertLessThan(position(of: "spctl --assess --type open --context context:primary-signature \"$DMG\"", in: text), ready)
    }

    func testTheInstallerCanPackAnAppItDidNotBuild() throws {
        // make_release.sh staples the app and then asks for the disk image; a
        // rebuild there would throw the stapled app away.
        let text = try script("make_installer.sh")
        XCTAssertTrue(text.contains("if [[ \"${SKIP_BUILD:-0}\" == 1 ]]"))
    }

    func testTheReadMeMatchesTheSignature() throws {
        // "Open Anyway" instructions belong only on an image whose app macOS blocks.
        let text = try script("make_installer.sh")
        let developerID = position(of: "\"Developer ID Application\"*)", in: text)
        let otherwise = position(of: "    *)\n        FIRST_OPEN=", in: text)
        let openAnyway = position(of: "Open Anyway", in: text)
        XCTAssertLessThan(developerID, otherwise)
        XCTAssertLessThan(otherwise, openAnyway, "Open Anyway is told only for a build that is not Developer ID")
        XCTAssertTrue(text.contains("${FIRST_OPEN}") && text.contains("${SIGNATURE_LINE}"))
    }
}
