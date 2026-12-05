import ThreadingScreenKit

/// The seam screen sharing finds a chat's screens through. Core never reaches into panes; the
/// window answers with the members of the chat's Simulator workspace and then its iPhone tab,
/// restoring its tabs if the chat has not been shown since launch, as an agent's command would.
extension MainWindowController: SessionScreensResolving {
    func sharedScreens(in sessionID: SessionID) -> [any SharedScreenSource] {
        displayPaneController.sharedScreens(for: sessionID)
    }
}

/// A phone's broadcast was bound to a chat. Its iPhone tab shows that phone, opened when the chat
/// has none: on screen the way the header's iPhone button shows it, and quietly for a chat that
/// is not on screen, whose tab is waiting when the person opens it.
extension MainWindowController: PhoneBroadcastPresenting {
    func showBroadcast(from phone: PhysicalDeviceID, in sessionID: SessionID) {
        guard sessionID == currentSessionID else {
            displayPaneController.activateRealDevice(for: sessionID, deviceID: phone)
            return
        }
        showIPhone(phone)
    }
}
