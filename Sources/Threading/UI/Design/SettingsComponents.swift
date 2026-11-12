import AppKit
import ThreadingExtensionKit

// MARK: - Settings UI Kit

/// Shared form components for Settings, session panes and automation editors. Every page uses
/// the app's design language: grouped rounded cards of rows, quiet section captions, flat
/// controls. The modern macOS-Settings shape, expressed in `Design` tokens rather than stock
/// form chrome.
@MainActor
enum SettingsUI {

    /// A whole page: caption+card sections stacked in a flipped scroll view, top-aligned, so a
    /// short page sits at the top and a long one scrolls.
    @MainActor
    static func page(
        _ sections: [NSView],
        hostPage: ExtensionHostSettingsPage? = nil
    ) -> NSView {
        let extensionSections = hostPage.map {
            ExtensionSettingsRenderer.hostSectionModels(for: $0)
        } ?? []
        if !extensionSections.isEmpty {
            return ExtensionSettingsListView(
                baseSections: sections,
                extensionSections: extensionSections
            )
        }

        return SettingsPageStructure.scrolling(sections)
    }

    /// A page under a fixed header: the title, an optional one-line summary and the page-level
    /// actions stay put while the sections scroll beneath them.
    ///
    /// Every page used to draw its title as the first row *inside* the scroll, so the one line
    /// saying where you are was the first thing to leave the screen — on the pages long enough
    /// to need it most. The header also gives a page's primary action (Import…, Rescan) a seat
    /// that does not scroll away with the content it acts on.
    @MainActor
    static func page(
        title: String,
        summary: String? = nil,
        actions: [NSView] = [],
        sections: [NSView],
        hostPage: ExtensionHostSettingsPage? = nil,
        localizes: Bool = true
    ) -> NSView {
        fixedHeaderPage(
            title: title,
            summary: summary,
            actions: actions,
            body: page(sections, hostPage: hostPage),
            localizes: localizes
        )
    }

    /// The fixed settings header above an already-virtualized scrolling body.
    ///
    /// `page(_:hostPage:)` owns a retained stack and therefore must not wrap a table-backed page:
    /// doing so would introduce nested scrolling and forfeit the table's viewport. This sibling
    /// entry point keeps the exact same header geometry while leaving row ownership with AppKit.
    static func listPage(
        title: String,
        summary: String? = nil,
        actions: [NSView] = [],
        body: NSView,
        localizes: Bool = true
    ) -> SettingsPageView {
        fixedHeaderPage(
            title: title,
            summary: summary,
            actions: actions,
            body: body,
            localizes: localizes
        )
    }

    /// Pins a settings destination into its pane. **The one place that arrangement exists.**
    ///
    /// It is a shared function rather than five constraints written twice because the two
    /// copies drifted, and the drift is what "it doesn't look as your image" was: the render
    /// tests pinned a page to a bare view's four edges and photographed that, while the shell
    /// centred it under a cap in a window. A picture of a layout nobody has is worse than no
    /// picture, so the fixture and the app now install the page through the same call and there
    /// is nothing left to keep in step by hand.
    ///
    /// The cap itself keeps the Settings canvas still while its contents change. It includes the
    /// glow gutters the page pads itself with, so cards and the Usage dashboard share the same
    /// visible edges.
    ///
    /// The page states its own preferred width and only uses one-way inequalities against the
    /// pane. An equality such as `page.width == pane.width - margins`, even below required, gives
    /// the split view a preferred pane width stronger than its holding priority. Settings then
    /// keeps the workspace pane at exactly the canvas plus its margins while the sidebar absorbs
    /// every extra point. A width ceiling preserves the inset in a narrow pane without letting
    /// content choose the pane's measure.
    ///
    /// - Parameter top: where the page starts, for a pane with a header strip above it. The
    ///   host's own top edge when there is none.
    /// - Parameter width: the canvas this page keeps. The shared Settings measure unless a
    ///   destination states its own — the Triggers workspace is a page in this same pane with a
    ///   narrower composition, and the priorities above are the part neither page should redecide.
    @discardableResult
    static func install(
        page content: NSView,
        in host: NSView,
        top: NSLayoutYAxisAnchor? = nil,
        width pageWidth: CGFloat = SettingsUIDefaults.pageWidth
    ) -> [NSLayoutConstraint] {
        SettingsPageCanvasLayout.install(page: content, in: host, top: top, width: pageWidth)
    }

    private static func fixedHeaderPage(
        title: String,
        summary: String?,
        actions: [NSView],
        body: NSView,
        localizes: Bool
    ) -> SettingsPageView {
        let header = pageHeader(
            title: title,
            summary: summary,
            actions: actions,
            localizes: localizes
        )
        return SettingsPageView(
            header: header.view,
            summaryField: header.summaryField,
            body: body
        )
    }

    /// The fixed band above a page's scroll: title leading, actions trailing, the optional
    /// summary under the title in the secondary colour.
    private static func pageHeader(
        title: String,
        summary: String?,
        actions: [NSView],
        localizes: Bool
    ) -> (view: NSView, summaryField: NSTextField?) {
        SettingsPageStructure.header(
            title: localized(title, if: localizes),
            summary: summary.map { localized($0, if: localizes) },
            actions: actions
        )
    }

    /// A collapsible card: a disclosure header carrying the section's name, an optional
    /// trailing summary, and one decision-level control, with the detail rows built in only
    /// while expanded.
    ///
    /// The caller keeps the expansion state (a view state, not a preference — Storage's fold
    /// set the pattern) and chooses the update boundary: a small retained page may rebuild its
    /// card, while a large page uses `disclosureHeader` and inserts only its virtual detail rows.
    @MainActor
    static func disclosureCard(
        title: String,
        subtitle: String? = nil,
        summary: String? = nil,
        summaryColor: NSColor? = nil,
        control: NSView? = nil,
        isExpanded: Bool,
        localizes: Bool = true,
        accessibilityIdentifier: String? = nil,
        onToggle: @escaping (Bool) -> Void,
        detailRows: [NSView] = []
    ) -> NSView {
        let header = disclosureHeader(
            title: title,
            subtitle: subtitle,
            summary: summary,
            summaryColor: summaryColor,
            control: control,
            isExpanded: isExpanded,
            localizes: localizes,
            accessibilityIdentifier: accessibilityIdentifier,
            onToggle: onToggle
        )

        return SettingsCard(rows: [header] + (isExpanded ? detailRows : []))
    }

    /// The header portion of `disclosureCard`, for a card whose detail rows are owned by a
    /// virtual table rather than retained in one stack.
    static func disclosureHeader(
        title: String,
        subtitle: String? = nil,
        summary: String? = nil,
        summaryColor: NSColor? = nil,
        control: NSView? = nil,
        isExpanded: Bool,
        localizes: Bool = true,
        accessibilityIdentifier: String? = nil,
        onToggle: @escaping (Bool) -> Void
    ) -> NSView {
        let disclosure = disclosureRow(
            title: title,
            subtitle: subtitle,
            summary: summary,
            summaryColor: summaryColor,
            isExpanded: isExpanded,
            localizes: localizes,
            accessibilityIdentifier: accessibilityIdentifier,
            onToggle: onToggle
        )

        let header: NSView
        if let control {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.distribution = .fill
            row.spacing = Design.Spacing.medium
            row.edgeInsets = NSEdgeInsets(
                top: 0, left: 0, bottom: 0, right: Design.Spacing.inset
            )
            disclosure.setContentHuggingPriority(.defaultLow, for: .horizontal)
            holdsItsWidth(control)
            row.addArrangedSubview(disclosure)
            row.addArrangedSubview(control)
            header = row
        } else {
            header = disclosure
        }

        return header
    }

    /// A bare disclosure row, for a fold *inside* a card — Storage's "N smaller directories"
    /// tail — where `disclosureCard` would nest a card in a card.
    @MainActor
    static func disclosureRow(
        title: String,
        subtitle: String? = nil,
        summary: String? = nil,
        summaryColor: NSColor? = nil,
        isExpanded: Bool,
        localizes: Bool = true,
        accessibilityIdentifier: String? = nil,
        onToggle: @escaping (Bool) -> Void
    ) -> ThemedDisclosureRow {
        let titleLabel = NSTextField(labelWithString: localized(title, if: localizes))
        titleLabel.applyFont(.body)
        titleLabel.textColor = Design.Text.label
        // A long title (Storage's "project · worktree" pair) truncates rather than pushing:
        // an incompressible single-line label's width travels out through the stacks and it
        // is the page's own pins that end up broken, not the label.
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var labelViews: [NSView] = [titleLabel]
        if let subtitle {
            let sub = NSTextField(
                wrappingLabelWithString: localized(subtitle, if: localizes)
            )
            sub.applyFont(.subheading)
            sub.textColor = Design.Text.secondary
            labelViews.append(sub)
        }

        let labels = NSStackView(views: labelViews)
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = Design.Spacing.hairline
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let content = NSStackView()
        content.orientation = .horizontal
        content.alignment = .centerY
        content.distribution = .fill
        content.spacing = Design.Spacing.medium
        content.addArrangedSubview(labels)

        if let summary {
            let trailing = NSTextField(labelWithString: localized(summary, if: localizes))
            trailing.applyFont(.subheading)
            trailing.textColor = summaryColor ?? Design.Text.secondary
            trailing.setContentHuggingPriority(.required, for: .horizontal)
            trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
            content.addArrangedSubview(trailing)
        }

        let disclosure = ThemedDisclosureRow(content: content, isExpanded: isExpanded)
        disclosure.onToggle = onToggle
        disclosure.setAccessibilityLabel(localized(title, if: localizes))
        if let accessibilityIdentifier {
            disclosure.setAccessibilityIdentifier(accessibilityIdentifier)
        }
        SettingsRowAnchor.tag(disclosure, title: localized(title, if: localizes))
        return disclosure
    }

    /// A titled section: a quiet caption above a card. Pass nil to omit the caption.
    ///
    /// `help` puts a "?" beside the caption for what is true of the whole card — the sentence
    /// that used to stand as a `note` between two sections, where it read as part of neither and
    /// made every page it sat on longer to scan.
    static func section(
        _ title: String?,
        _ content: NSView,
        help: HelpTopic? = nil,
        localizesTitle: Bool = true
    ) -> NSView {
        let captionView = title.map { title -> NSView in
            let label = caption(title, localizes: localizesTitle)
            return help.map { titleLine(label, help: $0) } ?? label
        }
        return SettingsPageStructure.section(caption: captionView, content: content)
    }

    /// The heading for a page — larger than a caption, the one emphasised string.
    static func heading(_ text: String, localizes: Bool = true) -> NSTextField {
        let label = NSTextField(labelWithString: localized(text, if: localizes))
        label.applyFont(.heading)
        label.textColor = Design.Text.label
        return label
    }

    /// A caption with the card's "?" beside it, for a virtualized page whose caption is a row of
    /// its own rather than the head of a `section`.
    ///
    /// A virtual row pins its content to both edges, which a section's `.leading` stack never
    /// does, and a title line stretched that way hands the slack to its words — the "?" ended up
    /// on the far edge of the card, a page width from the caption it explains. A stack left on
    /// `.gravityAreas` keeps the line at its own width, so the "?" stays beside the words,
    /// exactly where a section puts it.
    static func caption(_ text: String, help: HelpTopic) -> NSView {
        let row = NSStackView(views: [titleLine(caption(text), help: help)])
        row.orientation = .horizontal
        row.distribution = .gravityAreas
        return row
    }

    static func caption(_ text: String, localizes: Bool = true) -> NSTextField {
        SettingsPageStructure.caption(localized(text, if: localizes))
    }

    /// What a row's or a section's "?" explains, from English source strings.
    ///
    /// Settings rows keep **one short line** under their title so a page can be read at a
    /// glance; the caveats, mechanics and provenance that used to run on for three lines go
    /// here. `HelpPopoverButton` still speaks every word to VoiceOver, so moving a sentence
    /// behind the press hides it from nobody.
    static func help(_ title: String, _ paragraphs: String...) -> HelpTopic {
        HelpTopic(title: L10n.string(title), paragraphs: paragraphs.map { L10n.string($0) })
    }

    /// Explanatory text beneath a card, in the secondary colour.
    static func note(_ text: String, localizes: Bool = true) -> NSTextField {
        let label = NSTextField(
            wrappingLabelWithString: localized(text, if: localizes)
        )
        label.applyFont(.subheading)
        label.textColor = Design.Text.secondary
        return label
    }

    // MARK: - Rows

    /// A row inside a card: a title (with optional secondary line) leading, a control trailing.
    ///
    /// `subtitleField` hands back the secondary label so a caller whose subtitle changes — the
    /// App theme card, whose line describes the chosen theme — can update it in place rather
    /// than rebuild the row.
    static func row(
        title: String,
        subtitle: String? = nil,
        help: HelpTopic? = nil,
        control: NSView? = nil,
        subtitleField: inout NSTextField?,
        localizes: Bool = true,
        highlighting query: String? = nil
    ) -> NSView {
        // A blank query is not a search, and neither is a whitespace one: both have to leave the
        // row exactly the plain row it would otherwise have been, or every ordinary settings page
        // pays for a highlight nobody asked for.
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = (trimmed?.isEmpty == false) ? trimmed : nil

        let displayTitle = localized(title, if: localizes)
        let titleLabel = label(
            displayTitle,
            role: .body,
            ink: { Design.Text.label },
            highlighting: query
        )
        // A control is the operable half of the row, so narrow layouts must make the title
        // yield before they move that control beyond the card. Plain `NSTextField` labels keep
        // AppKit's 750 horizontal resistance and an unbounded single-line width by default;
        // one long title was therefore strong enough to break the row's trailing pin at 420pt,
        // clipping every control on the General page. Search-match labels use the same column
        // and need the same pressure contract.
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if let titleLabel = titleLabel as? NSTextField {
            titleLabel.lineBreakMode = .byTruncatingTail
        }

        var labelViews: [NSView] = [titleLabel]
        var highlighted: [NSView] = query == nil ? [] : [titleLabel]
        if let subtitle {
            let text = localized(subtitle, if: localizes)
            if let query {
                let sub = label(
                    text,
                    role: .subheading,
                    ink: { Design.Text.secondary },
                    highlighting: query
                )
                labelViews.append(sub)
                highlighted.append(sub)
            } else {
                let sub = wrappingSubtitle(text)
                labelViews.append(sub)
                subtitleField = sub
            }
        }

        let row = assemble(labelViews, highlighted, help: help, control: control)
        // The tag a search result's reveal finds the row by — see `SettingsRowAnchor`.
        SettingsRowAnchor.tag(row, title: displayTitle)
        return row
    }

    /// One of a row's two lines: a plain label, or a `SearchMatchLabel` when the row is being
    /// shown as a search result and has to say which of its words the query accounts for.
    ///
    /// The highlighted line does not wrap where the plain subtitle does, and the difference is
    /// the content rather than an oversight: a settings page's subtitle is a sentence explaining
    /// a control, while a result's is a short list of the terms that matched. A list is better
    /// truncated than run onto a second line under a row the reader is scanning past.
    private static func label(
        _ text: String,
        role: Design.FontRole,
        ink: @escaping () -> NSColor,
        highlighting query: String?
    ) -> NSView {
        guard let query else {
            let label = NSTextField(labelWithString: text)
            label.applyFont(role)
            label.textColor = ink()
            return label
        }

        let label = SearchMatchLabel(role: role, ink: ink)
        label.show(text, matching: query)
        return label
    }

    /// The row's geometry, shared by both paths above so a highlighted row and a plain one
    /// cannot drift apart.
    private static func assemble(
        _ labelViews: [NSView],
        _ highlighted: [NSView],
        help: HelpTopic? = nil,
        control: NSView?
    ) -> NSView {
        var labelViews = labelViews
        if let help, let title = labelViews.first {
            labelViews[0] = titleLine(title, help: help)
        }
        return SettingsRowStructure.assemble(labelViews, highlighted: highlighted,
                                             control: control)
    }

    /// A wrapping secondary line, and the two things that decide how wide it comes out.
    ///
    /// A wrapping `NSTextField` hugs horizontally at `.defaultLow`, which is *exactly* the
    /// priority the label column above it uses to claim the row's slack. Two constraints at 250
    /// wanting opposite things is not a layout, it is a coin toss, and the layout engine spent it
    /// differently depending on how many passes the tree had been through: a page laid out once
    /// in a detached fixture gave every subtitle the column, and the same page in a window gave
    /// each one its own fitting width and left the rest of the card empty beside it. The render
    /// tests photographed the first and Remote Access shipped the second.
    ///
    /// So the label states outright that it has no opinion about its own width, and `fill`
    /// pins it to the column. Either alone would settle today's arrangement; together they leave
    /// nothing for a later layout pass to decide.
    private static func wrappingSubtitle(_ text: String) -> NSTextField {
        SettingsRowStructure.wrappingSubtitle(text)
    }

    /// Pins every wrapping line in a label column to the column's own width, with a floor.
    ///
    /// The pin is what settles the tie: a wrapping label hugs at `.defaultLow`, which is the
    /// priority the column itself claims the row's slack at, and a tie is not a layout.
    ///
    /// The floor outranks the pin and `preferControlWidth`, preserving readable words before
    /// giving a control extra width. All three remain below the split item's holding priority:
    /// the row must first receive the narrower width before it can move a control or badge
    /// below its words. A floor above that priority held Permissions at 488 points forever.
    private static func fill(_ labels: NSStackView) {
        SettingsRowStructure.fill(labels)
    }

    /// A row's title with the "?" that carries what used to be its third and fourth sentences.
    ///
    /// The mark sits beside the *last glyph of the title*, not beside its click target: a
    /// `HelpPopoverButton` holds its press surface around a smaller mark, so the gap a container
    /// asks for has that padding subtracted out of it — rule 9 of the theme boundary, said once
    /// here rather than at every row that grows a "?".
    private static func titleLine(_ title: NSView, help: HelpTopic) -> NSView {
        SettingsRowStructure.titleLine(title, helpButton: HelpPopoverButton(topic: help))
    }

    /// Two things on a row's trailing edge as one control — a reading and the button that acts on
    /// it, Storage's size beside its Remove.
    ///
    /// It exists because a composite control is a *stack view*, and the row cannot say to a stack
    /// what it says to every other control: a stack has no intrinsic content size, so
    /// `setContentHuggingPriority` describes nothing about it, and its own `huggingPriority`
    /// starts low. The group is then exactly as willing to take the row's spare width as the
    /// label column beside it, and which of the two gets it is the layout engine's choice rather
    /// than the row's. Storage's rows shipped like that, and the choice went both ways: in a
    /// fixed-width fixture the group sat on the trailing edge, while in the real scrolling page
    /// all three groups floated mid-card, each at a different distance because each row's own
    /// size string set where its group began. The Usage dashboard met the same fault and parked
    /// an inert spacer beside its header controls; this says it once, in the kit that builds rows.
    static func controlGroup(
        _ views: [NSView],
        spacing: CGFloat = Design.Spacing.medium
    ) -> NSStackView {
        let group = NSStackView(views: views)
        group.orientation = .horizontal
        group.alignment = .centerY
        // A reading beside its button is two kinds of thing and takes the row's own spacing; a
        // pair of sibling buttons is one control and may ask for the tighter step.
        group.spacing = spacing
        holdsItsWidth(group)
        return group
    }

    /// The trailing half of a row keeps its fitting width, so the labels absorb the slack — the
    /// contract `assemble` documents, stated for a stack as well as for a plain control.
    private static func holdsItsWidth(_ control: NSView) {
        SettingsRowStructure.holdsItsWidth(control)
    }

    /// A row whose lines under the title are the page's to write: what is true now, and what to do
    /// about it — Remote Access's line saying when this Mac goes to sleep, under the choice that
    /// changes it. Each line is one fact; the second hides when there is nothing to do.
    static func liveRow(
        title: String,
        help: HelpTopic? = nil,
        control: NSView? = nil,
        localizes: Bool = true
    ) -> (row: NSView, status: NSTextField, hint: NSTextField) {
        let displayTitle = localized(title, if: localizes)
        let status = wrappingSubtitle("")
        let hint = wrappingSubtitle("")
        hint.isHidden = true
        let row = SettingsRowStructure.make(
            title: displayTitle, subtitle: nil, lines: [status, hint], control: control,
            helpButton: help.map { HelpPopoverButton(topic: $0) }
        )
        SettingsRowAnchor.tag(row, title: displayTitle)
        return (row, status, hint)
    }

    /// The common case — no caller needs the subtitle back.
    static func row(
        title: String,
        subtitle: String? = nil,
        help: HelpTopic? = nil,
        control: NSView? = nil,
        localizes: Bool = true,
        highlighting query: String? = nil
    ) -> NSView {
        var ignored: NSTextField?
        return row(
            title: title,
            subtitle: subtitle,
            help: help,
            control: control,
            subtitleField: &ignored,
            localizes: localizes,
            highlighting: query
        )
    }

    /// A settings row whose explanation keeps the card's full readable width and whose control
    /// sits on a second, trailing-aligned line. Use this when the control and the sentence each
    /// need more than half of the constrained pane: forcing both into `row` can keep every edge
    /// technically inside the card while wrapping the explanation a few words at a time.
    static func stackedControlRow(
        title: String,
        subtitle: String,
        control: NSView,
        subtitleField: inout NSTextField?,
        localizes: Bool = true
    ) -> NSView {
        let displayTitle = localized(title, if: localizes)
        let titleLabel = NSTextField(labelWithString: displayTitle)
        titleLabel.applyFont(.body)
        titleLabel.textColor = Design.Text.label
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let subtitleLabel = wrappingSubtitle(localized(subtitle, if: localizes))
        subtitleField = subtitleLabel
        let labels = NSStackView(views: [titleLabel, subtitleLabel])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = Design.Spacing.hairline
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
        fill(labels)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        holdsItsWidth(control)
        let controlLine = NSStackView(views: [spacer, control])
        controlLine.orientation = .horizontal
        controlLine.alignment = .centerY
        controlLine.distribution = .fill

        let column = NSStackView(views: [labels, controlLine])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Design.Spacing.medium
        NSLayoutConstraint.activate([
            labels.widthAnchor.constraint(equalTo: column.widthAnchor),
            controlLine.widthAnchor.constraint(equalTo: column.widthAnchor)
        ])

        let result = padded(column)
        SettingsRowAnchor.tag(result, title: displayTitle)
        return result
    }

    /// A control that spans the row's full width, such as a text field with a Choose button.
    static func fullRow(_ content: NSView) -> NSView {
        padded(content)
    }

    /// An explanatory row: a symbol, a title, and a wrapping detail line. No control.
    ///
    /// Two pages had grown their own copy of this — Remote Access's "Sharing & Security" and
    /// Privacy's attribution notes — and both copies carried the same layout bug, because the
    /// bug is in the shape rather than in either call site. A horizontal stack left on
    /// `.gravityAreas` does not assign its leftover width, and a wrapping label has no intrinsic
    /// width to claim it with; whether the row filled the card came down to whether the detail
    /// string happened to be long enough. Rendered side by side, two rows in one card wrapped
    /// into a third of the width while their neighbours spanned it.
    ///
    /// `.fill` plus the label column's low hugging names the view that absorbs the slack, which
    /// is the same fix `row(title:subtitle:control:)` documents one screen up.
    static func detailRow(
        symbol name: String,
        title: String,
        detail: String,
        help: HelpTopic? = nil,
        localizes: Bool = true
    ) -> NSView {
        let image = NSImageView(image: symbolImage(name))
        image.imageScaling = .scaleProportionallyDown
        image.contentTintColor = Design.Text.secondary
        image.translatesAutoresizingMaskIntoConstraints = false

        let titleField = NSTextField(labelWithString: localized(title, if: localizes))
        titleField.applyFont(.body)
        titleField.textColor = Design.Text.label

        let detailField = wrappingSubtitle(localized(detail, if: localizes))

        let heading: NSView = help.map { titleLine(titleField, help: $0) } ?? titleField
        let labels = NSStackView(views: [heading, detailField])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = Design.Spacing.hairline
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
        fill(labels)

        let row = NSStackView(views: [image, labels])
        row.orientation = .horizontal
        row.alignment = .top
        row.distribution = .fill
        row.spacing = Design.Spacing.medium

        NSLayoutConstraint.activate([
            image.widthAnchor.constraint(equalToConstant: Design.Symbol.control + 2),
            image.heightAnchor.constraint(equalTo: image.widthAnchor)
        ])
        let container = padded(row)
        SettingsRowAnchor.tag(container, title: localized(title, if: localizes))
        return container
    }

    /// The settings pages' symbol, at the shared control size.
    static func symbolImage(_ name: String) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(Design.Symbol.configuration(Design.Symbol.control))
            ?? NSImage()
    }

    private static func padded(_ content: NSView) -> NSView {
        SettingsRowStructure.padded(content)
    }

    // MARK: - Features

    /// A thing that is switched on and has a state — a way in, an account, an integration: an icon
    /// tile, a title and one line, a status badge, and its switch, with its facts and finer
    /// controls folding out beneath when asked for.
    ///
    /// One shape for all of them, so a page reads as one list instead of three cards that each
    /// said "on" in their own vocabulary. The state is the badge and only the badge; the line
    /// under the title says what the thing *is*, never how it is doing. The switch stays a sibling
    /// of the disclosure, as `ThemedDisclosureRow` requires, so it remains its own control, and so
    /// does the "?" — beside the switch, as System Settings sets one on a sharing service.
    static func featureRow(
        symbol: String,
        title: String,
        subtitle: String? = nil,
        help: HelpTopic? = nil,
        badge: ThemedStatusBadge? = nil,
        control: NSView? = nil,
        isExpanded: Bool,
        isCollapsible: Bool = true,
        localizes: Bool = true,
        accessibilityIdentifier: String? = nil,
        onToggle: @escaping (Bool) -> Void
    ) -> NSView {
        let header = featureHeader(
            tile: ThemedIconTile(symbol: symbol), title: title, subtitle: subtitle, help: help,
            badge: badge, control: control, isExpanded: isExpanded, isCollapsible: isCollapsible,
            localizes: localizes, accessibilityIdentifier: accessibilityIdentifier
        )
        header.disclosure.onToggle = onToggle
        return header.row
    }

    /// A `featureRow` and the detail that folds out under it, as one card row that opens and
    /// closes itself. The detail is built once and kept: write live values into its views and they
    /// are current whenever it is opened.
    static func feature(
        symbol: String,
        title: String,
        subtitle: String? = nil,
        help: HelpTopic? = nil,
        badge: ThemedStatusBadge? = nil,
        control: NSView? = nil,
        detail: [NSView],
        isExpanded: Bool = false,
        localizes: Bool = true,
        accessibilityIdentifier: String? = nil
    ) -> SettingsFeatureView {
        feature(tile: ThemedIconTile(symbol: symbol), title: title, subtitle: subtitle, help: help,
                badge: badge, control: control, detail: detail, isExpanded: isExpanded,
                localizes: localizes, accessibilityIdentifier: accessibilityIdentifier)
    }

    /// The same feature led by artwork rather than a symbol — an agent's own mark.
    static func feature(
        image: NSImage?,
        title: String,
        subtitle: String? = nil,
        help: HelpTopic? = nil,
        badge: ThemedStatusBadge? = nil,
        control: NSView? = nil,
        detail: [NSView],
        isExpanded: Bool = false,
        localizes: Bool = true,
        accessibilityIdentifier: String? = nil
    ) -> SettingsFeatureView {
        feature(tile: ThemedIconTile(image: image), title: title, subtitle: subtitle, help: help,
                badge: badge, control: control, detail: detail, isExpanded: isExpanded,
                localizes: localizes, accessibilityIdentifier: accessibilityIdentifier)
    }

    private static func feature(
        tile: ThemedIconTile,
        title: String,
        subtitle: String?,
        help: HelpTopic?,
        badge: ThemedStatusBadge?,
        control: NSView?,
        detail: [NSView],
        isExpanded: Bool,
        localizes: Bool,
        accessibilityIdentifier: String?
    ) -> SettingsFeatureView {
        let header = featureHeader(
            tile: tile, title: title, subtitle: subtitle, help: help, badge: badge,
            control: control, isExpanded: isExpanded, isCollapsible: !detail.isEmpty,
            localizes: localizes, accessibilityIdentifier: accessibilityIdentifier
        )
        return SettingsFeatureView(
            header: header.row,
            disclosure: header.disclosure,
            detail: detail.isEmpty ? nil : featureDetail(detail)
        )
    }

    private static func featureHeader(
        tile: ThemedIconTile,
        title: String,
        subtitle: String?,
        help: HelpTopic?,
        badge: ThemedStatusBadge?,
        control: NSView?,
        isExpanded: Bool,
        isCollapsible: Bool,
        localizes: Bool,
        accessibilityIdentifier: String?
    ) -> (row: NSView, disclosure: ThemedDisclosureRow) {
        let displayTitle = localized(title, if: localizes)
        let titleLabel = NSTextField(labelWithString: displayTitle)
        titleLabel.applyFont(.body)
        titleLabel.textColor = Design.Text.label
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var labelViews: [NSView] = [titleLabel]
        if let subtitle {
            labelViews.append(wrappingSubtitle(localized(subtitle, if: localizes)))
        }
        let labels = NSStackView(views: labelViews)
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = Design.Spacing.hairline
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
        fill(labels)

        let content = SettingsFeatureSummary(tile: tile, words: labels, badge: badge)
        let disclosure = ThemedDisclosureRow(content: content, isExpanded: isExpanded,
                                             isCollapsible: isCollapsible)
        disclosure.setAccessibilityLabel(displayTitle)
        disclosure.accessibilityStatus = { [weak badge] in badge?.text }
        if let accessibilityIdentifier { disclosure.setAccessibilityIdentifier(accessibilityIdentifier) }
        SettingsRowAnchor.tag(disclosure, title: displayTitle)

        let trailing = [help.map { HelpPopoverButton(topic: $0) as NSView }, control].compactMap { $0 }
        guard !trailing.isEmpty else { return (disclosure, disclosure) }
        if let control, control.accessibilityLabel()?.isEmpty != false {
            control.setAccessibilityLabel(displayTitle)
        }
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = Design.Spacing.medium
        row.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: Design.Spacing.inset)
        disclosure.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(disclosure)
        for view in trailing {
            // The words yield in a narrow pane, never a control: a squeezed "?" slid under the
            // switch beside it.
            holdsItsWidth(view)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
            row.addArrangedSubview(view)
        }
        return (row, disclosure)
    }

    /// What folds out under a `featureRow`: its facts and finer controls, starting where the
    /// row's title starts, so the detail reads as the row's own.
    static func featureDetail(_ views: [NSView]) -> NSView {
        SettingsRowStructure.indentedColumn(
            views,
            leading: ThemedDisclosureRow.standardContentInset + ThemedIconTile.Layout.side + Design.Spacing.medium
        )
    }

    /// A finer switch inside a feature's detail — the announcement under This network, the
    /// browser option under Tailscale: a title, one line and its control, on the detail's own
    /// edges rather than a card row's insets, so it lines up under the feature's title.
    static func subrow(
        title: String,
        subtitle: String? = nil,
        help: HelpTopic? = nil,
        control: NSView? = nil,
        localizes: Bool = true
    ) -> NSView {
        let displayTitle = localized(title, if: localizes)
        let row = SettingsRowStructure.nested(
            title: displayTitle,
            subtitle: subtitle.map { localized($0, if: localizes) },
            helpButton: help.map { HelpPopoverButton(topic: $0) },
            control: control
        )
        SettingsRowAnchor.tag(row, title: displayTitle)
        return row
    }

    /// The facts of a feature or a page — an address, a code, an account — as labelled readings in
    /// one column, never joined into a sentence or by "·".
    static func facts(_ facts: [FactSheetView.Fact]) -> FactSheetView {
        FactSheetView(facts: facts)
    }

    // MARK: - Actions

    enum ActionTone {
        case standard
        /// Ends or removes something: set in the negative status ink.
        case destructive
    }

    /// A rare action as a row of its own — an Advanced card, Sign Out and Delete at the foot of
    /// an account: no plate until the pointer is on it, the whole row the target, its words on
    /// the same edge as every row title above it, in the label's ink — a plain button's resting
    /// grey read as disabled beside one that was — or the negative one when it ends something.
    static func actionRow(
        _ title: String,
        tone: ActionTone = .standard,
        target: AnyObject,
        action: Selector,
        localizes: Bool = true,
        accessibilityIdentifier: String? = nil
    ) -> NSView {
        let button = ThemedButton(title: localized(title, if: localizes), target: target,
                                  action: action)
        if let accessibilityIdentifier { button.setAccessibilityIdentifier(accessibilityIdentifier) }
        return actionRow(button: button, tone: tone)
    }

    /// The same row around a button the page keeps, because it enables and retitles it as its
    /// state moves — an operation that is running, a step that has nothing to act on yet.
    static func actionRow(button: ThemedButton, tone: ActionTone = .standard) -> NSView {
        button.emphasis = .tertiary
        button.contentAlignment = .leading
        button.contentTintColor = tone == .destructive ? Design.Status.negative : Design.Text.label
        let container = SettingsRowStructure.spanningControl(button)
        SettingsRowAnchor.tag(container, title: button.title)
        return container
    }

    // MARK: - Controls

    static func toggle(isOn: Bool, target: AnyObject, action: Selector) -> ThemedToggle {
        let control = ThemedToggle()
        control.state = isOn ? .on : .off
        control.target = target
        control.action = action
        return control
    }

    static func popUp(target: AnyObject, action: Selector, width: CGFloat = SettingsUIDefaults.controlWidth) -> ThemedPopUp {
        let popUp = ThemedPopUp()
        popUp.target = target
        popUp.action = action
        preferControlWidth(popUp, width: width)
        return popUp
    }

    static func textField(target: AnyObject, action: Selector, width: CGFloat = SettingsUIDefaults.controlWidth) -> ThemedTextField {
        let field = ThemedTextField()
        field.applyFont(.body)
        field.target = target
        field.action = action
        preferControlWidth(field, width: width)
        return field
    }

    /// Gives a form control its regular measure without making that measure the page's minimum.
    ///
    /// Settings deliberately supports a squeezed canvas. A required 220-point control beside a
    /// readable label made the control wider than the row, and Auto Layout answered the conflict
    /// by widening the scroll document past its clip view. The row then looked cropped even
    /// though all of its own edges were constrained. The measure outranks ordinary hugging but
    /// yields to the readable label floor and the split item's holding priority.
    static func preferControlWidth(
        _ control: NSView,
        width: CGFloat = SettingsUIDefaults.controlWidth
    ) {
        control.translatesAutoresizingMaskIntoConstraints = false
        let preferred = control.widthAnchor.constraint(equalToConstant: width)
        preferred.priority = NSLayoutConstraint.Priority(
            NSLayoutConstraint.Priority.defaultLow.rawValue + 1
        )
        // A pop-up's intrinsic width includes its complete selected title. That title is useful
        // room at the regular measure, not a second minimum: the closed control truncates it and
        // the menu still presents every choice in full. Keep the label column's readable floor
        // one point above both width claims.
        control.setContentCompressionResistancePriority(preferred.priority, for: .horizontal)
        preferred.isActive = true
    }

    /// A quiet push button in the app's flat style.
    static func button(
        _ title: String,
        target: AnyObject,
        action: Selector,
        localizes: Bool = true
    ) -> ThemedButton {
        let button = ThemedButton(
            title: localized(title, if: localizes),
            target: target,
            action: action
        )
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    private static func localized(_ text: String, if localizes: Bool) -> String {
        localizes ? L10n.string(text) : text
    }
}

// MARK: - Settings UI Defaults

enum SettingsUIDefaults {
    static let rowHeight: CGFloat = 44
    static let controlWidth: CGFloat = 220
    /// A field that holds a count — days, lines — sized for its digits rather than for a sentence.
    static let numberFieldWidth: CGFloat = 96
    static let wideSegmentedControlWidth: CGFloat = 380
    /// Three one- or two-word choices, such as Remote Access's Off / Plugged in / Always.
    static let compactSegmentedControlWidth: CGFloat = 260

    /// The narrowest a wrapping line in a row may be squeezed before it stops being words.
    /// Measured rather than chosen: under the System theme a subheading fits about four short
    /// words on a line at this width, which is the point where a sentence still reads as one.
    static let minimumTextWidth: CGFloat = SettingsAdaptiveControlMetrics.minimumTextWidth

    /// The one width every settings destination asks its pane for: the shared content canvas
    /// plus the halo gutter `SettingsUI.page` keeps clear on either side. Stated here so the
    /// pane, every page fixture and extension-provided settings agree without a per-page choice.
    static var pageWidth: CGFloat {
        SettingsPageCanvasLayout.width
    }
}

/// A small, fixed-size editor section using the same feature vocabulary as Settings. Dynamic
/// fields remain owned by their caller; hiding a schedule/policy row updates this stack too.
/// Data-sized lists should use a virtualized list page instead of appending unbounded fields.
@MainActor
final class SettingsFormSection: NSView {
    private let rows = NSStackView()

    init(title: String, symbol: String, accessibilityIdentifier: String? = nil) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = Design.Spacing.medium
        let feature = SettingsUI.feature(symbol: symbol, title: title, detail: [rows],
            isExpanded: true, accessibilityIdentifier: accessibilityIdentifier)
        let card = SettingsCard(rows: [feature])
        addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: topAnchor), card.bottomAnchor.constraint(equalTo: bottomAnchor),
            card.leadingAnchor.constraint(equalTo: leadingAnchor), card.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @discardableResult
    func addField(_ title: String?, control: NSView, preferredWidth: CGFloat? = nil) -> NSView {
        control.translatesAutoresizingMaskIntoConstraints = false
        if let title { control.setAccessibilityLabel(L10n.string(title)) }
        let row: NSView
        if control is NSScrollView || title == nil {
            let column = NSStackView(views: (title.map { [SettingsUI.caption($0) as NSView] } ?? []) + [control])
            column.orientation = .vertical
            column.alignment = .leading
            column.spacing = Design.Spacing.small
            control.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            row = column
        } else {
            if let preferredWidth {
                let width = control.widthAnchor.constraint(equalToConstant: preferredWidth)
                width.priority = .defaultLow
                width.isActive = true
            }
            row = SettingsUI.subrow(title: title ?? "", control: control)
        }
        rows.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        return row
    }
}
