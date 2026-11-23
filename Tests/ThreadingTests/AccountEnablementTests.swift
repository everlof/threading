import AppKit
import XCTest
@testable import Threading

/// Switching a login off.
///
/// An account is discovered from a config directory, so it cannot be deleted from inside the
/// app — turning it off is how a user with five logins stops being asked about four of them.
/// What that must *not* do is lose anything: the directory stays, the conversations stay, and a
/// session already running on the account still resolves to it.
@MainActor
final class AccountEnablementTests: XCTestCase {

    private var suiteName = ""
    private var defaults: UserDefaults!
    private var store: AccountPreferencesStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suiteName = "AccountEnablementTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        store = AccountPreferencesStore(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    // MARK: - Stored State

    func testAnUntouchedAccountIsOn() {
        XCTAssertTrue(store.isEnabled(.init(provider: .claude, handle: .standard)))
    }

    func testSwitchingOffPersistsAndSwitchingBackOnLeavesNothingBehind() throws {
        let id = AccountID(provider: .claude, handle: .named("claude-work"))

        store.setEnabled(false, for: id)
        XCTAssertFalse(store.isEnabled(id))

        let reloaded = AccountPreferencesStore(defaults: defaults)
        XCTAssertFalse(reloaded.isEnabled(id), "the switch did not survive a relaunch")

        // Enabling clears the flag rather than storing `false`, so a re-enabled account and one
        // nobody ever touched are the same stored value — and the entry goes away entirely.
        reloaded.setEnabled(true, for: id)
        XCTAssertTrue(reloaded.isEnabled(id))
        XCTAssertEqual(reloaded.preference(for: id), AccountPreference())
    }

    /// The switch is one of several things stored per account, and it must not take the
    /// presentation choices with it in either direction.
    func testTheSwitchAndThePresentationAreIndependent() {
        let id = AccountID(provider: .codex, handle: .named("codex-alt"))

        store.setEmoji("🌀", for: id)
        store.setDisplayNameOverride("Night Shift", for: id)
        store.setEnabled(false, for: id)

        XCTAssertEqual(store.emoji(for: id), "🌀")
        XCTAssertEqual(store.displayNameOverride(for: id), "Night Shift")

        // Restore Name & Icon is about presentation and says nothing about whether the account
        // is in use.
        store.clearPresentation(for: id)
        XCTAssertNil(store.emoji(for: id))
        XCTAssertNil(store.displayNameOverride(for: id))
        XCTAssertFalse(
            store.isEnabled(id),
            "restoring the name and icon quietly put a switched-off login back in use"
        )
    }

    func testThePresentationRestoreNamesExactlyWhatItChanges() {
        XCTAssertEqual(
            AccountsPreferencesStrings.restorePresentationButton,
            "Restore Appearance"
        )
        XCTAssertFalse(
            AccountsPreferencesStrings.restorePresentationButton.localizedCaseInsensitiveContains(
                "reset"
            ),
            "the account action can still be mistaken for resetting usage limits"
        )
    }

    /// A field action fires on Return. Closing Settings is a different exit path, and used to
    /// remove the virtual row before that action ran, leaving the discovered name to return when
    /// the page reopened.
    func testClosingSettingsSettlesTheAccountNameBeingEdited() throws {
        let account = AgentAccount(
            provider: .codex,
            handle: .named("codex-rinda"),
            configPath: "/tmp/codex-rinda",
            displayName: "openai-01@rinda.ventures"
        )
        let controller = AccountsPreferencesViewController(
            accountsProvider: { [account] in [account] },
            limitSettings: CustomLimitSettings(defaults: defaults),
            accountStore: store
        )
        let page = controller.view
        controller.viewWillAppear()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 700),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let host = try XCTUnwrap(window.contentView)
        page.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: host.topAnchor),
            page.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            page.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: host.trailingAnchor)
        ])
        host.layoutSubtreeIfNeeded()

        let field = try XCTUnwrap(
            descendants(in: page)
                .compactMap { $0 as? ThemedTextField }
                .first { $0.stringValue == account.displayName },
            "the virtualized account row did not materialize its name field"
        )
        controller.controlTextDidBeginEditing(Notification(
            name: NSControl.textDidBeginEditingNotification,
            object: field
        ))
        field.stringValue = "Rinda Work"

        controller.viewWillDisappear()

        let reopened = AccountPreferencesStore(defaults: defaults)
        XCTAssertEqual(
            reopened.displayNameOverride(for: account.id),
            "Rinda Work",
            "closing Settings discarded the active account-name edit"
        )
        withExtendedLifetime(window) {}
    }

    // MARK: - Removing From Threading

    func testRemovingPersistsAndPuttingBackLeavesNothingBehind() {
        let id = AccountID(provider: .claude, handle: .named("claude-old"))
        XCTAssertFalse(store.isRemoved(id))

        XCTAssertTrue(store.setRemoved(true, for: id))
        XCTAssertTrue(AccountPreferencesStore(defaults: defaults).isRemoved(id), "lost on relaunch")

        XCTAssertTrue(store.setRemoved(false, for: id))
        XCTAssertEqual(store.preference(for: id), AccountPreference())
    }

    /// Removing is not a stronger switch that forgets the weaker one: a login put back comes
    /// back exactly as it was, switched off included, and its presentation survives the trip.
    func testPuttingBackRestoresTheSwitchAndThePresentation() {
        let id = AccountID(provider: .codex, handle: .named("codex-night"))
        store.setEnabled(false, for: id)
        store.setDisplayNameOverride("Night Shift", for: id)

        store.setRemoved(true, for: id)
        store.clearPresentation(for: id)
        XCTAssertTrue(store.isRemoved(id), "restoring the appearance put a removed login back")
        store.setDisplayNameOverride("Night Shift", for: id)
        store.setRemoved(false, for: id)

        XCTAssertFalse(store.isEnabled(id))
        XCTAssertEqual(store.displayNameOverride(for: id), "Night Shift")
    }

    func testARemovedLoginIsNeverOfferedOrPreferred() {
        let removed = AgentAccount(
            provider: .claude,
            handle: .standard,
            configPath: "/tmp/claude",
            isRemoved: true
        )
        let other = account(handle: .named("claude-work"), isEnabled: true)

        XCTAssertFalse(removed.isEnabled)
        XCTAssertEqual(AgentAccountDiscovery.preferred(among: [removed, other])?.handle, other.handle)
    }

    func testSettingsMovesARemovedLoginToItsOwnCardAndPutBackUndoesIt() throws {
        let work = AgentAccount(
            provider: .claude,
            handle: .named("claude-work"),
            configPath: "/tmp/claude-work",
            displayName: "Work"
        )
        let old = AgentAccount(
            provider: .claude,
            handle: .named("claude-old"),
            configPath: "/tmp/claude-old",
            displayName: "Old"
        )
        let store = store!
        // What discovery answers: every login, each carrying the store's verdict on it.
        let discovered = { [work, old] in
            [work, old].map {
                AgentAccount(
                    provider: $0.provider,
                    handle: $0.handle,
                    configPath: $0.configPath,
                    displayName: $0.displayName,
                    isRemoved: store.isRemoved($0.id)
                )
            }
        }
        let controller = AccountsPreferencesViewController(
            accountsProvider: discovered,
            limitSettings: CustomLimitSettings(defaults: defaults),
            accountStore: store
        )
        let page = controller.view
        controller.viewWillAppear()
        // The width Settings gives every page, so the four row actions are measured where they
        // have to fit.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: SettingsUIDefaults.pageWidth, height: 1_400),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let host = try XCTUnwrap(window.contentView)
        page.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: host.topAnchor),
            page.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            page.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: host.trailingAnchor)
        ])
        host.layoutSubtreeIfNeeded()
        let rowsBefore = controller.virtualRowCountForTesting
        let rowActions = [
            "Appearance…",
            AccountsPreferencesStrings.restorePresentationButton,
            AccountsPreferencesStrings.reconnectButton,
            AccountsPreferencesStrings.removeButton
        ]
        for title in rowActions {
            let action = try XCTUnwrap(
                descendants(in: page).compactMap { $0 as? ThemedButton }
                    .first { $0.accessibilityTitle() == L10n.string(title) },
                "no \(title) on the account row"
            )
            let frame = action.convert(action.bounds, to: host)
            XCTAssertLessThanOrEqual(frame.maxX, host.bounds.maxX, "\(title) runs off the page")
            XCTAssertGreaterThan(frame.width, 0)
        }
        XCTAssertNil(button("accounts.put-back.\(old.id.rawValue)", in: page), "nothing removed yet")

        let remove = try XCTUnwrap(button("accounts.remove.\(old.id.rawValue)", in: page))
        XCTAssertEqual(remove.accessibilityTitle(), AccountsPreferencesStrings.removeButton)
        remove.performClick()
        host.layoutSubtreeIfNeeded()

        XCTAssertTrue(store.isRemoved(old.id))
        XCTAssertFalse(store.isRemoved(work.id))
        XCTAssertNil(button("accounts.remove.\(old.id.rawValue)", in: page), "it left the account card")
        XCTAssertNotNil(button("accounts.remove.\(work.id.rawValue)", in: page))
        try renderForReview(host, named: "accounts-removed-card")

        let putBack = try XCTUnwrap(
            button("accounts.put-back.\(old.id.rawValue)", in: page),
            "the way back stands on the page that removed it"
        )
        putBack.performClick()
        host.layoutSubtreeIfNeeded()

        XCTAssertFalse(store.isRemoved(old.id))
        XCTAssertEqual(controller.virtualRowCountForTesting, rowsBefore)
        withExtendedLifetime(window) {}
    }

    /// Writes the page where `THREADING_RENDER_OUT` points, for the eye; nothing when it is unset.
    private func renderForReview(_ view: NSView, named name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"],
              !directory.isEmpty,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        view.cacheDisplay(in: view.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(
            to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png")
        )
    }

    private func button(_ identifier: String, in view: NSView) -> ThemedButton? {
        descendants(in: view)
            .compactMap { $0 as? ThemedButton }
            .first { $0.accessibilityIdentifier() == identifier }
    }

    func testHiddenModelsPersistAndStayScopedToOneLogin() {
        let work = AccountID(provider: .codex, handle: .named("codex-work"))
        let personal = AccountID(provider: .codex, handle: .standard)

        store.setModel("gpt-5.6-terra", hidden: true, for: work)

        let reloaded = AccountPreferencesStore(defaults: defaults)
        XCTAssertEqual(reloaded.hiddenModelIDs(for: work), ["gpt-5.6-terra"])
        XCTAssertTrue(reloaded.hiddenModelIDs(for: personal).isEmpty)
    }

    func testShowingAllModelsLeavesOtherAccountChoicesAlone() {
        let id = AccountID(provider: .codex, handle: .named("codex-work"))
        store.setEmoji("🌀", for: id)
        store.setEnabled(false, for: id)
        store.setModel("gpt-5.6-terra", hidden: true, for: id)

        store.showAllModels(for: id)

        XCTAssertTrue(store.hiddenModelIDs(for: id).isEmpty)
        XCTAssertEqual(store.emoji(for: id), "🌀")
        XCTAssertFalse(store.isEnabled(id))
    }

    func testNewSessionModelChoicePersistsPerProviderQualifiedLogin() {
        let work = AccountID(provider: .claude, handle: .named("claude-work"))
        let personal = AccountID(provider: .claude, handle: .standard)
        let choice = NewSessionRunChoice(model: "sonnet", reasoningEffort: "high")

        store.setNewSessionRunChoice(choice, for: work)

        let reloaded = AccountPreferencesStore(defaults: defaults)
        XCTAssertEqual(reloaded.newSessionRunChoice(for: work), choice)
        XCTAssertNil(reloaded.newSessionRunChoice(for: personal))
    }

    func testChoosingAutomaticClearsAnOlderNewSessionModelChoice() {
        let id = AccountID(provider: .codex, handle: .named("codex-work"))
        store.setEmoji("🌀", for: id)
        store.setNewSessionRunChoice(
            NewSessionRunChoice(model: "gpt-5.6-sol", reasoningEffort: "xhigh"),
            for: id
        )

        store.setNewSessionRunChoice(
            NewSessionRunChoice(model: nil, reasoningEffort: nil),
            for: id
        )

        XCTAssertNil(store.newSessionRunChoice(for: id))
        XCTAssertEqual(store.emoji(for: id), "🌀")
    }

    /// Preferences stored before the switch existed carry no such key, and a decoder that
    /// treated the absence as a failure would drop every icon and name the user had set.
    func testPreferencesWrittenBeforeTheSwitchStillDecodeAsOn() throws {
        let legacy = Data(#"{"emoji":"✳️","displayNameOverride":"Nova"}"#.utf8)
        let decoded = try JSONDecoder().decode(AccountPreference.self, from: legacy)

        XCTAssertEqual(decoded.emoji, "✳️")
        XCTAssertEqual(decoded.displayNameOverride, "Nova")
        XCTAssertNil(decoded.isDisabled)
        XCTAssertNil(decoded.hiddenModelIDs)
        XCTAssertNil(decoded.newSessionRunChoice)
        XCTAssertFalse(decoded.isEmpty)
    }

    // MARK: - What The Rest Of The App Sees

    /// The composer starts on the standard handle, so a disabled *default* is the case that
    /// matters: without this the login the user just switched off is still what a fresh session
    /// launches on, while the chip names it as though it were chosen.
    func testTheOfferedAccountSkipsASwitchedOffDefault() {
        let standard = account(handle: .standard, isEnabled: false)
        let alternate = account(handle: .named("claude-work"))

        XCTAssertEqual(
            AgentAccountDiscovery.preferred(among: [standard, alternate])?.handle,
            alternate.handle
        )
    }

    func testTheDefaultIsStillPreferredWhenItIsOn() {
        let standard = account(handle: .standard)
        let alternate = account(handle: .named("claude-work"))

        XCTAssertEqual(
            AgentAccountDiscovery.preferred(among: [alternate, standard])?.handle,
            standard.handle
        )
    }

    func testAFreshComposerPrefersTheMostRecentlyUsedEnabledLogin() throws {
        let standard = account(handle: .standard)
        let alternate = account(handle: .named("claude-work"))
        var earlier = AgentSession(
            kind: .claude,
            title: "Earlier",
            accountHandle: .standard
        )
        earlier.lastTurnAt = Date(timeIntervalSince1970: 1_000)
        var latest = AgentSession(
            kind: .claude,
            title: "Latest",
            accountHandle: alternate.handle,
            model: "claude-fable-5[1m]"
        )
        latest.lastTurnAt = Date(timeIntervalSince1970: 2_000)

        XCTAssertEqual(
            AgentAccountDiscovery.preferred(
                among: [standard, alternate],
                for: .claude,
                recentlyUsedIn: [earlier, latest]
            )?.handle,
            alternate.handle,
            "the standard login replaced the account used by the latest chat"
        )
    }

    /// Eligibility is applied before recency. Jumping directly to the default when the newest
    /// login is off would skip the enabled login the user used immediately before it.
    func testAFreshComposerSkipsDisabledAndArchivedRecentLogins() throws {
        let standard = account(handle: .standard)
        let disabled = account(handle: .named("claude-disabled"), isEnabled: false)
        let available = account(handle: .named("claude-available"))
        var archived = AgentSession(
            kind: .claude,
            title: "Archived",
            accountHandle: standard.handle
        )
        archived.lastTurnAt = Date(timeIntervalSince1970: 4_000)
        archived.isArchived = true
        var unavailable = AgentSession(
            kind: .claude,
            title: "Disabled",
            accountHandle: disabled.handle
        )
        unavailable.lastTurnAt = Date(timeIntervalSince1970: 3_000)
        var usable = AgentSession(
            kind: .claude,
            title: "Available",
            accountHandle: available.handle
        )
        usable.lastTurnAt = Date(timeIntervalSince1970: 2_000)

        XCTAssertEqual(
            AgentAccountDiscovery.preferred(
                among: [standard, disabled, available],
                for: .claude,
                recentlyUsedIn: [archived, unavailable, usable]
            )?.handle,
            available.handle
        )
    }

    func testAProviderWithEveryLoginSwitchedOffOffersNone() {
        let discovered = [
            account(handle: .standard, isEnabled: false),
            account(handle: .named("claude-work"), isEnabled: false)
        ]

        XCTAssertNil(AgentAccountDiscovery.preferred(among: discovered))
    }

    /// Fresh-process measurement of the real home-directory and shell-alias path. Discovery is
    /// separated from page construction so a slow filesystem cannot hide behind AppKit work.
    func testStressColdAccountDiscoveryWhenEnabled() throws {
        guard ProcessInfo.processInfo.environment["THREADING_ACCOUNT_DISCOVERY_STRESS"] == "1" else {
            throw XCTSkip(
                "Set THREADING_ACCOUNT_DISCOVERY_STRESS=1 to run cold account discovery."
            )
        }
        _ = NSApplication.shared

        let discoveryStarted = DispatchTime.now().uptimeNanoseconds
        let accounts = AgentKind.allCases
            .filter(\.supportsAccounts)
            .flatMap { AgentAccountDiscovery.allAccounts(for: $0) }
        let discoveryEnded = DispatchTime.now().uptimeNanoseconds

        let controller = AccountsPreferencesViewController()
        let page = controller.view
        let viewLoaded = DispatchTime.now().uptimeNanoseconds
        controller.viewWillAppear()
        let rendered = DispatchTime.now().uptimeNanoseconds
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 720, height: 700))
        page.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: host.topAnchor),
            page.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            page.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
        host.layoutSubtreeIfNeeded()
        let laidOut = DispatchTime.now().uptimeNanoseconds

        print(
            "THREADING_PERF account-discovery-cold accounts=\(accounts.count) "
                + "discovery_ms=\(Self.milliseconds(discoveryEnded - discoveryStarted)) "
                + "view_load_ms=\(Self.milliseconds(viewLoaded - discoveryEnded)) "
                + "render_ms=\(Self.milliseconds(rendered - viewLoaded)) "
                + "layout_ms=\(Self.milliseconds(laidOut - rendered))"
        )
    }

    // MARK: - Helpers

    private func account(
        handle: AccountHandle,
        isEnabled: Bool = true
    ) -> AgentAccount {
        AgentAccount(
            provider: .claude,
            handle: handle,
            configPath: "/tmp/\(handle.name)",
            isEnabled: isEnabled
        )
    }

    private func descendants(in view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { descendants(in: $0) }
    }

    private static func milliseconds(_ nanoseconds: UInt64) -> String {
        String(format: "%.3f", Double(nanoseconds) / 1_000_000)
    }
}
