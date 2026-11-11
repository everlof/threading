import AppKit

/// The confirmation rows shown in General Settings on either desktop host. Hosts provide
/// preference state and actions; this component owns the row and card hierarchy.
@MainActor
enum SettingsConfirmationCard {
    struct Choice {
        let title: String
        let subtitle: String
        let control: NSView
        /// The "?" beside the title, when the prompt has more to say than its one line.
        var helpButton: NSView? = nil
    }

    static func make(choices: [Choice], trailingRows: [NSView] = [])
        -> (card: SettingsCard, choiceRows: [NSView]) {
        let choiceRows = choices.map { choice in
            SettingsRowStructure.make(title: choice.title,
                                      subtitle: choice.subtitle,
                                      control: choice.control,
                                      helpButton: choice.helpButton)
        }
        return (SettingsCard(rows: choiceRows + trailingRows), choiceRows)
    }
}
