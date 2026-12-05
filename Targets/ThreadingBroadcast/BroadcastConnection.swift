import CoreVideo
import Foundation
import os
import ThreadingBroadcastKit
import ThreadingRemoteKit
import UIKit

/// One broadcast's life in the extension: what the app shared, the socket to the Mac, and the
/// stream between ReplayKit and the socket.
///
/// **Setup.** It reads the chat the app handed over (`RemoteBroadcastHandoff`, in the App Group's
/// defaults) and the pairing it names, from the shared Keychain, read only. Only the iPhone's own
/// pairing, with pins to check the Mac against, gets further (`BroadcastSetup`).
///
/// **The way in.** The Mac's LAN doors are tried in the app's order, each for at most
/// `doorTimeout`, on an ephemeral session whose delegate pins the Mac's certificate. A door is
/// open when it has taken the `auth` frame; the hello follows it straight away, and that door is
/// the broadcast's. No other route is tried: Hosted Direct from inside the extension waits for a
/// measurement of WebRTC's memory against the extension's limit.
///
/// **Then.** The Mac's messages go to the stream, the stream's frames go out one batch at a time,
/// and whatever ends the broadcast ends it once and for good: `end` hears why, the socket closes,
/// and nothing reconnects. A broadcast ReplayKit finished closes quietly.
///
/// Holds no picture: each one goes to the stream as ReplayKit offers it, and is either skipped or
/// held by the encoder until its frame is made. Logs once when the broadcast connects and once when
/// it ends, never per frame.
final class BroadcastConnection: @unchecked Sendable {
    typealias End = @Sendable (BroadcastEnding) -> Void

    /// How long one door has to take the `auth` frame before the next is tried: the app's own
    /// per-route attempt.
    static let doorTimeout: TimeInterval = 4
    /// The Mac's messages here are acknowledgements, demand and refusals, all of them tiny.
    static let maximumMessageBytes = 16 * 1_024
    /// How long a failed send leaves the receive loop to read why the socket closed, before the
    /// broadcast ends as a lost route.
    static let closeGrace: TimeInterval = 1

    private struct State {
        var task: URLSessionWebSocketTask?
        var isOver = false
    }

    private static let log = Logger(subsystem: SampleHandler.identifier, category: "broadcast")

    private let end: End
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let pinning = RemoteCertificatePinningDelegate()
    private let session: URLSession
    private let stream: BroadcastStream

    init(end: @escaping End) {
        self.end = end
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        // A door that does not answer fails now rather than waiting for a route; the next is tried.
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration, delegate: pinning, delegateQueue: nil)
        let owner = WeakConnection()
        stream = BroadcastStream { messages in owner.connection?.transmit(messages) }
        owner.connection = self
    }

    // MARK: - From ReplayKit

    func start() {
        Task { await run() }
    }

    func offer(_ picture: CVPixelBuffer, orientation: RemoteBroadcastOrientation, at time: TimeInterval) {
        stream.offer(picture, orientation: orientation, at: time)
    }

    func pause() {
        stream.pause()
    }

    func resume() {
        stream.resume()
    }

    /// ReplayKit finished the broadcast: the socket closes, and nothing is reported.
    func close() {
        guard conclude() else { return }
        Self.log.info("Broadcast finished on the phone")
    }

    // MARK: - The broadcast

    private func run() async {
        let setup: BroadcastSetup
        switch Self.readSetup() {
        case .success(let read): setup = read
        case .failure(let ending): return finish(ending)
        }
        let device = await MainActor.run {
            (model: UIDevice.current.model, osVersion: UIDevice.current.systemVersion)
        }
        guard let auth = setup.authMessage(deviceName: device.model) else { return finish(.credentialsUnavailable) }

        var answeredWithAnotherCertificate = false
        for route in setup.routes {
            guard !isOver else { return }
            pinning.setPins(setup.pins, forHost: route.host)
            guard let task = await open(route, auth: auth) else {
                if pinning.verdict(forHost: route.host) == .rejectedFingerprintMismatch {
                    answeredWithAnotherCertificate = true
                }
                continue
            }
            guard let hello = stream.hello(machine: Self.machine, osVersion: device.osVersion) else {
                return finish(.lost)
            }
            task.send(.string(hello)) { [weak self] error in
                if error != nil { self?.endSoonUnlessClosed() }
            }
            Self.log.info("Broadcast connected")
            return await receive(on: task)
        }
        finish(answeredWithAnotherCertificate ? .notThePairedMac : .unreachable)
    }

    /// The socket at one door, once it has taken the `auth` frame, or nil when the door did not
    /// open in time, refused the Mac's pins, or the broadcast ended meanwhile.
    private func open(_ route: BroadcastRoute, auth: String) async -> URLSessionWebSocketTask? {
        let task = session.webSocketTask(with: route.url)
        task.maximumMessageSize = Self.maximumMessageBytes
        let isCurrent = state.withLock { state -> Bool in
            guard !state.isOver else { return false }
            state.task = task
            return true
        }
        guard isCurrent else { return nil }
        task.resume()
        let opened = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let answer = SingleAnswer(continuation)
            // A send completes once the socket is open and the frame written, or fails with it.
            task.send(.string(auth)) { error in answer.give(error == nil) }
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.doorTimeout) { answer.give(false) }
        }
        guard opened, !isOver else {
            task.cancel(with: .goingAway, reason: nil)
            state.withLock { state in
                if state.task === task { state.task = nil }
            }
            return nil
        }
        return task
    }

    /// The Mac's messages until the broadcast ends.
    private func receive(on task: URLSessionWebSocketTask) async {
        while true {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await task.receive()
            } catch {
                // A refusal arrives before its close and has ended the broadcast already; any
                // other close says in its code whether the Mac chose it.
                return finish(BroadcastEnding.closed(code: task.closeCode.rawValue))
            }
            guard case .string(let text) = message else { continue }
            if let refusal = stream.receive(text) {
                return finish(.refused(refusal))
            }
        }
    }

    /// Sends one batch from the stream in order, and tells the stream when the last is written.
    private func transmit(_ messages: [BroadcastStream.Message]) {
        guard let task = state.withLock({ $0.isOver ? nil : $0.task }) else { return }
        send(messages[...], on: task)
    }

    private func send(_ messages: ArraySlice<BroadcastStream.Message>, on task: URLSessionWebSocketTask) {
        guard let message = messages.first else {
            stream.transmitted()
            return
        }
        let wire: URLSessionWebSocketTask.Message
        switch message {
        case .text(let text): wire = .string(text)
        case .binary(let data): wire = .data(data)
        }
        task.send(wire) { [weak self] error in
            guard let self else { return }
            guard error == nil else { return self.endSoonUnlessClosed() }
            self.send(messages.dropFirst(), on: task)
        }
    }

    /// A send failed, so the socket is closing. The receive loop reads the code the Mac closed it
    /// with, which says more than "lost" when the Mac chose to close it; this ends the broadcast
    /// as lost only if nothing has ended it by then.
    private func endSoonUnlessClosed() {
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.closeGrace) { [weak self] in
            self?.finish(.lost)
        }
    }

    // MARK: - Ending

    private var isOver: Bool {
        state.withLock { $0.isOver }
    }

    /// Ends the broadcast once, for `ending`, and tells `end` why.
    private func finish(_ ending: BroadcastEnding) {
        guard conclude() else { return }
        Self.log.info("Broadcast ended: \(String(describing: ending), privacy: .public)")
        end(ending)
    }

    /// Marks the broadcast over, stops the stream, closes the socket with a close frame and lets
    /// the session go once that is sent. False when it was over already.
    private func conclude() -> Bool {
        let concluded = state.withLock { state -> (isFirst: Bool, task: URLSessionWebSocketTask?) in
            guard !state.isOver else { return (false, nil) }
            state.isOver = true
            defer { state.task = nil }
            return (true, state.task)
        }
        guard concluded.isFirst else { return false }
        stream.end()
        concluded.task?.cancel(with: .normalClosure, reason: nil)
        session.finishTasksAndInvalidate()
        return true
    }

    // MARK: - Setup

    /// What the app shared, read once when the broadcast starts.
    private static func readSetup() -> Result<BroadcastSetup, BroadcastEnding> {
        guard let defaults = UserDefaults(suiteName: RemoteAppGroup.identifier),
              let handoff = RemoteBroadcastHandoff.read(from: defaults) else {
            return .failure(.notStartedFromChat)
        }
        let pairings: [RemoteSharedPairing]
        switch BroadcastSharedKeychain.read(.pairedHosts) {
        case .found(let data):
            guard let read = try? RemoteSharedPairing.list(from: data) else {
                return .failure(.credentialsUnavailable)
            }
            pairings = read
        case .missing:
            return .failure(.notPaired)
        case .unavailable:
            return .failure(.credentialsUnavailable)
        }
        // The app moves the id into the shared group the first time it reads it; until then the
        // app has to be opened once.
        guard case .found(let identity) = BroadcastSharedKeychain.read(.deviceIdentity) else {
            return .failure(.credentialsUnavailable)
        }
        return BroadcastSetup.resolve(
            handoff: handoff,
            pairings: pairings,
            deviceID: String(decoding: identity, as: UTF8.self)
        )
    }

    /// The model as `utsname.machine` gives it, such as "iPhone17,1": what CoreDevice calls the
    /// phone's `productType`, which the Mac binds the broadcast by.
    private static let machine: String = {
        var system = utsname()
        guard uname(&system) == 0 else { return "" }
        return withUnsafeBytes(of: &system.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }()
}

/// The stream's way back to the connection that owns it, set once the connection exists.
private final class WeakConnection: @unchecked Sendable {
    weak var connection: BroadcastConnection?
}

/// Resumes a continuation with the first answer given and ignores the rest.
private final class SingleAnswer: Sendable {
    private let continuation: OSAllocatedUnfairLock<CheckedContinuation<Bool, Never>?>

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = OSAllocatedUnfairLock(initialState: continuation)
    }

    func give(_ answer: Bool) {
        let waiting = continuation.withLock { continuation in
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(returning: answer)
    }
}
