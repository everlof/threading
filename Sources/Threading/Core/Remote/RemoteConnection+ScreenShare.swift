import ThreadingScreenKit

/// A screen viewer's pictures and state travel on a socket of their own
/// (`/ws/simulator/<session>`), so its binary frames are never mistaken for terminal bytes.
extension RemoteConnection: ScreenShareChannel {}
