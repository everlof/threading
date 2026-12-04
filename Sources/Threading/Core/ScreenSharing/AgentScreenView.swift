import Foundation
import ThreadingScreenKit

/// Whether a chat's agent may see a screen in the chat's panel.
///
/// A screen made for the work, a Simulator or an emulator, is the agent's already, as the
/// `simulator_*` tools are. A personal screen shows everything on it, notifications included, so
/// it is shown to the agent only while the person allows it in its tab, for that device. A
/// personal screen whose tab cannot hold that permission is never shown. Asked again on every
/// look, so turning it off takes effect at the agent's next question.
@MainActor
enum AgentScreenView {
    static func mayView(_ source: any SharedScreenSource) -> Bool {
        guard source.shareTraits.isPersonal else { return true }
        guard let tab = source as? any AgentScreenViewTab else { return false }
        return tab.agentViewIsAllowed
    }
}

/// A tab whose personal screen the person can let the chat's agent see.
///
/// Allowing it is a menu row, never a question: the agent cannot ask for it with a prompt, it can
/// only say that it would need it. The permission is the tab's, for the screen it shows, so it
/// ends when the tab closes, the tab switches to another device, or the person turns it off. A
/// look is never input.
@MainActor
protocol AgentScreenViewTab: SharedScreenSource {
    /// The screen the person let the agent see, if any. Kept by the tab so its lifetime is the
    /// tab's; the tab redraws its status line when it changes.
    var agentViewGrant: SharedScreenID? { get set }
}

extension AgentScreenViewTab {
    /// Whether the person lets the agent see the screen this tab shows now.
    var agentViewIsAllowed: Bool {
        guard let screen = shareScreenID else { return false }
        return agentViewGrant == screen
    }

    var canToggleAgentView: Bool { shareTraits.isPersonal && shareScreenID != nil }

    func toggleAgentView() {
        guard canToggleAgentView else { return }
        agentViewGrant = agentViewIsAllowed ? nil : shareScreenID
    }
}
