import XCTest
import ThreadingController
import ThreadingRemoteKit
@testable import Threading

@MainActor
final class RemoteNotificationSubscriptionStoreTests: XCTestCase {
    private let productionServiceURL = URL(string: "https://remote.threading.codes")!
    private let developmentServiceURL = URL(string: "https://dev.remote.threading.codes")!

    func testRegistrationSurvivesServiceRestartWhenCapabilityIsStillCurrent() throws {
        let store = ControllableNotificationSubscriptionStore()
        let authorization = ownerAuthorization()
        let first = RemoteNotificationService(subscriptionStore: store)

        XCTAssertEqual(
            first.register(registration(), deviceID: "phone-1", authorization: authorization),
            .registered(RemoteNotificationRegistrationResponseDTO(delivery: .live))
        )
        XCTAssertEqual(first.activeSubscriptionCount, 1)
        XCTAssertEqual(store.subscriptions.count, 1)

        first.reset()
        XCTAssertEqual(first.activeSubscriptionCount, 0)

        let restarted = RemoteNotificationService(subscriptionStore: store)
        XCTAssertEqual(restarted.activeSubscriptionCount, 0)
        XCTAssertEqual(restarted.activate(authorizations: [authorization]), 1)
        XCTAssertEqual(restarted.activeSubscriptionCount, 1)
    }

    func testRestoreRequiresTheSameCurrentDeviceBoundCapability() {
        let store = ControllableNotificationSubscriptionStore(
            subscriptions: [subscriptionRecord()]
        )
        let service = RemoteNotificationService(subscriptionStore: store)
        let expired = ownerAuthorization(expiresAt: Date(timeIntervalSinceNow: -1))
        let otherDevice = RemoteAuthorization(
            shareID: "owner-1",
            capability: .interact,
            scope: .allSessions,
            boundDeviceID: "phone-2"
        )

        XCTAssertEqual(service.activate(authorizations: [expired, otherDevice]), 0)
        XCTAssertEqual(service.activeSubscriptionCount, 0)
        XCTAssertTrue(store.subscriptions.isEmpty, "orphaned metadata should be pruned")
    }

    func testRegistrationRequiresADeviceBoundCapability() {
        let store = ControllableNotificationSubscriptionStore()
        let service = RemoteNotificationService(subscriptionStore: store)
        let unbound = RemoteAuthorization(
            shareID: "owner-1",
            capability: .interact,
            scope: .allSessions
        )

        XCTAssertEqual(
            service.register(registration(), deviceID: "phone-1", authorization: unbound),
            .invalid
        )
        XCTAssertTrue(store.subscriptions.isEmpty)
        XCTAssertEqual(service.activeSubscriptionCount, 0)
    }

    func testRevocationDropsDeliveryEvenWhenCleanupFails() {
        let store = ControllableNotificationSubscriptionStore()
        let authorization = ownerAuthorization()
        let service = RemoteNotificationService(subscriptionStore: store)
        XCTAssertEqual(
            service.register(registration(), deviceID: "phone-1", authorization: authorization),
            .registered(RemoteNotificationRegistrationResponseDTO(delivery: .live))
        )

        store.failNextSave = true
        service.revoke(shareID: authorization.shareID)

        XCTAssertEqual(service.activeSubscriptionCount, 0)
        XCTAssertEqual(store.subscriptions.count, 1, "failed cleanup leaves only inert metadata")

        let restarted = RemoteNotificationService(subscriptionStore: store)
        XCTAssertEqual(restarted.activate(authorizations: []), 0)
        XCTAssertTrue(store.subscriptions.isEmpty)
    }

    func testRegistrationRotatesTokenWithoutAddingASecondDeviceRecord() {
        let store = ControllableNotificationSubscriptionStore()
        let service = RemoteNotificationService(subscriptionStore: store)
        let authorization = ownerAuthorization()
        let oldToken = String(repeating: "ab", count: 32)
        let newToken = String(repeating: "cd", count: 32)

        XCTAssertEqual(
            service.register(
                registration(token: oldToken),
                deviceID: "phone-1",
                authorization: authorization
            ),
            .registered(RemoteNotificationRegistrationResponseDTO(delivery: .live))
        )
        XCTAssertEqual(
            service.register(
                registration(token: newToken),
                deviceID: "phone-1",
                authorization: authorization
            ),
            .registered(RemoteNotificationRegistrationResponseDTO(delivery: .live))
        )

        XCTAssertEqual(store.subscriptions.count, 1)
        XCTAssertEqual(store.subscriptions.first?.deviceToken, newToken)
    }

    func testHostedRegistrationPersistsOpaqueRecipientAndAdvertisesPush() {
        let store = ControllableNotificationSubscriptionStore()
        let service = RemoteNotificationService(subscriptionStore: store)
        service.configureHostedPushSender(
            serviceURL: { self.developmentServiceURL },
            isAvailable: { true }
        ) { _, _, _ in
            RemoteAPNSDeliveryResult(statusCode: 200, reason: "", apnsID: nil)
        }
        let registrationID = "th_push_" + String(repeating: "a", count: 43)

        XCTAssertEqual(
            service.register(
                registration(hostedRegistrationID: registrationID),
                deviceID: "phone-1",
                authorization: ownerAuthorization()
            ),
            .registered(RemoteNotificationRegistrationResponseDTO(delivery: .push))
        )
        XCTAssertEqual(store.subscriptions.first?.hostedRegistrationID, registrationID)
        XCTAssertEqual(
            store.subscriptions.first?.hostedServiceURL,
            developmentServiceURL.absoluteString
        )

        let restarted = RemoteNotificationService(subscriptionStore: store)
        restarted.configureHostedPushSender(
            serviceURL: { self.developmentServiceURL },
            isAvailable: { true }
        ) { _, _, _ in
            RemoteAPNSDeliveryResult(statusCode: 200, reason: "", apnsID: nil)
        }
        XCTAssertEqual(restarted.activate(authorizations: [ownerAuthorization()]), 1)
    }

    func testFailedHostedRefreshKeepsMatchingPushBindingAndUpdatesConsent() {
        let store = ControllableNotificationSubscriptionStore()
        let service = RemoteNotificationService(subscriptionStore: store)
        service.configureHostedPushSender(
            serviceURL: { self.developmentServiceURL },
            isAvailable: { true }
        ) { _, _, _ in
            RemoteAPNSDeliveryResult(statusCode: 200, reason: "", apnsID: nil)
        }
        let registrationID = "th_push_" + String(repeating: "a", count: 43)
        let authorization = ownerAuthorization()
        XCTAssertEqual(
            service.register(
                registration(hostedRegistrationID: registrationID),
                deviceID: "phone-1",
                authorization: authorization
            ),
            .registered(.init(delivery: .push))
        )

        let failedRefresh = RemoteNotificationRegistrationDTO(
            deviceToken: String(repeating: "ab", count: 32),
            preserveHostedRegistration: true,
            environment: .sandbox,
            enabledKinds: [.permissionRequest],
            soundEnabledKinds: []
        )
        XCTAssertEqual(
            service.register(failedRefresh, deviceID: "phone-1", authorization: authorization),
            .registered(.init(delivery: .push))
        )
        XCTAssertEqual(store.subscriptions.first?.hostedRegistrationID, registrationID)
        XCTAssertEqual(store.subscriptions.first?.enabledKinds, [.permissionRequest])
        XCTAssertEqual(store.subscriptions.first?.soundEnabledKinds, [])

        let explicitLiveOnly = RemoteNotificationRegistrationDTO(
            deviceToken: String(repeating: "ab", count: 32),
            environment: .sandbox,
            enabledKinds: [.permissionRequest]
        )
        XCTAssertEqual(
            service.register(
                explicitLiveOnly, deviceID: "phone-1", authorization: authorization
            ),
            .registered(.init(delivery: .live))
        )
        XCTAssertNil(store.subscriptions.first?.hostedRegistrationID)
    }

    func testFailedHostedRefreshDoesNotReuseBindingForChangedTokenOrService() {
        let store = ControllableNotificationSubscriptionStore()
        let service = RemoteNotificationService(subscriptionStore: store)
        var activeServiceURL = developmentServiceURL
        service.configureHostedPushSender(
            serviceURL: { activeServiceURL },
            isAvailable: { true }
        ) { _, _, _ in
            RemoteAPNSDeliveryResult(statusCode: 200, reason: "", apnsID: nil)
        }
        let authorization = ownerAuthorization()
        let registrationID = "th_push_" + String(repeating: "a", count: 43)
        _ = service.register(
            registration(hostedRegistrationID: registrationID),
            deviceID: "phone-1",
            authorization: authorization
        )

        let rotatedToken = RemoteNotificationRegistrationDTO(
            deviceToken: String(repeating: "cd", count: 32),
            preserveHostedRegistration: true,
            environment: .sandbox,
            enabledKinds: [.agentMessage]
        )
        XCTAssertEqual(
            service.register(rotatedToken, deviceID: "phone-1", authorization: authorization),
            .registered(.init(delivery: .live))
        )
        XCTAssertNil(store.subscriptions.first?.hostedRegistrationID)

        _ = service.register(
            registration(token: String(repeating: "cd", count: 32),
                         hostedRegistrationID: registrationID),
            deviceID: "phone-1",
            authorization: authorization
        )
        activeServiceURL = productionServiceURL
        XCTAssertEqual(
            service.register(rotatedToken, deviceID: "phone-1", authorization: authorization),
            .registered(.init(delivery: .live))
        )
        XCTAssertNil(store.subscriptions.first?.hostedRegistrationID)
    }

    func testFailedHostedRefreshDoesNotReuseBindingAcrossEnvironments() {
        let store = ControllableNotificationSubscriptionStore()
        let service = RemoteNotificationService(subscriptionStore: store)
        service.configureHostedPushSender(
            serviceURL: { self.developmentServiceURL },
            isAvailable: { true }
        ) { _, _, _ in
            RemoteAPNSDeliveryResult(statusCode: 200, reason: "", apnsID: nil)
        }
        let authorization = ownerAuthorization()
        _ = service.register(
            registration(hostedRegistrationID: "th_push_" + String(repeating: "a", count: 43)),
            deviceID: "phone-1",
            authorization: authorization
        )

        let productionRefresh = RemoteNotificationRegistrationDTO(
            deviceToken: String(repeating: "ab", count: 32),
            preserveHostedRegistration: true,
            environment: .production,
            enabledKinds: [.agentMessage]
        )
        XCTAssertEqual(
            service.register(productionRefresh, deviceID: "phone-1", authorization: authorization),
            .registered(.init(delivery: .live))
        )
        XCTAssertNil(store.subscriptions.first?.hostedRegistrationID)
    }

    /// A phone that just minted a registration has nothing to preserve, so a request asking for
    /// both is malformed rather than a choice the Mac should make on its behalf.
    func testPreservationRequestCarryingANewRegistrationIsRefused() {
        let store = ControllableNotificationSubscriptionStore()
        let service = RemoteNotificationService(subscriptionStore: store)
        let contradictory = RemoteNotificationRegistrationDTO(
            deviceToken: String(repeating: "ab", count: 32),
            hostedRegistrationID: "th_push_" + String(repeating: "a", count: 43),
            preserveHostedRegistration: true,
            environment: .sandbox,
            enabledKinds: [.agentMessage]
        )
        XCTAssertEqual(
            service.register(contradictory, deviceID: "phone-1", authorization: ownerAuthorization()),
            .invalid
        )
        XCTAssertTrue(store.subscriptions.isEmpty)
    }

    func testRequestedRecipientMemberNamesAreThatChatsMembersOnly() {
        let service = RemoteNotificationService(
            subscriptionStore: ControllableNotificationSubscriptionStore()
        )
        let chat = SessionID()
        let otherChat = SessionID()
        _ = service.register(registration(), deviceID: "phone-1", authorization: ownerAuthorization())
        XCTAssertEqual(service.requestedRecipientMemberNames(for: chat), [])

        for (id, name, session) in [("anna", "Anna", chat), ("ben", "Ben", otherChat)] {
            let authorization = RemoteAuthorization(
                shareID: "share-\(id)",
                capability: .interact,
                scope: .session(session),
                member: RemoteMember(id: id, displayName: name, deviceID: "phone-\(id)")
            )
            XCTAssertEqual(
                service.register(registration(), deviceID: "phone-\(id)", authorization: authorization),
                .registered(.init(delivery: .live))
            )
        }

        XCTAssertEqual(service.requestedRecipientMemberNames(for: chat), ["Anna"])
        XCTAssertEqual(service.requestedRecipientMemberNames(for: otherChat), ["Ben"])
    }

    func testHostedBrokerDoesNotClaimPushWithoutValidOpaqueRecipient() {
        let store = ControllableNotificationSubscriptionStore()
        let service = RemoteNotificationService(subscriptionStore: store)
        service.configureHostedPushSender(
            serviceURL: { self.developmentServiceURL },
            isAvailable: { true }
        ) { _, _, _ in
            RemoteAPNSDeliveryResult(statusCode: 200, reason: "", apnsID: nil)
        }

        XCTAssertEqual(
            service.register(
                registration(),
                deviceID: "phone-1",
                authorization: ownerAuthorization()
            ),
            .registered(RemoteNotificationRegistrationResponseDTO(delivery: .live))
        )
        XCTAssertEqual(
            service.register(
                registration(hostedRegistrationID: "raw-apns-token"),
                deviceID: "phone-1",
                authorization: ownerAuthorization()
            ),
            .invalid
        )
    }

    func testHostedRegistrationIsScopedToTheServiceThatMintedIt() {
        XCTAssertTrue(RemoteNotificationService.hostedRegistration(
            serviceURL: developmentServiceURL.absoluteString,
            belongsTo: developmentServiceURL.absoluteString
        ))
        XCTAssertFalse(RemoteNotificationService.hostedRegistration(
            serviceURL: productionServiceURL.absoluteString,
            belongsTo: developmentServiceURL.absoluteString
        ))
        XCTAssertFalse(RemoteNotificationService.hostedRegistration(
            serviceURL: nil,
            belongsTo: developmentServiceURL.absoluteString
        ), "legacy registrations stay inert until the phone refreshes them")
    }

    func testLegacyHostedRegistrationDecodesWithoutGuessingAService() throws {
        let legacyJSON: [String: Any] = [
            "shareID": "owner-1",
            "deviceID": "phone-1",
            "deviceToken": String(repeating: "ab", count: 32),
            "hostedRegistrationID": "th_push_" + String(repeating: "a", count: 43),
            "environment": "sandbox",
            "enabledKinds": ["turnCompleted"],
            "soundEnabledKinds": ["turnCompleted"],
        ]
        let data = try JSONSerialization.data(withJSONObject: legacyJSON)

        let record = try JSONDecoder().decode(
            RemoteNotificationSubscriptionRecord.self,
            from: data
        )

        XCTAssertNil(record.hostedServiceURL)
        XCTAssertTrue(record.capabilities.isEmpty)
        XCTAssertFalse(record.includesResponsePreviews)
        XCTAssertTrue(RemoteNotificationSubscriptionDefaults.isValid([record]))
        XCTAssertFalse(RemoteNotificationService.hostedRegistration(
            serviceURL: record.hostedServiceURL,
            belongsTo: developmentServiceURL.absoluteString
        ))
    }

    func testPreviewConsentRequiresAdvertisedCapability() {
        var record = subscriptionRecord()
        record = RemoteNotificationSubscriptionRecord(
            shareID: record.shareID,
            deviceID: record.deviceID,
            deviceToken: record.deviceToken,
            environment: record.environment,
            enabledKinds: record.enabledKinds,
            soundEnabledKinds: record.soundEnabledKinds,
            includesResponsePreviews: true
        )
        XCTAssertFalse(RemoteNotificationSubscriptionDefaults.isValid([record]))

        let capable = RemoteNotificationSubscriptionRecord(
            shareID: record.shareID,
            deviceID: record.deviceID,
            deviceToken: record.deviceToken,
            environment: record.environment,
            enabledKinds: record.enabledKinds,
            soundEnabledKinds: record.soundEnabledKinds,
            capabilities: [.turnCompletionPreview, .notificationRetraction],
            includesResponsePreviews: true
        )
        XCTAssertTrue(RemoteNotificationSubscriptionDefaults.isValid([capable]))
    }

    func testFailedSaveNeverActivatesCandidateAndCanBeRetried() {
        let store = ControllableNotificationSubscriptionStore()
        let service = RemoteNotificationService(subscriptionStore: store)
        let authorization = ownerAuthorization()
        store.failNextSave = true

        XCTAssertEqual(
            service.register(registration(), deviceID: "phone-1", authorization: authorization),
            .persistenceUnavailable
        )
        XCTAssertEqual(service.activeSubscriptionCount, 0)
        XCTAssertTrue(store.subscriptions.isEmpty)

        XCTAssertEqual(
            service.register(registration(), deviceID: "phone-1", authorization: authorization),
            .registered(RemoteNotificationRegistrationResponseDTO(delivery: .live))
        )
        XCTAssertEqual(service.activeSubscriptionCount, 1)
    }

    func testUnreadableStoreBlocksRegistrationWithoutOverwritingIt() {
        let store = ControllableNotificationSubscriptionStore()
        store.loadError = TestStoreError.refused
        let service = RemoteNotificationService(subscriptionStore: store)

        XCTAssertNotNil(service.persistenceError)
        XCTAssertEqual(
            service.register(
                registration(),
                deviceID: "phone-1",
                authorization: ownerAuthorization()
            ),
            .persistenceUnavailable
        )
        XCTAssertEqual(store.saveCallCount, 0)
        XCTAssertEqual(service.activeSubscriptionCount, 0)
    }

    func testResetEverythingDeletesUnreadableStore() throws {
        let store = ControllableNotificationSubscriptionStore(
            subscriptions: [subscriptionRecord()]
        )
        store.loadError = TestStoreError.refused
        let service = RemoteNotificationService(subscriptionStore: store)

        try service.deleteAllForAppReset()

        XCTAssertTrue(store.subscriptions.isEmpty)
        XCTAssertNil(service.persistenceError)
        XCTAssertEqual(
            service.register(
                registration(),
                deviceID: "phone-1",
                authorization: ownerAuthorization()
            ),
            .registered(RemoteNotificationRegistrationResponseDTO(delivery: .live))
        )
    }

    func testValidationRejectsDuplicateKeysInvalidTokensAndSoundOutsideOptIn() {
        let record = subscriptionRecord()
        XCTAssertTrue(RemoteNotificationSubscriptionDefaults.isValid([record]))
        XCTAssertFalse(RemoteNotificationSubscriptionDefaults.isValid([record, record]))
        XCTAssertFalse(RemoteNotificationSubscriptionDefaults.isValid([
            RemoteNotificationSubscriptionRecord(
                shareID: record.shareID,
                deviceID: record.deviceID,
                deviceToken: "not-a-token",
                environment: record.environment,
                enabledKinds: record.enabledKinds,
                soundEnabledKinds: record.soundEnabledKinds
            ),
        ]))
        XCTAssertFalse(RemoteNotificationSubscriptionDefaults.isValid([
            RemoteNotificationSubscriptionRecord(
                shareID: record.shareID,
                deviceID: record.deviceID,
                deviceToken: record.deviceToken,
                environment: record.environment,
                enabledKinds: [.agentMessage],
                soundEnabledKinds: [.permissionRequest]
            ),
        ]))
    }

    func testValidationEnforcesTheAuthorizationStoreCardinalityBound() {
        let maximum = (0..<RemoteNotificationSubscriptionDefaults.maximumSubscriptions).map {
            RemoteNotificationSubscriptionRecord(
                shareID: "share-\($0)",
                deviceID: "phone-\($0)",
                deviceToken: String(repeating: "ab", count: 32),
                environment: .sandbox,
                enabledKinds: [.agentMessage],
                soundEnabledKinds: []
            )
        }

        XCTAssertTrue(RemoteNotificationSubscriptionDefaults.isValid(maximum))
        XCTAssertFalse(RemoteNotificationSubscriptionDefaults.isValid(maximum + [
            RemoteNotificationSubscriptionRecord(
                shareID: "overflow",
                deviceID: "overflow-phone",
                deviceToken: String(repeating: "cd", count: 32),
                environment: .sandbox,
                enabledKinds: [.agentMessage],
                soundEnabledKinds: []
            ),
        ]))
    }

    func testWorkroomChoicesPersistAndSayWhatEveryDeviceTurnedOff() throws {
        let store = ControllableNotificationSubscriptionStore()
        let person = WorkroomPersonID()
        let membership = RemoteAuthorization(shareID: "account-viktor", capability: .interact,
                                             scope: .workroomPerson(person), boundDeviceID: "phone-1")
        let service = RemoteNotificationService(subscriptionStore: store)
        let choosing = RemoteNotificationRegistrationDTO(
            deviceToken: String(repeating: "ab", count: 32),
            environment: .sandbox,
            enabledKinds: [.workroom],
            soundEnabledKinds: [.workroom],
            workroomEvents: [.question, .message, .unknown("digest")]
        )

        XCTAssertEqual(
            service.register(choosing, deviceID: "phone-1", authorization: membership),
            .registered(RemoteNotificationRegistrationResponseDTO(delivery: .live))
        )
        XCTAssertEqual(store.subscriptions.first?.workroomEvents, [.message, .question],
                       "a kind this Mac does not know is one it never sends")
        XCTAssertEqual(service.workroomReach(person: person).devices, 1)
        XCTAssertEqual(service.workroomReach(person: person).silenced, [.change, .closure, .reminder])
        XCTAssertEqual(service.workroomReach(person: WorkroomPersonID()).devices, 0, "another person's devices")

        let restarted = RemoteNotificationService(subscriptionStore: store)
        XCTAssertEqual(restarted.activate(authorizations: [membership]), 1)
        XCTAssertEqual(restarted.workroomReach(person: person).silenced, [.change, .closure, .reminder],
                       "the choice is read back from the saved record")
    }

    func testAPhoneThatPredatesWorkroomChoicesHearsEveryKind() {
        let store = ControllableNotificationSubscriptionStore()
        let person = WorkroomPersonID()
        let membership = RemoteAuthorization(shareID: "account-viktor", capability: .interact,
                                             scope: .workroomPerson(person), boundDeviceID: "phone-1")
        let service = RemoteNotificationService(subscriptionStore: store)
        let older = RemoteNotificationRegistrationDTO(
            deviceToken: String(repeating: "ab", count: 32),
            environment: .sandbox,
            enabledKinds: [.workroom]
        )

        _ = service.register(older, deviceID: "phone-1", authorization: membership)
        XCTAssertNil(store.subscriptions.first?.workroomEvents)
        XCTAssertEqual(service.workroomReach(person: person).silenced, [])
    }

    /// The owner tried the app as a person: one phone held the owner's pairing and the person's
    /// membership under the one device id a phone keeps for every pairing, so the owner's comment
    /// reached it as the person's news and told the owner their own words. A person's message to
    /// the owner came back the same way. The writer's devices are spared, and nobody else's.
    func testWorkroomNewsSparesTheDevicesOfWhoeverWroteIt() async {
        let service = RemoteNotificationService(subscriptionStore: ControllableNotificationSubscriptionStore())
        defer { service.reset() }
        var pushed: [String] = []
        var delivered: XCTestExpectation?
        service.configureHostedPushSender(serviceURL: { self.productionServiceURL }, isAvailable: { true }) {
            _, registration, _ in
            pushed.append(registration)
            delivered?.fulfill()
            return .init(statusCode: 200, reason: "Accepted", apnsID: nil)
        }
        let person = WorkroomPersonID()
        let ownerPairing = RemoteAuthorization(shareID: "owner-1", capability: .interact, scope: .allSessions,
                                               boundDeviceID: "owner-phone")
        func membership(on device: String) -> RemoteAuthorization {
            RemoteAuthorization(shareID: "account-david-test", capability: .interact,
                                scope: .workroomPerson(person), boundDeviceID: device)
        }
        func hostedID(_ name: String) -> String { "th_push_\(name)_" + String(repeating: "a", count: 40) }
        for (authorization, name) in [(ownerPairing, "owner"), (membership(on: "owner-phone"), "test"),
                                      (membership(on: "person-phone"), "person")] {
            let registration = RemoteNotificationRegistrationDTO(
                deviceToken: String(repeating: "ab", count: 32), hostedRegistrationID: hostedID(name),
                environment: .sandbox, enabledKinds: [.workroom], soundEnabledKinds: [.workroom]
            )
            XCTAssertEqual(
                service.register(registration, deviceID: authorization.boundDeviceID!, authorization: authorization),
                .registered(RemoteNotificationRegistrationResponseDTO(delivery: .push))
            )
        }
        let comment = RemoteNotificationEventDTO(kind: .workroom, hostID: "host", sessionID: "question",
                                                 title: "David commented", body: "Sounds good, go")

        delivered = expectation(description: "the person's own phone")
        XCTAssertEqual(service.deliverWorkroom(comment, person: person, badge: 1, news: .message,
                                               sparing: ["owner-phone"]), 1)
        await fulfillment(of: [delivered!], timeout: 2)
        XCTAssertEqual(pushed, [hostedID("person")], "the owner's comment reached the owner's phone")

        delivered = expectation(description: "every device of the person")
        delivered?.expectedFulfillmentCount = 2
        XCTAssertEqual(service.deliverWorkroom(comment, person: person, badge: 1, news: .message), 2,
                       "news nobody on a device wrote reaches all of the person's")
        await fulfillment(of: [delivered!], timeout: 2)

        delivered = nil
        XCTAssertEqual(service.deliverWorkroomToOwner(comment, withoutPreview: comment, sparing: ["owner-phone"]), 0,
                       "a message the person wrote on the owner's phone came back to it")
        delivered = expectation(description: "the owner's phone")
        XCTAssertEqual(service.deliverWorkroomToOwner(comment, withoutPreview: comment), 1,
                       "the agent bringing the owner in still reaches them there")
        await fulfillment(of: [delivered!], timeout: 2)
    }

    private func ownerAuthorization(
        expiresAt: Date? = nil
    ) -> RemoteAuthorization {
        RemoteAuthorization(
            shareID: "owner-1",
            capability: .interact,
            scope: .allSessions,
            expiresAt: expiresAt,
            boundDeviceID: "phone-1"
        )
    }

    private func registration(
        token: String = String(repeating: "ab", count: 32),
        hostedRegistrationID: String? = nil
    ) -> RemoteNotificationRegistrationDTO {
        RemoteNotificationRegistrationDTO(
            deviceToken: token,
            hostedRegistrationID: hostedRegistrationID,
            environment: .sandbox,
            enabledKinds: [.permissionRequest, .agentMessage],
            soundEnabledKinds: [.permissionRequest]
        )
    }

    private func subscriptionRecord() -> RemoteNotificationSubscriptionRecord {
        RemoteNotificationSubscriptionRecord(
            shareID: "owner-1",
            deviceID: "phone-1",
            deviceToken: String(repeating: "ab", count: 32),
            environment: .sandbox,
            enabledKinds: [.agentMessage, .permissionRequest],
            soundEnabledKinds: [.permissionRequest]
        )
    }
}

private enum TestStoreError: Error {
    case refused
}

private final class ControllableNotificationSubscriptionStore:
    RemoteNotificationSubscriptionPersisting
{
    var subscriptions: [RemoteNotificationSubscriptionRecord]
    var loadError: Error?
    var failNextSave = false
    private(set) var saveCallCount = 0

    init(subscriptions: [RemoteNotificationSubscriptionRecord] = []) {
        self.subscriptions = subscriptions
    }

    func load() throws -> [RemoteNotificationSubscriptionRecord] {
        if let loadError { throw loadError }
        return subscriptions
    }

    func save(_ subscriptions: [RemoteNotificationSubscriptionRecord]) throws {
        saveCallCount += 1
        if failNextSave {
            failNextSave = false
            throw TestStoreError.refused
        }
        self.subscriptions = subscriptions
    }

    func deleteAll() throws {
        subscriptions = []
        loadError = nil
    }
}
