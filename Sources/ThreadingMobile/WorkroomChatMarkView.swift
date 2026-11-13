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
