import ThreadingRemoteKit

/// How ReplayKit says a picture is stored, in the wire's words.
///
/// ReplayKit hands the broadcast its screen as the display stores it and tags every picture with
/// `RPVideoSampleOrientationKey`, a `CGImagePropertyOrientation` raw value. The phone sends the
/// tag instead of turning the picture, since a turned copy would cost the extension a second
/// picture inside its memory limit, and the Mac turns every picture upright.
/// `RemoteBroadcastOrientation` follows the tag's meaning, so the four rotations map by name.
///
/// A mirrored tag maps to the rotation that shows the picture the right way up, mirrored left to
/// right, because the wire cannot say "mirrored". That is its rotation with the mirror taken off
/// last: `leftMirrored` is a turn clockwise and then a mirror, so it maps to `right`, and
/// `rightMirrored` to `left`. ReplayKit does not tag a screen with any of them; these answers only
/// keep a picture's sides the right length if one ever came. Anything else is shown as stored.
public enum BroadcastOrientation {
    /// `CGImagePropertyOrientation` raw values, as the sample buffer's attachment carries them.
    public enum Tag {
        public static let up: UInt32 = 1
        public static let upMirrored: UInt32 = 2
        public static let down: UInt32 = 3
        public static let downMirrored: UInt32 = 4
        public static let leftMirrored: UInt32 = 5
        public static let right: UInt32 = 6
        public static let rightMirrored: UInt32 = 7
        public static let left: UInt32 = 8
    }

    /// The wire's orientation for a picture ReplayKit tagged `tag`, or `up` when it has no tag.
    public static func wire(tag: UInt32?) -> RemoteBroadcastOrientation {
        switch tag {
        case Tag.up, Tag.upMirrored: return .up
        case Tag.down, Tag.downMirrored: return .down
        case Tag.right, Tag.leftMirrored: return .right
        case Tag.left, Tag.rightMirrored: return .left
        default: return .up
        }
    }
}
