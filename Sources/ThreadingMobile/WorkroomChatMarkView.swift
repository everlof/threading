import SwiftUI
import ThreadingRemoteKit

/// A chat's mark, drawn from the indices its Mac chose with the drawing the Mac's own pane uses
/// (`WorkroomChatMarkDrawing`), in the style this phone chose. The name beside it says which
/// chat it is, so the mark itself is decoration to VoiceOver.
struct WorkroomChatMarkView: View {
    @AppStorage(MobileWorkroomChatMarkPreference.key)
    private var style: WorkroomChatMarkStyle = .default

    let mark: RemoteWorkroomChatMarkDTO
    let name: String
    let side: CGFloat

    var body: some View {
        Canvas { [style] context, size in
            context.withCGContext { cgContext in
                WorkroomChatMarkDrawing.draw(mark, name: name, style: style, in: cgContext,
                                             rect: CGRect(origin: .zero, size: size), flipped: true)
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

/// How this phone draws chat marks. Each device chooses for itself; the seal unless chosen, and
/// a stored name this build does not know is the seal too, by `AppStorage`'s own default.
enum MobileWorkroomChatMarkPreference {
    static let key = "workroomChatMarkStyle"

    static func title(of style: WorkroomChatMarkStyle) -> String {
        switch style {
        case .sigill: return MobileL10n.string("Seal")
        case .monogram: return MobileL10n.string("Monogram")
        case .bauhaus: return MobileL10n.string("Bauhaus")
        }
    }
}

enum WorkroomChatMarkDefaults {
    /// A chat in the list of chats.
    static let row: CGFloat = 44
    /// The chat at the top of its own questions.
    static let header: CGFloat = 64
    /// Beside the chat's name above a question.
    static let chip: CGFloat = 22
}

/// Whom a question went to, on the owner's phone: the person's initial on a quiet tint of the
/// colour their Mac gave them (`WorkroomPersonColour`), so questions to different people tell
/// apart at a glance. A tint and not a chat mark's full colour, so it does not compete with the
/// asking chat's mark above it; the letter is the theme's ink, so it reads on every theme. From an
/// older Mac, which sends no colour, the tint is the theme's neutral. The name beside it says who
/// it is, so the badge itself is decoration to VoiceOver.
struct WorkroomPersonBadge: View {
    @Environment(\.remoteTheme) private var theme
    let name: String
    let colour: Int?
    let side: CGFloat

    var body: some View {
        Text(WorkroomChatMarkDrawing.initial(of: name))
            .font(.system(size: side * WorkroomPersonBadgeDefaults.letter, weight: .semibold))
            .foregroundStyle(theme.label)
            .frame(width: side, height: side)
            .background(tint(WorkroomPersonBadgeDefaults.fill), in: Circle())
            .overlay(Circle().strokeBorder(tint(WorkroomPersonBadgeDefaults.ring), lineWidth: 1))
            .accessibilityHidden(true)
    }

    private func tint(_ opacity: Double) -> Color {
        let palette = WorkroomChatMarkDrawing.palette
        guard let colour, palette.indices.contains(colour) else { return theme.controlResting }
        let value = palette[colour].light
        return Color(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255, opacity: opacity)
    }
}

enum WorkroomPersonBadgeDefaults {
    /// Beside "To …" on a row.
    static let row: CGFloat = 20
    /// Heading a person's waiting questions.
    static let group: CGFloat = 22
    /// Above a question the owner opened.
    static let header: CGFloat = 30
    /// The letter's size, as a share of the badge's.
    static let letter: CGFloat = 0.5
    /// How much of the person's colour shows: enough to tell people apart, little enough to stay
    /// quieter than the chat's mark and the state badges.
    static let fill = 0.3
    static let ring = 0.6
}
