import CoreGraphics
import os
import ThreadingRemoteKit
import ThreadingScreenKit
import XCTest

@testable import Threading

/// A phone's broadcast over a real loopback listener: `/ws/broadcast/<session>` is upgraded, the
/// ordinary first frame authenticates it, and only a paired phone's own credential is admitted.
/// Its hello reaches the binder, its frames are decoded and acknowledged, and closing the socket,
/// revoking the phone or saying nothing ends it. The phone that broadcasts is never shown its own
/// screen; another phone is.
@MainActor
final class RemotePhoneBroadcastSocketTests: HostedStoreTestCase {
    private let phone = PhysicalDevice(
        id: PhysicalDeviceID("00008140-000C208C1108801C")!, coreDeviceIdentifier: UUID(),
        name: "iPhone", productType: "iPhone17,1", osVersion: "27.0",
        connection: .localNetwork, developerModeEnabled: true, developerServicesAvailable: true
    )

    // MARK: Admission

    func testAPairedPhoneIsBoundAndItsFramesAreDecodedAndAcknowledged() async throws {
        let harness = try await start()
        defer { harness.stop() }
        let socket = try await harness.liveBroadcast(token: "phone-a", of: phone)
        defer { socket.cancel(with: .goingAway, reason: nil) }
        XCTAssertEqual(harness.shown.all, [ShownTab(phone: phone.id, chat: harness.chat)],
                       "the hello reached the binder, which opened the chat's iPhone tab")
        XCTAssertEqual(harness.memory.remembered, ["phone-a": phone.id], "kept on the phone's pairing record")

        let screen = try XCTUnwrap(harness.registry.liveScreen(for: phone.id))
        defer { screen.stop() }
        let asked = try await Self.messages(from: socket, count: 2)
        XCTAssertEqual(asked, [.demand(RemoteBroadcastDemand(wanted: true)), .keyframe(RemoteBroadcastKeyframeRequest())],
                       "a screen open on the Mac asks the phone for pictures")

        let encoder = try PhoneBroadcastTestEncoder(width: 192, height: 320)
        let keyframe = try encoder.frame(marker: .topLeft, keyframe: true)
        try await socket.send(.data(keyframe.encoded))
        let acknowledged = try await Self.messages(from: socket, count: 1)
        XCTAssertEqual(acknowledged, [.ack(RemoteBroadcastAck(frame: keyframe.sequence))])
        var picture: PhysicalDeviceLiveFrame?
        for await shown in screen.frames {
            picture = shown
            break
        }
        XCTAssertEqual(picture?.image.width, 192)
        XCTAssertEqual(picture?.image.height, 320)
    }

    func testAChatGuestOrAnOwnerBrowserIsRefusedAsNotThePhone() async throws {
        let harness = try await start()
        defer { harness.stop() }
        for token in ["guest", "browser"] {
            let socket = try harness.broadcastSocket(token: token)
            let ending = try await Self.ending(of: socket)
            XCTAssertEqual(ending.messages, [.refused(RemoteBroadcastRefused(refusal: .notOwnerDevice))], token)
            XCTAssertEqual(ending.code, Int(RemoteSimulatorShareClose.ended), "\(token) is told not to come back")
        }
        XCTAssertEqual(harness.shown.all, [])
    }

    func testAChatThisMacDoesNotShowIsRefused() async throws {
        let harness = try await start()
        defer { harness.stop() }
        for chat in [SessionID().uuidString, "not-a-chat"] {
            let socket = try harness.broadcastSocket(token: "phone-a", sessionID: chat)
            let ending = try await Self.ending(of: socket)
            XCTAssertEqual(ending.messages, [.refused(RemoteBroadcastRefused(refusal: .chatNotFound))], chat)
            XCTAssertEqual(ending.code, Int(RemoteSimulatorShareClose.ended), chat)
        }
    }

    func testAPhoneThatNeverSaysHelloIsClosedAtItsDeadline() async throws {
        let harness = try await start(helloDeadline: 0.2)
        defer { harness.stop() }
        let socket = try harness.broadcastSocket(token: "phone-a")
        let ending = try await Self.ending(of: socket)
        XCTAssertEqual(ending.messages, [.refused(RemoteBroadcastRefused(refusal: .notIntroduced))])
        XCTAssertEqual(ending.code, Int(RemoteSimulatorShareClose.ended))
    }

    // MARK: Ending

    func testClosingTheSocketEndsTheBroadcast() async throws {
        let harness = try await start()
        defer { harness.stop() }
        var changed: [SessionID] = []
        harness.sharing.onScreensChanged = { changed.append($0) }
        let socket = try await harness.liveBroadcast(token: "phone-a", of: phone)

        socket.cancel(with: .normalClosure, reason: nil)
        try await eventually { !harness.registry.isBroadcasting(self.phone.id) }
        try await eventually { changed == [harness.chat] }
        XCTAssertEqual(harness.registry.phones(broadcastBy: "phone-a"), [])
        XCTAssertEqual(harness.events.messages, ["Remote phone broadcast connected", "Remote phone broadcast ended"])
    }

    func testRevokingThePhoneEndsItsBroadcast() async throws {
        let harness = try await start()
        defer { harness.stop() }
        let socket = try await harness.liveBroadcast(token: "phone-a", of: phone)

        harness.server.revokeConnections(shareID: "owner-a")
        let ending = try await Self.ending(of: socket)
        XCTAssertEqual(ending.code, 4003, "closed like every other socket of a revoked device")
        try await eventually { !harness.registry.isBroadcasting(self.phone.id) }
    }

    // MARK: A phone never watches itself

    func testTheBroadcastingPhoneIsNotShownItsOwnScreenAndAnotherPhoneIs() async throws {
        let harness = try await start()
        defer { harness.stop() }
        let socket = try await harness.liveBroadcast(token: "phone-a", of: phone)
        defer { socket.cancel(with: .goingAway, reason: nil) }

        let own = try await harness.workspace(token: "phone-a")
        XCTAssertEqual(own.simulators?.map(\.kind), [.simulator])
        let other = try await harness.workspace(token: "phone-b")
        XCTAssertEqual(other.simulators?.map(\.kind), [.simulator, .iPhone])

        let watchingItself = try harness.viewerSocket(token: "phone-a", screen: SharedScreenID(iPhone: phone.id))
        let refused = try await Self.ending(of: watchingItself)
        XCTAssertEqual(refused.states.last?.status, .ended)
        XCTAssertEqual(refused.states.last?.reason, .removed)
        XCTAssertEqual(refused.code, Int(RemoteSimulatorShareClose.ended))

        let watching = try harness.viewerSocket(token: "phone-b", screen: SharedScreenID(iPhone: phone.id))
        defer { watching.cancel(with: .goingAway, reason: nil) }
        var state: RemoteSimulatorStateDTO?
        while state == nil {
            if case .string(let text) = try await Self.receive(from: watching) {
                state = try? JSONDecoder().decode(RemoteSimulatorStateDTO.self, from: Data(text.utf8))
            }
        }
        XCTAssertEqual(state?.status, .live)
    }

    // MARK: The feature

    func testOnlyAPairedPhoneIsToldItMayBroadcast() async throws {
        let harness = try await start()
        defer { harness.stop() }
        let feature = RemoteRESTFeature.phoneBroadcast.rawValue
        // Owners share one catalogue; the browser asking first must not decide what the phone is told.
        let browserFeatures = try await harness.features(token: "browser")
        XCTAssertFalse(browserFeatures.contains(feature))
        let phoneFeatures = try await harness.features(token: "phone-a")
        XCTAssertTrue(phoneFeatures.contains(feature))
        let guestFeatures = try await harness.features(token: "guest")
        XCTAssertFalse(guestFeatures.contains(feature))
        let browserAgain = try await harness.features(token: "browser")
        XCTAssertFalse(browserAgain.contains(feature))
    }

    // MARK: Harness

    /// Holds everything the server keeps only weakly, the authorizer above all, for the test. On
    /// the main actor with the test, so its requests never leave the test's isolation.
    @MainActor
    private final class Harness {
        let server: RemoteAccessServer
        let port: UInt16
        let chat: SessionID
        let registry: PhoneBroadcasts
        let sharing: ScreenSharingHost
        let resolver: BroadcastTestResolver
        let authority: RemoteAuthorityStore
        let memory: BroadcastTestPhoneMemory
        let shown: ShownTabs
        let events: BroadcastTestEvents
        let identity: RemoteAccessIdentityStore
        let cleanup: () -> Void

        /// Each credential's device id, which its socket names in `auth`.
        static let devices = ["phone-a": "phone-a", "phone-b": "phone-b", "browser": "browser-1", "guest": "guest-phone"]

        init(server: RemoteAccessServer, port: UInt16, chat: SessionID, registry: PhoneBroadcasts,
             sharing: ScreenSharingHost, resolver: BroadcastTestResolver, authority: RemoteAuthorityStore,
             memory: BroadcastTestPhoneMemory, shown: ShownTabs, events: BroadcastTestEvents,
             identity: RemoteAccessIdentityStore, cleanup: @escaping () -> Void) {
            self.server = server
            self.port = port
            self.chat = chat
            self.registry = registry
            self.sharing = sharing
            self.resolver = resolver
            self.authority = authority
            self.memory = memory
            self.shown = shown
            self.events = events
            self.identity = identity
            self.cleanup = cleanup
        }

        func link(token: String) throws -> RemoteConnectionLink {
            try XCTUnwrap(RemoteConnectionLink(baseURL: URL(string: "http://127.0.0.1:\(port)")!, token: token))
        }

        func broadcastSocket(token: String, sessionID: String? = nil) throws -> URLSessionWebSocketTask {
            let url = try XCTUnwrap(link(token: token).broadcastWebSocketURL(sessionID: sessionID ?? chat.uuidString))
            return try authenticated(URLSession.shared.webSocketTask(with: url), token: token)
        }

        func viewerSocket(token: String, screen: SharedScreenID) throws -> URLSessionWebSocketTask {
            let url = try XCTUnwrap(link(token: token).simulatorWebSocketURL(
                sessionID: chat.uuidString, deviceID: screen.rawValue, pixelLongSide: 400
            ))
            return try authenticated(URLSession.shared.webSocketTask(with: url), token: token)
        }

        /// A broadcast from the phone `token` names that said hello and was bound to `phone`.
        func liveBroadcast(token: String, of phone: PhysicalDevice) async throws -> URLSessionWebSocketTask {
            let socket = try broadcastSocket(token: token)
            try await socket.send(.string(RemotePhoneBroadcastSocketTests.text(
                RemoteBroadcastHello(machine: phone.productType, osVersion: phone.osVersion, orientation: .up)
            )))
            let device = try XCTUnwrap(Self.devices[token])
            let deadline = Date().addingTimeInterval(5)
            while registry.phones(broadcastBy: device) != [phone.id] {
                guard Date() < deadline else {
                    XCTFail("The broadcast was not bound.")
                    break
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            return socket
        }

        func workspace(token: String) async throws -> RemoteWorkspaceDTO {
            let data = try await get(link(token: token).workspaceURL(sessionID: chat.uuidString), token: token)
            return try JSONDecoder().decode(RemoteWorkspaceDTO.self, from: data)
        }

        func features(token: String) async throws -> [String] {
            let data = try await get(link(token: token).meURL, token: token)
            return try JSONDecoder().decode(RemoteMeDTO.self, from: data).features ?? []
        }

        func stop() {
            server.stop()
            cleanup()
        }

        private func get(_ url: URL, token: String) async throws -> Data {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(Self.devices[token], forHTTPHeaderField: RemoteHeader.device.rawValue)
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, url.path)
            return data
        }

        private func authenticated(_ socket: URLSessionWebSocketTask, token: String) throws -> URLSessionWebSocketTask {
            socket.resume()
            let auth = RemoteClientMessage(
                type: "auth", token: token, device: Self.devices[token],
                protocolVersion: RemoteProtocol.current,
                protocolMinimum: RemoteProtocol.minimumSupported
            )
            socket.send(.string(String(decoding: try JSONEncoder().encode(auth), as: UTF8.self))) { _ in }
            return socket
        }
    }

    private func start(helloDeadline: TimeInterval = RemoteBroadcast.helloDeadline) async throws -> Harness {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("RemotePhoneBroadcastSocketTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try XCTUnwrap(ProjectStore.shared.addProject(folderURL: folder))
        let chat = try XCTUnwrap(ProjectStore.shared.addSession(to: project.id, kind: .claude)).id

        let registry = PhoneBroadcasts(notificationCenter: NotificationCenter())
        let suite = "RemotePhoneBroadcastSocketTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let sharing = ScreenSharingHost(
            grants: SimulatorPhoneControlGrants(store: defaults, notificationCenter: NotificationCenter()),
            isSessionVisible: { _ in true },
            broadcasts: registry,
            notificationCenter: NotificationCenter()
        )
        let resolver = BroadcastTestResolver(chat: chat, screens: [
            BroadcastTestScreen(screen: SharedScreenID(simulator: SimulatorDeviceID("DDDDDDDD-DDDD-DDDD-DDDD-DDDDDDDDDDDD")!)),
            BroadcastTestScreen(screen: SharedScreenID(iPhone: phone.id)),
        ])
        sharing.install(resolver) { _ in false }

        let events = BroadcastTestEvents()
        let live = RemoteAccessCoordinator.makeServerServices(appSettings: AppSettings(defaults: defaults))
        let identity = RemoteIdentityTestStore.make(label: "RemotePhoneBroadcastSocketTests")
        let server = RemoteAccessServer(services: RemoteAccessServerServices(
            sessionQueries: live.sessionQueries,
            sessionMutations: live.sessionMutations,
            runtimeStatus: live.runtimeStatus,
            settings: live.settings,
            eventLog: events,
            mirrors: live.mirrors,
            notifications: live.notifications,
            archiveSync: live.archiveSync,
            snoozeCenter: live.snoozeCenter,
            attachments: live.attachments,
            extensions: live.extensions,
            mobileDiagnosticsCaptures: live.mobileDiagnosticsCaptures,
            phoneMirror: live.phoneMirror,
            screenSharing: sharing,
            phoneBroadcasts: registry,
            usageDashboard: live.usageDashboard,
            usageLimit: live.usageLimit
        ), identityProvider: identity.store, phoneBroadcastHelloDeadline: helloDeadline)
        let memory = BroadcastTestPhoneMemory()
        let shown = ShownTabs()
        server.phoneBroadcastBinder = PhoneBroadcastBinder(
            phones: memory,
            discover: { [phone] in [phone] },
            isChatVisible: { $0 == chat },
            show: { shown.record($0, $1) }
        )

        let authority = RemoteAuthorityStore()
        for (token, device) in [("phone-a", "a"), ("phone-b", "b")] {
            let record = RemoteOwnerDeviceRecord(
                id: "owner-\(device)", token: String(repeating: device, count: 43), deviceID: token,
                displayName: "Phone", pairedAt: Date(timeIntervalSince1970: 1_700_000_000), lastSeenAt: nil
            )
            authority.set(record.authorization, forToken: token)
        }
        authority.set(RemoteAuthorization(
            shareID: "owner-browser-1", capability: .interact, scope: .allSessions, principal: .ownerDevice,
            boundDeviceID: "browser-1"
        ), forToken: "browser")
        authority.set(RemoteAuthorization(shareID: "guest", capability: .interact, scope: .session(chat)),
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
            chat: chat,
            registry: registry,
            sharing: sharing,
            resolver: resolver,
            authority: authority,
            memory: memory,
            shown: shown,
            events: events,
            identity: identity.store
        ) {
            defaults.removePersistentDomain(forName: suite)
            RemoteIdentityTestStore.erase(identity.directory)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: Reading the socket

    fileprivate static func text<Message: Encodable>(_ message: Message) throws -> String {
        String(decoding: try JSONEncoder().encode(message), as: UTF8.self)
    }

    /// The next message, or a failure after `timeout` rather than a test that never ends.
    private static func receive(
        from socket: URLSessionWebSocketTask,
        timeout: Duration = .seconds(5)
    ) async throws -> URLSessionWebSocketTask.Message {
        try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
            group.addTask { try await socket.receive() }
            group.addTask {
                try await Task.sleep(for: timeout)
                // A receive cannot be cancelled; closing the socket ends it.
                socket.cancel(with: .goingAway, reason: nil)
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    /// The next `count` broadcast messages the Mac sends.
    private static func messages(from socket: URLSessionWebSocketTask, count: Int) async throws -> [RemoteBroadcastMessage] {
        var messages: [RemoteBroadcastMessage] = []
        while messages.count < count {
            if case .string(let text) = try await receive(from: socket),
               let message = RemoteBroadcastMessage(data: Data(text.utf8)) {
                messages.append(message)
            }
        }
        return messages
    }

    private struct Ending {
        var messages: [RemoteBroadcastMessage] = []
        var states: [RemoteSimulatorStateDTO] = []
        var code = 0
    }

    /// Everything the Mac says until it closes the socket, and the code it closes with.
    private static func ending(of socket: URLSessionWebSocketTask) async throws -> Ending {
        var ending = Ending()
        do {
            while true {
                guard case .string(let text) = try await receive(from: socket) else { continue }
                if let message = RemoteBroadcastMessage(data: Data(text.utf8)) {
                    ending.messages.append(message)
                } else if let state = try? JSONDecoder().decode(RemoteSimulatorStateDTO.self, from: Data(text.utf8)) {
                    ending.states.append(state)
                }
            }
        } catch {}
        ending.code = socket.closeCode.rawValue
        return ending
    }

    private func eventually(timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("Timed out.") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

// MARK: - Fakes

private struct ShownTab: Equatable, Sendable {
    let phone: PhysicalDeviceID
    let chat: SessionID
}

/// Every broadcast the window was asked to show in a chat's iPhone tab.
private final class ShownTabs: Sendable {
    private let shown = OSAllocatedUnfairLock<[ShownTab]>(initialState: [])

    var all: [ShownTab] { shown.withLock { $0 } }

    func record(_ phone: PhysicalDeviceID, _ chat: SessionID) {
        shown.withLock { $0.append(ShownTab(phone: phone, chat: chat)) }
    }
}

@MainActor
private final class BroadcastTestPhoneMemory: PhoneBroadcastPhoneMemory {
    private(set) var remembered: [String: PhysicalDeviceID] = [:]

    func broadcastPhone(ofDevice deviceID: String) -> PhysicalDeviceID? {
        remembered[deviceID]
    }

    func rememberBroadcastPhone(_ phone: PhysicalDeviceID, ofDevice deviceID: String) -> Bool {
        remembered[deviceID] = phone
        return true
    }
}

/// The journal, kept in the test rather than the developer's own support log.
private final class BroadcastTestEvents: RemoteEventRecording, Sendable {
    private let recorded = OSAllocatedUnfairLock<[String]>(initialState: [])

    var messages: [String] { recorded.withLock { $0 } }

    func recordRemoteEvent(_ message: String, _ detail: [RemoteEventField: String]) {
        recorded.withLock { $0.append(message) }
    }
}

@MainActor
private final class BroadcastTestResolver: SessionScreensResolving {
    let chat: SessionID
    let screens: [BroadcastTestScreen]

    init(chat: SessionID, screens: [BroadcastTestScreen]) {
        self.chat = chat
        self.screens = screens
    }

    func sharedScreens(in sessionID: SessionID) -> [any SharedScreenSource] {
        sessionID == chat ? screens : []
    }
}

/// A screen the chat's panel shows: live, watched only, with one grey picture for whoever arrives.
@MainActor
private final class BroadcastTestScreen: SharedScreenSource {
    let shareScreenID: SharedScreenID?
    let shareScreenName = "iPhone 17 Pro"
    let shareRuntimeName: String? = "iOS 27.0"
    let shareStatus: SharedScreenStatus = .live
    let shareTraits = SharedScreenTraits(input: .none)
    var shareTouchOwner: SharedScreenTouchOwner?

    init(screen: SharedScreenID) {
        shareScreenID = screen
    }

    func addShareConsumer(_ viewer: SharedScreenConsumerID, consumer: any SharedScreenConsumer) {}

    func removeShareConsumer(_ viewer: SharedScreenConsumerID) {}

    func shareTap(
        at point: CGPoint,
        from viewer: SharedScreenConsumerID,
        completion: @escaping @MainActor (SharedScreenInputOutcome) -> Void
    ) {
        completion(.refused(.viewOnly))
    }

    func shareTouch(
        _ phase: RemoteSimulatorTouchPhase,
        at point: CGPoint,
        from viewer: SharedScreenConsumerID
    ) -> SharedScreenInputOutcome {
        .refused(.viewOnly)
    }
}
