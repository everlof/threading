import CoreGraphics
import Foundation

/// One picture of a screen, taken when an assistant asks to see it.
///
/// A look is a consumer that joins the screen, keeps the first picture it is shown and leaves, so
/// nothing is captured between looks and nothing streams anywhere. A source shows a joining
/// consumer the picture already on screen at once; a hidden tab that captures nothing starts for
/// the look and stops again once the look has left, as it does when any last consumer leaves. The
/// picture is scaled to a long side a model reads well and encoded as a JPEG away from the main
/// actor.
///
/// A tab that stopped capturing still holds its last picture and hands it over as it would to a
/// viewer, for whom an old picture beats a blank one until the next arrives. A look is one
/// picture, so it takes one shown before it began only when no newer one comes within `settle`:
/// the screen has not changed since, or the tab could not capture it. Its time says which.
@MainActor
public enum ScreenLook {
    public struct Picture: Equatable, Sendable {
        public let jpeg: Data
        public let pixelWidth: Int
        public let pixelHeight: Int
        /// When the screen showed it.
        public let time: SharedScreenTime

        public init(jpeg: Data, pixelWidth: Int, pixelHeight: Int, time: SharedScreenTime) {
            self.jpeg = jpeg
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
            self.time = time
        }
    }

    public enum Failure: Error, Equatable, Sendable {
        /// No picture arrived in time: the screen is starting, asleep or cannot be captured.
        case noPicture
        /// The tab closed while the look waited.
        case wentAway
        case encodingFailed
    }

    /// The long side a model reads a screen at without losing its text.
    public static let maximumLongSide = 1_568
    /// A screen already showing answers at once; one that has to start capturing gets this long.
    public static let timeout: Duration = .seconds(5)
    /// How long a look holds a picture shown before it began while it waits for a newer one.
    public static let settle: Duration = .seconds(1)
    /// A picture this much older than the look still counts as the screen now: a stream's newest
    /// frame is a frame interval old, and the hop to the look adds a little.
    static let freshness: Duration = .milliseconds(500)
    static let maximumBytes = 1_024 * 1_024

    public static func take(
        of source: any SharedScreenSource,
        maximumLongSide: Int = ScreenLook.maximumLongSide,
        timeout: Duration = ScreenLook.timeout,
        settle: Duration = ScreenLook.settle
    ) async -> Result<Picture, Failure> {
        let id = SharedScreenConsumerID()
        let consumer = LookConsumer(freshAfter: .now.earlier(by: freshness), settle: settle)
        let shown = await withCheckedContinuation { continuation in
            consumer.begin(continuation, timeout: timeout)
            source.addShareConsumer(id, consumer: consumer)
        }
        // Left only now, after the source has finished handing out the picture this look took.
        source.removeShareConsumer(id)

        switch shown {
        case .timedOut:
            return .failure(.noPicture)
        case .wentAway:
            return .failure(.wentAway)
        case .picture(let image, let time):
            let size = ScreenShareFrameEncoder.scaledSize(
                width: image.width, height: image.height, maximumLongSide: maximumLongSide
            )
            let maximumBytes = Self.maximumBytes
            let encoded = await Task.detached(priority: .userInitiated) {
                ScreenShareFrameEncoder(maximumLongSide: maximumLongSide, maximumBytes: maximumBytes)
                    .encode(image)
            }.value
            guard case .encoded(let jpeg) = encoded else { return .failure(.encodingFailed) }
            return .success(Picture(jpeg: jpeg, pixelWidth: size.width, pixelHeight: size.height, time: time))
        }
    }
}

extension SharedScreenTime {
    func earlier(by duration: Duration) -> SharedScreenTime {
        let (seconds, attoseconds) = duration.components
        let nanoseconds = UInt64(max(0, seconds)) * 1_000_000_000 + UInt64(max(0, attoseconds) / 1_000_000_000)
        return SharedScreenTime(uptimeNanoseconds: uptimeNanoseconds > nanoseconds ? uptimeNanoseconds - nanoseconds : 0)
    }
}

/// The consumer a look joins as: it answers once, with the first picture shown since the look
/// began, an older one when no newer comes, the screen going away, or the deadline.
@MainActor
private final class LookConsumer: SharedScreenConsumer {
    enum Shown: Sendable {
        case picture(CGImage, SharedScreenTime)
        case wentAway
        case timedOut
    }

    let shareRole: SharedScreenConsumerRole = .look
    private let freshAfter: SharedScreenTime
    private let settle: Duration
    private var continuation: CheckedContinuation<Shown, Never>?
    private var older: (image: CGImage, time: SharedScreenTime)?
    private var deadline: Task<Void, Never>?
    private var settling: Task<Void, Never>?

    init(freshAfter: SharedScreenTime, settle: Duration) {
        self.freshAfter = freshAfter
        self.settle = settle
    }

    func begin(_ continuation: CheckedContinuation<Shown, Never>, timeout: Duration) {
        self.continuation = continuation
        deadline = Task { [weak self] in
            guard (try? await Task.sleep(for: timeout)) != nil else { return }
            self?.finishWithOlderPicture()
        }
    }

    func shareSource(_ source: any SharedScreenSource, didShow image: CGImage, at time: SharedScreenTime) {
        guard time < freshAfter else {
            finish(.picture(image, time))
            return
        }
        older = (image, time)
        guard settling == nil else { return }
        settling = Task { [weak self, settle] in
            guard (try? await Task.sleep(for: settle)) != nil else { return }
            self?.finishWithOlderPicture()
        }
    }

    func shareSourceDidChange(_ source: any SharedScreenSource) {}

    func shareSourceDidGoAway(_ source: any SharedScreenSource) {
        finish(.wentAway)
    }

    private func finishWithOlderPicture() {
        finish(older.map { .picture($0.image, $0.time) } ?? .timedOut)
    }

    private func finish(_ shown: Shown) {
        guard let continuation else { return }
        self.continuation = nil
        deadline?.cancel()
        settling?.cancel()
        continuation.resume(returning: shown)
    }
}
