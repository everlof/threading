import Foundation
import Security
import XCTest
@testable import ThreadingMobile
import ThreadingPeerTransport
import ThreadingRemoteKit

@MainActor
final class MobilePairingRecoveryTests: XCTestCase {
    func testLockedLaunchPreservesSelectionAndRestoresWithoutRelaunch() async throws {
        let host = try makeHost()
        let data = try JSONEncoder().encode([host])
        let store = RemoteHostStore(reader: { .success(data) })
        let suite = "MobilePairingRecoveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let continuity = MobileSessionContinuityStore(defaults: defaults)
        continuity.setActiveHostID(host.id)
        var unlocked = false
        let model = RemoteAppModel(
            continuity: continuity,
            newSessionDefaults: MobileNewSessionDefaultsStore(defaults: defaults),
            themeCache: MobileThemeCacheStore(defaults: defaults),
            dashboardCache: MobileDashboardCacheStore(suiteName: suite),
            hostStore: store,
            protectedDataAvailable: { unlocked }
        )
        XCTAssertTrue(model.needsHostStorageRecovery)
        XCTAssertFalse(store.writesAllowed)
        XCTAssertEqual(continuity.activeHostID, host.id)
        let lockedResult = await model.restorePairedHostsIfNeeded()
        XCTAssertFalse(lockedResult)
        XCTAssertThrowsError(try store.save([]))

        unlocked = true
        let recovered = await model.restorePairedHostsIfNeeded()
        XCTAssertTrue(recovered)
        XCTAssertEqual(model.hosts, [host])
        XCTAssertEqual(model.activeHostID, host.id)
        XCTAssertEqual(continuity.activeHostID, host.id)
        XCTAssertFalse(model.needsHostStorageRecovery)
        XCTAssertNil(model.storageIssue)
        XCTAssertTrue(store.writesAllowed)
    }

    func testTransientKeychainFailureDoesNotPermanentlyDisableWrites() async throws {
        let bytes = try JSONEncoder().encode([makeHost()])
        let source = ReadSequence([.failure(.keychain(errSecInteractionNotAllowed)), .success(bytes)])
        let store = RemoteHostStore(reader: { source.read() })
        guard case .failure = await store.reload() else { return XCTFail("Expected locked Keychain") }
        XCTAssertThrowsError(try store.save([]))
        let result = await store.reload()
        XCTAssertEqual(try result.get().count, 1)
        XCTAssertTrue(store.writesAllowed)
    }

    func testCorruptAndUnavailableStoresNeverAuthorizeReplacement() async throws {
        for response: Result<Data?, RemoteHostStore.StoreError> in [
            .success(Data("future or corrupt credentials".utf8)),
            .failure(.keychain(errSecNotAvailable)),
        ] {
            let store = RemoteHostStore(reader: { response })
            for _ in 0..<2 {
                let result = await store.reload()
                guard case .failure = result else { return XCTFail("Failure became an empty pairing set") }
                XCTAssertFalse(store.writesAllowed)
                XCTAssertThrowsError(try store.save([]))
            }
        }
    }

    func testOnlyVerifiedMissingItemMeansNoPairings() async throws {
        let store = RemoteHostStore(reader: { .success(nil) })
        XCTAssertFalse(store.writesAllowed)
        let result = await store.reload()
        XCTAssertEqual(try result.get(), [])
        XCTAssertTrue(store.writesAllowed)
    }

    func testFailedReadThenOverlappingUnlockRetriesRestoreOnce() async throws {
        let host = try makeHost()
        let bytes = try JSONEncoder().encode([host])
        let source = ReadSequence([.failure(.keychain(errSecInteractionNotAllowed)), .success(bytes)])
        let store = RemoteHostStore(reader: { source.read() })
        let suite = "MobilePairingRecoveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let continuity = MobileSessionContinuityStore(defaults: defaults)
        continuity.setActiveHostID(host.id)
        let model = RemoteAppModel(
            continuity: continuity,
            newSessionDefaults: MobileNewSessionDefaultsStore(defaults: defaults),
            themeCache: MobileThemeCacheStore(defaults: defaults),
            dashboardCache: MobileDashboardCacheStore(suiteName: suite),
            hostStore: store,
            protectedDataAvailable: { true }
        )
        let initialRead = await model.restorePairedHostsIfNeeded()
        XCTAssertFalse(initialRead)
        XCTAssertTrue(model.needsHostStorageRecovery)
        XCTAssertEqual(continuity.activeHostID, host.id)
        async let unlock = model.restorePairedHostsIfNeeded()
        async let foreground = model.restorePairedHostsIfNeeded()
        let results = await (unlock, foreground)
        XCTAssertTrue(results.0)
        XCTAssertTrue(results.1)
        XCTAssertEqual(source.count, 2, "One failed startup read and one shared recovery read")
        XCTAssertEqual(model.hosts, [host])
        let alreadyRecovered = await model.restorePairedHostsIfNeeded()
        XCTAssertTrue(alreadyRecovered)
        XCTAssertEqual(source.count, 2, "Healthy foregrounds must not keep reloading credentials")
    }

    func testRelockDuringRecoveryKeepsWritesClosedAndSelectionIntact() async throws {
        let host = try makeHost()
        let bytes = try JSONEncoder().encode([host])
        let store = RemoteHostStore(reader: { .success(bytes) })
        let suite = "MobilePairingRecoveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let continuity = MobileSessionContinuityStore(defaults: defaults)
        continuity.setActiveHostID(host.id)
        var checks = 0
        var remainUnlocked = false
        let model = RemoteAppModel(
            continuity: continuity,
            newSessionDefaults: MobileNewSessionDefaultsStore(defaults: defaults),
            themeCache: MobileThemeCacheStore(defaults: defaults),
            dashboardCache: MobileDashboardCacheStore(suiteName: suite),
            hostStore: store,
            protectedDataAvailable: { checks += 1; return remainUnlocked || checks == 1 }
        )
        let interrupted = await model.restorePairedHostsIfNeeded()
        XCTAssertFalse(interrupted)
        XCTAssertTrue(model.needsHostStorageRecovery)
        XCTAssertTrue(model.hosts.isEmpty)
        XCTAssertFalse(store.writesAllowed)
        XCTAssertEqual(continuity.activeHostID, host.id)
        remainUnlocked = true
        let restored = await model.restorePairedHostsIfNeeded()
        XCTAssertTrue(restored)
        XCTAssertEqual(model.hosts, [host])
    }

    func testWidgetTapWaitsForPairingRestoration() async throws {
        let host = try makeHost()
        let bytes = try JSONEncoder().encode([host])
        let suite = "MobilePairingRecoveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var unlocked = false
        let model = RemoteAppModel(
            continuity: MobileSessionContinuityStore(defaults: defaults),
            newSessionDefaults: MobileNewSessionDefaultsStore(defaults: defaults),
            themeCache: MobileThemeCacheStore(defaults: defaults),
            dashboardCache: MobileDashboardCacheStore(suiteName: suite),
            hostStore: RemoteHostStore(reader: { .success(bytes) }),
            protectedDataAvailable: { unlocked }
        )
        let url = try XCTUnwrap(URL(string: "threading://usage?host=saved-mac"))
        XCTAssertTrue(model.open(url))
        XCTAssertNil(model.widgetUsageRoute)
        unlocked = true
        let restored = await model.restorePairedHostsIfNeeded()
        XCTAssertTrue(restored)
        XCTAssertEqual(model.widgetUsageRoute?.pairingID, host.id)
    }

    func testNotificationTapSurvivesLockedStartupAndKeepsDeduplication() async throws {
        let host = try makeHost()
        let bytes = try JSONEncoder().encode([host])
        let suite = "MobilePairingRecoveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var unlocked = false
        let model = RemoteAppModel(
            continuity: MobileSessionContinuityStore(defaults: defaults),
            newSessionDefaults: MobileNewSessionDefaultsStore(defaults: defaults),
            themeCache: MobileThemeCacheStore(defaults: defaults),
            dashboardCache: MobileDashboardCacheStore(suiteName: suite),
            hostStore: RemoteHostStore(reader: { .success(bytes) }),
            protectedDataAvailable: { unlocked }
        )
        let event = RemoteNotificationEventDTO(
            id: "locked-tap", kind: .agentMessage, hostID: host.id, sessionID: "session",
            title: "Done", body: "Inspect", destination: .session, createdAt: 123
        )
        XCTAssertTrue(model.openSessionFromNotification(event, origin: .notificationCenter))
        XCTAssertFalse(model.openSessionFromNotification(event, origin: .connectingScene))
        unlocked = true
        let restored = await model.restorePairedHostsIfNeeded()
        XCTAssertTrue(restored)
        XCTAssertEqual(model.activeHostID, host.id)
        XCTAssertFalse(model.openSessionFromNotification(event, origin: .notificationCenter))
    }

    func testAReinstalledPhoneKeepsTheIdItsPairingsAreBoundTo() throws {
        let keychain = FakeDeviceIdentityKeychain()
        let first = try scratchDefaults()
        let (id, settled) = RemoteDeviceIdentity.resolve(keychain: keychain, defaults: first.defaults)
        XCTAssertTrue(settled)
        XCTAssertEqual(keychain.stored, id)

        // Deleting the app deletes its defaults and keeps its Keychain items.
        let reinstalled = try scratchDefaults()
        let (again, _) = RemoteDeviceIdentity.resolve(keychain: keychain, defaults: reinstalled.defaults)
        XCTAssertEqual(again, id)
        XCTAssertEqual(reinstalled.defaults.string(forKey: "remoteDeviceID"), id)
    }

    func testAnIdFromBeforeTheMoveIsCarriedIntoTheKeychain() throws {
        let keychain = FakeDeviceIdentityKeychain()
        let scratch = try scratchDefaults()
        scratch.defaults.set("paired-before-the-move", forKey: "remoteDeviceID")
        let (id, settled) = RemoteDeviceIdentity.resolve(keychain: keychain, defaults: scratch.defaults)
        XCTAssertEqual(id, "paired-before-the-move")
        XCTAssertTrue(settled)
        XCTAssertEqual(keychain.stored, "paired-before-the-move")
    }

    func testALockedKeychainIsNeverWrittenOverAndIsAskedAgain() throws {
        let keychain = FakeDeviceIdentityKeychain(stored: "kept-across-reinstall", available: false)
        let reinstalled = try scratchDefaults()
        let (locked, settled) = RemoteDeviceIdentity.resolve(keychain: keychain, defaults: reinstalled.defaults)
        XCTAssertFalse(settled)
        XCTAssertNotEqual(locked, "kept-across-reinstall")
        XCTAssertEqual(keychain.stored, "kept-across-reinstall")
        XCTAssertEqual(keychain.writes, 0)

        keychain.available = true
        let (unlocked, settledNow) = RemoteDeviceIdentity.resolve(keychain: keychain, defaults: reinstalled.defaults)
        XCTAssertTrue(settledNow)
        XCTAssertEqual(unlocked, "kept-across-reinstall")
        XCTAssertEqual(reinstalled.defaults.string(forKey: "remoteDeviceID"), "kept-across-reinstall")
    }

    func testARefusedKeychainWriteKeepsTheIdForNowAndTriesAgain() throws {
        let keychain = FakeDeviceIdentityKeychain(refusesWrites: true)
        let scratch = try scratchDefaults()
        let (id, settled) = RemoteDeviceIdentity.resolve(keychain: keychain, defaults: scratch.defaults)
        XCTAssertFalse(settled)
        keychain.refusesWrites = false
        let (same, settledNow) = RemoteDeviceIdentity.resolve(keychain: keychain, defaults: scratch.defaults)
        XCTAssertEqual(same, id)
        XCTAssertTrue(settledNow)
        XCTAssertEqual(keychain.stored, id)
    }

    private func scratchDefaults() throws -> (defaults: UserDefaults, suite: String) {
        let suite = "MobilePairingRecoveryTests.identity.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return (defaults, suite)
    }

    private func makeHost() throws -> PairedRemoteHost {
        PairedRemoteHost(
            id: "saved-mac", name: "Saved Mac",
            link: try XCTUnwrap(RemoteConnectionLink(string: "https://saved.invalid:8443/#\(String(repeating: "a", count: 43))")),
            lastConnectedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
    }
}

/// The injected Security result sequence crosses the reload worker; all state is lock-owned.
private final class ReadSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var readCount = 0
    var count: Int { lock.lock(); defer { lock.unlock() }; return readCount }
    private var results: [Result<Data?, RemoteHostStore.StoreError>]
    init(_ results: [Result<Data?, RemoteHostStore.StoreError>]) { self.results = results }
    func read() -> Result<Data?, RemoteHostStore.StoreError> {
        lock.lock()
        defer { lock.unlock() }
        readCount += 1
        return results.count > 1 ? results.removeFirst() : results[0]
    }
}

/// A Keychain that survives a reinstall the way the real one does; lock-owned state.
private final class FakeDeviceIdentityKeychain: RemoteDeviceIdentityKeychain, @unchecked Sendable {
    private let lock = NSLock()
    private var item: String?
    private var isAvailable: Bool
    private var isRefusing: Bool
    private var writeCount = 0

    init(stored: String? = nil, available: Bool = true, refusesWrites: Bool = false) {
        item = stored
        isAvailable = available
        isRefusing = refusesWrites
    }

    var stored: String? { lock.withLock { item } }
    var writes: Int { lock.withLock { writeCount } }
    var available: Bool {
        get { lock.withLock { isAvailable } }
        set { lock.withLock { isAvailable = newValue } }
    }
    var refusesWrites: Bool {
        get { lock.withLock { isRefusing } }
        set { lock.withLock { isRefusing = newValue } }
    }

    func read() -> RemoteDeviceIdentityRead {
        lock.withLock {
            guard isAvailable else { return .unavailable }
            return item.map(RemoteDeviceIdentityRead.found) ?? .missing
        }
    }

    func write(_ id: String) -> Bool {
        lock.withLock {
            writeCount += 1
            guard isAvailable, !isRefusing else { return false }
            item = id
            return true
        }
    }
}

/// The paired Macs and the device id move into the App Group's Keychain group, where the broadcast
/// extension reads them. The move's order and what each failure leaves behind are the point, so
/// most of these run against a Keychain with both groups whose answers the test chooses; the last
/// one runs the move against the simulator's real Keychain.
@MainActor
final class MobileSharedKeychainTests: XCTestCase {
    private let whenUnlocked = kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
    private let afterFirstUnlock = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String

    // MARK: The paired Macs

    func testAPairingOnlyInTheAppsOwnGroupIsCopiedCheckedAndOnlyThenDeleted() async throws {
        let keychain = GroupedKeychain()
        let hosts = [try savedMac()]
        let bytes = try JSONEncoder().encode(hosts)
        keychain.put(bytes, .pairedHosts, in: .own, accessible: whenUnlocked)

        let store = RemoteHostStore(keychain: keychain)
        let restored = try await store.reload().get()
        XCTAssertEqual(restored, hosts)

        XCTAssertEqual(keychain.calls, ["copy shared", "search", "copy own", "add shared", "copy shared", "delete own"])
        XCTAssertEqual(keychain.stored(.pairedHosts, in: .shared), .init(data: bytes, accessible: whenUnlocked))
        XCTAssertNil(keychain.stored(.pairedHosts, in: .own))
        XCTAssertTrue(store.writesAllowed)

        keychain.clearCalls()
        let relaunched = try await RemoteHostStore(keychain: keychain).reload().get()
        XCTAssertEqual(relaunched, hosts)
        XCTAssertEqual(keychain.calls, ["copy shared", "search"], "a later launch reads the shared copy alone")
    }

    func testAFailedCopyKeepsTheOriginalUsesItAndTriesAgainLater() async throws {
        let keychain = GroupedKeychain()
        let hosts = [try savedMac()]
        let bytes = try JSONEncoder().encode(hosts)
        keychain.put(bytes, .pairedHosts, in: .own, accessible: whenUnlocked)
        keychain.fail("add shared", with: errSecInteractionNotAllowed)

        let store = RemoteHostStore(keychain: keychain)
        let restored = try await store.reload().get()
        XCTAssertEqual(restored, hosts)
        XCTAssertTrue(store.writesAllowed, "the original was read and validated")
        XCTAssertNil(keychain.stored(.pairedHosts, in: .shared))
        XCTAssertEqual(keychain.stored(.pairedHosts, in: .own), .init(data: bytes, accessible: whenUnlocked))
        XCTAssertFalse(keychain.calls.contains("delete own"))

        keychain.heal()
        let retried = try await RemoteHostStore(keychain: keychain).reload().get()
        XCTAssertEqual(retried, hosts)
        XCTAssertEqual(keychain.stored(.pairedHosts, in: .shared)?.data, bytes)
        XCTAssertNil(keychain.stored(.pairedHosts, in: .own))
    }

    func testACopyThatDoesNotReadBackTheSameNeverDeletesTheOriginal() async throws {
        let hosts = [try savedMac()]
        let bytes = try JSONEncoder().encode(hosts)

        // The copy is made but cannot be read back: the original stays until a later read sees both.
        let unread = GroupedKeychain()
        unread.put(bytes, .pairedHosts, in: .own, accessible: whenUnlocked)
        unread.script("copy shared", [nil, errSecInteractionNotAllowed])
        let first = try await RemoteHostStore(keychain: unread).reload().get()
        XCTAssertEqual(first, hosts)
        XCTAssertFalse(unread.calls.contains("delete own"))
        XCTAssertEqual(unread.stored(.pairedHosts, in: .own)?.data, bytes)
        let second = try await RemoteHostStore(keychain: unread).reload().get()
        XCTAssertEqual(second, hosts)
        XCTAssertNil(unread.stored(.pairedHosts, in: .own), "the copy held the same bytes, so the move finished")

        // The copy holds other bytes: the original is never deleted, whatever is read next.
        let garbled = GroupedKeychain()
        garbled.put(bytes, .pairedHosts, in: .own, accessible: whenUnlocked)
        garbled.addsStore(Data("not what was copied".utf8))
        let fromOriginal = try await RemoteHostStore(keychain: garbled).reload().get()
        XCTAssertEqual(fromOriginal, hosts)
        let next = RemoteHostStore(keychain: garbled)
        guard case .failure = await next.reload() else { return XCTFail("garbled bytes became pairings") }
        XCTAssertFalse(next.writesAllowed)
        XCTAssertEqual(garbled.stored(.pairedHosts, in: .own)?.data, bytes)
        XCTAssertFalse(garbled.calls.contains("delete own"))
    }

    func testAMoveWhoseDeleteFailedIsFinishedByALaterRead() async throws {
        let keychain = GroupedKeychain()
        let hosts = [try savedMac()]
        let bytes = try JSONEncoder().encode(hosts)
        keychain.put(bytes, .pairedHosts, in: .own, accessible: whenUnlocked)
        keychain.fail("delete own", with: errSecInteractionNotAllowed)

        let restored = try await RemoteHostStore(keychain: keychain).reload().get()
        XCTAssertEqual(restored, hosts)
        XCTAssertEqual(keychain.stored(.pairedHosts, in: .shared)?.data, bytes)
        XCTAssertEqual(keychain.stored(.pairedHosts, in: .own)?.data, bytes)

        keychain.heal()
        let finished = try await RemoteHostStore(keychain: keychain).reload().get()
        XCTAssertEqual(finished, hosts)
        XCTAssertNil(keychain.stored(.pairedHosts, in: .own))
    }

    func testReadsPreferTheSharedGroupAndLeaveADifferentOriginalAlone() async throws {
        let keychain = GroupedKeychain()
        var newer = try savedMac()
        newer.name = "Renamed since the move"
        let older = try JSONEncoder().encode([try savedMac()])
        keychain.put(try JSONEncoder().encode([newer]), .pairedHosts, in: .shared, accessible: whenUnlocked)
        keychain.put(older, .pairedHosts, in: .own, accessible: whenUnlocked)

        let restored = try await RemoteHostStore(keychain: keychain).reload().get()
        XCTAssertEqual(restored, [newer])
        XCTAssertEqual(keychain.stored(.pairedHosts, in: .own)?.data, older)
        XCTAssertFalse(keychain.calls.contains { $0.hasPrefix("add") || $0.hasPrefix("delete") })

        let empty = GroupedKeychain()
        let store = RemoteHostStore(keychain: empty)
        let nothing = try await store.reload().get()
        XCTAssertEqual(nothing, [], "no copy in either group is no pairing")
        XCTAssertTrue(store.writesAllowed)
    }

    func testAnErrorFromEitherGroupIsNeverAnEmptyListAndKeepsWritesClosed() async throws {
        let keychain = GroupedKeychain()
        let hosts = [try savedMac()]
        let bytes = try JSONEncoder().encode(hosts)
        keychain.put(bytes, .pairedHosts, in: .own, accessible: whenUnlocked)
        let store = RemoteHostStore(keychain: keychain)

        for failing in ["copy shared", "search", "copy own"] {
            keychain.heal()
            keychain.clearCalls()
            keychain.fail(failing, with: errSecInteractionNotAllowed)
            guard case .failure(.keychain(errSecInteractionNotAllowed)) = await store.reload() else {
                return XCTFail("\(failing) failing became a pairing list")
            }
            XCTAssertFalse(store.writesAllowed, failing)
            XCTAssertThrowsError(try store.save([]), failing)
            XCTAssertFalse(keychain.calls.contains { !$0.hasPrefix("copy") && $0 != "search" }, failing)
            XCTAssertEqual(keychain.stored(.pairedHosts, in: .own)?.data, bytes, failing)
            XCTAssertNil(keychain.stored(.pairedHosts, in: .shared), failing)
            if failing == "copy shared" {
                XCTAssertEqual(keychain.calls, ["copy shared"], "an unreadable shared group is never answered from the own")
            }
        }

        keychain.heal()
        let recovered = try await store.reload().get()
        XCTAssertEqual(recovered, hosts)
        var renamed = hosts
        renamed[0].name = "Renamed"
        keychain.clearCalls()
        try store.save(renamed)
        XCTAssertEqual(keychain.calls, ["update shared"])
        XCTAssertEqual(try pairings(in: keychain.stored(.pairedHosts, in: .shared)), renamed)
        XCTAssertNil(keychain.stored(.pairedHosts, in: .own))
    }

    func testASaveBeforeTheMoveFinishedGoesToTheSharedGroupOnly() async throws {
        let keychain = GroupedKeychain()
        let original = [try savedMac()]
        let originalBytes = try JSONEncoder().encode(original)
        keychain.put(originalBytes, .pairedHosts, in: .own, accessible: whenUnlocked)
        keychain.fail("add shared", with: errSecInteractionNotAllowed)
        let store = RemoteHostStore(keychain: keychain)
        let restored = try await store.reload().get()
        XCTAssertEqual(restored, original)

        keychain.heal()
        keychain.clearCalls()
        var saved = original
        saved[0].name = "Saved after the read"
        try store.save(saved)
        XCTAssertEqual(keychain.calls, ["update shared", "add shared"])
        XCTAssertEqual(try pairings(in: keychain.stored(.pairedHosts, in: .shared)), saved)
        XCTAssertEqual(keychain.stored(.pairedHosts, in: .shared)?.accessible, whenUnlocked)
        XCTAssertEqual(keychain.stored(.pairedHosts, in: .own)?.data, originalBytes)

        let relaunched = try await RemoteHostStore(keychain: keychain).reload().get()
        XCTAssertEqual(relaunched, saved)
        XCTAssertEqual(keychain.stored(.pairedHosts, in: .own)?.data, originalBytes,
                       "an original older than the save is never read again, and never deleted")
    }

    func testAReloadKeepsWritesClosedUntilItsReadValidates() async throws {
        let read = HeldRead()
        let store = RemoteHostStore(reader: { read.read() })
        _ = await store.reload()
        XCTAssertTrue(store.writesAllowed)

        let started = expectation(description: "the second read began")
        read.hold(onStart: { started.fulfill() })
        let reloading = Task { await store.reload() }
        await fulfillment(of: [started], timeout: 5)
        XCTAssertFalse(store.writesAllowed)
        XCTAssertThrowsError(try store.save([]))
        read.release()
        _ = await reloading.value
        XCTAssertTrue(store.writesAllowed)
    }

    // MARK: The device id

    func testTheDeviceIdMovesUnchanged() throws {
        let keychain = GroupedKeychain()
        let id = Data("paired-before-the-move".utf8)
        keychain.put(id, .deviceIdentity, in: .own, accessible: afterFirstUnlock)
        let defaults = try scratchDefaults()

        let identity = SystemRemoteDeviceIdentityKeychain(keychain: keychain)
        let (resolved, settled) = RemoteDeviceIdentity.resolve(keychain: identity, defaults: defaults)
        XCTAssertEqual(resolved, "paired-before-the-move")
        XCTAssertTrue(settled)
        XCTAssertEqual(keychain.stored(.deviceIdentity, in: .shared), .init(data: id, accessible: afterFirstUnlock))
        XCTAssertNil(keychain.stored(.deviceIdentity, in: .own))
        XCTAssertEqual(defaults.string(forKey: "remoteDeviceID"), "paired-before-the-move")

        let (again, _) = RemoteDeviceIdentity.resolve(keychain: identity, defaults: try scratchDefaults())
        XCTAssertEqual(again, "paired-before-the-move")
    }

    func testAReadErrorInEitherGroupNeverMintsOrWritesADeviceId() throws {
        let keychain = GroupedKeychain()
        let id = Data("kept-across-reinstall".utf8)
        keychain.put(id, .deviceIdentity, in: .own, accessible: afterFirstUnlock)
        let identity = SystemRemoteDeviceIdentityKeychain(keychain: keychain)

        for failing in ["copy shared", "search", "copy own"] {
            keychain.heal()
            keychain.clearCalls()
            keychain.fail(failing, with: errSecInteractionNotAllowed)
            let (_, settled) = RemoteDeviceIdentity.resolve(keychain: identity, defaults: try scratchDefaults())
            XCTAssertFalse(settled, failing)
            XCTAssertEqual(keychain.calls.filter { !$0.hasPrefix("copy") && $0 != "search" }, [], failing)
            XCTAssertEqual(keychain.stored(.deviceIdentity, in: .own)?.data, id, failing)
            XCTAssertNil(keychain.stored(.deviceIdentity, in: .shared), failing)
        }

        keychain.heal()
        let (resolved, settled) = RemoteDeviceIdentity.resolve(keychain: identity, defaults: try scratchDefaults())
        XCTAssertEqual(resolved, "kept-across-reinstall")
        XCTAssertTrue(settled)
    }

    func testAFailedCopyStillAnswersTheDeviceIdItHolds() throws {
        let keychain = GroupedKeychain()
        let id = Data("kept-across-reinstall".utf8)
        keychain.put(id, .deviceIdentity, in: .own, accessible: afterFirstUnlock)
        keychain.fail("add shared", with: errSecInteractionNotAllowed)

        let identity = SystemRemoteDeviceIdentityKeychain(keychain: keychain)
        let (resolved, settled) = RemoteDeviceIdentity.resolve(keychain: identity, defaults: try scratchDefaults())
        XCTAssertEqual(resolved, "kept-across-reinstall")
        XCTAssertTrue(settled)
        XCTAssertEqual(keychain.stored(.deviceIdentity, in: .own)?.data, id)
        XCTAssertNil(keychain.stored(.deviceIdentity, in: .shared))
        XCTAssertFalse(keychain.calls.contains { $0.hasPrefix("update") || $0.hasPrefix("delete") })
    }

    func testANewDeviceIdIsWrittenToTheSharedGroupOnly() throws {
        let keychain = GroupedKeychain()
        let identity = SystemRemoteDeviceIdentityKeychain(keychain: keychain)
        let (id, settled) = RemoteDeviceIdentity.resolve(keychain: identity, defaults: try scratchDefaults())
        XCTAssertTrue(settled)
        XCTAssertEqual(keychain.stored(.deviceIdentity, in: .shared), .init(data: Data(id.utf8), accessible: afterFirstUnlock))
        XCTAssertNil(keychain.stored(.deviceIdentity, in: .own))
    }

    // MARK: What the broadcast extension reads

    func testTheExtensionsPairingReadsTheRecordsTheAppWrites() throws {
        let current = String(repeating: "ab", count: 32)
        let next = String(repeating: "cd", count: 32)
        let scanned = try XCTUnwrap(RemoteHostFingerprint(hex: String(repeating: "ef", count: 32))).pairingCode
        let token = String(repeating: "a", count: 43)
        var owner = PairedRemoteHost(
            id: "owner", hostID: "mac-1", shareID: nil, scope: "all", name: "Studio Mac",
            link: try XCTUnwrap(RemoteConnectionLink(
                baseURL: try XCTUnwrap(URL(string: "https://192.168.1.20:8443/")),
                token: token,
                pinnedFingerprintCode: scanned
            )),
            lastConnectedAt: Date(timeIntervalSince1970: 1_800_000_000),
            endpoints: [
                RemoteHostEndpointDTO(kind: .tailscale, baseURL: try XCTUnwrap(URL(string: "https://studio.tailnet.ts.net/")), isStable: true),
                RemoteHostEndpointDTO(kind: .lan, baseURL: try XCTUnwrap(URL(string: "https://192.168.1.20:8443/")), isStable: true, identity: .pinned),
                RemoteHostEndpointDTO(kind: .lan, baseURL: try XCTUnwrap(URL(string: "https://10.0.0.20:8443/")), isStable: true, identity: .pinned),
                RemoteHostEndpointDTO(kind: .vpn, baseURL: try XCTUnwrap(URL(string: "https://172.16.0.20:8443/")), isStable: true, identity: .pinned),
            ],
            connectionPolicy: .privateOnly,
            activeEndpointKind: .lan
        )
        owner.hostedServiceURL = try XCTUnwrap(URL(string: "https://remote.threading.codes/"))
        owner.hostedCredential = PeerDeviceServiceCredential(
            hostID: "mac-1", deviceID: "this-phone", credential: try PeerControlPlaneBearer("th_device_x"),
            expiresAt: Date(timeIntervalSince1970: 1_800_003_600)
        )
        owner.pinnedFingerprint = current
        owner.nextPinnedFingerprint = next
        owner.identityWasPaired = true
        let guest = PairedRemoteHost(
            id: "mac-2:share:7", hostID: "mac-2", shareID: "share-7", scope: "session", name: "A Friend's Mac",
            link: try XCTUnwrap(RemoteConnectionLink(string: "https://friend.tailnet.ts.net/#\(token)")),
            lastConnectedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let hosts = [owner, guest]

        let pairings = try RemoteSharedPairing.list(from: JSONEncoder().encode(hosts))

        XCTAssertEqual(pairings.map(\.id), hosts.map(\.id))
        for (pairing, host) in zip(pairings, hosts) {
            XCTAssertEqual(pairing.hostID, host.hostID)
            XCTAssertEqual(pairing.name, host.name)
            XCTAssertEqual(pairing.link, host.link)
            XCTAssertEqual(pairing.endpoints, host.endpoints)
            XCTAssertEqual(pairing.isOwnerDevice, host.isOwnerDevice)
            XCTAssertEqual(pairing.pinSet, host.pinSet)
        }
        XCTAssertEqual(pairings[0].pinSet?.next, RemoteHostPin(hex: next))
        XCTAssertEqual(
            pairings[0].lanEndpoints.map(\.baseURL),
            owner.candidates.filter { $0.kind == .lan && !$0.isPortWalk }.map(\.link.baseURL),
            "the LAN doors in the order the app tries them"
        )
        XCTAssertEqual(pairings[0].lanEndpoints.count, 2)
    }

    // MARK: The real Keychain

    /// The fake above stands in for this. It runs the move against the simulator's own Keychain,
    /// where the app's entitlements decide which groups exist.
    func testTheSystemKeychainMovesAnItemIntoTheAppGroup() throws {
        let keychain = SystemMobileKeychain()
        let probe = RemoteSharedKeychainItem(
            service: "codes.threading.mobile.tests.shared-keychain.\(UUID().uuidString)",
            account: "probe"
        )
        func query(_ extra: [String: Any] = [:]) -> [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: probe.service,
                kSecAttrAccount as String: probe.account,
            ].merging(extra) { _, new in new }
        }
        let match = query()
        // Without a group a delete matches every copy, which is what cleaning up wants.
        let service = probe.service
        let account = probe.account
        addTeardownBlock {
            _ = SystemMobileKeychain().delete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ])
        }

        // A host whose entitlements leave out the App Group cannot run this; say so plainly.
        let shared = query([
            kSecAttrAccessGroup as String: RemoteAppGroup.identifier,
            kSecValueData as String: Data(),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ])
        let sharedStatus = keychain.add(shared)
        try XCTSkipIf(sharedStatus == errSecMissingEntitlement, "this test host is not in the App Group's Keychain group")
        XCTAssertEqual(sharedStatus, errSecSuccess)
        XCTAssertEqual(keychain.delete(query([kSecAttrAccessGroup as String: RemoteAppGroup.identifier])), errSecSuccess)

        var original = match
        original[kSecValueData as String] = Data("original".utf8)
        original[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        XCTAssertEqual(keychain.add(original), errSecSuccess, "where every earlier build wrote: no group named")
        let item = MobileSharedKeychainItem(
            item: probe, accessibility: .whenUnlockedThisDeviceOnly, surface: .hostStorage, keychain: keychain
        )

        XCTAssertEqual(item.read(), .found(Data("original".utf8)))

        var everyCopy = match
        everyCopy[kSecReturnAttributes as String] = true
        everyCopy[kSecMatchLimit as String] = kSecMatchLimitAll
        let (status, copies) = keychain.copyMatching(everyCopy)
        XCTAssertEqual(status, errSecSuccess)
        XCTAssertEqual(
            (copies as? [[String: Any]])?.compactMap { $0[kSecAttrAccessGroup as String] as? String },
            [RemoteAppGroup.identifier],
            "one copy, in the App Group's group"
        )
        var unnamed = match
        unnamed[kSecReturnData as String] = true
        XCTAssertEqual(keychain.copyMatching(unnamed).result as? Data, Data("original".utf8),
                       "an earlier build, which names no group, still finds the moved item")

        XCTAssertEqual(item.write(Data("written".utf8)), errSecSuccess)
        XCTAssertEqual(item.read(), .found(Data("written".utf8)))
    }

    // MARK: Helpers

    /// The records a stored copy holds. Compared decoded, since two encodings of one list need not
    /// order their keys alike.
    private func pairings(in stored: GroupedKeychain.Stored?) throws -> [PairedRemoteHost] {
        try JSONDecoder().decode([PairedRemoteHost].self, from: XCTUnwrap(stored?.data))
    }

    private func scratchDefaults() throws -> UserDefaults {
        let suite = "MobileSharedKeychainTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func savedMac() throws -> PairedRemoteHost {
        PairedRemoteHost(
            id: "saved-mac", name: "Saved Mac",
            link: try XCTUnwrap(RemoteConnectionLink(string: "https://saved.invalid:8443/#\(String(repeating: "a", count: 43))")),
            lastConnectedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
    }
}

/// A Keychain holding the two groups the app is in, which answers raw queries the way the real
/// one does: a query naming a group sees that group alone, one naming none sees both, an add
/// naming none lands in the app's own group, and an update or delete naming none changes every
/// copy. Every call is recorded by kind and group ("copy shared", "search", "delete own"), and
/// a test chooses which of them fail. Lock-owned, since the store reads on a worker.
private final class GroupedKeychain: MobileKeychainAccessing, @unchecked Sendable {
    enum Group: CaseIterable {
        case own
        case shared

        var name: String {
            switch self {
            case .own: return "SMQ3E8Y57T.codes.threading.mobile"
            case .shared: return RemoteAppGroup.identifier
            }
        }

        var label: String {
            switch self {
            case .own: return "own"
            case .shared: return "shared"
            }
        }
    }

    struct Stored: Equatable {
        var data: Data
        var accessible: String
    }

    private struct Key: Hashable {
        let group: Group
        let service: String
        let account: String
    }

    private let lock = NSLock()
    private var items: [Key: Stored] = [:]
    private var recorded: [String] = []
    private var failing: [String: OSStatus] = [:]
    private var scripts: [String: [OSStatus?]] = [:]
    private var replacementForAdds: Data?

    var calls: [String] { lock.withLock { recorded } }
    func clearCalls() { lock.withLock { recorded = [] } }

    func put(_ data: Data, _ item: RemoteSharedKeychainItem, in group: Group, accessible: String) {
        lock.withLock {
            items[Key(group: group, service: item.service, account: item.account)] = Stored(data: data, accessible: accessible)
        }
    }

    func stored(_ item: RemoteSharedKeychainItem, in group: Group) -> Stored? {
        lock.withLock { items[Key(group: group, service: item.service, account: item.account)] }
    }

    /// Every call of this kind fails with `status` until `heal`.
    func fail(_ call: String, with status: OSStatus) { lock.withLock { failing[call] = status } }

    /// The next calls of this kind, in order: nil lets one through, a status fails it.
    func script(_ call: String, _ answers: [OSStatus?]) { lock.withLock { scripts[call] = answers } }

    /// What an add stores from now on, in place of the bytes it was given.
    func addsStore(_ data: Data) { lock.withLock { replacementForAdds = data } }

    func heal() {
        lock.withLock {
            failing = [:]
            scripts = [:]
        }
    }

    func copyMatching(_ query: [String: Any]) -> (status: OSStatus, result: AnyObject?) {
        lock.withLock {
            let group = Self.group(named: query)
            if let status = record(group.map { "copy \($0.label)" } ?? "search") { return (status, nil) }
            let matches = matching(query, in: group)
            guard !matches.isEmpty else { return (errSecItemNotFound, nil) }
            let returnsData = query[kSecReturnData as String] as? Bool == true
            let returnsAttributes = query[kSecReturnAttributes as String] as? Bool == true
            let rows: [Any] = matches.map { key, stored in
                guard returnsAttributes else { return stored.data as NSData }
                var row: [String: Any] = [
                    kSecAttrAccessGroup as String: key.group.name,
                    kSecAttrService as String: key.service,
                    kSecAttrAccount as String: key.account,
                    kSecAttrAccessible as String: stored.accessible,
                ]
                if returnsData { row[kSecValueData as String] = stored.data }
                return row as NSDictionary
            }
            if query[kSecMatchLimit as String] as? String == kSecMatchLimitAll as String {
                return (errSecSuccess, rows as NSArray)
            }
            return (errSecSuccess, rows[0] as AnyObject)
        }
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        lock.withLock {
            let group = Self.group(named: attributes) ?? .own
            if let status = record("add \(group.label)") { return status }
            guard let service = attributes[kSecAttrService as String] as? String,
                  let account = attributes[kSecAttrAccount as String] as? String,
                  let data = attributes[kSecValueData as String] as? Data,
                  let accessible = attributes[kSecAttrAccessible as String] as? String else { return errSecParam }
            let key = Key(group: group, service: service, account: account)
            guard items[key] == nil else { return errSecDuplicateItem }
            items[key] = Stored(data: replacementForAdds ?? data, accessible: accessible)
            return errSecSuccess
        }
    }

    func update(_ query: [String: Any], to attributes: [String: Any]) -> OSStatus {
        lock.withLock {
            let group = Self.group(named: query)
            if let status = record("update \(group?.label ?? "every group")") { return status }
            let matches = matching(query, in: group)
            guard !matches.isEmpty else { return errSecItemNotFound }
            for (key, var stored) in matches {
                if let data = attributes[kSecValueData as String] as? Data { stored.data = data }
                if let accessible = attributes[kSecAttrAccessible as String] as? String { stored.accessible = accessible }
                items[key] = stored
            }
            return errSecSuccess
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        lock.withLock {
            let group = Self.group(named: query)
            if let status = record("delete \(group?.label ?? "every group")") { return status }
            let matches = matching(query, in: group)
            guard !matches.isEmpty else { return errSecItemNotFound }
            for (key, _) in matches { items[key] = nil }
            return errSecSuccess
        }
    }

    /// Records the call and answers its failure, if the test chose one. Called under the lock.
    private func record(_ call: String) -> OSStatus? {
        recorded.append(call)
        if var script = scripts[call], !script.isEmpty {
            let answer = script.removeFirst()
            scripts[call] = script
            return answer
        }
        return failing[call]
    }

    /// The copies a query matches, the app's own group first. Called under the lock.
    private func matching(_ query: [String: Any], in group: Group?) -> [(key: Key, stored: Stored)] {
        let service = query[kSecAttrService as String] as? String
        let account = query[kSecAttrAccount as String] as? String
        return Group.allCases.filter { group == nil || $0 == group }.compactMap { candidate in
            guard let service, let account else { return nil }
            let key = Key(group: candidate, service: service, account: account)
            return items[key].map { (key, $0) }
        }
    }

    private static func group(named query: [String: Any]) -> Group? {
        guard let name = query[kSecAttrAccessGroup as String] as? String else { return nil }
        return Group.allCases.first { $0.name == name }
    }
}

/// A reader that answers at once until it is held, and then waits until it is released.
private final class HeldRead: @unchecked Sendable {
    private let lock = NSLock()
    private var gate: DispatchSemaphore?
    private var onStart: (@Sendable () -> Void)?

    func hold(onStart: @escaping @Sendable () -> Void) {
        lock.withLock {
            gate = DispatchSemaphore(value: 0)
            self.onStart = onStart
        }
    }

    func release() {
        lock.withLock { gate }?.signal()
    }

    func read() -> Result<Data?, RemoteHostStore.StoreError> {
        let (gate, onStart) = lock.withLock { (self.gate, self.onStart) }
        onStart?()
        gate?.wait()
        return .success(nil)
    }
}
