import CoreGraphics
import ThreadingRemoteKit
import ThreadingScreenKit
import XCTest

@testable import Threading

/// The simulator socket over a real loopback listener: the route the phone builds is upgraded,
/// the ordinary first frame authenticates it, pictures leave as tagged binary frames, and what a
/// credential may do is decided by the Mac — an owner drives, a view-only owner watches, a chat
/// guest is closed out.
@MainActor
final class RemoteSimulatorSocketTests: HostedStoreTestCase {
    private let sessionID = SessionID()
    private let device = SimulatorDeviceID("DDDDDDDD-DDDD-DDDD-DDDD-DDDDDDDDDDDD")!

    func testAnOwnerPhoneWatchesAndDrivesThroughTheSimulatorSocket() async throws {
        let harness = try await start()
        defer { harness.stop() }
        let socket = try harness.socket(token: "owner", sessionID: sessionID, device: device)
        defer { socket.cancel(with: .goingAway, reason: nil) }

        var state: RemoteSimulatorStateDTO?
        var frame: RemoteSimulatorFrame?
        for _ in 0..<16 where state?.status != .live || frame == nil {
            switch try await socket.receive() {
            case .string(let text):
                if let decoded = try? JSONDecoder().decode(RemoteSimulatorStateDTO.self, from: Data(text.utf8)) {
                    state = decoded
                }
            case .data(let data):
                frame = RemoteSimulatorFrame(data: data)
            @unknown default:
                break
            }
        }
        XCTAssertEqual(state?.status, .live)
        XCTAssertEqual(state?.access, .control)
        XCTAssertEqual(frame?.tag, .jpeg, "the picture on screen arrives first, as a tagged frame")

        try await socket.send(.string(Self.text(.tap(x: 0.25, y: 0.5))))
        try await eventually { harness.source.taps == [CGPoint(x: 0.25, y: 0.5)] }
    }

    func testWhatAViewerSendsAsBinaryIsDropped() async throws {
        let harness = try await start()
        defer { harness.stop() }
        let socket = try harness.socket(token: "owner", sessionID: sessionID, device: device)
        defer { socket.cancel(with: .goingAway, reason: nil) }
        var state: RemoteSimulatorStateDTO?
        while state?.status != .live {
            if case .string(let text) = try await socket.receive() {
                state = try? JSONDecoder().decode(RemoteSimulatorStateDTO.self, from: Data(text.utf8))
            }
        }

        // Only a broadcast socket takes pictures from a phone; a viewer's are ignored, not fatal.
        let frame = RemoteSimulatorFrame(tag: .h264Key, sequence: 1, payload: Data(repeating: 0x41, count: 64))
        try await socket.send(.data(frame.encoded))
        try await socket.send(.string(Self.text(.tap(x: 0.75, y: 0.25))))
        try await eventually { harness.source.taps == [CGPoint(x: 0.75, y: 0.25)] }
    }

    func testAViewOnlyOwnerDeviceWatchesAndItsTouchIsRefused() async throws {
        let harness = try await start()
        defer { harness.stop() }
        let socket = try harness.socket(token: "viewer", sessionID: sessionID, device: device)
        defer { socket.cancel(with: .goingAway, reason: nil) }

        var access: RemoteSimulatorAccess?
        while access == nil {
            if case .string(let text) = try await socket.receive() {
                access = (try? JSONDecoder().decode(RemoteSimulatorStateDTO.self, from: Data(text.utf8)))?.access
            }
        }
        XCTAssertEqual(access, .view)

        try await socket.send(.string(Self.text(.tap(x: 0.5, y: 0.5))))
        var refusal: RemoteSimulatorRefusal?
        for _ in 0..<16 where refusal == nil {
            if case .string(let text) = try await socket.receive() {
                refusal = (try? JSONDecoder().decode(RemoteSimulatorRefusedDTO.self, from: Data(text.utf8)))?.refusal
            }
        }
        XCTAssertEqual(refusal, .viewOnly)
        XCTAssertTrue(harness.source.taps.isEmpty)
    }

    func testAChatGuestIsNotADeviceViewer() async throws {
        let harness = try await start()
        defer { harness.stop() }
        let socket = try harness.socket(token: "guest", sessionID: sessionID, device: device)
        do {
            while true { _ = try await socket.receive() }
        } catch {}
        XCTAssertEqual(socket.closeCode.rawValue, 4003)
        XCTAssertTrue(harness.source.viewers.isEmpty)
    }

    func testADeviceTheChatDoesNotShowEndsWithAReason() async throws {
        let harness = try await start()
        defer { harness.stop() }
        let other = SimulatorDeviceID("EEEEEEEE-EEEE-EEEE-EEEE-EEEEEEEEEEEE")!
        let socket = try harness.socket(token: "owner", sessionID: sessionID, device: other)
        var ended: RemoteSimulatorStateDTO?
        do {
            while true {
                if case .string(let text) = try await socket.receive() {
                    ended = try? JSONDecoder().decode(RemoteSimulatorStateDTO.self, from: Data(text.utf8))
                }
            }
        } catch {}
        XCTAssertEqual(ended?.status, .ended)
        XCTAssertEqual(ended?.reason, .removed)
        XCTAssertEqual(socket.closeCode.rawValue, Int(RemoteSimulatorShareClose.ended))
    }

    // MARK: Harness

    /// Holds everything the server keeps only weakly — the authorizer above all — for the test.
    private final class Harness {
        let server: RemoteAccessServer
        let port: UInt16
        let source: SocketTestSource
        let resolver: SocketTestResolver
        let sharing: ScreenSharingHost
        let authority: RemoteAuthorityStore
        let identity: RemoteAccessIdentityStore
        let cleanup: () -> Void

        init(server: RemoteAccessServer, port: UInt16, source: SocketTestSource, resolver: SocketTestResolver,
             sharing: ScreenSharingHost, authority: RemoteAuthorityStore, identity: RemoteAccessIdentityStore,
             cleanup: @escaping () -> Void) {
            self.server = server
            self.port = port
            self.source = source
            self.resolver = resolver
            self.sharing = sharing
            self.authority = authority
            self.identity = identity
            self.cleanup = cleanup
        }

        func socket(token: String, sessionID: SessionID, device: SimulatorDeviceID) throws -> URLSessionWebSocketTask {
            let link = try XCTUnwrap(RemoteConnectionLink(
                baseURL: URL(string: "http://127.0.0.1:\(port)")!,
                token: token
            ))
            let url = try XCTUnwrap(link.simulatorWebSocketURL(
                sessionID: sessionID.uuidString,
                deviceID: device.rawValue,
                pixelLongSide: 400
            ))
            let socket = URLSession.shared.webSocketTask(with: url)
            socket.resume()
            let auth = RemoteClientMessage(
                type: "auth", token: token, device: "phone",
                protocolVersion: RemoteProtocol.current,
                protocolMinimum: RemoteProtocol.minimumSupported
            )
            socket.send(.string(String(decoding: try JSONEncoder().encode(auth), as: UTF8.self))) { _ in }
            return socket
        }

        func stop() {
            server.stop()
            cleanup()
        }
    }

    private func start() async throws -> Harness {
        let suite = "RemoteSimulatorSocketTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let grants = SimulatorPhoneControlGrants(store: defaults, notificationCenter: NotificationCenter())
        grants.setPhoneControl(true, for: device)
        let sharing = ScreenSharingHost(
            grants: grants,
            isSessionVisible: { _ in true },
            notificationCenter: NotificationCenter()
        )
        let source = SocketTestSource(deviceID: device)
        let resolver = SocketTestResolver(sessionID: sessionID, source: source)
        sharing.install(resolver) { _ in true }

        let live = RemoteAccessCoordinator.makeServerServices(appSettings: AppSettings(defaults: defaults))
        let identity = RemoteIdentityTestStore.make(label: "RemoteSimulatorSocketTests")
        let server = RemoteAccessServer(services: RemoteAccessServerServices(
            sessionQueries: live.sessionQueries,
            sessionMutations: live.sessionMutations,
            runtimeStatus: live.runtimeStatus,
            settings: live.settings,
            eventLog: live.eventLog,
            mirrors: live.mirrors,
            notifications: live.notifications,
            archiveSync: live.archiveSync,
            snoozeCenter: live.snoozeCenter,
            attachments: live.attachments,
            extensions: live.extensions,
            mobileDiagnosticsCaptures: live.mobileDiagnosticsCaptures,
            phoneMirror: live.phoneMirror,
            screenSharing: sharing,
            phoneBroadcasts: PhoneBroadcasts(notificationCenter: NotificationCenter()),
            usageDashboard: live.usageDashboard,
            usageLimit: live.usageLimit
        ), identityProvider: identity.store)
        let authority = RemoteAuthorityStore()
        authority.set(RemoteAuthorization(shareID: "owner", capability: .interact, scope: .allSessions),
                      forToken: "owner")
        authority.set(RemoteAuthorization(shareID: "viewer", capability: .view, scope: .allSessions),
                      forToken: "viewer")
        authority.set(RemoteAuthorization(shareID: "guest", capability: .interact, scope: .session(sessionID)),
                      forToken: "guest")
        server.authorizer = authority

        let listening = expectation(description: "loopback listener ready")
        var port: UInt16?
        server.start(configuration: RemoteListenerConfiguration(
            preferredPort: try XCTUnwrap(FreeLocalPort.quiet())
        )) { outcome in
            port = outcome.port
            listening.fulfill()
        }
        await fulfillment(of: [listening], timeout: 5)
        return Harness(
            server: server,
            port: try XCTUnwrap(port),
            source: source,
            resolver: resolver,
            sharing: sharing,
            authority: authority,
            identity: identity.store
        ) {
            defaults.removePersistentDomain(forName: suite)
            RemoteIdentityTestStore.erase(identity.directory)
        }
    }

    private static func text(_ message: RemoteSimulatorClientMessage) throws -> String {
        String(decoding: try JSONEncoder().encode(message), as: UTF8.self)
    }

    private func eventually(timeout: TimeInterval = 3, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("Timed out.") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

// MARK: - Fakes

@MainActor
private final class SocketTestResolver: SessionScreensResolving {
    let sessionID: SessionID
    let source: SocketTestSource

    init(sessionID: SessionID, source: SocketTestSource) {
        self.sessionID = sessionID
        self.source = source
    }

    func sharedScreens(in sessionID: SessionID) -> [any SharedScreenSource] {
        sessionID == self.sessionID ? [source] : []
    }
}

/// A device that is live and shows one grey picture to every viewer that arrives.
@MainActor
private final class SocketTestSource: SharedScreenSource {
    let shareScreenID: SharedScreenID?
    let shareScreenName = "iPhone 17 Pro"
    let shareRuntimeName: String? = "iOS 26.5"
    let shareStatus: SharedScreenStatus = .live
    let shareTraits = SharedScreenTraits(input: .oneFinger)
    var shareTouchOwner: SharedScreenTouchOwner?
    var viewers: [SharedScreenConsumerID: any SharedScreenConsumer] = [:]
    var taps: [CGPoint] = []

    init(deviceID: SimulatorDeviceID) {
        shareScreenID = SharedScreenID(simulator: deviceID)
    }

    func addShareConsumer(_ viewer: SharedScreenConsumerID, consumer: any SharedScreenConsumer) {
        viewers[viewer] = consumer
        if let image = try? picture(width: 40, height: 80, shade: 0.6) {
            consumer.shareSource(self, didShow: image, at: .now)
        }
    }

    func removeShareConsumer(_ viewer: SharedScreenConsumerID) {
        viewers[viewer] = nil
    }

    func shareTap(
        at point: CGPoint,
        from viewer: SharedScreenConsumerID,
        completion: @escaping @MainActor (SharedScreenInputOutcome) -> Void
    ) {
        taps.append(point)
        completion(.accepted)
    }

    func shareTouch(
        _ phase: RemoteSimulatorTouchPhase,
        at point: CGPoint,
        from viewer: SharedScreenConsumerID
    ) -> SharedScreenInputOutcome {
        .accepted
    }
}
