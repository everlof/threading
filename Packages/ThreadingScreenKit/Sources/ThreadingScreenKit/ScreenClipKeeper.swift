import CoreGraphics
import Foundation
import ThreadingRemoteKit

/// A screen's last moments, kept while the person wants them: a consumer of the screen's pictures
/// in the ring role, which hands each one to a recorder of its own.
///
/// It attaches through the seam like any consumer, so it keeps any kind of screen, and while it
/// does the screen keeps capturing even with its tab hidden. A source that starts showing another
/// screen starts the ring over, since a clip is of one screen, and a source that goes away ends it.
@MainActor
public final class ScreenClipKeeper: SharedScreenConsumer {
    public let shareRole = SharedScreenConsumerRole.ring
    /// Called once, when the source went away and took the keeper with it.
    public var onEnded: (() -> Void)?

    private let id = SharedScreenConsumerID()
    private let recorder: ScreenClipRecorder
    private weak var source: (any SharedScreenSource)?
    private var screen: SharedScreenID?

    public init(recorder: ScreenClipRecorder = ScreenClipRecorder()) {
        self.recorder = recorder
    }

    /// Starts keeping the source's pictures.
    public func keep(_ source: any SharedScreenSource) {
        self.source = source
        screen = source.shareScreenID
        source.addShareConsumer(id, consumer: self)
    }

    /// Whether this keeper keeps that source's pictures now.
    public func keeps(_ source: any SharedScreenSource) -> Bool {
        self.source === source
    }

    /// Stops keeping and forgets everything kept.
    public func stop() {
        source?.removeShareConsumer(id)
        source = nil
        recorder.stop()
    }

    /// The last moments before `end`; nil when nothing has been kept yet.
    public func clip(endingAt end: SharedScreenTime) async -> ScreenClip? {
        await recorder.clip(endingAt: end)
    }

    public func shareSource(_ source: any SharedScreenSource, didShow image: CGImage, at time: SharedScreenTime) {
        recorder.offer(image, at: time)
    }

    public func shareSourceDidChange(_ source: any SharedScreenSource) {
        guard source.shareScreenID != screen else { return }
        screen = source.shareScreenID
        recorder.reset()
    }

    public func shareSourceDidGoAway(_ source: any SharedScreenSource) {
        self.source = nil
        recorder.stop()
        onEnded?()
    }
}
