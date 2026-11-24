import XCTest
import os
@testable import Threading

/// Which Simulators the owner's paired phones may drive, remembered per exact device.
@MainActor
final class SimulatorPhoneControlGrantsTests: XCTestCase {
    func testAGrantIsPerDeviceRememberedAndAnnounced() throws {
        let suite = "SimulatorPhoneControlGrantsTests.\(UUID().uuidString)"
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let center = NotificationCenter()
        let grants = SimulatorPhoneControlGrants(store: store, notificationCenter: center)
        let device = try XCTUnwrap(SimulatorDeviceID("AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"))
        let other = try XCTUnwrap(SimulatorDeviceID("BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"))
        let announced = OSAllocatedUnfairLock(initialState: [String]())
        let token = center.addObserver(forName: SimulatorPhoneControlGrants.didChange, object: grants, queue: nil) {
            let deviceID = $0.userInfo?[SimulatorPhoneControlGrants.deviceIDKey] as? String ?? ""
            announced.withLock { $0.append(deviceID) }
        }
        defer { center.removeObserver(token) }

        XCTAssertFalse(grants.allowsPhoneControl(of: device))
        grants.setPhoneControl(true, for: device)
        XCTAssertTrue(grants.allowsPhoneControl(of: device))
        XCTAssertFalse(grants.allowsPhoneControl(of: other), "a grant never floats to another device")
        XCTAssertTrue(SimulatorPhoneControlGrants(store: store).allowsPhoneControl(of: device),
                      "a relaunch keeps it")
        grants.setPhoneControl(true, for: device)
        grants.setPhoneControl(false, for: device)
        XCTAssertFalse(grants.allowsPhoneControl(of: device))
        XCTAssertEqual(announced.withLock { $0 }, [device.rawValue, device.rawValue], "only real changes are announced")
    }

    func testTheRememberedGrantsAreBounded() throws {
        let suite = "SimulatorPhoneControlGrantsTests.\(UUID().uuidString)"
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let grants = SimulatorPhoneControlGrants(store: store, notificationCenter: NotificationCenter())
        let devices = (0..<70).map { SimulatorDeviceID(String(format: "AAAAAAAA-AAAA-AAAA-AAAA-%012d", $0))! }
        devices.forEach { grants.setPhoneControl(true, for: $0) }
        XCTAssertFalse(grants.allowsPhoneControl(of: devices[0]), "the oldest grants make room")
        XCTAssertTrue(grants.allowsPhoneControl(of: devices[69]))
    }
}
