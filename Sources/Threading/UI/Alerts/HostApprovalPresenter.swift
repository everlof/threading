import AppKit
import ThreadingRemoteKit

/// Puts a host-owned question an agent is waiting on to the person, on the Mac and on their phone.
///
/// The drop-in for `ConfirmationAlert` wherever the answer unblocks an agent: the same request,
/// plus the session it is asked for and what is asking. The Mac sheet is shown exactly as before,
/// and the same question is queued in `HostApprovalRequests`, so the owner's phone can answer it
/// and whichever device answers first settles it and closes the other.
///
/// **What the phone shows is the title, the message and the button titles — nothing else.** An
/// accessory view stays on the Mac, so a request whose substance lives in one must say it in the
/// message as well (`remoteMessage`). One too long for the phone is asked on the Mac alone, never
/// shortened: a summary of what is being approved is not what is being approved. A question that
/// cannot be put in words at all — a card with live controls — does not belong here.
@MainActor
enum HostApprovalPresenter {
    /// Up to three affirmative answers and a way out; `completion` receives the chosen index or
    /// `nil`. Returns a closure that withdraws the question, as closing its sheet would, or `nil`
    /// when it was refused before being asked (the completion has then already run).
    @discardableResult
    static func choose(
        _ request: ChoiceRequest,
        source: RemoteHostApprovalSource,
        for sessionID: SessionID,
        in window: NSWindow?,
        remoteMessage: String? = nil,
        completion: @escaping (Int?) -> Void
    ) -> (@MainActor () -> Void)? {
        guard (1...3).contains(request.options.count),
              request.options.allSatisfy(\.isEnabled) else {
            completion(nil)
            return nil
        }
        let presentation = ConfirmationPresentation()
        guard HostApprovalRequests.fits(title: request.title, message: remoteMessage ?? request.message) else {
            ConfirmationAlert.choose(request, in: window, presentation: presentation, completion: completion)
            return { presentation.dismiss() }
        }
        guard let requestID = HostApprovalRequests.shared.enqueue(
            sessionID: sessionID,
            title: request.title,
            message: remoteMessage ?? request.message,
            allowTitle: request.options[0].title,
            rememberTitle: request.options.count > 1 ? request.options[1].title : nil,
            allSitesTitle: request.options.count > 2 ? request.options[2].title : nil,
            denyTitle: request.cancelTitle,
            source: source,
            dismiss: { presentation.dismiss() },
            settle: { completion(index(of: $0)) }
        ) else { return nil }
        ConfirmationAlert.choose(request, in: window, presentation: presentation) { chosen in
            HostApprovalRequests.shared.resolve(
                sessionID: sessionID, id: requestID, decision: decision(for: chosen)
            )
        }
        return { HostApprovalRequests.shared.withdraw(sessionID: sessionID, id: requestID) }
    }

    /// One action and a way out, honouring the prompt's register exactly as `ConfirmationAlert`
    /// does: a prompt the person switched off answers yes without asking either device, and the
    /// Mac sheet keeps its "Don't ask again" box. The phone cannot tick that box; its answer is
    /// always for this once.
    @discardableResult
    static func ask(
        _ request: ConfirmationRequest,
        source: RemoteHostApprovalSource,
        for sessionID: SessionID,
        in window: NSWindow?,
        remoteMessage: String? = nil,
        settings: AppSettings = .shared,
        completion: @escaping (Bool) -> Void
    ) -> (@MainActor () -> Void)? {
        guard settings.asks(before: request.prompt) else {
            completion(true)
            return nil
        }
        let presentation = ConfirmationPresentation()
        guard HostApprovalRequests.fits(title: request.title, message: remoteMessage ?? request.message) else {
            ConfirmationAlert.ask(
                request, in: window, settings: settings, presentation: presentation,
                completion: completion
            )
            return { presentation.dismiss() }
        }
        guard let requestID = HostApprovalRequests.shared.enqueue(
            sessionID: sessionID,
            title: request.title,
            message: remoteMessage ?? request.message,
            allowTitle: request.confirmTitle,
            rememberTitle: nil,
            denyTitle: request.cancelTitle,
            source: source,
            dismiss: { presentation.dismiss() },
            settle: { completion($0 != .deny) }
        ) else { return nil }
        ConfirmationAlert.ask(
            request, in: window, settings: settings, presentation: presentation
        ) { accepted in
            HostApprovalRequests.shared.resolve(
                sessionID: sessionID, id: requestID, decision: accepted ? .allowOnce : .deny
            )
        }
        return { HostApprovalRequests.shared.withdraw(sessionID: sessionID, id: requestID) }
    }

    /// The wire keeps the browser grant's slot names; they are the first, second and third answer.
    private static func index(of decision: RemoteBrowserPermissionDecision) -> Int? {
        switch decision {
        case .allowOnce: 0
        case .allowRemembered: 1
        case .allowAllSites: 2
        case .deny: nil
        }
    }

    private static func decision(for chosen: Int?) -> RemoteBrowserPermissionDecision {
        switch chosen {
        case 0: .allowOnce
        case 1: .allowRemembered
        case 2: .allowAllSites
        default: .deny
        }
    }
}
