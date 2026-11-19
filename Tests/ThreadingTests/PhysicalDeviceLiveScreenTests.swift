import XCTest
@testable import Threading

/// The identity rule for live video: a capture device is bound to the selected phone only when
/// nothing else could be the one streaming. Every doubt falls back to screenshots.
final class PhysicalDeviceLiveScreenTests: XCTestCase {
    private func phone(_ udid: String, name: String = "David’s 16 Pro",
                       connection: PhysicalDeviceConnection = .usb) -> PhysicalDevice {
        PhysicalDevice(
            id: PhysicalDeviceID(udid)!, coreDeviceIdentifier: UUID(), name: name,
            productType: "iPhone17,1", osVersion: "26.6.2", connection: connection,
            developerModeEnabled: true, developerServicesAvailable: true
        )
    }

    private let capture = PhysicalDeviceScreenCaptureCandidate(
        uniqueID: "F07A0FBA-2E37-4AAB-8A48-2714C6CFC9A4", name: "David’s 16 Pro"
    )

    private func resolve(_ selected: PhysicalDevice, _ catalogue: [PhysicalDevice],
                         _ candidates: [PhysicalDeviceScreenCaptureCandidate]) -> Result<String, PhysicalDeviceLiveScreenRefusal> {
        PhysicalDeviceLiveScreenBinding.resolve(selected: selected, catalogue: catalogue, candidates: candidates)
    }

    func testTheOneCabledPhoneBindsToTheOneCaptureDevice() {
        let selected = phone("00008140-000C208C1108801C")
        let wireless = phone("00008120-001C0C2C02EB401E", name: "Linas iPhone", connection: .localNetwork)
        XCTAssertEqual(resolve(selected, [selected, wireless], [capture]), .success(capture.uniqueID))
    }

    func testWiFiNeverOpensLiveVideo() {
        let selected = phone("00008140-000C208C1108801C", connection: .localNetwork)
        XCTAssertEqual(resolve(selected, [selected], [capture]), .failure(.notUSB))
    }

    func testNoCaptureDeviceMeansTheCabledPhoneIsLockedOrUntrusted() {
        let selected = phone("00008140-000C208C1108801C")
        XCTAssertEqual(resolve(selected, [selected], []), .failure(.noCaptureDevice))
    }

    func testTwoCabledPhonesAreAmbiguousEvenWithOneCaptureDevice() {
        let selected = phone("00008140-000C208C1108801C")
        let other = phone("00008120-001C0C2C02EB401E", name: "Linas iPhone")
        XCTAssertEqual(resolve(selected, [selected, other], [capture]), .failure(.ambiguous))
    }

    func testTwoCaptureDevicesAreAmbiguous() {
        let selected = phone("00008140-000C208C1108801C")
        let ipad = PhysicalDeviceScreenCaptureCandidate(uniqueID: "8E1D7A52-0000-4000-8000-000000000001", name: "iPad")
        XCTAssertEqual(resolve(selected, [selected], [capture, ipad]), .failure(.ambiguous))
    }

    func testADifferentlyNamedCaptureDeviceRefusesRatherThanStreamingAnotherDevice() {
        // A locked phone lists no capture device while an iPad charging beside it does.
        let selected = phone("00008140-000C208C1108801C")
        let ipad = PhysicalDeviceScreenCaptureCandidate(uniqueID: "8E1D7A52-0000-4000-8000-000000000001", name: "iPad")
        XCTAssertEqual(resolve(selected, [selected], [ipad]), .failure(.ambiguous))
    }

    func testASelectedPhoneMissingFromTheCatalogueIsAmbiguous() {
        let selected = phone("00008140-000C208C1108801C")
        let other = phone("00008120-001C0C2C02EB401E", name: "David’s 16 Pro")
        XCTAssertEqual(resolve(selected, [other], [capture]), .failure(.ambiguous))
    }

    func testOnlyRefusalsTheConnectionDoesNotExplainCarryAReason() {
        XCTAssertNil(PhysicalDeviceLiveScreenRefusal.unsupported.summary)
        XCTAssertNil(PhysicalDeviceLiveScreenRefusal.notUSB.summary)
        for refusal in [PhysicalDeviceLiveScreenRefusal.cameraAccessDenied, .noCaptureDevice, .ambiguous, .ended] {
            XCTAssertNotNil(refusal.summary)
        }
    }

    func testAHostedTestNeverOpensTheRealCaptureRoute() async {
        guard case .unavailable(.unsupported) = await PhysicalDeviceScreenCapture.open(
            phone("00008140-000C208C1108801C"), among: []
        ) else { return XCTFail("A hosted test reached CoreMediaIO") }
    }
}
