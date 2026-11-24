import CryptoKit
import Foundation
import Security
import XCTest
import ThreadingRemoteKit
@testable import Threading

final class SecretApprovalBrokerTests: XCTestCase {
    // MARK: - Fixtures

    private final class MemoryStore: SecretApprovalEnrollmentStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: SecretApprovalEnrollment?
        var isShellReachable: Bool { false }
        func load() throws -> SecretApprovalEnrollment? { lock.withLock { stored } }
        func save(_ enrollment: SecretApprovalEnrollment) throws { lock.withLock { stored = enrollment } }
        func remove() throws { lock.withLock { stored = nil } }
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var current = Date(timeIntervalSince1970: 1_900_000_000)
        func now() -> Date { lock.withLock { current } }
        func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
    }

    /// The phone, with software keys standing in for its Secure Enclave.
    private struct Phone {
        let signing = P256.Signing.PrivateKey()
        let agreement = P256.KeyAgreement.PrivateKey()

        func enroll(_ code: String?) -> RemoteSecretApproval.Request {
            .init(action: .enroll, enrollmentCode: code, signingKey: signing.publicKey.x963Representation,
                  agreementKey: agreement.publicKey.x963Representation)
        }

        func approve(_ pending: RemoteSecretApproval.Pending) throws -> RemoteSecretApproval.Request {
            let secret = try RemoteSecretEnvelope.open(pending.envelope, as: agreement.publicKey) {
                try agreement.sharedSecretFromKeyAgreement(with: $0)
            }
            return .init(action: .approve, requestID: pending.id,
                         signature: try signing.signature(for: pending.signingData()).derRepresentation,
                         secret: secret)
        }
    }

    private let device = "phone-device"
    private let share = "owner-share"
    private let secret = Data("test secret, opened only by the enrolled phone".utf8)
    private let clock = Clock()
    private var enabled = true

    private func makeBroker(store: MemoryStore = MemoryStore()) -> SecretApprovalBroker {
        let clock = clock
        let enabled = enabled
        return SecretApprovalBroker(store: store, now: { clock.now() }, isEnabled: { enabled })
    }

    private func handle(_ broker: SecretApprovalBroker, _ request: RemoteSecretApproval.Request,
                        device: String? = nil, share: String? = nil) async throws -> RemoteSecretApproval.Response {
        try await broker.handle(request, device: device ?? self.device, share: share ?? self.share) { true }
    }

    private func enrolled(_ broker: SecretApprovalBroker, _ phone: Phone) async throws {
        let code = try await broker.beginEnrollment()
        _ = try await handle(broker, phone.enroll(code))
    }

    /// Starts an unwrap and waits until the phone can see it.
    private func ask(_ broker: SecretApprovalBroker, envelope: RemoteSecretApproval.Envelope,
                     title: String = "Approve grant kv-1a2b3c4d") async throws -> (Task<Data, Error>, RemoteSecretApproval.Pending) {
        let task = Task {
            try await broker.unwrap(client: "keyvault", title: title, lines: ["AuthKey_ABCDE12345.p8"],
                                    requester: "nc<keyvault<claude<zsh", envelope: envelope)
        }
        for _ in 0..<200 {
            if let pending = try await handle(broker, .init(action: .pending)).pending { return (task, pending) }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("the request never reached the phone")
        throw SecretApprovalBroker.Failure.malformed
    }

    private final class Box<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value?
        func set(_ value: Value) { lock.withLock { stored = value } }
        var value: Value? { lock.withLock { stored } }
    }

    /// Starts an unwrap and returns once it is queued, with its id. Unlike `ask`, it works with
    /// others already waiting: the phone's `pending` stays the oldest.
    private func queue(_ broker: SecretApprovalBroker, envelope: RemoteSecretApproval.Envelope,
                       title: String, lifetime: Int64 = RemoteSecretApproval.approvalLifetime,
                       attribution: SecretApprovalBroker.Attribution? = nil) async throws -> (Task<Data, Error>, UUID) {
        let id = Box<UUID>()
        let task = Task {
            try await broker.unwrap(client: "keyvault", title: title, lines: ["item: AuthKey_ABCDE12345.p8"],
                                    requester: "nc<keyvault<claude<zsh", envelope: envelope,
                                    lifetime: lifetime, attribution: attribution) { id.set($0) }
        }
        for _ in 0..<200 {
            if let queued = id.value { return (task, queued) }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("the request was never queued")
        throw SecretApprovalBroker.Failure.malformed
    }

    // MARK: - Tests

    func testTheWholeFlowHandsTheOpenedSecretToTheClientOnce() async throws {
        let broker = makeBroker()
        let phone = Phone()
        try await enrolled(broker, phone)
        let envelope = try await broker.wrap(secret)
        let (waiting, pending) = try await ask(broker, envelope: envelope)
        XCTAssertEqual(pending.requester, "nc<keyvault<claude<zsh")
        XCTAssertEqual(pending.lines, ["AuthKey_ABCDE12345.p8"])
        let approval = try phone.approve(pending)
        let receipt = try await handle(broker, approval)
        XCTAssertEqual(receipt.receipt, pending.id)
        let opened = try await waiting.value
        XCTAssertEqual(opened, secret)
        do {
            _ = try await handle(broker, approval)
            XCTFail("an approval must never be used twice")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .approvalRefused)
        }
        let after = try await handle(broker, .init(action: .pending))
        XCTAssertNil(after.pending)
    }

    /// The phone hears about a request the moment it exists, for the grant it enrolled with, and
    /// the alert is told nothing the phone could not already see.
    func testEachRequestIsAnnouncedForTheEnrolledGrant() async throws {
        final class Heard: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [(UUID, String, String)] = []
            func add(_ item: (UUID, String, String)) { lock.withLock { items.append(item) } }
            var all: [(UUID, String, String)] { lock.withLock { items } }
        }
        let heard = Heard()
        let broker = makeBroker()
        await broker.observeRequests { request, shareID in heard.add((request.id, request.deviceID, shareID)) }
        let phone = Phone()
        try await enrolled(broker, phone)
        let (waiting, pending) = try await ask(broker, envelope: try await broker.wrap(secret))
        XCTAssertEqual(heard.all.count, 1)
        XCTAssertEqual(heard.all.first?.0, pending.id)
        XCTAssertEqual(heard.all.first?.1, device)
        XCTAssertEqual(heard.all.first?.2, share)
        _ = try await handle(broker, .init(action: .deny, requestID: pending.id))
        _ = try? await waiting.value
        // A refused request (the queue is full) is not announced.
        let envelope = try await broker.wrap(secret)
        var queued: [Task<Data, Error>] = []
        for index in 0..<RemoteSecretApproval.maximumWaiting {
            queued.append(try await queue(broker, envelope: envelope, title: "request \(index)").0)
        }
        do {
            _ = try await broker.unwrap(client: "keyvault", title: "t", lines: [], requester: "r", envelope: envelope)
            XCTFail("one more than the queue holds must be refused")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .busy)
        }
        XCTAssertEqual(heard.all.count, 1 + RemoteSecretApproval.maximumWaiting)
        try await broker.forgetDevice()
        for task in queued { _ = try? await task.value }
    }

    func testTheStatusSaysWhenTheRequestAndTheCodeRunOut() async throws {
        let broker = makeBroker()
        let phone = Phone()
        _ = try await broker.beginEnrollment()
        let coding = await broker.status()
        XCTAssertEqual(coding.enrollmentExpiresAt, clock.now().addingTimeInterval(RemoteSecretApproval.enrollmentLifetime))
        try await enrolled(broker, phone)
        let enrolledStatus = await broker.status()
        XCTAssertNil(enrolledStatus.enrollmentExpiresAt)
        let (waiting, pending) = try await ask(broker, envelope: try await broker.wrap(secret))
        let status = await broker.status()
        XCTAssertEqual(status.pendingTitle, pending.title)
        XCTAssertEqual(status.pendingExpiresAt, Date(timeIntervalSince1970: TimeInterval(pending.expiresAt)))
        clock.advance(TimeInterval(RemoteSecretApproval.approvalLifetime))
        let expiredStatus = await broker.status()
        XCTAssertNil(expiredStatus.pendingTitle, "the page must not show a request that has run out")
        do {
            _ = try await waiting.value
            XCTFail("an expired request must end its wait")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .expired)
        }
    }

    func testTheMacCannotOpenWhatItSeals() async throws {
        let broker = makeBroker()
        let phone = Phone()
        try await enrolled(broker, phone)
        let envelope = try await broker.wrap(secret)
        XCTAssertEqual(envelope.recipient, phone.agreement.publicKey.x963Representation)
        let otherKey = P256.KeyAgreement.PrivateKey()
        XCTAssertThrowsError(try RemoteSecretEnvelope.open(envelope, as: otherKey.publicKey) {
            try otherKey.sharedSecretFromKeyAgreement(with: $0)
        })
        XCTAssertNil(try JSONEncoder().encode(envelope).range(of: secret))
    }

    func testAForgedSignatureIsRefusedAndTheRequestKeepsWaitingUntilDenied() async throws {
        let broker = makeBroker()
        let phone = Phone()
        try await enrolled(broker, phone)
        let (waiting, pending) = try await ask(broker, envelope: try await broker.wrap(secret))
        let impostor = Phone()
        let forged = RemoteSecretApproval.Request(
            action: .approve, requestID: pending.id,
            signature: try impostor.signing.signature(for: pending.signingData()).derRepresentation, secret: secret)
        do {
            _ = try await handle(broker, forged)
            XCTFail("a signature from another key must be refused")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .approvalRefused)
        }
        _ = try await handle(broker, .init(action: .deny, requestID: pending.id))
        do {
            _ = try await waiting.value
            XCTFail("a denied request must not return a secret")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .denied)
        }
    }

    func testAnExpiredRequestCannotBeApproved() async throws {
        let broker = makeBroker()
        let phone = Phone()
        try await enrolled(broker, phone)
        let (waiting, pending) = try await ask(broker, envelope: try await broker.wrap(secret))
        clock.advance(TimeInterval(RemoteSecretApproval.approvalLifetime))
        do {
            _ = try await handle(broker, try phone.approve(pending))
            XCTFail("an expired request must not be approved")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .approvalRefused)
        }
        do {
            _ = try await waiting.value
            XCTFail("the client must learn that the request expired")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .expired)
        }
    }

    /// Another owner device may read what waits, in a copy naming itself, but only the enrolled
    /// key approves: a signature from any other key is refused, wherever it comes from.
    func testOnlyTheEnrolledKeyApprovesWhicheverDeviceReads() async throws {
        let broker = makeBroker()
        let phone = Phone()
        try await enrolled(broker, phone)
        let (waiting, _) = try await ask(broker, envelope: try await broker.wrap(secret))
        let otherRead = try await handle(broker, .init(action: .pending), device: "ipad", share: "owner-ipad")
        let otherCopy = try XCTUnwrap(otherRead.pending)
        XCTAssertEqual(otherCopy.deviceID, "ipad", "each copy names the device that read it")
        let impostor = Phone()
        let forged = RemoteSecretApproval.Request(
            action: .approve, requestID: otherCopy.id,
            signature: try impostor.signing.signature(for: otherCopy.signingData()).derRepresentation, secret: secret)
        do {
            _ = try await handle(broker, forged, device: "ipad", share: "owner-ipad")
            XCTFail("a key that is not the enrolled one must never approve")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .approvalRefused)
        }
        let enrolledRead = try await handle(broker, .init(action: .pending))
        let enrolledCopy = try XCTUnwrap(enrolledRead.pending)
        do {
            _ = try await handle(broker, try phone.approve(enrolledCopy), device: "ipad", share: "owner-ipad")
            XCTFail("a copy read by one device must not be approved from another")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .approvalRefused)
        }
        _ = try await handle(broker, .init(action: .deny, requestID: otherCopy.id), device: "ipad", share: "owner-ipad")
        do {
            _ = try await waiting.value
            XCTFail("a denial from any owner device ends the wait")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .denied)
        }
    }

    /// The case that broke for real: the enrolled phone re-paired, so its device and pairing are
    /// new while its Secure Enclave keys are not. It reads, approves with the enrolled key, and the
    /// enrollment — and so the next alert — follows it to the new pairing.
    func testARePairedPhoneApprovesWithItsKeyAndTheEnrollmentFollowsIt() async throws {
        let store = MemoryStore()
        let broker = makeBroker(store: store)
        let phone = Phone()
        try await enrolled(broker, phone)
        let (waiting, _) = try await ask(broker, envelope: try await broker.wrap(secret))
        let repairedRead = try await handle(broker, .init(action: .pending), device: "phone-repaired", share: "owner-repaired")
        let copy = try XCTUnwrap(repairedRead.pending)
        XCTAssertEqual(copy.deviceID, "phone-repaired")
        let receipt = try await handle(broker, try phone.approve(copy), device: "phone-repaired", share: "owner-repaired")
        XCTAssertEqual(receipt.receipt, copy.id)
        let opened = try await waiting.value
        XCTAssertEqual(opened, secret)
        let moved = try XCTUnwrap(try store.load())
        XCTAssertEqual(moved.deviceID, "phone-repaired")
        XCTAssertEqual(moved.shareID, "owner-repaired")
        XCTAssertEqual(moved.agreementKey, phone.agreement.publicKey.x963Representation, "the key stays the key")
    }

    func testEnrollmentNeedsTheCurrentCodeWithinItsAttemptsAndLifetime() async throws {
        let broker = makeBroker()
        let phone = Phone()
        do {
            _ = try await handle(broker, phone.enroll("00000000"))
            XCTFail("no enrollment without a code shown on the Mac")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .enrollmentRefused)
        }
        let code = try await broker.beginEnrollment()
        for _ in 0..<RemoteSecretApproval.maximumEnrollmentAttempts {
            _ = try? await handle(broker, phone.enroll("wrong"))
        }
        do {
            _ = try await handle(broker, phone.enroll(code))
            XCTFail("the right code after five wrong ones must still be refused")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .enrollmentRefused)
        }
        let fresh = try await broker.beginEnrollment()
        clock.advance(RemoteSecretApproval.enrollmentLifetime)
        do {
            _ = try await handle(broker, phone.enroll(fresh))
            XCTFail("an expired code must be refused")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .enrollmentRefused)
        }
        let status = await broker.status()
        XCTAssertNil(status.enrollment)
    }

    /// Two chats can each wait on a key: the phone sees the oldest first, a phone that names a
    /// request gets that one, and answering one leaves the other waiting.
    func testRequestsQueueOldestFirstAndAnEnvelopeForAnotherPhoneIsRefused() async throws {
        let broker = makeBroker()
        let phone = Phone()
        try await enrolled(broker, phone)
        let envelope = try await broker.wrap(secret)
        let (first, firstID) = try await queue(broker, envelope: envelope, title: "first")
        let (second, secondID) = try await queue(broker, envelope: envelope, title: "second")
        let head = try await handle(broker, .init(action: .pending))
        XCTAssertEqual(head.pending?.id, firstID, "a phone that names nothing gets the oldest")
        XCTAssertEqual(head.waiting?.map(\.id), [firstID, secondID])
        let named = try await handle(broker, .init(action: .pending, requestID: secondID))
        XCTAssertEqual(named.pending?.title, "second")
        let unknown = try await handle(broker, .init(action: .pending, requestID: UUID()))
        XCTAssertNil(unknown.pending, "a phone that names a request gets that one or nothing")

        _ = try await handle(broker, try phone.approve(try XCTUnwrap(named.pending)))
        let opened = try await second.value
        XCTAssertEqual(opened, secret)
        let after = try await handle(broker, .init(action: .pending))
        XCTAssertEqual(after.pending?.id, firstID, "answering one leaves the other waiting")
        _ = try await handle(broker, .init(action: .deny, requestID: firstID))
        _ = try? await first.value
        let foreign = try RemoteSecretEnvelope.seal(secret, to: P256.KeyAgreement.PrivateKey().publicKey)
        do {
            _ = try await broker.unwrap(client: "keyvault", title: "t", lines: [], requester: "r", envelope: foreign)
            XCTFail("an envelope sealed to another key must be refused")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .wrongDevice)
        }
    }

    func testForgettingThePhoneRefusesWhatWasWaiting() async throws {
        let broker = makeBroker()
        let phone = Phone()
        try await enrolled(broker, phone)
        let (waiting, _) = try await ask(broker, envelope: try await broker.wrap(secret))
        try await broker.forgetDevice()
        do {
            _ = try await waiting.value
            XCTFail("forgetting the phone must refuse the pending request")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .wrongDevice)
        }
        let status = await broker.status()
        XCTAssertNil(status.enrollment)
    }

    func testNothingWorksWhileTheMacSwitchIsOff() async throws {
        enabled = false
        let broker = makeBroker()
        do {
            _ = try await broker.beginEnrollment()
            XCTFail("enrollment must need the Mac's switch")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .disabled)
        }
        do {
            _ = try await broker.wrap(secret)
            XCTFail("sealing must need the Mac's switch")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .disabled)
        }
        do {
            _ = try await handle(broker, .init(action: .pending))
            XCTFail("the phone must get nothing while the switch is off")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .disabled)
        }
    }

    // MARK: - Protocol 2: long waits, windows, withdrawal, notices, chats

    /// A phone build from before protocol 2 refuses anything expiring more than two minutes out.
    /// It must still be able to approve a ten-minute request: what it reads is a window.
    func testAPhoneBeforeProtocolTwoApprovesATenMinuteRequestThroughItsWindow() async throws {
        let broker = makeBroker()
        let phone = Phone()
        try await enrolled(broker, phone)
        let (waiting, id) = try await queue(broker, envelope: try await broker.wrap(secret), title: "long",
                                            lifetime: RemoteSecretApproval.maximumLifetime)
        let seen = try await handle(broker, .init(action: .pending))
        let window = try XCTUnwrap(seen.pending)
        let now = Int64(clock.now().timeIntervalSince1970)
        XCTAssertEqual(window.id, id)
        XCTAssertEqual(window.expiresAt, now + RemoteSecretApproval.approvalLifetime,
                       "the copy the phone reads is a window an older build accepts")
        XCTAssertEqual(seen.waiting?.first?.expiresAt, now + RemoteSecretApproval.maximumLifetime)
        _ = try await handle(broker, try phone.approve(window))
        let opened = try await waiting.value
        XCTAssertEqual(opened, secret)
    }

    /// A window that ran out is refused and a fresh one works. Nothing longer is ever signed: the
    /// request's own deadline, or a copy the Mac never made, is refused whatever it says.
    func testOnlyWindowsTheMacMadeAndHaveNotRunOutAreAccepted() async throws {
        let broker = makeBroker()
        let phone = Phone()
        try await enrolled(broker, phone)
        let (waiting, _) = try await queue(broker, envelope: try await broker.wrap(secret), title: "long",
                                           lifetime: RemoteSecretApproval.maximumLifetime)
        let firstSeen = try await handle(broker, .init(action: .pending))
        let first = try XCTUnwrap(firstSeen.pending)
        clock.advance(TimeInterval(RemoteSecretApproval.approvalLifetime) + 1)
        for stale in [first, first.expiring(at: first.expiresAt + 7)] {
            do {
                _ = try await handle(broker, try phone.approve(stale))
                XCTFail("a window that ran out, or one the Mac never made, must be refused")
            } catch {
                XCTAssertEqual(error as? SecretApprovalBroker.Failure, .approvalRefused)
            }
        }
        let seen = try await handle(broker, .init(action: .pending))
        do {
            _ = try await handle(broker, try phone.approve(try XCTUnwrap(seen.waiting?.first)))
            XCTFail("the ten-minute deadline itself is shown, never signed")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .approvalRefused)
        }
        _ = try await handle(broker, try phone.approve(try XCTUnwrap(seen.pending)))
        let opened = try await waiting.value
        XCTAssertEqual(opened, secret)
    }

    func testALifetimeIsHeldWithinWhatProtocolTwoAllows() async throws {
        let broker = makeBroker()
        let phone = Phone()
        try await enrolled(broker, phone)
        let envelope = try await broker.wrap(secret)
        let now = Int64(clock.now().timeIntervalSince1970)
        let (short, _) = try await queue(broker, envelope: envelope, title: "short", lifetime: 1)
        let (long, _) = try await queue(broker, envelope: envelope, title: "long", lifetime: 86_400)
        let deadlines = try await handle(broker, .init(action: .pending)).waiting?.map(\.expiresAt)
        XCTAssertEqual(deadlines, [now + RemoteSecretApproval.minimumLifetime, now + RemoteSecretApproval.maximumLifetime])
        try await broker.forgetDevice()
        _ = try? await short.value
        _ = try? await long.value
    }

    /// The client stopped waiting — killed, timed out, approved at the Mac instead — so the phone
    /// must not be left holding a request nobody will receive.
    func testCancellingTheAskerWithdrawsTheRequest() async throws {
        let broker = makeBroker()
        let phone = Phone()
        try await enrolled(broker, phone)
        let (waiting, id) = try await queue(broker, envelope: try await broker.wrap(secret), title: "withdrawn")
        waiting.cancel()
        do {
            _ = try await waiting.value
            XCTFail("a withdrawn request must not return a secret")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let after = try await handle(broker, .init(action: .pending))
        XCTAssertNil(after.pending)
        do {
            _ = try await handle(broker, .init(action: .deny, requestID: id))
            XCTFail("a withdrawn request is gone")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .approvalRefused)
        }
    }

    /// A request or notice asked from a chat says so, for the phone and for the chat's state, and
    /// stops saying so when it ends. Unattributed ones are shown but belong to no chat.
    func testAttentionNamesTheChatThatAskedUntilItEnds() async throws {
        final class Seen: @unchecked Sendable {
            private let lock = NSLock()
            private var latest = SecretApprovalBroker.Attention()
            func record(_ attention: SecretApprovalBroker.Attention) {
                lock.withLock { if attention.generation > latest.generation { latest = attention } }
            }
            var current: SecretApprovalBroker.Attention { lock.withLock { latest } }
        }
        let seen = Seen()
        let broker = makeBroker()
        await broker.observeAttention { seen.record($0) }
        let phone = Phone()
        try await enrolled(broker, phone)
        let chat = SecretApprovalBroker.Attribution(sessionID: SessionID(), chat: "App Store-koll")
        let (asked, id) = try await queue(broker, envelope: try await broker.wrap(secret), title: "loan",
                                          attribution: chat)
        let (unattributed, _) = try await queue(broker, envelope: try await broker.wrap(secret), title: "no chat")
        let notice = try await broker.hold(client: "keyvault", title: "Passphrase at the Mac",
                                           lines: ["item: sparkle-my-app"], requester: "nc<keyvault",
                                           attribution: chat)
        XCTAssertEqual(seen.current.bySession, [chat.sessionID: [.init(id: id, kind: .approval), .init(id: notice, kind: .notice)]])
        let response = try await handle(broker, .init(action: .pending))
        XCTAssertEqual(response.chats?[id.uuidString], "App Store-koll")
        XCTAssertEqual(response.chats?[notice.uuidString], "App Store-koll")
        XCTAssertEqual(response.notices?.map(\.id), [notice])
        XCTAssertEqual(response.chats?.count, 2, "an unattributed request names no chat")

        _ = try await handle(broker, .init(action: .deny, requestID: id))
        _ = try? await asked.value
        await broker.release(notice)
        let releasedIsHeld = await broker.isHeld(notice)
        XCTAssertFalse(releasedIsHeld)
        XCTAssertEqual(seen.current.bySession, [:])
        try await broker.forgetDevice()
        _ = try? await unattributed.value
    }

    func testANoticeLapsesAndNeedsAnEnrolledPhone() async throws {
        let broker = makeBroker()
        do {
            _ = try await broker.hold(client: "keyvault", title: "t", lines: [], requester: "r")
            XCTFail("with no phone enrolled there is nobody to tell")
        } catch {
            XCTAssertEqual(error as? SecretApprovalBroker.Failure, .notEnrolled)
        }
        try await enrolled(broker, Phone())
        let notice = try await broker.hold(client: "keyvault", title: "Keychain dialog at the Mac", lines: [],
                                           requester: "nc<keyvault", lifetime: 60)
        let heldNow = await broker.isHeld(notice)
        XCTAssertTrue(heldNow)
        clock.advance(60)
        let heldLater = await broker.isHeld(notice)
        XCTAssertFalse(heldLater, "a notice lapses with its lifetime")
        let status = await broker.status()
        XCTAssertEqual(status.notices, 0)
    }

    func testTheSettingIsOffByDefaultAndNeverRemotelyMutable() {
        let definition = AppSettingDefinitions.secretApprovalsEnabled.definition
        XCTAssertEqual(definition.remotePolicy, .catalogueOnly)
        let defaults = UserDefaults(suiteName: "SecretApprovalBrokerTests.\(UUID().uuidString)")!
        XCTAssertFalse(AppSettingDefinitions.secretApprovalsEnabled.read(from: defaults) ?? false)
    }

    // MARK: - Local socket

    func testTheLocalSocketAnswersStatusAndSealsWithoutEverOpening() async throws {
        let broker = makeBroker()
        let phone = Phone()
        try await enrolled(broker, phone)
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("sa-\(UUID().uuidString.prefix(8))")
        let path = directory.appendingPathComponent("a.sock").path
        let server = SecretApprovalLocalServer(path: path, broker: broker)
        try server.start()
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: directory)
        }
        let mode = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, SecretApprovalLocalDefaults.directoryPermissions)

        let status = try JSONSerialization.jsonObject(with: try Self.exchange(path, #"{"op":"status"}"#)) as? [String: Any]
        XCTAssertEqual(status?["ok"] as? Bool, true)
        XCTAssertEqual(status?["enrolled"] as? Bool, true)

        let request = try JSONSerialization.data(withJSONObject: ["op": "wrap", "secret": secret.base64EncodedString()])
        let reply = try Self.exchange(path, String(decoding: request, as: UTF8.self))
        XCTAssertNil(reply.range(of: secret))
        let wrapped = try JSONDecoder().decode(Wrapped.self, from: reply)
        let opened = try RemoteSecretEnvelope.open(wrapped.envelope, as: phone.agreement.publicKey) {
            try phone.agreement.sharedSecretFromKeyAgreement(with: $0)
        }
        XCTAssertEqual(opened, secret)

        let garbage = try JSONSerialization.jsonObject(with: try Self.exchange(path, "not json")) as? [String: Any]
        XCTAssertEqual(garbage?["error"] as? String, "malformed")
    }

    /// A socket for one test, with the app's presence and chat lookup stood in for and a keepalive
    /// short enough to wait for.
    private func startServer(_ broker: SecretApprovalBroker, usingMac: Bool = true,
                             chat: SecretApprovalBroker.Attribution? = nil) throws -> (SecretApprovalLocalServer, String, URL) {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("sa-\(UUID().uuidString.prefix(8))")
        let path = directory.appendingPathComponent("a.sock").path
        let environment = SecretApprovalLocalServer.Environment(
            isOwnerUsingMac: { usingMac },
            attribute: { token in token == "chat-token" ? chat : nil },
            keepalive: .milliseconds(50))
        let server = SecretApprovalLocalServer(path: path, broker: broker, environment: environment)
        try server.start()
        return (server, path, directory)
    }

    func testStatusSaysProtocolTwoAndWhereTheOwnerIs() async throws {
        let broker = makeBroker()
        try await enrolled(broker, Phone())
        for usingMac in [true, false] {
            let (server, path, directory) = try startServer(broker, usingMac: usingMac)
            defer {
                server.stop()
                try? FileManager.default.removeItem(at: directory)
            }
            let status = try JSONSerialization.jsonObject(with: try Self.exchange(path, #"{"op":"status"}"#)) as? [String: Any]
            XCTAssertEqual(status?["protocol"] as? Int, 2)
            XCTAssertEqual(status?["presence"] as? String, usingMac ? "mac" : "away")
            XCTAssertEqual((status?["maxLifetime"] as? NSNumber)?.int64Value, RemoteSecretApproval.maximumLifetime)
            XCTAssertEqual((status?["maxNotice"] as? NSNumber)?.int64Value, RemoteSecretApproval.maximumNoticeLifetime)
        }
    }

    /// With `progress` the client hears `waiting` as soon as the phone is told, keeps hearing it,
    /// and the request is withdrawn once the client has gone — noticed by the keepalive, since
    /// `nc` half-closes its side as soon as it has sent its line.
    func testProgressSaysWaitingAndAClientThatLeavesWithdrawsTheRequest() async throws {
        let broker = makeBroker()
        let phone = Phone()
        try await enrolled(broker, phone)
        let chat = SecretApprovalBroker.Attribution(sessionID: SessionID(), chat: "App Store-koll")
        let (server, path, directory) = try startServer(broker, chat: chat)
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: directory)
        }
        let envelope = try JSONEncoder().encode(try await broker.wrap(secret))
        let line = #"{"op":"unwrap","client":"keyvault","title":"Approve kv-1a2b3c4d","lines":["item: x"],"lifetime":600,"session":"chat-token","progress":true,"envelope":"#
            + String(decoding: envelope, as: UTF8.self) + "}"
        let socket = try Self.connect(path)
        Self.send(socket, line)
        shutdown(socket, SHUT_WR)      // as `nc -U` does after its input
        let first = try JSONSerialization.jsonObject(with: try XCTUnwrap(Self.readLine(socket))) as? [String: Any]
        XCTAssertEqual(first?["state"] as? String, "waiting")
        let id = try XCTUnwrap((first?["id"] as? String).flatMap(UUID.init(uuidString:)))
        let second = try JSONSerialization.jsonObject(with: try XCTUnwrap(Self.readLine(socket))) as? [String: Any]
        XCTAssertEqual(second?["state"] as? String, "waiting", "the keepalive repeats the state")
        let seen = try await handle(broker, .init(action: .pending))
        XCTAssertEqual(seen.pending?.id, id)
        XCTAssertEqual(seen.chats?[id.uuidString], "App Store-koll", "the session token named the chat")

        close(socket)
        for _ in 0..<100 {
            if try await handle(broker, .init(action: .pending)).pending == nil { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("the request must be withdrawn once its client has gone")
    }

    func testProgressEndsWithTheOpenedSecret() async throws {
        let broker = makeBroker()
        let phone = Phone()
        try await enrolled(broker, phone)
        let (server, path, directory) = try startServer(broker)
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: directory)
        }
        let envelope = try JSONEncoder().encode(try await broker.wrap(secret))
        let socket = try Self.connect(path)
        defer { close(socket) }
        Self.send(socket, #"{"op":"unwrap","client":"keyvault","title":"t","lines":[],"progress":true,"envelope":"#
            + String(decoding: envelope, as: UTF8.self) + "}")
        _ = try XCTUnwrap(Self.readLine(socket))
        let seen = try await handle(broker, .init(action: .pending))
        let window = try XCTUnwrap(seen.pending)
        _ = try await handle(broker, try phone.approve(window))
        var final: [String: Any]?
        while let line = Self.readLine(socket) {
            let object = try JSONSerialization.jsonObject(with: line) as? [String: Any]
            if object?["state"] == nil { final = object; break }
        }
        XCTAssertEqual(final?["ok"] as? Bool, true)
        XCTAssertEqual((final?["secret"] as? String).flatMap { Data(base64Encoded: $0) }, secret)
    }

    /// A notice is up while its client holds the connection and comes down once it lets go.
    func testANoticeIsShownWhileItsClientHoldsIt() async throws {
        let broker = makeBroker()
        try await enrolled(broker, Phone())
        let (server, path, directory) = try startServer(broker)
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: directory)
        }
        let socket = try Self.connect(path)
        Self.send(socket, #"{"op":"notice","client":"keyvault","title":"Allow EXAMPLE_API_TOKEN in the Keychain dialog","lines":["token: EXAMPLE_API_TOKEN"]}"#)
        shutdown(socket, SHUT_WR)
        let first = try JSONSerialization.jsonObject(with: try XCTUnwrap(Self.readLine(socket))) as? [String: Any]
        XCTAssertEqual(first?["state"] as? String, "shown")
        let shown = try await handle(broker, .init(action: .pending))
        XCTAssertEqual(shown.notices?.first?.title, "Allow EXAMPLE_API_TOKEN in the Keychain dialog")
        close(socket)
        for _ in 0..<100 {
            if try await handle(broker, .init(action: .pending)).notices?.isEmpty != false { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("the notice must come down once its client lets go")
    }

    /// Two login shells this app forked had inherited the listener: `forkpty` copies every
    /// descriptor not closed on exec, and a process holding the listener can accept a `wrap`.
    func testNeitherTheListenerNorAConnectionOutlivesExec() async throws {
        let broker = makeBroker()
        try await enrolled(broker, Phone())
        let (server, path, directory) = try startServer(broker)
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: directory)
        }
        let socket = try Self.connect(path)
        defer { close(socket) }
        Self.send(socket, #"{"op":"notice","client":"keyvault","title":"Allow EXAMPLE_API_TOKEN in the Keychain dialog","lines":["token: EXAMPLE_API_TOKEN"]}"#)
        let shown = try JSONSerialization.jsonObject(with: try XCTUnwrap(Self.readLine(socket))) as? [String: Any]
        XCTAssertEqual(shown?["state"] as? String, "shown", "the connection is accepted and held")

        let serving = Self.socketsBound(to: path)
        XCTAssertEqual(serving.count, 2, "the listener and the accepted connection")
        for descriptor in serving {
            XCTAssertNotEqual(fcntl(descriptor, F_GETFD) & FD_CLOEXEC, 0, "descriptor \(descriptor) survives exec")
        }
    }

    func testTheRequesterIsTheKernelsAccountOfTheCaller() {
        let chain = SecretApprovalLocalServer.requester(startingAt: getpid())
        XCTAssertFalse(chain.isEmpty)
        XCTAssertNotEqual(chain, "?")
        XCTAssertLessThanOrEqual(chain.utf8.count, RemoteSecretApproval.maximumRequesterBytes)
    }

    private struct Wrapped: Decodable { let envelope: RemoteSecretApproval.Envelope }

    private static func connect(_ path: String) throws -> Int32 {
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { throw POSIXError(.EIO) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            path.utf8CString.withUnsafeBytes { buffer.copyMemory(from: $0) }
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            close(socket)
            throw POSIXError(.ECONNREFUSED)
        }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        return socket
    }

    /// This process's sockets whose own address is `path`: the listener, and each connection it
    /// accepted (a client's own end is unnamed).
    private static func socketsBound(to path: String) -> [Int32] {
        let bytes = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        var listed = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / MemoryLayout<proc_fdinfo>.stride)
        let used = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, &listed, bytes)
        return listed.prefix(max(0, Int(used)) / MemoryLayout<proc_fdinfo>.stride).compactMap { info in
            guard info.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { return nil }
            var address = sockaddr_un()
            var length = socklen_t(MemoryLayout<sockaddr_un>.size)
            let named = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(info.proc_fd, $0, &length) }
            }
            guard named == 0, address.sun_family == sa_family_t(AF_UNIX) else { return nil }
            let bound = withUnsafeBytes(of: address.sun_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return bound == path ? info.proc_fd : nil
        }
    }

    private static func send(_ socket: Int32, _ line: String) {
        let bytes = Array((line + "\n").utf8)
        _ = write(socket, bytes, bytes.count)
    }

    /// One line, a byte at a time so nothing after it is consumed; nil at EOF or timeout.
    private static func readLine(_ socket: Int32) -> Data? {
        var line = Data()
        var byte: UInt8 = 0
        while read(socket, &byte, 1) == 1 {
            if byte == UInt8(ascii: "\n") { return line }
            line.append(byte)
        }
        return line.isEmpty ? nil : line
    }

    private static func exchange(_ path: String, _ line: String) throws -> Data {
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { throw POSIXError(.EIO) }
        defer { close(socket) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            path.utf8CString.withUnsafeBytes { buffer.copyMemory(from: $0) }
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw POSIXError(.ECONNREFUSED) }
        let bytes = Array((line + "\n").utf8)
        _ = write(socket, bytes, bytes.count)
        var reply = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(socket, &chunk, chunk.count)
            guard count > 0 else { break }
            reply.append(contentsOf: chunk[0..<count])
        }
        return reply
    }
}
