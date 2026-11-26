import CryptoKit
import Foundation
import ThreadingController
import ThreadingRemoteKit

/// Session-scoped notification fan-out.
///
/// A live events socket gives an open phone an immediate event. The hosted APNs broker covers
/// suspension and backgrounding; an explicit Mac-local sender remains a development override.
/// Both paths receive the same bounded DTO and the phone deduplicates by its stable event id.
@MainActor
final class RemoteNotificationService {

    static let shared: RemoteNotificationService = {
        let store: RemoteNotificationSubscriptionPersisting =
            NSClassFromString("XCTestCase") == nil
                ? RemoteNotificationSubscriptionKeychainStore()
                : InMemoryRemoteNotificationSubscriptionStore()
        let service = RemoteNotificationService(
            subscriptionStore: store,
            localPushSender: RemoteAPNSPushSender.fromEnvironment(),
            recordsPersistenceDiagnostics: true
        )
        service.mirrorInviteIsCurrent = { PhoneMirrorCoordinator.shared.isInviteCurrent(eventID: $0) }
        if NSClassFromString("XCTestCase") == nil {
            // After `shared` exists: the watcher's first look asks it for subscriptions.
            Task { @MainActor in SystemDialogWatcher.shared.start() }
        }
        return service
    }()

    enum RequestedDeliveryResult: Equatable {
        case delivered(recipient: String)
        case unavailable(reason: String)
    }

    enum RegistrationResult: Equatable {
        case registered(RemoteNotificationRegistrationResponseDTO)
        case invalid
        case persistenceUnavailable
    }

    private enum RequestedRecipient: Equatable {
        case requester
        case owner
        case everyone
        case memberID(String)
        case named(String)

        init(_ rawValue: String?) {
            let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let normalized = trimmed.lowercased()
            switch normalized {
            case "", "requester", "me": self = .requester
            case "owner": self = .owner
            case "everyone", "all": self = .everyone
            default:
                if normalized.hasPrefix("member:") {
                    self = .memberID(String(normalized.dropFirst("member:".count)))
                } else {
                    self = .named(trimmed)
                }
            }
        }
    }

    private struct Subscription {
        let deviceID: String
        let deviceToken: String
        let hostedRegistrationID: String?
        let hostedServiceURL: String?
        let environment: RemoteAPNSPushSender.Environment
        let authorization: RemoteAuthorization
        let enabledKinds: Set<RemoteNotificationKind>
        let soundEnabledKinds: Set<RemoteNotificationKind>
        let capabilities: Set<RemoteNotificationCapability>
        let includesResponsePreviews: Bool
        let themeSoundNames: [String: String]
        /// Nil hears every kind of workroom news: the phone registered before the choice existed.
        let workroomEvents: Set<RemoteWorkroomNotificationEvent>?

        func hears(_ event: RemoteWorkroomNotificationEvent) -> Bool {
            workroomEvents?.contains(event) ?? true
        }
    }

    private struct DeliverySummary {
        enum PushBlock: Equatable {
            case none
            case providerUnavailable
            case serviceMismatch
            case noRegistration
        }

        let liveRecipients: Int
        let pushTargets: Int
        let pushBlock: PushBlock

        var isReachable: Bool { liveRecipients > 0 || pushTargets > 0 }

        var requestedDeliveryFailureReason: String {
            switch pushBlock {
            case .providerUnavailable:
                return "The hosted push provider is unavailable, and no opted-in phone is "
                    + "connected live."
            case .serviceMismatch:
                return "The phone’s push registration belongs to another hosted service. Open "
                    + "Threading on the phone to refresh it."
            case .none, .noRegistration:
                return "No opted-in phone has a live connection or usable push registration. "
                    + "Open Threading on the phone to refresh notification delivery."
            }
        }
    }

    private var subscriptions: [RemoteNotificationSubscriptionKey: Subscription] = [:]
    private var persistedSubscriptions: [
        RemoteNotificationSubscriptionKey: RemoteNotificationSubscriptionRecord
    ] = [:]
    typealias HostedPushSender = @MainActor (
        RemoteNotificationEventDTO,
        String,
        Bool
    ) async -> RemoteAPNSDeliveryResult
    typealias HostedThemePushSender = @MainActor (
        RemoteNotificationEventDTO, String, Bool, String?
    ) async -> RemoteAPNSDeliveryResult
    /// Sends one alert that also sets the app icon's badge. Only a broker that knows badges is
    /// given one; see `RemoteNotificationBrokerCompatibility`.
    typealias HostedBadgePushSender = @MainActor (
        RemoteNotificationEventDTO, String, Bool, Int
    ) async -> RemoteAPNSDeliveryResult
    typealias HostedRetractionSender = @MainActor (
        RemoteNotificationRetractionDTO,
        String
    ) async -> RemoteAPNSDeliveryResult

    private let subscriptionStore: RemoteNotificationSubscriptionPersisting
    private let localPushSender: RemoteAPNSPushSender?
    private let recordsPersistenceDiagnostics: Bool
    private var hostedPushSender: HostedThemePushSender?
    private var hostedBadgePushSender: HostedBadgePushSender?
    private var hostedRetractionSender: HostedRetractionSender?
    private var hostedPushAvailability: (@MainActor () -> Bool)?
    private var hostedPushServiceURL: (@MainActor () -> URL?)?
    /// Whether a queued Mirror invite still applies. The mirror coordinator owns invites; the
    /// push path asks it once more just before network I/O, the way it asks the response
    /// coordinator about an answered question.
    var mirrorInviteIsCurrent: (@MainActor (String) -> Bool)?
    private let observations = AppEventObservations()
    private var announcedGuestShares: Set<String> = []
    private var currentActorBySession: [SessionID: RemoteNotificationInteractionActor] = [:]
    private struct ForegroundConnectionState {
        let participantID: RemoteNotificationParticipantID
        var count: Int
    }
    private var foregroundConnections: [
        RemoteNotificationSubscriptionKey: ForegroundConnectionState
    ] = [:]
    private var turnParticipantBySession: [
        SessionID: (generation: UInt64, participantID: RemoteNotificationParticipantID)
    ] = [:]
    private lazy var notificationActivity = RemoteNotificationParticipantActivitySource {
        AppSettings.shared.remoteNotificationMacActivityWindow.seconds
    }
    private lazy var turnDeliveryCoordinator = RemoteTurnNotificationDeliveryCoordinator(
        clock: SystemRemoteTurnNotificationClock(),
        scheduler: SystemRemoteTurnNotificationScheduler(),
        activity: notificationActivity,
        targetSource: { [weak self] sessionID, participantID in
            self?.turnCompletionTargets(sessionID: sessionID, participantID: participantID) ?? []
        },
        generationSource: { sessionID in
            CompletedTurnSnapshotStore.shared.currentGeneration(sessionID: sessionID)
        },
        liveSink: { [weak self] event, target in
            self?.sendLiveTurnCompletion(event, to: target) ?? 0
        },
        pushSink: { [weak self] event, target, completion in
            self?.sendNotificationPush(
                event, to: target.identity,
                previewConsent: target.includesResponsePreviews, completion: completion
            )
        },
        retractionSink: { [weak self] retraction, target, live, background in
            self?.sendRetraction(retraction, to: target.identity, live: live, background: background)
        },
        diagnosticSink: { [weak self] phase, context, target, fields in
            self?.recordTurnDeliveryDiagnostic(
                phase: phase,
                context: context,
                target: target,
                fields: fields
            )
        }
    )
    private lazy var responseDeliveryCoordinator = RemoteResponseNotificationCoordinator(
        clock: SystemRemoteTurnNotificationClock(),
        scheduler: SystemRemoteTurnNotificationScheduler(),
        activity: notificationActivity,
        isAuthorized: { [weak self] event, target in
            self?.responseTargetIsAuthorized(event, target: target) == true
        },
        liveSink: { event, target in
            _ = RemoteSessionMirrorRegistry.shared.broadcastNotification(event) { authorization, deviceID in
                authorization.shareID == target.shareID && deviceID == target.deviceID
            }
        },
        pushSink: { [weak self] event, target, completion in
            guard let self else {
                completion(.init(accepted: false, statusCode: nil, providerTrace: nil))
                return
            }
            self.sendNotificationPush(event, to: target, completion: completion)
        },
        retractionSink: { [weak self] retraction, target, background in
            guard let self else { return }
            self.sendRetraction(retraction, to: target, live: true, background: background)
        },
        diagnosticSink: { context, target, fields in
            var fields = fields
            fields[.trace] = context.eventID
            fields[.host] = Self.diagnosticID(context.hostID, prefix: "peer")
            fields[.session] = Self.diagnosticID(context.sessionID, prefix: "session")
            fields[.kind] = context.kind.rawValue
            fields[.peer] = Self.diagnosticID(target.deviceID, prefix: "device")
            MacRemoteDiagnostics.record(.notificationDeliveryTransition, fields: fields)
        }
    )

    private(set) var persistenceError: String?
    private var persistenceWritesBlocked = false

    init(
        subscriptionStore: RemoteNotificationSubscriptionPersisting,
        localPushSender: RemoteAPNSPushSender? = nil,
        recordsPersistenceDiagnostics: Bool = false
    ) {
        self.subscriptionStore = subscriptionStore
        self.localPushSender = localPushSender
        self.recordsPersistenceDiagnostics = recordsPersistenceDiagnostics
        do {
            let restored = try subscriptionStore.load()
            persistedSubscriptions = Dictionary(
                restored.map { ($0.key, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            ThreadingLogger.remote.info(
                "Remote notification registrations restored count=\(restored.count, privacy: .public)"
            )
        } catch {
            persistenceError = error.localizedDescription
            persistenceWritesBlocked = true
            ThreadingLogger.remote.error(
                "Remote notification persistence failed stage=load error=\(error.localizedDescription, privacy: .private(mask: .hash))"
            )
            recordPersistenceDiagnostic(stage: "load")
        }
        // Preserve event order: a Mac interaction that follows a completion must see and cancel
        // its deferral, never overtake completion classification through an extra unstructured
        // task. AppEventObservations already delivers this handler on the main actor.
        observations.observe(SessionRuntimeDidChange.self) { [weak self] event in
            self?.runtimeChanged(event)
        }
        observations.observe(TerminalSessionDidEnd.self) { [weak self] event in
            self?.responseDeliveryCoordinator.resolve(sessionID: event.sessionID.uuidString)
            self?.currentActorBySession[event.sessionID] = nil
            self?.turnParticipantBySession[event.sessionID] = nil
            CompletedTurnSnapshotStore.shared.remove(sessionID: event.sessionID)
        }
    }

    var supportsPush: Bool {
        localPushSender != nil || (hostedPushAvailability?() == true && hostedPushSender != nil)
    }

    var activeSubscriptionCount: Int { subscriptions.count }

    /// Rebinds durable device preferences to the capability stores that are authoritative for
    /// this Remote Access lifetime. Orphans remain inert even if their best-effort cleanup fails.
    @discardableResult
    func activate(authorizations: [RemoteAuthorization]) -> Int {
        let previouslyActiveKeys = Set(subscriptions.keys)
        var current: [RemoteNotificationSubscriptionKey: RemoteAuthorization] = [:]
        for authorization in authorizations where !authorization.isExpired {
            guard let deviceID = authorization.boundDeviceID else { continue }
            current[RemoteNotificationSubscriptionKey(
                shareID: authorization.shareID,
                deviceID: deviceID
            )] = authorization
        }

        subscriptions = persistedSubscriptions.reduce(into: [:]) { result, entry in
            guard let authorization = current[entry.key],
                  let subscription = Self.subscription(
                      from: entry.value,
                      authorization: authorization
                  ) else { return }
            result[entry.key] = subscription
        }
        synchronizeForegroundActivity(
            removed: previouslyActiveKeys.subtracting(subscriptions.keys),
            added: Set(subscriptions.keys).subtracting(previouslyActiveKeys)
        )

        let validPersisted = persistedSubscriptions.filter { current[$0.key] != nil }
        if validPersisted.count != persistedSubscriptions.count, !persistenceWritesBlocked {
            do {
                try subscriptionStore.save(Self.sortedRecords(validPersisted.values))
                persistedSubscriptions = validPersisted
                persistenceError = nil
            } catch {
                recordPersistenceFailure(error, stage: "prune")
            }
        }
        ThreadingLogger.remote.info(
            "Remote notification registrations activated count=\(self.subscriptions.count, privacy: .public)"
        )
        return subscriptions.count
    }

    func configureHostedPushSender(
        serviceURL: @escaping @MainActor () -> URL?,
        isAvailable: @escaping @MainActor () -> Bool,
        send: @escaping HostedPushSender
    ) {
        hostedPushServiceURL = serviceURL
        hostedPushAvailability = isAvailable
        hostedPushSender = { event, registration, sound, _ in await send(event, registration, sound) }
        responseDeliveryCoordinator.transportChanged()
    }

    func configureHostedThemePushSender(
        serviceURL: @escaping @MainActor () -> URL?,
        isAvailable: @escaping @MainActor () -> Bool,
        send: @escaping HostedThemePushSender
    ) {
        hostedPushServiceURL = serviceURL
        hostedPushAvailability = isAvailable
        hostedPushSender = send
        responseDeliveryCoordinator.transportChanged()
    }

    func configureHostedBadgePushSender(_ send: @escaping HostedBadgePushSender) {
        hostedBadgePushSender = send
    }

    /// Linked Workroom news for one person who answers in the app. It goes to that person's
    /// memberships alone, and only to the devices where they chose to hear this kind of news —
    /// live to an open phone, and as a push carrying their waiting count as the badge otherwise.
    /// Only news that waits on them may sound. `sparing` names the devices of whoever wrote it,
    /// which would only hear their own words back. Returns how many devices it reached.
    @discardableResult
    func deliverWorkroom(_ event: RemoteNotificationEventDTO, person: WorkroomPersonID, badge: Int,
                         news: RemoteWorkroomNotificationEvent, sparing writer: Set<String> = []) -> Int {
        let summary = deliverIndependentEvent(event, badge: badge, allowsSound: news.mayPlaySound) {
            $0.authorization.scope.workroomPerson == person && $0.hears(news) && !writer.contains($0.deviceID)
        }
        return summary.liveRecipients + summary.pushTargets
    }

    /// How a workroom person's devices would hear their news now: how many registered for it, how
    /// many of those a push can reach while the app is closed, and which kinds of news at least
    /// one of them turned off. The chat's Workroom pane says it beside the person.
    func workroomReach(person: WorkroomPersonID) -> WorkroomNotificationReach {
        let registered = subscriptions.values.filter {
            $0.authorization.scope.workroomPerson == person && $0.enabledKinds.contains(.workroom)
        }
        let activeHostedServiceURL = RemoteNotificationSubscriptionDefaults
            .normalizedHostedServiceURL(hostedPushServiceURL?())
        let pushable = registered.filter {
            localPushSender != nil || ($0.hostedRegistrationID != nil
                && Self.hostedRegistration(serviceURL: $0.hostedServiceURL, belongsTo: activeHostedServiceURL))
        }
        let silenced = RemoteWorkroomNotificationEvent.known.filter { event in
            !registered.isEmpty && registered.allSatisfy { !$0.hears(event) }
        }
        return WorkroomNotificationReach(devices: registered.count, pushable: supportsPush ? pushable.count : 0,
                                         silenced: silenced)
    }

    /// A Linked Workroom message for the owner — the person wrote to them, or the agent brought
    /// them in — goes to the owner's paired phones that opened their Linked Workroom to it. The
    /// message is the body only on a phone that consented to previews; any other gets
    /// `withoutPreview`. `sparing` names the devices of whoever wrote it. No badge: the icon count
    /// is the participant's.
    @discardableResult
    func deliverWorkroomToOwner(_ event: RemoteNotificationEventDTO,
                                withoutPreview: RemoteNotificationEventDTO,
                                sparing writer: Set<String> = []) -> Int {
        func owner(_ subscription: Subscription) -> Bool {
            subscription.authorization.principal == .ownerDevice && subscription.authorization.scope == .allSessions
                && !writer.contains(subscription.deviceID)
        }
        let previewed = deliverIndependentEvent(event) { owner($0) && $0.includesResponsePreviews }
        let plain = deliverIndependentEvent(withoutPreview) { owner($0) && !$0.includesResponsePreviews }
        return previewed.liveRecipients + previewed.pushTargets + plain.liveRecipients + plain.pushTargets
    }

    func configureHostedRetractionSender(_ send: @escaping HostedRetractionSender) {
        hostedRetractionSender = send
    }

    func recordOwnerInteraction(sessionID: SessionID) {
        currentActorBySession[sessionID] = .owner
        turnDeliveryCoordinator.participantInteracted(.owner, source: "acceptedInteraction")
    }

    /// Application activity is process-local and deliberately ephemeral. It answers only whether
    /// an automatic owner state alert needs another device; it is not identity, authorization or a
    /// durable presence heartbeat.
    func setMacApplicationActive(_ isActive: Bool) {
        turnDeliveryCoordinator.setMacApplicationActive(isActive)
        responseDeliveryCoordinator.presenceChanged()
    }

    func recordMacInteraction(
        at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        turnDeliveryCoordinator.macInteracted(at: uptime)
    }

    /// Installs the probe that says how long ago this Mac was last used, in any application.
    func configureMacInputAge(_ probe: @escaping @MainActor () -> TimeInterval?) {
        notificationActivity.systemInputAge = probe
    }

    /// Whether the owner is using this Mac now: input within **Quiet while you use this Mac**,
    /// with the screen unlocked, the display awake and this login session in front. The same
    /// answer that defers the owner's phone alerts tells keyvault where to ask first (the approvals
    /// socket's `presence`); with that setting off it is always no.
    func ownerIsUsingMac(nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        notificationActivity.macDeadline(nowUptime: nowUptime) != nil
    }

    /// The screen locked or unlocked, the display slept or woke, or the login session moved.
    func setMacAvailable(_ isAvailable: Bool) {
        if isAvailable {
            turnDeliveryCoordinator.macBecameAvailable()
        } else {
            turnDeliveryCoordinator.macBecameUnavailable()
        }
        responseDeliveryCoordinator.presenceChanged()
    }

    /// The application came to the front, with `sessionID` on screen if any chat is.
    ///
    /// Deliberately not `recordMacInteraction`: activation is presence, not an answer for every
    /// chat this Mac holds. Only the visible one has been seen. See
    /// `RemoteTurnNotificationDeliveryCoordinator.macBecameActive(at:viewing:)`.
    func macApplicationBecameActive(
        viewing sessionID: SessionID?,
        at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        turnDeliveryCoordinator.macBecameActive(at: uptime, viewing: sessionID)
        responseDeliveryCoordinator.presenceChanged()
    }

    func recordInteraction(
        sessionID: SessionID,
        authorization: RemoteAuthorization
    ) {
        if let member = authorization.member {
            currentActorBySession[sessionID] = .member(
                id: member.id,
                name: member.displayName
            )
        } else {
            currentActorBySession[sessionID] = .owner
        }
        let actor = currentActorBySession[sessionID] ?? .owner
        turnDeliveryCoordinator.participantInteracted(
            actor.notificationParticipantID,
            source: "acceptedRemoteInteraction"
        )
    }

    func foregroundDeviceAttached(
        shareID: String,
        participantID: RemoteNotificationParticipantID,
        deviceID: String
    ) {
        let key = RemoteNotificationSubscriptionKey(
            shareID: shareID,
            deviceID: deviceID
        )
        defer { responseDeliveryCoordinator.presenceChanged() }
        let existing = foregroundConnections[key]
        foregroundConnections[key] = ForegroundConnectionState(
            participantID: participantID,
            count: (existing?.count ?? 0) + 1
        )
        if existing == nil, subscriptions[key] != nil {
            turnDeliveryCoordinator.foregroundDeviceAttached(
                participantID: participantID,
                deviceID: deviceID
            )
        }
    }

    func foregroundDeviceDetached(
        shareID: String,
        participantID: RemoteNotificationParticipantID,
        deviceID: String
    ) {
        let key = RemoteNotificationSubscriptionKey(
            shareID: shareID,
            deviceID: deviceID
        )
        guard let existing = foregroundConnections[key] else { return }
        defer { responseDeliveryCoordinator.presenceChanged() }
        if existing.count > 1 {
            foregroundConnections[key] = ForegroundConnectionState(
                participantID: existing.participantID,
                count: existing.count - 1
            )
        } else {
            foregroundConnections[key] = nil
            if subscriptions[key] != nil {
                turnDeliveryCoordinator.foregroundDeviceDetached(
                    participantID: participantID,
                    deviceID: deviceID
                )
            }
        }
    }

    /// The accepted speaker's stable identity, independent of notification registration.
    func clipboardParticipantID(for sessionID: SessionID) -> String {
        switch currentActorBySession[sessionID] ?? .owner {
        case .owner: RemoteCollaborationParticipantDTO.ownerID
        case .member(let id, _): id
        }
    }

    /// Whether the requested recipient set includes the Mac owner, independently of whether any
    /// phone is registered. Local delivery uses this before posting on the owner's Mac so a guest
    /// saying “notify me” cannot accidentally alert somebody else.
    func requestedRecipientIncludesOwner(
        sessionID: SessionID,
        recipient rawRecipient: String?
    ) -> Bool {
        switch RequestedRecipient(rawRecipient) {
        case .owner, .everyone:
            return true
        case .requester:
            return (currentActorBySession[sessionID] ?? .owner) == .owner
        case .memberID, .named:
            return false
        }
    }

    /// Members of this chat who could receive a requested notification now, by display name.
    ///
    /// The owner is not among them: every chat has one, so a chooser offers the owner itself.
    func requestedRecipientMemberNames(for sessionID: SessionID) -> [String] {
        let available = matchingSubscriptions(kind: .agentMessage) {
            $0.authorization.scope.covers(sessionID)
        }
        let names = Set(available.compactMap { $0.authorization.member?.displayName })
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func register(
        _ registration: RemoteNotificationRegistrationDTO,
        deviceID: String,
        authorization: RemoteAuthorization
    ) -> RegistrationResult {
        let deviceToken = registration.deviceToken.lowercased()
        let enabledKinds = Set(registration.enabledKinds)
        let soundEnabledKinds = Set(
            registration.soundEnabledKinds ?? registration.enabledKinds
        )
        let capabilities = Set(registration.capabilities ?? [])
        let includesResponsePreviews = registration.includesResponsePreviews ?? false
        let themeSoundNames = registration.themeSoundNames ?? [:]
        // A kind this build does not know is one the phone wants and this Mac never sends.
        let workroomEvents = registration.workroomEvents.map {
            Set($0.filter { RemoteWorkroomNotificationEvent.known.contains($0) })
        }
        let activeHostedServiceURL = RemoteNotificationSubscriptionDefaults
            .normalizedHostedServiceURL(hostedPushServiceURL?())
        let previous = persistedSubscriptions[RemoteNotificationSubscriptionKey(
            shareID: authorization.shareID,
            deviceID: deviceID
        )]
        let retainedHostedRegistrationID: String?
        if registration.preserveHostedRegistration == true,
           registration.hostedRegistrationID == nil,
           let previous,
           previous.deviceToken == deviceToken,
           previous.environment == registration.environment,
           previous.hostedServiceURL != nil,
           previous.hostedServiceURL == activeHostedServiceURL {
            retainedHostedRegistrationID = previous.hostedRegistrationID
        } else {
            retainedHostedRegistrationID = nil
        }
        let hostedRegistrationID = registration.hostedRegistrationID
            ?? retainedHostedRegistrationID
        guard let environment = RemoteAPNSPushSender.Environment(
            rawValue: registration.environment.rawValue
        ), !authorization.isExpired,
           !(registration.preserveHostedRegistration == true
             && registration.hostedRegistrationID != nil),
           authorization.boundDeviceID == deviceID,
           RemoteInboundPolicy.normalizedDeviceID(deviceID) == deviceID,
           RemoteNotificationSubscriptionDefaults.acceptsDeviceToken(deviceToken),
           RemoteNotificationSubscriptionDefaults.acceptsHostedRegistrationID(
               hostedRegistrationID
           ),
           enabledKinds.count == registration.enabledKinds.count,
           capabilities.count == (registration.capabilities ?? []).count,
           !includesResponsePreviews || capabilities.contains(.turnCompletionPreview),
           soundEnabledKinds.isSubset(of: enabledKinds),
           RemoteThemeSound.acceptsReceipts(themeSoundNames) else {
            return .invalid
        }

        let record = RemoteNotificationSubscriptionRecord(
            shareID: authorization.shareID,
            deviceID: deviceID,
            deviceToken: deviceToken,
            hostedRegistrationID: hostedRegistrationID,
            hostedServiceURL: hostedRegistrationID == nil
                ? nil
                : activeHostedServiceURL,
            environment: registration.environment,
            enabledKinds: enabledKinds.sorted { $0.rawValue < $1.rawValue },
            soundEnabledKinds: soundEnabledKinds.sorted { $0.rawValue < $1.rawValue },
            capabilities: capabilities.sorted { $0.rawValue < $1.rawValue },
            includesResponsePreviews: includesResponsePreviews,
            themeSoundNames: themeSoundNames,
            workroomEvents: workroomEvents?.sorted { $0.rawValue < $1.rawValue }
        )
        guard RemoteNotificationSubscriptionDefaults.isValid([record]),
              !persistenceWritesBlocked else {
            return persistenceWritesBlocked ? .persistenceUnavailable : .invalid
        }
        var candidate = persistedSubscriptions
        guard candidate[record.key] != nil
                || candidate.count < RemoteNotificationSubscriptionDefaults.maximumSubscriptions
        else {
            return .persistenceUnavailable
        }
        candidate[record.key] = record
        do {
            try subscriptionStore.save(Self.sortedRecords(candidate.values))
            persistenceError = nil
        } catch {
            recordPersistenceFailure(error, stage: "save")
            return .persistenceUnavailable
        }

        let wasRegistered = subscriptions[record.key] != nil
        persistedSubscriptions = candidate
        let activeSubscription = Subscription(
            deviceID: record.deviceID,
            deviceToken: record.deviceToken,
            hostedRegistrationID: record.hostedRegistrationID,
            hostedServiceURL: record.hostedServiceURL,
            environment: environment,
            authorization: authorization,
            enabledKinds: enabledKinds,
            soundEnabledKinds: soundEnabledKinds,
            capabilities: capabilities,
            includesResponsePreviews: includesResponsePreviews,
            themeSoundNames: themeSoundNames,
            workroomEvents: workroomEvents
        )
        subscriptions[record.key] = activeSubscription
        if !wasRegistered, let foreground = foregroundConnections[record.key] {
            turnDeliveryCoordinator.foregroundDeviceAttached(
                participantID: foreground.participantID,
                deviceID: deviceID
            )
        }

        responseDeliveryCoordinator.transportChanged()

        // A guest cannot be notified before accepting a capability: there is no account or
        // device identity to target yet. Registration is that acceptance boundary, so announce
        // the newly shared chat exactly once here.
        if authorization.principal == .guest,
           !announcedGuestShares.contains(Self.announcementKey(record.key)),
           case .session(let sessionID) = authorization.scope,
           let session = ProjectStore.shared.session(withID: sessionID) {
            announcedGuestShares.insert(Self.announcementKey(record.key))
            let event = RemoteNotificationEventDTO(
                kind: .sharedSession,
                hostID: RemoteHostIdentity.current.id,
                sessionID: sessionID.uuidString,
                title: "Chat shared with you",
                body: Self.safeText(
                    session.presentedTitle,
                    bytes: RemoteAccessDefaults.maximumNotificationBodyBytes
                ),
                titleLocalization: .init(key: "Chat shared with you")
            )
            deliverIndependentEvent(event) {
                $0.authorization.shareID == authorization.shareID
                    && $0.deviceID == deviceID
            }
        }

        let registrationSupportsPush = localPushSender != nil
            || (hostedRegistrationID != nil
                && record.hostedServiceURL != nil
                && hostedPushAvailability?() == true
                && hostedPushSender != nil)
        return .registered(RemoteNotificationRegistrationResponseDTO(
            delivery: registrationSupportsPush ? .push : .live
        ))
    }

    func permissionRequested(
        sessionID: SessionID,
        toolName: String,
        summary _: String
    ) {
        guard let session = ProjectStore.shared.session(withID: sessionID) else { return }
        let event = RemoteNotificationEventDTO(
            kind: .permissionRequest,
            hostID: RemoteHostIdentity.current.id,
            sessionID: sessionID.uuidString,
            title: Self.safeText(
                "\(session.presentedTitle) needs permission",
                bytes: RemoteAccessDefaults.maximumNotificationTitleBytes
            ),
            // Tool arguments, paths and diffs belong behind authentication, not on a lock screen.
            body: "\(Self.safeText(toolName, bytes: 100)) is waiting. "
                + "Open the chat to review the request.",
            titleLocalization: .init(
                key: "%@ needs permission",
                arguments: [Self.safeText(
                    session.presentedTitle,
                    bytes: RemoteAccessDefaults.maximumNotificationTitleBytes
                )]
            ),
            bodyLocalization: .init(
                key: "%@ is waiting. Open the chat to review the request.",
                arguments: [Self.safeText(toolName, bytes: 100)]
            )
        )
        deliverResponseRequest(event)
    }

    /// A host-owned approval (`HostApprovalRequests`) is waiting in this chat. Owner devices
    /// only, like the request itself, and in words that name what is asking but nothing of what
    /// it asks: a path, an origin or an address belongs behind authentication, not on a lock
    /// screen.
    func hostApprovalRequested(sessionID: SessionID, source: RemoteHostApprovalSource) {
        guard let session = ProjectStore.shared.session(withID: sessionID) else { return }
        let body = Self.hostApprovalBody(source)
        let event = RemoteNotificationEventDTO(
            kind: .permissionRequest,
            hostID: RemoteHostIdentity.current.id,
            sessionID: sessionID.uuidString,
            title: Self.safeText(
                "\(session.presentedTitle) needs permission",
                bytes: RemoteAccessDefaults.maximumNotificationTitleBytes
            ),
            body: body.key,
            titleLocalization: .init(
                key: "%@ needs permission",
                arguments: [Self.safeText(session.presentedTitle, bytes: RemoteAccessDefaults.maximumNotificationTitleBytes)]
            ),
            bodyLocalization: body
        )
        deliverResponseRequest(event, ownerOnly: true, scope: .host)
    }

    func hostApprovalResolved(sessionID: SessionID) {
        responseDeliveryCoordinator.resolve(
            sessionID: sessionID.uuidString, kind: .permissionRequest, scope: .host
        )
    }

    /// One whole sentence per asker, so the phone translates all of it. Literal keys, so the
    /// localization lint can hold the phone's catalogue to them.
    static func hostApprovalBody(_ source: RemoteHostApprovalSource) -> RemoteLocalizedTextDTO {
        switch source {
        case .browser, .unknown:
            .init(key: "Browser is waiting. Open the chat to review the request.")
        case .simulator:
            .init(key: "Simulator control is waiting. Open the chat to review the request.")
        case .deviceLogs:
            .init(key: "Device Logs is waiting. Open the chat to review the request.")
        case .checkout:
            .init(key: "A checkout move is waiting. Open the chat to review the request.")
        case .storage:
            .init(key: "A cleanup is waiting. Open the chat to review the request.")
        case .proxy:
            .init(key: "Traffic capture is waiting. Open the chat to review the request.")
        case .systemGrant:
            .init(key: "A macOS permission is waiting. Open the chat to review the request.")
        }
    }

    /// macOS put up a security prompt while these chats had a turn open (`SystemDialogWatcher`).
    /// One alert, routed to the most recently used of them, saying what is known and no more:
    /// that a prompt only the Mac can answer is up, and that these chats *may* be waiting for it.
    func systemDialogAppeared(sessionIDs: [SessionID]) {
        // keyvault already said what its own Keychain dialog is waiting for, and in which chat.
        guard !sessionIDs.contains(where: { SecretApprovalAttention.shared.hasNotice($0) }),
              let sessionID = sessionIDs.first,
              let session = ProjectStore.shared.session(withID: sessionID) else { return }
        let chat = Self.safeText(
            session.presentedTitle, bytes: RemoteAccessDefaults.maximumNotificationTitleBytes
        )
        // Literal keys, so the localization lint can hold the phone's catalogue to them.
        let body: RemoteLocalizedTextDTO = sessionIDs.count == 1
            ? .init(key: "%@ may be waiting for it. Only the Mac can answer it.", arguments: [chat])
            : .init(key: "%@ and other chats may be waiting for it. Only the Mac can answer it.", arguments: [chat])
        let event = RemoteNotificationEventDTO(
            kind: .permissionRequest,
            hostID: RemoteHostIdentity.current.id,
            sessionID: sessionID.uuidString,
            title: "Your Mac is showing a security prompt",
            body: body.key.replacingOccurrences(of: "%@", with: chat),
            titleLocalization: .init(key: "Your Mac is showing a security prompt"),
            bodyLocalization: body
        )
        ThreadingLogger.remote.info(
            "System prompt on screen; alerting for \(sessionIDs.count, privacy: .public) working chat(s)"
        )
        deliverResponseRequest(event, ownerOnly: true, scope: .system)
    }

    /// keyvault is waiting at the Mac, on this chat's behalf, for something only the Mac can
    /// answer (`SecretApprovalAttention`). Like any request it waits while the owner is using the
    /// Mac and goes to the phone once they are not, so a wrong guess that they were there still
    /// reaches them; what is waiting is read inside the app.
    func keyvaultWaitingAtMac(sessionID: SessionID) {
        guard let session = ProjectStore.shared.session(withID: sessionID) else { return }
        let chat = Self.safeText(
            session.presentedTitle, bytes: RemoteAccessDefaults.maximumNotificationTitleBytes
        )
        // Literal keys, so the localization lint can hold the phone's catalogue to them.
        let event = RemoteNotificationEventDTO(
            kind: .permissionRequest,
            hostID: RemoteHostIdentity.current.id,
            sessionID: sessionID.uuidString,
            title: "keyvault is waiting for you at your Mac",
            body: "\(chat) needs something only the Mac can answer.",
            titleLocalization: .init(key: "keyvault is waiting for you at your Mac"),
            bodyLocalization: .init(key: "%@ needs something only the Mac can answer.", arguments: [chat])
        )
        deliverResponseRequest(event, ownerOnly: true, scope: .keyvault)
    }

    func keyvaultResolvedAtMac(sessionID: SessionID) {
        responseDeliveryCoordinator.resolve(
            sessionID: sessionID.uuidString, kind: .permissionRequest, scope: .keyvault
        )
    }

    func systemDialogDismissed(sessionIDs: [SessionID]) {
        guard let sessionID = sessionIDs.first else { return }
        ThreadingLogger.remote.info("System prompt gone; withdrawing its alert")
        responseDeliveryCoordinator.resolve(
            sessionID: sessionID.uuidString, kind: .permissionRequest, scope: .system
        )
    }

    func permissionResolved(sessionID: SessionID) {
        responseDeliveryCoordinator.resolve(sessionID: sessionID.uuidString, kind: .permissionRequest, scope: .session)
    }

    /// Turns provider-neutral lifecycle edges into completion or response-needed notifications.
    /// The hook/BEL layer owns those states; notifications never scrape terminal text.
    private func runtimeChanged(_ event: SessionRuntimeDidChange) {
        let sessionID = event.sessionID
        let transition = event.transition
        if transition.current.blocker != .awaitingUser {
            responseDeliveryCoordinator.resolve(sessionID: sessionID.uuidString, kind: .agentQuestion)
        }
        guard let session = ProjectStore.shared.session(withID: sessionID) else { return }
        if transition.current.blocker == .awaitingUser,
           transition.previous.blocker != .awaitingUser {
            questionRequested(sessionID: sessionID)
        }

        if transition.beganPendingOutcome {
            let generation = CompletedTurnSnapshotStore.shared.beginTurn(sessionID: sessionID)
            turnParticipantBySession[sessionID] = (
                generation,
                (currentActorBySession[sessionID] ?? .owner).notificationParticipantID
            )
            turnDeliveryCoordinator.turnStarted(sessionID: sessionID, generation: generation)
        }

        if RemoteTurnCompletionNotificationPolicy.shouldNotify(transition) {
            var generation = CompletedTurnSnapshotStore.shared.currentGeneration(
                sessionID: sessionID
            )
            if generation == 0 {
                generation = CompletedTurnSnapshotStore.shared.beginTurn(sessionID: sessionID)
            }
            let participantID = turnParticipantBySession[sessionID].flatMap {
                $0.generation == generation ? $0.participantID : nil
            } ?? (currentActorBySession[sessionID] ?? .owner).notificationParticipantID
            turnDeliveryCoordinator.completed(RemoteTurnNotificationCompletion(
                eventID: UUID().uuidString,
                hostID: RemoteHostIdentity.current.id,
                sessionID: sessionID,
                participantID: participantID,
                generation: generation,
                title: Self.safeText(
                    session.presentedTitle,
                    bytes: RemoteAccessDefaults.maximumNotificationTitleBytes
                ),
                snapshot: CompletedTurnSnapshotStore.shared.snapshot(
                    sessionID: sessionID,
                    generation: generation
                ),
                createdAt: Date().timeIntervalSince1970
            ))
        }
    }

    private func questionRequested(sessionID: SessionID) {
        guard let session = ProjectStore.shared.session(withID: sessionID) else { return }

        // Native permission requests and host-owned approvals already have a dedicated, safer
        // notification that names what is asking and reaches only people allowed to decide it.
        if AgentRuntime.shared.remoteConversationSurface(for: sessionID)?
            .remoteSnapshot.permission != nil
            || HostApprovalRequests.shared.hasPending(for: sessionID) {
            return
        }

        let title = Self.safeText(
            "\(session.presentedTitle) needs your response",
            bytes: RemoteAccessDefaults.maximumNotificationTitleBytes
        )
        let safeTitle = Self.safeText(
            session.presentedTitle,
            bytes: RemoteAccessDefaults.maximumNotificationTitleBytes
        )
        let event = RemoteNotificationEventDTO(
            kind: .agentQuestion,
            hostID: RemoteHostIdentity.current.id,
            sessionID: sessionID.uuidString,
            title: title,
            body: "Open \(safeTitle) to answer.",
            titleLocalization: .init(
                key: "%@ needs your response",
                arguments: [safeTitle]
            ),
            bodyLocalization: .init(
                key: "Open %@ to answer.",
                arguments: [safeTitle]
            )
        )
        deliverResponseRequest(event)
    }

    private func deliverResponseRequest(
        _ event: RemoteNotificationEventDTO,
        ownerOnly: Bool = false,
        scope: RemoteResponseNotificationCoordinator.Scope = .session
    ) {
        let targets = subscriptions.filter { _, subscription in
            !ownerOnly || subscription.authorization.canManageHost
        }.map { key, subscription in
            RemoteResponseNotificationCoordinator.Target(
                shareID: key.shareID, deviceID: key.deviceID,
                participantID: Self.participantID(for: subscription.authorization)
            )
        }.filter { responseTargetIsAuthorized(event, target: $0) }
        responseDeliveryCoordinator.requested(event, targets: targets, scope: scope)
    }

    private func responseTargetIsAuthorized(
        _ event: RemoteNotificationEventDTO,
        target: RemoteResponseNotificationCoordinator.Target
    ) -> Bool {
        guard let sessionID = SessionID(uuidString: event.sessionID),
              let subscription = subscriptions[.init(shareID: target.shareID, deviceID: target.deviceID)],
              !subscription.authorization.isExpired,
              subscription.enabledKinds.contains(event.kind),
              subscription.authorization.scope.covers(sessionID),
              Self.participantID(for: subscription.authorization) == target.participantID else { return false }
        return event.kind == .agentQuestion
            || (event.kind == .permissionRequest && subscription.authorization.canApprovePermissions)
    }

    private func turnCompletionTargets(
        sessionID: SessionID,
        participantID: RemoteNotificationParticipantID
    ) -> [RemoteTurnNotificationTarget] {
        subscriptions.map { key, subscription in (key, subscription) }.compactMap {
            key, subscription in
            guard subscription.authorization.scope.covers(sessionID),
                  Self.participantID(for: subscription.authorization) == participantID else {
                return nil
            }
            return turnCompletionTarget(
                key: key,
                subscription: subscription
            )
        }
    }

    private func turnCompletionTarget(
        key: RemoteNotificationSubscriptionKey,
        subscription: Subscription
    ) -> RemoteTurnNotificationTarget? {
        guard !subscription.authorization.isExpired else { return nil }
        return RemoteTurnNotificationTarget(
            shareID: key.shareID,
            deviceID: subscription.deviceID,
            participantID: Self.participantID(for: subscription.authorization),
            isTurnCompletionEnabled: subscription.enabledKinds.contains(.turnCompleted),
            includesResponsePreviews: subscription.includesResponsePreviews,
            supportsRetraction: subscription.capabilities.contains(.notificationRetraction)
        )
    }

    private func sendLiveTurnCompletion(
        _ event: RemoteNotificationEventDTO,
        to target: RemoteTurnNotificationTarget
    ) -> Int {
        RemoteSessionMirrorRegistry.shared.broadcastNotification(event) { authorization, deviceID in
            authorization.shareID == target.shareID && deviceID == target.deviceID
        }
    }

    private func sendNotificationPush(
        _ event: RemoteNotificationEventDTO,
        to target: RemoteNotificationTargetIdentity,
        previewConsent: Bool? = nil,
        completion: @escaping @MainActor (RemoteNotificationPushResult) -> Void
    ) {
        let key = RemoteNotificationSubscriptionKey(
            shareID: target.shareID,
            deviceID: target.deviceID
        )
        guard let sessionID = SessionID(uuidString: event.sessionID) else {
            completion(.refusedLocally("sessionIdentity"))
            return
        }
        Task { @MainActor [weak self] in
            guard let self else {
                completion(.refusedLocally("hostGone"))
                return
            }
            if let refusal = self.pushRefusal(
                event,
                to: target,
                key: key,
                sessionID: sessionID,
                previewConsent: previewConsent
            ) {
                completion(.refusedLocally(refusal))
                return
            }
            guard let subscription = self.subscriptions[key] else {
                completion(.refusedLocally("unregistered"))
                return
            }
            let hostedURL = RemoteNotificationSubscriptionDefaults.normalizedHostedServiceURL(
                self.hostedPushServiceURL?()
            )
            let result: RemoteAPNSDeliveryResult
            if let localPushSender = self.localPushSender {
                result = await localPushSender.send(
                    event,
                    deviceToken: subscription.deviceToken,
                    environment: subscription.environment,
                    playsSound: subscription.soundEnabledKinds.contains(event.kind),
                    soundName: self.themeSoundName(for: event.kind, subscription: subscription)
                )
            } else if let hostedPushSender = self.hostedPushSender,
                      let registrationID = subscription.hostedRegistrationID,
                      Self.hostedRegistration(
                          serviceURL: subscription.hostedServiceURL,
                          belongsTo: hostedURL
                      ) {
                result = await hostedPushSender(
                    event,
                    registrationID,
                    subscription.soundEnabledKinds.contains(event.kind),
                    self.themeSoundName(for: event.kind, subscription: subscription)
                )
            } else {
                // Named rather than reported as a transport failure: no request was made, and
                // which of the three reasons applies is the difference between "configure a
                // provider", "this phone has not registered" and "that registration belongs to
                // a service this Mac no longer talks to".
                completion(.refusedLocally(
                    self.hostedPushSender == nil
                        ? "providerUnavailable"
                        : subscription.hostedRegistrationID == nil
                            ? "unregisteredDevice"
                            : "registrationRetired"
                ))
                return
            }
            completion(.init(
                accepted: result.accepted,
                statusCode: result.statusCode,
                providerTrace: result.apnsID,
                failureCode: result.failureCode
            ))
        }
    }

    /// Why this push must not be attempted, by name, or `nil` where it may go ahead.
    ///
    /// This is the revalidation immediately before network I/O that authorization and consent
    /// both depend on. It answers by cause because "refused" with no HTTP status and no code
    /// is unattributable afterwards: 835 completion refusals in the week to 8 September 2026
    /// arrived that way and could not be told apart from a network fault.
    private func pushRefusal(
        _ event: RemoteNotificationEventDTO,
        to target: RemoteNotificationTargetIdentity,
        key: RemoteNotificationSubscriptionKey,
        sessionID: SessionID,
        previewConsent: Bool?
    ) -> String? {
        guard let subscription = subscriptions[key] else { return "unregistered" }
        if subscription.authorization.isExpired { return "authorizationExpired" }
        if !subscription.enabledKinds.contains(event.kind) { return "kindDisabled" }
        if !subscription.authorization.scope.covers(sessionID) { return "outOfScope" }
        if Self.participantID(for: subscription.authorization) != target.participantID {
            return "participantChanged"
        }
        if event.kind == .turnCompleted {
            return previewConsent == subscription.includesResponsePreviews
                ? nil
                : "previewConsentChanged"
        }
        if event.kind == .mirrorInvite {
            // The phone may have joined, or the mirror ended, while this push was queued.
            return mirrorInviteIsCurrent?(event.id) == true ? nil : "withdrawn"
        }
        return responseDeliveryCoordinator.canSend(event, to: target) ? nil : "answered"
    }

    private func sendRetraction(
        _ retraction: RemoteNotificationRetractionDTO,
        to target: RemoteNotificationTargetIdentity,
        live: Bool,
        background: Bool
    ) {
        let key = RemoteNotificationSubscriptionKey(
            shareID: target.shareID,
            deviceID: target.deviceID
        )
        guard let subscription = subscriptions[key],
              subscription.capabilities.contains(.notificationRetraction) else { return }
        if live {
            _ = RemoteSessionMirrorRegistry.shared.broadcastNotificationRetraction(
                retraction
            ) { authorization, deviceID in
                authorization.shareID == target.shareID && deviceID == target.deviceID
            }
        }
        guard background else { return }
        Task { @MainActor [weak self] in
            guard let self,
                  let subscription = self.subscriptions[key],
                  subscription.capabilities.contains(.notificationRetraction)
            else { return }
            let hostedURL = RemoteNotificationSubscriptionDefaults.normalizedHostedServiceURL(
                self.hostedPushServiceURL?()
            )
            if let localPushSender = self.localPushSender {
                _ = await localPushSender.sendRetraction(
                    retraction,
                    deviceToken: subscription.deviceToken,
                    environment: subscription.environment
                )
            } else if let hostedRetractionSender = self.hostedRetractionSender,
                      let registrationID = subscription.hostedRegistrationID,
                      Self.hostedRegistration(
                          serviceURL: subscription.hostedServiceURL,
                          belongsTo: hostedURL
                      ) {
                _ = await hostedRetractionSender(retraction, registrationID)
            }
        }
    }

    private func recordTurnDeliveryDiagnostic(
        phase: String,
        context: RemoteTurnNotificationDiagnosticContext,
        target: RemoteTurnNotificationTarget?,
        fields: [RemoteDiagnosticField: String]
    ) {
        var safeFields = fields
        safeFields[.trace] = context.eventID
        safeFields[.host] = Self.diagnosticID(context.hostID, prefix: "peer")
        safeFields[.kind] = RemoteNotificationKind.turnCompleted.rawValue
        safeFields[.session] = Self.diagnosticID(
            context.sessionID.uuidString,
            prefix: "session"
        )
        safeFields[.participant] = Self.diagnosticID(
            String(describing: context.participantID),
            prefix: "peer"
        )
        safeFields[.peer] = Self.diagnosticID(
            target?.deviceID ?? String(describing: context.participantID),
            prefix: target == nil ? "participant" : "device"
        )
        MacRemoteDiagnostics.record(
            .notificationDeliveryTransition,
            level: phase == "refused" ? .warning : .info,
            fields: safeFields
        )
        // Why, not only what. The durable journal is the only record a support report carries,
        // and a `refused` line without its status and cause left a week of failures readable as
        // a count and nothing else. Every field here is an enum token, a status or a number.
        var record = [
            "notification": context.eventID,
            "kind": RemoteNotificationKind.turnCompleted.rawValue,
            "phase": phase,
            "generation": String(context.generation),
            "queue": fields[.queueSize] ?? "0",
            "preview": fields[.previewPresent] ?? "false",
            "previewBytes": fields[.previewBytes] ?? "0",
        ]
        record["reason"] = fields[.reason]
        record["status"] = fields[.status]
        record["code"] = fields[.code]
        record["transport"] = fields[.transport]
        record["activity"] = fields[.activitySource]
        EventLog.shared.record(.remote, "Remote notification delivery", record)
    }

    private static func participantID(
        for authorization: RemoteAuthorization
    ) -> RemoteNotificationParticipantID {
        authorization.member.map { .member($0.id) } ?? .owner
    }

    /// Sends an explicitly requested agent update to the current turn's author by default.
    ///
    /// `recipient` also accepts `owner`, `everyone`, a member's exact display name, or
    /// `member:<id>`. Named recipients are resolved only within this chat and must be unique.
    /// A registered notification preference is consent; an open socket alone is not.
    func notifyRequested(
        sessionID: SessionID,
        title: String?,
        body: String,
        recipient rawRecipient: String?,
        destination: RemoteNotificationDestinationDTO = .session
    ) -> RequestedDeliveryResult {
        guard destination.isValid else {
            return .unavailable(reason: "The notification target is invalid.")
        }
        guard let session = ProjectStore.shared.session(withID: sessionID) else {
            return .unavailable(reason: "This chat no longer exists.")
        }
        let available = matchingSubscriptions(kind: .agentMessage) {
            $0.authorization.scope.covers(sessionID)
                && (destination.kind == .session
                    || $0.authorization.principal == .ownerDevice)
        }
        let requestedRecipient = RequestedRecipient(rawRecipient)

        let predicate: (Subscription) -> Bool
        let label: String
        switch requestedRecipient {
        case .requester:
            switch currentActorBySession[sessionID] ?? .owner {
            case .owner:
                predicate = { $0.authorization.principal == .ownerDevice }
                label = "the requester’s owner devices"
            case .member(let id, let name):
                predicate = { $0.authorization.member?.id == id }
                label = name
            }
        case .owner:
            predicate = { $0.authorization.principal == .ownerDevice }
            label = "the owner"
        case .everyone:
            predicate = { _ in true }
            label = "everyone in this chat"
        case .memberID, .named:
            let matches = available.filter { subscription in
                switch requestedRecipient {
                case .memberID(let memberID):
                    return subscription.authorization.member?.id.lowercased() == memberID
                case .named(let name):
                    return subscription.authorization.member?.displayName
                        .caseInsensitiveCompare(name) == .orderedSame
                default:
                    return false
                }
            }
            let identities = Set(matches.compactMap { $0.authorization.member?.id })
            guard identities.count == 1, let id = identities.first else {
                let names = recipientNames(in: available)
                let suffix = names.isEmpty
                    ? "No chat member has requested agent notifications enabled."
                    : "Available recipients: \(names.joined(separator: ", "))."
                return .unavailable(reason: suffix)
            }
            predicate = { $0.authorization.member?.id == id }
            let fallbackLabel: String
            switch requestedRecipient {
            case .memberID(let memberID): fallbackLabel = memberID
            case .named(let name): fallbackLabel = name
            default: fallbackLabel = "member"
            }
            label = matches.first?.authorization.member?.displayName ?? fallbackLabel
        }

        let recipients = available.filter(predicate)
        guard !recipients.isEmpty else {
            return .unavailable(
                reason: "\(label.capitalized) has not enabled requested agent notifications."
            )
        }

        let resolvedTitle = Self.safeText(
            title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                ?? session.presentedTitle,
            bytes: RemoteAccessDefaults.maximumNotificationTitleBytes
        )
        let event = RemoteNotificationEventDTO(
            kind: .agentMessage,
            hostID: RemoteHostIdentity.current.id,
            sessionID: sessionID.uuidString,
            title: resolvedTitle,
            body: Self.safeText(
                body,
                bytes: RemoteAccessDefaults.maximumNotificationBodyBytes
            ),
            destination: destination
        )
        let delivery = deliverIndependentEvent(event) {
            $0.authorization.scope.covers(sessionID)
                && predicate($0)
        }
        guard delivery.isReachable else {
            return .unavailable(reason: delivery.requestedDeliveryFailureReason)
        }
        return .delivered(recipient: label)
    }

    /// Delivers the push/live-notification half of an explicit human attention request. The
    /// session mirror separately emits the quiet collaboration event to open chat sockets.
    /// Returning the number of reachable push targets lets the caller distinguish a useful
    /// offline poke from an opted-in registration that has no configured delivery provider.
    @discardableResult
    func attentionRequested(
        eventID: String,
        sessionID: SessionID,
        senderDisplayName: String,
        recipientID: String,
        note: String?
    ) -> Int {
        guard let session = ProjectStore.shared.session(withID: sessionID) else { return 0 }
        let predicate: (Subscription) -> Bool
        if recipientID == RemoteCollaborationParticipantDTO.ownerID {
            predicate = { $0.authorization.principal == .ownerDevice }
        } else {
            predicate = { $0.authorization.member?.id == recipientID }
        }

        let sender = Self.safeText(
            senderDisplayName,
            bytes: RemoteAccessDefaults.maximumNotificationTitleBytes
        )
        let safeSessionTitle = Self.safeText(
            session.presentedTitle,
            bytes: RemoteAccessDefaults.maximumNotificationTitleBytes
        )
        let event = RemoteNotificationEventDTO(
            id: eventID,
            kind: .attentionRequest,
            hostID: RemoteHostIdentity.current.id,
            sessionID: sessionID.uuidString,
            title: Self.safeText(
                "\(sender) asked for your input",
                bytes: RemoteAccessDefaults.maximumNotificationTitleBytes
            ),
            body: note.map {
                Self.safeText($0, bytes: RemoteAccessDefaults.maximumNotificationBodyBytes)
            } ?? "Open \(safeSessionTitle) to respond.",
            titleLocalization: .init(
                key: "%@ asked for your input",
                arguments: [sender]
            ),
            bodyLocalization: note == nil
                ? .init(key: "Open %@ to respond.", arguments: [safeSessionTitle])
                : nil
        )
        return deliverIndependentEvent(event) {
            $0.authorization.scope.covers(sessionID) && predicate($0)
        }.pushTargets
    }

    /// Tells the owner's devices that keyvault is waiting for Face ID: every one that can manage
    /// this Mac, not only the pairing that enrolled. A phone keeps its keys through a new pairing
    /// but not the old pairing's push registration, and alerts sent only there were lost without
    /// a word. Only the enrolled key's signature approves, so hearing of a request grants nothing.
    /// The words say nothing about the request: the title, the item and who asked are read
    /// inside the app, after it has reached this Mac directly.
    @discardableResult
    func secretApprovalRequested(requestID: UUID) -> Int {
        let event = RemoteNotificationEventDTO(
            id: requestID.uuidString.lowercased(),
            kind: .secretApproval,
            hostID: RemoteHostIdentity.current.id,
            sessionID: Self.secretApprovalSessionID,
            title: "Face ID approval waiting",
            body: "keyvault on your Mac asks to open a key. Open to approve or deny.",
            titleLocalization: .init(key: "Face ID approval waiting", arguments: []),
            bodyLocalization: .init(key: "keyvault on your Mac asks to open a key. Open to approve or deny.", arguments: [])
        )
        return deliverIndependentEvent(event) { $0.authorization.canManageHost }.pushTargets
    }

    /// A machine token in the session slot, so a newer approval alert replaces an older one
    /// (`session:secretApproval:secret-approval`) and nothing mistakes it for a chat.
    static let secretApprovalSessionID = RemoteNotificationKind.secretApprovalThread

    // MARK: - Mirror invitations

    /// An owner phone that has asked for Mirror invites from this Mac. The invite kind is in its
    /// registration only while its Mirror switch for this Mac is on, so the registration is the
    /// durable answer to "may this phone be invited, and does it understand Mirror at all".
    func mirrorInviteTargets() -> [RemoteMirrorInviteTarget] {
        let activeHostedServiceURL = RemoteNotificationSubscriptionDefaults
            .normalizedHostedServiceURL(hostedPushServiceURL?())
        return subscriptions.compactMap { key, subscription in
            guard subscription.enabledKinds.contains(.mirrorInvite),
                  subscription.authorization.canManageHost,
                  !subscription.authorization.isExpired else { return nil }
            let canPush = localPushSender != nil || (
                supportsPush
                    && subscription.hostedRegistrationID != nil
                    && Self.hostedRegistration(
                        serviceURL: subscription.hostedServiceURL,
                        belongsTo: activeHostedServiceURL
                    )
            )
            return RemoteMirrorInviteTarget(
                identity: RemoteNotificationTargetIdentity(
                    shareID: key.shareID,
                    deviceID: key.deviceID,
                    participantID: Self.participantID(for: subscription.authorization)
                ),
                includesPreviews: subscription.includesResponsePreviews,
                canPush: canPush,
                canRetract: subscription.capabilities.contains(.notificationRetraction)
            )
        }
    }

    /// Sends one invite to one phone that has no live events socket. The event is built per
    /// target by the caller, because its title depends on that device's preview consent.
    func sendMirrorInvite(
        _ event: RemoteNotificationEventDTO,
        to target: RemoteMirrorInviteTarget,
        completion: @escaping @MainActor (RemoteNotificationPushResult) -> Void
    ) {
        precondition(event.kind == .mirrorInvite)
        sendNotificationPush(event, to: target.identity, completion: completion)
    }

    /// Withdraws an invite from the phone: live if it is connected, by background push if not.
    func withdrawMirrorInvite(_ retraction: RemoteNotificationRetractionDTO, from target: RemoteMirrorInviteTarget) {
        precondition(retraction.kind == .mirrorInvite)
        sendRetraction(retraction, to: target.identity, live: true, background: target.canPush)
    }

    func revoke(shareID: String) {
        // Authorization was already revoked in its owning Keychain store. Drop live delivery
        // unconditionally; a secondary-store refusal may leave inert cleanup work, never access.
        let removedKeys = Set(subscriptions.keys.filter { $0.shareID == shareID })
        synchronizeForegroundActivity(removed: removedKeys, added: [])
        subscriptions = subscriptions.filter { $0.value.authorization.shareID != shareID }
        announcedGuestShares = announcedGuestShares.filter { !$0.hasPrefix("\(shareID):") }
        guard !persistenceWritesBlocked else { return }
        let candidate = persistedSubscriptions.filter { $0.key.shareID != shareID }
        guard candidate.count != persistedSubscriptions.count else { return }
        do {
            try subscriptionStore.save(Self.sortedRecords(candidate.values))
            persistedSubscriptions = candidate
            persistenceError = nil
        } catch {
            recordPersistenceFailure(error, stage: "revoke")
        }
    }

    func reset() {
        subscriptions.removeAll()
        foregroundConnections.removeAll()
        announcedGuestShares.removeAll()
        currentActorBySession.removeAll()
        turnParticipantBySession.removeAll()
        turnDeliveryCoordinator.reset()
        responseDeliveryCoordinator.reset()
    }

    /// `Reset Everything` is explicit authority to erase even an unreadable Keychain item.
    func deleteAllForAppReset() throws {
        do {
            try subscriptionStore.deleteAll()
        } catch {
            ThreadingLogger.remote.error(
                "Remote notification persistence failed stage=delete error=\(error.localizedDescription, privacy: .private(mask: .hash))"
            )
            recordPersistenceDiagnostic(stage: "delete")
            throw error
        }
        subscriptions.removeAll()
        persistedSubscriptions.removeAll()
        foregroundConnections.removeAll()
        announcedGuestShares.removeAll()
        currentActorBySession.removeAll()
        turnParticipantBySession.removeAll()
        turnDeliveryCoordinator.reset()
        responseDeliveryCoordinator.reset()
        persistenceError = nil
        persistenceWritesBlocked = false
        ThreadingLogger.remote.notice("Remote notification registrations deleted for app reset")
    }

    private func synchronizeForegroundActivity(
        removed: Set<RemoteNotificationSubscriptionKey>,
        added: Set<RemoteNotificationSubscriptionKey>
    ) {
        for key in removed {
            guard let foreground = foregroundConnections[key] else { continue }
            turnDeliveryCoordinator.foregroundDeviceDetached(
                participantID: foreground.participantID,
                deviceID: key.deviceID
            )
        }
        for key in added {
            guard let foreground = foregroundConnections[key] else { continue }
            turnDeliveryCoordinator.foregroundDeviceAttached(
                participantID: foreground.participantID,
                deviceID: key.deviceID
            )
        }
    }

    @discardableResult
    private func deliverIndependentEvent(
        _ event: RemoteNotificationEventDTO,
        badge: Int? = nil,
        allowsSound: Bool = true,
        matching predicate: @escaping (Subscription) -> Bool
    ) -> DeliverySummary {
        guard event.kind.lifecycle == .independentEvent else {
            assertionFailure("State notifications must pass through their lifecycle coordinator")
            return DeliverySummary(liveRecipients: 0, pushTargets: 0, pushBlock: .none)
        }
        let targets = subscriptions.values.filter {
            $0.enabledKinds.contains(event.kind) && predicate($0)
        }
        let activeHostedServiceURL = RemoteNotificationSubscriptionDefaults
            .normalizedHostedServiceURL(hostedPushServiceURL?())
        let pushTargets: [Subscription]
        let pushBlock: DeliverySummary.PushBlock
        if localPushSender != nil {
            pushTargets = targets
            pushBlock = .none
        } else {
            pushTargets = targets.filter {
                $0.hostedRegistrationID != nil
                    && Self.hostedRegistration(
                        serviceURL: $0.hostedServiceURL,
                        belongsTo: activeHostedServiceURL
                    )
            }
            if !pushTargets.isEmpty {
                pushBlock = supportsPush ? .none : .providerUnavailable
            } else if targets.contains(where: { $0.hostedRegistrationID != nil }) {
                pushBlock = .serviceMismatch
            } else {
                pushBlock = .noRegistration
            }
        }
        let liveRecipients = RemoteSessionMirrorRegistry.shared.broadcastNotification(event) {
            authorization, deviceID in
            // The authenticated socket proves access, while this exact device registration proves
            // notification consent. One opted-in owner device must not opt every owner device in.
            guard let deviceID,
                  let subscription = subscriptions[
                    RemoteNotificationSubscriptionKey(
                        shareID: authorization.shareID,
                        deviceID: deviceID
                    )
                  ],
                  subscription.enabledKinds.contains(event.kind) else {
                return false
            }
            return predicate(subscription)
        }

        guard supportsPush else {
            MacRemoteDiagnostics.record(
                .pushProviderRefused,
                level: .warning,
                fields: [
                    .trace: event.id,
                    .kind: event.kind.rawValue,
                    .reason: "provider-configuration",
                ]
            )
            EventLog.shared.record(.remote, "Remote push unavailable", [
                "notification": event.id,
                "kind": event.kind.rawValue,
                "reason": "provider configuration",
            ])
            return DeliverySummary(
                liveRecipients: liveRecipients,
                pushTargets: 0,
                pushBlock: pushBlock == .none ? .providerUnavailable : pushBlock
            )
        }
        for target in pushTargets {
            let device = Self.diagnosticID(target.deviceID, prefix: "device")
            let playsSound = allowsSound && target.soundEnabledKinds.contains(event.kind)
            Task {
                let result: RemoteAPNSDeliveryResult
                if let localPushSender {
                    result = await localPushSender.send(
                        event,
                        deviceToken: target.deviceToken,
                        environment: target.environment,
                        playsSound: playsSound,
                        soundName: self.themeSoundName(for: event.kind, subscription: target)
                    )
                } else if let badge, let hostedBadgePushSender,
                          let hostedRegistrationID = target.hostedRegistrationID {
                    result = await hostedBadgePushSender(
                        event,
                        hostedRegistrationID,
                        playsSound,
                        badge
                    )
                } else if let hostedPushSender,
                          let hostedRegistrationID = target.hostedRegistrationID {
                    result = await hostedPushSender(
                        event,
                        hostedRegistrationID,
                        playsSound,
                        self.themeSoundName(for: event.kind, subscription: target)
                    )
                } else {
                    return
                }
                var detail = [
                    "notification": event.id,
                    "kind": event.kind.rawValue,
                    "device": device,
                    "environment": target.environment.rawValue,
                    "result": result.accepted ? "accepted" : "refused",
                    "status": result.statusCode.map(String.init) ?? "transport",
                ]
                if let apnsID = result.apnsID {
                    detail["apnsID"] = apnsID
                }
                if let failureCode = result.failureCode {
                    detail["code"] = failureCode
                }
                var diagnosticFields: [RemoteDiagnosticField: String] = [
                    .trace: event.id,
                    .kind: event.kind.rawValue,
                    .peer: device,
                    .environment: target.environment.rawValue,
                    .result: result.accepted ? "accepted" : "refused",
                    .status: result.statusCode.map(String.init) ?? "transport",
                ]
                if let apnsID = result.apnsID {
                    diagnosticFields[.providerTrace] = apnsID
                }
                if let failureCode = result.failureCode {
                    diagnosticFields[.code] = failureCode
                }
                MacRemoteDiagnostics.record(
                    result.accepted ? .pushProviderAccepted : .pushProviderRefused,
                    level: result.accepted ? .info : .warning,
                    fields: diagnosticFields
                )
                EventLog.shared.record(
                    .remote,
                    result.accepted ? "Remote push accepted" : "Remote push refused",
                    detail
                )
            }
        }
        return DeliverySummary(
            liveRecipients: liveRecipients,
            pushTargets: pushTargets.count,
            pushBlock: pushBlock
        )
    }

    private func matchingSubscriptions(
        kind: RemoteNotificationKind,
        predicate: (Subscription) -> Bool
    ) -> [Subscription] {
        subscriptions.values.filter { $0.enabledKinds.contains(kind) && predicate($0) }
    }

    nonisolated static func hostedRegistration(
        serviceURL: String?,
        belongsTo activeServiceURL: String?
    ) -> Bool {
        guard let serviceURL, let activeServiceURL else { return false }
        return serviceURL == activeServiceURL
    }

    private func recipientNames(in subscriptions: [Subscription]) -> [String] {
        var names = Set<String>()
        if subscriptions.contains(where: {
            $0.authorization.principal == .ownerDevice
        }) {
            names.insert("owner")
        }
        for subscription in subscriptions {
            if let name = subscription.authorization.member?.displayName {
                names.insert(name)
            }
        }
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private static func subscription(
        from record: RemoteNotificationSubscriptionRecord,
        authorization: RemoteAuthorization
    ) -> Subscription? {
        guard authorization.shareID == record.shareID,
              authorization.boundDeviceID == record.deviceID,
              !authorization.isExpired,
              let environment = RemoteAPNSPushSender.Environment(
                  rawValue: record.environment.rawValue
              ) else { return nil }
        return Subscription(
            deviceID: record.deviceID,
            deviceToken: record.deviceToken,
            hostedRegistrationID: record.hostedRegistrationID,
            hostedServiceURL: record.hostedServiceURL,
            environment: environment,
            authorization: authorization,
            enabledKinds: Set(record.enabledKinds),
            soundEnabledKinds: Set(record.soundEnabledKinds),
            capabilities: Set(record.capabilities),
            includesResponsePreviews: record.includesResponsePreviews,
            themeSoundNames: record.themeSoundNames,
            workroomEvents: record.workroomEvents.map(Set.init)
        )
    }

    private static func sortedRecords<S: Sequence>(
        _ records: S
    ) -> [RemoteNotificationSubscriptionRecord]
    where S.Element == RemoteNotificationSubscriptionRecord {
        records.sorted {
            if $0.shareID != $1.shareID { return $0.shareID < $1.shareID }
            return $0.deviceID < $1.deviceID
        }
    }

    private func themeSoundName(for kind: RemoteNotificationKind, subscription: Subscription) -> String? {
        guard RemoteThemeSoundDelivery.permits(kind, includesResponsePreviews: subscription.includesResponsePreviews,
                  authorization: subscription.authorization, soundEnabledKinds: subscription.soundEnabledKinds)
        else { return nil }
        return RemoteThemeAssets.shared.soundName(for: kind, confirmed: subscription.themeSoundNames)
    }

    private static func announcementKey(_ key: RemoteNotificationSubscriptionKey) -> String {
        "\(key.shareID):\(key.deviceID)"
    }

    private func recordPersistenceFailure(_ error: Error, stage: String) {
        persistenceError = error.localizedDescription
        ThreadingLogger.remote.error(
            "Remote notification persistence failed stage=\(stage, privacy: .public) error=\(error.localizedDescription, privacy: .private(mask: .hash))"
        )
        recordPersistenceDiagnostic(stage: stage)
    }

    private func recordPersistenceDiagnostic(stage: String) {
        guard recordsPersistenceDiagnostics else { return }
        MacRemoteDiagnostics.record(
            .notificationRegistrationFailed,
            level: .error,
            fields: [
                .phase: stage,
                .reason: "persistenceUnavailable",
            ]
        )
    }

    nonisolated private static func diagnosticID(
        _ value: String,
        prefix: String
    ) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        let short = digest.prefix(6).map { String(format: "%02x", $0) }.joined()
        return "\(prefix)-\(short)"
    }

    private static func truncated(_ value: String, bytes limit: Int) -> String {
        guard value.utf8.count > limit else { return value }
        var prefix = value.utf8.prefix(max(0, limit - 3))
        while String(bytes: prefix, encoding: .utf8) == nil, !prefix.isEmpty {
            prefix = prefix.dropLast()
        }
        return String(decoding: prefix, as: UTF8.self) + "…"
    }

    /// Lock-screen copy is one line of human text, never a control-sequence transport. Besides
    /// avoiding ugly notification rendering, stripping controls bounds JSON escaping before the
    /// same strings are duplicated into APNs' alert and deep-link event payloads.
    private static func safeText(_ value: String, bytes limit: Int) -> String {
        let printable = value.unicodeScalars.map { scalar -> String in
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { return " " }
            if CharacterSet.controlCharacters.contains(scalar) { return "" }
            return String(scalar)
        }.joined()
        let oneLine = printable
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return truncated(oneLine, bytes: limit)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// A small APNs provider hosted by the Mac. Credentials are never shipped in either app:
/// development and self-hosted builds point Threading at an Apple `.p8` key through environment
/// variables; a production distribution can replace this sender with its relay without changing
/// subscription or authorization semantics.
struct RemoteAPNSDeliveryResult: Equatable, Sendable {
    let statusCode: Int?
    let reason: String
    let apnsID: String?
    let failureCode: String?

    init(
        statusCode: Int?,
        reason: String,
        apnsID: String?,
        failureCode: String? = nil
    ) {
        self.statusCode = statusCode
        self.reason = reason
        self.apnsID = apnsID
        self.failureCode = failureCode
    }

    var accepted: Bool { statusCode == 200 }

    var diagnosticDescription: String {
        var parts = [statusCode.map { "HTTP \($0)" } ?? "No HTTP response", reason]
        if let apnsID, !apnsID.isEmpty {
            parts.append("apns-id \(apnsID)")
        }
        return parts.joined(separator: " · ")
    }
}

actor RemoteAPNSPushSender {

    private static let maximumPrivateKeyBytes = 64 * 1_024

    enum Environment: String {
        case sandbox
        case production

        var host: String {
            switch self {
            case .sandbox: return "api.sandbox.push.apple.com"
            case .production: return "api.push.apple.com"
            }
        }
    }

    private struct Configuration {
        let keyID: String
        let teamID: String
        let topic: String
        let privateKey: P256.Signing.PrivateKey
    }

    private struct Envelope: Encodable {
        struct APS: Encodable {
            struct Alert: Encodable {
                let title: String
                let body: String
                let titleLocalizationKey: String?
                let titleLocalizationArguments: [String]?
                let bodyLocalizationKey: String?
                let bodyLocalizationArguments: [String]?

                private enum CodingKeys: String, CodingKey {
                    case title, body
                    case titleLocalizationKey = "title-loc-key"
                    case titleLocalizationArguments = "title-loc-args"
                    case bodyLocalizationKey = "loc-key"
                    case bodyLocalizationArguments = "loc-args"
                }
            }

            let alert: Alert
            let sound: String?
            let threadID: String
            let category: String
            /// `time-sensitive` only for an alert the person asked for moments ago and that dies
            /// within minutes; absent otherwise, which APNs reads as `active`.
            let interruptionLevel: String?

            private enum CodingKeys: String, CodingKey {
                case alert, sound, category
                case threadID = "thread-id"
                case interruptionLevel = "interruption-level"
            }
        }

        let aps: APS
        let event: RemoteNotificationEventDTO
    }

    private struct RetractionEnvelope: Encodable {
        struct APS: Encodable {
            let contentAvailable = 1

            private enum CodingKeys: String, CodingKey {
                case contentAvailable = "content-available"
            }
        }

        let aps = APS()
        let retraction: RemoteNotificationRetractionDTO
    }

    private let configuration: Configuration
    private var cachedJWT: (value: String, issuedAt: TimeInterval)?

    private init(configuration: Configuration) {
        self.configuration = configuration
    }

    /// The explicit Mac-local APNs provider, read from `THREADING_APNS_*`.
    ///
    /// A development override, so it is compiled only into Debug and internal builds. A public
    /// build cannot be pointed at a provider key by its launch environment, which keeps the
    /// Privacy page's claim true there: without Hosted Direct, no notification reaches Apple.
    nonisolated static func fromEnvironment(
        _ environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> RemoteAPNSPushSender? {
#if DEBUG || THREADING_INTERNAL
        guard let keyID = environment["THREADING_APNS_KEY_ID"]?.nilIfEmpty,
              let teamID = environment["THREADING_APNS_TEAM_ID"]?.nilIfEmpty,
              let path = environment["THREADING_APNS_PRIVATE_KEY_PATH"]?.nilIfEmpty,
              let bytes = try? BoundedFileReader.read(
                  URL(fileURLWithPath: (path as NSString).expandingTildeInPath),
                  maximumBytes: maximumPrivateKeyBytes
              ),
              let pem = String(data: bytes, encoding: .utf8),
              let privateKey = try? P256.Signing.PrivateKey(pemRepresentation: pem)
        else {
            return nil
        }
        return RemoteAPNSPushSender(configuration: Configuration(
            keyID: keyID,
            teamID: teamID,
            topic: environment["THREADING_APNS_TOPIC"]?.nilIfEmpty
                ?? "codes.threading.mobile",
            privateKey: privateKey
        ))
#else
        return nil
#endif
    }

    @discardableResult
    func send(
        _ event: RemoteNotificationEventDTO,
        deviceToken: String,
        environment: Environment,
        playsSound: Bool = true,
        soundName: String? = nil
    ) async -> RemoteAPNSDeliveryResult {
        guard let url = URL(
            string: "https://\(environment.host)/3/device/\(deviceToken)"
        ) else {
            return RemoteAPNSDeliveryResult(
                statusCode: nil,
                reason: "Could not construct the APNs device URL.",
                apnsID: nil
            )
        }

        var deliveredEvent = event
        var body = try? JSONEncoder().encode(envelope(
            for: deliveredEvent,
            playsSound: playsSound,
            soundName: soundName
        ))
        if let count = body?.count, count > 4_096 {
            // APNs rejects an alert payload above 4 KB. Keep the same event id/deep link and a
            // useful prefix instead of turning an unusually escaped summary into silent loss.
            deliveredEvent = RemoteNotificationEventDTO(
                id: event.id,
                kind: event.kind,
                hostID: event.hostID,
                sessionID: event.sessionID,
                title: event.title,
                body: String(event.body.prefix(400)),
                titleLocalization: event.titleLocalization,
                bodyLocalization: event.bodyLocalization,
                destination: event.destination,
                createdAt: event.createdAt,
                turnGeneration: event.turnGeneration
            )
            body = try? JSONEncoder().encode(envelope(
                for: deliveredEvent,
                playsSound: playsSound,
                soundName: soundName
            ))
        }
        guard let body, body.count <= 4_096 else {
            return RemoteAPNSDeliveryResult(
                statusCode: nil,
                reason: "The notification payload could not be encoded below the APNs 4 KB limit.",
                apnsID: nil
            )
        }
        guard let jwt = authorizationToken() else {
            return RemoteAPNSDeliveryResult(
                statusCode: nil,
                reason: "The APNs provider token could not be signed.",
                apnsID: nil
            )
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("bearer \(jwt)", forHTTPHeaderField: "authorization")
        request.setValue(configuration.topic, forHTTPHeaderField: "apns-topic")
        request.setValue("alert", forHTTPHeaderField: "apns-push-type")
        request.setValue("10", forHTTPHeaderField: "apns-priority")
        // Keep a temporarily-offline phone useful without allowing a stale approval prompt to
        // arrive days later. Requested agent updates can remain relevant for the rest of a day.
        // A Face ID approval is dead once the longest request could have ended; delivering it
        // later would only mislead.
        let retention: TimeInterval = switch event.kind {
        case .permissionRequest: 3_600
        case .secretApproval: TimeInterval(RemoteSecretApproval.maximumLifetime)
        case .mirrorInvite: TimeInterval(RemoteMirror.inviteLifetime)
        default: 86_400
        }
        request.setValue(
            String(Int(event.createdAt + retention)),
            forHTTPHeaderField: "apns-expiration"
        )
        request.setValue(
            Self.collapseIdentifier(for: deliveredEvent),
            forHTTPHeaderField: "apns-collapse-id"
        )

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return RemoteAPNSDeliveryResult(
                    statusCode: nil,
                    reason: "APNs returned a non-HTTP response.",
                    apnsID: nil
                )
            }
            let result = RemoteAPNSDeliveryResult(
                statusCode: http.statusCode,
                reason: Self.responseReason(from: data)
                    ?? (http.statusCode == 200 ? "Accepted by APNs." : "APNs refused the notification."),
                apnsID: http.value(forHTTPHeaderField: "apns-id")
            )
            if !result.accepted {
                ThreadingLogger.remote.warning(
                    "APNs refused a remote notification: \(result.diagnosticDescription, privacy: .private(mask: .hash))"
                )
            }
            return result
        } catch {
            ThreadingLogger.remote.warning(
                "APNs notification delivery failed: \(error.localizedDescription, privacy: .private(mask: .hash))"
            )
            return RemoteAPNSDeliveryResult(
                statusCode: nil,
                reason: error.localizedDescription,
                apnsID: nil
            )
        }
    }

    @discardableResult
    func sendRetraction(
        _ retraction: RemoteNotificationRetractionDTO,
        deviceToken: String,
        environment: Environment
    ) async -> RemoteAPNSDeliveryResult {
        guard let url = URL(
            string: "https://\(environment.host)/3/device/\(deviceToken)"
        ), let body = try? JSONEncoder().encode(RetractionEnvelope(retraction: retraction)),
        body.count <= 4_096 else {
            return RemoteAPNSDeliveryResult(
                statusCode: nil,
                reason: "The retraction payload could not be encoded.",
                apnsID: nil
            )
        }
        guard let jwt = authorizationToken() else {
            return RemoteAPNSDeliveryResult(
                statusCode: nil,
                reason: "The APNs provider token could not be signed.",
                apnsID: nil
            )
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("bearer \(jwt)", forHTTPHeaderField: "authorization")
        request.setValue(configuration.topic, forHTTPHeaderField: "apns-topic")
        request.setValue("background", forHTTPHeaderField: "apns-push-type")
        request.setValue("5", forHTTPHeaderField: "apns-priority")
        request.setValue(
            String(Int(Date().timeIntervalSince1970 + 5 * 60)),
            forHTTPHeaderField: "apns-expiration"
        )
        request.setValue(
            Self.collapseIdentifier(for: retraction),
            forHTTPHeaderField: "apns-collapse-id"
        )
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .init(statusCode: nil, reason: "APNs returned a non-HTTP response.", apnsID: nil)
            }
            return .init(
                statusCode: http.statusCode,
                reason: Self.responseReason(from: data)
                    ?? (http.statusCode == 200 ? "Accepted by APNs." : "APNs refused the retraction."),
                apnsID: http.value(forHTTPHeaderField: "apns-id")
            )
        } catch {
            return .init(statusCode: nil, reason: error.localizedDescription, apnsID: nil)
        }
    }

    /// A Mirror invite is the one alert the person requested seconds ago at the Mac and that is
    /// gone in two minutes, so it may break through a Focus; every other kind stays `active`.
    nonisolated static func interruptionLevel(for kind: RemoteNotificationKind) -> String? {
        kind == .mirrorInvite ? "time-sensitive" : nil
    }

    nonisolated static func collapseIdentifier(
        for event: RemoteNotificationEventDTO
    ) -> String {
        if event.kind.supportsRetraction {
            return eventCollapseIdentifier(
                hostID: event.hostID, sessionID: event.sessionID,
                kind: event.kind, eventID: event.id
            )
        }
        return event.kind == .agentMessage ? event.id : "\(event.kind.rawValue)-\(event.sessionID)"
    }

    nonisolated static func collapseIdentifier(
        for retraction: RemoteNotificationRetractionDTO
    ) -> String {
        eventCollapseIdentifier(
            hostID: retraction.hostID, sessionID: retraction.sessionID,
            kind: retraction.kind, eventID: retraction.eventID
        )
    }

    nonisolated private static func eventCollapseIdentifier(
        hostID: String, sessionID: String, kind: RemoteNotificationKind, eventID: String
    ) -> String {
        // An old removal must never replace a newer alert in APNs' queue. Length-prefix the
        // opaque identifiers so separator characters cannot create an ambiguous identity.
        let identity = [hostID, sessionID, kind.rawValue, eventID]
            .map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func envelope(
        for event: RemoteNotificationEventDTO,
        playsSound: Bool,
        soundName: String? = nil
    ) -> Envelope {
        Envelope(
            aps: .init(
                alert: .init(
                    title: event.title,
                    body: event.body,
                    titleLocalizationKey: event.titleLocalization?.key,
                    titleLocalizationArguments: event.titleLocalization?.arguments,
                    bodyLocalizationKey: event.bodyLocalization?.key,
                    bodyLocalizationArguments: event.bodyLocalization?.arguments
                ),
                sound: RemoteThemeSoundDelivery.apsSound(playsSound: playsSound, themeSoundName: soundName),
                threadID: event.sessionID,
                category: event.kind == .permissionRequest
                    ? "THREADING_PERMISSION"
                    : "THREADING_SESSION",
                interruptionLevel: Self.interruptionLevel(for: event.kind)
            ),
            event: event
        )
    }

    private func authorizationToken(now: TimeInterval = Date().timeIntervalSince1970) -> String? {
        if let cachedJWT, now - cachedJWT.issuedAt < 50 * 60 {
            return cachedJWT.value
        }
        let header = Self.base64URL(Data(
            #"{"alg":"ES256","kid":"\#(configuration.keyID)"}"#.utf8
        ))
        let claims = Self.base64URL(Data(
            #"{"iss":"\#(configuration.teamID)","iat":\#(Int(now))}"#.utf8
        ))
        let signingInput = "\(header).\(claims)"
        guard let signature = try? configuration.privateKey.signature(
            for: Data(signingInput.utf8)
        ) else { return nil }
        let token = "\(signingInput).\(Self.base64URL(signature.rawRepresentation))"
        cachedJWT = (token, now)
        return token
    }

    nonisolated private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    nonisolated private static func responseReason(from data: Data) -> String? {
        guard !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object["reason"] as? String
    }
}

/// When a push may name the paired phone's installed theme sound instead of the default.
enum RemoteThemeSoundDelivery {
    /// The theme's sound is a preview of the host's appearance, so only an owner device that
    /// consented to previews, and still wants this kind's sound at all, may be sent its name.
    static func permits(
        _ kind: RemoteNotificationKind,
        includesResponsePreviews: Bool,
        authorization: RemoteAuthorization,
        soundEnabledKinds: Set<RemoteNotificationKind>
    ) -> Bool {
        includesResponsePreviews && authorization.canReadHostUsage && soundEnabledKinds.contains(kind)
    }

    /// The `aps.sound` value: silence wins, an accepted theme sound name next, then "default".
    static func apsSound(playsSound: Bool, themeSoundName: String?) -> String? {
        guard playsSound else { return nil }
        return themeSoundName.flatMap { RemoteThemeSound.acceptsName($0) ? $0 : nil } ?? "default"
    }
}
