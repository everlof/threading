import Foundation
import ThreadingScreenKit

/// A tab that shows a screen, and so can keep its last 30 seconds and send them to its chat. The
/// behaviour and the two menu rows are written once here, so every kind of screen offers the same
/// rows in the same order and says the same things; a tab names only its chat and how it shows a
/// short message.
@MainActor
protocol ScreenClipKeepingTab: SharedScreenSource {
    /// The chat this tab belongs to.
    var chatSessionID: SessionID? { get }
    /// Says one short thing in the tab's status line, briefly.
    func showClipMessage(_ message: String)
}

extension ScreenClipKeepingTab {
    var isKeepingLastSeconds: Bool { ScreenClipKeeping.shared.isKeeping(self) }

    var canToggleKeepingLastSeconds: Bool {
        isKeepingLastSeconds || ScreenClipKeeping.shared.canStartKeeping(self)
    }

    var canSendLastSeconds: Bool { isKeepingLastSeconds && chatSessionID != nil }

    func toggleKeepingLastSeconds() {
        let wasKeeping = isKeepingLastSeconds
        let keeps = ScreenClipKeeping.shared.toggleKeeping(self)
        if !wasKeeping, !keeps, shareScreenID != nil {
            showClipMessage(L10n.string("Four screens keep their last 30 seconds already"))
        }
    }

    func sendLastSeconds() {
        guard let sessionID = chatSessionID else { return }
        showClipMessage(L10n.string("Sending the last 30 seconds…"))
        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await ScreenClipKeeping.shared.sendLastSeconds(of: self, to: sessionID)
            self.showClipMessage(outcome.statusMessage)
        }
    }

    /// The two rows, in this order on every kind of screen.
    func lastSecondsMenuEntries() -> [ThemedMenuEntry] {
        [
            .item(ThemedMenuItem(
                title: L10n.string("Keep the Last 30 Seconds"),
                help: L10n.string("Keeps this screen's last 30 seconds in memory while it is on, ready to send to the chat."),
                isSelected: isKeepingLastSeconds,
                isEnabled: canToggleKeepingLastSeconds,
                onChoose: { [weak self] in self?.toggleKeepingLastSeconds() }
            )),
            .item(ThemedMenuItem(
                title: L10n.string("Send Last 30 Seconds"),
                help: L10n.string("Sends the last 30 seconds to the chat as a movie."),
                isEnabled: canSendLastSeconds,
                onChoose: { [weak self] in self?.sendLastSeconds() }
            )),
        ]
    }
}

/// What a screen's tab says about who is taking its pictures, and who may: one set of words, in
/// one order, on every kind of screen.
enum SharedScreenStatusWords {
    static func parts(
        for summary: SharedScreenConsumerSummary,
        viewerHoldsFinger: Bool = false,
        agentMayView: Bool = false
    ) -> [String] {
        var parts: [String] = []
        if viewerHoldsFinger {
            parts.append(L10n.string("iPhone is touching"))
        } else if summary.viewers > 0 {
            parts.append(L10n.string("Shown on iPhone"))
        }
        if summary.keepsLastMoments {
            parts.append(L10n.string("Keeping the last 30 seconds"))
        }
        // Said only where it was allowed. A test device's screen is the agent's anyway, and
        // saying so on every Simulator would be a sentence nobody needs.
        if agentMayView {
            parts.append(L10n.string("The agent can see this screen"))
        }
        return parts
    }
}
