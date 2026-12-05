import CoreVideo
import Foundation
import os
import ThreadingRemoteKit

/// One broadcast, from ReplayKit's pictures to the socket's messages: a `BroadcastSender` deciding,
/// a `BroadcastEncoder` encoding, and `transmit` handing each frame to the socket.
///
/// A picture is offered, the sender decides, and only a picture it chose reaches the encoder, which
/// holds it while the hardware encodes it and lets it go. The frame that comes back is handed to
/// `transmit` with the orientation change in front of it when there is one, and the stream stays
/// busy until the socket says, through `transmitted`, that it has written them. So at most one
/// picture is in the encoder or one frame is being sent at any moment, and the stream itself keeps
/// no picture and no frame.
///
/// Thread-safe. ReplayKit offers pictures on its queue, frames finish on VideoToolbox's, the Mac's
/// messages arrive from the socket's receive loop and each send finishes on the socket's queue. The
/// sender's rules hold under one lock, and nothing is encoded, sent or waited on while it is held.
public final class BroadcastStream: @unchecked Sendable {
    /// One message for the socket.
    public enum Message: Equatable, Sendable {
        case text(String)
        case binary(Data)
    }

    /// Hands the socket messages to send in this order. The socket calls `transmitted()` once when
    /// it has written the last of them.
    public typealias Transmit = @Sendable ([Message]) -> Void

    private struct State: Sendable {
        var sender: BroadcastSender
        /// How the last picture offered is stored, which is what a hello says.
        var latestOrientation = RemoteBroadcastOrientation.up
    }

    private let state: OSAllocatedUnfairLock<State>
    private let encoder: BroadcastEncoder
    private let transmit: Transmit

    public init(
        encoder: BroadcastEncoder = BroadcastEncoder(),
        maximumFramesPerSecond: Int = RemoteSimulatorShare.maximumVideoFramesPerSecond,
        transmit: @escaping Transmit
    ) {
        state = OSAllocatedUnfairLock(initialState: State(
            sender: BroadcastSender(maximumFramesPerSecond: maximumFramesPerSecond)
        ))
        self.encoder = encoder
        self.transmit = transmit
    }

    /// The hello the socket sends right after `auth`: the phone's model and iOS version, and how
    /// pictures are stored now. Nil only if it cannot be encoded.
    public func hello(machine: String, osVersion: String) -> String? {
        let hello = state.withLock { state in
            state.sender.hello(machine: machine, osVersion: osVersion, orientation: state.latestOrientation)
        }
        return Self.text(hello)
    }

    /// One picture from ReplayKit, which arrived at `time` by its own clock. It is encoded only if
    /// the sender chooses it, and the stream does not keep it either way.
    @discardableResult
    public func offer(
        _ picture: CVPixelBuffer,
        orientation: RemoteBroadcastOrientation,
        at time: TimeInterval
    ) -> BroadcastSender.Decision {
        let decision = state.withLock { state -> BroadcastSender.Decision in
            state.latestOrientation = orientation
            return state.sender.decide(at: time, orientation: orientation)
        }
        guard case .encode(let keyframe) = decision else { return decision }
        let started = encoder.encode(picture, keyframe: keyframe) { [weak self] output in
            self?.encoded(output)
        }
        if !started {
            state.withLock { $0.sender.notEncoded() }
        }
        return decision
    }

    /// A text message from the Mac. Answers the refusal when the Mac ended the broadcast, after
    /// which nothing more is encoded.
    public func receive(_ text: String) -> RemoteBroadcastRefusal? {
        let data = Data(text.utf8)
        guard data.count <= Self.maximumMessageBytes, let message = RemoteBroadcastMessage(data: data) else {
            return nil
        }
        let reaction = state.withLock { $0.sender.receive(message) }
        guard case .ended(let refusal) = reaction else { return nil }
        encoder.invalidate()
        return refusal
    }

    /// The socket has written the messages `transmit` was last handed.
    public func transmitted() {
        state.withLock { $0.sender.sent() }
    }

    public func pause() {
        state.withLock { $0.sender.pause() }
    }

    public func resume() {
        state.withLock { $0.sender.resume() }
    }

    /// The broadcast is over: nothing more is encoded or sent, and the encoder lets go of its
    /// session.
    public func end() {
        state.withLock { $0.sender.end() }
        encoder.invalidate()
    }

    /// The sender as it stands, for tests and diagnostics.
    public var sender: BroadcastSender {
        state.withLock { $0.sender }
    }

    // MARK: Private

    /// The largest message the Mac sends here is an acknowledgement or a refusal; anything far
    /// larger is not one of them.
    private static let maximumMessageBytes = 4_096

    private func encoded(_ output: BroadcastEncoder.Output) {
        guard let transmission = state.withLock({ $0.sender.encoded(output) }) else { return }
        var messages: [Message] = []
        // The frame is counted against the credit already, so it goes even in the case, which a
        // type this simple never meets, where its orientation could not be written.
        if let change = transmission.orientation, let text = Self.text(change) {
            messages.append(.text(text))
        }
        messages.append(.binary(transmission.frame.encoded))
        transmit(messages)
    }

    private static func text<Value: Encodable>(_ value: Value) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
