import Foundation
import XCTest

/// The iPhone app carries its broadcast upload extension, declared the way ReplayKit's picker and
/// App Store Connect read it. None of this fails a build when it is wrong: the picker simply does
/// not list the extension, or an upload is refused after processing.
final class MobileBroadcastExtensionTests: XCTestCase {
    func testTheBuiltAppEmbedsTheBroadcastExtension() throws {
        let broadcast = try broadcastExtension()
        XCTAssertEqual(broadcast.bundleIdentifier, "codes.threading.mobile.broadcast")
        let declaration = try XCTUnwrap(broadcast.infoDictionary?["NSExtension"] as? [String: Any])
        XCTAssertEqual(declaration["NSExtensionPointIdentifier"] as? String, "com.apple.broadcast-services-upload")
        XCTAssertEqual(declaration["NSExtensionPrincipalClass"] as? String, "ThreadingBroadcast.SampleHandler")
        XCTAssertEqual(declaration["RPBroadcastProcessMode"] as? String, "RPBroadcastProcessModeSampleBuffer")
    }

    /// The system picker lists an extension by its display name.
    func testThePickerCallsItThreading() throws {
        XCTAssertEqual(try broadcastExtension().object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, "Threading")
    }

    /// App Store Connect refuses an extension whose version is not its app's.
    func testItsVersionIsTheApps() throws {
        let broadcast = try broadcastExtension()
        for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
            let app = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: key) as? String)
            XCTAssertEqual(broadcast.object(forInfoDictionaryKey: key) as? String, app, key)
        }
    }

    func testItAsksForTheLocalNetworkInTheAppsWordsAndSpeaksSwedish() throws {
        let broadcast = try broadcastExtension()
        let app = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String)
        XCTAssertEqual(broadcast.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String, app)
        XCTAssertNotNil(broadcast.url(forResource: "Localizable", withExtension: "strings", subdirectory: "sv.lproj"))
    }

    /// ITMS-91053: the extension is a binary of its own, so it declares the one required-reason API
    /// it calls, the App Group's defaults, and nothing it does not.
    func testItDeclaresTheOneRequiredReasonAPIItCalls() throws {
        let url = try XCTUnwrap(try broadcastExtension().url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let manifest = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
        )
        XCTAssertEqual(manifest["NSPrivacyTracking"] as? Bool, false)
        XCTAssertEqual((manifest["NSPrivacyCollectedDataTypes"] as? [Any])?.count, 0)
        let accessed = try XCTUnwrap(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        XCTAssertEqual(accessed.count, 1)
        XCTAssertEqual(accessed.first?["NSPrivacyAccessedAPIType"] as? String, "NSPrivacyAccessedAPICategoryUserDefaults")
        XCTAssertEqual(accessed.first?["NSPrivacyAccessedAPITypeReasons"] as? [String], ["1C8F.1"])
    }

    // MARK: - Private Methods

    private func broadcastExtension() throws -> Bundle {
        let plugins = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        return try XCTUnwrap(Bundle(url: plugins.appendingPathComponent("ThreadingBroadcast.appex")))
    }
}
