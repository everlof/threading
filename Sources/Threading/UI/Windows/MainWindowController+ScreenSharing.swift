import ThreadingScreenKit

/// The seam screen sharing finds a chat's screens through. Core never reaches into panes; the
/// window answers with the members of the chat's Simulator workspace and then its iPhone tab,
/// restoring its tabs if the chat has not been shown since launch, as an agent's command would.
extension MainWindowController: SessionScreensResolving {
    func sharedScreens(in sessionID: SessionID) -> [any SharedScreenSource] {
        let simulators: [any SharedScreenSource] = displayPaneController.simulatorWorkspace(for: sessionID)?.simulators ?? []
        guard let iPhone = displayPaneController.realDevice(for: sessionID) else { return simulators }
        return simulators + [iPhone]
    }
}
