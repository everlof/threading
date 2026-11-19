import Foundation
import os
import XCTest
@testable import Threading

@MainActor
final class CabledIPhonePresenceTests: XCTestCase {
    func testTheUSBSerialIsTheHardwareUDIDWithoutItsHyphen() {
        XCTAssertEqual(Self.cabled.id.usbSerialNumber, "00008140000C208C1108801C")
    }

    func testAPlugIsConfirmedByCoreDeviceAndPublished() async {
        let catalogue = ScriptedCatalogue([[Self.cabled, Self.otherOnWiFi]])
        let presence = Self.presence(catalogue)
        let published = expectation(forNotification: CabledIPhonePresence.didChange, object: presence)

        presence.serialsChanged([Self.cabled.id.usbSerialNumber])
        await presence.confirmationForTesting()

        await fulfillment(of: [published], timeout: 1)
        XCTAssertEqual(presence.devices, [Self.cabled])
        XCTAssertEqual(catalogue.questions, 1)
    }

    func testAPhoneCoreDeviceHasNotSeenYetIsAskedAboutAgain() async {
        let catalogue = ScriptedCatalogue([[], [], [Self.cabled]])
        let presence = Self.presence(catalogue)

        presence.serialsChanged([Self.cabled.id.usbSerialNumber])
        await presence.confirmationForTesting()

        XCTAssertEqual(presence.devices, [Self.cabled])
        XCTAssertEqual(catalogue.questions, 3)
    }

    /// A phone that never trusts this Mac must not keep `devicectl` running for as long as it
    /// stays plugged in.
    func testAnUntrustedPhoneStopsBeingAskedAboutWhenTheScheduleRunsOut() async {
        let catalogue = ScriptedCatalogue([])
        let presence = Self.presence(catalogue, schedule: [.zero, .zero, .zero])

        presence.serialsChanged([Self.cabled.id.usbSerialNumber])
        await presence.confirmationForTesting()

        XCTAssertEqual(presence.devices, [])
        XCTAssertEqual(catalogue.questions, 3)
    }

    func testAnUnplugClearsWithoutAskingCoreDevice() async {
        let catalogue = ScriptedCatalogue([[Self.cabled]])
        let presence = Self.presence(catalogue)
        presence.serialsChanged([Self.cabled.id.usbSerialNumber])
        await presence.confirmationForTesting()

        presence.serialsChanged([])

        XCTAssertEqual(presence.devices, [])
        XCTAssertEqual(catalogue.questions, 1)
    }

    /// CoreDevice may still describe a phone by an older Wi-Fi record for a moment after the plug.
    /// Only a USB record makes it ready, because live video needs the cable.
    func testAWiFiRecordForAPluggedPhoneIsNotCabled() async {
        let overWiFi = Self.device(Self.cabled.id.rawValue, name: "David’s 16 Pro", connection: .localNetwork)
        let catalogue = ScriptedCatalogue([[overWiFi]])
        let presence = Self.presence(catalogue, schedule: [.zero])

        presence.serialsChanged([Self.cabled.id.usbSerialNumber])
        await presence.confirmationForTesting()

        XCTAssertEqual(presence.devices, [])
    }

    func testAPhoneOnACableThatWasNotPluggedInHereIsNotOffered() async {
        let catalogue = ScriptedCatalogue([[Self.cabled]])
        let presence = Self.presence(catalogue, schedule: [.zero])

        presence.serialsChanged(["00008101000F0A1B2C3D401E"])
        await presence.confirmationForTesting()

        XCTAssertEqual(presence.devices, [])
    }

    // MARK: - Fixture

    static let cabled = device("00008140-000C208C1108801C", name: "David’s 16 Pro", connection: .usb)
    static let otherOnWiFi = device("00008110-001A2B3C4D5E601E", name: "Lina’s iPhone", connection: .localNetwork)

    static func device(_ udid: String, name: String, connection: PhysicalDeviceConnection) -> PhysicalDevice {
        PhysicalDevice(
            id: PhysicalDeviceID(udid)!,
            coreDeviceIdentifier: UUID(),
            name: name,
            productType: "iPhone17,1",
            osVersion: "27.2",
            connection: connection,
            developerModeEnabled: true,
            developerServicesAvailable: true
        )
    }

    private static func presence(
        _ catalogue: ScriptedCatalogue,
        schedule: [Duration] = [.zero, .zero, .zero, .zero]
    ) -> CabledIPhonePresence {
        CabledIPhonePresence(watcher: nil, discover: { try catalogue.answer() }, schedule: schedule)
    }
}

/// CoreDevice's answers, one per question, repeating the last once the script runs out.
private final class ScriptedCatalogue: Sendable {
    private let state: OSAllocatedUnfairLock<(answers: [[PhysicalDevice]], asked: Int)>

    init(_ answers: [[PhysicalDevice]]) {
        state = OSAllocatedUnfairLock(initialState: (answers, 0))
    }

    var questions: Int { state.withLock { $0.asked } }

    func answer() throws -> [PhysicalDevice] {
        try state.withLock { state in
            state.asked += 1
            guard let answer = state.answers.isEmpty
                ? nil
                : state.answers[min(state.asked, state.answers.count) - 1]
            else { throw PhysicalDeviceControlError.noAvailableIPhones }
            return answer
        }
    }
}
