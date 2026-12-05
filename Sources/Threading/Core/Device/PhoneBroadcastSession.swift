import Foundation
import os
import ThreadingRemoteKit

/// One iPhone broadcasting its screen to this Mac: the Mac's end of one `/ws/broadcast` socket.
///
/// The session never sees the socket. The server hands it each message, and it answers through two
/// closures: one sends the phone a text message, the other closes the socket for a refusal, which
/// the session has already told the phone with `broadcastRefused`. It keeps the rules every
/// broadcast follows:
///
/// - **The hello comes first.** It says what the phone is, and `bind` decides whether this Mac
///   knows an iPhone that nothing else could be. A frame before it ends the broadcast. Once bound,
///   the broadcast joins `PhoneBroadcasts` under that phone's hardware identity.
/// - **Credit is counted as frames arrive.** A frame past the phone's credit ends the broadcast, so
///   the decode queue never holds more than the credit, and each frame is acknowledged once it has
///   been decoded or let go.
/// - **An open screen is the demand.** The phone is asked for pictures only while a pane holds this
///   broadcast's live screen, and for a keyframe to start from when one opens. Frames that still
///   arrive without demand are acknowledged and let go undecoded. A keyframe is asked for once,
///   and again only after `keyframeRequestInterval` if none came.
/// - **Nothing decodes on the server's queue or the main actor.** `receiveText` and `receiveBinary`
///   check the bounds and return. Decoding has a serial queue of its own, and each picture goes
///   to the one live screen, which keeps only the newest.
///
/// Thread-safe: messages arrive on the remote server's queue, a screen opens and stops wherever a
/// pane captures, and decoding runs on `decodeQueue`. `decoder` belongs to that queue and
/// everything else to `state`. Messages to the phone are sent while `state` is held, so they leave
/// in the order the state changed; `send` must therefore only enqueue, as the remote connection's
/// `sendText` does, and never call back into the session.
final class PhoneBroadcastSession: @unchecked Sendable {
    typealias Send = @Sendable (String) -> Void
    typealias Close = @Sendable (RemoteBroadcastRefusal) -> Void
    typealias Bind = @Sendable (RemoteBroadcastHello) async -> Result<PhysicalDevice, RemoteBroadcastRefusal>
    /// This Mac's uptime clock in nanoseconds, the clock every picture's time is on.
    typealias Clock = @Sendable () -> UInt64

    /// A keyframe asked for that has not arrived is asked for again after this long.
    static let keyframeRequestInterval: UInt64 = 1_000_000_000
    static let decodeQueueLabel = "codes.threading.broadcast.decode"

    private enum Phase: Sendable {
        /// Authenticated; the hello has not come.
        case introducing
        /// The hello came and `bind` is deciding which iPhone it is.
        case binding
        case live(PhysicalDeviceID)
        case ended
    }

    /// The one live screen pictures go to.
    private struct Screen: Sendable {
        let id: UInt64
        let continuation: AsyncStream<PhysicalDeviceLiveFrame>.Continuation
    }

    private struct State: Sendable {
        var phase = Phase.introducing
        /// How the frames arriving now are stored.
        var orientation = RemoteBroadcastOrientation.up
        var unacknowledgedFrames = 0
        var unacknowledgedBytes = 0
        var wantsPictures = false
        /// When a keyframe was asked for that has not arrived yet.
        var keyframeRequestedAt: UInt64?
        var screen: Screen?
        var screensOpened: UInt64 = 0
        var binding: Task<Void, Never>?

        var isEnded: Bool {
            if case .ended = phase { return true }
            return false
        }
    }

    private enum Admission: Sendable {
        case admitted(RemoteSimulatorFrame, RemoteBroadcastOrientation)
        case refused(RemoteBroadcastRefusal)
        case ignored
    }

    private struct Ending: Sendable {
        let device: PhysicalDeviceID?
        let screen: AsyncStream<PhysicalDeviceLiveFrame>.Continuation?
        let binding: Task<Void, Never>?
    }

    /// The paired owner device whose credential opened the socket, by the device id that
    /// credential is bound to. The phone it broadcasts from is never shown to it.
    let ownerDevice: String

    private let sendText: Send
    private let closeSocket: Close
    private let bind: Bind
    private let registry: PhoneBroadcasts
    private let decodeQueue: DispatchQueue
    private let clock: Clock
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Used only on `decodeQueue`.
    private let decoder = PhoneBroadcastDecoder()

    /// `decodeQueue` and `clock` are replaced by tests only, to hold frames before they decode and
    /// to move time.
    init(
        ownerDevice: String,
        send: @escaping Send,
        close: @escaping Close,
        bind: @escaping Bind,
        registry: PhoneBroadcasts = .shared,
        decodeQueue: DispatchQueue = DispatchQueue(label: PhoneBroadcastSession.decodeQueueLabel, qos: .userInitiated),
        clock: @escaping Clock = { DispatchTime.now().uptimeNanoseconds }
    ) {
        self.ownerDevice = ownerDevice
        sendText = send
        closeSocket = close
        self.bind = bind
        self.registry = registry
        self.decodeQueue = decodeQueue
        self.clock = clock
    }

    /// The iPhone this broadcast was bound to, while it is live.
    var device: PhysicalDeviceID? {
        state.withLock { state in
            if case .live(let device) = state.phase { return device }
            return nil
        }
    }

    // MARK: - From the phone

    /// A text message from the phone, on the remote server's queue. Anything this build does not
    /// read is ignored, as the simulator socket ignores it.
    func receiveText(_ data: Data) {
        guard data.count <= RemoteBroadcast.maximumClientMessageBytes,
              let message = RemoteBroadcastMessage(data: data) else { return }
        switch message {
        case .hello(let hello):
            introduce(hello)
        case .orientation(let change):
            state.withLock { state in
                switch state.phase {
                case .binding, .live: state.orientation = change.orientation
                case .introducing, .ended: break
                }
            }
        case .ack, .demand, .keyframe, .refused:
            // The Mac's own messages; a phone has nothing to say with them.
            return
        }
    }

    /// One frame of the phone's screen, on the remote server's queue. It is counted against the
    /// credit and handed to the decode queue.
    func receiveBinary(_ data: Data) {
        let frame = RemoteSimulatorFrame(data: data).flatMap { RemoteBroadcast.carries($0.tag) ? $0 : nil }
        let arrived = clock()
        let admission = state.withLock { state -> Admission in
            switch state.phase {
            case .ended: return .ignored
            case .introducing: return .refused(.notIntroduced)
            case .binding, .live: break
            }
            guard let frame else { return .refused(.frameRefused) }
            guard RemoteBroadcast.hasCredit(
                unacknowledgedFrames: state.unacknowledgedFrames,
                unacknowledgedBytes: state.unacknowledgedBytes
            ) else { return .refused(.creditExceeded) }
            state.unacknowledgedFrames += 1
            state.unacknowledgedBytes += frame.payload.count
            if frame.tag == .h264Key { state.keyframeRequestedAt = nil }
            return .admitted(frame, state.orientation)
        }
        switch admission {
        case .admitted(let frame, let orientation):
            decodeQueue.async { [self] in
                consume(frame, orientation: orientation, arrivedUptimeNanoseconds: arrived)
            }
        case .refused(let refusal):
            end(refusal)
        case .ignored:
            return
        }
    }

    // MARK: - Ending

    /// The socket closed. The live screen's frames end and the broadcast leaves `PhoneBroadcasts`.
    func end() {
        finish(nil)
    }

    /// The Mac ends the broadcast: it tells the phone why, closes the socket, and lets go of
    /// everything `end()` does.
    func end(_ refusal: RemoteBroadcastRefusal) {
        finish(refusal)
    }

    /// Ends a broadcast that has not said hello; the server calls this `RemoteBroadcast.helloDeadline`
    /// after `auth`.
    func endUnlessIntroduced() {
        let isSilent = state.withLock { state -> Bool in
            if case .introducing = state.phase { return true }
            return false
        }
        if isSilent { end(.notIntroduced) }
    }

    // MARK: - The live screen

    /// The broadcast's pictures, for the one screen that shows them. Opening it asks the phone for
    /// pictures and for a keyframe to start from. A newer screen takes the place of an older one,
    /// whose frames end, and stopping the screen that takes pictures lets the phone rest. Nil
    /// unless the broadcast is live.
    func liveScreen() -> PhysicalDeviceLiveScreen? {
        let (frames, continuation) = AsyncStream.makeStream(
            of: PhysicalDeviceLiveFrame.self, bufferingPolicy: .bufferingNewest(1)
        )
        let now = clock()
        let opened = state.withLock { state -> (id: UInt64, replaced: Screen?)? in
            guard case .live = state.phase else { return nil }
            state.screensOpened += 1
            let replaced = state.screen
            state.screen = Screen(id: state.screensOpened, continuation: continuation)
            setDemand(true, in: &state)
            requestKeyframe(in: &state, at: now)
            return (state.screensOpened, replaced)
        }
        guard let opened else {
            continuation.finish()
            return nil
        }
        opened.replaced?.continuation.finish()
        let id = opened.id
        continuation.onTermination = { [weak self] _ in self?.closeScreen(id) }
        return PhysicalDeviceLiveScreen(frames: frames, stop: { [weak self] in self?.closeScreen(id) })
    }

    // MARK: - Private

    private func introduce(_ hello: RemoteBroadcastHello) {
        let isFirst = state.withLock { state -> Bool in
            guard case .introducing = state.phase else { return false }
            state.phase = .binding
            state.orientation = hello.orientation
            return true
        }
        guard isFirst else { return }
        let binding = Task { [weak self, bind] in
            let result = await bind(hello)
            self?.bound(result)
        }
        let isEnded = state.withLock { state -> Bool in
            switch state.phase {
            case .binding: state.binding = binding
            case .introducing, .live: break
            case .ended: return true
            }
            return false
        }
        if isEnded { binding.cancel() }
    }

    private func bound(_ result: Result<PhysicalDevice, RemoteBroadcastRefusal>) {
        let device: PhysicalDevice
        switch result {
        case .success(let phone):
            device = phone
        case .failure(let refusal):
            end(refusal)
            return
        }
        let isLive = state.withLock { state -> Bool in
            guard case .binding = state.phase else { return false }
            state.phase = .live(device.id)
            state.binding = nil
            return true
        }
        guard isLive else { return }
        registry.register(self, for: device.id)
        // The socket may have closed while the registry was told; then the broadcast leaves again.
        if state.withLock({ $0.isEnded }) {
            registry.remove(self, for: device.id)
        }
    }

    /// One admitted frame, on the decode queue: decoded while a screen wants pictures, let go
    /// otherwise, and acknowledged either way.
    private func consume(
        _ frame: RemoteSimulatorFrame,
        orientation: RemoteBroadcastOrientation,
        arrivedUptimeNanoseconds: UInt64
    ) {
        let wantsPictures = state.withLock { state -> Bool? in
            state.isEnded ? nil : state.wantsPictures
        }
        guard let wantsPictures else { return }
        if wantsPictures {
            switch decoder.decode(frame, orientation: orientation, arrivedUptimeNanoseconds: arrivedUptimeNanoseconds) {
            case .decoded(let picture):
                state.withLock { $0.screen?.continuation }?.yield(picture)
            case .needsKeyframe:
                let now = clock()
                state.withLock { requestKeyframe(in: &$0, at: now) }
            case .refused:
                end(.frameRefused)
                return
            }
        } else {
            decoder.skip()
        }
        state.withLock { state in
            guard !state.isEnded else { return }
            state.unacknowledgedFrames -= 1
            state.unacknowledgedBytes -= frame.payload.count
            send(RemoteBroadcastAck(frame: frame.sequence))
        }
    }

    /// The screen `id` stopped. When it was the one taking pictures, the phone stops encoding.
    private func closeScreen(_ id: UInt64) {
        let closed = state.withLock { state -> Screen? in
            guard let screen = state.screen, screen.id == id else { return nil }
            state.screen = nil
            setDemand(false, in: &state)
            return screen
        }
        closed?.continuation.finish()
    }

    /// Sends the phone a change of demand, and only a change. Called with `state` held.
    private func setDemand(_ wanted: Bool, in state: inout State) {
        guard !state.isEnded, state.wantsPictures != wanted else { return }
        state.wantsPictures = wanted
        if !wanted { state.keyframeRequestedAt = nil }
        send(RemoteBroadcastDemand(wanted: wanted))
    }

    /// Asks the phone for a keyframe, unless one asked for is still on its way. Called with
    /// `state` held.
    private func requestKeyframe(in state: inout State, at now: UInt64) {
        guard !state.isEnded, state.wantsPictures else { return }
        if let requested = state.keyframeRequestedAt, now < requested + Self.keyframeRequestInterval { return }
        state.keyframeRequestedAt = now
        send(RemoteBroadcastKeyframeRequest())
    }

    private func finish(_ refusal: RemoteBroadcastRefusal?) {
        let ending = state.withLock { state -> Ending? in
            let device: PhysicalDeviceID?
            switch state.phase {
            case .ended: return nil
            case .introducing, .binding: device = nil
            case .live(let bound): device = bound
            }
            let ending = Ending(device: device, screen: state.screen?.continuation, binding: state.binding)
            state.phase = .ended
            state.screen = nil
            state.binding = nil
            if let refusal { send(RemoteBroadcastRefused(refusal: refusal)) }
            return ending
        }
        guard let ending else { return }
        // Nothing is sent once the broadcast has ended, so the refusal is the last message.
        if let refusal { closeSocket(refusal) }
        ending.binding?.cancel()
        ending.screen?.finish()
        if let device = ending.device {
            registry.remove(self, for: device)
        }
        decodeQueue.async { [self] in decoder.reset() }
    }

    private func send<Message: Encodable>(_ message: Message) {
        guard let data = try? JSONEncoder().encode(message) else { return }
        sendText(String(decoding: data, as: UTF8.self))
    }
}
