import AppKit
import ThreadingRemoteKit

// MARK: - Presentation

/// What the Workroom pane shows for one chat, already in words.
///
/// Built by `WorkroomPaneFeed` from bounded reads, so the pane never sizes itself from the store:
/// the people, rooms and questions arrive capped, and an equal value is not drawn again.
struct WorkroomPanePresentation: Equatable {
    enum Notice: Equatable {
        /// The first read has not come back. Nothing is drawn: it takes a frame or two, and a
        /// placeholder that flashes and goes says less than an empty pane.
        case loading
        /// Settings ▸ Workrooms is off.
        case off
        /// The chat runs on another Mac, whose store holds its rooms.
        case elsewhere
        case failure(String)
    }

    /// A state in one or two words, set as a status badge.
    struct Badge: Equatable {
        let text: String
        let tone: ThemedStatusBadge.Tone
    }

    /// One labelled reading, as a fact sheet sets it.
    struct Fact: Equatable {
        let label: String
        let value: String
        var detail: String?
        /// A reading the owner should not skim past: notifications that will not reach them.
        var caution = false

        var sheetFact: FactSheetView.Fact {
            FactSheetView.Fact(label: label, value: value, detail: detail, tone: caution ? .caution : .normal)
        }
    }

    /// Someone this chat's questions go to: whether they are in the app, how they would hear,
    /// what they were last told, and the one thing the owner can do for them now.
    struct Person: Equatable {
        enum Action: Equatable {
            case invite
            case showInvitation
            /// Reminds them of what waits; off while a reminder sent within the hour stands.
            case remind(enabled: Bool)
        }

        let id: String
        let name: String
        let badge: Badge
        let facts: [Fact]
        /// What the facts do not say: that nothing was opened since they were asked, or what
        /// joining takes.
        let hint: String?
        let action: Action?
    }

    /// One room this chat works in: whether it is reachable, who it is open to, how far its
    /// questions from this chat have come, the questions themselves, and closing it.
    struct Room: Equatable {
        /// The question closing asks first, with what it does.
        struct Closing: Equatable {
            let title: String
            let message: String
        }

        let id: String
        let title: String
        let badge: Badge
        let facts: [Fact]
        let questions: [Question]
        /// Said in place of the questions when this chat asked nothing here, or under them
        /// when only the newest are shown.
        let note: String?
        let closing: Closing?
    }

    struct Question: Equatable {
        let id: String
        let title: String
        /// Nil while it waits for an answer, which is where every question starts: the room's
        /// facts already say how many wait.
        let badge: Badge?
        /// When its person first opened it, or whom it went to.
        let detail: String?
    }

    struct Detail: Equatable {
        let id: String
        let title: String
        let badge: Badge
        let facts: [Fact]
        let prompt: String
        let entries: [Entry]
        /// Who reads a comment, for the line under the composer; nil when the question no longer
        /// takes one.
        let commentReaders: String?
        var failure: String?
    }

    /// One step of a question's conversation: who, when, what they chose, what they wrote.
    struct Entry: Equatable {
        let id: String
        let heading: String
        let time: String
        let lines: [String]
        let text: String
        /// The agent's and the owner's words are Markdown; the person's are shown as typed.
        var isMarkdown = false
    }

    var chatTitle = ""
    /// The chat's mark, once it has asked anyone: what the people it asks see beside its name.
    var chatMark: RemoteWorkroomChatMarkDTO?
    /// How marks are drawn on this Mac.
    var markStyle: WorkroomChatMarkStyle = .default
    var notice: Notice?
    var people: [Person] = []
    var rooms: [Room] = []
    /// Questions this chat asked in rooms the pane does not show.
    var otherQuestions: [Question] = []
    var detail: Detail?
}

/// What the owner asked the pane for. The feed performs it; the pane only reports it, once the
/// owner confirmed what needs confirming.
enum WorkroomPaneAction: Equatable {
    case openQuestion(String)
    case showQuestions
    case closeRoom(String)
    case inviteToApp(person: String)
    case remind(person: String)
    case comment(question: String, text: String)
    case openSettings
}

// MARK: - Workroom Pane

/// One chat's Linked Workrooms, beside the chat: who answers its questions and whether they can
/// be reached, each room it works in with its own questions, and one question's conversation
/// with a place for the owner to comment.
///
/// Settings ▸ Workrooms answers what this Mac publishes and to whom. Nothing answered what *this*
/// chat is waiting for, from whom, and whether that person can even see the question — which is
/// the thing the owner wants while working in the chat. The pane is built from the settings kit's
/// pieces so it says it in the app's one vocabulary: a state is a status badge, a reading is a
/// fact, an action is a button with a surface, and closing a room — which withdraws what waits
/// in it — is a destructive action row that asks first.
///
/// A presentation in, actions out: the pane reads nothing. A rebuild is bounded by the capped
/// presentation and happens only when the value changed, so a refresh that found nothing new
/// keeps the scroll position, the hover and a comment half written.
@MainActor
final class WorkroomPaneViewController: NSViewController {

    // MARK: - Properties

    var onAction: ((WorkroomPaneAction) -> Void)?

    /// Asked to read again: the pane came on screen, so what it shows may be old.
    var onRefresh: (() -> Void)?

    /// Draws agent-written Markdown — the question and the agent's messages — the way the chat
    /// draws a reply. Supplied by the owner, so this component does not depend on the chat's
    /// renderer; without it the text is shown as written.
    var makeMarkdownView: ((String) -> NSView)?

    /// Asks before a room is closed; a test answers for the owner.
    var confirm: (ConfirmationRequest) -> Bool = { ConfirmationAlert.ask($0) }

    private(set) var presentation = WorkroomPanePresentation(notice: .loading)
    private var hasRendered = false
    private var buttonActions: [ObjectIdentifier: WorkroomPaneAction] = [:]
    private var closings: [ObjectIdentifier: (room: String, closing: WorkroomPanePresentation.Room.Closing)] = [:]

    private lazy var titleLabel: NSTextField = {
        let label = NSTextField(labelWithString: L10n.string("Workroom"))
        label.applyFont(.emphasizedBody)
        label.textColor = Design.Text.label
        label.lineBreakMode = .byTruncatingTail
        return label
    }()

    private lazy var subtitleLabel: NSTextField = {
        let label = NSTextField(labelWithString: "")
        label.applyFont(.caption)
        label.textColor = Design.Text.tertiary
        label.lineBreakMode = .byTruncatingTail
        return label
    }()

    /// The chat's mark beside its name, as the people it asks see it on their phones.
    private lazy var markView: NSImageView = {
        let image = NSImageView()
        image.imageScaling = .scaleProportionallyUpOrDown
        image.setAccessibilityIdentifier(WorkroomPaneIdentifiers.mark)
        return image
    }()

    /// The title stands on the inset alone, or beside the mark once the chat has one.
    private var titleBesideMark: NSLayoutConstraint?
    private var titleAlone: NSLayoutConstraint?

    private lazy var settingsButton: ThemedButton = {
        let button = ThemedButton(title: L10n.string("Settings…"), target: self, action: #selector(buttonPressed(_:)))
        button.emphasis = .secondary
        button.toolTip = L10n.string("People, links and the public address, in Settings ▸ Workrooms")
        button.setAccessibilityIdentifier(WorkroomPaneIdentifiers.settings)
        return button
    }()

    private let list = PanelListView(rowSpacing: Design.Spacing.small)

    /// One composer for the pane's life, so a refresh that rebuilds the conversation keeps what is
    /// being written. Cleared only when the feed says the comment was stored.
    private lazy var composer: PromptView = {
        let prompt = PromptView()
        prompt.placeholder = L10n.string("Write a comment")
        prompt.textAccessibilityLabel = L10n.string("Comment")
        prompt.minimumHeight = WorkroomPaneDefaults.composerHeight
        prompt.setAccessibilityIdentifier(WorkroomPaneIdentifiers.composer)
        prompt.translatesAutoresizingMaskIntoConstraints = false
        prompt.onSubmit = { [weak self] text in self?.submitComment(text) }
        return prompt
    }()

    private var composerQuestionID: String?

    // MARK: - Lifecycle

    override func loadView() {
        view = NSView()
        view.setAccessibilityIdentifier(WorkroomPaneIdentifiers.pane)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        [markView, titleLabel, subtitleLabel, settingsButton].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }
        list.setAccessibilityIdentifier(WorkroomPaneIdentifiers.list)
        view.addSubview(list)
        setupConstraints()
        render()
    }

    // MARK: - Public Methods

    /// Shows a new reading. The same reading again changes nothing on screen.
    func apply(_ presentation: WorkroomPanePresentation) {
        guard presentation != self.presentation || !hasRendered else { return }
        let page = self.presentation.detail?.id
        self.presentation = presentation
        render()
        if page != presentation.detail?.id { list.scrollToTop() }
    }

    /// The pane is on screen; its owner reads again.
    func refresh() {
        onRefresh?()
    }

    /// The feed stored the comment: the composer empties and takes the next one.
    func commentDidSend() {
        composer.stringValue = ""
        composer.isSubmissionEnabled = true
    }

    /// The feed could not store the comment; what was written stays to be sent again.
    func commentDidFail() {
        composer.isSubmissionEnabled = true
    }

    /// The arranged rows, for tests that assert what a reading produced.
    var rows: [NSView] { list.rows }

    // MARK: - Rendering

    private func render() {
        guard isViewLoaded else { return }
        hasRendered = true
        subtitleLabel.stringValue = presentation.chatTitle
        if let mark = presentation.chatMark {
            markView.image = WorkroomChatMarkImage.image(for: mark, name: presentation.chatTitle,
                                                        style: presentation.markStyle,
                                                        side: WorkroomPaneDefaults.markSide)
            markView.setAccessibilityLabel(L10n.format("Mark of %@", presentation.chatTitle))
        }
        markView.isHidden = presentation.chatMark == nil
        titleAlone?.isActive = presentation.chatMark == nil
        titleBesideMark?.isActive = presentation.chatMark != nil
        let composing = composer.window?.firstResponder.map { responder in
            (responder as? NSView)?.isDescendant(of: composer) ?? false
        } ?? false
        list.clear()
        buttonActions = [ObjectIdentifier(settingsButton): .openSettings]
        closings = [:]
        if let notice = presentation.notice {
            addNotice(notice)
        } else if let detail = presentation.detail {
            addDetail(detail)
            if composing, composer.superview != nil { composer.focusAtEnd() }
        } else {
            addOverview()
        }
    }

    private func addNotice(_ notice: WorkroomPanePresentation.Notice) {
        switch notice {
        case .loading:
            return
        case .off:
            list.addNote(L10n.string(
                "Workrooms is off, so this chat cannot ask people outside this Mac. Turn it on in Settings ▸ Workrooms."
            ))
        case .elsewhere:
            list.addNote(L10n.string("This chat runs on another Mac. Its workrooms are on that Mac."))
        case .failure(let message):
            list.addSection(L10n.string("Workrooms cannot be read"))
            list.addNote(message)
        }
    }

    private func addOverview() {
        if presentation.rooms.isEmpty, presentation.otherQuestions.isEmpty {
            list.addNote(L10n.string(
                "This chat has no workroom yet. Ask the agent to create one, for example “Make a workroom and ask our accountant how VAT is rounded.” Nobody outside this Mac sees anything until you approve opening it."
            ))
            return
        }
        if !presentation.people.isEmpty {
            list.addSection(L10n.string("Who answers"))
            list.addRow(SettingsCard(rows: presentation.people.map(personRow)))
        }
        if !presentation.rooms.isEmpty {
            list.addSection(L10n.string("Rooms"))
            for room in presentation.rooms { list.addRow(roomCard(room)) }
        }
        if !presentation.otherQuestions.isEmpty {
            list.addSection(L10n.string("Other questions from this chat"))
            list.addRow(SettingsCard(rows: [questionList(presentation.otherQuestions)]))
        }
    }

    private func addDetail(_ detail: WorkroomPanePresentation.Detail) {
        let back = ThemedButton(symbol: WorkroomPaneSymbols.back, accessibility: L10n.string("All Questions"),
                                target: self, action: #selector(buttonPressed(_:)))
        back.title = L10n.string("All Questions")
        back.emphasis = .tertiary
        back.setAccessibilityIdentifier(WorkroomPaneIdentifiers.back)
        buttonActions[ObjectIdentifier(back)] = .showQuestions
        list.addRow(leading(back))

        let title = wrapping(detail.title, role: .heading, color: Design.Text.label)
        title.isSelectable = true
        list.addRow(headline(title, badge: detail.badge, wraps: true))
        if !detail.facts.isEmpty { list.addRow(FactSheetView(facts: detail.facts.map(\.sheetFact))) }
        if !detail.prompt.isEmpty {
            list.addRow(markdown(detail.prompt) ?? selectableWrapping(detail.prompt, color: Design.Text.secondary))
        }

        list.addSection(L10n.string("Conversation"))
        if detail.entries.isEmpty { list.addNote(L10n.string("No answer yet.")) }
        for entry in detail.entries {
            list.addRow(entryHeading(entry))
            for line in entry.lines {
                let shown = wrapping(line, role: .subheading, color: Design.Text.label)
                shown.isSelectable = true
                list.addRow(shown)
            }
            if !entry.text.isEmpty {
                let drawn = entry.isMarkdown ? markdown(entry.text) : nil
                list.addRow(drawn ?? selectableWrapping(entry.text, color: Design.Text.label))
            }
        }

        guard let readers = detail.commentReaders else { return }
        list.addSection(L10n.string("Comment"))
        if composerQuestionID != detail.id {
            composerQuestionID = detail.id
            composer.stringValue = ""
            composer.isSubmissionEnabled = true
        }
        list.addRow(composer)
        list.addFootnote(detail.failure ?? readers)
    }

    // MARK: - Cards

    /// A person: their name and state, their readings, and what waits on the owner to do.
    private func personRow(_ person: WorkroomPanePresentation.Person) -> NSView {
        let name = NSTextField(labelWithString: person.name)
        name.applyFont(.emphasizedBody)
        name.textColor = Design.Text.label
        name.lineBreakMode = .byTruncatingTail
        var views: [NSView] = [headline(name, badge: person.badge)]
        if !person.facts.isEmpty { views.append(FactSheetView(facts: person.facts.map(\.sheetFact))) }
        if person.hint != nil || person.action != nil {
            views.append(footer(hint: person.hint, button: person.action.map { personButton($0, person: person) }))
        }
        let content = column(views)
        content.setAccessibilityIdentifier(WorkroomPaneIdentifiers.person)
        return SettingsUI.fullRow(content)
    }

    private func personButton(_ action: WorkroomPanePresentation.Person.Action,
                              person: WorkroomPanePresentation.Person) -> ThemedButton {
        let title: String
        let help: String
        var enabled = true
        let performed: WorkroomPaneAction
        switch action {
        case .invite:
            title = L10n.string("Invite to App…")
            help = L10n.format("Invite %@ to the Threading app", person.name)
            performed = .inviteToApp(person: person.id)
        case .showInvitation:
            title = L10n.string("Show Invitation…")
            help = L10n.format("Show the invitation for %@ again", person.name)
            performed = .inviteToApp(person: person.id)
        case .remind(let isEnabled):
            title = L10n.string("Remind")
            help = L10n.format("Send %@ a notification about what waits", person.name)
            enabled = isEnabled
            performed = .remind(person: person.id)
        }
        let button = ThemedButton(title: title, target: self, action: #selector(buttonPressed(_:)))
        button.emphasis = .secondary
        button.toolTip = help
        button.setAccessibilityHelp(help)
        button.isEnabled = enabled
        buttonActions[ObjectIdentifier(button)] = performed
        return button
    }

    /// A room: its title and state, its readings, its questions from this chat, and
    /// closing it at the foot.
    private func roomCard(_ room: WorkroomPanePresentation.Room) -> NSView {
        let title = wrapping(room.title, role: .emphasizedBody, color: Design.Text.label)
        var head: [NSView] = [headline(title, badge: room.badge, wraps: true)]
        if !room.facts.isEmpty { head.append(FactSheetView(facts: room.facts.map(\.sheetFact))) }
        var rows: [NSView] = [SettingsUI.fullRow(column(head))]
        if !room.questions.isEmpty {
            rows.append(questionList(room.questions, note: room.note))
        } else if let note = room.note {
            rows.append(SettingsUI.fullRow(wrapping(note, role: .subheading, color: Design.Text.tertiary)))
        }
        if let closing = room.closing {
            let close = ThemedButton(title: L10n.string("Close Room…"), target: self, action: #selector(closePressed(_:)))
            close.toolTip = L10n.format("Close “%@” to everyone", room.title)
            close.setAccessibilityHelp(close.toolTip)
            closings[ObjectIdentifier(close)] = (room.id, closing)
            rows.append(SettingsUI.actionRow(button: close, tone: .destructive))
        }
        let card = SettingsCard(rows: rows)
        card.setAccessibilityIdentifier(WorkroomPaneIdentifiers.room)
        return card
    }

    /// Questions as rows that open their conversation, each with its state when it has moved on
    /// from waiting.
    private func questionList(_ questions: [WorkroomPanePresentation.Question], note: String? = nil) -> NSView {
        var views: [NSView] = questions.map { question in
            let row = SearchResultRowView(title: question.title, path: question.detail, matching: "",
                                          leadingInset: Design.Spacing.small, inkSource: .chrome)
            row.onSelect = { [weak self] in self?.onAction?(.openQuestion(question.id)) }
            row.setAccessibilityIdentifier(WorkroomPaneIdentifiers.question)
            guard let badge = question.badge else { return row }
            row.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let line = NSStackView(views: [row, statusBadge(badge)])
            line.orientation = .horizontal
            line.alignment = .centerY
            line.distribution = .fill
            line.spacing = Design.Spacing.small
            return line
        }
        if let note { views.append(wrapping(note, role: .detail(), color: Design.Text.tertiary)) }
        let stack = column(views, spacing: 0)
        for view in views { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return SettingsUI.fullRow(stack)
    }

    // MARK: - Pieces

    /// A name or a title leading and its state trailing; the words give way to the badge. The
    /// badge has no baseline to share, so it is centred on a one-line name and stands at the
    /// top of a title that may wrap.
    private func headline(_ words: NSTextField, badge: WorkroomPanePresentation.Badge, wraps: Bool = false) -> NSView {
        words.setContentCompressionResistancePriority(Design.Priority.belowFittingSize, for: .horizontal)
        words.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let line = NSStackView(views: [words, statusBadge(badge)])
        line.orientation = .horizontal
        line.alignment = wraps ? .top : .centerY
        line.distribution = .fill
        line.spacing = Design.Spacing.small
        line.translatesAutoresizingMaskIntoConstraints = false
        return line
    }

    private func statusBadge(_ badge: WorkroomPanePresentation.Badge) -> ThemedStatusBadge {
        let view = ThemedStatusBadge(badge.text, tone: badge.tone)
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }

    /// A sentence leading and a button trailing, the sentence wrapping to leave the button whole.
    private func footer(hint: String?, button: ThemedButton?) -> NSView {
        var views: [NSView] = []
        if let hint {
            let label = wrapping(hint, role: .subheading, color: Design.Text.secondary)
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
            views.append(label)
        } else {
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            views.append(spacer)
        }
        if let button {
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            views.append(button)
        }
        let line = NSStackView(views: views)
        line.orientation = .horizontal
        line.alignment = .centerY
        line.distribution = .fill
        line.spacing = Design.Spacing.medium
        line.translatesAutoresizingMaskIntoConstraints = false
        return line
    }

    /// One conversation step's heading: who did what, and when, on one line.
    private func entryHeading(_ entry: WorkroomPanePresentation.Entry) -> NSView {
        let who = NSTextField(labelWithString: entry.heading)
        who.applyFont(.detail())
        who.textColor = Design.Text.secondary
        who.lineBreakMode = .byTruncatingTail
        who.setContentCompressionResistancePriority(Design.Priority.belowFittingSize, for: .horizontal)
        who.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let when = NSTextField(labelWithString: entry.time)
        when.applyFont(.detail())
        when.textColor = Design.Text.tertiary
        when.setContentHuggingPriority(.required, for: .horizontal)
        let line = NSStackView(views: [who, when])
        line.orientation = .horizontal
        line.alignment = .firstBaseline
        line.distribution = .fill
        line.spacing = Design.Spacing.small
        line.translatesAutoresizingMaskIntoConstraints = false
        return line
    }

    /// Views stacked at the card's full width, a small step apart.
    private func column(_ views: [NSView], spacing: CGFloat = Design.Spacing.small) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    private func markdown(_ text: String) -> NSView? {
        guard let view = makeMarkdownView?(text) else { return nil }
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }

    private func selectableWrapping(_ text: String, color: NSColor) -> NSTextField {
        let label = wrapping(text, role: .subheading, color: color)
        label.isSelectable = true
        return label
    }

    /// A control kept to its own width at the leading edge of a full-width list row.
    private func leading(_ control: NSView) -> NSView {
        let row = NSStackView(views: [control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    /// Wraps at the width it is given, and never sets that width: its fitting size is the list's.
    private func wrapping(_ text: String, role: Design.FontRole, color: NSColor) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.applyFont(role)
        label.textColor = color
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(Design.Priority.belowFittingSize, for: .horizontal)
        return label
    }

    private func setupConstraints() {
        let inset = Design.Spacing.inset
        titleAlone = titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset)
        titleBesideMark = titleLabel.leadingAnchor.constraint(equalTo: markView.trailingAnchor, constant: Design.Spacing.small)
        titleAlone?.isActive = true
        NSLayoutConstraint.activate([
            markView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset),
            markView.widthAnchor.constraint(equalToConstant: WorkroomPaneDefaults.markSide),
            markView.heightAnchor.constraint(equalToConstant: WorkroomPaneDefaults.markSide),
            markView.topAnchor.constraint(equalTo: titleLabel.topAnchor),
            // The toolbar insets the safe area; pinning to the view's own top slides the header
            // underneath it.
            titleLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Design.Spacing.small),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: settingsButton.leadingAnchor,
                                                 constant: -Design.Spacing.tight),
            settingsButton.centerYAnchor.constraint(equalTo: titleLabel.bottomAnchor),
            settingsButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -inset),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: Design.Spacing.hairline),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: settingsButton.leadingAnchor,
                                                    constant: -Design.Spacing.tight),
            list.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: Design.Spacing.small),
            list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    // MARK: - Actions

    @objc private func buttonPressed(_ sender: ThemedButton) {
        guard let action = buttonActions[ObjectIdentifier(sender)] else { return }
        onAction?(action)
    }

    /// Closing withdraws what waits in the room and tells the people in it, so it asks first.
    @objc private func closePressed(_ sender: ThemedButton) {
        guard let (room, closing) = closings[ObjectIdentifier(sender)] else { return }
        let request = ConfirmationRequest(prompt: .closeWorkroom, title: closing.title, message: closing.message,
                                          confirmTitle: L10n.string("Close Room"))
        guard confirm(request) else { return }
        onAction?(.closeRoom(room))
    }

    private func submitComment(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let question = presentation.detail?.id else { return }
        composer.isSubmissionEnabled = false
        onAction?(.comment(question: question, text: trimmed))
    }
}

// MARK: - Fixed-Size Host

extension WorkroomPaneViewController {
    /// The pane held at a fixed size, for a surface that lays out by constraints instead of
    /// handing it a split item: the component gallery's story. The caller keeps this controller.
    func fixedSizeHost(_ size: NSSize) -> NSView {
        let host = NSView()
        host.translatesAutoresizingMaskIntoConstraints = false
        view.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(view)
        NSLayoutConstraint.activate([
            host.widthAnchor.constraint(equalToConstant: size.width),
            host.heightAnchor.constraint(equalToConstant: size.height),
            view.topAnchor.constraint(equalTo: host.topAnchor),
            view.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: host.trailingAnchor)
        ])
        return host
    }
}

// MARK: - Defaults

enum WorkroomPaneDefaults {
    static let composerHeight: CGFloat = 56
    /// The chat's mark beside the header's two lines, as tall as they are together.
    static let markSide: CGFloat = 30
}

enum WorkroomPaneSymbols {
    /// The tab, the `+` menu and the command: a conversation with someone outside this Mac.
    static let tab = "bubble.left.and.bubble.right"
    static let back = "chevron.left"
}

enum WorkroomPaneIdentifiers {
    static let pane = "workroom.pane"
    static let list = "workroom.pane.list"
    static let settings = "workroom.pane.settings"
    static let mark = "workroom.pane.mark"
    static let person = "workroom.pane.person"
    static let room = "workroom.pane.room"
    static let question = "workroom.pane.question"
    static let back = "workroom.pane.back"
    static let composer = "workroom.pane.composer"
}
