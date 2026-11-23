import CryptoKit
import Foundation
import Security
import ThreadingRemoteKit

// MARK: - Enrollment

/// The one iPhone allowed to approve, bound to the owner grant it enrolled with. Public keys only:
/// losing this record revokes approval, it never discloses anything.
struct SecretApprovalEnrollment: Codable, Equatable, Sendable {
    let deviceID: String
    let shareID: String
    let signingKey: Data
    let agreementKey: Data
    let enrolledAt: Date

    /// Short, stable and comparable by eye on the phone: the first 64 bits of SHA-256 over the
    /// key-agreement key, the key every envelope is sealed to.
    var fingerprint: String {
        SHA256.hash(data: agreementKey).prefix(8).map { String(format: "%02X", $0) }
            .joined().chunked(into: 4).joined(separator: " ")
    }
}

protocol SecretApprovalEnrollmentStoring: Sendable {
    func load() throws -> SecretApprovalEnrollment?
    func save(_ enrollment: SecretApprovalEnrollment) throws
    func remove() throws
    var isShellReachable: Bool { get }
}

/// Protected Keychain when this build can use it: the enrolled key decides whom a secret is
/// sealed to, so a command line — an agent's included — must not be able to swap in its own.
struct SecretApprovalEnrollmentKeychainStore: SecretApprovalEnrollmentStoring {
    private let keychain: any KeychainItemAccessing & Sendable
    static let maximumBytes = 4096

    init(keychain: any KeychainItemAccessing & Sendable = SystemKeychainItemAccess()) {
        self.keychain = keychain
    }

    var isShellReachable: Bool { KeychainStoragePolicy.isShellReachable }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: KeychainStoragePolicy.remoteService("codes.threading.secret-approval.device"),
         kSecAttrAccount as String: "enrollment-v1",
         kSecUseDataProtectionKeychain as String: KeychainStoragePolicy.usesDataProtectionKeychain,
         kSecAttrSynchronizable as String: false]
    }

    func load() throws -> SecretApprovalEnrollment? {
        var item = query
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        let result = keychain.data(matching: item)
        if result.status == errSecItemNotFound { return nil }
        guard result.status == errSecSuccess, let data = result.data else {
            throw SecretApprovalBroker.Failure.keychain(result.status)
        }
        guard data.count <= Self.maximumBytes,
              let enrollment = try? JSONDecoder().decode(SecretApprovalEnrollment.self, from: data),
              SecretApprovalBroker.validKeys(enrollment) else {
            throw SecretApprovalBroker.Failure.malformed
        }
        return enrollment
    }

    func save(_ enrollment: SecretApprovalEnrollment) throws {
        try remove()
        var item = query
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecValueData as String] = try JSONEncoder().encode(enrollment)
        let status = keychain.add(item)
        guard status == errSecSuccess else { throw SecretApprovalBroker.Failure.keychain(status) }
    }

    func remove() throws {
        let status = keychain.delete(query)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretApprovalBroker.Failure.keychain(status)
        }
    }
}


// MARK: - Broker

/// Approval of secret uses by one enrolled iPhone, and word of what only the Mac can answer.
///
/// Three callers, three doors: the Mac's own settings (enable, enroll, forget), a local client
/// over `SecretApprovalLocalServer` (seal a secret to the phone; ask the phone to open one; say
/// what waits at the Mac) and the paired phone over the pinned remote route (enroll, read what
/// waits, approve or deny). The broker never holds a secret beyond handing an opened one to the
/// client that asked for it, and there is no remote route to enable anything.
///
/// **Several requests may wait, each for up to ten minutes** (local protocol 2). Someone on their
/// phone answers when the alert reaches them, not within keyvault's original two minutes, and two
/// chats can each be waiting on a key. The phone is still only ever handed a window it accepts:
/// each copy it reads expires at most `approvalLifetime` after it was read, and the broker
/// remembers the windows it handed out, so a phone build that predates protocol 2 — which refuses
/// anything expiring later than that — approves a ten-minute request too. A phone never signs
/// anything good for longer: the signature covers exactly what was shown, only `expiresAt`
/// differs between windows, and only windows the broker made and that have not run out count.
/// `waiting` lists each request with its real deadline, for the phone to show, not to sign.
///
/// **A request nobody waits for any more is withdrawn.** Cancelling the task that asked removes
/// it before the phone can approve it, so Face ID is never spent on a key no one will receive.
///
/// **The key decides, not the pairing.** The enrollment names the device and owner grant that
/// enrolled, and that is where the alert goes. Any owner device may read and deny what waits —
/// owner devices can already do far more with this Mac — and each copy it reads names that
/// device; only a signature by the enrolled key, which takes Face ID on the enrolled phone,
/// approves. A phone that comes back through a new pairing keeps its key, so its first approval
/// moves the enrollment to that pairing. Binding answers to the pairing that enrolled broke
/// approvals silently on 2026-11-23: the phone re-paired, the alert still reached it through the
/// old pairing, and every read from the new one was refused.
actor SecretApprovalBroker {
    static let shared = SecretApprovalBroker()

    enum Failure: Error, Equatable {
        case disabled, notEnrolled, enrollmentRefused, approvalRefused, busy, expired, denied,
             malformed, wrongDevice, keychain(OSStatus)
    }

    struct Status: Equatable, Sendable {
        let enabled: Bool
        let enrollmentCode: String?
        let enrollment: SecretApprovalEnrollment?
        let pendingTitle: String?
        let isShellReachable: Bool
        /// When the enrollment code stops working; nil without a live code.
        var enrollmentExpiresAt: Date? = nil
        /// When the oldest waiting request expires; nil without one.
        var pendingExpiresAt: Date? = nil
        /// Requests waiting behind the oldest, and notices of what waits at the Mac.
        var morePending = 0
        var notices = 0
    }

    /// The chat a request or notice was asked from, resolved from the client's session token.
    /// It decides where the phone shows it and which chat reads as waiting — never whether it
    /// may be approved.
    struct Attribution: Equatable, Sendable {
        let sessionID: SessionID
        let chat: String
    }

    /// What waits on each chat, oldest first and approvals before notices, for the main actor
    /// (`SecretApprovalAttention`). `generation` orders snapshots that cross actors.
    struct Attention: Equatable, Sendable {
        enum Kind: String, Sendable { case approval, notice }

        struct Item: Equatable, Sendable {
            let id: UUID
            let kind: Kind
        }

        var generation: UInt64 = 0
        var bySession: [SessionID: [Item]] = [:]
    }

    // MARK: Properties

    /// Windows remembered per request. The phone looks every two seconds while its screen is
    /// open, and a window lasts two minutes, so about sixty can be live at once.
    static let maximumWindows = 128

    /// One copy of a request as a device read it: its expiry, and the device it names.
    private struct Window: Equatable {
        let expiresAt: Int64
        let deviceID: String
    }

    /// One request and what the Mac keeps beside it. `request.expiresAt` is its real deadline.
    private struct Waiting {
        let request: RemoteSecretApproval.Pending
        let attribution: Attribution?
        /// Every window handed to a device, oldest first.
        var windows: [Window] = []
        var waiter: CheckedContinuation<Data, Error>?
    }

    private struct Held {
        let notice: RemoteSecretApproval.Notice
        let attribution: Attribution?
    }

    private let store: any SecretApprovalEnrollmentStoring
    private let now: @Sendable () -> Date
    private let isEnabled: @Sendable () -> Bool
    private var enrollmentCode: String?
    private var enrollmentDeadline = Date.distantPast
    private var attempts = 0
    private var loaded = false
    private var enrollment: SecretApprovalEnrollment?
    private var waiting: [Waiting] = []
    private var notices: [Held] = []
    private var attentionGeneration: UInt64 = 0
    /// Told of each new request so the enrolled iPhone can be alerted. It gets the request as the
    /// phone will see it; the envelope inside stays sealed to the phone.
    private var onRequest: (@Sendable (RemoteSecretApproval.Pending, _ shareID: String) -> Void)?
    /// Told of every change to what waits on which chat.
    private var onAttention: (@Sendable (Attention) -> Void)?

    // MARK: Initialization

    init(store: any SecretApprovalEnrollmentStoring = SecretApprovalEnrollmentKeychainStore(),
         now: @escaping @Sendable () -> Date = { Date() },
         isEnabled: @escaping @Sendable () -> Bool = { AppSettings.secretApprovalsEnabledFromAnyContext }) {
        self.store = store
        self.now = now
        self.isEnabled = isEnabled
    }

    // MARK: Local settings

    func observeRequests(_ observer: (@Sendable (RemoteSecretApproval.Pending, _ shareID: String) -> Void)?) {
        onRequest = observer
    }

    func observeAttention(_ observer: (@Sendable (Attention) -> Void)?) {
        onAttention = observer
        publishAttention()
    }

    func status() -> Status {
        // A code past its deadline or out of attempts is gone, not merely refused: the page must
        // never show a code the phone can no longer use.
        if enrollmentCode != nil, now() >= enrollmentDeadline || attempts >= RemoteSecretApproval.maximumEnrollmentAttempts {
            enrollmentCode = nil
            ThreadingLogger.secretApproval.info("Enrollment code expired unused")
        }
        expireIfDue()
        let head = waiting.first?.request
        return Status(enabled: isEnabled(), enrollmentCode: enrollmentCode, enrollment: try? currentEnrollment(),
                      pendingTitle: head?.title, isShellReachable: store.isShellReachable,
                      enrollmentExpiresAt: enrollmentCode == nil ? nil : enrollmentDeadline,
                      pendingExpiresAt: head.map { Date(timeIntervalSince1970: TimeInterval($0.expiresAt)) },
                      morePending: max(0, waiting.count - 1), notices: notices.count)
    }

    /// Local only: an eight-digit code the phone types within five minutes, five attempts.
    func beginEnrollment() throws -> String {
        guard isEnabled() else { throw Failure.disabled }
        let code = String(format: "%08u", UInt32.random(in: 0..<RemoteSecretApproval.enrollmentCodeUpperBound))
        enrollmentCode = code
        enrollmentDeadline = now().addingTimeInterval(RemoteSecretApproval.enrollmentLifetime)
        attempts = 0
        ThreadingLogger.secretApproval.notice("Enrollment code issued, valid \(Int(RemoteSecretApproval.enrollmentLifetime), privacy: .public) s")
        return code
    }

    func cancelEnrollment() {
        if enrollmentCode != nil { ThreadingLogger.secretApproval.info("Enrollment cancelled on this Mac") }
        enrollmentCode = nil
    }

    /// Forgetting the phone also refuses whatever it was about to approve, and takes down what it
    /// was being told. Envelopes sealed to it become useless; the client re-seals after a new
    /// enrollment.
    func forgetDevice() throws {
        try store.remove()
        enrollment = nil
        loaded = true
        enrollmentCode = nil
        ThreadingLogger.secretApproval.notice("iPhone forgotten on this Mac")
        finishAll(throwing: Failure.wrongDevice)
        dropNotices()
    }

    /// Turning the feature off keeps the enrollment but ends anything in flight.
    func disabled() {
        enrollmentCode = nil
        finishAll(throwing: Failure.disabled)
        dropNotices()
    }

    // MARK: Local client

    /// Seals `secret` to the enrolled phone. The Mac cannot open the result.
    func wrap(_ secret: Data) throws -> RemoteSecretApproval.Envelope {
        guard isEnabled() else { throw Failure.disabled }
        guard let enrollment = try currentEnrollment() else { throw Failure.notEnrolled }
        let recipient = try P256.KeyAgreement.PublicKey(x963Representation: enrollment.agreementKey)
        return try RemoteSecretEnvelope.seal(secret, to: recipient)
    }

    /// Waits until the phone approves (the opened secret), denies, or the request expires. At
    /// most `maximumWaiting` wait at once; one more is refused rather than queued behind a
    /// person's decisions. `lifetime` is clamped to what protocol 2 allows; `queued` hears the
    /// request's id once the phone has been told. Cancelling the calling task withdraws it.
    func unwrap(client: String, title: String, lines: [String], requester: String,
                envelope: RemoteSecretApproval.Envelope,
                lifetime: Int64 = RemoteSecretApproval.approvalLifetime,
                attribution: Attribution? = nil,
                queued: (@Sendable (UUID) -> Void)? = nil) async throws -> Data {
        guard isEnabled() else {
            ThreadingLogger.secretApproval.notice("Request from \(client, privacy: .public) refused: Face ID approvals are off")
            throw Failure.disabled
        }
        guard let enrollment = try currentEnrollment() else {
            ThreadingLogger.secretApproval.notice("Request from \(client, privacy: .public) refused: no iPhone enrolled")
            throw Failure.notEnrolled
        }
        guard envelope.recipient == enrollment.agreementKey else {
            ThreadingLogger.secretApproval.notice("Request from \(client, privacy: .public) refused: sealed to another iPhone")
            throw Failure.wrongDevice
        }
        expireIfDue()
        guard waiting.count < RemoteSecretApproval.maximumWaiting else {
            ThreadingLogger.secretApproval.notice("Request from \(client, privacy: .public) refused: \(self.waiting.count, privacy: .public) already waiting")
            throw Failure.busy
        }
        let lifetime = min(max(lifetime, RemoteSecretApproval.minimumLifetime), RemoteSecretApproval.maximumLifetime)
        let request = RemoteSecretApproval.Pending(
            id: UUID(), deviceID: enrollment.deviceID, expiresAt: seconds() + lifetime,
            client: client, title: title, lines: lines, requester: requester, envelope: envelope)
        guard request.isWellFormed else { throw Failure.malformed }
        let id = request.id
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting.append(Waiting(request: request, attribution: attribution, waiter: continuation))
                ThreadingLogger.secretApproval.notice(
                    "Request from \(client, privacy: .public), asked by \(requester, privacy: .private(mask: .hash)), waits \(lifetime, privacy: .public) s for the iPhone\(attribution == nil ? "" : " in a chat", privacy: .public)")
                onRequest?(request, enrollment.shareID)
                queued?(id)
                publishAttention()
                expireLater(after: lifetime)
            }
        } onCancel: {
            Task { await self.withdraw(id) }
        }
    }

    /// Puts up a notice that something waits at the Mac, until `release` or its lifetime ends.
    func hold(client: String, title: String, lines: [String], requester: String,
              lifetime: Int64 = RemoteSecretApproval.maximumNoticeLifetime,
              attribution: Attribution? = nil) throws -> UUID {
        guard isEnabled() else { throw Failure.disabled }
        guard try currentEnrollment() != nil else { throw Failure.notEnrolled }
        expireIfDue()
        guard notices.count < RemoteSecretApproval.maximumNotices else { throw Failure.busy }
        let lifetime = min(max(lifetime, RemoteSecretApproval.minimumLifetime), RemoteSecretApproval.maximumNoticeLifetime)
        let since = seconds()
        let notice = RemoteSecretApproval.Notice(
            id: UUID(), client: client, title: title, lines: lines, requester: requester,
            since: since, expiresAt: since + lifetime)
        guard notice.isWellFormed else { throw Failure.malformed }
        notices.append(Held(notice: notice, attribution: attribution))
        ThreadingLogger.secretApproval.notice(
            "Notice from \(client, privacy: .public): waiting at the Mac for up to \(lifetime, privacy: .public) s\(attribution == nil ? "" : " in a chat", privacy: .public)")
        publishAttention()
        expireLater(after: lifetime)
        return notice.id
    }

    /// The client's Mac prompt was answered, or it gave up.
    func release(_ id: UUID) {
        guard let index = notices.firstIndex(where: { $0.notice.id == id }) else { return }
        notices.remove(at: index)
        ThreadingLogger.secretApproval.info("Notice taken down")
        publishAttention()
    }

    func isHeld(_ id: UUID) -> Bool {
        expireIfDue()
        return notices.contains { $0.notice.id == id }
    }

    // MARK: Remote (the paired phone)

    func handle(_ request: RemoteSecretApproval.Request, device: String, share: String,
                isAuthorized: @Sendable () -> Bool) throws -> RemoteSecretApproval.Response {
        guard isAuthorized(), isEnabled() else { throw Failure.disabled }
        switch request.action {
        case .enroll:
            guard let code = enrollmentCode, attempts < RemoteSecretApproval.maximumEnrollmentAttempts,
                  now() < enrollmentDeadline else {
                ThreadingLogger.secretApproval.notice("Enrollment refused: no live code on this Mac")
                throw Failure.enrollmentRefused
            }
            attempts += 1
            guard request.enrollmentCode == code,
                  let signing = request.signingKey, let agreement = request.agreementKey else {
                ThreadingLogger.secretApproval.notice("Enrollment refused: wrong code, attempt \(self.attempts, privacy: .public)")
                throw Failure.enrollmentRefused
            }
            let candidate = SecretApprovalEnrollment(deviceID: device, shareID: share, signingKey: signing,
                                                     agreementKey: agreement, enrolledAt: now())
            guard Self.validKeys(candidate) else { throw Failure.enrollmentRefused }
            try store.save(candidate)
            enrollment = candidate
            loaded = true
            enrollmentCode = nil
            ThreadingLogger.secretApproval.notice("iPhone enrolled, key \(candidate.fingerprint, privacy: .public)")
            finishAll(throwing: Failure.wrongDevice)     // anything sealed to a previous phone
            return .init()
        case .pending:
            let enrolled = try enrolledPhone()
            expireIfDue()
            // A phone that names a request (from the chat it is in) gets that one or nothing; one
            // that names none gets the oldest, which is all a phone before protocol 2 ever asks.
            let index = request.requestID.map { id in waiting.firstIndex { $0.request.id == id } }
                ?? (waiting.isEmpty ? nil : 0)
            ThreadingLogger.secretApproval.debug(
                "A device checked (the enrolled binding: \(enrolled.deviceID == device && enrolled.shareID == share, privacy: .public)): \(self.waiting.count, privacy: .public) waiting, \(self.notices.count, privacy: .public) notice(s)")
            return .init(pending: index.map { window(at: $0, for: device) }, waiting: waiting.map(\.request),
                         notices: notices.map(\.notice), chats: chats())
        case .approve:
            let enrolled = try enrolledPhone()
            expireIfDue()
            guard let id = request.requestID,
                  let index = waiting.firstIndex(where: { $0.request.id == id }),
                  let bytes = request.signature, bytes.count <= RemoteSecretApproval.maximumSignatureBytes,
                  let signature = try? P256.Signing.ECDSASignature(derRepresentation: bytes),
                  let key = try? P256.Signing.PublicKey(x963Representation: enrolled.signingKey),
                  shownCopies(at: index, for: device).contains(where: { copy in
                      (try? copy.signingData()).map { key.isValidSignature(signature, for: $0) } == true
                  }),
                  let secret = request.secret, !secret.isEmpty,
                  secret.count <= RemoteSecretApproval.maximumSecretBytes,
                  isAuthorized() else {
                ThreadingLogger.secretApproval.notice("Approval refused: not a request shown to this device, or not the enrolled key's signature")
                throw Failure.approvalRefused
            }
            if enrolled.deviceID != device || enrolled.shareID != share {
                follow(enrolled, to: device, share: share)
            }
            ThreadingLogger.secretApproval.notice("Approved with Face ID on the iPhone")
            finish(id, returning: secret)
            return .init(receipt: id)
        case .deny:
            let enrolled = try enrolledPhone()
            guard let id = request.requestID, waiting.contains(where: { $0.request.id == id }) else {
                throw Failure.approvalRefused
            }
            ThreadingLogger.secretApproval.notice(
                "Denied on \(enrolled.deviceID == device ? "the enrolled iPhone" : "another owner device", privacy: .public)")
            finish(id, throwing: Failure.denied)
            return .init(receipt: id)
        }
    }

    // MARK: Private

    static func validKeys(_ enrollment: SecretApprovalEnrollment) -> Bool {
        enrollment.signingKey.count == RemoteSecretApproval.publicKeyBytes
            && enrollment.agreementKey.count == RemoteSecretApproval.publicKeyBytes
            && (try? P256.Signing.PublicKey(x963Representation: enrollment.signingKey)) != nil
            && (try? P256.KeyAgreement.PublicKey(x963Representation: enrollment.agreementKey)) != nil
    }

    private func seconds() -> Int64 { Int64(now().timeIntervalSince1970) }

    private func currentEnrollment() throws -> SecretApprovalEnrollment? {
        if !loaded {
            enrollment = try store.load()
            loaded = true
        }
        return enrollment
    }

    /// The enrolled phone, for a device the remote route has already found to be an owner's.
    private func enrolledPhone() throws -> SecretApprovalEnrollment {
        guard let enrolled = try currentEnrollment() else {
            ThreadingLogger.secretApproval.notice("A device asked, but no iPhone is enrolled")
            throw Failure.notEnrolled
        }
        return enrolled
    }

    /// The enrolled key just signed from another device or pairing: the same phone, re-paired
    /// (its keys live in its Secure Enclave per Mac, and survive a new pairing). The alert follows
    /// it there. Failing to record that costs nothing but a stale alert, so it never fails the
    /// approval it was proved by.
    private func follow(_ enrolled: SecretApprovalEnrollment, to device: String, share: String) {
        let moved = SecretApprovalEnrollment(deviceID: device, shareID: share, signingKey: enrolled.signingKey,
                                             agreementKey: enrolled.agreementKey, enrolledAt: enrolled.enrolledAt)
        do {
            try store.save(moved)
            enrollment = moved
            ThreadingLogger.secretApproval.notice(
                "The enrolled iPhone signed from a new pairing; its enrollment moved there (key \(moved.fingerprint, privacy: .public))")
        } catch {
            ThreadingLogger.secretApproval.error("The enrolled iPhone signed from a new pairing, but the move could not be saved: \(String(describing: error), privacy: .public)")
        }
    }

    /// The copy a device reads now: the request as it is, naming that device and expiring at most
    /// `approvalLifetime` from now. Remembered, so a signature over it is accepted until it runs
    /// out — and only from that device, which is also what a phone checks before it signs.
    private func window(at index: Int, for device: String) -> RemoteSecretApproval.Pending {
        let current = seconds()
        let request = waiting[index].request
        let window = Window(expiresAt: min(request.expiresAt, current + RemoteSecretApproval.approvalLifetime),
                            deviceID: device)
        var windows = waiting[index].windows.filter { $0.expiresAt > current }
        if windows.last != window { windows.append(window) }
        waiting[index].windows = Array(windows.suffix(Self.maximumWindows))
        return Self.copy(of: request, for: window)
    }

    /// Every window of a request handed to `device` that has not run out.
    private func shownCopies(at index: Int, for device: String) -> [RemoteSecretApproval.Pending] {
        let current = seconds()
        let entry = waiting[index]
        return entry.windows.filter { $0.expiresAt > current && $0.deviceID == device }
            .map { Self.copy(of: entry.request, for: $0) }
    }

    private static func copy(of request: RemoteSecretApproval.Pending, for window: Window) -> RemoteSecretApproval.Pending {
        .init(id: request.id, deviceID: window.deviceID, expiresAt: window.expiresAt, client: request.client,
              title: request.title, lines: request.lines, requester: request.requester, envelope: request.envelope)
    }

    private func chats() -> [String: String]? {
        var chats: [String: String] = [:]
        for entry in waiting { if let attribution = entry.attribution { chats[entry.request.id.uuidString] = attribution.chat } }
        for held in notices { if let attribution = held.attribution { chats[held.notice.id.uuidString] = attribution.chat } }
        return chats.isEmpty ? nil : chats
    }

    private func expireIfDue() {
        let current = seconds()
        for id in waiting.filter({ current >= $0.request.expiresAt }).map(\.request.id) {
            ThreadingLogger.secretApproval.notice("Request expired unanswered")
            finish(id, throwing: Failure.expired)
        }
        let lapsed = notices.filter { current >= $0.notice.expiresAt }
        if !lapsed.isEmpty {
            notices.removeAll { current >= $0.notice.expiresAt }
            ThreadingLogger.secretApproval.info("\(lapsed.count, privacy: .public) notice(s) lapsed")
            publishAttention()
        }
    }

    /// Re-checks once the deadline has passed, so an unanswered request or notice ends on time
    /// even when nobody looks.
    private func expireLater(after lifetime: Int64) {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(lifetime, 0)) * 1_000_000_000)
            await self?.expireIfDue()
        }
    }

    private func withdraw(_ id: UUID) {
        guard waiting.contains(where: { $0.request.id == id }) else { return }
        ThreadingLogger.secretApproval.notice("Request withdrawn: the client stopped waiting")
        finish(id, throwing: CancellationError())
    }

    /// Consumes the request before resuming: an approval can never be used twice.
    private func finish(_ id: UUID, returning secret: Data) {
        guard let index = waiting.firstIndex(where: { $0.request.id == id }) else { return }
        let entry = waiting.remove(at: index)
        publishAttention()
        entry.waiter?.resume(returning: secret)
    }

    private func finish(_ id: UUID, throwing failure: Error) {
        guard let index = waiting.firstIndex(where: { $0.request.id == id }) else { return }
        let entry = waiting.remove(at: index)
        publishAttention()
        entry.waiter?.resume(throwing: failure)
    }

    private func finishAll(throwing failure: Failure) {
        for id in waiting.map(\.request.id) { finish(id, throwing: failure) }
    }

    private func dropNotices() {
        guard !notices.isEmpty else { return }
        notices.removeAll()
        publishAttention()
    }

    private func publishAttention() {
        attentionGeneration &+= 1
        var attention = Attention(generation: attentionGeneration)
        for entry in waiting {
            guard let sessionID = entry.attribution?.sessionID else { continue }
            attention.bySession[sessionID, default: []].append(.init(id: entry.request.id, kind: .approval))
        }
        for held in notices {
            guard let sessionID = held.attribution?.sessionID else { continue }
            attention.bySession[sessionID, default: []].append(.init(id: held.notice.id, kind: .notice))
        }
        onAttention?(attention)
    }
}

private extension String {
    func chunked(into size: Int) -> [String] {
        stride(from: 0, to: count, by: size).map {
            let start = index(startIndex, offsetBy: $0)
            return String(self[start..<(index(start, offsetBy: size, limitedBy: endIndex) ?? endIndex)])
        }
    }
}
