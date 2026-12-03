import SwiftUI
import ThreadingMarkdownModel
import ThreadingRemoteKit
import UIKit

/// Where the keyboard is on a question: a written field of the form, the comment that goes with
/// the answer, or the box for writing to the agent.
enum WorkroomFocus: Hashable {
    case field(String)
    case comment
    case composer

    /// A place in the answer form. While one has the keyboard the box for writing to the agent
    /// steps aside: two text boxes at the keyboard's edge read as one broken one.
    var isForm: Bool { self != .composer }

    /// The id the page scrolls to for it.
    var anchor: String {
        switch self {
        case .field(let id): return "workroom.field." + id
        case .comment: return "workroom.comment"
        case .composer: return "workroom.bottom"
        }
    }
}

/// One Linked Workroom question as a conversation: the question, the form that answers it, every
/// answer and message in the order the Mac stored them, and a box to write in at the bottom.
///
/// A participant answers, writes to the agent and may decline. The owner reads and comments; the
/// form and Decline are the person's alone, and the Mac refuses them whatever this screen shows.
///
/// The keyboard follows one focus: the answer form's written fields in order — previous and next
/// above the keyboard, Return moving on from a one-line field — then the comment, and the box for
/// writing to the agent apart from them. What the person has chosen and typed is kept per question
/// (`WorkroomDraftStore`) until it is sent, so leaving the question loses none of it.
struct WorkroomQuestionView: View {
    @EnvironmentObject private var model: RemoteAppModel
    @EnvironmentObject private var notifications: RemoteNotificationManager
    @Environment(\.remoteTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    let questionID: String

    @State private var question: RemoteWorkroomQuestionDTO?
    @State private var failure: String?
    @State private var draft = WorkroomAnswerDraft()
    /// Set by the first edit, so a refresh never replaces what the person is choosing.
    @State private var draftIsDirty = false
    /// Whether a kept draft has been put back yet; once per question.
    @State private var hasRestoredDraft = false
    @State private var showsAnswerForm = false
    @State private var message = ""
    /// The person asked to write before answering. Until then an open question keeps its box
    /// folded away, so the form is the one place to type, as the portal does.
    @State private var wantsToWrite = false
    /// The box writes to the Mac's owner instead of the agent; offered only while the question
    /// names an owner who takes messages, and kept while this question is open on screen.
    @State private var writesToOwner = false
    @FocusState private var focus: WorkroomFocus?
    /// A place to bring to the middle of the page: the field focus moved to, or the one a check
    /// stopped at. Taps scroll nothing; the system already keeps a tapped field in view.
    @State private var scrollTarget: WorkroomFocus?
    /// The field the last check stopped at, marked until it is changed.
    @State private var flagged: WorkroomFocus?
    // Loaders (status-integrity review): the first load, and one send at a time — answer,
    // message or decline — each an awaited `RemoteClient` request bounded by its timeout. Success
    // replaces the page with the Mac's updated question; failure leaves `problem` or `actionError`
    // with the person's text intact; nothing is restored from cache.
    @State private var isSending = false
    @State private var justSaved = false
    @State private var problem: String?
    @State private var actionError: String?
    @State private var isDeclining = false
    @State private var declineReason = ""
    /// Whether the first copy has placed the page yet; later copies leave the scroll alone.
    @State private var hasPositioned = false

    private static let topID = "workroom.top"
    private static let bottomID = "workroom.bottom"

    private var formHasFocus: Bool { focus?.isForm == true }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: MobileDesign.Spacing.medium) {
                    Color.clear.frame(height: 0).id(Self.topID)
                    if let question {
                        page(question)
                    } else if let failure {
                        WorkroomFailureCard(
                            title: MobileL10n.string("Couldn’t open the question"),
                            message: failure,
                            retry: { Task { await load() } }
                        )
                    } else {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                    }
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .padding(MobileDesign.Spacing.inset)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await load() }
            .safeAreaInset(edge: .bottom) {
                if let question, showsComposer(question), !formHasFocus {
                    composer
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: MobileWorkroomMotion.composerStep), value: formHasFocus)
            .onChange(of: justSaved) { _, saved in
                if saved { withAnimation { proxy.scrollTo(Self.topID, anchor: .top) } }
            }
            .onChange(of: question?.version) { _, _ in
                // An answered or closed question is read for its conversation, which is what
                // a "new message" opens it for: start at the newest. An open one starts at the
                // question and its form.
                guard !hasPositioned, let question else { return }
                hasPositioned = true
                if question.state != .open, !question.entries.isEmpty {
                    DispatchQueue.main.async { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                }
            }
            .onChange(of: question?.entries.count) { old, new in
                // A new message arriving or being sent: follow it, the way a chat does.
                guard let old, let new, new > old else { return }
                withAnimation { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
            .onChange(of: focus) { _, focused in
                if focused == .composer { withAnimation { proxy.scrollTo(Self.bottomID, anchor: .bottom) } }
            }
            .onChange(of: scrollTarget) { _, target in
                guard let target else { return }
                scrollTarget = nil
                // After this update has laid out the check's message. The anchor is measured in
                // the scroll view's frame, which runs under the navigation bar: `.top` put the
                // field behind the bar, so it is brought a quarter of the way down instead.
                DispatchQueue.main.async {
                    withAnimation { proxy.scrollTo(target.anchor, anchor: MobileWorkroomMotion.fieldAnchor) }
                }
            }
        }
        .background(theme.ground.ignoresSafeArea())
        .toolbar {
            if let question {
                ToolbarItem(placement: .topBarTrailing) { actionsMenu(question) }
            }
            // A number's keypad has no Return key, and a long answer's Return breaks the line:
            // the bar above the keyboard moves between the form's fields and puts the keyboard
            // away. The box for writing to the agent has its own send and no bar.
            if formHasFocus {
                ToolbarItemGroup(placement: .keyboard) {
                    Button { moveFocus(by: -1) } label: { Image(systemName: "chevron.up") }
                        .disabled(neighbour(by: -1) == nil)
                        .accessibilityLabel(MobileL10n.string("Previous field"))
                        .tint(theme.accent)
                    Button { moveFocus(by: 1) } label: { Image(systemName: "chevron.down") }
                        .disabled(neighbour(by: 1) == nil)
                        .accessibilityLabel(MobileL10n.string("Next field"))
                        .tint(theme.accent)
                    Spacer()
                    Button(MobileL10n.string("Done")) { focus = nil }
                        .fontWeight(.semibold)
                        .tint(theme.accent)
                }
            }
        }
        .opensWebLinksInApp()
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(theme.surface, for: .navigationBar)
        .task(id: questionID) { await poll() }
        .onDisappear(perform: keepDraft)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { keepDraft() }
        }
        .themedAlert(
            "Couldn’t send",
            message: actionError ?? "",
            isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } }),
            actions: [ThemedDialogAction("OK")]
        )
        .themedAlert(
            "Decline the question",
            message: "Say why, for example that someone else should answer. The question closes.",
            isPresented: $isDeclining,
            textField: ThemedDialogTextField("Reason", text: $declineReason),
            actions: [
                ThemedDialogAction("Cancel", role: .cancel) { declineReason = "" },
                ThemedDialogAction("Decline", role: .destructive) { decline() },
            ]
        )
    }

    /// The room the question was asked in; the screen is one of its questions.
    private var navigationTitle: String {
        guard let room = question?.roomTitle, !room.isEmpty else { return MobileL10n.string("Question") }
        return room
    }

    // MARK: Page

    @ViewBuilder
    private func page(_ question: RemoteWorkroomQuestionDTO) -> some View {
        if justSaved { savedNotice(question) }
        header(question)
        if question.canAnswer { answerSection(question) }
        if question.canMessage, !showsComposer(question) {
            Button {
                wantsToWrite = true
                DispatchQueue.main.async { focus = .composer }
            } label: {
                Label(MobileL10n.string("Need to ask something before you answer?"),
                      systemImage: "bubble.left")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: MobileDesign.Size.minimumTapTarget)
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.accent)
        }
        if !question.entries.isEmpty {
            Text(MobileL10n.string("Conversation"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.secondaryLabel)
                .padding(.top, MobileDesign.Spacing.small)
            ForEach(question.entries) { entry in
                WorkroomEntryBubble(entry: entry, viewer: question.viewer)
            }
        }
        if awaitsReply(question) { replyPrompt(question) }
        closingNote(question)
        if question.canDecline {
            Button {
                isDeclining = true
            } label: {
                Text(MobileL10n.string("Can’t answer this? Decline the question"))
                    .font(.footnote.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: MobileDesign.Size.minimumTapTarget)
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.secondaryLabel)
        }
        if !justSaved, question.state != .open, question.viewer == .participant, let next = question.nextQuestionID {
            Button {
                open(next)
            } label: {
                Label(MobileL10n.string("Next question"), systemImage: "arrow.right")
            }
            .buttonStyle(MobileThemedActionButtonStyle(kind: .secondary, theme: theme))
        }
    }

    private func header(_ question: RemoteWorkroomQuestionDTO) -> some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.small) {
            if let mark = question.chat {
                // The chat that asked, as the list of chats shows it, and where in its room this
                // question stands.
                HStack(spacing: MobileDesign.Spacing.small) {
                    WorkroomChatMarkView(mark: mark, name: question.askerName, side: WorkroomChatMarkDefaults.chip)
                    Text(question.askerName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.label)
                    WorkroomTag(text: MobileL10n.string("AI agent"))
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(MobileL10n.string("From %@", question.askerName))
                if let position = question.position, let count = question.positionCount, count > 1 {
                    Text(MobileL10n.string("Question %d of %d", position, count))
                        .font(.caption.weight(.semibold))
                        .textCase(.uppercase)
                        .foregroundStyle(theme.secondaryLabel)
                }
            } else {
                HStack(spacing: MobileDesign.Spacing.tight) {
                    Text(MobileL10n.string("From %@", question.askerName))
                    WorkroomTag(text: MobileL10n.string("AI agent"))
                }
                .font(.footnote)
                .foregroundStyle(theme.secondaryLabel)
            }
            if question.viewer == .owner {
                // Whom it went to, as plainly as who asked and in the person's colour: the owner
                // reads questions to several people, and a grey footnote under the chat was missed.
                HStack(spacing: MobileDesign.Spacing.small) {
                    WorkroomPersonBadge(name: question.personName, colour: question.personColour,
                                        side: WorkroomPersonBadgeDefaults.header)
                    Text(MobileL10n.string("To %@", question.personName))
                        .font(.headline)
                        .foregroundStyle(theme.label)
                }
                .accessibilityElement(children: .combine)
            }
            HStack(alignment: .top) {
                Text(question.title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(theme.label)
                Spacer(minLength: MobileDesign.Spacing.small)
                if awaitsReply(question) {
                    WorkroomBadge(text: MobileL10n.string("Follow-up"), emphasis: .waiting)
                } else {
                    WorkroomStateBadge(state: question.state)
                }
            }
            // What the agent wrote is Markdown, drawn as its terminal would draw it.
            MobileMarkdownView(question.prompt)
                .foregroundStyle(theme.label)
            if !question.background.isEmpty {
                Divider().overlay(theme.divider)
                Text(MobileL10n.string("Background"))
                    .font(.subheadline.weight(.semibold))
                MobileMarkdownView(question.background, font: .subheadline)
                    .foregroundStyle(theme.label)
            }
            if !question.evidence.isEmpty {
                Divider().overlay(theme.divider)
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: MobileDesign.Spacing.medium) {
                        ForEach(Array(question.evidence.enumerated()), id: \.offset) { _, item in
                            VStack(alignment: .leading, spacing: MobileDesign.Spacing.hairline) {
                                Text(item.label).font(.subheadline.weight(.semibold))
                                MobileMarkdownView(item.text, font: .subheadline)
                                if let source = item.source {
                                    Text(MobileL10n.string("Source: %@", source))
                                        .font(.caption)
                                        .foregroundStyle(theme.secondaryLabel)
                                }
                            }
                        }
                    }
                    .padding(.top, MobileDesign.Spacing.small)
                } label: {
                    Text(MobileL10n.string("Evidence (%ld)", question.evidence.count))
                        .font(.subheadline.weight(.semibold))
                }
                .tint(theme.accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(MobileDesign.Spacing.inset)
        .workroomCard(theme)
    }

    private func savedNotice(_ question: RemoteWorkroomQuestionDTO) -> some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.medium) {
            Label(MobileL10n.string("Your answer is saved. The agent that asked has received it."),
                  systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.positive)
            if let next = question.nextQuestionID {
                Button {
                    open(next)
                } label: {
                    Label(MobileL10n.string("Next question"), systemImage: "arrow.right")
                }
                .buttonStyle(MobileThemedActionButtonStyle(kind: .primary, theme: theme))
            } else {
                Text(MobileL10n.string("That was the last open question. Thank you!"))
                    .font(.subheadline)
                    .foregroundStyle(theme.label)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(MobileDesign.Spacing.inset)
        .workroomCard(theme, emphasized: true)
    }

    /// The agent wrote after the answer and the question is waiting on this person again: say so
    /// where the conversation ends, with the way to reply, rather than leaving "Answered" and Next
    /// question as the page's only suggestions.
    private func replyPrompt(_ question: RemoteWorkroomQuestionDTO) -> some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.medium) {
            Label(MobileL10n.string("%@ is waiting for your reply.", question.askerName),
                  systemImage: "arrowshape.turn.up.left")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.label)
            Button {
                focus = .composer
            } label: {
                Text(MobileL10n.string("Reply"))
            }
            .buttonStyle(MobileThemedActionButtonStyle(kind: .primary, theme: theme))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(MobileDesign.Spacing.inset)
        .workroomCard(theme, emphasized: true)
    }

    private func hasAnswer(_ question: RemoteWorkroomQuestionDTO) -> Bool {
        question.entries.contains { $0.kind == .answer }
    }

    @ViewBuilder
    private func answerSection(_ question: RemoteWorkroomQuestionDTO) -> some View {
        if hasAnswer(question) {
            DisclosureGroup(isExpanded: $showsAnswerForm) {
                answerForm(question, revising: true)
                    .padding(.top, MobileDesign.Spacing.medium)
            } label: {
                Text(MobileL10n.string("Change your answer"))
                    .font(.headline)
                    .foregroundStyle(theme.label)
            }
            .tint(theme.accent)
            .padding(MobileDesign.Spacing.inset)
            .workroomCard(theme)
        } else {
            VStack(alignment: .leading, spacing: MobileDesign.Spacing.medium) {
                Text(MobileL10n.string("Your answer")).font(.headline)
                answerForm(question, revising: false)
            }
            .padding(MobileDesign.Spacing.inset)
            .workroomCard(theme)
        }
    }

    private func answerForm(_ question: RemoteWorkroomQuestionDTO, revising: Bool) -> some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.large) {
            ForEach(question.fields) { field in
                WorkroomFieldEditor(
                    field: field,
                    draft: draftBinding,
                    focus: $focus,
                    isFlagged: flagged == .field(field.id),
                    advance: { moveFocus(from: .field(field.id), by: 1) },
                    hasNext: neighbour(of: .field(field.id), by: 1) != nil
                )
            }
            WorkroomTextEntry(
                label: question.fields.isEmpty
                    ? MobileL10n.string("Your answer")
                    : MobileL10n.string("Comment with your answer (optional)"),
                prompt: question.fields.isEmpty
                    ? MobileL10n.string("Write your answer here")
                    : MobileL10n.string("Anything the agent should know"),
                text: Binding(get: { draft.comment }, set: {
                    draft.comment = $0
                    draftIsDirty = true
                    clearProblem()
                }),
                isLong: true,
                isFlagged: flagged == .comment
            )
            .focused($focus, equals: .comment)
            // Screenshot evidence opens the form's keyboard here, the one field every form has.
            .mobileUIEvidenceKeyboardFocus(Binding(get: { focus == .comment }, set: { focus = $0 ? .comment : nil }))
            .id(WorkroomFocus.comment.anchor)
            if let problem {
                Label(problem, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(theme.negative)
            }
            Button {
                submitAnswer(question)
            } label: {
                HStack {
                    if isSending { ProgressView().controlSize(.small) }
                    Text(revising ? MobileL10n.string("Update answer") : MobileL10n.string("Send answer"))
                }
            }
            .buttonStyle(MobileThemedActionButtonStyle(kind: .primary, theme: theme))
            .disabled(isSending)
        }
    }

    /// Edits go through here so a refresh can tell a draft the person touched from one it filled.
    private var draftBinding: Binding<WorkroomAnswerDraft> {
        Binding(get: { draft }, set: { draft = $0; draftIsDirty = true; clearProblem() })
    }

    private func clearProblem() {
        problem = nil
        flagged = nil
    }

    @ViewBuilder
    private func closingNote(_ question: RemoteWorkroomQuestionDTO) -> some View {
        switch question.state {
        case .declined:
            WorkroomNote(text: question.viewer == .participant
                         ? MobileL10n.string("You declined this question.")
                         : MobileL10n.string("This question was declined."))
        case .withdrawn:
            WorkroomNote(text: MobileL10n.string("The agent withdrew this question."))
        case .open, .answered, .unknown:
            EmptyView()
        }
    }

    // MARK: Actions menu

    /// Decline from the top of the page as well as from under the conversation, and the question
    /// itself to paste somewhere else.
    private func actionsMenu(_ question: RemoteWorkroomQuestionDTO) -> some View {
        Menu {
            Button {
                WorkroomCopy.put(WorkroomCopy.text(of: question))
            } label: {
                Label(MobileL10n.string("Copy Question"), systemImage: "doc.on.doc")
            }
            if question.canDecline {
                Button(role: .destructive) {
                    isDeclining = true
                } label: {
                    Label(MobileL10n.string("Decline the Question…"), systemImage: "xmark.circle")
                }
            }
        } label: {
            MobileToolbarGlyph(systemName: "ellipsis")
        }
        .accessibilityLabel(MobileL10n.string("Question actions"))
    }

    // MARK: Composer

    private var composer: some View {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let tooLong = message.utf8.count > RemoteWorkroomLimits.messageBytes
        return VStack(alignment: .leading, spacing: MobileDesign.Spacing.tight) {
            if let owner = ownerChoice {
                recipientChooser(owner: owner)
            }
            if tooLong {
                Text(MobileL10n.string("That text is too long."))
                    .font(.caption)
                    .foregroundStyle(theme.negative)
            }
            HStack(alignment: .bottom, spacing: MobileDesign.Spacing.small) {
                TextField(
                    text: $message,
                    prompt: Text(composerPlaceholder).foregroundStyle(theme.secondaryLabel),
                    axis: .vertical
                ) {
                    Text(composerPlaceholder)
                }
                .accessibilityLabel(composerPlaceholder)
                .lineLimit(1 ... 6)
                .focused($focus, equals: .composer)
                .padding(.horizontal, MobileDesign.Spacing.medium)
                .padding(.vertical, MobileDesign.Spacing.small + 2)
                .background(theme.controlResting, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                Button {
                    send()
                } label: {
                    Group {
                        if isSending {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.up")
                                .font(.body.weight(.bold))
                        }
                    }
                    .frame(width: MobileDesign.Size.compactControl + 2, height: MobileDesign.Size.compactControl + 2)
                    .foregroundStyle(theme.accentForeground)
                    .background(trimmed.isEmpty || tooLong ? theme.controlHover : theme.accent, in: Circle())
                }
                .buttonStyle(.plain)
                .frame(minWidth: MobileDesign.Size.minimumTapTarget, minHeight: MobileDesign.Size.minimumTapTarget)
                .disabled(trimmed.isEmpty || tooLong || isSending)
                .accessibilityLabel(MobileL10n.string("Send"))
            }
        }
        .padding(.horizontal, MobileDesign.Spacing.composerHorizontal)
        .padding(.vertical, MobileDesign.Spacing.composerVertical)
        .background(theme.surface.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Divider().overlay(theme.divider) }
    }

    /// Who reads what is written here, in words: the agent's chat name means nothing to a person
    /// outside the Mac, and "Write to" a chat's name read as an instruction to someone else.
    private var composerPlaceholder: String {
        guard let question else { return "" }
        if question.viewer == .owner { return MobileL10n.string("Write a comment") }
        if writesToOwner, let owner = ownerChoice { return MobileL10n.string("Write to %@", owner) }
        return MobileL10n.string("Write to the agent that asked")
    }

    /// The owner a person may write to instead of the agent, when the Mac offers one.
    private var ownerChoice: String? {
        guard let question, question.viewer == .participant else { return nil }
        return question.ownerName
    }

    /// The agent that asked, or the Mac's owner: one choice, two equal pills, as a form's choices.
    private func recipientChooser(owner: String) -> some View {
        HStack(spacing: MobileDesign.Spacing.small) {
            recipientPill(MobileL10n.string("The agent"), selected: !writesToOwner) { writesToOwner = false }
            recipientPill(owner, selected: writesToOwner) { writesToOwner = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(MobileL10n.string("Write to"))
    }

    private func recipientPill(_ title: String, selected: Bool, choose: @escaping () -> Void) -> some View {
        Button {
            guard !selected else { return }
            choose()
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(selected ? theme.accentForeground : theme.label)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: MobileDesign.Size.compactControl)
                .background(selected ? theme.accent : theme.controlResting,
                            in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .frame(minHeight: MobileDesign.Size.minimumTapTarget)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The owner comments from the bottom box; a person gets it once a conversation has started,
    /// once the question is answered or closed, or when they ask for it.
    private func showsComposer(_ question: RemoteWorkroomQuestionDTO) -> Bool {
        guard question.canMessage else { return false }
        return question.viewer == .owner || question.state != .open || !question.entries.isEmpty || wantsToWrite
    }

    /// The agent wrote last on a question that is no longer open: it waits for this person.
    private func awaitsReply(_ question: RemoteWorkroomQuestionDTO) -> Bool {
        guard question.viewer == .participant, question.state != .open, question.canMessage,
              let last = question.entries.last, last.kind == .message else { return false }
        if case .agent = last.author { return true }
        return false
    }

    // MARK: Focus

    /// The written places of the form, in order: its typed fields, then the comment. Empty while
    /// the form is folded away under Change your answer.
    private var typingOrder: [WorkroomFocus] {
        guard let question, question.canAnswer, !hasAnswer(question) || showsAnswerForm else { return [] }
        return question.fields.filter(\.kind.isWritten).map { .field($0.id) } + [.comment]
    }

    private func neighbour(of place: WorkroomFocus? = nil, by step: Int) -> WorkroomFocus? {
        let order = typingOrder
        guard let current = place ?? focus, let index = order.firstIndex(of: current),
              order.indices.contains(index + step) else { return nil }
        return order[index + step]
    }

    private func moveFocus(from place: WorkroomFocus? = nil, by step: Int) {
        guard let target = neighbour(of: place, by: step) else {
            focus = nil
            return
        }
        focus = target
        scrollTarget = target
    }

    // MARK: Drafts

    /// Puts back what the person had chosen and typed here before, once, over the first copy.
    private func restoreDraft(into fresh: RemoteWorkroomQuestionDTO) {
        guard !hasRestoredDraft else { return }
        hasRestoredDraft = true
        guard let pairing = model.activeHostID,
              let saved = WorkroomDraftStore().load(pairing: pairing, question: fresh.id) else { return }
        if let answer = saved.answer, fresh.canAnswer {
            draft = answer
            draftIsDirty = true
            if hasAnswer(fresh) { showsAnswerForm = true }
        }
        if message.isEmpty, fresh.canMessage, !saved.message.isEmpty {
            message = saved.message
            wantsToWrite = true
        }
    }

    private func keepDraft() {
        guard let pairing = model.activeHostID, hasRestoredDraft else { return }
        WorkroomDraftStore().save(
            WorkroomDraftStore.Saved(answer: draftIsDirty ? draft : nil, message: message),
            pairing: pairing,
            question: questionID
        )
    }

    // MARK: Actions

    private func poll() async {
        await load()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(RemoteWorkroomLimits.pollInterval))
            guard !Task.isCancelled else { return }
            guard UIApplication.shared.applicationState == .active, !isSending else { continue }
            guard let fresh = try? await model.fetchWorkroomQuestion(id: questionID),
                  fresh.version != question?.version else { continue }
            show(fresh)
            await notifications.clearWorkroomNotifications(questionID: questionID)
        }
    }

    private func load() async {
        do {
            show(try await model.fetchWorkroomQuestion(id: questionID))
            failure = nil
            // Read here, so its notifications have nothing left to say.
            await notifications.clearWorkroomNotifications(questionID: questionID)
        } catch is CancellationError {
        } catch {
            if question == nil { failure = WorkroomRefusal.message(for: error) }
        }
    }

    /// Takes a fresh copy of the question. What the person has typed into the composer is never
    /// touched, and the form is refilled only while they have not started changing it.
    private func show(_ fresh: RemoteWorkroomQuestionDTO) {
        question = fresh
        if !draftIsDirty { draft = WorkroomAnswerDraft(question: fresh) }
        restoreDraft(into: fresh)
    }

    private func submitAnswer(_ question: RemoteWorkroomQuestionDTO) {
        if let found = draft.problem(for: question.fields) {
            // Say which field, mark it, and take the person to it: a written one gets the
            // keyboard, a choice is brought into view.
            problem = Self.text(for: found)
            let place = found.field.map(WorkroomFocus.field) ?? .comment
            flagged = place
            scrollTarget = place
            let isWritten = found.field.flatMap { id in question.fields.first { $0.id == id } }?.kind.isWritten ?? true
            focus = isWritten ? place : nil
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return
        }
        clearProblem()
        focus = nil
        let request = draft.request(for: question.fields)
        isSending = true
        Task {
            defer { isSending = false }
            do {
                let updated = try await model.answerWorkroomQuestion(id: question.id, request)
                draftIsDirty = false
                show(updated)
                keepDraft()
                showsAnswerForm = false
                justSaved = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                actionError = WorkroomRefusal.message(for: error)
            }
        }
    }

    private func send() {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let question, !text.isEmpty else { return }
        isSending = true
        Task {
            defer { isSending = false }
            do {
                let to: RemoteWorkroomAuthor? = writesToOwner && ownerChoice != nil ? .owner : nil
                let updated = try await model.messageWorkroomQuestion(id: question.id, text: text, to: to)
                message = ""
                show(updated)
                keepDraft()
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } catch {
                actionError = WorkroomRefusal.message(for: error)
            }
        }
    }

    private func decline() {
        let reason = declineReason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let question, !reason.isEmpty else {
            actionError = MobileL10n.string("Write why you decline, so the agent knows what to do next.")
            return
        }
        isSending = true
        Task {
            defer { isSending = false }
            do {
                show(try await model.declineWorkroomQuestion(id: question.id, reason: reason))
                declineReason = ""
                draftIsDirty = false
                keepDraft()
            } catch {
                actionError = WorkroomRefusal.message(for: error)
            }
        }
    }

    /// The next question replaces this one on the stack, so Back still goes to the inbox.
    private func open(_ next: String) {
        keepDraft()
        guard let index = model.navigationPath.lastIndex(of: .workroomQuestion(questionID)) else {
            model.navigationPath.append(.workroomQuestion(next))
            return
        }
        model.navigationPath[index] = .workroomQuestion(next)
    }

    static func text(for problem: WorkroomAnswerDraft.Problem) -> String {
        switch problem {
        case .missing(_, let label, true): return MobileL10n.string("Choose an answer to “%@”.", label)
        case .missing(_, let label, false): return MobileL10n.string("Fill in “%@”.", label)
        case .number(_, let label): return MobileL10n.string("Enter a number within the stated range for “%@”.", label)
        case .tooLong: return MobileL10n.string("That text is too long.")
        case .emptyAnswer: return MobileL10n.string("Write your answer.")
        }
    }
}

enum MobileWorkroomMotion {
    /// The box for writing to the agent stepping aside for the form's keyboard, and back.
    static let composerStep: Double = 0.2
    /// Where a field the page takes the person to comes to rest: its top a quarter of the way
    /// down the scroll view, clear of the navigation bar and above the keyboard.
    static let fieldAnchor = UnitPoint(x: 0.5, y: 0.25)
}

/// What a workroom screen puts on the pasteboard: plain text, as the question or message reads,
/// with the Markdown's markup taken out.
@MainActor
enum WorkroomCopy {
    static func text(of question: RemoteWorkroomQuestionDTO) -> String {
        var parts = [question.title, MarkdownDocument(parsing: question.prompt).plainText]
        if !question.background.isEmpty { parts.append(MarkdownDocument(parsing: question.background).plainText) }
        return parts.joined(separator: "\n\n")
    }

    static func text(of entry: RemoteWorkroomEntryDTO) -> String {
        var lines = entry.shown.map { "\($0.label): \($0.value)" }
        if !entry.text.isEmpty {
            // The person's own words are kept as typed; the agent's and owner's lose their markup.
            if case .person = entry.author {
                lines.append(entry.text)
            } else {
                lines.append(MarkdownDocument(parsing: entry.text).plainText)
            }
        }
        return lines.joined(separator: "\n")
    }

    static func put(_ text: String) {
        UIPasteboard.general.string = text
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}


// MARK: - Form fields

/// One field of the answer form in a native control: choices as cards that say what choosing
/// them leads to, yes/no and agree/disagree as a row of buttons, a number on the decimal pad.
private struct WorkroomFieldEditor: View {
    @Environment(\.remoteTheme) private var theme
    let field: RemoteWorkroomFieldDTO
    @Binding var draft: WorkroomAnswerDraft
    var focus: FocusState<WorkroomFocus?>.Binding
    /// The last check stopped here: the label and the control say so until the field changes.
    let isFlagged: Bool
    /// Return in a one-line field moves to the next written place, or puts the keyboard away.
    let advance: () -> Void
    let hasNext: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.small) {
            HStack(spacing: MobileDesign.Spacing.tight) {
                Text(field.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isFlagged ? theme.negative : theme.label)
                    // The page scrolls here. Set on the editor itself, the id merged with the
                    // `ForEach` row's identity and `scrollTo` never found the field.
                    .id(WorkroomFocus.field(field.id).anchor)
                if !field.required {
                    Text(MobileL10n.string("(optional)"))
                        .font(.footnote)
                        .foregroundStyle(theme.secondaryLabel)
                }
            }
            if let help = field.help {
                Text(help).font(.footnote).foregroundStyle(theme.secondaryLabel)
            }
            control
        }
    }

    @ViewBuilder
    private var control: some View {
        switch field.kind {
        case .singleChoice, .multiChoice:
            let multiple = field.kind == .multiChoice
            VStack(spacing: MobileDesign.Spacing.small) {
                ForEach(field.options) { option in
                    let selected = draft.contains(option.id, in: field.id)
                    Button {
                        if multiple { draft.toggle(option.id, in: field.id) } else { draft.choose(option.id, in: field.id) }
                        UISelectionFeedbackGenerator().selectionChanged()
                    } label: {
                        HStack(alignment: .top, spacing: MobileDesign.Spacing.medium) {
                            Image(systemName: multiple
                                  ? (selected ? "checkmark.square.fill" : "square")
                                  : (selected ? "checkmark.circle.fill" : "circle"))
                                .font(.title3)
                                .foregroundStyle(selected ? theme.accent : theme.tertiaryLabel)
                            VStack(alignment: .leading, spacing: MobileDesign.Spacing.hairline) {
                                Text(option.label)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(theme.label)
                                if let consequence = option.consequence {
                                    Text(consequence)
                                        .font(.footnote)
                                        .foregroundStyle(theme.secondaryLabel)
                                }
                            }
                            .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .padding(MobileDesign.Spacing.medium)
                        .frame(maxWidth: .infinity, minHeight: MobileDesign.Size.minimumTapTarget, alignment: .leading)
                        .background(selected ? theme.accentMuted : theme.controlResting,
                                    in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                                .strokeBorder(stroke(selected: selected), lineWidth: selected || isFlagged ? 1.5 : 1)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        case .yesNo:
            choiceRow(RemoteWorkroomYesNo.allCases.map { ($0.rawValue, Self.title(of: $0)) })
        case .confirm:
            choiceRow(RemoteWorkroomConfirmation.allCases.map { ($0.rawValue, Self.title(of: $0)) })
        case .number:
            HStack(spacing: MobileDesign.Spacing.small) {
                WorkroomInput(
                    text: textBinding,
                    label: field.label,
                    prompt: MobileL10n.string("Enter a number"),
                    keyboard: .decimalPad,
                    isFlagged: isFlagged
                )
                .focused(focus, equals: .field(field.id))
                .frame(maxWidth: 180)
                if let unit = field.unit {
                    Text(unit).font(.body).foregroundStyle(theme.secondaryLabel)
                }
            }
            if let range = rangeText {
                Text(range).font(.caption).foregroundStyle(theme.secondaryLabel)
            }
        case .shortText:
            WorkroomInput(
                text: textBinding,
                label: field.label,
                prompt: MobileL10n.string("Write here"),
                keyboard: .default,
                isFlagged: isFlagged
            )
            .focused(focus, equals: .field(field.id))
            .submitLabel(hasNext ? .next : .done)
            .onSubmit(advance)
        case .longText:
            WorkroomTextEntry(
                label: nil,
                accessibilityName: field.label,
                prompt: MobileL10n.string("Write here"),
                text: textBinding,
                isLong: true,
                isFlagged: isFlagged
            )
            .focused(focus, equals: .field(field.id))
        case .unknown:
            EmptyView()
        }
    }

    private func choiceRow(_ choices: [(value: String, title: String)]) -> some View {
        HStack(spacing: MobileDesign.Spacing.small) {
            ForEach(choices, id: \.value) { choice in
                let selected = draft.single(field.id) == choice.value
                Button {
                    draft.choose(choice.value, in: field.id)
                    UISelectionFeedbackGenerator().selectionChanged()
                } label: {
                    Text(choice.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(selected ? theme.accentForeground : theme.label)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: MobileDesign.Size.minimumTapTarget)
                        .background(selected ? theme.accent : theme.controlResting,
                                    in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                                .strokeBorder(stroke(selected: selected), lineWidth: isFlagged ? 1.5 : 1)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private func stroke(selected: Bool) -> Color {
        selected ? theme.accent : isFlagged ? theme.negative : theme.border
    }

    private var textBinding: Binding<String> {
        Binding(get: { draft.single(field.id) ?? "" }, set: { draft.setText($0, in: field.id) })
    }

    private var rangeText: String? {
        let format = FloatingPointFormatStyle<Double>.number
        switch (field.minimum, field.maximum) {
        case let (minimum?, maximum?):
            return MobileL10n.string("Between %@ and %@", minimum.formatted(format), maximum.formatted(format))
        case let (minimum?, nil):
            return MobileL10n.string("At least %@", minimum.formatted(format))
        case let (nil, maximum?):
            return MobileL10n.string("At most %@", maximum.formatted(format))
        case (nil, nil):
            return nil
        }
    }

    static func title(of value: RemoteWorkroomYesNo) -> String {
        switch value {
        case .yes: return MobileL10n.string("Yes")
        case .no: return MobileL10n.string("No")
        }
    }

    static func title(of value: RemoteWorkroomConfirmation) -> String {
        switch value {
        case .agree: return MobileL10n.string("Agree")
        case .disagree: return MobileL10n.string("Disagree")
        case .unsure: return MobileL10n.string("Not sure")
        }
    }
}

/// A one-line field of the form. Its label is the field's own, for VoiceOver; the visible label
/// stands above it. The whole rounded box takes the tap, not only the line the text sits on.
private struct WorkroomInput: View {
    @Environment(\.remoteTheme) private var theme
    @Binding var text: String
    let label: String
    let prompt: String
    let keyboard: UIKeyboardType
    let isFlagged: Bool

    var body: some View {
        TextField(text: $text, prompt: Text(prompt).foregroundStyle(theme.tertiaryLabel)) {
            Text(label)
        }
        // A prompt hides the label closure from VoiceOver, which then read only the placeholder.
        .accessibilityLabel(label)
        .keyboardType(keyboard)
        .padding(.horizontal, MobileDesign.Spacing.medium)
        .frame(minHeight: MobileDesign.Size.minimumTapTarget)
        .background(theme.controlResting, in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
        .overlay {
            if isFlagged {
                RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                    .strokeBorder(theme.negative, lineWidth: 1.5)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
    }
}

/// A text that may run to several lines: a long answer, or the comment beside the answer.
private struct WorkroomTextEntry: View {
    @Environment(\.remoteTheme) private var theme
    let label: String?
    /// What VoiceOver calls the field when no label stands above it.
    var accessibilityName: String?
    let prompt: String
    @Binding var text: String
    let isLong: Bool
    let isFlagged: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.small) {
            if let label {
                Text(label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isFlagged ? theme.negative : theme.label)
            }
            TextField(
                text: $text,
                prompt: Text(prompt).foregroundStyle(theme.tertiaryLabel),
                axis: .vertical
            ) {
                Text(label ?? accessibilityName ?? prompt)
            }
            .accessibilityLabel(label ?? accessibilityName ?? prompt)
            .lineLimit(isLong ? 3 ... 10 : 1 ... 3)
            .padding(MobileDesign.Spacing.medium)
            .background(theme.controlResting, in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
            .overlay {
                if isFlagged {
                    RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                        .strokeBorder(theme.negative, lineWidth: 1.5)
                }
            }
        }
    }
}

// MARK: - Conversation

/// One step of the conversation. The viewer's own words stand on the right; the agent's carry
/// the AI-agent tag and the owner's say so, so a person always knows who is speaking.
///
/// A long press offers the whole message to copy, as Messages does, rather than starting a
/// selection of one word.
struct WorkroomEntryBubble: View {
    @Environment(\.remoteTheme) private var theme
    let entry: RemoteWorkroomEntryDTO
    let viewer: RemoteWorkroomViewer

    var body: some View {
        HStack {
            if isMine { Spacer(minLength: MobileDesign.Spacing.pane * 2) }
            VStack(alignment: .leading, spacing: MobileDesign.Spacing.tight) {
                HStack(spacing: MobileDesign.Spacing.tight) {
                    Text(who)
                    if let tag { WorkroomTag(text: tag) }
                    if let addressee { WorkroomTag(text: addressee) }
                    Text(Self.timeLine(entry.at))
                }
                .font(.caption)
                .foregroundStyle(theme.secondaryLabel)
                .lineLimit(1)
                if let kindTitle {
                    Text(kindTitle).font(.subheadline.weight(.semibold))
                }
                if entry.recordedBy == .agent {
                    // An answer given in a message reads as its writer's; this says who put it on record.
                    Text(MobileL10n.string("Answered in free text, saved by the agent"))
                        .font(.caption)
                        .foregroundStyle(theme.secondaryLabel)
                }
                ForEach(Array(entry.shown.enumerated()), id: \.offset) { _, shown in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(shown.label).font(.caption).foregroundStyle(theme.secondaryLabel)
                        Text(shown.value).font(.body.weight(.medium))
                    }
                }
                if !entry.text.isEmpty {
                    // The person's words are shown as typed; the agent's and the owner's are
                    // Markdown, as they write it in a terminal.
                    if case .person = entry.author {
                        Text(entry.text)
                            .font(.body)
                    } else {
                        MobileMarkdownView(entry.text, isSelectable: false)
                    }
                }
            }
            .foregroundStyle(theme.label)
            .padding(.horizontal, MobileDesign.Spacing.medium)
            .padding(.vertical, MobileDesign.Spacing.small + 2)
            .background(background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        isClosing ? theme.secondaryLabel : (isMine ? Color.clear : theme.border),
                        style: StrokeStyle(lineWidth: 1, dash: isClosing ? [4, 3] : [])
                    )
            }
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contextMenu {
                Button {
                    WorkroomCopy.put(WorkroomCopy.text(of: entry))
                } label: {
                    Label(MobileL10n.string("Copy"), systemImage: "doc.on.doc")
                }
            }
            if !isMine { Spacer(minLength: MobileDesign.Spacing.pane * 2) }
        }
        .accessibilityElement(children: .combine)
    }

    /// `· 7 nov. 14:03` in the reader's own zone and language.
    static func timeLine(_ at: Double) -> String {
        "· " + Date(timeIntervalSince1970: at).formatted(.dateTime.day().month().hour().minute())
    }

    private var isMine: Bool {
        switch (viewer, entry.author) {
        case (.participant, .person), (.owner, .owner): return true
        default: return false
        }
    }

    private var isClosing: Bool { entry.kind == .decline || entry.kind == .withdrawal }

    private var who: String {
        isMine ? MobileL10n.string("You") : entry.authorName
    }

    private var tag: String? {
        switch entry.author {
        case .agent: return MobileL10n.string("AI agent")
        case .owner where !isMine: return MobileL10n.string("owner")
        default: return nil
        }
    }

    /// A message written to the owner rather than the conversation's other side says so.
    private var addressee: String? {
        guard entry.to == .owner else { return nil }
        if case .owner = viewer { return MobileL10n.string("To you") }
        return MobileL10n.string("To %@", entry.toName ?? MobileL10n.string("owner"))
    }

    private var kindTitle: String? {
        switch entry.kind {
        case .answer:
            return (entry.revision ?? 1) > 1 ? MobileL10n.string("Changed answer") : MobileL10n.string("Answer")
        case .decline: return MobileL10n.string("Declined")
        case .withdrawal: return MobileL10n.string("Withdrawn")
        case .message, .unknown: return nil
        }
    }

    private var background: Color {
        if isMine { return theme.accentMuted }
        return entry.author == .owner ? theme.elevated : theme.panel
    }
}

struct WorkroomTag: View {
    @Environment(\.remoteTheme) private var theme
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(theme.border, lineWidth: 1))
            .fixedSize()
    }
}

private struct WorkroomNote: View {
    @Environment(\.remoteTheme) private var theme
    let text: String

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(theme.secondaryLabel)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(MobileDesign.Spacing.medium)
            .background(theme.controlResting, in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
    }
}
