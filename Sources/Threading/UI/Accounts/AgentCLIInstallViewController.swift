import AppKit

/// Resolves publisher metadata before offering an exact version. Only Install downloads the
/// executable. Cancel during discovery or staging leaves the active receipt intact.
@MainActor
final class AgentCLIInstallViewController: NSViewController {
    enum Phase: Equatable {
        case checking, ready, running
        case releaseFailed(message: String)
        case installed(path: String)
        case failed(message: String)
    }
    typealias Install = @Sendable (ManagedAgentRelease) async throws -> String
    typealias ResolveRelease = @Sendable (AgentKind) async throws -> ManagedAgentRelease

    let kind: AgentKind
    private(set) var phase: Phase = .ready { didSet { renderState() } }
    var onFinish: ((Bool) -> Void)?
    private let install: Install
    private let resolveRelease: ResolveRelease?
    private let isRecovery: Bool
    private(set) var release: ManagedAgentRelease
    private let runtimes: ManagedAgentRuntimeStore
    private let availability: AgentCLIAvailability
    private var task: Task<Void, Never>?
    private let statusLabel = SettingsUI.note("")
    private let detailLabel = SettingsUI.note("")
    private let primaryButton = ThemedButton(title: "", target: nil, action: nil)
    private let closeButton = ThemedButton(title: "", target: nil, action: nil)

    init(kind: AgentKind, availability: AgentCLIAvailability = .shared,
         runtimes: ManagedAgentRuntimeStore = AgentLocalLaunch.store ?? .local,
         release: ManagedAgentRelease? = nil,
         isRecovery: Bool = false,
         resolveRelease: ResolveRelease? = nil,
         install: Install? = nil) {
        self.kind = kind
        self.availability = availability
        self.runtimes = runtimes
        self.release = release ?? ManagedAgentCatalog.release(for: kind)
        self.resolveRelease = resolveRelease
        self.isRecovery = isRecovery
        self.install = install ?? { release in
            try await ManagedAgentInstaller(store: runtimes).install(release)
            return runtimes.selection(for: release.kind).executable
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { task?.cancel() }

    @discardableResult
    static func present(_ kind: AgentKind, from presenter: NSViewController,
                        release: ManagedAgentRelease? = nil,
                        isRecovery: Bool = false,
                        onFinish: ((Bool) -> Void)? = nil) -> AgentCLIInstallViewController {
        let resolver: ResolveRelease?
        if release == nil && ManagedAgentReleaseResolver.usesIndependentCatalog(kind) {
            resolver = { kind in try await ManagedAgentReleaseResolver().latest(for: kind) }
        } else {
            resolver = nil
        }
        let sheet = AgentCLIInstallViewController(kind: kind, release: release, isRecovery: isRecovery,
                                                  resolveRelease: resolver)
        return present(sheet, from: presenter, onFinish: onFinish)
    }

    @discardableResult
    static func present(_ sheet: AgentCLIInstallViewController, from presenter: NSViewController,
                        onFinish: ((Bool) -> Void)? = nil) -> AgentCLIInstallViewController {
        sheet.onFinish = { [weak presenter, weak sheet] installed in
            if let presenter, let sheet { presenter.dismiss(sheet) }
            onFinish?(installed)
        }
        presenter.presentAsSheet(sheet)
        return sheet
    }

    override func loadView() {
        let surface = ThemedSurfaceView()
        surface.frame = NSRect(x: 0, y: 0, width: AgentCLIInstallLayout.width,
                               height: AgentCLIInstallLayout.minimumHeight)
        surface.applySurface(fill: Design.Surface.elevated, radius: .fixed(0))
        view = surface
        let title = SettingsUI.note(isRecovery ? L10n.format("Restore %@", kind.displayName)
                                    : L10n.format("Install %@", kind.displayName), localizes: false)
        title.applyFont(.heading)
        title.textColor = Design.Text.label
        let detail = detailLabel
        let location = SettingsUI.note(
            runtimes.providerRoot(kind).path, localizes: false
        )
        location.applyFont(.code())
        location.isSelectable = true
        statusLabel.isSelectable = true
        statusLabel.setAccessibilityIdentifier("agent-cli-install.status")
        primaryButton.target = self
        primaryButton.action = #selector(installClicked)
        primaryButton.isProminent = true
        primaryButton.keyEquivalent = "\r"
        primaryButton.setAccessibilityIdentifier("agent-cli-install.primary")
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.keyEquivalent = "\u{1b}"
        closeButton.setAccessibilityIdentifier("agent-cli-install.close")
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [closeButton, spacer, primaryButton])
        footer.orientation = .horizontal
        footer.spacing = Design.Spacing.small
        let stack = NSStackView(views: [title, detail, location, statusLabel, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.large
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: Design.Spacing.large),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -Design.Spacing.large),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Design.Spacing.large),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Design.Spacing.large),
            view.widthAnchor.constraint(equalToConstant: AgentCLIInstallLayout.width)
        ])
        for row in [detail, location, statusLabel, footer] {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        renderState()
        if resolveRelease != nil { checkRelease() }
    }

    override func cancelOperation(_ sender: Any?) { closeClicked() }

    private func renderState() {
        guard isViewLoaded else { return }
        primaryButton.isEnabled = phase != .running && phase != .checking
        closeButton.title = L10n.string("Cancel")
        detailLabel.stringValue = L10n.format(
            "Threading will download and verify %@ %@ from its publisher. Your logins and conversations are preserved.",
            kind.displayName, release.version
        )
        if isRecovery {
            detailLabel.stringValue = L10n.format(
                "Restore %@ %@, the version tested with this app. Your logins and conversations are preserved. You can review an issue report afterwards.",
                kind.displayName, release.version
            )
        }
        switch phase {
        case .checking, .releaseFailed:
            detailLabel.stringValue = L10n.format("Checking the latest supported release of %@.", kind.displayName)
            if case .releaseFailed(let message) = phase {
                statusLabel.stringValue = message
                primaryButton.title = L10n.string("Try Again")
            } else {
                statusLabel.stringValue = L10n.string("Checking…")
                primaryButton.title = L10n.string("Checking…")
            }
        case .ready:
            statusLabel.stringValue = release.supportsCurrentSystem
                ? L10n.string("Managed by Threading. No global Node.js or npm installation is required.")
                : release.systemRequirement
            primaryButton.isEnabled = release.supportsCurrentSystem
            primaryButton.title = isRecovery ? L10n.string("Restore") : L10n.string("Install")
        case .running:
            statusLabel.stringValue = L10n.string("Downloading, verifying and checking the agent…")
            primaryButton.title = L10n.string("Installing…")
        case .installed:
            statusLabel.stringValue = L10n.string("Installation verified. New chats will use this version.")
            primaryButton.title = L10n.string("Done")
            closeButton.title = L10n.string("Close")
        case .failed(let message):
            statusLabel.stringValue = message
            primaryButton.title = L10n.string("Try Again")
        }
    }

    @objc private func installClicked() {
        if case .installed = phase { onFinish?(true); return }
        if case .releaseFailed = phase { checkRelease(); return }
        guard task == nil else { return }
        phase = .running
        let install = self.install
        let release = self.release
        task = Task { [weak self] in
            do {
                let path = try await install(release)
                guard !Task.isCancelled, let self else { return }
                phase = .installed(path: path)
                availability.refresh()
            } catch {
                guard !Task.isCancelled, let self else { return }
                phase = .failed(message: error.localizedDescription)
            }
            self?.task = nil
        }
    }

    private func checkRelease() {
        guard task == nil, let resolveRelease else { return }
        phase = .checking
        let kind = self.kind
        task = Task { [weak self] in
            do {
                let release = try await resolveRelease(kind)
                guard !Task.isCancelled, let self else { return }
                self.release = release
                phase = .ready
            } catch {
                guard !Task.isCancelled, let self else { return }
                let message = (error as? AgentCLIUpdateFailure.Reason)?.terminalDescription
                    ?? error.localizedDescription
                phase = .releaseFailed(message: message)
            }
            self?.task = nil
        }
    }

    @objc private func closeClicked() {
        task?.cancel()
        task = nil
        if case .installed = phase { onFinish?(true) }
        else { onFinish?(false) }
    }

    var primaryTitleForTesting: String? { primaryButton.title }
    var statusForTesting: String { statusLabel.stringValue }
    func setPhaseForTesting(_ phase: Phase) { self.phase = phase }
    func startForTesting() { installClicked() }
}

enum AgentCLIInstallLayout {
    static let width: CGFloat = 560
    static let minimumHeight: CGFloat = 260
}
