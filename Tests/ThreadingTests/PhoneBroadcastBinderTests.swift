import os
@testable import Threading
import ThreadingRemoteKit
import XCTest

/// Which iPhone a broadcast comes from, decided once per broadcast from CoreDevice's catalogue and
/// the phone the sending device broadcast from before, which its pairing record keeps. The rule
/// itself is `PhoneBroadcastBindingTests`'; these hold the binder to asking, remembering and
/// showing.
@MainActor
final class PhoneBroadcastBinderTests: XCTestCase {
    private let chat = SessionID()
    private let phone = PhoneBroadcastBinderTests.iPhone("00008140-000C208C1108801C", productType: "iPhone17,1", osVersion: "27.0")
    private let twin = PhoneBroadcastBinderTests.iPhone("00008140-000A1B2C3D4E5F60", productType: "iPhone17,1", osVersion: "27.0")
    private let older = PhoneBroadcastBinderTests.iPhone("00008110-000E1D2C3B4A5968", productType: "iPhone16,2", osVersion: "27.0")
    private let hello = RemoteBroadcastHello(machine: "iPhone17,1", osVersion: "27.0", orientation: .up)

    // MARK: Binding

    func testAPhoneNothingElseCouldBeIsBoundRememberedAndShownInItsChat() async {
        let memory = FakePhoneMemory()
        let shown = ShownBroadcasts()
        let binder = makeBinder(memory: memory, catalogue: [phone, older], shown: shown)

        let result = await binder.bind(hello, ownerDevice: "phone-a", sessionID: chat)

        XCTAssertEqual(try? result.get(), phone)
        XCTAssertEqual(memory.remembered, ["phone-a": phone.id], "kept on the pairing record of the device that sent it")
        XCTAssertEqual(shown.all, [ShownBroadcasts.Shown(phone: phone.id, chat: chat, onMainThread: true)],
                       "the chat's iPhone tab is shown the phone once, on the main actor")
    }

    func testTheRememberedPhoneKeepsTheBindingAfterAnIOSUpdate() async {
        let memory = FakePhoneMemory(remembered: ["phone-a": phone.id])
        let shown = ShownBroadcasts()
        // CoreDevice still says the old version, and another phone has the new one: the record decides.
        let updated = Self.iPhone(phone.id.rawValue, productType: "iPhone17,1", osVersion: "26.4")
        let binder = makeBinder(memory: memory, catalogue: [twin, updated], shown: shown)

        let result = await binder.bind(hello, ownerDevice: "phone-a", sessionID: chat)

        XCTAssertEqual(try? result.get(), updated)
        XCTAssertEqual(memory.saves, 0, "a phone that did not change is not written again")
        XCTAssertEqual(shown.all.map(\.phone), [phone.id])
    }

    func testAMacThatCannotAskCoreDeviceKnowsNoPhone() async {
        for failure in [PhysicalDeviceControlError.noAvailableIPhones, .timedOut(operation: "discovery")] {
            let memory = FakePhoneMemory()
            let shown = ShownBroadcasts()
            let binder = PhoneBroadcastBinder(
                phones: memory,
                discover: { throw failure },
                isChatVisible: { _ in true },
                show: { shown.record($0, $1) }
            )

            let result = await binder.bind(hello, ownerDevice: "phone-a", sessionID: chat)

            XCTAssertEqual(result.failure, .phoneUnknown, "\(failure)")
            XCTAssertEqual(memory.remembered, [:])
            XCTAssertEqual(shown.all, [])
        }
    }

    func testTwoPhonesThatLookAlikeAreRefusedAsAmbiguous() async {
        let memory = FakePhoneMemory()
        let shown = ShownBroadcasts()
        let binder = makeBinder(memory: memory, catalogue: [phone, twin], shown: shown)

        let result = await binder.bind(hello, ownerDevice: "phone-a", sessionID: chat)

        XCTAssertEqual(result.failure, .phoneAmbiguous)
        XCTAssertEqual(memory.remembered, [:])
        XCTAssertEqual(shown.all, [])
    }

    func testAChatTheDoorNoLongerShowsTakesNoBroadcast() async {
        let memory = FakePhoneMemory()
        let shown = ShownBroadcasts()
        let binder = makeBinder(memory: memory, catalogue: [phone], shown: shown, visible: false)

        let result = await binder.bind(hello, ownerDevice: "phone-a", sessionID: chat)

        XCTAssertEqual(result.failure, .chatNotFound)
        XCTAssertEqual(memory.remembered, [:])
        XCTAssertEqual(shown.all, [])
    }

    func testABroadcastThatEndedWhileCoreDeviceAnsweredRemembersAndShowsNothing() async {
        let memory = FakePhoneMemory()
        let shown = ShownBroadcasts()
        let asked = expectation(description: "CoreDevice was asked")
        let answer = AsyncStream<Void>.makeStream()
        let binder = PhoneBroadcastBinder(
            phones: memory,
            discover: { [phone] in
                asked.fulfill()
                for await _ in answer.stream { break }
                return [phone]
            },
            isChatVisible: { _ in true },
            show: { shown.record($0, $1) }
        )
        let binding = Task { [hello, chat] in await binder.bind(hello, ownerDevice: "phone-a", sessionID: chat) }
        await fulfillment(of: [asked], timeout: 5)

        binding.cancel()
        answer.continuation.yield()
        _ = await binding.value

        XCTAssertEqual(memory.remembered, [:])
        XCTAssertEqual(shown.all, [])
    }

    // MARK: The pairing record

    func testThePairingRecordKeepsThePhoneThroughPairingAgain() throws {
        let store = InMemoryRemoteOwnerDeviceStore()
        let registry = RemoteOwnerDeviceRegistry(store: store)
        let token = String(repeating: "a", count: 43)
        let record = try XCTUnwrap(registry.pair(deviceID: "phone-a", displayName: "Phone", token: token))
        XCTAssertNil(registry.broadcastPhone(ofDevice: "phone-a"))

        XCTAssertTrue(registry.rememberBroadcastPhone(phone.id, ofDevice: "phone-a"))
        XCTAssertEqual(registry.broadcastPhone(ofDevice: "phone-a"), phone.id)
        XCTAssertEqual(store.devices.first?.broadcastPhoneID, phone.id.rawValue, "written before it is believed")
        XCTAssertFalse(registry.rememberBroadcastPhone(phone.id, ofDevice: "phone-b"), "no record, nothing kept")

        let again = try XCTUnwrap(registry.pair(deviceID: "phone-a", displayName: "Phone", token: String(repeating: "b", count: 43)))
        XCTAssertEqual(again.id, record.id)
        XCTAssertEqual(registry.broadcastPhone(ofDevice: "phone-a"), phone.id, "pairing again is the same device")
        XCTAssertTrue(again.authorization.canBroadcastScreen)
    }

    func testARememberedValueThatIsNotAUDIDIsNone() {
        let stored = RemoteOwnerDeviceRecord(
            id: "owner-1", token: String(repeating: "a", count: 43), deviceID: "phone-a", displayName: "Phone",
            pairedAt: Date(timeIntervalSince1970: 1_700_000_000), lastSeenAt: nil, broadcastPhoneID: "../not a udid"
        )
        let registry = RemoteOwnerDeviceRegistry(store: InMemoryRemoteOwnerDeviceStore(devices: [stored]))
        XCTAssertNil(registry.persistenceError, "it never fails the record")
        XCTAssertNil(registry.broadcastPhone(ofDevice: "phone-a"))
    }

    // MARK: Who may broadcast

    func testOnlyAPairedPhonesOwnCredentialMayBroadcast() {
        let paired = RemoteOwnerDeviceRecord(
            id: "owner-1", token: String(repeating: "a", count: 43), deviceID: "phone-a", displayName: "Phone",
            pairedAt: Date(timeIntervalSince1970: 1_700_000_000), lastSeenAt: nil
        ).authorization
        XCTAssertTrue(paired.canBroadcastScreen)
        let browser = RemoteAuthorization(
            shareID: "owner-browser-1", capability: .interact, scope: .allSessions, principal: .ownerDevice,
            boundDeviceID: "browser-1"
        )
        XCTAssertTrue(browser.canViewSimulators, "an owner browser watches")
        XCTAssertFalse(browser.canBroadcastScreen, "but it is not a phone")
        XCTAssertFalse(RemoteAuthorization(shareID: "guest", capability: .interact, scope: .session(chat)).canBroadcastScreen)
        XCTAssertFalse(RemoteAuthorization(
            shareID: "unbound", capability: .interact, scope: .allSessions, isPairedDevice: true
        ).canBroadcastScreen, "a credential bound to no device names no phone")
    }

    // MARK: Helpers

    private func makeBinder(
        memory: FakePhoneMemory,
        catalogue: [PhysicalDevice],
        shown: ShownBroadcasts,
        visible: Bool = true
    ) -> PhoneBroadcastBinder {
        PhoneBroadcastBinder(
            phones: memory,
            discover: { catalogue },
            isChatVisible: { _ in visible },
            show: { shown.record($0, $1) }
        )
    }

    private static func iPhone(_ udid: String, productType: String, osVersion: String) -> PhysicalDevice {
        PhysicalDevice(
            id: PhysicalDeviceID(udid)!, coreDeviceIdentifier: UUID(), name: "iPhone", productType: productType,
            osVersion: osVersion, connection: .localNetwork, developerModeEnabled: true,
            developerServicesAvailable: true
        )
    }
}

// MARK: - Fakes

@MainActor
private final class FakePhoneMemory: PhoneBroadcastPhoneMemory {
    private(set) var remembered: [String: PhysicalDeviceID]
    private(set) var saves = 0

    init(remembered: [String: PhysicalDeviceID] = [:]) {
        self.remembered = remembered
    }

    func broadcastPhone(ofDevice deviceID: String) -> PhysicalDeviceID? {
        remembered[deviceID]
    }

    func rememberBroadcastPhone(_ phone: PhysicalDeviceID, ofDevice deviceID: String) -> Bool {
        saves += 1
        remembered[deviceID] = phone
        return true
    }
}

/// Every broadcast the window was asked to show, and whether it was asked on the main thread.
private final class ShownBroadcasts: Sendable {
    struct Shown: Equatable, Sendable {
        let phone: PhysicalDeviceID
        let chat: SessionID
        let onMainThread: Bool
    }

    private let shown = OSAllocatedUnfairLock<[Shown]>(initialState: [])

    var all: [Shown] { shown.withLock { $0 } }

    func record(_ phone: PhysicalDeviceID, _ chat: SessionID) {
        shown.withLock { $0.append(Shown(phone: phone, chat: chat, onMainThread: Thread.isMainThread)) }
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let failure) = self { return failure }
        return nil
    }
}
