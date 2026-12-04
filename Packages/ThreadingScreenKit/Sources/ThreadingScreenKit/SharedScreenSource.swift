import CoreGraphics
import Foundation
import ThreadingRemoteKit

// MARK: - Values

/// One consumer of a screen's pictures: a viewer the center minted for a socket, or a ring.
public struct SharedScreenConsumerID: Hashable, Sendable {
    public let rawValue: UUID

    public init(_ rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }
}

/// When a screen showed a picture, on this Mac's uptime clock (`DispatchTime.uptimeNanoseconds`).
///
/// Every source on one Mac shares that clock, and Core Media's host time runs on it too, so the
/// pictures of any screen, and lines logged beside them, can be laid on one timeline. A source gives
/// the moment a picture was captured when its stream says so, and the moment it arrived otherwise.
public struct SharedScreenTime: Comparable, Hashable, Sendable {
    public let uptimeNanoseconds: UInt64

    public init(uptimeNanoseconds: UInt64) {
        self.uptimeNanoseconds = uptimeNanoseconds
    }

    public static var now: SharedScreenTime {
        SharedScreenTime(uptimeNanoseconds: DispatchTime.now().uptimeNanoseconds)
    }

    public static func < (lhs: SharedScreenTime, rhs: SharedScreenTime) -> Bool {
        lhs.uptimeNanoseconds < rhs.uptimeNanoseconds
    }
}

/// Who holds a screen's one finger. A screen that takes input takes a single contact, so whoever
/// put it down keeps it until it lifts; anyone else's touch is refused rather than allowed to lift
/// theirs.
public enum SharedScreenTouchOwner: Equatable, Sendable {
    /// The person at the host, in the pane or its presenter window.
    case local
    case viewer(SharedScreenConsumerID)
}

/// Where a shared screen stands, as its source knows it.
public enum SharedScreenStatus: Equatable, Sendable {
    /// Adopting the device or opening its stream.
    case connecting
    case live
    /// Something else holds the device for a moment, such as a Simulator's public `simctl`
    /// transaction (install, launch, capture).
    case busy
    /// The live stream dropped; the source is reconnecting or showing slow fallback pictures.
    case reconnecting
    /// The device failed to start or is no longer available.
    case unavailable
}

/// What became of a touch a viewer sent.
public enum SharedScreenInputOutcome: Equatable, Sendable {
    case accepted
    /// The touch belongs to a gesture the viewer does not hold; nothing to report.
    case ignored
    case refused(RemoteSimulatorRefusal)
}

/// What a screen can take from a viewer.
public enum SharedScreenInput: Equatable, Sendable {
    /// Nothing: it is only watched.
    case none
    /// One finger at a time, as a Simulator takes it.
    case oneFinger
}

/// What a screen says about itself. What may be done with a screen is decided by these, never by
/// asking what kind of screen it is, so a new kind gets every consumer without either naming the
/// other.
public struct SharedScreenTraits: Equatable, Sendable {
    /// Whether a viewer could ever touch it. Its host still decides whether one may.
    public var input: SharedScreenInput
    /// Whether it is a person's own device rather than one made for the work. It shows whatever
    /// is on it, notifications included, so its host shows it to an assistant only while the
    /// person allows that, where a test device's screen is the assistant's already.
    public var isPersonal: Bool

    public init(input: SharedScreenInput, isPersonal: Bool = false) {
        self.input = input
        self.isPersonal = isPersonal
    }
}

// MARK: - Seams

/// The socket a viewer's pictures and state travel on. The remote door's connection is one.
public protocol ScreenShareChannel: AnyObject, Sendable {
    func sendText(_ text: String)
    func sendBinary(_ data: Data)
    func sendClose(code: UInt16, reason: String)
}

/// A screen its host shows, which viewers may watch and, when allowed, touch. In Threading the
/// Simulator pane and the iPhone pane are the sources: each already owns its stream, its consent
/// and its one finger, so a viewer is a presenter that happens to be on a phone. It holds pictures
/// flowing and never owns the device.
@MainActor
public protocol SharedScreenSource: AnyObject {
    /// The exact screen this source shows, adopted or about to be.
    var shareScreenID: SharedScreenID? { get }
    var shareScreenName: String { get }
    var shareRuntimeName: String? { get }
    var shareStatus: SharedScreenStatus { get }
    var shareTraits: SharedScreenTraits { get }
    var shareTouchOwner: SharedScreenTouchOwner? { get }
    /// Starts pictures for the consumer, adopting the device first when nothing has yet. The
    /// consumer gets the picture already on screen at once, with the time it was shown, then hears
    /// every picture and every change until `removeShareConsumer`.
    func addShareConsumer(_ id: SharedScreenConsumerID, consumer: any SharedScreenConsumer)
    /// Stops the consumer's pictures and lifts any finger it still holds.
    func removeShareConsumer(_ id: SharedScreenConsumerID)
    func shareTap(
        at point: CGPoint,
        from viewer: SharedScreenConsumerID,
        completion: @escaping @MainActor (SharedScreenInputOutcome) -> Void
    )
    func shareTouch(
        _ phase: RemoteSimulatorTouchPhase,
        at point: CGPoint,
        from viewer: SharedScreenConsumerID
    ) -> SharedScreenInputOutcome
}

/// What a consumer is to the screen it takes pictures from. A screen's tab says who is taking its
/// pictures by these, and nothing else about a consumer reaches the tab.
public enum SharedScreenConsumerRole: Hashable, Sendable {
    /// Someone watching from elsewhere: a paired phone now, people at an address later.
    case viewer
    /// The screen's last moments, kept on the Mac until they are sent.
    case ring
    /// One picture taken now, by an assistant asking to see the screen (`ScreenLook`). It leaves
    /// as soon as it has the picture, so a tab never says anything about it.
    case look
}

/// Anything that takes a screen's pictures.
@MainActor
public protocol SharedScreenConsumer: AnyObject {
    var shareRole: SharedScreenConsumerRole { get }
    /// Every upright picture the source shows, and when. Called on the main actor at the stream's
    /// rate, so it must only hand the image on.
    func shareSource(_ source: any SharedScreenSource, didShow image: CGImage, at time: SharedScreenTime)
    /// The status, the touch owner, the screen or its name changed.
    func shareSourceDidChange(_ source: any SharedScreenSource)
    /// The tab closed or the pane was torn down.
    func shareSourceDidGoAway(_ source: any SharedScreenSource)
}

/// Finds the screens an owner offers its viewers. The host installs one; the kit never reaches
/// into a pane.
@MainActor
public protocol SharedScreenResolving: AnyObject {
    func sharedScreens(for owner: ScreenOwnerID) -> [any SharedScreenSource]
}

// MARK: - Consumers

/// Who is taking a screen's pictures, as one summary its tab is drawn from, whatever kind of
/// screen it is.
public struct SharedScreenConsumerSummary: Equatable, Sendable {
    public var viewers = 0
    public var keepsLastMoments = false

    public init(viewers: Int = 0, keepsLastMoments: Bool = false) {
        self.viewers = viewers
        self.keepsLastMoments = keepsLastMoments
    }
}

/// The consumers taking one screen's pictures, as its source keeps them, so every source hands
/// pictures on, reports changes and ends its consumers the same way. A consumer is demand: while
/// this is not empty, the source keeps capturing.
@MainActor
public struct SharedScreenConsumers {
    private var consumers: [SharedScreenConsumerID: any SharedScreenConsumer] = [:]

    public init() {}

    public var isEmpty: Bool { consumers.isEmpty }

    public var summary: SharedScreenConsumerSummary {
        var summary = SharedScreenConsumerSummary()
        for consumer in consumers.values {
            switch consumer.shareRole {
            case .viewer: summary.viewers += 1
            case .ring: summary.keepsLastMoments = true
            case .look: break
            }
        }
        return summary
    }

    public mutating func add(_ consumer: any SharedScreenConsumer, as id: SharedScreenConsumerID) {
        consumers[id] = consumer
    }

    /// Forgets the consumer; false when it was not one.
    @discardableResult
    public mutating func remove(_ id: SharedScreenConsumerID) -> Bool {
        consumers.removeValue(forKey: id) != nil
    }

    /// Hands a picture to every consumer.
    public func show(_ image: CGImage, at time: SharedScreenTime, from source: any SharedScreenSource) {
        for consumer in consumers.values {
            consumer.shareSource(source, didShow: image, at: time)
        }
    }

    public func changed(_ source: any SharedScreenSource) {
        // A consumer may end itself while hearing it, so the list is copied first.
        for consumer in Array(consumers.values) {
            consumer.shareSourceDidChange(source)
        }
    }

    /// Tells every consumer the screen went away, once, and forgets them all.
    public mutating func goAway(from source: any SharedScreenSource) {
        let leaving = Array(consumers.values)
        consumers.removeAll()
        for consumer in leaving {
            consumer.shareSourceDidGoAway(source)
        }
    }
}
