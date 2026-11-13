import SwiftUI
import ThreadingRemoteKit

/// One chat in the participant's list: its mark, its name, the room it asked in, and what waits —
/// a count that is this chat's share of the app's badge, or that everything is answered.
struct WorkroomChatRow: View {
    @Environment(\.remoteTheme) private var theme
    let chat: RemoteWorkroomChatDTO

    var body: some View {
        HStack(alignment: .center, spacing: MobileDesign.Spacing.medium) {
            WorkroomChatMarkView(mark: chat.mark, name: chat.name, side: WorkroomChatMarkDefaults.row)
            VStack(alignment: .leading, spacing: MobileDesign.Spacing.hairline) {
                Text(chat.name)
                    .font(.headline)
                    .foregroundStyle(theme.label)
                    .lineLimit(1)
                if let room = chat.rooms.first {
                    Text(room.title)
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryLabel)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                if chat.unread > 0 {
                    WorkroomBadge(text: MobileL10n.string("New message"), emphasis: .new)
                        .padding(.top, MobileDesign.Spacing.hairline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if chat.waiting > 0 {
                Text(chat.waiting.formatted())
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(theme.accentForeground)
                    .padding(.horizontal, MobileDesign.Spacing.small)
                    .frame(minWidth: WorkroomChatRowDefaults.countSide, minHeight: WorkroomChatRowDefaults.countSide)
                    .background(theme.accent, in: Capsule())
            } else {
                Text(MobileL10n.string("All answered"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.positive)
            }
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(theme.tertiaryLabel)
        }
        .padding(MobileDesign.Spacing.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .workroomCard(theme)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(chat.waiting > 0
                            ? MobileL10n.string("%d waiting", chat.waiting) : MobileL10n.string("All answered"))
        .accessibilityAddTraits(.isButton)
    }
}

/// The top of one chat's questions: its mark and name, that an AI agent asks, and each room it
/// asked in with what the agent said the room is for and when it closes. The chat's name is the
/// owner's; the room's purpose is where the person finds out what it is about.
struct WorkroomChatHeader: View {
    @Environment(\.remoteTheme) private var theme
    let chat: RemoteWorkroomChatDTO

    var body: some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.medium) {
            HStack(spacing: MobileDesign.Spacing.medium) {
                WorkroomChatMarkView(mark: chat.mark, name: chat.name, side: WorkroomChatMarkDefaults.header)
                VStack(alignment: .leading, spacing: MobileDesign.Spacing.tight) {
                    Text(chat.name)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(theme.label)
                        .lineLimit(2)
                    WorkroomTag(text: MobileL10n.string("AI agent"))
                }
            }
            .accessibilityElement(children: .combine)
            ForEach(chat.rooms, id: \.title) { room in
                VStack(alignment: .leading, spacing: MobileDesign.Spacing.tight) {
                    Text(MobileL10n.string("Room"))
                        .font(.caption.weight(.semibold))
                        .textCase(.uppercase)
                        .foregroundStyle(theme.secondaryLabel)
                    Text(room.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.label)
                    if !room.purpose.isEmpty {
                        MobileMarkdownView(room.purpose, font: .subheadline)
                            .foregroundStyle(theme.label)
                    }
                    if let closes = room.closesAt {
                        Text(MobileL10n.string("Open until %@", Date(timeIntervalSince1970: closes)
                            .formatted(date: .abbreviated, time: .omitted)))
                            .font(.caption)
                            .foregroundStyle(theme.secondaryLabel)
                    }
                }
                .padding(MobileDesign.Spacing.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .workroomCard(theme)
            }
        }
    }
}

enum WorkroomChatRowDefaults {
    /// The count's capsule: a tap target's share, a number's width.
    static let countSide: CGFloat = 26
}
