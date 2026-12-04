import Foundation
import ThreadingScreenKit

extension AgentScreenViewTab {
    /// The row, offered only by a personal screen: a test device's screen is the agent's already.
    func agentViewMenuEntries() -> [ThemedMenuEntry] {
        guard shareTraits.isPersonal else { return [] }
        return [
            .item(ThemedMenuItem(
                title: L10n.string("Let the Agent See This Screen"),
                help: L10n.string("Lets this chat's agent look at the screen, notifications included, until you turn it off or close the tab. It can never touch it."),
                isSelected: agentViewIsAllowed,
                isEnabled: canToggleAgentView,
                onChoose: { [weak self] in self?.toggleAgentView() }
            )),
        ]
    }
}
