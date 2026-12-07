import AppKit

/// One login in the fleet, as one line of a table: who it is, then one cell per window column.
///
/// The fleet is a table rather than a card per login because the question it exists for is asked
/// across logins: which has room, and when does each window start again. A card repeated each
/// window's name on its own line, so ten logins were twenty-four lines and the popover scrolled;
/// here the names are the columns' headings, stated once, and ten logins are ten lines.
///
/// A row prints only what departs from the ordinary. The provider is the mark and the name is the
/// name; the plan, the email and where the reading came from are the identity's tooltip. The
/// reading's age is printed once it is old enough to change how far the bars can be trusted, and
/// "Current" stands where another login offers the move to it.
///
/// A login that is out (spent on an account-wide window) recedes: its name takes the quietest
/// ink, so the logins that can take work are the ones that read first, and its row says when it
/// is back (see `AccountUsageFleetRow`).
///
/// Every position is the fleet's (`AccountUsageFleetColumns`), measured from the row's leading
/// edge and never from its width, which is what puts each column's bars under one heading
/// whatever the host's width or a scroller's share of it.
///
/// **A host that edits its logins gives the rows controls** (a project's default accounts: move
/// up, move down, remove, add). They stand at the row's end, in a last column the host reserves
/// in the shared columns (`columns.controls`), and they are quiet until relevant: shown while the
/// pointer is on the row or the keyboard is on one of them, and transparent otherwise. Never
/// hidden, so Tab and VoiceOver reach them on a row no pointer has visited, and revealing them
/// is an alpha change: nothing is built or laid out again under the pointer.
final class AccountUsageFleetRowView: NSView {
    private let item: AccountUsageFleetItem
    private let now: Date
    private let limits: [CustomLimit]
    private let columns: AccountUsageFleetColumns
    private let row: AccountUsageFleetRow?
    private let controls: [ThemedControl]
    private var controlsHovered = false
    private var focusedControls = Set<ObjectIdentifier>()
    var onHandoff: ((AgentAccount) -> Void)?

    /// The words the row prints after its cells, for a test to read.
    private(set) var noteTextForTesting = ""
    /// The words the row prints where its cells would be, for a test to read.
    private(set) var captionTextForTesting = ""
    private(set) var nameColorForTesting: NSColor = Design.Text.label
    /// Whether the row's controls are showing: the pointer is on the row or the keyboard is on
    /// one of them.
    private(set) var presentsControls = false

    /// `showsRule` draws the hairline over the row. The fleet leaves it off the first row, and
    /// off the rows either side of the current login's plate, whose edge already divides them.
    ///
    /// `controls` are the row's own actions, in reading order. The row places them, reveals them
    /// and takes their `onKeyboardFocusChange`; the host keeps their action and accessibility.
    init(
        item: AccountUsageFleetItem,
        now: Date,
        limits: [CustomLimit],
        columns: AccountUsageFleetColumns,
        showsRule: Bool = false,
        controls: [ThemedControl] = []
    ) {
        self.item = item
        self.now = now
        self.limits = limits
        self.columns = columns
        self.controls = controls
        row = item.row(at: now)
        super.init(frame: .zero)
        setupViews(showsRule: showsRule)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupViews(showsRule: Bool) {
        let fleet = Design.AccountUsageFleet.self
        if item.isCurrent {
            // The chat's own login, marked where its name puts it. A plate rather than a tint:
            // every colour in the row already means something about a window.
            applySurface(fill: Design.Surface.panel, radius: .control)
        }

        let identity = identityColumn()
        addSubview(identity)
        var constraints = [
            heightAnchor.constraint(equalToConstant: fleet.rowHeight),
            identity.leadingAnchor.constraint(equalTo: leadingAnchor, constant: fleet.rowInset),
            identity.widthAnchor.constraint(equalToConstant: columns.identity),
            identity.topAnchor.constraint(equalTo: topAnchor),
            identity.bottomAnchor.constraint(equalTo: bottomAnchor)
        ]

        let controlGroup = controls.isEmpty ? nil : controlColumn()
        if item.unavailableReason == nil, let row, !row.entries.isEmpty {
            constraints += placeCells(for: row)
            if let note = noteLabel(for: row) {
                addSubview(note)
                constraints += [
                    note.leadingAnchor.constraint(
                        equalTo: leadingAnchor,
                        constant: columns.noteOffset
                    ),
                    note.widthAnchor.constraint(equalToConstant: columns.note),
                    note.centerYAnchor.constraint(equalTo: centerYAnchor)
                ]
            }
        } else {
            // Words where the cells would be: why the host cannot use the login, nothing read
            // yet, a failure, or no window running.
            let text = item.unavailableReason ?? (row == nil
                ? item.reading.error?.message ?? L10n.string("Fetching usage…")
                : L10n.string("No active windows"))
            captionTextForTesting = text
            let words = caption(text)
            addSubview(words)
            constraints += [
                words.leadingAnchor.constraint(
                    equalTo: leadingAnchor,
                    constant: columns.cellOffset(0)
                ),
                words.centerYAnchor.constraint(equalTo: centerYAnchor)
            ]
            // The words stop short of the row's controls, which stand over them when shown.
            constraints.append(controlGroup.map {
                words.trailingAnchor.constraint(
                    lessThanOrEqualTo: $0.leadingAnchor,
                    constant: -Design.Spacing.small
                )
            } ?? words.trailingAnchor.constraint(
                lessThanOrEqualTo: trailingAnchor,
                constant: -fleet.rowInset
            ))
        }

        if let controlGroup {
            constraints += [
                // At the row's end rather than at an offset: a host's rows are all one width, so
                // they still end on one line, and while no login has a window yet (so no column
                // stands between the name and the controls) a row's words keep their room.
                controlGroup.trailingAnchor.constraint(
                    equalTo: trailingAnchor,
                    constant: -fleet.rowInset
                ),
                controlGroup.centerYAnchor.constraint(equalTo: centerYAnchor)
            ]
        }

        if showsRule {
            let rule = SeparatorView()
            addSubview(rule)
            constraints += [
                rule.topAnchor.constraint(equalTo: topAnchor),
                rule.leadingAnchor.constraint(equalTo: leadingAnchor, constant: fleet.rowInset),
                rule.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -fleet.rowInset)
            ]
        }
        NSLayoutConstraint.activate(constraints)

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(
            ["\(item.account.provider.displayName), \(item.listedName)", item.status(at: now)]
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
        )
    }

    /// The mark and the name, with the move-here button or "Current" at the column's far end.
    private func identityColumn() -> NSView {
        let fleet = Design.AccountUsageFleet.self
        let column = NSView()
        column.translatesAutoresizingMaskIntoConstraints = false
        // A login its host cannot use recedes as one out of usage does.
        let isOut = row?.isOut == true || item.unavailableReason != nil

        let icon = NSImageView(image: AccountBadge.mark(for: item.account, surface: .usage) ?? NSImage())
        icon.imageScaling = .scaleProportionallyDown
        icon.contentTintColor = Design.Text.secondary
        icon.alphaValue = isOut ? Design.Opacity.disabledControl : 1
        icon.translatesAutoresizingMaskIntoConstraints = false

        let name = NSTextField(labelWithString: item.visibleName)
        name.applyFont(.body)
        nameColorForTesting = isOut ? Design.Text.tertiary : Design.Text.label
        name.textColor = nameColorForTesting
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.translatesAutoresizingMaskIntoConstraints = false

        column.addSubview(icon)
        column.addSubview(name)
        var constraints = [
            icon.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            icon.widthAnchor.constraint(equalToConstant: fleet.accountIconSize),
            icon.heightAnchor.constraint(equalToConstant: fleet.accountIconSize),
            icon.centerYAnchor.constraint(equalTo: column.centerYAnchor),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Design.Spacing.small),
            name.centerYAnchor.constraint(equalTo: column.centerYAnchor)
        ]

        var trailing = column.trailingAnchor
        if let slot = trailingSlot() {
            column.addSubview(slot)
            constraints += [
                slot.trailingAnchor.constraint(equalTo: column.trailingAnchor),
                slot.centerYAnchor.constraint(equalTo: column.centerYAnchor)
            ]
            trailing = slot.leadingAnchor
        }
        constraints.append(name.trailingAnchor.constraint(
            lessThanOrEqualTo: trailing,
            constant: -AccountUsageFleetColumns.identitySlotGap(for: item)
        ))
        NSLayoutConstraint.activate(constraints)

        column.toolTip = details
        return column
    }

    /// What stands at the end of the identity column: "Current" for the chat's own login, the
    /// word a host marks a login with, the move for a login the chat can go to, and nothing
    /// otherwise. One slot, because a login is never two of them.
    private func trailingSlot() -> NSView? {
        if item.isCurrent {
            return slotWord(L10n.string("Current"), font: .detail(), ink: Design.Text.tertiary)
        }
        if let marker = item.marker {
            // A word rather than a badge: the plate would be the loudest thing in a row whose
            // colours all mean something about a window, and the word already says it all.
            return slotWord(
                marker.title,
                font: AccountUsageFleetColumns.markerFont,
                ink: Design.Status.positive
            )
        }
        return item.allowsHandoff ? handoffButton() : nil
    }

    private func slotWord(_ text: String, font: Design.FontRole, ink: NSColor) -> NSView {
        let label = NSTextField(labelWithString: text)
        label.applyFont(font)
        label.textColor = ink
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        // The row is already read out with it (`AccountUsageFleetItem.status`).
        label.setAccessibilityElement(false)
        return label
    }

    /// What the glance leaves out, for the moment someone wants it: whose account this is in
    /// full, and how far to trust the reading.
    private var details: String {
        var lines = [L10n.format("%@ — %@", item.account.provider.displayName, item.listedName)]
        let account = [item.account.presentation(in: .usage).email, item.reading.usage?.planLabel]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: UsageDefaults.segmentSeparator)
        if !account.isEmpty { lines.append(account) }
        if let usage = item.reading.usage {
            var freshness = [L10n.format("Updated %@", UsageFormat.age(of: usage.observedAt, at: now))]
            if let note = UsageFormat.sourceNote(usage.source) { freshness.append(note) }
            if case .stale = item.reading { freshness.append(L10n.string("stale")) }
            lines.append(freshness.joined(separator: UsageDefaults.segmentSeparator))
        }
        return lines.joined(separator: "\n")
    }

    private func handoffButton() -> ThemedIconButton {
        let button = ThemedIconButton(
            symbolName: AccountUsageFleetDefaults.handoffSymbol,
            accessibility: L10n.string("Move to Account"),
            target: .inline,
            inkSource: .chrome
        )
        button.toolTip = L10n.string("Move to Account")
        button.onPress = { [weak self] in
            guard let self else { return }
            self.onHandoff?(self.item.account)
        }
        button.setAccessibilityIdentifier("usage.handoff.\(item.account.id.rawValue)")
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    /// One cell under each heading the login has a window for. A column it has none for stays
    /// empty, which is the reading: no such window is running.
    private func placeCells(for row: AccountUsageFleetRow) -> [NSLayoutConstraint] {
        var constraints: [NSLayoutConstraint] = []
        for entry in row.entries {
            guard let index = columns.visibleWindowNames.firstIndex(of: entry.window.compactName)
            else { continue }
            let cell = UsageWindowGlanceCell(
                window: entry.window,
                reading: entry.cell,
                now: now,
                limits: limits,
                columns: columns
            )
            cell.translatesAutoresizingMaskIntoConstraints = false
            addSubview(cell)
            constraints += [
                cell.leadingAnchor.constraint(
                    equalTo: leadingAnchor,
                    constant: columns.cellOffset(index)
                ),
                cell.centerYAnchor.constraint(equalTo: centerYAnchor)
            ]
        }
        return constraints
    }

    /// What the row adds after its cells: the windows it had no column for, and the reading's
    /// age once that is worth saying.
    private func noteLabel(for row: AccountUsageFleetRow) -> NSView? {
        let text = AccountUsageFleetColumns.note(for: item, columns: columns, now: now)
        noteTextForTesting = text
        guard !text.isEmpty, columns.note > 0 else { return nil }
        let label = NSTextField(labelWithString: text)
        label.applyFont(.numericDetail())
        label.textColor = Design.Text.tertiary
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        // Both halves are in the row's own label and its cells' tooltips already.
        label.setAccessibilityElement(false)
        let hidden = row.entries
            .filter { !columns.visibleWindowNames.contains($0.window.compactName) }
            .map { UsageWindowRow.spoken(window: $0.window, expired: false, rule: nil) }
        label.toolTip = hidden.isEmpty ? nil : hidden.joined(separator: "\n")
        return label
    }

    /// A line of words where the cells would be, centred on the row like the readings it stands
    /// in for. The tooltip carries a message the row had to truncate.
    private func caption(_ text: String) -> NSView {
        let label = NSTextField(labelWithString: text)
        label.applyFont(.detail())
        label.textColor = Design.Text.tertiary
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.toolTip = text
        return label
    }

    // MARK: - Controls

    /// The row's controls in one group at the end of the control column, so a row with one
    /// control ends where a row with three does. A pass-through sensor under the whole row hears
    /// the pointer; each control reports the keyboard.
    private func controlColumn() -> NSView {
        let group = NSStackView(views: controls)
        group.orientation = .horizontal
        group.alignment = .centerY
        group.spacing = Design.AccountUsageFleet.controlSpacing
        group.translatesAutoresizingMaskIntoConstraints = false
        group.setHuggingPriority(.required, for: .horizontal)

        let sensor = HoverTrackingView()
        sensor.passesHitTestingThrough = true
        // The press of a control here rebuilds its host's rows, and the row that then stands
        // under the still pointer has to show its controls for the next press.
        sensor.rederivesHoverFromPointer = true
        sensor.translatesAutoresizingMaskIntoConstraints = false
        sensor.onHoverChange = { [weak self] hovering in
            guard let self, self.controlsHovered != hovering else { return }
            self.controlsHovered = hovering
            self.updateControlsPresentation(animated: true)
        }
        // Under everything else, so it is never what a click lands on.
        addSubview(sensor, positioned: .below, relativeTo: nil)
        NSLayoutConstraint.activate([
            sensor.topAnchor.constraint(equalTo: topAnchor),
            sensor.bottomAnchor.constraint(equalTo: bottomAnchor),
            sensor.leadingAnchor.constraint(equalTo: leadingAnchor),
            sensor.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        for control in controls {
            let identifier = ObjectIdentifier(control)
            control.onKeyboardFocusChange = { [weak self] focused in
                guard let self else { return }
                if focused {
                    self.focusedControls.insert(identifier)
                } else {
                    self.focusedControls.remove(identifier)
                }
                self.updateControlsPresentation(animated: false)
            }
        }
        addSubview(group)
        updateControlsPresentation(animated: false)
        return group
    }

    /// Shows the controls while the pointer is on the row or the keyboard is on one of them.
    /// The keyboard's arrival is not animated: a control taking focus has to be readable at once.
    private func updateControlsPresentation(animated: Bool) {
        let presented = controlsHovered || !focusedControls.isEmpty
        presentsControls = presented
        let alpha: CGFloat = presented ? 1 : 0
        guard animated, Design.Motion.quick > 0 else {
            controls.forEach { $0.alphaValue = alpha }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Design.Motion.quick
            controls.forEach { $0.animator().alphaValue = alpha }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window == nil, !controls.isEmpty else { return }
        // A row taken out of its window keeps no hover or focus; it may be put back.
        focusedControls.removeAll()
        controlsHovered = false
        updateControlsPresentation(animated: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        AppThemeRefresh.repaint(self)
    }
}

/// The line of window names over the fleet's columns.
///
/// It is laid out from the same `AccountUsageFleetColumns` as every row, so a heading stands over
/// its column by construction rather than by two layouts agreeing.
final class AccountUsageFleetHeaderView: NSView {
    private var columns = AccountUsageFleetColumns.empty
    private var labels: [NSTextField] = []
    private var leadingConstraints: [NSLayoutConstraint] = []
    private let rule = SeparatorView()

    /// How far the rows start from this view's leading edge: nothing, or the track of a
    /// scroller a theme draws on the leading side of the rows this view stands over.
    var contentOffset: CGFloat = 0 {
        didSet { if contentOffset != oldValue { positionHeadings() } }
    }

    var namesForTesting: [String] { labels.map(\.stringValue) }
    /// Where a heading's words stand: its alignment rectangle, which is what a constraint places
    /// and what the eye lines up with the bars below, rather than the frame a label pads it with.
    func headingRectForTesting(_ index: Int) -> NSRect {
        labels[index].alignmentRect(forFrame: labels[index].frame)
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(rule)
        let fleet = Design.AccountUsageFleet.self
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: fleet.headerHeight),
            rule.leadingAnchor.constraint(equalTo: leadingAnchor, constant: fleet.rowInset),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -fleet.rowInset),
            rule.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        // The headings name what each cell already reads out in full.
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Bounded by `Design.AccountUsageFleet.maximumWindowColumns`, so replacing the headings is
    /// a handful of views whatever the fleet's size. A fleet with no window to head hides the
    /// line with its rule.
    func show(_ columns: AccountUsageFleetColumns) {
        self.columns = columns
        isHidden = columns.visibleWindowNames.isEmpty
        labels.forEach { $0.removeFromSuperview() }
        labels = columns.visibleWindowNames.map { name in
            let label = NSTextField(labelWithString: name)
            label.applyFont(.detail(weight: .medium))
            label.textColor = Design.Text.tertiary
            label.lineBreakMode = .byTruncatingTail
            label.toolTip = name
            label.translatesAutoresizingMaskIntoConstraints = false
            label.setAccessibilityElement(false)
            addSubview(label)
            return label
        }
        leadingConstraints = labels.map { $0.leadingAnchor.constraint(equalTo: leadingAnchor) }
        NSLayoutConstraint.activate(leadingConstraints + labels.flatMap { label in
            [
                label.widthAnchor.constraint(lessThanOrEqualToConstant: columns.cell),
                label.centerYAnchor.constraint(equalTo: centerYAnchor)
            ]
        })
        positionHeadings()
    }

    private func positionHeadings() {
        for (index, constraint) in leadingConstraints.enumerated() {
            constraint.constant = contentOffset + columns.cellOffset(index)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        AppThemeRefresh.repaint(self)
    }
}

/// The parts of a fleet table that a host keeps whole rather than virtualizes, for a small,
/// fixed set of logins in groups of its own (a project's default accounts).
///
/// They are the table's geometry (one row's height, the rows' own inset, a viewport that scrolls
/// past the height the host allows), so they are stated here beside the row they stand among;
/// the host decides only what stands in which group.
@MainActor
enum AccountUsageFleetTableStructure {

    /// The table's lines in a viewport of their own, which scrolls once they are taller than the
    /// host lets it be. The host states the viewport's height; every line spans its width.
    static func scrollingLines() -> (viewport: ThemedScrollView, lines: NSStackView) {
        let lines = NSStackView()
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 0
        lines.translatesAutoresizingMaskIntoConstraints = false

        let clip = FlippedClipView()
        clip.drawsBackground = false
        let viewport = ThemedScrollView()
        viewport.contentView = clip
        viewport.documentView = lines
        viewport.hasVerticalScroller = true
        // Lines that fit show no track: under a scroller that owns layout space an idle one
        // would take its width out of every row for nothing.
        viewport.autohidesScrollers = true
        viewport.drawsBackground = false
        viewport.automaticallyAdjustsContentInsets = false
        viewport.verticalScrollHandoff = .never
        viewport.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            lines.topAnchor.constraint(equalTo: clip.topAnchor),
            lines.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            lines.widthAnchor.constraint(equalTo: clip.widthAnchor)
        ])
        return (viewport, lines)
    }

    /// Adds `line` at the end of the table, as wide as the table.
    static func append(_ line: NSView, to lines: NSStackView) {
        line.translatesAutoresizingMaskIntoConstraints = false
        lines.addArrangedSubview(line)
        line.widthAnchor.constraint(equalTo: lines.widthAnchor).isActive = true
    }

    /// The break between two groups of rows: their name in the settings caption face, its "?",
    /// and a rule to the table's end, so it reads as a break in one table rather than as the
    /// head of a second one. One row tall, its words at the rows' ink and its air above them,
    /// with the rows it names.
    static func divider(_ title: String, help: HelpTopic) -> NSView {
        let fleet = Design.AccountUsageFleet.self
        let caption = SettingsPageStructure.caption(title)
        caption.setContentHuggingPriority(.required, for: .horizontal)
        let helpButton = HelpPopoverButton(topic: help)
        let rule = SeparatorView()
        let line = NSStackView(views: [caption, helpButton, rule])
        line.orientation = .horizontal
        line.alignment = .centerY
        line.distribution = .fill
        // Measured from the "?"'s ink, as a settings caption's is (rule 9 of the theme boundary).
        let gap = max(0, Design.Spacing.small - helpButton.opticalHorizontalInset)
        line.setCustomSpacing(gap, after: caption)
        line.setCustomSpacing(gap, after: helpButton)
        line.translatesAutoresizingMaskIntoConstraints = false

        let divider = NSView()
        divider.addSubview(line)
        NSLayoutConstraint.activate([
            divider.heightAnchor.constraint(equalToConstant: fleet.rowHeight),
            line.leadingAnchor.constraint(equalTo: divider.leadingAnchor, constant: fleet.rowInset),
            line.trailingAnchor.constraint(
                equalTo: divider.trailingAnchor,
                constant: -fleet.rowInset
            ),
            line.bottomAnchor.constraint(
                equalTo: divider.bottomAnchor,
                constant: -Design.Spacing.tight
            )
        ])
        return divider
    }

    /// Words where a group's rows would stand while it has none: one row tall, at the rows' ink,
    /// cut short with the whole sentence in its tooltip rather than wrapped onto a second line.
    static func placeholder(_ text: String) -> NSView {
        let fleet = Design.AccountUsageFleet.self
        let words = NSTextField(labelWithString: text)
        words.applyFont(.subheading)
        words.textColor = Design.Text.secondary
        words.lineBreakMode = .byTruncatingTail
        words.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        words.toolTip = text
        words.translatesAutoresizingMaskIntoConstraints = false

        let line = NSView()
        line.addSubview(words)
        NSLayoutConstraint.activate([
            line.heightAnchor.constraint(equalToConstant: fleet.rowHeight),
            words.leadingAnchor.constraint(equalTo: line.leadingAnchor, constant: fleet.rowInset),
            words.trailingAnchor.constraint(
                lessThanOrEqualTo: line.trailingAnchor,
                constant: -fleet.rowInset
            ),
            words.centerYAnchor.constraint(equalTo: line.centerYAnchor)
        ])
        return line
    }
}

/// The fleet's shared columns: which windows head one, and how wide everything is.
///
/// A fleet is read across logins: the eye runs down a column of names, down a column of bars and
/// down the resets beside them. That only works if every row puts each column in the same place,
/// which no row can decide alone, so the fleet measures what it will actually print (the longest
/// name, the widest percentage, wait and reset moment) and hands every row the same positions.
///
/// **The columns are the fleet's windows, by the name each is glanced by** (`5h`, `7d`,
/// `7d Fable`): account-wide before model-scoped, shorter before longer. Two providers' weekly
/// windows share a column because they are the same question. A login with no such window
/// leaves the cell empty.
///
/// **A cell is one width whatever the host's.** It is a reading, the wider of a bar beside its
/// percentage and a spent window's wait, then the moment the window resets, so a row's width
/// follows from its columns: the popover is made that wide, and a page wider than the table
/// leaves the readings near their names instead of stretching every bar across it. Only *how
/// many* columns a host has room for depends on its width (`fit`); a login's windows past that
/// count are counted in the row's note.
///
/// The numeric columns use tabular figures, so their width depends on a string's *shape* rather
/// than its digits; they are measured once per shape, which keeps opening a large fleet to a
/// handful of text measurements beyond one name per account. Widening for a changed account is
/// O(that account); only `measured` walks the fleet. Within one presentation the columns only
/// grow, so a window that ends leaves its column standing empty until the fleet is next shown.
struct AccountUsageFleetColumns: Equatable {
    /// One window column, with what orders it among the others.
    struct Window: Equatable {
        let name: String
        let isScoped: Bool
        let duration: TimeInterval
    }

    var identity: CGFloat
    /// Every window the fleet's logins report, in reading order, at most
    /// `Design.AccountUsageFleet.maximumWindowColumns` of them.
    private(set) var windows: [Window]
    /// How many of `windows` the host has room for.
    private(set) var windowLimit: Int
    var value: CGFloat
    /// The widest wait any spent window prints, and never less than the longest one can print,
    /// so a window running out mid-presentation does not move every column.
    var countdown: CGFloat
    /// The widest reset moment any cell prints, and never less than a moment later this week.
    var moment: CGFloat
    /// The widest reading age any row prints after its cells; zero when none does.
    var age: CGFloat
    /// What a count of windows past the last column (`+2`) takes, with the gap before an age.
    private var overflowMark: CGFloat
    private var overflowGap: CGFloat
    /// The column of the rows' own controls, after everything a row reads out, as wide as the
    /// most controls any row of the host can carry (`controlColumnWidth(holding:)`). Zero in the
    /// fleet, whose rows act only through the move beside a name. A host that reserves it keeps
    /// it in `rowWidth`, so the columns that fit (`fit`) are the ones that fit beside it.
    var controls: CGFloat = 0

    static let empty = Self(
        identity: 0, windows: [], windowLimit: 0, value: 0, countdown: 0, moment: 0,
        age: 0, overflowMark: 0, overflowGap: 0
    )

    /// The face a host's word beside a name (`AccountUsageFleetItem.Marker`) is printed in: the
    /// detail size "Current" takes, a step heavier, because its ink is a status hue and a hue at
    /// that size reads faint in the regular weight.
    static var markerFont: Design.FontRole { .detail(weight: .medium) }

    /// What a control column holding `count` of the rows' inline controls takes.
    static func controlColumnWidth(holding count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(count) * Design.Size.inlineButtonTarget
            + CGFloat(count - 1) * Design.AccountUsageFleet.controlSpacing
    }

    var visibleWindowNames: [String] { windows.prefix(windowLimit).map(\.name) }
    private var hidesWindows: Bool { windows.count > windowLimit }

    /// What a cell prints before its reset: the bar beside its percentage, or the wait a spent
    /// window prints in their place, ending where every percentage ends.
    var reading: CGFloat {
        max(Design.AccountUsageFleet.minimumBarWidth + Design.Spacing.small + value, countdown)
    }

    /// Where a cell's reset moment starts, from the cell's own leading edge: one place down a
    /// column, after a bar or a wait alike.
    var momentOffset: CGFloat { reading + Design.Spacing.small }

    /// A reading, then the moment its window resets.
    var cell: CGFloat { momentOffset + moment }

    /// The note column after the cells: an age, a count of hidden windows, or both.
    var note: CGFloat {
        guard hidesWindows else { return age }
        return overflowMark + (age > 0 ? overflowGap + age : 0)
    }

    /// Where the window column at `index` starts, from the row's leading edge.
    func cellOffset(_ index: Int) -> CGFloat {
        let fleet = Design.AccountUsageFleet.self
        return fleet.rowInset + identity + fleet.columnGap
            + CGFloat(index) * (cell + fleet.columnGap)
    }

    var noteOffset: CGFloat { cellOffset(windowLimit) }

    /// The width a row needs for everything it prints.
    var rowWidth: CGFloat { Self.rowWidth(self, windowCount: windowLimit, note: note) }

    private static func rowWidth(_ columns: Self, windowCount: Int, note: CGFloat) -> CGFloat {
        let fleet = Design.AccountUsageFleet.self
        return fleet.rowInset * 2 + columns.identity
            + CGFloat(windowCount) * (fleet.columnGap + columns.cell)
            + (note > 0 ? fleet.columnGap + note : 0)
            + (columns.controls > 0 ? fleet.columnGap + columns.controls : 0)
    }

    /// Shows as many window columns as a row `width` wide has room for, never fewer than one.
    /// Returns whether the count changed.
    @discardableResult
    mutating func fit(rowWidth width: CGFloat) -> Bool {
        let before = windowLimit
        windowLimit = windows.count
        guard Self.rowWidth(self, windowCount: windows.count, note: age) > width else {
            return windowLimit != before
        }
        // Not everything fits, so each row also needs room for its count of hidden windows.
        let reserved = overflowMark + (age > 0 ? overflowGap + age : 0)
        var count = windows.count - 1
        while count > 1, Self.rowWidth(self, windowCount: count, note: reserved) > width {
            count -= 1
        }
        windowLimit = max(count, min(windows.count, 1))
        return windowLimit != before
    }

    /// The narrowest each column may be: what a full window prints, the longest wait a spent one
    /// prints, and a moment later this week in the user's own clock.
    @MainActor static func floor(now: Date) -> Self {
        var measure = Measure()
        return Self(
            identity: Design.AccountUsageFleet.minimumIdentityWidth,
            windows: [],
            windowLimit: 0,
            value: measure.numericWidth(ColumnTemplate.fullValue, .numericControl()),
            countdown: max(
                measure.numericWidth(ColumnTemplate.longestHours, .numericControl()),
                measure.numericWidth(ColumnTemplate.longestDays, .numericControl())
            ),
            moment: measure.numericWidth(
                UsageFormat.glanceMoment(now.addingTimeInterval(ColumnTemplate.laterThisWeek), from: now),
                .numericDetail()
            ),
            age: 0,
            overflowMark: measure.numericWidth(ColumnTemplate.overflow, .numericDetail()),
            overflowGap: measure.width(UsageDefaults.segmentSeparator, .numericDetail())
        )
    }

    @MainActor static func measured(for items: [AccountUsageFleetItem], now: Date) -> Self {
        var columns = floor(now: now)
        var measure = Measure()
        for item in items { columns.widen(toFit: item, now: now, measure: &measure) }
        columns.windowLimit = columns.windows.count
        return columns
    }

    /// Grows any column this account needs more of, and adds a column for a window no other
    /// login reports; returns whether anything changed.
    @MainActor @discardableResult
    mutating func widen(toFit item: AccountUsageFleetItem, now: Date) -> Bool {
        var measure = Measure()
        return widen(toFit: item, now: now, measure: &measure)
    }

    @MainActor @discardableResult
    private mutating func widen(
        toFit item: AccountUsageFleetItem,
        now: Date,
        measure: inout Measure
    ) -> Bool {
        let before = self
        let fleet = Design.AccountUsageFleet.self
        let lead = fleet.accountIconSize + Design.Spacing.small
        var slot: CGFloat = 0
        if item.isCurrent {
            slot = measure.width(L10n.string("Current"), .detail())
        } else if let marker = item.marker {
            slot = measure.width(marker.title, Self.markerFont)
        } else if item.allowsHandoff {
            slot = Design.Size.inlineButtonTarget
        }
        let wanted = lead + measure.width(item.visibleName, .body)
            + Self.identitySlotGap(for: item) + slot
        identity = min(max(identity, wanted), fleet.maximumIdentityWidth)

        // A login its host cannot use prints a reason rather than its windows, so its reading
        // takes no column and no age.
        guard item.unavailableReason == nil else { return self != before }

        if let freshness = item.freshnessNote(at: now) {
            age = max(age, measure.numericWidth(freshness, .numericDetail()))
        }

        guard let row = item.row(at: now) else { return self != before }
        for entry in row.entries {
            add(Window(
                name: entry.window.compactName,
                isScoped: entry.window.scopeName != nil,
                duration: entry.window.windowDuration ?? .greatestFiniteMagnitude
            ))
            switch entry.cell {
            case .gauge:
                value = max(value, measure.numericWidth(
                    UsageWindowRow.value(for: entry.window, expired: false),
                    .numericControl()
                ))
            case .returns(let resetsAt):
                countdown = max(countdown, measure.numericWidth(
                    UsageFormat.remaining(until: resetsAt, from: now),
                    .numericControl()
                ))
            case .settled:
                continue
            }
            // A gauge and a wait alike are followed by the moment their window resets.
            if let resetsAt = entry.window.resetsAt {
                moment = max(moment, measure.numericWidth(
                    UsageFormat.glanceMoment(resetsAt, from: now),
                    .numericDetail()
                ))
            }
        }
        return self != before
    }

    /// Between a login's name and what stands at the identity column's end. A button brings a
    /// margin of its own inside its target; a word needs one given to it.
    static func identitySlotGap(for item: AccountUsageFleetItem) -> CGFloat {
        if item.isCurrent || item.marker != nil { return Design.Spacing.medium }
        return item.allowsHandoff ? Design.Spacing.tight : 0
    }

    /// Inserts a window where it reads: account-wide before model-scoped, then shorter before
    /// longer, then by name. A full table takes no more columns; a login's windows past it are
    /// counted in its row's note.
    private mutating func add(_ window: Window) {
        guard !windows.contains(where: { $0.name == window.name }),
              windows.count < Design.AccountUsageFleet.maximumWindowColumns else { return }
        let index = windows.firstIndex { Self.reads(window, before: $0) } ?? windows.endIndex
        windows.insert(window, at: index)
        // A column the host has room for is shown as it arrives; the host fits the count again
        // when its width says otherwise.
        if windowLimit == windows.count - 1 { windowLimit = windows.count }
    }

    private static func reads(_ lhs: Window, before rhs: Window) -> Bool {
        if lhs.isScoped != rhs.isScoped { return !lhs.isScoped }
        if lhs.duration != rhs.duration { return lhs.duration < rhs.duration }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    /// What a row prints after its cells: how many of its windows have no column, then the
    /// reading's age when that is worth saying.
    @MainActor static func note(
        for item: AccountUsageFleetItem,
        columns: Self,
        now: Date
    ) -> String {
        let visible = columns.visibleWindowNames
        let hidden = item.activeWindows(at: now).filter { !visible.contains($0.compactName) }.count
        return [hidden > 0 ? "+\(hidden)" : nil, item.freshnessNote(at: now)]
            .compactMap { $0 }
            .joined(separator: UsageDefaults.segmentSeparator)
    }

    private enum ColumnTemplate {
        static let fullValue = "100%"
        static let longestHours = "23h 59m"
        static let longestDays = "6d 23h"
        /// Three days ahead names a weekday in `UsageFormat.glanceMoment`, the form a weekly
        /// window's reset takes for most of its week.
        static let laterThisWeek: TimeInterval = 3 * 86_400
        static let overflow = "+9"
    }

    /// Text widths in the fonts the row draws with, resolved once per pass.
    @MainActor private struct Measure {
        private var fonts: [String: NSFont] = [:]
        private var numericWidths: [String: CGFloat] = [:]

        mutating func width(_ text: String, _ role: Design.FontRole) -> CGFloat {
            guard !text.isEmpty else { return 0 }
            let font = resolved(role)
            return ceil((text as NSString).size(withAttributes: [.font: font]).width)
        }

        /// Tabular figures make every digit one width, so one measurement answers for every
        /// string of the same shape.
        mutating func numericWidth(_ text: String, _ role: Design.FontRole) -> CGFloat {
            let shape = String(text.map { $0.isNumber ? "0" : $0 }) + "\u{0}\(role)"
            if let known = numericWidths[shape] { return known }
            let measured = width(text, role)
            numericWidths[shape] = measured
            return measured
        }

        private mutating func resolved(_ role: Design.FontRole) -> NSFont {
            let key = "\(role)"
            if let font = fonts[key] { return font }
            let font = role.resolved()
            fonts[key] = font
            return font
        }
    }
}

enum AccountUsageFleetDefaults {
    static let keychainGrantIdentifier = "usage.keychainGrant.fleet"
    static let handoffSymbol = "arrow.right.circle"
    /// The printed figure at which a window has nothing left to gauge.
    static let spentPercent = 100
    /// How old a reading is before its row says so. Every login is read again as the fleet
    /// opens, so one this far behind is one the refresh did not reach.
    static let agedReadingInterval: TimeInterval = 2 * UsageDefaults.refreshInterval
}
