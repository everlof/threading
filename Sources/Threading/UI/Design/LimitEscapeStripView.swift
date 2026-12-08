import AppKit

// MARK: - Limit Escape Strip

/// The offer over a session whose provider refused its turn for a spent usage limit: what
/// happened, one login to carry on under, and the way to be rid of the offer.
///
/// **One tap, and the button names its whole action.** `limit-recovery.md` makes the migrating
/// policies something a user arms in advance, because they type into somebody's session and spend
/// their quota with nobody watching; here the press *is* the watching, so there is no second
/// dialog to confirm what the button already says on its face — and no opt-in in front of it.
///
/// This is the actionable form of a pane notice: it spans the pane, pushes the conversation or
/// terminal beneath it, and keeps the refusal and its answers in one ribbon. It cannot belong to
/// the reply composer's retained layout — the ordinary provider-refusal path exits the agent and
/// hides that composer, which would leave this standing condition floating wherever the hidden
/// input happened to measure.
///
/// One direction, like `ScheduledMessageStripView`: the store is the truth, this draws what it is
/// handed, and both gestures are reported back as intentions.
final class LimitEscapeStripView: NSView, ThemedComponent, PointerClaiming {

    // MARK: - Offer

    /// What the strip says, already resolved by its owner. Not a `LimitEscapeSuggestion`, for the
    /// reason the scheduled strip's `Row` is not a `ScheduledMessage`: a view holding the model
    /// would have to decide which of its states are the user's business.
    struct Offer: Equatable {

        /// Who stopped this conversation, which decides the mark and the words.
        ///
        /// **The strip is shared and the mark is not.** `ThemedWarningMark` means "the provider
        /// stopped this and you cannot answer it"; a line the user drew is conduct, not weather,
        /// and wearing the triangle for it would teach the reader that the triangle is sometimes
        /// negotiable. Same surface, same geometry, same two offers — a different mark, a
        /// different sentence, and a Continue that says *Anyway*.
        ///
        /// Two of the three are the user's own line, and they are still separate: a custom limit
        /// is a statement about an account's spend that stands down for this turn of the window,
        /// and a curfew is a statement about one conversation's clock that is lifted or not at
        /// all. One button, three acts — see `continuePressed`.
        enum Source: Equatable {
            case provider
            case ownLimit
            case curfew
            /// What a company's own rule did about a refusal while nobody was asked: the move it
            /// made, or the login it waits for. A receipt, so it offers nothing but putting it
            /// away, and it wears neither the provider's triangle nor the conduct mark.
            case recovery
        }

        var source: Source = .provider

        /// The login the account button offers, named after the person. **Nil is the ordinary
        /// case for somebody with one login**, and it is not an empty strip: the wait offer needs
        /// no second account, so the row still stands and carries that alone.
        let accountName: String?

        /// That login's compact reading — `5h 12% · 7d 40%`. Nil where it reports no windows.
        let reading: String?

        /// Whether waiting for the window to reset is on the table. False only where the
        /// conversation has already been armed, so the strip does not offer what is already
        /// filed — the scheduled-message strip names that.
        let offersWaitForReset: Bool

        /// Provider-issued inventory on the refused login. The strip offers spending one only
        /// after the authoritative Usage service has reported at least one.
        let bankedResetCount: Int?

        /// When the refused account comes back, in the provider's own words. Nil where the
        /// provider refused without saying, and then the clause is simply absent.
        let resetHint: String?

        /// The whole of what a curfew has done to this session, already written by
        /// `CurfewReceiptWords.stripSentence` — the deadline, the wrap-up, each interrupt, and
        /// the honest clause where Threading cannot tell whether the session is working.
        ///
        /// A finished sentence rather than the parts, for the reason this struct is not a
        /// `LimitEscapeSuggestion`: assembling a ledger out of a state, a resolution and a clock
        /// is a judgement, and the view would be making it. Read only under `.curfew`.
        let curfewLine: String?

        /// What recovery did, already written by `LimitRecoveryReceipt`, for the reason
        /// `curfewLine` arrives whole. Read only under `.recovery`.
        let receiptLine: String?

        /// Whether that receipt is a wait rather than a move, which decides its mark.
        let receiptWaits: Bool

        /// Why the offer cannot be taken, when it cannot. It replaces the sentence and dims the
        /// buttons rather than naming a different login: another account is a *new* suggestion
        /// the user can press, not something to escalate to on their behalf.
        let problem: String?

        /// Which answer is being carried out, if either. Both controls dim while one runs, but
        /// only the pressed one reports it — see `LimitEscapeSuggestion.busy`.
        let busy: LimitEscapeAction?

        /// Whether either answer is in flight.
        var isBusy: Bool { busy != nil }

        init(
            source: Source = .provider,
            accountName: String? = nil,
            reading: String? = nil,
            offersWaitForReset: Bool = false,
            bankedResetCount: Int? = nil,
            resetHint: String? = nil,
            curfewLine: String? = nil,
            receiptLine: String? = nil,
            receiptWaits: Bool = false,
            problem: String? = nil,
            busy: LimitEscapeAction? = nil
        ) {
            self.source = source
            self.accountName = accountName
            self.reading = reading
            self.offersWaitForReset = offersWaitForReset
            self.bankedResetCount = bankedResetCount
            self.resetHint = resetHint
            self.curfewLine = curfewLine
            self.receiptLine = receiptLine
            self.receiptWaits = receiptWaits
            self.problem = problem
            self.busy = busy
        }

        /// Whether there is anything left to press.
        var offersContinuation: Bool { problem == nil }

        /// Whether a login is named, which is what decides if the account button is on the row
        /// at all. A refusal with nothing to move to keeps the wait offer and the sentence.
        var offersAccountEscape: Bool { accountName != nil }
        var offersBankedReset: Bool { (bankedResetCount ?? 0) > 0 }
    }

    // MARK: - Properties

    /// Take the offer: migrate this conversation and carry on under the named login.
    var onContinue: (() -> Void)?

    /// Take the other offer: stay on this login and pick the conversation up when its window
    /// resets. Reported as an intention like every other gesture here — answering the CLI's
    /// chooser and filing the continuation is `LimitRecoveryCoordinator`'s.
    var onWaitForReset: (() -> Void)?

    /// Spend one banked reset on this login, after the shared irreversible confirmation.
    var onUseBankedReset: (() -> Void)?

    /// Put the offer away until the next refusal.
    var onDismiss: (() -> Void)?

    /// Walk through a park by one of the user's own limits. Separate from `onContinue`, which
    /// migrates the conversation to another login: these are different acts, and a park's Continue
    /// keeps the session exactly where it is.
    var onContinueAnyway: (() -> Void)?

    /// End the curfew holding this session. Separate again from the park's answer: a park stands
    /// down for one turn of a usage window and the rule survives, while lifting a curfew ends the
    /// rule itself — "not tonight" rather than "just this once".
    var onLiftCurfew: (() -> Void)?

    /// The offer currently drawn, or nil while the strip has nothing to say.
    private(set) var offer: Offer?

    /// The button that takes the offer. Readable so a test presses the control the user presses
    /// rather than the closure behind it.
    var continueControl: ThemedButton { continueButton }

    /// The button that waits it out, readable for the same reason.
    var waitControl: ThemedButton { waitButton }
    var bankedResetControl: ThemedButton { bankedResetButton }

    /// The ✕.
    var dismissControl: ThemedIconButton { dismissButton }

    private let mark = ThemedWarningMark()

    /// The park's mark: the same glyph the sidebar row wears for conduct, for the same reason —
    /// a line the user drew is not weather.
    private let conductMark = NSImageView()

    /// A receipt's marks, one per kind so each holds its symbol once: a move, and a wait.
    private let movedMark = NSImageView()
    private let waitMark = NSImageView()
    private let messageLabel = NSTextField(labelWithString: "")
    private lazy var continueButton = ThemedButton(
        title: L10n.string("Continue"),
        target: self,
        action: #selector(continuePressed)
    )
    private lazy var waitButton = ThemedButton(
        title: LimitEscapeStripStrings.waitForReset,
        target: self,
        action: #selector(waitPressed)
    )
    private lazy var bankedResetButton = ThemedButton(
        title: LimitEscapeStripStrings.useBankedReset,
        target: self,
        action: #selector(bankedResetPressed)
    )
    private let immediateActions = NSStackView()
    /// Holds whichever of the two answers this refusal actually has. Structural only: it chooses
    /// no styling, and both of its members are themed controls.
    private let actions = NSStackView()

    /// The ribbon's pane-width closing rule. A rounded card inside the composer made this state
    /// look like queued content and, once the composer disappeared, like an arbitrary floating
    /// row. The edge-to-edge rule is what makes it pane chrome instead.
    private let separator = SeparatorView()
    private let contentAreaGuide = NSLayoutGuide()

    /// Keeps the answers clear of the ✕ — and is stood down when there is no ✕ on the row, so a
    /// curfew's Lift is not held back from an edge by a control that is not there. A hidden view
    /// outside a stack keeps its frame, and a guard measured against one reserves its width.
    private lazy var actionsBeforeDismiss = actions.trailingAnchor.constraint(
        lessThanOrEqualTo: dismissButton.leadingAnchor,
        constant: -Design.Spacing.small
    )

    private lazy var minimumHeightConstraint = heightAnchor.constraint(
        greaterThanOrEqualToConstant: LimitEscapeStripDefaults.rowHeight
    )
    private lazy var preferredHeightConstraint = heightAnchor.constraint(
        equalToConstant: LimitEscapeStripDefaults.rowHeight
    )
    private var appliedRowHeight: CGFloat?

    private lazy var dismissButton: ThemedIconButton = {
        let button = ThemedIconButton(
            symbolName: DesignSymbols.removeAttachment,
            accessibility: L10n.string("Dismiss this suggestion"),
            target: .inline
        )
        button.onPress = { [weak self] in self?.onDismiss?() }
        button.setAccessibilityIdentifier(LimitEscapeStripDefaults.dismissIdentifier)
        return button
    }()

    private let appEvents = AppEventObservations()

    // MARK: - Initialization

    init() {
        super.init(frame: .zero)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Public Methods

    /// Draws an offer, or nothing at all. A strip with nothing to say hides rather than standing
    /// as an empty plate over the conversation it belongs to.
    func setOffer(_ offer: Offer?) {
        guard offer != self.offer else { return }
        self.offer = offer

        guard let offer else {
            isHidden = true
            return
        }

        isHidden = false
        // The triangle is the provider's alone. Both of the user's own lines — a custom limit and
        // a curfew — wear the conduct mark instead.
        mark.isHidden = offer.source != .provider
        conductMark.isHidden = offer.source == .provider || offer.source == .recovery
        movedMark.isHidden = offer.source != .recovery || offer.receiptWaits
        waitMark.isHidden = offer.source != .recovery || !offer.receiptWaits
        messageLabel.stringValue = Self.sentence(for: offer)
        messageLabel.toolTip = messageLabel.stringValue
        for marking in [mark, conductMark, movedMark, waitMark] as [NSView] {
            marking.setAccessibilityLabel(Self.sentence(for: offer))
        }

        // **A standing state has the lift, not a wave-away.** The ✕ means "put this away until it
        // happens again", which is the right answer to a refusal that already happened and cannot
        // be undone. A curfew has not finished happening: it is holding the session *now*, and a
        // dismissal would hide the one sentence saying why nothing is being sent while leaving the
        // hold exactly where it was. The button beside it ends the thing itself, so there is
        // nothing left for a ✕ to mean here.
        dismissButton.isHidden = offer.source == .curfew
        actionsBeforeDismiss.isActive = !dismissButton.isHidden

        // The button keeps its title and its numbers when the offer cannot be taken, and is
        // dimmed instead of removed: what it would have done is still the clearest statement of
        // what the sentence beside it is about, and a control that leaves the row takes the
        // explanation's subject with it.
        //
        // Absence is different from refusal, and the two are drawn differently on purpose: a
        // login that *cannot be moved to* is dimmed with its reason, while a login that does not
        // exist is not a dimmed button with nothing behind it — it is simply not on the row.
        // A park always offers its Continue Anyway, and a curfew always offers its Lift, with or
        // without a second login to move to: the rule is the user's own, so walking through it —
        // or ending it — needs no destination.
        continueButton.isHidden = offer.source == .recovery
            || (offer.source == .provider && !offer.offersAccountEscape)
        if !continueButton.isHidden {
            continueButton.title = Self.actionTitle(for: offer)
            continueButton.isEnabled = offer.offersContinuation && !offer.isBusy
            continueButton.toolTip = continueButton.title
        }

        waitButton.isHidden = !offer.offersWaitForReset
        waitButton.isEnabled = offer.offersContinuation && !offer.isBusy
        waitButton.title = offer.busy == .waitForReset
            ? LimitEscapeStripStrings.waitingBusy
            : LimitEscapeStripStrings.waitForReset
        waitButton.toolTip = LimitEscapeStripStrings.waitToolTip

        bankedResetButton.isHidden = !offer.offersBankedReset
        bankedResetButton.isEnabled = offer.offersContinuation && !offer.isBusy
        if offer.busy == .useBankedReset {
            bankedResetButton.title = LimitEscapeStripStrings.usingBankedReset
        } else if let count = offer.bankedResetCount {
            bankedResetButton.title = L10n.format("Use Reset · %lld", Int64(count))
        } else {
            bankedResetButton.title = LimitEscapeStripStrings.useBankedReset
        }
        bankedResetButton.toolTip = LimitEscapeStripStrings.bankedResetToolTip
        configureActionLayout(twoRows: offer.offersBankedReset
            && (offer.offersAccountEscape || offer.offersWaitForReset))

        applyTheme()
    }

    // MARK: - Setup

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true

        // The same mark the sidebar row wears for this state, and for the same reason: a stop
        // nobody typed has a silhouette of its own, so it stays legible with the red removed.
        // Its label is the host's to set (`ThemedWarningMark`), which `setOffer` does.
        mark.severity = .negative
        mark.translatesAutoresizingMaskIntoConstraints = false

        // The condition and its answer are peers. The old caption/secondary treatment made the
        // state look like metadata attached to the much larger button, even though the button only
        // makes sense after the state has been read.
        messageLabel.applyFont(.control, in: .chrome)
        messageLabel.lineBreakMode = .byTruncatingTail
        messageLabel.usesSingleLineMode = true
        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        // The sentence is the flexible half: a narrow pane truncates the explanation rather than
        // squeezing the button that answers it, whose title is the whole action. A step below
        // the button's own, so which of the two gives way is decided rather than left to the
        // solver — `PaneNoticeView`'s rule, and the same number.
        messageLabel.setContentCompressionResistancePriority(
            LimitEscapeStripDefaults.sentencePriority,
            for: .horizontal
        )
        messageLabel.setContentHuggingPriority(
            .defaultHigh,
            for: .horizontal
        )

        for button in [continueButton, bankedResetButton, waitButton] {
            button.emphasis = .secondary
            button.translatesAutoresizingMaskIntoConstraints = false
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        continueButton.setAccessibilityIdentifier(LimitEscapeStripDefaults.continueIdentifier)
        waitButton.setAccessibilityIdentifier(LimitEscapeStripDefaults.waitIdentifier)
        bankedResetButton.setAccessibilityIdentifier(LimitEscapeStripDefaults.bankedResetIdentifier)

        // A stack rather than a constraint chain because every answer can be absent. A banked
        // reset makes a second action row instead of compressing three full verbs into one.
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = Design.Spacing.small
        actions.translatesAutoresizingMaskIntoConstraints = false
        actions.setContentHuggingPriority(.required, for: .horizontal)
        actions.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        immediateActions.orientation = .horizontal
        immediateActions.alignment = .centerY
        immediateActions.spacing = Design.Spacing.small
        configureActionLayout(twoRows: false)

        dismissButton.translatesAutoresizingMaskIntoConstraints = false

        conductMark.holdSymbol(
            RowConductDefaults.symbol,
            slot: Design.Size.inlineButtonGlyph
        )
        conductMark.imageScaling = .scaleProportionallyDown
        conductMark.translatesAutoresizingMaskIntoConstraints = false
        conductMark.isHidden = true
        conductMark.setAccessibilityElement(true)
        conductMark.setAccessibilityRole(.image)

        addSubview(conductMark)
        addSubview(mark)
        addSubview(messageLabel)
        addSubview(actions)
        addSubview(dismissButton)
        addSubview(separator)
        addLayoutGuide(contentAreaGuide)

        movedMark.holdSymbol(LimitEscapeStripDefaults.movedSymbol, slot: Design.Size.inlineButtonGlyph)
        waitMark.holdSymbol(LimitEscapeStripDefaults.waitSymbol, slot: Design.Size.inlineButtonGlyph)
        for receiptMark in [movedMark, waitMark] {
            receiptMark.imageScaling = .scaleProportionallyDown
            receiptMark.translatesAutoresizingMaskIntoConstraints = false
            receiptMark.isHidden = true
            receiptMark.setAccessibilityElement(true)
            receiptMark.setAccessibilityRole(.image)
            addSubview(receiptMark)
            // On the warning mark's spot, like the conduct mark: one mark is ever visible, and
            // the sentence beside it must not move between states.
            NSLayoutConstraint.activate([
                receiptMark.leadingAnchor.constraint(equalTo: mark.leadingAnchor),
                receiptMark.centerYAnchor.constraint(equalTo: mark.centerYAnchor),
                receiptMark.widthAnchor.constraint(equalToConstant: Design.Size.inlineButtonGlyph),
                receiptMark.heightAnchor.constraint(equalToConstant: Design.Size.inlineButtonGlyph)
            ])
        }

        preferredHeightConstraint.priority = .defaultLow

        NSLayoutConstraint.activate([
            minimumHeightConstraint,
            preferredHeightConstraint,

            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),

            // The closing rule is not part of the row's lower breathing room. Keeping the ink
            // centred above it is subtle in a one-pixel theme and visible in a heavier one.
            contentAreaGuide.topAnchor.constraint(equalTo: topAnchor),
            contentAreaGuide.bottomAnchor.constraint(equalTo: separator.topAnchor),
            contentAreaGuide.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentAreaGuide.trailingAnchor.constraint(equalTo: trailingAnchor),

            mark.leadingAnchor.constraint(
                equalTo: leadingAnchor,
                constant: LimitEscapeStripDefaults.contentInset
            ),
            mark.centerYAnchor.constraint(equalTo: contentAreaGuide.centerYAnchor),
            // Exactly on top of the warning mark: only one is ever visible, and two marks that
            // sat in different places would move the sentence beside them between the two states.
            conductMark.leadingAnchor.constraint(equalTo: mark.leadingAnchor),
            conductMark.centerYAnchor.constraint(equalTo: mark.centerYAnchor),
            conductMark.widthAnchor.constraint(equalToConstant: Design.Size.inlineButtonGlyph),
            conductMark.heightAnchor.constraint(equalToConstant: Design.Size.inlineButtonGlyph),

            messageLabel.leadingAnchor.constraint(
                equalTo: mark.trailingAnchor,
                constant: Design.Spacing.small
            ),
            messageLabel.centerYAnchor.constraint(equalTo: contentAreaGuide.centerYAnchor),

            actions.centerYAnchor.constraint(equalTo: contentAreaGuide.centerYAnchor),
            actions.leadingAnchor.constraint(
                equalTo: messageLabel.trailingAnchor,
                constant: Design.Spacing.medium
            ),
            actionsBeforeDismiss,
            // The row's own closing inset, which stands whether or not a ✕ is on it.
            actions.trailingAnchor.constraint(
                lessThanOrEqualTo: trailingAnchor,
                constant: -LimitEscapeStripDefaults.contentInset
            ),
            // The plate grows with its tallest member rather than clipping it: a material that
            // states a taller control height than the row's floor must not push the button
            // through the edge it is centred in.
            actions.topAnchor.constraint(
                greaterThanOrEqualTo: contentAreaGuide.topAnchor,
                constant: Design.Spacing.tight
            ),
            actions.bottomAnchor.constraint(
                lessThanOrEqualTo: contentAreaGuide.bottomAnchor,
                constant: -Design.Spacing.tight
            ),

            dismissButton.centerYAnchor.constraint(equalTo: contentAreaGuide.centerYAnchor),
            // Aligned by ink: a glyph button's frame carries its click target, and its edge is
            // not its mark — the rule `PaneNoticeView` states for the band above it.
            dismissButton.trailingAnchor.constraint(
                equalTo: trailingAnchor,
                constant: -(LimitEscapeStripDefaults.contentInset
                    - dismissButton.opticalHorizontalInset)
            )
        ])

        // The plate is a recorded surface and the labels are inked here, so a live theme switch
        // has to reach both halves.
        appEvents.observe(AppThemeDidChange.self) { [weak self] _ in self?.applyTheme() }
        appEvents.observe(AccessibilityDisplayOptionsDidChange.self) { [weak self] _ in
            self?.applyTheme()
        }
        applyTheme()

        setAccessibilityIdentifier(LimitEscapeStripDefaults.identifier)
    }

    // MARK: - Theme

    private func applyTheme() {
        // The pane-notice ground, not a rounded composer card. The surface behind this may be the
        // terminal's palette, which the app theme knows nothing about, so the ribbon has to own an
        // opaque pane-chrome ground and a closing rule.
        applySurface(fill: Design.Surface.background, radius: .fixed(0))
        let rowHeight = offer.map(LimitEscapeStripDefaults.rowHeight(for:))
            ?? LimitEscapeStripDefaults.rowHeight
        if appliedRowHeight != rowHeight {
            appliedRowHeight = rowHeight
            minimumHeightConstraint.constant = rowHeight
            preferredHeightConstraint.constant = rowHeight
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
        messageLabel.textColor = offer?.problem == nil
            ? Design.Text.label
            : Design.Status.warning
        // Inked here rather than at construction, like the sentence beside it: a theme switched
        // under a strip that is already standing has to reach the mark as well as the plate.
        conductMark.contentTintColor = Design.Text.secondary
        movedMark.contentTintColor = Design.Text.secondary
        waitMark.contentTintColor = Design.Text.secondary
    }

    // MARK: - Copy

    /// What the strip says: the state, and the provider's own words for when it lifts.
    ///
    /// The reset clause is quoted, never reformatted into the Mac's locale — `1:20pm
    /// (Europe/Rome)` is a wall clock in the *account's* zone with no date, and a strip that
    /// restated it as a local time would be inventing the half it does not know.
    private static func sentence(for offer: Offer) -> String {
        if let problem = offer.problem { return problem }
        // A curfew arrives with its whole ledger already written — the deadline, the wrap-up,
        // each interrupt — because only its owner can read a state against a clock. The fallback
        // is the bare fact, so a line that failed to arrive still says why the session is held
        // rather than leaving the plate blank.
        if offer.source == .curfew {
            return offer.curfewLine ?? L10n.string("Under a curfew")
        }
        if offer.source == .recovery {
            return offer.receiptLine ?? L10n.string("Limit reached")
        }
        guard let hint = offer.resetHint, !hint.isEmpty else {
            return offer.source == .ownLimit
                ? L10n.string("Held at your own limit")
                : L10n.string("Limit reached")
        }
        // Different words for a different fact. "Limit reached" is the provider's; a line of the
        // user's is one they can move, and the sentence says whose it is before it says when the
        // window comes back.
        return offer.source == .ownLimit
            ? L10n.format("Held at your own limit · resets %@", hint)
            : L10n.format("Limit reached · resets %@", hint)
    }

    private static func actionTitle(for offer: Offer) -> String {
        // **Lift**, and this one is not an exception being made: the rule is the user's own and
        // ending it is the ordinary way it ends. Same word as the menu row that does the same
        // thing, because here they really are one behaviour.
        if offer.source == .curfew { return L10n.string("Lift Curfew") }
        guard let accountName = offer.accountName else {
            // **Anyway**, and the word is load-bearing: this button walks through a rule the
            // reader wrote, so it has to read as an exception rather than as a resume.
            return offer.source == .ownLimit
                ? L10n.string("Continue Anyway")
                : L10n.string("Continue")
        }
        // Only when *this* button is what is running: a migration announced because somebody
        // pressed the one beside it would name a login change that is not happening.
        if offer.busy == .moveAccount { return L10n.string("Continuing…") }
        guard let reading = offer.reading, !reading.isEmpty else {
            return L10n.format("Continue as %@", accountName)
        }
        return L10n.format("Continue as %@ · %@", accountName, reading)
    }

    /// One sentence for a reader who cannot glance at it, carrying the state and every answer
    /// on the row — login and reading included, and the wait where it is offered.
    private static func spokenLabel(for offer: Offer) -> String {
        guard offer.offersContinuation else { return sentence(for: offer) }

        var parts = [sentence(for: offer)]
        // Asked the same way the button's own visibility is decided, so the spoken row and the
        // drawn row cannot disagree about what there is to press. A park's Continue Anyway and a
        // curfew's Lift stand with no login to name, and a reader who cannot glance at the strip
        // is owed them.
        if offer.source != .recovery,
           offer.offersAccountEscape || offer.source != .provider {
            parts.append(actionTitle(for: offer))
        }
        if offer.offersWaitForReset { parts.append(LimitEscapeStripStrings.waitToolTip) }
        if offer.offersBankedReset { parts.append(LimitEscapeStripStrings.bankedResetToolTip) }
        return parts.joined(separator: ". ")
    }

    // MARK: - Actions

    /// One button, three acts, chosen by whose line stopped this. A provider refusal's Continue
    /// moves the conversation to another login; a park's Continue Anyway leaves it exactly where
    /// it is and stands the user's own rule down for this turn of the window; a curfew's Lift
    /// ends the rule outright.
    @objc private func continuePressed() {
        switch offer?.source {
        case .curfew:
            onLiftCurfew?()
        case .ownLimit:
            onContinueAnyway?()
        case .recovery:
            // A receipt offers nothing to take; the button is not on its row.
            return
        case .provider, nil:
            onContinue?()
        }
    }

    @objc private func waitPressed() { onWaitForReset?() }

    @objc private func bankedResetPressed() { onUseBankedReset?() }

    private func configureActionLayout(twoRows: Bool) {
        for view in actions.arrangedSubviews {
            actions.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for view in immediateActions.arrangedSubviews {
            immediateActions.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        if twoRows {
            immediateActions.addArrangedSubview(bankedResetButton)
            immediateActions.addArrangedSubview(continueButton)
            actions.orientation = .vertical
            actions.alignment = .trailing
            actions.addArrangedSubview(immediateActions)
            actions.addArrangedSubview(waitButton)
        } else {
            actions.orientation = .horizontal
            actions.alignment = .centerY
            actions.addArrangedSubview(bankedResetButton)
            actions.addArrangedSubview(continueButton)
            actions.addArrangedSubview(waitButton)
        }
    }

    // MARK: - Pointer

    /// An opaque plate over a terminal or a transcript, both of which claim an I-beam over the
    /// whole of themselves. Saying so is what stops the two answers offering to select text that
    /// is behind the strip. See `PointerClaiming`.
    var restingPointer: NSCursor? { .arrow }

    override func resetCursorRects() {
        registerPointerClaims()
    }

    override func layout() {
        super.layout()
        refreshPointerClaims()
    }

    // MARK: - Accessibility

    /// A container rather than an element, like the scheduled strip beside it: the mark states
    /// the condition and the two controls state their own actions, so nothing here has to be
    /// reached *through* a summary.
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    override func accessibilityLabel() -> String? {
        guard let offer else { return L10n.string("Usage limit suggestion") }
        return Self.spokenLabel(for: offer)
    }
}

// MARK: - Limit Escape Strip Defaults

@MainActor
enum LimitEscapeStripDefaults {

    /// Pane-ribbon height, including the theme's authored separator weight. The limit condition
    /// is now pane chrome rather than one more queued row above a composer.
    static var rowHeight: CGFloat { PaneNoticeDefaults.bandHeight }

    static func rowHeight(for offer: LimitEscapeStripView.Offer) -> CGFloat {
        guard offer.offersBankedReset
                && (offer.offersAccountEscape || offer.offersWaitForReset) else { return rowHeight }
        return rowHeight + Design.Size.chipHeight + Design.Spacing.small
    }

    /// The same ink-to-edge distance as the pane's other standing-condition ribbon.
    static let contentInset: CGFloat = PaneNoticeDefaults.contentInset

    /// Below the controls', so a narrow column truncates the sentence rather than squashing the
    /// button that answers it. `PaneNoticeView`'s number, for the same reason it has one.
    static let sentencePriority = NSLayoutConstraint.Priority(249)

    static let identifier = "composer.limit-escape"

    /// A receipt's marks: a move between logins, and a wait for one to come back.
    static let movedSymbol = "arrow.left.arrow.right"
    static let waitSymbol = "clock"
    static let continueIdentifier = "composer.limit-escape.continue"
    static let waitIdentifier = "composer.limit-escape.wait"
    static let bankedResetIdentifier = "composer.limit-escape.banked-reset"
    static let dismissIdentifier = "composer.limit-escape.dismiss"
}

// MARK: - Strings

/// The wait offer's words.
///
/// **Imperative, and deliberately not the context menu's wording for the same behaviour.** The
/// two were identical at first, on the reasoning that two names for one behaviour reads as two
/// behaviours. That was wrong: a checkbox is a standing state and a button is an act performed
/// now, so the menu's "Continue at Reset" — correct as an option — turned into a mode name when
/// it appeared on a strip whose first two words are "Limit reached". It read as *switch the
/// setting on*, over a session where the setting could no longer change anything, rather than as
/// *do this to the refusal in front of you*.
///
/// The reset instant is not repeated on the button: it is already in the sentence beside it, and
/// two clocks on one row invite a comparison that means nothing. What the wait leads to is in the
/// tooltip and in the spoken label.
enum LimitEscapeStripStrings {

    static var waitForReset: String { L10n.string("Wait for Reset") }

    static var waitingBusy: String { L10n.string("Scheduling…") }

    static var useBankedReset: String { L10n.string("Use Reset") }

    static var usingBankedReset: String { L10n.string("Using Reset…") }

    static var waitToolTip: String {
        L10n.string("Stop here and continue when the usage window resets")
    }

    static var bankedResetToolTip: String {
        L10n.string("Spend one banked reset on this account")
    }
}
