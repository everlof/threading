import Foundation

/// A state in one or two words, and what kind of state it is: the badge the Remote Access page
/// sets beside its own switch and beside each way in.
///
/// The words are the state and nothing else. The sentence that explains a state is a fact of its
/// own under the row, never joined to the badge (`docs/architecture/design-system.md`, "One fact
/// per label"), which is how this page used to say "Ready · linked to your Threading account".
struct RemoteStatusBadge: Equatable, Sendable {
    enum Tone: Equatable, Sendable {
        /// Working as asked.
        case positive
        /// Needs the person.
        case caution
        /// Neither: off, starting, not set up.
        case neutral
        /// Broken.
        case negative
    }

    let text: String
    let tone: Tone
}

extension RemoteDoorStatus {
    /// What a way in's badge says. Read from the same status the row's facts print, so the two can
    /// never disagree: a switch that is on and bound to nothing is not "Reachable".
    var badge: RemoteStatusBadge {
        switch tone {
        case .ready:
            return RemoteStatusBadge(text: L10n.string("Reachable"), tone: .positive)
        case .working:
            return RemoteStatusBadge(text: L10n.string("Starting"), tone: .neutral)
        case .off:
            return RemoteStatusBadge(text: L10n.string("Off"), tone: .neutral)
        case .attention where boundAddress != nil:
            // Bound, with the firewall in doubt: an address is there, and a phone may still not
            // get through to it.
            return RemoteStatusBadge(text: L10n.string("May be blocked"), tone: .caution)
        case .attention:
            return RemoteStatusBadge(text: L10n.string("Not reachable"), tone: .caution)
        }
    }
}

extension RemoteConnectionStatusPresentation {
    /// The page's own state, beside its switch. The title is already one or two words.
    var badge: RemoteStatusBadge {
        switch tone {
        case .ready: return RemoteStatusBadge(text: title, tone: .positive)
        case .attention: return RemoteStatusBadge(text: title, tone: .caution)
        case .working: return RemoteStatusBadge(text: title, tone: .neutral)
        }
    }
}
