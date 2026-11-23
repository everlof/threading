import AppKit

/// Shows what a session is doing: a spinner while it works, a mark when it wants the user, and
/// nothing otherwise.
///
/// Running-versus-dormant is conveyed by the row's text colour rather than a permanent dot,
/// so the indicator is reserved for states that actually warrant attention.
///
/// **The accent is kept for the marks that want the user.** It means "this session wants you"
/// in the sidebar — the reason the Info panel draws running processes in the positive role — so
/// work that needs nobody does not wear it: the working spinner and the background-work dot
/// take the theme's secondary ink. A list of four agents at work drew four accent spinners,
/// and the one session waiting on an answer was the fifth accent mark among them.
///
/// **The two dots are ranked by what they cost.** A session blocked on a question has stopped
/// until it is answered, so it takes the filled warning dot; one that merely finished off screen
/// is unread, not stuck, so it takes a hollow accent ring. Filled-versus-hollow carries the
/// distinction on its own, which is what keeps it legible under Differentiate Without Colour.
///
/// **A stop the user cannot answer leaves that ranking entirely** and takes a triangle. A session
/// refused for a spent usage limit is not waiting on anybody: no dot fits it, and the state it
/// used to wear instead — a spinner, because no hook fires for a refused turn — said the opposite
/// of what had happened for as long as the session was left alone. See
/// [`limit-recovery.md`](../../../../docs/architecture/limit-recovery.md).
final class SessionStatusIndicator: NSView {

    // MARK: - Properties

    /// The layer-backed spinner exists only after this session has actually worked or loaded.
    ///
    /// Most stored sessions are idle when the sidebar first mounts. `ThemedSpinner` owns a
    /// shape layer, a theme observer and an accessibility-display observer, so constructing one
    /// for every visible idle row made an invisible working state part of cold launch.
    private var spinner: ThemedSpinner?
    private let attentionDot = NSView()
    private lazy var attentionDotWidth = attentionDot.widthAnchor.constraint(
        equalToConstant: StatusIndicatorDefaults.finishedDotSize
    )
    private lazy var attentionDotHeight = attentionDot.heightAnchor.constraint(
        equalToConstant: StatusIndicatorDefaults.finishedDotSize
    )
    private let limitMark = ThemedWarningMark()

    /// A ground the containing row paints over the sidebar surface.
    ///
    /// Status colours are meaningful on the ordinary row, but an emphasized selection replaces
    /// that ground with the accent itself. The marks keep their distinct silhouettes and take the
    /// selection's legible ink while they are inside it.
    var hostGround: InkSource? {
        didSet {
            guard hostGround != oldValue else { return }
            spinner?.hostGround = hostGround
            limitMark.hostGround = hostGround
            applyDotSurface()
        }
    }

    /// Which of the two marks the dot is currently drawn as.
    private enum DotStyle {
        /// The prompt is ready but autonomous work can still speak again.
        case background
        /// A turn stopped on a question: filled, in the warning role.
        case blocked
        /// A turn that ended unseen: a hollow accent ring.
        case unread
    }

    /// Held rather than derived at draw time, because the appearance can change under a mark
    /// that is already showing and the surface has to be laid down again for the new theme.
    private var dotStyle: DotStyle = .unread

    /// Rows are reconfigured far more often than their state changes, so repeated updates
    /// for the same state are ignored — otherwise the dot's entrance would replay.
    private var currentState: (activity: SessionActivity, isLoading: Bool)?

    // MARK: - Initialization

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: StatusIndicatorDefaults.size, height: StatusIndicatorDefaults.size)
    }

    // MARK: - Setup

    private func setupViews() {
        applyDotSurface()
        attentionDot.isHidden = true
        attentionDot.translatesAutoresizingMaskIntoConstraints = false
        attentionDot.setAccessibilityElement(true)
        attentionDot.setAccessibilityRole(.staticText)
        attentionDot.setAccessibilityLabel(L10n.string("Session needs attention"))

        limitMark.isHidden = true
        limitMark.translatesAutoresizingMaskIntoConstraints = false
        limitMark.setAccessibilityLabel(L10n.string("Session stopped at its usage limit"))

        addSubview(attentionDot)
        addSubview(limitMark)

        NSLayoutConstraint.activate([
            attentionDot.centerXAnchor.constraint(equalTo: centerXAnchor),
            attentionDot.centerYAnchor.constraint(equalTo: centerYAnchor),
            attentionDotWidth,
            attentionDotHeight,

            limitMark.centerXAnchor.constraint(equalTo: centerXAnchor),
            limitMark.centerYAnchor.constraint(equalTo: centerYAnchor),
            limitMark.widthAnchor.constraint(equalToConstant: StatusIndicatorDefaults.size),
            limitMark.heightAnchor.constraint(equalToConstant: StatusIndicatorDefaults.size)
        ])
    }

    // MARK: - Public Methods

    func update(for activity: SessionActivity, isLoading: Bool = false) {
        if let currentState,
           currentState.activity == activity,
           currentState.isLoading == isLoading {
            return
        }
        let isFirstUpdate = currentState == nil
        currentState = (activity, isLoading)

        // Session activation is separate from agent activity: a dormant conversation can still
        // be resolving the checkout summary needed by its chrome. The same themed spinner says
        // "work is pending" without adding a second competing status glyph to the row.
        if isLoading {
            attentionDot.isHidden = true
            limitMark.isHidden = true
            let spinner = ensureSpinner()
            spinner.setAccessibilityLabel(L10n.string("Loading session"))
            spinner.isAnimating = true
            return
        }

        spinner?.setAccessibilityLabel(L10n.string("Session working"))
        limitMark.isHidden = activity != .limitReached

        switch activity {
        case .working:
            attentionDot.isHidden = true
            let spinner = ensureSpinner()
            spinner.isAnimating = true

        case .readyWithBackgroundWork:
            spinner?.isAnimating = false
            dotStyle = .background
            attentionDot.setAccessibilityLabel(
                L10n.string("Ready for input; background work running")
            )
            applyDotSurface()
            showAttentionDot(animated: !isFirstUpdate)

        case .limitReached:
            // No fade. The other two marks are faded in because they mean something *just*
            // happened and the eye should catch it; this one is read minutes or hours later,
            // when the user comes back wondering why a session went quiet.
            spinner?.isAnimating = false
            attentionDot.isHidden = true
            limitMark.alphaValue = 1

        case .awaitingUser, .needsAttention:
            spinner?.isAnimating = false
            dotStyle = activity == .awaitingUser ? .blocked : .unread
            attentionDot.setAccessibilityLabel(
                activity == .awaitingUser
                    ? "Session waiting for an answer"
                    : "Session needs attention"
            )
            applyDotSurface()
            // Faded in rather than snapped, so a session finishing catches the eye —
            // except on first configure, where the state is old news.
            showAttentionDot(animated: !isFirstUpdate)

        case .idle, .dormant:
            spinner?.isAnimating = false
            attentionDot.isHidden = true
        }
    }

    // MARK: - Private Methods

    /// Materializes the one expensive status mark only for states that can draw it. The spinner
    /// remains a sibling overlay just as before; attention and limit states hide it by stopping
    /// its animation.
    private func ensureSpinner() -> ThemedSpinner {
        if let spinner { return spinner }

        let spinner = ThemedSpinner()
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.setAccessibilityLabel(L10n.string("Session working"))
        spinner.restingInk = .secondary
        spinner.hostGround = hostGround
        addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            spinner.widthAnchor.constraint(equalToConstant: StatusIndicatorDefaults.spinnerSize),
            spinner.heightAnchor.constraint(equalToConstant: StatusIndicatorDefaults.spinnerSize)
        ])
        self.spinner = spinner
        return spinner
    }

    /// Through `applySurface` rather than straight onto the layer: a `cgColor` resolves once,
    /// and the mark would keep the previous theme's colour until the session changed state.
    private func applyDotSurface() {
        let size = switch dotStyle {
        case .background: StatusIndicatorDefaults.backgroundDotSize
        case .blocked: StatusIndicatorDefaults.dotSize
        case .unread: StatusIndicatorDefaults.finishedDotSize
        }
        attentionDotWidth.constant = size
        attentionDotHeight.constant = size
        let radius = SurfaceRadius.fixed(size / 2)
        let hostInk = hostGround?.ink.label

        switch dotStyle {
        case .background:
            attentionDot.applySurface(
                fill: hostInk ?? Design.Text.secondary,
                radius: radius
            )
        case .blocked:
            attentionDot.applySurface(
                fill: hostInk ?? Design.Status.warning,
                radius: radius
            )
        case .unread:
            attentionDot.applySurface(
                fill: .clear,
                radius: radius,
                border: hostInk ?? Design.Surface.accent
            )
        }
    }

    private func showAttentionDot(animated: Bool) {
        attentionDot.isHidden = false

        guard animated else {
            attentionDot.alphaValue = 1
            return
        }

        attentionDot.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Design.Motion.standard
            attentionDot.animator().alphaValue = 1
        }
    }

    /// The dot's colour is set on its layer, which does not track appearance changes the
    /// way an `NSColor`-backed view would, so it is refreshed here.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyDotSurface()
    }
}
