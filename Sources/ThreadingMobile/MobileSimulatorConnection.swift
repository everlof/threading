import Foundation
import ThreadingRemoteKit
import UIKit

/// One of the Mac's simulators, seen from this phone: the socket, the pictures, and what the Mac
/// says about them.
///
/// The Mac decides everything — what this phone may do with the device, whether a touch went
/// through, every pixel. Pictures are decoded off the main actor and each is acknowledged once it
/// is on screen, which is the Mac's signal to send the next: it never runs more than
/// `RemoteSimulatorShare.maximumUnacknowledgedFrames` ahead, so a slow route lowers the frame rate
/// instead of building a queue. A lost route reconnects by itself; an ending the Mac announced
/// does not.
@MainActor
final class MobileSimulatorConnection {
    enum Phase: Equatable {
        case connecting
        case live
        /// The last picture stays; the Mac said why.
        case paused(RemoteSimulatorReason?)
        /// The Mac ended this viewer, or refused it; nothing reconnects.
        case ended(RemoteSimulatorReason?)
    }

    struct State: Equatable {
        var deviceName: String
        var access: RemoteSimulatorAccess
        var phase: Phase
        var touchHolder: RemoteSimulatorTouchHolder
    }

    var onState: ((State) -> Void)?
    var onFrame: ((UIImage) -> Void)?
    var onRefusal: ((RemoteSimulatorRefusal) -> Void)?

    private(set) var state: State {
        didSet { if state != oldValue { onState?(state) } }
    }

    private let client: RemoteClient
    private let sessionID: String
    private let deviceID: String
    private let pixelLongSide: Int
    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var generation = 0
    private var failedAttempts = 0
    private var isStopped = false
    /// Messages are encoded off the main actor and leave in the order they were sent.
    private let sendQueue = DispatchQueue(label: "codes.threading.mobile.simulator.send", qos: .userInitiated)

    init(
        client: RemoteClient,
        sessionID: String,
        simulator: RemoteSimulatorDTO,
        pixelLongSide: Int
    ) {
        self.client = client
        self.sessionID = sessionID
        deviceID = simulator.id
        self.pixelLongSide = RemoteSimulatorShare.clampedPixelLongSide(pixelLongSide)
        state = State(
            deviceName: simulator.name,
            access: simulator.access,
            phase: .connecting,
            touchHolder: .nobody
        )
    }

    func connect() {
        guard !isStopped else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        generation += 1
        let generation = generation
        if case .ended = state.phase { return }
        state.phase = .connecting
        do {
            let task = try client.simulatorWebSocketTask(
                sessionID: sessionID,
                deviceID: deviceID,
                pixelLongSide: pixelLongSide
            )
            task.maximumMessageSize = RemoteSimulatorShare.maximumFrameBytes + RemoteSimulatorFrame.headerBytes + 1_024
            self.task = task
            task.resume()
            sendRaw(RemoteClientMessage(
                type: "auth",
                token: client.link.token,
                device: RemoteDeviceIdentity.current,
                deviceName: RemoteDeviceIdentity.currentName,
                protocolVersion: RemoteProtocol.current,
                protocolMinimum: RemoteProtocol.minimumSupported
            ), on: task)
            receiveTask = Task { [weak self, task] in
                await self?.receiveLoop(task: task, generation: generation)
            }
        } catch {
            scheduleReconnect()
        }
    }

    func disconnect() {
        isStopped = true
        reconnectTask?.cancel()
        reconnectTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
    }

    func send(_ message: RemoteSimulatorClientMessage) {
        guard let task, !isStopped else { return }
        sendRaw(message, on: task)
    }

    // MARK: Receiving

    private func receiveLoop(task: URLSessionWebSocketTask, generation: Int) async {
        do {
            while !Task.isCancelled {
                let message = try await task.receive()
                guard self.generation == generation, !isStopped else { return }
                switch message {
                case .data(let data):
                    let frame = await Task.detached(priority: .userInitiated) {
                        Self.decodeFrame(data)
                    }.value
                    guard self.generation == generation, !isStopped, let frame else { continue }
                    failedAttempts = 0
                    if let image = frame.image { onFrame?(image) }
                    // Acknowledged even when the picture would not decode: the Mac holds the next
                    // one back until it hears about this one.
                    send(.ack(frame: frame.sequence))
                case .string(let text):
                    let event = await Task.detached(priority: .userInitiated) {
                        Self.decodeEvent(text)
                    }.value
                    guard self.generation == generation, !isStopped else { return }
                    apply(event)
                @unknown default:
                    continue
                }
            }
        } catch {
            guard self.generation == generation, !isStopped else { return }
            if Self.closeEndsViewer(task.closeCode) {
                if case .ended = state.phase {} else { state.phase = .ended(nil) }
                return
            }
            scheduleReconnect()
        }
    }

    private func apply(_ event: Event) {
        switch event {
        case .state(let update):
            let phase: Phase = switch update.status {
            case .connecting: .connecting
            case .live: .live
            case .paused: .paused(update.reason)
            case .ended: .ended(update.reason)
            case .unknown: state.phase
            }
            state = State(
                deviceName: update.deviceName.isEmpty ? state.deviceName : update.deviceName,
                access: update.access,
                phase: phase,
                touchHolder: update.touchHolder
            )
            if case .ended = phase {
                task?.cancel(with: .normalClosure, reason: nil)
            }
        case .refused(let refusal):
            onRefusal?(refusal)
        case .ignored:
            break
        }
    }

    /// A lost route is retried with a growing pause; the stage keeps its last picture meanwhile.
    private func scheduleReconnect() {
        guard !isStopped else { return }
        if case .ended = state.phase { return }
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        state.phase = .connecting
        failedAttempts += 1
        let delay = MobileSimulatorConnectionDefaults.reconnectDelay(afterFailures: failedAttempts)
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.connect()
        }
    }

    private func sendRaw<Message: Encodable & Sendable>(_ message: Message, on task: URLSessionWebSocketTask) {
        sendQueue.async {
            guard let text = Self.encode(message) else { return }
            task.send(.string(text)) { _ in }
        }
    }

    // MARK: Decoding

    enum Event: Equatable {
        case state(RemoteSimulatorStateDTO)
        case refused(RemoteSimulatorRefusal)
        case ignored
    }

    nonisolated static func decodeEvent(_ text: String) -> Event {
        struct Envelope: Decodable { let type: String }
        let data = Data(text.utf8)
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { return .ignored }
        switch RemoteSimulatorMessageType(rawValue: envelope.type) {
        case .state:
            return (try? JSONDecoder().decode(RemoteSimulatorStateDTO.self, from: data)).map(Event.state) ?? .ignored
        case .refused:
            return (try? JSONDecoder().decode(RemoteSimulatorRefusedDTO.self, from: data))
                .map { Event.refused($0.refusal) } ?? .ignored
        case .ack, .tap, .touch, nil:
            return .ignored
        }
    }

    /// The sequence of a frame this build can read, with its picture drawn ready for display.
    nonisolated static func decodeFrame(_ data: Data) -> (sequence: UInt32, image: UIImage?)? {
        guard let frame = RemoteSimulatorFrame(data: data) else { return nil }
        switch frame.tag {
        case .jpeg:
            return (frame.sequence, UIImage(data: frame.payload)?.preparingForDisplay())
        }
    }

    nonisolated static func encode<Message: Encodable>(_ message: Message) -> String? {
        guard let data = try? JSONEncoder().encode(message) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// The Mac closed this socket on purpose: the viewer ended, the device is not in that chat,
    /// or this phone may not watch it. Reconnecting would only be refused again.
    nonisolated static func closeEndsViewer(_ code: URLSessionWebSocketTask.CloseCode) -> Bool {
        switch code.rawValue {
        case 4001, 4003, 4004, 4010: return true
        default: return false
        }
    }
}

enum MobileSimulatorConnectionDefaults {
    /// The longest pause between reconnection attempts.
    static let maximumReconnectDelay: TimeInterval = 8

    static func reconnectDelay(afterFailures failures: Int) -> TimeInterval {
        min(maximumReconnectDelay, pow(2, Double(max(0, failures - 1))))
    }
}
