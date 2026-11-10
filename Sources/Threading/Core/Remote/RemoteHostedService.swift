import AppKit
import AuthenticationServices
import CryptoKit
import Foundation
import Security
import ThreadingPeerTransport
import ThreadingRemoteKit

/// Which first-party hosted control plane a developer-enabled build talks to.
///
/// Public Release builds ignore the persisted choice and always resolve the production endpoint.
/// The two services have separate credentials and push registrations, so this is a service
/// identity, not merely a different URL for the same account.
enum RemoteHostedServiceEnvironment: String, CaseIterable, Sendable {
    case production
    case development

    static let developmentServiceURL = URL(string: "https://dev.remote.threading.codes")!
}

enum RemoteHostedServiceState: Equatable {
    case stopped
    case notConfigured
    case signInRequired
    case connecting
    case ready
    case unavailable(String)
}

private enum RemoteHostedServiceDefaults {
    static let keychainService = "codes.threading.remote.hosted-service"
    static let keychainAccount = "host-credentials-v1"
    static let anonymousRecordKeychainAccount = "host-credentials-anonymous-v1"
    static let developmentKeychainAccount = "host-credentials-development-v1"
    static let anonymousKeychainAccount = "host-installation-secret-v1"
    static let recordVersion = 1
    static let maximumPendingRevocations = 64
    static let credentialRenewalLeadTime: TimeInterval = 60 * 60
    static let sessionRenewalLeadTime: TimeInterval = 7 * 24 * 60 * 60
    static let maintenanceRetryDelay: TimeInterval = 60
    static let maximumReconnectDelay: TimeInterval = 60
    /// How long one answer about a broker's notification schema is reused. Short enough that a
    /// deployment is picked up while the app stays open, long enough that a push costs one
    /// request rather than two.
    static let brokerCapabilityLifetime: TimeInterval = 10 * 60
}

/// What a deployed hosted broker will accept.
///
/// It validates a notification against an exact key list and answers HTTP 400 `invalidRequest`
/// for anything else, so a field added on this Mac before its service was deployed does not
/// degrade gracefully: it refuses every push carrying it. Between 6 and 8 September 2026 that
/// silently cost every turn-completion push on this Mac, while questions and permission
/// requests — which carry no such field — went on arriving, so the phone looked healthy.
enum RemoteNotificationBrokerCompatibility {

    /// The first published notification protocol that accepts `turnGeneration`.
    ///
    /// A service too old to publish a version at all answers `0`, which is the same decision.
    static let turnGenerationVersion = 2

    /// The first that knows `secretApproval`. An older one would answer 400, so this Mac does
    /// not send it one at all: the phone still finds the request when the app is open.
    static let secretApprovalVersion = 3
    /// The first that accepts `soundName`. An older one refuses unknown envelope keys, so it is
    /// sent none and the phone plays its default sound.
    static let themeSoundVersion = 4
    /// The first that knows `mirrorInvite`, its two-minute lifetime and its `time-sensitive`
    /// interruption level. An older one would answer 400, so a Mac paired with it says *Open
    /// Threading on iPhone* instead of sending an invite.
    static let mirrorInviteVersion = 5
    /// The first that knows `workroom` and accepts `badge`. An older one would answer 400 to
    /// either, so a workroom person's phone hears only while Threading is open on it.
    static let workroomVersion = 6

    static func themeSoundName(_ name: String?, forBrokerVersion version: Int) -> String? {
        guard version >= themeSoundVersion, let name, RemoteThemeSound.acceptsName(name) else { return nil }
        return name
    }

    static func delivers(_ kind: RemoteNotificationKind, brokerVersion version: Int) -> Bool {
        switch kind {
        case .secretApproval: version >= secretApprovalVersion
        case .mirrorInvite: version >= mirrorInviteVersion
        case .workroom: version >= workroomVersion
        default: true
        }
    }

    static func payload(
        _ event: RemoteNotificationEventDTO,
        forBrokerVersion version: Int
    ) -> RemoteNotificationEventDTO {
        version >= turnGenerationVersion ? event : event.omittingTurnGeneration()
    }
}

struct RemoteHostedServiceRecord: Codable, Equatable {
    let version: Int
    let endpoint: URL
    var session: PeerControlPlaneSession
    var hostCredential: PeerHostServiceCredential
    var pendingRevokedDeviceIDs: [String]
}

protocol RemoteHostedServicePersisting: AnyObject {
    func load() throws -> RemoteHostedServiceRecord?
    func save(_ record: RemoteHostedServiceRecord) throws
    func delete() throws
}

private enum RemoteHostedServiceStoreError: LocalizedError {
    case keychain(OSStatus)
    case corrupt

    var errorDescription: String? {
        switch self {
        case .keychain(let status):
            return "The hosted-service Keychain item could not be accessed (\(status))."
        case .corrupt:
            return "The hosted-service Keychain item is unreadable and was left untouched."
        }
    }
}

private final class RemoteHostedServiceKeychainStore: RemoteHostedServicePersisting {
    private let account: String

    init(account: String = RemoteHostedServiceDefaults.keychainAccount) {
        self.account = account
    }

    func load() throws -> RemoteHostedServiceRecord? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(readQuery as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw RemoteHostedServiceStoreError.keychain(status)
        }
        do {
            return try JSONDecoder().decode(RemoteHostedServiceRecord.self, from: data)
        } catch {
            throw RemoteHostedServiceStoreError.corrupt
        }
    }

    func save(_ record: RemoteHostedServiceRecord) throws {
        let data: Data
        do {
            data = try JSONEncoder().encode(record)
        } catch {
            throw RemoteHostedServiceStoreError.corrupt
        }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let updated = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else {
            throw RemoteHostedServiceStoreError.keychain(updated)
        }
        var item = baseQuery
        attributes.forEach { item[$0.key] = $0.value }
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else {
            throw RemoteHostedServiceStoreError.keychain(added)
        }
    }

    func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw RemoteHostedServiceStoreError.keychain(status)
        }
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: KeychainStoragePolicy.remoteService(RemoteHostedServiceDefaults.keychainService),
            kSecAttrAccount as String: account,
        ]
    }

    private var readQuery: [String: Any] {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return query
    }
}

private final class InMemoryRemoteHostedServiceStore: RemoteHostedServicePersisting {
    private var record: RemoteHostedServiceRecord?
    func load() throws -> RemoteHostedServiceRecord? { record }
    func save(_ record: RemoteHostedServiceRecord) throws { self.record = record }
    func delete() throws { record = nil }
}

protocol RemoteHostedInstallationSecretPersisting: AnyObject {
    func load() throws -> PeerControlPlaneBearer?
    func save(_ secret: PeerControlPlaneBearer) throws
    func isDisabled() throws -> Bool
    func disable() throws
    func delete() throws
}

private final class RemoteHostedInstallationSecretKeychainStore:
    RemoteHostedInstallationSecretPersisting {
    private static let disabled = "disabled-v1"
    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: RemoteHostedServiceDefaults.keychainService,
            kSecAttrAccount as String: RemoteHostedServiceDefaults.anonymousKeychainAccount,
        ]
    }

    func load() throws -> PeerControlPlaneBearer? {
        var read = query
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            throw RemoteHostedServiceStoreError.corrupt
        }
        if value == Self.disabled { return nil }
        guard value.hasPrefix("th_install_") else {
            throw RemoteHostedServiceStoreError.corrupt
        }
        return try PeerControlPlaneBearer(value)
    }

    func isDisabled() throws -> Bool {
        var read = query
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &result)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            throw RemoteHostedServiceStoreError.corrupt
        }
        return value == Self.disabled
    }

    func save(_ secret: PeerControlPlaneBearer) throws {
        try saveValue(secret.withValue { $0 })
    }

    func disable() throws { try saveValue(Self.disabled) }

    private func saveValue(_ value: String) throws {
        let data = Data(value.utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let updated = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else {
            throw RemoteHostedServiceStoreError.keychain(updated)
        }
        var item = query
        attributes.forEach { item[$0.key] = $0.value }
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else {
            throw RemoteHostedServiceStoreError.keychain(added)
        }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw RemoteHostedServiceStoreError.keychain(status)
        }
    }
}

private final class InMemoryRemoteHostedInstallationSecretStore:
    RemoteHostedInstallationSecretPersisting {
    private var secret: PeerControlPlaneBearer?
    private var disabled = false
    func load() throws -> PeerControlPlaneBearer? { secret }
    func save(_ secret: PeerControlPlaneBearer) throws { self.secret = secret; disabled = false }
    func isDisabled() throws -> Bool { disabled }
    func disable() throws { secret = nil; disabled = true }
    func delete() throws { secret = nil; disabled = false }
}

/// Owns the Mac's low-frequency hosted control connection. The loopback remote server remains
/// authoritative; this controller only publishes a direct ICE/TURN path to that same server.
@MainActor
final class RemoteHostedServiceController {
    private(set) var state: RemoteHostedServiceState = .stopped {
        didSet {
            guard state != oldValue else { return }
            onStateChange?()
        }
    }

    var onStateChange: (() -> Void)?

    private let store: RemoteHostedServicePersisting
    private let installationSecretStore: RemoteHostedInstallationSecretPersisting
    private let endpoint: PeerControlPlaneServiceEndpoint?
    let hostID: String
    private let hostName: String
    private let localDevelopmentAuthentication: Bool
    private let developmentBrowserAuthentication: Bool
    private let anonymousAuthentication: Bool
    private var record: RemoteHostedServiceRecord?
    private var persistenceError: String?
    /// See `notificationProtocolVersion(of:)`.
    private struct BrokerNotificationProtocol {
        let version: Int
        let checkedAtUptime: TimeInterval
    }
    private var brokerNotificationProtocols: [URL: BrokerNotificationProtocol] = [:]
    private var listener: PeerHostedHostListener?
    /// The coordinator supplies the separately bound TLS upstream before starting Direct.
    var tlsTargetPort: UInt16?
    private var pilotInvitation: PeerControlPlaneBearer?
    private var listenerEventsTask: Task<Void, Never>?
    private var connectionTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var maintenanceTask: Task<Void, Never>?
    private let connectivity: RemoteHostedConnectivityObserving
    private var desiredPort: UInt16?
    private var lifecycleGeneration = 0
    private var retryAttempt = 0
    /// What the journal last said about the control connection, so it records the connection
    /// coming and going rather than every retry of a Mac that is offline for an hour.
    private var journaledConnection: Bool?
    // NotificationCenter's opaque token is created in init and read only in deinit. Marking this
    // storage nonisolated avoids treating NSObjectProtocol as transferable actor state.
    nonisolated(unsafe) private var credentialRevokedObserver: NSObjectProtocol?

    init(
        store: (any RemoteHostedServicePersisting)? = nil,
        installationSecretStore: (any RemoteHostedInstallationSecretPersisting)? = nil,
        endpoint: PeerControlPlaneServiceEndpoint? = RemoteHostedServiceController
            .configuredEndpoint(),
        hostID: String = RemoteHostIdentity.current.id,
        hostName: String = RemoteHostIdentity.current.name,
        localDevelopmentAuthentication: Bool = RemoteHostedServiceController
            .configuredLocalDevelopmentAuthentication(),
        developmentBrowserAuthentication: Bool? = nil,
        anonymousAuthentication: Bool? = nil,
        connectivity: (any RemoteHostedConnectivityObserving)? = nil
    ) {
        // Production enrollment is the same on every channel. Only a selected developer
        // protocol opts out; the resolved method also chooses the credential namespace.
        let browserAuthentication = developmentBrowserAuthentication
            ?? Self.configuredDevelopmentBrowserAuthentication(endpoint: endpoint)
        let localAuthentication = localDevelopmentAuthentication && endpoint?.isLoopback == true
        let anonymousAuthentication = anonymousAuthentication
            ?? !(localAuthentication || browserAuthentication)
        self.store = store ?? Self.defaultStore(
            anonymousAuthentication: anonymousAuthentication,
            developmentBrowserAuthentication: browserAuthentication
        )
        self.installationSecretStore = installationSecretStore
            ?? (AutomatedRun.isUnderway
                ? InMemoryRemoteHostedInstallationSecretStore()
                : RemoteHostedInstallationSecretKeychainStore())
        self.endpoint = endpoint
        self.hostID = hostID
        self.hostName = hostName
        self.connectivity = connectivity ?? RemoteHostedConnectivityMonitor()
        self.localDevelopmentAuthentication = localDevelopmentAuthentication
        self.developmentBrowserAuthentication = browserAuthentication
        self.anonymousAuthentication = anonymousAuthentication
        do {
            let loaded = try self.store.load()
            if let loaded, Self.isValid(loaded, endpoint: endpoint, hostID: hostID) {
                record = loaded
            } else if loaded != nil {
                persistenceError = RemoteHostedServiceStoreError.corrupt.localizedDescription
            }
        } catch {
            persistenceError = error.localizedDescription
        }
        credentialRevokedObserver = NotificationCenter.default.addObserver(
            forName: ASAuthorizationAppleIDProvider.credentialRevokedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.forgetRevokedAppleCredential() }
        }
    }

    deinit {
        if let credentialRevokedObserver {
            NotificationCenter.default.removeObserver(credentialRevokedObserver)
        }
    }

    var canIssueDeviceCredentials: Bool {
        guard persistenceError == nil, endpoint != nil, let record else { return false }
        guard state != .signInRequired else { return false }
        return record.hostCredential.hostID == hostID
            && record.hostCredential.expiresAt > Date()
    }

    var serviceURL: URL? { endpoint?.baseURL }

    var canSendHostedPush: Bool {
        endpoint?.isLoopback == false && canIssueDeviceCredentials
    }

    private var sessionRenewalLeadTime: TimeInterval {
        developmentBrowserAuthentication
            ? 60 * 60
            : RemoteHostedServiceDefaults.sessionRenewalLeadTime
    }

    func start(targetPort: UInt16) {
        desiredPort = targetPort
        lifecycleGeneration &+= 1
        let generation = lifecycleGeneration
        stopConnection(keepingDesiredPort: true)
        guard endpoint != nil else {
            state = .notConfigured
            return
        }
        guard persistenceError == nil else {
            state = .unavailable("credentials")
            return
        }
        if anonymousAuthentication {
            do {
                if try installationSecretStore.isDisabled() {
                    state = .stopped
                    return
                }
            } catch {
                state = .unavailable("credentials")
                return
            }
        }
        connectivity.start { [weak self] change in
            self?.connectivityChanged(change)
        }
        guard record != nil else {
            if anonymousAuthentication {
                state = .connecting
                connectionTask = Task { [weak self] in
                    await self?.bootstrapAnonymousHost(targetPort: targetPort, generation: generation)
                }
                return
            }
            if localDevelopmentAuthentication, endpoint?.isLoopback == true {
                state = .connecting
                connectionTask = Task { [weak self] in
                    await self?.bootstrapLocalDevelopment(
                        targetPort: targetPort,
                        generation: generation
                    )
                }
                return
            }
            if developmentBrowserAuthentication, endpoint?.isLoopback == false {
                state = .connecting
                connectionTask = Task { [weak self] in
                    await self?.bootstrapDevelopmentBrowserAuthentication(
                        targetPort: targetPort,
                        generation: generation
                    )
                }
                return
            }
            state = .signInRequired
            return
        }
        state = .connecting
        connectionTask = Task { [weak self] in
            await self?.connect(targetPort: targetPort, generation: generation)
        }
    }

    func stop() {
        desiredPort = nil
        lifecycleGeneration &+= 1
        stopConnection(keepingDesiredPort: false)
        connectivity.stop()
        journaledConnection = nil
        state = .stopped
    }

    var anonymousEnrollmentIsDisabled: Bool {
        anonymousAuthentication && ((try? installationSecretStore.isDisabled()) == true)
    }

    var usesAnonymousEnrollment: Bool { anonymousAuthentication }

    func enableAnonymousEnrollment(invitation: String? = nil) throws {
        guard anonymousAuthentication else { return }
        if let invitation {
            let value = invitation.trimmingCharacters(in: .whitespacesAndNewlines)
            guard value.utf8.count == 52,
                  value.range(of: "^th_pilot_[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil else {
                throw PeerControlPlaneError.invalidCredential
            }
            pilotInvitation = try PeerControlPlaneBearer(value)
        }
        if try installationSecretStore.isDisabled() {
            try installationSecretStore.delete()
        }
        if let desiredPort { start(targetPort: desiredPort) }
    }

    /// The Mac woke or its network changed, so the control socket may be dead without knowing.
    ///
    /// A standing listener is asked to prove it (`checkLiveness`): a dead one ends as
    /// `.unresponsive` within the keepalive's answer deadline and the ordinary reconnect takes
    /// over, while a live one keeps the device tunnels riding on it. A reconnect that is waiting
    /// out its backoff is started now instead, unless the path reaches nothing, because a Mac
    /// that has just come back online should not sit out a minute it no longer needs to.
    func connectivityChanged(_ change: RemoteHostedConnectivityChange) {
        guard let targetPort = desiredPort else { return }
        if let listener {
            Task { await listener.checkLiveness() }
            return
        }
        guard retryTask != nil, change != .networkPath(isSatisfied: false) else { return }
        retryTask?.cancel()
        retryTask = nil
        state = .connecting
        let generation = lifecycleGeneration
        connectionTask = Task { [weak self] in
            guard let self else { return }
            if self.record == nil && self.anonymousAuthentication {
                await self.bootstrapAnonymousHost(targetPort: targetPort, generation: generation)
            } else {
                await self.connect(targetPort: targetPort, generation: generation)
            }
        }
    }

    /// Whether a failed connection is waiting out its backoff. For tests.
    var isWaitingToReconnect: Bool { retryTask != nil }

    func signInWithApple(
        identityToken: String,
        authorizationCode: String,
        rawNonce: String
    ) async throws {
        guard let endpoint else { throw PeerControlPlaneError.invalidEndpoint }
        let generation = lifecycleGeneration
        state = .connecting
        let client = PeerControlPlaneClient(endpoint: endpoint)
        do {
            let session = try await client.signInWithApple(
                identityToken: identityToken,
                authorizationCode: authorizationCode,
                rawNonce: rawNonce
            )
            let hostCredential = try await client.enrollHost(
                accessToken: session.accessToken,
                hostID: hostID,
                displayName: hostName
            )
            let candidate = RemoteHostedServiceRecord(
                version: RemoteHostedServiceDefaults.recordVersion,
                endpoint: endpoint.baseURL,
                session: session,
                hostCredential: hostCredential,
                pendingRevokedDeviceIDs: []
            )
            try persist(candidate)
        } catch {
            state = persistenceError == nil ? .signInRequired : .unavailable("credentials")
            throw error
        }
        guard generation == lifecycleGeneration else { return }
        if let desiredPort {
            start(targetPort: desiredPort)
        } else {
            state = .stopped
        }
    }

    private func bootstrapLocalDevelopment(targetPort: UInt16, generation: Int) async {
        guard let endpoint, endpoint.isLoopback else {
            state = .signInRequired
            return
        }
        let client = PeerControlPlaneClient(endpoint: endpoint)
        do {
            let session = try await client.signInForLocalDevelopment()
            let hostCredential = try await client.enrollHost(
                accessToken: session.accessToken,
                hostID: hostID,
                displayName: hostName
            )
            try persist(RemoteHostedServiceRecord(
                version: RemoteHostedServiceDefaults.recordVersion,
                endpoint: endpoint.baseURL,
                session: session,
                hostCredential: hostCredential,
                pendingRevokedDeviceIDs: []
            ))
        } catch {
            guard generation == lifecycleGeneration else { return }
            state = .unavailable("local-service")
            return
        }
        guard generation == lifecycleGeneration else { return }
        start(targetPort: targetPort)
    }

    private func bootstrapAnonymousHost(targetPort: UInt16, generation: Int) async {
        guard let endpoint else { return }
        let client = PeerControlPlaneClient(endpoint: endpoint)
        do {
            // Save the owner secret before the first network call. A crash or lost reply can
            // then retry without claiming the same host under a different secret.
            let secret: PeerControlPlaneBearer
            if let saved = try installationSecretStore.load() {
                secret = saved
            } else {
                var bytes = [UInt8](repeating: 0, count: 32)
                guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
                    throw PeerControlPlaneError.transport("entropy")
                }
                let encoded = Data(bytes).base64EncodedString()
                    .replacingOccurrences(of: "+", with: "-")
                    .replacingOccurrences(of: "/", with: "_")
                    .replacingOccurrences(of: "=", with: "")
                secret = try PeerControlPlaneBearer("th_install_\(encoded)")
                try installationSecretStore.save(secret)
            }
            let session = try await client.signInAnonymousHost(
                hostID: hostID,
                installationSecret: secret,
                invitation: pilotInvitation
            )
            guard generation == lifecycleGeneration, !Task.isCancelled else { return }
            pilotInvitation = nil
            let hostCredential = try await client.enrollHost(
                accessToken: session.accessToken,
                hostID: hostID,
                displayName: hostName
            )
            guard generation == lifecycleGeneration, !Task.isCancelled else { return }
            try persist(RemoteHostedServiceRecord(
                version: RemoteHostedServiceDefaults.recordVersion,
                endpoint: endpoint.baseURL,
                session: session,
                hostCredential: hostCredential,
                pendingRevokedDeviceIDs: []
            ))
        } catch is CancellationError {
            return
        } catch {
            guard generation == lifecycleGeneration else { return }
            if case PeerControlPlaneError.rejected(429, "installationLimit") = error {
                state = .unavailable("pilot-full")
            } else if case PeerControlPlaneError.rejected(403, let code) = error,
                      code == "invitationRequired" || code == "invitationInvalid" {
                pilotInvitation = nil
                state = .unavailable("pilot-invitation")
            } else if case PeerControlPlaneError.rejected(401, _) = error {
                state = .unavailable("credentials")
            } else {
                state = .unavailable("service")
                scheduleReconnect(generation: generation)
            }
            return
        }
        guard generation == lifecycleGeneration else { return }
        start(targetPort: targetPort)
    }

    private func bootstrapDevelopmentBrowserAuthentication(
        targetPort: UInt16,
        generation: Int
    ) async {
        guard let endpoint, !endpoint.isLoopback else {
            state = .signInRequired
            return
        }
        let client = PeerControlPlaneClient(endpoint: endpoint)
        do {
            let verifier = try Self.developmentCodeVerifier()
            let transaction = try await client.startDevelopmentSignIn(
                hostID: hostID,
                codeChallenge: Self.sha256(verifier)
            )
            guard NSWorkspace.shared.open(transaction.authorizationURL) else {
                throw PeerControlPlaneError.transport("browser")
            }
            var session: PeerControlPlaneSession?
            while !Task.isCancelled, Date() < transaction.expiresAt {
                do {
                    session = try await client.redeemDevelopmentSignIn(
                        transaction: transaction,
                        hostID: hostID,
                        codeVerifier: verifier
                    )
                    break
                } catch PeerControlPlaneError.rejected(
                    let status,
                    let code
                ) where status == 409 && code == "developmentAuthPending" {
                    try await Task.sleep(for: .seconds(1))
                }
            }
            guard let session else {
                throw PeerControlPlaneError.rejected(
                    status: 410,
                    code: "developmentAuthExpired"
                )
            }
            let hostCredential = try await client.enrollHost(
                accessToken: session.accessToken,
                hostID: hostID,
                displayName: hostName
            )
            try persist(RemoteHostedServiceRecord(
                version: RemoteHostedServiceDefaults.recordVersion,
                endpoint: endpoint.baseURL,
                session: session,
                hostCredential: hostCredential,
                pendingRevokedDeviceIDs: []
            ))
        } catch is CancellationError {
            return
        } catch {
            guard generation == lifecycleGeneration else { return }
            state = persistenceError == nil ? .signInRequired : .unavailable("credentials")
            return
        }
        guard generation == lifecycleGeneration else { return }
        start(targetPort: targetPort)
    }

    func signOut() async throws {
        if anonymousAuthentication, record?.session.accountID.hasPrefix("anon_") == true {
            try await deleteAccount()
            return
        }
        lifecycleGeneration &+= 1
        stopConnection(keepingDesiredPort: true)
        guard let endpoint else { throw PeerControlPlaneError.invalidEndpoint }
        guard var current = record else {
            try store.delete()
            persistenceError = nil
            state = desiredPort == nil ? .stopped : .signInRequired
            return
        }

        state = .connecting
        let client = PeerControlPlaneClient(endpoint: endpoint)
        do {
            let session = try await validSession(current: &current, client: client)
            do {
                try await client.revokeHost(accessToken: session.accessToken, hostID: hostID)
            } catch PeerControlPlaneError.rejected(let status, _) where status == 404 {
                // An earlier attempt may have revoked the host before its response was lost.
            }
            try await client.signOut(refreshToken: session.refreshToken)
            try store.delete()
            record = nil
            persistenceError = nil
            state = desiredPort == nil ? .stopped : .signInRequired
        } catch {
            state = .unavailable("service")
            throw error
        }
    }

    func deleteAccount() async throws {
        lifecycleGeneration &+= 1
        stopConnection(keepingDesiredPort: true)
        guard let endpoint else { throw PeerControlPlaneError.invalidEndpoint }
        state = .connecting
        let client = PeerControlPlaneClient(endpoint: endpoint)
        do {
            if var current = record {
                let session = try await validSession(current: &current, client: client)
                try await client.deleteAccount(accessToken: session.accessToken)
            } else if anonymousAuthentication, let secret = try installationSecretStore.load() {
                do {
                    let session = try await client.signInAnonymousHost(
                        hostID: hostID,
                        installationSecret: secret
                    )
                    try await client.deleteAccount(accessToken: session.accessToken)
                } catch PeerControlPlaneError.rejected(429, "installationLimit") {
                    // The service checked for an existing installation before its capacity
                    // gate. A full pilot with no local host record has no account to revoke.
                }
            } else if !anonymousAuthentication {
                throw PeerControlPlaneError.invalidCredential
            }
            if anonymousAuthentication {
                try installationSecretStore.disable()
                connectivity.stop()
            }
            try store.delete()
            record = nil
            persistenceError = nil
            state = anonymousAuthentication || desiredPort == nil ? .stopped : .signInRequired
        } catch {
            state = .unavailable("service")
            throw error
        }
    }

    func issueDeviceCredential(
        deviceID: String,
        lifetimeSeconds: Int? = nil
    ) async throws -> PeerDeviceServiceCredential {
        guard let endpoint else { throw PeerControlPlaneError.invalidEndpoint }
        var current = try await validRecord(client: PeerControlPlaneClient(endpoint: endpoint))
        if current.pendingRevokedDeviceIDs.contains(deviceID) {
            current.pendingRevokedDeviceIDs.removeAll { $0 == deviceID }
            try persist(current)
        }
        let credential = try await PeerControlPlaneClient(endpoint: endpoint).issueDeviceCredential(
            hostCredential: current.hostCredential.credential,
            hostID: hostID,
            deviceID: deviceID,
            lifetimeSeconds: lifetimeSeconds
        )
        return credential
    }

    /// Whether this Mac belongs to its owner's Threading account, as the service last said; nil
    /// until asked. The owner links it from a phone (`issueLinkCode`), so the Mac learns it by
    /// asking with its own installation session, which lists the one host it may act on.
    private(set) var linkedToAccount: Bool?

    @discardableResult
    func refreshAccountLink() async -> Bool? {
        guard let endpoint, anonymousAuthentication, var current = record else { return linkedToAccount }
        let client = PeerControlPlaneClient(endpoint: endpoint)
        do {
            let session = try await validSession(current: &current, client: client)
            let hosts = try await client.listHosts(accessToken: session.accessToken)
            linkedToAccount = hosts.first { $0.hostID == hostID }?.linkedToAccount ?? false
        } catch {
            ThreadingLogger.remote.notice("Hosted account link status unavailable")
        }
        return linkedToAccount
    }

    /// Takes this Mac out of its owner's account. Devices paired with it keep working; phones
    /// reach it again through the account only after it is linked again.
    func unlinkFromAccount() async throws {
        guard let endpoint else { throw PeerControlPlaneError.invalidEndpoint }
        guard var current = record else { throw PeerControlPlaneError.invalidCredential }
        let client = PeerControlPlaneClient(endpoint: endpoint)
        let session = try await validSession(current: &current, client: client)
        try await client.unlinkHost(accessToken: session.accessToken, hostID: hostID)
        linkedToAccount = false
    }

    /// A code this Mac's owner, signed in on a phone, links this Mac to their account with.
    func issueLinkCode() async throws -> (code: String, expiresAt: Date) {
        guard let endpoint else { throw PeerControlPlaneError.invalidEndpoint }
        let current = try await validRecord(client: PeerControlPlaneClient(endpoint: endpoint))
        return try await PeerControlPlaneClient(endpoint: endpoint).issueLinkCode(
            hostCredential: current.hostCredential.credential,
            hostID: hostID
        )
    }

    /// The account a device signed in with, from the claim it presented to this Mac.
    func redeemOwnerClaim(claim: String, deviceID: String) async throws -> String {
        guard let endpoint else { throw PeerControlPlaneError.invalidEndpoint }
        let current = try await validRecord(client: PeerControlPlaneClient(endpoint: endpoint))
        return try await PeerControlPlaneClient(endpoint: endpoint).redeemOwnerClaim(
            hostCredential: current.hostCredential.credential,
            hostID: hostID,
            claim: claim,
            deviceID: deviceID
        )
    }

    // MARK: - Linked Workroom members

    /// Registers an invitation for one of this Mac's workroom people, claimed by signing in.
    func issueMemberInvitation(personID: String) async throws -> (invitation: String, expiresAt: Date) {
        guard let endpoint else { throw PeerControlPlaneError.invalidEndpoint }
        let current = try await validRecord(client: PeerControlPlaneClient(endpoint: endpoint))
        return try await PeerControlPlaneClient(endpoint: endpoint).issueMemberInvitation(
            hostCredential: current.hostCredential.credential,
            hostID: hostID,
            personID: personID
        )
    }

    /// Which of this Mac's people a device's account is, from the claim it presented.
    func redeemMemberClaim(claim: String, deviceID: String) async throws -> PeerMemberClaimRedemption {
        guard let endpoint else { throw PeerControlPlaneError.invalidEndpoint }
        let current = try await validRecord(client: PeerControlPlaneClient(endpoint: endpoint))
        return try await PeerControlPlaneClient(endpoint: endpoint).redeemMemberClaim(
            hostCredential: current.hostCredential.credential,
            hostID: hostID,
            claim: claim,
            deviceID: deviceID
        )
    }

    /// The people whose invitations were claimed, and the invitations still waiting, as the
    /// service holds them.
    func listMembers() async throws -> PeerHostMembers {
        guard let endpoint else { throw PeerControlPlaneError.invalidEndpoint }
        let current = try await validRecord(client: PeerControlPlaneClient(endpoint: endpoint))
        return try await PeerControlPlaneClient(endpoint: endpoint).listMembers(
            hostCredential: current.hostCredential.credential,
            hostID: hostID
        )
    }

    /// Ends one of this Mac's people at the service: their unclaimed invitation, their account's
    /// binding, and every credential that account holds for this Mac.
    func withdrawMember(personID: String) async throws {
        guard let endpoint else { throw PeerControlPlaneError.invalidEndpoint }
        let current = try await validRecord(client: PeerControlPlaneClient(endpoint: endpoint))
        try await PeerControlPlaneClient(endpoint: endpoint).withdrawMember(
            hostCredential: current.hostCredential.credential,
            hostID: hostID,
            personID: personID
        )
    }

    func sendHostedPush(
        event: RemoteNotificationEventDTO,
        registrationID: String,
        playsSound: Bool,
        soundName: String? = nil,
        badge: Int? = nil
    ) async -> RemoteAPNSDeliveryResult {
        guard let endpoint, !endpoint.isLoopback else {
            return RemoteAPNSDeliveryResult(
                statusCode: nil,
                reason: "Hosted push is unavailable for a loopback service.",
                apnsID: nil
            )
        }
        do {
            let brokerVersion = await notificationProtocolVersion(of: endpoint)
            guard RemoteNotificationBrokerCompatibility.delivers(event.kind, brokerVersion: brokerVersion) else {
                return RemoteAPNSDeliveryResult(
                    statusCode: nil,
                    reason: "The hosted service does not deliver this kind of alert yet.",
                    apnsID: nil
                )
            }
            let current = try await validRecord(client: PeerControlPlaneClient(endpoint: endpoint))
            let result = try await PeerControlPlaneClient(endpoint: endpoint).sendHostedPush(
                hostCredential: current.hostCredential.credential,
                payload: RemoteHostedPushEnvelope(
                    registrationID: registrationID,
                    playsSound: playsSound,
                    soundName: RemoteNotificationBrokerCompatibility.themeSoundName(
                        soundName, forBrokerVersion: brokerVersion
                    ),
                    badge: brokerVersion >= RemoteNotificationBrokerCompatibility.workroomVersion ? badge : nil,
                    event: RemoteNotificationBrokerCompatibility.payload(event, forBrokerVersion: brokerVersion)
                )
            )
            return RemoteAPNSDeliveryResult(
                statusCode: result.statusCode,
                reason: result.reason,
                apnsID: result.apnsID
            )
        } catch {
            return Self.notificationDeliveryFailure(error, operation: .push)
        }
    }

    func sendHostedRetraction(
        retraction: RemoteNotificationRetractionDTO,
        registrationID: String
    ) async -> RemoteAPNSDeliveryResult {
        guard let endpoint, !endpoint.isLoopback else {
            return .init(
                statusCode: nil,
                reason: "Hosted push is unavailable for a loopback service.",
                apnsID: nil
            )
        }
        do {
            let current = try await validRecord(client: PeerControlPlaneClient(endpoint: endpoint))
            let result = try await PeerControlPlaneClient(endpoint: endpoint)
                .sendHostedPushRetraction(
                    hostCredential: current.hostCredential.credential,
                    payload: RemoteHostedRetractionEnvelope(
                        registrationID: registrationID,
                        retraction: retraction
                    )
                )
            return .init(
                statusCode: result.statusCode,
                reason: result.reason,
                apnsID: result.apnsID
            )
        } catch {
            return Self.notificationDeliveryFailure(error, operation: .retraction)
        }
    }

    enum HostedNotificationOperation {
        case push
        case retraction

        var unavailableReason: String {
            switch self {
            case .push: "Hosted push broker was unavailable."
            case .retraction: "Hosted retraction broker was unavailable."
            }
        }

        var refusedReason: String {
            switch self {
            case .push: "Hosted push broker refused the request."
            case .retraction: "Hosted retraction broker refused the request."
            }
        }
    }

    static func notificationDeliveryFailure(
        _ error: Error,
        operation: HostedNotificationOperation
    ) -> RemoteAPNSDeliveryResult {
        if let peerError = error as? PeerControlPlaneError,
           case .rejected(let status, let code) = peerError {
            return .init(
                statusCode: status,
                reason: operation.refusedReason,
                apnsID: nil,
                failureCode: code
            )
        }
        return .init(
            statusCode: nil,
            reason: operation.unavailableReason,
            apnsID: nil,
            failureCode: errorCode(error)
        )
    }

    func revokeDevice(deviceID: String) {
        Task { [weak self] in
            await self?.revokeDeviceNow(deviceID: deviceID)
        }
    }

    func revokeDeviceImmediately(deviceID: String) async {
        await revokeDeviceNow(deviceID: deviceID)
    }

    private func connect(targetPort: UInt16, generation: Int) async {
        guard let endpoint else { return }
        do {
            let current = try await validRecord(client: PeerControlPlaneClient(endpoint: endpoint))
            try await flushPendingRevocations(current: current)
            guard generation == lifecycleGeneration, desiredPort == targetPort else { return }
            let credential = try current.hostCredential.credential.withValue {
                try PeerRendezvousCredential($0)
            }
            let listener = PeerHostedHostListener(
                endpoint: endpoint.rendezvousEndpoint,
                hostID: hostID,
                credential: credential,
                targetPort: targetPort,
                tlsTargetPort: tlsTargetPort
            )
            try await listener.start()
            guard generation == lifecycleGeneration, desiredPort == targetPort else {
                await listener.stop()
                return
            }
            self.listener = listener
            retryAttempt = 0
            state = .ready
            journalConnection(connected: true)
            listenerEventsTask = Task { [weak self] in
                for await event in listener.events {
                    await self?.handle(event, listener: listener, generation: generation)
                }
            }
            scheduleMaintenance(generation: generation, targetPort: targetPort)
        } catch is CancellationError {
            return
        } catch {
            guard generation == lifecycleGeneration else { return }
            if await reauthorizeDevelopmentIfNeeded(
                after: error,
                targetPort: targetPort,
                generation: generation
            ) {
                return
            }
            let code = Self.errorCode(error)
            ThreadingLogger.remote.error(
                "Hosted remote connection failed code=\(code, privacy: .public)"
            )
            journalConnection(connected: false, reason: code)
            state = Self.requiresSignIn(error) ? .signInRequired : .unavailable("service")
            if !Self.requiresSignIn(error) { scheduleReconnect(generation: generation) }
        }
    }

    /// Records the control connection coming and going in the durable event log and in the
    /// share-safe diagnostic journal a phone's report is joined with. Hosted Direct failing is
    /// otherwise visible only in the live unified log, which is how a Mac that stayed unreachable
    /// for hours left no trace a report could show.
    private func journalConnection(connected: Bool, reason: String? = nil) {
        guard journaledConnection != connected else { return }
        journaledConnection = connected
        let transport = RemoteHostEndpointKind.hosted.rawValue
        if connected {
            MacRemoteDiagnostics.record(.relayConnected, fields: [.transport: transport])
            EventLog.shared.record(.remote, "Remote transport connected", [
                "transport": transport,
            ])
        } else {
            let reason = reason ?? "unknown"
            MacRemoteDiagnostics.record(
                .relayFailed,
                level: .warning,
                fields: [.transport: transport, .reason: reason]
            )
            EventLog.shared.record(.remote, "Remote transport unavailable", [
                "transport": transport,
                "reason": reason,
            ])
        }
    }

    private func handle(
        _ event: PeerHostedHostEvent,
        listener: PeerHostedHostListener,
        generation: Int
    ) async {
        guard generation == lifecycleGeneration, self.listener === listener else { return }
        switch event {
        case .ready:
            state = .ready
        case .sessionConnected(_, _, let route):
            ThreadingLogger.remote.info(
                "Hosted remote session connected relay=\(route?.usesRelay ?? false, privacy: .public)"
            )
        case .sessionClosed:
            break
        case .sessionFailed(_, let reason):
            ThreadingLogger.remote.error(
                "Hosted remote session failed reason=\(reason.rawValue, privacy: .public)"
            )
        case .listenerFailed(let reason):
            ThreadingLogger.remote.error(
                "Hosted remote listener failed reason=\(reason.rawValue, privacy: .public)"
            )
            journalConnection(connected: false, reason: reason.rawValue)
            self.listener = nil
            listenerEventsTask = nil
            maintenanceTask?.cancel()
            maintenanceTask = nil
            state = reason == .unauthorized ? .signInRequired : .unavailable("service")
            if reason != .unauthorized { scheduleReconnect(generation: generation) }
        }
    }

    /// What notification schema the bound broker admits, cached per service.
    ///
    /// A failed probe is cached as `0` deliberately. That is the conservative answer — send the
    /// older, universally accepted shape — so an unreachable `/health` costs a field nothing
    /// reads rather than a probe on every push, and it corrects itself within the lifetime.
    /// Two services exist, so the map is bounded by the environment switch.
    private func notificationProtocolVersion(
        of endpoint: PeerControlPlaneServiceEndpoint
    ) async -> Int {
        let now = ProcessInfo.processInfo.systemUptime
        if let known = brokerNotificationProtocols[endpoint.baseURL],
           now - known.checkedAtUptime < RemoteHostedServiceDefaults.brokerCapabilityLifetime,
           now >= known.checkedAtUptime {
            return known.version
        }
        let version = (try? await PeerControlPlaneClient(endpoint: endpoint)
            .notificationProtocolVersion()) ?? 0
        brokerNotificationProtocols[endpoint.baseURL] = BrokerNotificationProtocol(
            version: version,
            checkedAtUptime: now
        )
        return version
    }

    private func validRecord(client: PeerControlPlaneClient) async throws
        -> RemoteHostedServiceRecord {
        guard var current = record else { throw PeerControlPlaneError.invalidCredential }
        if current.session.refreshTokenExpiresAt
            <= Date().addingTimeInterval(sessionRenewalLeadTime) {
            current.session = try await validSession(
                current: &current,
                client: client,
                forceRefresh: true
            )
            try persist(current)
        }
        let renewalDate = Date().addingTimeInterval(
            RemoteHostedServiceDefaults.credentialRenewalLeadTime
        )
        if current.hostCredential.expiresAt > renewalDate { return current }

        let session = try await validSession(current: &current, client: client)
        let hostCredential = try await client.enrollHost(
            accessToken: session.accessToken,
            hostID: hostID,
            displayName: hostName
        )
        current.session = session
        current.hostCredential = hostCredential
        try persist(current)
        return current
    }

    private func validSession(
        current: inout RemoteHostedServiceRecord,
        client: PeerControlPlaneClient,
        forceRefresh: Bool = false
    ) async throws -> PeerControlPlaneSession {
        if !forceRefresh,
           current.session.accessTokenExpiresAt > Date().addingTimeInterval(60) {
            return current.session
        }
        let isAnonymous = anonymousAuthentication
            && current.session.accountID == "anon_\(hostID)"
        if current.session.refreshTokenExpiresAt <= Date().addingTimeInterval(60) {
            guard isAnonymous, let secret = try installationSecretStore.load() else {
                throw PeerControlPlaneError.invalidCredential
            }
            let session = try await client.signInAnonymousHost(
                hostID: hostID,
                installationSecret: secret
            )
            current.session = session
            try persist(current)
            return session
        }
        let session: PeerControlPlaneSession
        do {
            session = try await client.refresh(refreshToken: current.session.refreshToken)
        } catch PeerControlPlaneError.rejected(let status, _) where status == 401 && isAnonymous {
            guard let secret = try installationSecretStore.load() else {
                throw PeerControlPlaneError.invalidCredential
            }
            session = try await client.signInAnonymousHost(
                hostID: hostID,
                installationSecret: secret
            )
        }
        current.session = session
        try persist(current)
        return session
    }

    private func revokeDeviceNow(deviceID: String) async {
        if let listener { await listener.disconnect(deviceID: deviceID) }
        guard var current = record else { return }
        if !current.pendingRevokedDeviceIDs.contains(deviceID),
           current.pendingRevokedDeviceIDs.count
            < RemoteHostedServiceDefaults.maximumPendingRevocations {
            current.pendingRevokedDeviceIDs.append(deviceID)
            do {
                try persist(current)
            } catch {
                state = .unavailable("credentials")
                return
            }
        }
        guard let endpoint else { return }
        do {
            current = try await validRecord(client: PeerControlPlaneClient(endpoint: endpoint))
            try await revoke(deviceID: deviceID, current: &current, endpoint: endpoint)
        } catch {
            ThreadingLogger.remote.error(
                "Hosted remote revocation deferred code=\(Self.errorCode(error), privacy: .public)"
            )
        }
    }

    private func flushPendingRevocations(current: RemoteHostedServiceRecord) async throws {
        guard let endpoint else { return }
        var candidate = current
        for deviceID in current.pendingRevokedDeviceIDs {
            try await revoke(deviceID: deviceID, current: &candidate, endpoint: endpoint)
        }
    }

    private func revoke(
        deviceID: String,
        current: inout RemoteHostedServiceRecord,
        endpoint: PeerControlPlaneServiceEndpoint
    ) async throws {
        try await PeerControlPlaneClient(endpoint: endpoint).revokeDeviceCredential(
            hostCredential: current.hostCredential.credential,
            hostID: hostID,
            deviceID: deviceID
        )
        current.pendingRevokedDeviceIDs.removeAll { $0 == deviceID }
        try persist(current)
    }

    private func persist(_ candidate: RemoteHostedServiceRecord) throws {
        do {
            try store.save(candidate)
            record = candidate
            persistenceError = nil
        } catch {
            persistenceError = error.localizedDescription
            throw error
        }
    }

    private func stopConnection(keepingDesiredPort: Bool) {
        connectionTask?.cancel()
        connectionTask = nil
        retryTask?.cancel()
        retryTask = nil
        maintenanceTask?.cancel()
        maintenanceTask = nil
        listenerEventsTask?.cancel()
        listenerEventsTask = nil
        if let listener {
            Task { await listener.stop() }
        }
        listener = nil
        retryAttempt = 0
        if !keepingDesiredPort { desiredPort = nil }
    }

    private func scheduleMaintenance(
        generation: Int,
        targetPort: UInt16,
        retryAfter: TimeInterval? = nil
    ) {
        maintenanceTask?.cancel()
        guard let record else { return }
        let nextDate = min(
            record.session.refreshTokenExpiresAt.addingTimeInterval(
                -sessionRenewalLeadTime
            ),
            record.hostCredential.expiresAt.addingTimeInterval(
                -RemoteHostedServiceDefaults.credentialRenewalLeadTime
            )
        )
        let delay = retryAfter ?? max(1, nextDate.timeIntervalSinceNow)
        maintenanceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self,
                  generation == self.lifecycleGeneration,
                  self.desiredPort == targetPort else { return }
            self.maintenanceTask = nil
            await self.performMaintenance(generation: generation, targetPort: targetPort)
        }
    }

    private func performMaintenance(generation: Int, targetPort: UInt16) async {
        guard let endpoint, let previous = record else { return }
        do {
            let current = try await validRecord(client: PeerControlPlaneClient(endpoint: endpoint))
            guard generation == lifecycleGeneration, desiredPort == targetPort else { return }
            if current.hostCredential != previous.hostCredential {
                start(targetPort: targetPort)
                return
            }
            if listener != nil { state = .ready }
            scheduleMaintenance(generation: generation, targetPort: targetPort)
        } catch is CancellationError {
            return
        } catch {
            guard generation == lifecycleGeneration, desiredPort == targetPort else { return }
            if await reauthorizeDevelopmentIfNeeded(
                after: error,
                targetPort: targetPort,
                generation: generation
            ) {
                return
            }
            let requiresSignIn = Self.requiresSignIn(error)
            state = requiresSignIn ? .signInRequired : .unavailable("service")
            if !requiresSignIn {
                scheduleMaintenance(
                    generation: generation,
                    targetPort: targetPort,
                    retryAfter: RemoteHostedServiceDefaults.maintenanceRetryDelay
                )
            }
        }
    }

    private func scheduleReconnect(generation: Int) {
        guard retryTask == nil, let targetPort = desiredPort else { return }
        retryAttempt = min(retryAttempt + 1, 7)
        let delay = min(
            pow(2, Double(retryAttempt - 1)),
            RemoteHostedServiceDefaults.maximumReconnectDelay
        )
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self,
                  generation == self.lifecycleGeneration,
                  self.desiredPort == targetPort else { return }
            self.retryTask = nil
            self.state = .connecting
            if self.record == nil && self.anonymousAuthentication {
                await self.bootstrapAnonymousHost(targetPort: targetPort, generation: generation)
            } else {
                await self.connect(targetPort: targetPort, generation: generation)
            }
        }
    }

    private func forgetRevokedAppleCredential() {
        guard record?.session.accountID.hasPrefix("anon_") != true else { return }
        lifecycleGeneration &+= 1
        stopConnection(keepingDesiredPort: true)
        do {
            try store.delete()
            record = nil
            persistenceError = nil
            state = desiredPort == nil ? .stopped : .signInRequired
        } catch {
            persistenceError = error.localizedDescription
            state = .unavailable("credentials")
        }
    }

    private func reauthorizeDevelopmentIfNeeded(
        after error: Error,
        targetPort: UInt16,
        generation: Int
    ) async -> Bool {
        guard developmentBrowserAuthentication,
              Self.requiresSignIn(error),
              endpoint?.isLoopback == false,
              generation == lifecycleGeneration,
              desiredPort == targetPort else { return false }
        do {
            try store.delete()
            record = nil
            persistenceError = nil
        } catch {
            persistenceError = error.localizedDescription
            state = .unavailable("credentials")
            return true
        }
        state = .connecting
        await bootstrapDevelopmentBrowserAuthentication(
            targetPort: targetPort,
            generation: generation
        )
        return true
    }

    private static func isValid(
        _ record: RemoteHostedServiceRecord,
        endpoint: PeerControlPlaneServiceEndpoint?,
        hostID: String
    ) -> Bool {
        guard record.version == RemoteHostedServiceDefaults.recordVersion,
              record.endpoint == endpoint?.baseURL,
              record.hostCredential.hostID == hostID,
              record.pendingRevokedDeviceIDs.count
                <= RemoteHostedServiceDefaults.maximumPendingRevocations,
              Set(record.pendingRevokedDeviceIDs).count == record.pendingRevokedDeviceIDs.count
        else { return false }
        return Self.isIdentifier(record.session.accountID)
            && Self.isIdentifier(record.hostCredential.hostID)
            && record.pendingRevokedDeviceIDs.allSatisfy(Self.isIdentifier)
    }

    private static func isIdentifier(_ value: String) -> Bool {
        !value.isEmpty
            && value.utf8.count <= PeerRendezvousBounds.maximumIdentifierBytes
            && value.unicodeScalars.allSatisfy { scalar in
                switch scalar.value {
                case 45, 46, 48...57, 58, 65...90, 95, 97...122: true
                default: false
                }
            }
    }

    private static func defaultStore(
        anonymousAuthentication: Bool,
        developmentBrowserAuthentication: Bool
    ) -> RemoteHostedServicePersisting {
        !AutomatedRun.isUnderway
            ? RemoteHostedServiceKeychainStore(
                account: anonymousAuthentication
                    ? RemoteHostedServiceDefaults.anonymousRecordKeychainAccount
                    : (developmentBrowserAuthentication
                        ? RemoteHostedServiceDefaults.developmentKeychainAccount
                        : RemoteHostedServiceDefaults.keychainAccount)
            )
            : InMemoryRemoteHostedServiceStore()
    }

    /// The controller a build that does not offer Hosted Direct holds.
    ///
    /// No endpoint, so `start` settles on `.notConfigured` without a request, and nothing can
    /// issue a device credential, send a hosted push or mint a hosted pairing link. An in-memory
    /// store avoids reading any saved hosted credential. Both development authentication switches
    /// are forced off because this controller does not speak to the service.
    /// See `BuildChannel.offersHostedDirect`.
    static func notOffered() -> RemoteHostedServiceController {
        RemoteHostedServiceController(
            store: InMemoryRemoteHostedServiceStore(),
            endpoint: nil,
            localDevelopmentAuthentication: false,
            developmentBrowserAuthentication: false,
            anonymousAuthentication: false
        )
    }

    static func configuredEndpoint(
        preferredEnvironment: RemoteHostedServiceEnvironment = .production,
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> PeerControlPlaneServiceEndpoint? {
        // UI scenarios run the shipping app without loading XCTest into it. Their disposable
        // home does not isolate Keychain or inherited service configuration. A remote fixture
        // must inject its endpoint explicitly instead of reaching a real hosted service.
        guard !AutomatedRun.isUnderway(environment: environment, isHostedTest: false) else {
            return nil
        }
#if DEBUG || THREADING_INTERNAL
        if let override = environment["THREADING_CONTROL_PLANE_URL"],
           let url = URL(string: override) {
            return try? PeerControlPlaneServiceEndpoint(url)
        }
        if preferredEnvironment == .development {
            return try? PeerControlPlaneServiceEndpoint(
                RemoteHostedServiceEnvironment.developmentServiceURL
            )
        }
#endif
        guard let value = bundle.object(forInfoDictionaryKey: "ThreadingControlPlaneURL") as? String,
              let url = URL(string: value) else { return nil }
        return try? PeerControlPlaneServiceEndpoint(url)
    }

    static func hasConfiguredEndpointOverride(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
#if DEBUG || THREADING_INTERNAL
        guard let override = environment["THREADING_CONTROL_PLANE_URL"],
              let url = URL(string: override) else { return false }
        return (try? PeerControlPlaneServiceEndpoint(url)) != nil
#else
        return false
#endif
    }

    private static func configuredLocalDevelopmentAuthentication(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
#if DEBUG || THREADING_INTERNAL
        environment["THREADING_CONTROL_PLANE_LOCAL_AUTH"] == "1"
#else
        false
#endif
    }

    private static func configuredDevelopmentBrowserAuthentication(
        endpoint: PeerControlPlaneServiceEndpoint?
    ) -> Bool {
#if DEBUG || THREADING_INTERNAL
        endpoint?.baseURL.host?.lowercased() == "dev.remote.threading.codes"
#else
        false
#endif
    }

    private static func developmentCodeVerifier() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw PeerControlPlaneError.transport("entropy")
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func sha256(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func requiresSignIn(_ error: Error) -> Bool {
        if error as? PeerControlPlaneError == .invalidCredential { return true }
        if case .rejected(let status, _) = error as? PeerControlPlaneError, status == 401 {
            return true
        }
        return false
    }

    static func errorCode(_ error: Error) -> String {
        if let rendezvous = error as? PeerRendezvousError {
            return rendezvous.diagnosticCode
        }
        return switch error as? PeerControlPlaneError {
        case .invalidCredential: "credential"
        case .rejected(let status, _): "http_\(status)"
        case .transport: "network"
        case .responseTooLarge: "response_size"
        case .invalidEndpoint: "endpoint"
        case .invalidRequest: "request"
        case .invalidResponse: "response"
        case nil: "other"
        }
    }
}

private struct RemoteHostedPushEnvelope: Encodable, Sendable {
    let registrationID: String
    let playsSound: Bool
    let soundName: String?
    /// The app icon's number after this alert. Nil leaves the key out, as an older broker needs.
    let badge: Int?
    let event: RemoteNotificationEventDTO
}

private struct RemoteHostedRetractionEnvelope: Encodable, Sendable {
    let registrationID: String
    let retraction: RemoteNotificationRetractionDTO
}
