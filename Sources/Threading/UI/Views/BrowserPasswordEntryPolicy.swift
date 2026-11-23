import Foundation

/// Where an agent may type into a password field itself: a page on this machine, and nowhere else.
///
/// A throwaway login on `localhost:3000` is the case the takeover kept interrupting, and there the
/// agent already holds the password it is about to type — it came from the user, a seed file or the
/// test the agent is writing — so handing the field to a person protects nothing. Every other page
/// keeps the takeover. See "Passwords on loopback pages" in `agent-browser.md`.
enum BrowserPasswordEntryPolicy {
    /// The origin a typed password must still be on when the page script sets it, or nil when the
    /// targets' password fields belong to the user.
    ///
    /// Loopback means `BrowserOrigin.isLocal`, the parsed answer the grant prompt already trusts,
    /// so `127.evil.com` stays a password field the agent cannot type into. A ref inside a frame is
    /// refused whatever the frame's origin, as stored sign-ins are: a frame is another document
    /// with its own grant, and only the top document has been checked here.
    ///
    /// The answer is only half the check. The script compares it against its own `location` at
    /// delivery, because the page can move between this call and that one.
    static func origin(pageURL: String?, targetRefs: [String?]) -> BrowserOrigin? {
        guard targetRefs.allSatisfy({ BrowserAgentFrameRef.frameID(of: $0) == nil }),
              let pageURL,
              let url = URL(string: pageURL),
              let origin = BrowserOrigin(url: url),
              origin.isLocal else { return nil }
        return origin
    }
}
