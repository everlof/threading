import Foundation
import ThreadingPeerTransport
import ThreadingRemoteKit
import XCTest
@testable import ThreadingMobile

/// Which route carries the sockets: the one that answered the catalogue last.
///
/// The 2026-09-06 iOS report dialled a hosted loopback origin every second, failing in 20 ms,
/// while every conditional refresh beside it answered `304` over Tailscale. These pin the rule
/// that ends that: a prepared tunnel carries the sockets only when hosted is what answered last,
/// and only while the tunnel stands.
final class MobileLiveRoutePolicyTests: XCTestCase {
    private enum Fixture {
        static let now = Date(timeIntervalSince1970: 1_800_000_000)
        static let token = "bearer-fixture"
        static let tailnetURL = URL(string: "https://david-mac.tailnet-demo.ts.net:8443/")!
        static let loopbackURL = URL(string: "http://127.0.0.1:53817/")!
        static let replacementLoopbackURL = URL(string: "http://127.0.0.1:53818/")!
        static let hostedLink = RemoteConnectionLink(baseURL: loopbackURL, token: token)!
        static let replacementHostedLink = RemoteConnectionLink(
            baseURL: replacementLoopbackURL,
            token: token
        )!

        static func host(activeKind: RemoteHostEndpointKind? = .tailscale) -> PairedRemoteHost {
            PairedRemoteHost(
                id: "mac",
                hostID: "mac",
                shareID: "my-devices",
                scope: "all",
                name: "Mac",
                link: RemoteConnectionLink(baseURL: tailnetURL, token: token)!,
                lastConnectedAt: now,
                endpoints: [
                    RemoteHostEndpointDTO(kind: .tailscale, baseURL: tailnetURL, isStable: true),
                ],
                connectionPolicy: .privateOnly,
                activeEndpointKind: activeKind
            )
        }

        static func answered(
            over kind: RemoteHostEndpointKind,
            at url: URL,
            isHosted: Bool,
            hostID: String = "mac"
        ) -> MobileConnectionRecord {
            MobileConnectionRecord(
                hostID: hostID,
                kind: kind,
                baseURL: url,
                isHosted: isHosted,
                connectedAt: now,
                metrics: nil,
                serverProtocol: nil
            )
        }
    }

    /// The report's shape: Tailscale answered the catalogue, and a hosted tunnel had been
    /// prepared beside it. The sockets go where the answer came from.
    func testTheSocketsFollowTheRouteThatAnsweredLast() {
        let host = Fixture.host()
        let route = MobileLiveRoutePolicy.route(
            for: host,
            lastConnection: Fixture.answered(over: .tailscale, at: Fixture.tailnetURL, isHosted: false),
            hostedLink: Fixture.hostedLink
        )
        XCTAssertEqual(route, MobileLiveRoute(link: host.link, kind: .tailscale, isHosted: false))
    }

    func testAHostedAnswerKeepsTheSocketsOnTheTunnel() {
        let route = MobileLiveRoutePolicy.route(
            for: Fixture.host(activeKind: .hosted),
            lastConnection: Fixture.answered(over: .hosted, at: Fixture.loopbackURL, isHosted: true),
            hostedLink: Fixture.hostedLink
        )
        XCTAssertEqual(route, MobileLiveRoute(link: Fixture.hostedLink, kind: .hosted, isHosted: true))
    }

    /// Hosted answered, then its tunnel ended: the origin in memory is no route, and the kind is
    /// read from the paired address rather than from the record still saying "hosted".
    func testATunnelThatHasEndedIsNotARoute() {
        let host = Fixture.host(activeKind: .hosted)
        let route = MobileLiveRoutePolicy.route(
            for: host,
            lastConnection: Fixture.answered(over: .hosted, at: Fixture.loopbackURL, isHosted: true),
            hostedLink: nil
        )
        XCTAssertEqual(route, MobileLiveRoute(link: host.link, kind: .tailscale, isHosted: false))
    }

    func testAMacThatHasNotAnsweredYetGetsItsPairedLink() {
        let host = Fixture.host()
        let route = MobileLiveRoutePolicy.route(
            for: host,
            lastConnection: nil,
            hostedLink: Fixture.hostedLink
        )
        XCTAssertEqual(route, MobileLiveRoute(link: host.link, kind: .tailscale, isHosted: false))
    }

    func testAnotherMacsAnswerDoesNotChooseThisOnesRoute() {
        let host = Fixture.host()
        let route = MobileLiveRoutePolicy.route(
            for: host,
            lastConnection: Fixture.answered(
                over: .hosted,
                at: Fixture.loopbackURL,
                isHosted: true,
                hostID: "another-mac"
            ),
            hostedLink: Fixture.hostedLink
        )
        XCTAssertEqual(route, MobileLiveRoute(link: host.link, kind: .tailscale, isHosted: false))
    }

    /// The 2026-09-21 report lost its hosted tunnel during a path change, prepared another while
    /// racing LAN, and then received the LAN catalogue. The constructible client therefore moved
    /// hosted -> LAN -> hosted -> LAN, but those first two moves were not answers and restarted
    /// the same terminal dial each time. Adoption stays on the committed hosted answer until LAN
    /// actually wins.
    func testSessionAdoptionWaitsForARouteToAnswer() {
        let hostedAnswer = Fixture.answered(
            over: .hosted,
            at: Fixture.loopbackURL,
            isHosted: true
        )
        let host = Fixture.host(activeKind: .hosted)

        let safeClientAfterTunnelLoss = MobileLiveRoutePolicy.route(
            for: host,
            lastConnection: hostedAnswer,
            hostedLink: nil
        )
        XCTAssertEqual(
            safeClientAfterTunnelLoss,
            MobileLiveRoute(link: host.link, kind: .tailscale, isHosted: false),
            "a new request must not dial the ended tunnel"
        )
        XCTAssertEqual(
            MobileRouteAdoptionPolicy.identity(
                activeHostID: host.id,
                lastConnection: hostedAnswer
            ),
            MobileRouteIdentity(origin: Fixture.loopbackURL, endpointKind: .hosted),
            "a provisional fallback is not an authenticated route move"
        )

        let safeClientAfterReplacementPreparation = MobileLiveRoutePolicy.route(
            for: host,
            lastConnection: hostedAnswer,
            hostedLink: Fixture.replacementHostedLink
        )
        XCTAssertEqual(
            safeClientAfterReplacementPreparation,
            MobileLiveRoute(
                link: Fixture.replacementHostedLink,
                kind: .hosted,
                isHosted: true
            ),
            "a new request may use the standing replacement tunnel"
        )
        XCTAssertEqual(
            MobileRouteAdoptionPolicy.identity(
                activeHostID: host.id,
                lastConnection: hostedAnswer
            ),
            MobileRouteIdentity(origin: Fixture.loopbackURL, endpointKind: .hosted),
            "tunnel preparation alone does not supersede an unanswered dial"
        )

        let lanAnswer = Fixture.answered(
            over: .lan,
            at: host.link.baseURL,
            isHosted: false
        )
        XCTAssertEqual(
            MobileRouteAdoptionPolicy.identity(
                activeHostID: host.id,
                lastConnection: lanAnswer
            ),
            MobileRouteIdentity(origin: host.link.baseURL, endpointKind: .lan),
            "the winning catalogue response commits the adoption"
        )
    }

    func testSessionAdoptionDoesNotCrossHostsOrInventAnUnansweredRoute() {
        XCTAssertNil(
            MobileRouteAdoptionPolicy.identity(activeHostID: "mac", lastConnection: nil)
        )
        XCTAssertNil(
            MobileRouteAdoptionPolicy.identity(
                activeHostID: "another-mac",
                lastConnection: Fixture.answered(
                    over: .hosted,
                    at: Fixture.loopbackURL,
                    isHosted: true
                )
            )
        )
    }
}

final class HostedRemoteConnectionManagerTests: XCTestCase {
    func testLegacyHostedFingerprintIsNotAProofOfPairing() async throws {
        var legacy = try host()
        legacy.link = RemoteConnectionLink(baseURL: URL(string: "http://127.0.0.1:53817")!, token: "fixture-bearer")!
        legacy.pinnedFingerprint = RemoteHostFingerprint(certificateDER: Data("untrusted api/me".utf8)).hex
        XCTAssertTrue(legacy.candidates.isEmpty, "A saved tunnel port may now belong to another process")
        let manager = HostedRemoteConnectionManager { _, _, _ in
            XCTFail("Legacy hosted identity must be paired again before signaling")
            return HostedTunnelFixture()
        }
        do {
            _ = try await manager.route(for: legacy)
            XCTFail("An unpinned legacy pairing must be refused")
        } catch HostedRemoteConnectionManager.Failure.pairingRequired {}
    }

    func testHTTPFromAConnectorIsNotInstalledAsADirectRoute() async throws {
        let tunnel = HostedTunnelFixture(origin: URL(string: "http://127.0.0.1:53817")!)
        let manager = HostedRemoteConnectionManager { _, _, _ in tunnel }
        do {
            _ = try await manager.route(for: host())
            XCTFail("The native client must not downgrade to HTTP")
        } catch {
            XCTAssertFalse(tunnel.isActive)
        }
    }

    func testConcurrentCallersKeepTheSharedTunnelAlive() async throws {
        let tunnel = HostedTunnelFixture()
        let gate = HostedTunnelGate(tunnel: tunnel)
        let started = expectation(description: "connector started")
        let callers = expectation(description: "callers started")
        callers.expectedFulfillmentCount = 16
        let manager = HostedRemoteConnectionManager { _, _, _ in
            started.fulfill()
            return await gate.connect()
        }
        let host = try host()
        let tasks = (0..<16).map { _ in
            Task {
                callers.fulfill()
                return try await manager.route(for: host)
            }
        }
        await fulfillment(of: [started, callers], timeout: 2)
        // Let the callers enter the actor while its connector is deliberately suspended.
        try await Task.sleep(for: .milliseconds(50))
        await gate.open()
        for task in tasks {
            let route = try await task.value
            XCTAssertTrue(try XCTUnwrap(route).isActive)
        }
        let connections = await gate.connections
        XCTAssertEqual(connections, 1)
        XCTAssertTrue(tunnel.isActive)
        await manager.invalidate()
        XCTAssertFalse(tunnel.isActive)
    }

    func testInvalidationDisposesOfALateConnectionWithoutRestoringItsRoute() async throws {
        let tunnel = HostedTunnelFixture()
        let gate = HostedTunnelGate(tunnel: tunnel)
        let started = expectation(description: "connector started")
        let manager = HostedRemoteConnectionManager { _, _, _ in
            started.fulfill()
            return await gate.connect()
        }
        let host = try host()
        let task = Task { try await manager.route(for: host) }
        await fulfillment(of: [started], timeout: 2)
        await manager.invalidate()
        await gate.open()
        do {
            _ = try await task.value
            XCTFail("A cancelled preparation must not restore remote access")
        } catch is CancellationError {
            XCTAssertFalse(tunnel.isActive)
        }
    }

    func testAnEndedTunnelIsNotInstalled() async throws {
        let tunnel = HostedTunnelFixture()
        tunnel.stop()
        let manager = HostedRemoteConnectionManager { _, _, _ in tunnel }
        do {
            _ = try await manager.route(for: host())
            XCTFail("An ended tunnel is not a route")
        } catch is CancellationError {}
    }

    func testGuestRecoveryInvalidatesItsPairingRatherThanTheMacIdentity() async throws {
        let guest = try guest()
        let tunnel = HostedTunnelFixture()
        let manager = HostedRemoteConnectionManager { _, _, _ in tunnel }
        _ = try await manager.route(for: guest)

        await manager.invalidate(pairingID: "mac:share:another-member")
        XCTAssertTrue(tunnel.isActive, "another membership must not tear down this guest's tunnel")
        await manager.invalidate(pairingID: guest.id)
        XCTAssertFalse(tunnel.isActive, "recovery must retire the failed guest tunnel before retrying")
        await manager.invalidate()
    }

    func testGuestRecoveryRejectsAPendingTunnelAfterInvalidation() async throws {
        let guest = try guest()
        let tunnel = HostedTunnelFixture()
        let gate = HostedTunnelGate(tunnel: tunnel)
        let started = expectation(description: "guest connector started")
        let manager = HostedRemoteConnectionManager { _, _, _ in
            started.fulfill()
            return await gate.connect()
        }
        let connecting = Task { try await manager.route(for: guest) }
        await fulfillment(of: [started], timeout: 2)
        await manager.invalidate(pairingID: guest.id)
        await gate.open()
        do {
            _ = try await connecting.value
            XCTFail("a cancelled guest attempt must not restore its tunnel")
        } catch is CancellationError {}
        XCTAssertFalse(tunnel.isActive)
        await manager.invalidate()
    }

    // MARK: One slot per pairing

    /// The 2026-11-23 incident. A phone held a workroom membership and a shared chat on one Mac,
    /// both reached only through the hosted service. Registering the chat for notifications at
    /// launch installed its own tunnel, and installing it stopped the workroom's under the inbox.
    func testAnotherPairingsWalkLeavesTheShownPairingsTunnelStanding() async throws {
        let bank = HostedTunnelBank()
        let manager = HostedRemoteConnectionManager { _, credential, _ in bank.connect(credential) }
        let workroom = try guest("workroom")
        let chat = try guest("chat")

        let shown = try await routed(manager, workroom)
        let borrowed = try await routed(manager, chat, .transient)
        XCTAssertTrue(shown.isActive, "the chat's registration must not stop the workroom's tunnel")
        XCTAssertTrue(borrowed.isActive)
        XCTAssertNotEqual(shown.link.baseURL, borrowed.link.baseURL)

        let again = try await routed(manager, workroom)
        XCTAssertEqual(again.link.baseURL, shown.link.baseURL, "the workroom keeps its own tunnel")
        XCTAssertEqual(bank.connections(for: "guest-workroom"), 1)
        XCTAssertEqual(bank.connections(for: "guest-chat"), 1)
        await manager.invalidate()
        XCTAssertFalse(shown.isActive)
        XCTAssertFalse(borrowed.isActive)
    }

    /// The other half of the single slot: asking for a second pairing cancelled the first one's
    /// negotiation, so a launch whose registration overlapped the first refresh lost that refresh.
    func testAnotherPairingDoesNotCancelTheShownPairingsNegotiation() async throws {
        let bank = HostedTunnelBank()
        let workroomTunnel = HostedTunnelFixture(origin: URL(string: "https://127.0.0.1:53830")!)
        let gate = HostedTunnelGate(tunnel: workroomTunnel)
        let started = expectation(description: "the workroom's connector started")
        let manager = HostedRemoteConnectionManager { _, credential, _ in
            guard credential.deviceID == "guest-workroom" else { return bank.connect(credential) }
            started.fulfill()
            return await gate.connect()
        }
        let workroom = try guest("workroom")
        let negotiating = Task { try await manager.route(for: workroom) }
        await fulfillment(of: [started], timeout: 2)

        _ = try await manager.route(for: guest("chat"), retention: .transient)
        await gate.open()
        let route = try await negotiating.value
        XCTAssertTrue(try XCTUnwrap(route).isActive)
        XCTAssertTrue(workroomTunnel.isActive)
        await manager.invalidate()
    }

    func testATransientTunnelEndsAfterItsLifetimeWhileTheShownOneStands() async throws {
        let bank = HostedTunnelBank()
        let manager = HostedRemoteConnectionManager(transientLifetime: .milliseconds(100)) { _, credential, _ in
            bank.connect(credential)
        }
        let shown = try await routed(manager, guest("workroom"))
        let borrowed = try await routed(manager, guest("chat"), .transient)

        let ended = try await eventually { !borrowed.isActive }
        XCTAssertTrue(ended, "nothing asked for the chat's tunnel again, so it ends")
        XCTAssertTrue(shown.isActive, "the shown pairing's tunnel has no lifetime")
        await manager.invalidate()
    }

    func testTheFormerSelectionEndsLikeATransientTunnel() async throws {
        let bank = HostedTunnelBank()
        let manager = HostedRemoteConnectionManager(transientLifetime: .milliseconds(100)) { _, credential, _ in
            bank.connect(credential)
        }
        let former = try await routed(manager, guest("workroom"))
        let current = try await routed(manager, guest("chat"))
        XCTAssertTrue(former.isActive, "a request still in flight on the former selection is not cut")

        let ended = try await eventually { !former.isActive }
        XCTAssertTrue(ended)
        XCTAssertTrue(current.isActive)
        await manager.invalidate()
    }

    func testATransientRouteToTheShownPairingIsItsOwnTunnel() async throws {
        let bank = HostedTunnelBank()
        let manager = HostedRemoteConnectionManager(transientLifetime: .milliseconds(100)) { _, credential, _ in
            bank.connect(credential)
        }
        let workroom = try guest("workroom")
        let shown = try await routed(manager, workroom)
        let walked = try await routed(manager, workroom, .transient)
        XCTAssertEqual(walked.link.baseURL, shown.link.baseURL, "one pairing never holds two tunnels")
        XCTAssertEqual(bank.connections(for: "guest-workroom"), 1)

        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(shown.isActive, "a walk to the shown pairing does not make its tunnel transient")
        await manager.invalidate()
    }

    func testTransientTunnelsAreBoundedOldestFirst() async throws {
        let bank = HostedTunnelBank()
        let manager = HostedRemoteConnectionManager { _, credential, _ in bank.connect(credential) }
        let shown = try await routed(manager, guest("workroom"))
        var borrowed: [HostedRemoteRoute] = []
        for label in ["first", "second", "third"] {
            borrowed.append(try await routed(manager, guest(label), .transient))
        }
        XCTAssertEqual(HostedRemoteConnectionLimits.maximumTransientTunnels, 2)
        XCTAssertFalse(borrowed[0].isActive, "the oldest transient tunnel goes first")
        XCTAssertTrue(borrowed[1].isActive)
        XCTAssertTrue(borrowed[2].isActive)
        XCTAssertTrue(shown.isActive, "the bound never counts or retires the shown pairing's tunnel")
        await manager.invalidate()
    }

    func testInvalidatingEveryPairingEndsTransientTunnelsToo() async throws {
        let bank = HostedTunnelBank()
        let manager = HostedRemoteConnectionManager { _, credential, _ in bank.connect(credential) }
        let shown = try await routed(manager, guest("workroom"))
        let borrowed = try await routed(manager, guest("chat"), .transient)
        await manager.invalidate(pairingID: "mac:share:chat")
        XCTAssertFalse(borrowed.isActive)
        XCTAssertTrue(shown.isActive)
        _ = try await manager.route(for: guest("chat"), retention: .transient)
        await manager.invalidate()
        XCTAssertFalse(shown.isActive)
        XCTAssertTrue(bank.all.allSatisfy { !$0.isActive })
    }

    /// A route that must exist: every fixture's credential is usable.
    private func routed(
        _ manager: HostedRemoteConnectionManager,
        _ host: PairedRemoteHost,
        _ retention: HostedRemoteConnectionManager.Retention = .selected
    ) async throws -> HostedRemoteRoute {
        let route = try await manager.route(for: host, retention: retention)
        return try XCTUnwrap(route)
    }

    /// Polls a synchronous fact about the tunnels until it holds or `timeout` passes.
    private func eventually(
        within timeout: Duration = .seconds(3),
        _ condition: () -> Bool
    ) async throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    private func guest(_ label: String = "member") throws -> PairedRemoteHost {
        let owner = try host()
        var guest = PairedRemoteHost(
            id: "mac:share:\(label)", hostID: "mac", shareID: label, scope: "session",
            name: "Mac", link: owner.link, lastConnectedAt: Date(),
            hostedServiceURL: owner.hostedServiceURL
        )
        guest.hostedCredential = PeerDeviceServiceCredential(
            hostID: "mac", deviceID: "guest-\(label)",
            credential: try PeerControlPlaneBearer("fixture-guest-credential"),
            expiresAt: Date().addingTimeInterval(3600)
        )
        return guest
    }

    private func host() throws -> PairedRemoteHost {
        PairedRemoteHost(
            id: "mac", hostID: "mac", shareID: "my-devices", scope: "all", name: "Mac",
            link: RemoteConnectionLink(
                baseURL: URL(string: "https://mac.example")!, token: "fixture-bearer",
                pinnedFingerprintCode: RemoteHostFingerprint(certificateDER: Data("fixture".utf8)).pairingCode
            )!,
            lastConnectedAt: Date(),
            hostedServiceURL: URL(string: "https://service.example"),
            hostedCredential: PeerDeviceServiceCredential(
                hostID: "mac", deviceID: RemoteDeviceIdentity.current,
                credential: try PeerControlPlaneBearer("fixture-service-credential"),
                expiresAt: Date().addingTimeInterval(3600)
            )
        )
    }
}

@MainActor
final class MobileHostedMutationTests: XCTestCase {
    func testAChatRefusalDoesNotDisconnectTheMac() async throws {
        for guest in [false, true] {
            for status in [403, 404, 409, 422] {
                try await assertMutationFailure(
                    RemoteClientError.server(status: status), guest: guest, keepsTunnel: true
                )
            }
        }
    }

    func testTransportAndUnreadableResponsesStillRetireTheFailedTunnel() async throws {
        let failures: [any Error] = [
            URLError(.networkConnectionLost),
            RemoteClientError.invalidResponse,
            RemoteClientError.server(status: 503),
        ]
        for guest in [false, true] {
            for failure in failures {
                try await assertMutationFailure(failure, guest: guest, keepsTunnel: false)
            }
        }
    }

    /// The incident through the model: at launch the notification sync registers every pairing,
    /// and a pairing the app is not showing now borrows a tunnel of its own. The shown pairing's
    /// tunnel, the one under the workroom inbox, stands.
    func testARegistrationForAnotherPairingKeepsTheShownPairingsTunnel() async throws {
        let bank = HostedTunnelBank()
        let manager = HostedRemoteConnectionManager { _, credential, _ in bank.connect(credential) }
        let suite = "MobileHostedMutationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let workroom = try pairing("workroom", scope: RemoteShareScope.workroom.rawValue)
        let chat = try pairing("chat", scope: "session")
        let bytes = try JSONEncoder().encode([workroom, chat])
        let model = RemoteAppModel(
            continuity: MobileSessionContinuityStore(defaults: defaults),
            newSessionDefaults: MobileNewSessionDefaultsStore(defaults: defaults),
            themeCache: MobileThemeCacheStore(defaults: defaults),
            dashboardCache: MobileDashboardCacheStore(suiteName: suite),
            hostStore: RemoteHostStore(reader: { .success(bytes) }, writer: { _ in }),
            hostedConnections: manager,
            protectedDataAvailable: { true }
        )
        let restored = await model.restorePairedHostsIfNeeded()
        XCTAssertTrue(restored)
        XCTAssertEqual(model.activeHostID, workroom.id)

        let shownRoute = await model.hostedRegistrationRoute(for: workroom)
        let shown = try XCTUnwrap(shownRoute)
        let borrowedRoute = await model.hostedRegistrationRoute(for: chat)
        let borrowed = try XCTUnwrap(borrowedRoute)
        XCTAssertTrue(shown.isActive, "the chat's registration must leave the inbox's tunnel standing")
        XCTAssertTrue(borrowed.isActive)
        let againRoute = await model.hostedRegistrationRoute(for: workroom)
        let again = try XCTUnwrap(againRoute)
        XCTAssertEqual(again.link.baseURL, shown.link.baseURL)
        XCTAssertEqual(bank.connections(for: "guest-workroom"), 1)
        XCTAssertEqual(bank.connections(for: "guest-chat"), 1)
        await manager.invalidate()
    }

    /// The same pilot's second screenshot: a shared chat whose hosted credential the service no
    /// longer accepted opened to the transport package's English. Through the model, a guest's
    /// refused credential reads as the invitation having ended, and is not retried on its own.
    func testARefusedHostedCredentialEndsTheGuestsInvitationInItsOwnWords() async throws {
        let manager = HostedRemoteConnectionManager { _, _, _ in throw PeerRendezvousError.unauthorized }
        let suite = "MobileHostedMutationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bytes = try JSONEncoder().encode([try pairing("chat", scope: "session")])
        let model = RemoteAppModel(
            continuity: MobileSessionContinuityStore(defaults: defaults),
            newSessionDefaults: MobileNewSessionDefaultsStore(defaults: defaults),
            themeCache: MobileThemeCacheStore(defaults: defaults),
            dashboardCache: MobileDashboardCacheStore(suiteName: suite),
            hostStore: RemoteHostStore(reader: { .success(bytes) }, writer: { _ in }),
            hostedConnections: manager,
            protectedDataAvailable: { true }
        )
        let restored = await model.restorePairedHostsIfNeeded()
        XCTAssertTrue(restored)

        await model.refresh(reason: .userCheck)
        let failure = try XCTUnwrap(model.phase.failure)
        XCTAssertEqual(failure.cause, .authorizationLost)
        XCTAssertFalse(failure.shouldRetryAutomatically)
        XCTAssertEqual(
            failure.message,
            "This invitation no longer works on this iPhone. Ask the person who shared it with you for a new one."
        )
        await manager.invalidate()
    }

    private func pairing(_ label: String, scope: String) throws -> PairedRemoteHost {
        PairedRemoteHost(
            id: "mac:share:\(label)", hostID: "mac", shareID: label, scope: scope, name: "Mac",
            link: try XCTUnwrap(RemoteConnectionLink(
                baseURL: URL(string: "https://127.0.0.1:53999")!, token: "fixture-\(label)-bearer",
                pinnedFingerprintCode: RemoteHostFingerprint(certificateDER: Data("fixture".utf8)).pairingCode
            )),
            lastConnectedAt: Date(), endpoints: [], activeEndpointKind: .hosted,
            hostedServiceURL: URL(string: "https://service.example"),
            hostedCredential: PeerDeviceServiceCredential(
                hostID: "mac", deviceID: "guest-\(label)",
                credential: try PeerControlPlaneBearer("fixture-service-credential"),
                expiresAt: Date().addingTimeInterval(3600)
            )
        )
    }

    private func assertMutationFailure(
        _ failure: any Error, guest: Bool, keepsTunnel: Bool
    ) async throws {
        let tunnel = HostedTunnelFixture()
        let manager = HostedRemoteConnectionManager { _, _, _ in tunnel }
        let suite = "MobileHostedMutationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let host = PairedRemoteHost(
            id: guest ? "mac:share:member" : "mac", hostID: "mac",
            shareID: guest ? "member" : "owner", scope: guest ? "session" : "all", name: "Mac",
            link: try XCTUnwrap(RemoteConnectionLink(
                baseURL: tunnel.origin, token: "fixture-bearer",
                pinnedFingerprintCode: RemoteHostFingerprint(certificateDER: Data("fixture".utf8)).pairingCode
            )),
            lastConnectedAt: Date(), endpoints: [], activeEndpointKind: .hosted,
            hostedServiceURL: URL(string: "https://service.example"),
            hostedCredential: PeerDeviceServiceCredential(
                hostID: "mac", deviceID: guest ? "guest-member" : RemoteDeviceIdentity.current,
                credential: try PeerControlPlaneBearer("fixture-service-credential"),
                expiresAt: Date().addingTimeInterval(3600)
            )
        )
        let bytes = try JSONEncoder().encode([host])
        let model = RemoteAppModel(
            continuity: MobileSessionContinuityStore(defaults: defaults),
            newSessionDefaults: MobileNewSessionDefaultsStore(defaults: defaults),
            themeCache: MobileThemeCacheStore(defaults: defaults),
            dashboardCache: MobileDashboardCacheStore(suiteName: suite),
            hostStore: RemoteHostStore(reader: { .success(bytes) }, writer: { _ in }),
            hostedConnections: manager,
            protectedDataAvailable: { true }
        )
        let restored = await model.restorePairedHostsIfNeeded()
        XCTAssertTrue(restored)
        do {
            let _: Void = try await model.performMutation(for: host.id) { client, _ in
                XCTAssertEqual(client.link.baseURL, host.link.baseURL)
                XCTAssertEqual(client.link.token, host.link.token)
                throw failure
            }
            XCTFail("the refusal must reach the caller")
        } catch {
            XCTAssertEqual(error.localizedDescription, failure.localizedDescription)
        }
        XCTAssertEqual(tunnel.isActive, keepsTunnel, "guest=\(guest), failure=\(failure)")
        if keepsTunnel {
            let link = try await model.performMutation(for: host.id) { client, _ in client.link }
            XCTAssertEqual(link.baseURL, host.link.baseURL, "the next request reuses the answering route")
            XCTAssertEqual(link.token, host.link.token)
        }
        await manager.invalidate()
    }
}

/// One tunnel per connection, each on its own loopback port, remembered by the device identity
/// it was negotiated for, so a test can tell which pairing's tunnel stopped.
private final class HostedTunnelBank: @unchecked Sendable {
    private let lock = NSLock()
    private var tunnels: [(deviceID: String, tunnel: HostedTunnelFixture)] = []
    private var nextPort = 53_900

    func connect(_ credential: PeerDeviceServiceCredential) -> HostedTunnelFixture {
        lock.withLock {
            nextPort += 1
            let tunnel = HostedTunnelFixture(origin: URL(string: "https://127.0.0.1:\(nextPort)")!)
            tunnels.append((credential.deviceID, tunnel))
            return tunnel
        }
    }

    func connections(for deviceID: String) -> Int {
        lock.withLock { tunnels.filter { $0.deviceID == deviceID }.count }
    }

    var all: [HostedTunnelFixture] { lock.withLock { tunnels.map { $0.tunnel } } }
}

private final class HostedTunnelFixture: HostedRemoteTunnel, @unchecked Sendable {
    let origin: URL
    init(origin: URL = URL(string: "https://127.0.0.1:53817")!) { self.origin = origin }
    private let lock = NSLock()
    private var stopped = false
    var isActive: Bool { lock.withLock { !stopped } }
    func stop() { lock.withLock { stopped = true } }
}

private actor HostedTunnelGate {
    let tunnel: HostedTunnelFixture
    private(set) var connections = 0
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(tunnel: HostedTunnelFixture) { self.tunnel = tunnel }

    func connect() async -> HostedTunnelFixture {
        connections += 1
        if !isOpen { await withCheckedContinuation { waiters.append($0) } }
        return tunnel
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}

/// The order a sequential walk takes, and which attempt may replay a lost response.
///
/// After the 2026-09-06 relaunch, notification registration tried a refused Tailscale address, two
/// LAN addresses at sixteen seconds each, and only then the Tailscale address that had answered
/// the catalogue thirty-three seconds earlier. Every mutation negotiated a hosted tunnel first
/// and tried it first. These pin the plan that ends both.
final class MobileRouteWalkPlanTests: XCTestCase {
    private enum Fixture {
        static let now = Date(timeIntervalSince1970: 1_800_000_000)
        static let stableTailnet = URL(string: "https://mac-a.tailnet-demo.ts.net:8443/")!
        static let lanOne = URL(string: "https://192.168.1.42:8760/")!
        static let lanTwo = URL(string: "https://10.0.0.7:8760/")!
        static let answeringTailnet = URL(string: "https://mac-b.tailnet-demo.ts.net:8443/")!
        static let persistedOrder = [stableTailnet, lanOne, lanTwo, answeringTailnet]

        static func answered(_ url: URL, isHosted: Bool = false, hostID: String = "mac") -> MobileConnectionRecord {
            MobileConnectionRecord(
                hostID: hostID,
                kind: isHosted ? .hosted : .tailscale,
                baseURL: url,
                isHosted: isHosted,
                connectedAt: now,
                metrics: nil,
                serverProtocol: nil
            )
        }
    }

    private func plan(
        lastConnection: MobileConnectionRecord?,
        hasHostedRoute: Bool = true
    ) -> MobileRouteWalkPlan.Plan<URL> {
        MobileRouteWalkPlan.plan(
            direct: Fixture.persistedOrder,
            hasHostedRoute: hasHostedRoute,
            hostID: "mac",
            lastConnection: lastConnection,
            origin: { $0 }
        )
    }

    /// The report's registration walk: the address that answered last was attempt 4 of 14.
    func testTheRouteThatAnsweredLastLeadsAndHostedFollowsIt() {
        let plan = plan(lastConnection: Fixture.answered(Fixture.answeringTailnet))
        XCTAssertEqual(
            plan.direct,
            [Fixture.answeringTailnet, Fixture.stableTailnet, Fixture.lanOne, Fixture.lanTwo]
        )
        XCTAssertEqual(plan.steps, [.direct(0), .hosted, .direct(1), .direct(2), .direct(3)])
    }

    func testAHostedAnswerKeepsHostedFirstAndTheDirectOrderAlone() {
        let plan = plan(lastConnection: Fixture.answered(URL(string: "http://127.0.0.1:5001/")!, isHosted: true))
        XCTAssertEqual(plan.direct, Fixture.persistedOrder)
        XCTAssertEqual(plan.steps, [.hosted, .direct(0), .direct(1), .direct(2), .direct(3)])
    }

    func testNothingAnsweredYetWalksTheGivenOrderWithHostedFirst() {
        let plan = plan(lastConnection: nil)
        XCTAssertEqual(plan.direct, Fixture.persistedOrder)
        XCTAssertEqual(plan.steps, [.hosted, .direct(0), .direct(1), .direct(2), .direct(3)])
    }

    func testAnAnswerNoLongerAmongTheCandidatesChangesNothing() {
        let plan = plan(lastConnection: Fixture.answered(URL(string: "https://gone.example:8443/")!))
        XCTAssertEqual(plan.direct, Fixture.persistedOrder)
        XCTAssertEqual(plan.steps, [.hosted, .direct(0), .direct(1), .direct(2), .direct(3)])
    }

    func testAnotherMacsAnswerChangesNothing() {
        let plan = plan(lastConnection: Fixture.answered(Fixture.lanTwo, hostID: "other-mac"))
        XCTAssertEqual(plan.direct, Fixture.persistedOrder)
    }

    func testAMacWithoutAHostedRouteWalksOnlyItsAddresses() {
        let plan = plan(lastConnection: Fixture.answered(Fixture.lanTwo), hasHostedRoute: false)
        XCTAssertEqual(plan.direct, [Fixture.lanTwo, Fixture.stableTailnet, Fixture.lanOne, Fixture.answeringTailnet])
        XCTAssertEqual(plan.steps, [.direct(0), .direct(1), .direct(2), .direct(3)])
    }

    /// A notification registration walks what a mutation walks, tunnel included. It used to leave
    /// the tunnel out, so a workroom membership accepted through the hosted service — no address
    /// of the Mac's that a phone away from it can reach — never registered, and its Mac never had
    /// a phone to tell about a question.
    @MainActor
    func testARegistrationTakesTheHostedTunnelWhereAMutationWould() async throws {
        let suite = "MobileRouteWalkPlanTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = RemoteAppModel(continuity: MobileSessionContinuityStore(defaults: defaults))
        func membership(hosted: Bool) throws -> PairedRemoteHost {
            PairedRemoteHost(
                id: "workroom", hostID: "mac", shareID: "share", scope: RemoteShareScope.workroom.rawValue,
                name: "Mac", link: try XCTUnwrap(RemoteConnectionLink(baseURL: Fixture.lanOne, token: "fixture-bearer")),
                lastConnectedAt: Fixture.now,
                hostedServiceURL: hosted ? URL(string: "https://service.example") : nil,
                hostedCredential: hosted ? PeerDeviceServiceCredential(
                    hostID: "mac", deviceID: RemoteDeviceIdentity.current,
                    credential: try PeerControlPlaneBearer("fixture-service-credential"),
                    expiresAt: Fixture.now.addingTimeInterval(3600)
                ) : nil
            )
        }

        // Nothing has answered yet, so the tunnel leads, as it would for a mutation.
        let throughService = await model.registrationRoutes(for: try membership(hosted: true))
        XCTAssertFalse(throughService.direct.isEmpty)
        XCTAssertEqual(throughService.steps, [.hosted] + throughService.direct.indices.map(MobileRouteWalkPlan.Step.direct))
        let addressOnly = await model.registrationRoutes(for: try membership(hosted: false))
        XCTAssertEqual(addressOnly.steps, addressOnly.direct.indices.map(MobileRouteWalkPlan.Step.direct))
    }

    /// Inside a walk the next address is the replay; only the last attempt has no next address.
    func testOnlyTheLastAttemptReplaysALostResponse() {
        XCTAssertEqual(
            (0 ..< 4).map { MobileRouteWalkPlan.replaysLostResponse(at: $0, of: 4) },
            [false, false, false, true]
        )
        XCTAssertTrue(MobileRouteWalkPlan.replaysLostResponse(at: 0, of: 1))
    }
}
