import AppKit

/// GitHub gets a page of its own for the same reason Remote Access does: it is a setup flow
/// with live state, not a behavioural toggle. The page shows the whole credential chain the
/// broker resolves — the app connection the user can create here, the ambient `gh` and git
/// credential helper fallbacks, and what extensions actually get — so "why did that read work"
/// is answerable by looking at one screen.
final class GitHubPreferencesViewController: NSViewController {

    /// Probes are subprocesses, so their results are cached for the app's lifetime rather
    /// than per pane visit; the sources' own retry interval governs re-checks after a miss.
    private static let ghProbe = GhCLITokenSource(shellPath: AgentLauncher.loginShellPath)
    private static let gitProbe = GitCredentialHelperSource(
        shellPath: AgentLauncher.loginShellPath
    )

    // MARK: - Controls

    private let clientIDField = ThemedTextField()
    /// The connection's state in a word or two; the sentence under the row says what it means.
    private let connectionBadge = ThemedStatusBadge("", tone: .neutral)
    private let connectionButton = ThemedButton()
    private let cancelButton = ThemedButton()
    private var connectionStatus: NSTextField?
    /// The one-time code, on the row's second line while GitHub waits for it.
    private var connectionCode: NSTextField?

    private let openGitHubButton = ThemedButton()
    private let copyCodeButton = ThemedButton()

    private let ghBadge = ThemedStatusBadge(L10n.string("Checking…"), tone: .neutral)
    private let gitBadge = ThemedStatusBadge(L10n.string("Checking…"), tone: .neutral)

    private var copiedReset: DispatchWorkItem?

    // MARK: - Lifecycle

    override func loadView() {
        view = NSView()
        configureControls()
        buildPage()
        refresh()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
        probeFallbacks()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Construction

    private func configureControls() {
        clientIDField.applyFont(.body)
        clientIDField.placeholderString = L10n.string("Iv1.…")
        clientIDField.target = self
        clientIDField.action = #selector(clientIDChanged)
        SettingsUI.preferControlWidth(clientIDField)
        clientIDField.setAccessibilityIdentifier("settings.github.client-id")

        connectionBadge.setAccessibilityIdentifier("settings.github.status")

        connectionButton.target = self
        connectionButton.action = #selector(connectionAction)
        connectionButton.setAccessibilityIdentifier("settings.github.connect")

        cancelButton.title = L10n.string("Cancel")
        cancelButton.target = self
        cancelButton.action = #selector(cancelAuthorization)
        cancelButton.setAccessibilityIdentifier("settings.github.cancel")

        openGitHubButton.title = L10n.string("Open GitHub")
        openGitHubButton.target = self
        openGitHubButton.action = #selector(openVerification)
        openGitHubButton.setAccessibilityIdentifier("settings.github.open-verification")

        copyCodeButton.title = L10n.string("Copy Code")
        copyCodeButton.target = self
        copyCodeButton.action = #selector(copyUserCode)
        copyCodeButton.setAccessibilityIdentifier("settings.github.copy-code")

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(connectionStatusDidChange),
            name: GitHubAppConnection.statusDidChange,
            object: nil
        )
    }

    private func buildPage() {
        let page = SettingsUI.page(
            title: "GitHub",
            summary: "The credentials Threading reads GitHub with, best first.",
            sections: [
                SettingsUI.section(
                    "GitHub App",
                    appConnectionCard(),
                    help: SettingsUI.help(
                        "GitHub App",
                        "Extensions can ask Threading to read from GitHub — check runs today. "
                            + "Threading performs those reads itself with the best credential "
                            + "below; extensions never receive a token."
                    )
                ),
                SettingsUI.section(
                    "Command-Line Fallbacks",
                    SettingsCard(rows: [
                        SettingsUI.row(
                            title: "gh CLI",
                            subtitle: "Used when no app connection answers.",
                            control: ghBadge
                        ),
                        SettingsUI.row(
                            title: "Git credential helper",
                            subtitle: "The quiet fallback before reading anonymously.",
                            control: gitBadge
                        )
                    ]),
                    help: SettingsUI.help(
                        "Command-Line Fallbacks",
                        "The chain is tried top to bottom: the app connection, then gh, then the "
                            + "credential helper, then anonymously. Reads name which credential "
                            + "answered, so a private repository explains itself instead of "
                            + "failing namelessly."
                    )
                )
            ]
        )
        page.setAccessibilityIdentifier("settings.github.page")
        page.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: view.topAnchor),
            page.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            page.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
    }

    private func appConnectionCard() -> SettingsCard {
        SettingsCard(rows: [
            SettingsUI.row(
                title: "Client ID",
                subtitle: "From your GitHub App's settings page. No secret is needed.",
                help: SettingsUI.help(
                    "Client ID",
                    "From your GitHub App's settings page. Device-flow sign-in needs no client "
                        + "secret. Enable “Device flow” on the app, and install it on the "
                        + "repositories it should see."
                ),
                control: clientIDField
            ),
            // Already a card row with its own insets; wrapping it again set it in by another 12pt.
            connectionRow()
        ])
    }

    /// The connection as an ordinary row: its state a badge, what that means the line under it,
    /// and while GitHub waits, the one-time code on the line after that.
    private func connectionRow() -> NSView {
        let live = SettingsUI.liveRow(
            title: "Connection",
            help: SettingsUI.help(
                "Connection",
                "Brokered reads use the app connection before either fallback below. Manage or "
                    + "revoke it on GitHub under Settings ▸ Applications."
            ),
            control: SettingsUI.controlGroup([
                connectionBadge, copyCodeButton, openGitHubButton, cancelButton, connectionButton
            ])
        )
        // The one-time code is what the user carries to another surface: monospaced so the
        // characters are unambiguous, weighted so it reads as the row's subject.
        live.hint.applyFont(.code(weight: .semibold))
        live.hint.textColor = Design.Text.label
        live.hint.setAccessibilityIdentifier("settings.github.user-code")
        connectionStatus = live.status
        connectionCode = live.hint
        return live.row
    }

    // MARK: - State

    @objc private func connectionStatusDidChange(_ notification: Notification) {
        refresh()
    }

    private func refresh() {
        copiedReset?.cancel()
        copiedReset = nil

        let settings = AppSettings.shared
        if clientIDField.stringValue != settings.githubAppClientID,
           view.window?.firstResponder !== clientIDField.currentEditor() {
            clientIDField.stringValue = settings.githubAppClientID
        }

        let connection = GitHubAppConnection.shared
        cancelButton.isHidden = true
        connectionButton.isHidden = false
        setCode(nil)

        switch connection.status {
        case .disconnected:
            updateConnection(
                badge: L10n.string("Not connected"),
                tone: .neutral,
                detail: L10n.string(
                    "Connect to read private repositories with scopes you chose on GitHub."
                )
            )
            connectionButton.title = L10n.string("Connect GitHub…")
            connectionButton.isProminent = !settings.githubAppClientID.isEmpty
            connectionButton.isEnabled = true

        case .awaitingAuthorization(let userCode, _):
            updateConnection(
                badge: L10n.string("Waiting for GitHub"),
                tone: .caution,
                detail: L10n.string("Enter this code on GitHub to approve the connection.")
            )
            setCode(userCode)
            cancelButton.isHidden = false
            // The badge already says it is waiting; a disabled "Connecting…" beside it said it
            // twice.
            connectionButton.isHidden = true

        case .connected(let login):
            updateConnection(
                badge: L10n.string("Connected"),
                tone: .positive,
                detail: login.map { L10n.format("Signed in to GitHub as %@.", $0) }
                    ?? L10n.string("Brokered reads use this connection first.")
            )
            connectionButton.title = L10n.string("Disconnect")
            connectionButton.isProminent = false
            connectionButton.isEnabled = true

        case .failed(let message):
            updateConnection(
                badge: L10n.string("Couldn’t connect"),
                tone: .negative,
                detail: message
            )
            connectionButton.title = L10n.string("Try Again")
            connectionButton.isProminent = true
            connectionButton.isEnabled = true
        }
    }

    private func updateConnection(badge: String, tone: ThemedStatusBadge.Tone, detail: String) {
        connectionBadge.text = badge
        connectionBadge.tone = tone
        connectionStatus?.stringValue = detail
    }

    private func setCode(_ code: String?) {
        connectionCode?.stringValue = code ?? ""
        connectionCode?.isHidden = code == nil
        copyCodeButton.isHidden = code == nil
        openGitHubButton.isHidden = code == nil
        openGitHubButton.isProminent = code != nil
    }

    private func probeFallbacks() {
        Task { [weak self] in
            let ghToken = await Self.ghProbe.token()
            let gitToken = await Self.gitProbe.token()
            guard let self else { return }
            ghBadge.text = ghToken != nil ? L10n.string("Signed in") : L10n.string("Not signed in")
            ghBadge.tone = ghToken != nil ? .positive : .neutral
            gitBadge.text = gitToken != nil
                ? L10n.string("Has a credential")
                : L10n.string("No credential")
            gitBadge.tone = gitToken != nil ? .positive : .neutral
        }
    }

    // MARK: - Actions

    @objc private func clientIDChanged() {
        AppSettings.shared.githubAppClientID = clientIDField.stringValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
        refresh()
    }

    @objc private func connectionAction() {
        let connection = GitHubAppConnection.shared
        switch connection.status {
        case .connected:
            connection.disconnect()
        case .disconnected, .failed:
            clientIDChanged()
            connection.beginAuthorization(clientID: AppSettings.shared.githubAppClientID)
        case .awaitingAuthorization:
            break
        }
        refresh()
    }

    @objc private func cancelAuthorization() {
        GitHubAppConnection.shared.cancelAuthorization()
        refresh()
    }

    @objc private func openVerification() {
        guard case .awaitingAuthorization(_, let url) =
                GitHubAppConnection.shared.status else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func copyUserCode() {
        guard case .awaitingAuthorization(let code, _) =
                GitHubAppConnection.shared.status else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        copyCodeButton.title = L10n.string("Copied")
        let reset = DispatchWorkItem { [weak self] in
            self?.copyCodeButton.title = L10n.string("Copy Code")
        }
        copiedReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: reset)
    }
}
