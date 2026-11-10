import Foundation

/// What the Hosted Direct row says and offers: its badge, the facts it opens to, the control
/// beside it and the actions inside it, as one value.
///
/// Resolved from the service's state and this Mac's enrollment, so every state the row can be in
/// is asserted without a view and without a service — most of them take an outage, a full pilot
/// or a revoked enrollment to reach on purpose.
struct RemoteHostedPresentation: Equatable {

    /// The row's trailing control, when the next step is one press.
    enum Action: Equatable {
        /// Turn hosted access on for this Mac.
        case enable
        /// The pilot needs a one-use invitation before this Mac can enroll.
        case enterInvitation
        /// Sign in with Apple, on a service that asks the Mac to.
        case signIn
    }

    /// What ends hosted access from this Mac. Destructive either way, so it is confirmed first.
    enum Removal: Equatable {
        case removeHostedAccess
        case deleteAccount
    }

    let badge: RemoteStatusBadge
    /// What the service is doing, when the badge alone does not say enough.
    var status: String?
    /// Which Threading account this Mac belongs to, when that is known.
    var account: String?
    /// The step that changes `account`, when it is taken somewhere else.
    var accountHint: String?
    var action: Action?
    var canUnlink = false
    var canSignOut = false
    var removal: Removal?

    // MARK: - Resolve

    /// - Parameters:
    ///   - anonymous: the service enrolls this Mac without an account of its own, and the owner
    ///     links it to theirs from a phone.
    ///   - enrollmentIsOff: this Mac has not chosen hosted access, or its enrollment was disabled.
    ///   - isLinked: whether the owner linked this Mac to their account; nil until the service says.
    ///   - error: the last account operation's failure, in words.
    static func resolve(
        anonymous: Bool,
        enrollmentIsOff: Bool,
        state: RemoteHostedServiceState,
        isLinked: Bool?,
        canIssueCredentials: Bool,
        error: String?
    ) -> RemoteHostedPresentation {
        anonymous
            ? accountless(enrollmentIsOff: enrollmentIsOff, state: state, isLinked: isLinked,
                          error: error)
            : signedIn(state: state, canIssueCredentials: canIssueCredentials, error: error)
    }

    // MARK: - Accountless

    private static func accountless(
        enrollmentIsOff: Bool,
        state: RemoteHostedServiceState,
        isLinked: Bool?,
        error: String?
    ) -> RemoteHostedPresentation {
        if enrollmentIsOff {
            return RemoteHostedPresentation(badge: off, action: .enable)
        }
        if state == .unavailable("pilot-invitation") {
            return RemoteHostedPresentation(
                badge: RemoteStatusBadge(text: L10n.string("Needs invitation"), tone: .caution),
                status: error ?? L10n.string("Enter a valid pilot invitation to connect this Mac."),
                action: .enterInvitation
            )
        }
        if let error {
            return RemoteHostedPresentation(
                badge: needsAttention, status: error, removal: .removeHostedAccess
            )
        }
        var presentation: RemoteHostedPresentation
        switch state {
        case .stopped:
            presentation = RemoteHostedPresentation(
                badge: off, status: L10n.string("On when Remote Access is on")
            )
        case .notConfigured:
            presentation = RemoteHostedPresentation(
                badge: unavailableHere, status: L10n.string("Not configured in this build")
            )
        case .signInRequired:
            presentation = RemoteHostedPresentation(
                badge: RemoteStatusBadge(text: L10n.string("Needs repair"), tone: .caution),
                status: L10n.string("Hosted access needs repair")
            )
        case .connecting:
            presentation = RemoteHostedPresentation(badge: connecting)
        case .ready where isLinked == true:
            presentation = RemoteHostedPresentation(
                badge: RemoteStatusBadge(text: L10n.string("Linked"), tone: .positive),
                account: L10n.string("Linked to your Threading account"),
                canUnlink: true
            )
        case .ready:
            presentation = RemoteHostedPresentation(badge: ready)
            if isLinked == false {
                presentation.account = L10n.string("Not in a Threading account")
                presentation.accountHint = L10n.string(
                    "Link it from Account in Threading on your iPhone."
                )
            }
        case .unavailable(let reason):
            presentation = RemoteHostedPresentation(
                badge: reason == "pilot-full"
                    ? RemoteStatusBadge(text: L10n.string("Pilot full"), tone: .caution)
                    : unavailable,
                status: reason == "pilot-full"
                    ? L10n.string("Hosted access pilot is full")
                    : L10n.string("Temporarily unavailable")
            )
        }
        presentation.removal = .removeHostedAccess
        return presentation
    }

    // MARK: - Signed In

    private static func signedIn(
        state: RemoteHostedServiceState,
        canIssueCredentials: Bool,
        error: String?
    ) -> RemoteHostedPresentation {
        let signedIn = L10n.string("Signed in")
        if let error {
            var presentation = RemoteHostedPresentation(badge: needsAttention, status: error)
            withAccount(&presentation, canIssueCredentials: canIssueCredentials)
            return presentation
        }
        switch state {
        case .stopped:
            guard canIssueCredentials else {
                return RemoteHostedPresentation(badge: signedOut, action: .signIn)
            }
            return RemoteHostedPresentation(
                badge: off, status: L10n.string("On when Remote Access is on"),
                account: signedIn, canSignOut: true, removal: .deleteAccount
            )
        case .notConfigured:
            return RemoteHostedPresentation(
                badge: unavailableHere, status: L10n.string("Not configured in this build")
            )
        case .signInRequired:
            return RemoteHostedPresentation(
                badge: RemoteStatusBadge(text: L10n.string("Signed out"), tone: .caution),
                status: L10n.string("Sign in to enable zero-setup access"),
                action: .signIn
            )
        case .connecting:
            return RemoteHostedPresentation(badge: connecting)
        case .ready:
            return RemoteHostedPresentation(
                badge: ready, account: signedIn, canSignOut: true, removal: .deleteAccount
            )
        case .unavailable:
            var presentation = RemoteHostedPresentation(
                badge: unavailable, status: L10n.string("Temporarily unavailable")
            )
            withAccount(&presentation, canIssueCredentials: canIssueCredentials)
            return presentation
        }
    }

    /// A signed-in Mac can leave or delete its account whatever the service is doing; a
    /// signed-out one has one thing to do.
    private static func withAccount(
        _ presentation: inout RemoteHostedPresentation,
        canIssueCredentials: Bool
    ) {
        if canIssueCredentials {
            presentation.account = L10n.string("Signed in")
            presentation.canSignOut = true
            presentation.removal = .deleteAccount
        } else {
            presentation.action = .signIn
        }
    }

    // MARK: - Badges

    private static var off: RemoteStatusBadge {
        RemoteStatusBadge(text: L10n.string("Off"), tone: .neutral)
    }

    private static var ready: RemoteStatusBadge {
        RemoteStatusBadge(text: L10n.string("Ready"), tone: .positive)
    }

    private static var connecting: RemoteStatusBadge {
        RemoteStatusBadge(text: L10n.string("Connecting"), tone: .neutral)
    }

    private static var needsAttention: RemoteStatusBadge {
        RemoteStatusBadge(text: L10n.string("Needs attention"), tone: .caution)
    }

    private static var signedOut: RemoteStatusBadge {
        RemoteStatusBadge(text: L10n.string("Signed out"), tone: .neutral)
    }

    /// Unavailable because of this build, which nothing on this Mac can change.
    private static var unavailableHere: RemoteStatusBadge {
        RemoteStatusBadge(text: L10n.string("Not available"), tone: .neutral)
    }

    /// Unavailable because of the service, which may come back on its own.
    private static var unavailable: RemoteStatusBadge {
        RemoteStatusBadge(text: L10n.string("Not available"), tone: .caution)
    }
}
