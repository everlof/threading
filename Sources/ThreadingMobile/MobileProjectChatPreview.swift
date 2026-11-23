import SwiftUI
import ThreadingRemoteKit

/// A value projection; hidden chats never become collection rows or hosted views.
struct MobileProjectChatPreview {
    enum Stage: Int {
        case compact, firstBatch, secondBatch, all

        var limit: Int {
            switch self {
            case .compact: 3
            case .firstBatch: 8
            case .secondBatch: 13
            case .all: .max
            }
        }

        var next: Stage {
            switch self {
            case .compact: .firstBatch
            case .firstBatch: .secondBatch
            case .secondBatch, .all: .all
            }
        }
    }

    static let visibleLimit = 3
    let stage: Stage
    let nextStage: Stage
    let nextRevealCount: Int
    let sessions: ArraySlice<RemoteSessionSummaryDTO>
    let hiddenCount: Int
    let canExpand: Bool
    let isExpanded: Bool
    let attentionCount: Int
    let workingCount: Int

    init(sessions: [RemoteSessionSummaryDTO], isExpanded: Bool, isLive: Bool) {
        self.init(sessions: sessions, stage: isExpanded ? .all : .compact, isLive: isLive)
    }

    init(sessions: [RemoteSessionSummaryDTO], stage: Stage, isLive: Bool) {
        self.stage = stage
        canExpand = sessions.count > Self.visibleLimit
        self.sessions = sessions.prefix(stage.limit)
        hiddenCount = sessions.count - self.sessions.count
        isExpanded = hiddenCount == 0 && stage != .compact
        nextStage = isExpanded ? .compact : stage.next
        nextRevealCount = min(sessions.count, nextStage.limit) - self.sessions.count
        var attention = 0
        var working = 0
        if isLive {
            for session in sessions.dropFirst(self.sessions.count) where !session.isArchived {
                switch session.state {
                case .needsAttention, .awaitingUser, .limitReached: attention += 1
                case .working where session.isAvailable: working += 1
                default: break
                }
            }
        }
        attentionCount = attention
        workingCount = working
    }

    /// Whether the row offers Show fewer beside its offer of more: once the list is past its first
    /// page, folding back never waits for the rest to be opened first.
    var showsFewerBesideMore: Bool { stage != .compact && hiddenCount > 0 }

    var title: String {
        if isExpanded { return MobileL10n.string("Show fewer") }
        if nextStage == .all {
            return MobileL10n.string("Show remaining (%lld)", Int64(hiddenCount))
        }
        return MobileL10n.string("Show %lld more", Int64(nextRevealCount))
    }

    var attentionDescription: String {
        guard attentionCount > 0 else { return "" }
        return attentionCount == 1 ? MobileL10n.string("1 needs attention")
            : MobileL10n.string("%lld need attention", Int64(attentionCount))
    }

    var workingDescription: String {
        workingCount > 0 ? MobileL10n.string("%lld working", Int64(workingCount)) : ""
    }

    var activityDescription: String {
        [attentionDescription, workingDescription].filter { !$0.isEmpty }.joined(separator: " · ")
    }

}

/// The collection's existing plate owns the ground and outline. Each button only owns its
/// pressed wash and content, and together they occupy one ordinary reusable, Dynamic Type-sized
/// row.
///
/// Between the first page and the last, Show fewer stands at the trailing edge beside the offer
/// of more. It is the other half of the same disclosure and the row has the room, so a person who
/// opened one page too many never has to open the rest before they can close it. Once everything
/// shows, the whole row is Show fewer, as before.
struct MobileProjectChatDisclosure: View {
    let preview: MobileProjectChatPreview
    let projectTitle: String
    /// Moves the preview to a stage: the leading offer's next one, or back to the first page.
    let move: (MobileProjectChatPreview.Stage) -> Void
    @Environment(\.remoteTheme) private var theme

    var body: some View {
        Group {
            if preview.showsFewerBesideMore {
                // Judged on the offer's title alone (the activity line has no width of its own),
                // so Show fewer keeps its words wherever the title does; when it cannot, it keeps
                // its chevron, its spoken label and the minimum tap target.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) {
                        offer
                        fewer(spellsItOut: true)
                    }
                    HStack(spacing: 0) {
                        offer
                        fewer(spellsItOut: false)
                    }
                }
            } else {
                offer
            }
        }
        .onAppear { MobileButtonFeedback.shared.prepare() }
    }

    /// The leading button: the next page, the rest, or — once everything shows — Show fewer.
    private var offer: some View {
        Button {
            press(preview.nextStage)
        } label: {
            HStack(spacing: MobileDesign.Spacing.medium) {
                Image(systemName: preview.isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.semibold))
                    .frame(width: MobileDesign.Size.rowMark)
                VStack(alignment: .leading, spacing: MobileDesign.Spacing.hairline) {
                    Text(preview.title)
                        .font(.subheadline.weight(.medium))
                    if !preview.activityDescription.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            (Text(preview.attentionDescription).foregroundColor(theme.warning)
                                + Text(verbatim: preview.attentionCount > 0 && preview.workingCount > 0
                                    ? " · " : "").foregroundColor(theme.secondaryLabel)
                                + Text(preview.workingDescription).foregroundColor(theme.secondaryLabel))
                                .fixedSize(horizontal: true, vertical: false)
                            // Keep both counts readable at accessibility sizes. The button's
                            // complete accessibility value still spells out their meaning.
                            HStack(spacing: MobileDesign.Spacing.medium) {
                                if preview.attentionCount > 0 {
                                    Label {
                                        Text(verbatim: String(preview.attentionCount))
                                    } icon: {
                                        Image(systemName: "exclamationmark.circle")
                                    }
                                    .foregroundStyle(theme.warning)
                                }
                                if preview.workingCount > 0 {
                                    Text(preview.workingDescription)
                                        .foregroundStyle(theme.secondaryLabel)
                                }
                            }
                        }
                        .font(.caption2)
                        .frame(idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(theme.accent)
            .padding(.horizontal, MobileDesign.Spacing.medium)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(minHeight: MobileDesign.Size.minimumTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(MobileProjectDisclosureButtonStyle())
        .accessibilityLabel(MobileL10n.string(
            preview.isExpanded ? "Show fewer chats in %@" : "Show more chats in %@",
            projectTitle
        ))
        .accessibilityValue([preview.title, preview.activityDescription]
            .filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityIdentifier("project-chat-disclosure.\(projectTitle)")
    }

    /// Folds straight back to the first page. Its chevron sits at the outer edge, mirroring the
    /// offer's: down at the leading end opens more, up at the trailing end folds back.
    private func fewer(spellsItOut: Bool) -> some View {
        Button {
            press(.compact)
        } label: {
            HStack(spacing: MobileDesign.Spacing.tight) {
                if spellsItOut {
                    Text(MobileL10n.string("Show fewer"))
                        .font(.subheadline.weight(.medium))
                }
                Image(systemName: "chevron.up")
                    .font(.caption.weight(.semibold))
            }
            .lineLimit(1)
            .foregroundStyle(theme.accent)
            .padding(.horizontal, MobileDesign.Spacing.medium)
            .frame(minWidth: MobileDesign.Size.minimumTapTarget, maxHeight: .infinity)
            .frame(minHeight: MobileDesign.Size.minimumTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(MobileProjectDisclosureButtonStyle())
        // Its own width, never a share of the row: the offer beside it is what stretches.
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(MobileL10n.string("Show fewer chats in %@", projectTitle))
        .accessibilityIdentifier("project-chat-disclosure.fewer.\(projectTitle)")
    }

    private func press(_ stage: MobileProjectChatPreview.Stage) {
        MobileButtonFeedback.shared.perform()
        move(stage)
    }
}

struct MobileProjectDisclosureButtonStyle: ButtonStyle {
    @Environment(\.remoteTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? theme.controlResting : .clear)
            .animation(reduceMotion ? nil : .easeOut(duration: MobileDesign.Motion.controlResponse),
                       value: configuration.isPressed)
    }
}
