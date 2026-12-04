import AppKit
import ThreadingExtensionKit

// MARK: - App Command

/// One thing the app can be told to do from the menu bar, named once.
///
/// The menu used to state every shortcut as a literal at the point the item was built, which
/// made the shortcuts unlistable and unchangeable: nothing could enumerate them, so the Settings
/// page had nothing to draw and the user had nothing to override. The table below is the single
/// place a chord is decided, and both the menu bar and the Keyboard page read from it.
struct AppCommand {

    /// Which section of the shortcuts page it belongs to. Deliberately not the menu it lives in
    /// — Find sits in the Edit menu but belongs beside the other things the app does.
    enum Group: String, CaseIterable {
        case session = "Session"
        case projectScripts = "Project Scripts"
        case view = "View"
        case inspect = "Inspect"
        case extensions = "Extensions"
        case appearance = "Appearance"
        case system = "System"
    }

    enum Origin: Equatable {
        case builtIn
        case appearance
        case extensionCommand(identifier: String, name: String, localID: String)
        case projectScript(localID: String)

        var extensionIdentifier: String? {
            guard case .extensionCommand(let identifier, _, _) = self else { return nil }
            return identifier
        }

        var extensionName: String? {
            guard case .extensionCommand(_, let name, _) = self else { return nil }
            return name
        }

        var localCommandID: String? {
            switch self {
            case .extensionCommand(_, _, let localID), .projectScript(let localID):
                return localID
            case .builtIn, .appearance:
                return nil
            }
        }
    }

    /// Stable across releases and across renames: this is what an override is stored under, so
    /// changing it silently drops the user's binding.
    let id: String

    let group: Group
    let title: String
    let detail: String?
    let defaultShortcut: KeyboardShortcut?

    /// Whether the user may rebind it.
    ///
    /// The system commands are listed but fixed. Rebinding ⌘C or ⌘Q is not a preference anyone
    /// wants and breaking either is worse than any flexibility it buys — they appear so the page
    /// answers "what is this key doing", which is most of why a shortcuts list is opened.
    let isEditable: Bool

    let origin: Origin
    let scope: ExtensionCommandScope
    let risk: ExtensionCommandRisk
    let menuPlacements: [ExtensionMenuPlacement]
    let extensionInput: ExtensionCommandInput?
    let iconName: String?
    let panelTarget: PanelCommandTarget?
    let appearanceTarget: AppearanceCommandTarget?

    init(
        id: String,
        group: Group,
        title: String,
        detail: String? = nil,
        defaultShortcut: KeyboardShortcut?,
        isEditable: Bool,
        origin: Origin = .builtIn,
        scope: ExtensionCommandScope = .application,
        risk: ExtensionCommandRisk = .ordinary,
        menuPlacements: [ExtensionMenuPlacement] = [],
        extensionInput: ExtensionCommandInput? = nil,
        iconName: String? = nil,
        panelTarget: PanelCommandTarget? = nil,
        appearanceTarget: AppearanceCommandTarget? = nil
    ) {
        self.id = id
        self.group = group
        switch origin {
        case .builtIn:
            self.title = L10n.string(title)
            self.detail = detail.map { L10n.string($0) }
        case .extensionCommand, .projectScript, .appearance:
            self.title = title
            self.detail = detail
        }
        self.defaultShortcut = defaultShortcut
        self.isEditable = isEditable
        self.origin = origin
        self.scope = scope
        self.risk = risk
        self.menuPlacements = menuPlacements
        self.extensionInput = extensionInput
        self.iconName = iconName
        self.panelTarget = panelTarget
        self.appearanceTarget = appearanceTarget
    }
}

extension AppCommand {
    /// The only projection from the app's stable command record into the host contract. Menus,
    /// shortcut settings and palettes therefore cannot drift on identity or presentation.
    func hostDescriptor(
        shortcut: String?,
        availability: HostCommandDescriptor.Availability,
        nextInput: HostCommandInputRequest? = nil
    ) -> HostCommandDescriptor {
        let hostOrigin: HostCommandDescriptor.Origin
        switch origin {
        case .builtIn:
            hostOrigin = .builtIn
        case .appearance:
            hostOrigin = .appearance
        case .extensionCommand(let identifier, let name, let localID):
            hostOrigin = .extensionCommand(
                identifier: identifier,
                name: name,
                localID: localID
            )
        case .projectScript(let localID):
            hostOrigin = .projectScript(localID: localID)
        }
        // Projected case by case rather than through the raw strings. The mirror exists so this
        // contract owns its own vocabulary; spelling the projection out is what makes a new case
        // on the declaring side a compile error here instead of the nearest existing value.
        let hostScope: HostCommandDescriptor.Scope
        switch scope {
        case .application:
            hostScope = .application
        case .project:
            hostScope = .project
        case .session:
            hostScope = .session
        }
        let hostRisk: HostCommandDescriptor.Risk
        switch risk {
        case .ordinary:
            hostRisk = .ordinary
        case .destructive:
            hostRisk = .destructive
        }
        return HostCommandDescriptor(
            id: id,
            title: title,
            detail: detail,
            group: group.rawValue,
            shortcut: shortcut,
            origin: hostOrigin,
            scope: hostScope,
            risk: hostRisk,
            availability: availability,
            nextInput: nextInput,
            shortcutEditable: isEditable,
            keywords: appearanceTarget?.keywords ?? []
        )
    }
}

// MARK: - The Table

enum AppCommands {

    // MARK: Identifiers

    /// Referenced where the menu is built, so a typo is a compile error rather than an item that
    /// silently never picks up its override.
    enum ID {
        static let newSession = "session.new"
        static let newManager = "session.newManager"
        static let makeManager = "session.makeManager"
        static let revokeManager = "session.revokeManager"
        static let keepRunning = "session.keepRunning"
        static let newProject = "project.new"
        static let addProject = "project.add"
        static let closeSession = "session.close"
        static let renameSession = "session.rename"
        static let chooseSessionCheckout = "session.chooseCheckout"
        static let toggleCheckoutNotices = "session.toggleCheckoutNotices"
        static let setAutoCompactWindow = "session.setAutoCompactWindow"
        static let toggleAllCheckoutNotices = "app.toggleCheckoutNotices"
        static let closeTab = "tab.close"
        static let find = "edit.find"
        static let findNext = "edit.findNext"
        static let findPrevious = "edit.findPrevious"
        static let searchEverywhere = "edit.searchEverywhere"
        static let openIn = "session.openIn"
        static let commandPalette = "app.commandPalette"
        static let newMarkdown = "markdown.new"
        static let extendWorkroomLink = "workroom.extendLink"
        static let openMarkdown = "markdown.open"
        static let saveMarkdown = "markdown.save"
        static let saveMarkdownAs = "markdown.saveAs"
        static let closeMarkdown = "markdown.close"

        static let toggleSidebar = "view.sidebar"
        static let groupByBranch = "view.groupByBranch"
        static let loneBranchHeadings = "view.loneBranchHeadings"
        static let compactTree = "view.compactTree"
        static let chatPreview = "view.chatPreview"
        static let newTerminalTab = "view.terminal"
        static let browser = "view.browser"
        static let files = "view.files"
        static let review = "view.review"
        static let attachments = "view.attachments"
        static let jumpToReviewFile = "review.jumpToFile"
        static let simulatorAutomaticLayout = "simulator.layout.automatic"
        static let simulatorRowLayout = "simulator.layout.row"
        static let simulatorColumnLayout = "simulator.layout.column"
        static let simulatorGridLayout = "simulator.layout.grid"
        static let simulatorFocusLayout = "simulator.layout.focus"
        static let addSimulator = "simulator.workspace.add"
        static let removeSimulator = "simulator.workspace.remove"
        static let enableSimulatorAnnotations = "simulator.annotations.enable"
        static let disableSimulatorAnnotations = "simulator.annotations.disable"
        static let showSimulatorScenarios = "simulator.scenarios.show"
        static let nextSimulatorScenarioStep = "simulator.scenario.next"
        static let previousSimulatorScenarioStep = "simulator.scenario.previous"
        static let playSimulatorScenario = "simulator.scenario.play"
        static let saveIPhoneScreenshot = "iphone.screenshot.save"
        static let copyIPhoneScreenshot = "iphone.screenshot.copy"
        static let toggleIPhoneRecording = "iphone.recording.toggle"
        static let toggleIPhoneTouches = "iphone.touches.toggle"
        static let toggleIPhonePresenter = "iphone.presenter.toggle"
        static let toggleSimulatorRecording = "simulator.recording.toggle"
        static let toggleSimulatorTouches = "simulator.touches.toggle"
        static let toggleSimulatorPresenter = "simulator.presenter.toggle"
        /// Lets the owner's paired iPhone drive the visible Simulator from its Workspace. A phone
        /// can always watch; this is the write half.
        static let toggleSimulatorPhoneControl = "simulator.phoneControl.toggle"
        /// The last 30 seconds of the visible screen, a Simulator or an iPhone alike: kept in
        /// memory while on, and sent to the chat as a movie.
        static let toggleKeepingLastSeconds = "screen.lastSeconds.keep"
        static let sendLastSeconds = "screen.lastSeconds.send"
        /// Whether the chat's agent may see the visible iPhone, the person's own screen.
        static let toggleAgentScreenView = "screen.agentView.toggle"
        /// Whether a trusted iPhone on a cable brings the pane header's iPhone button.
        static let toggleIPhoneButtonWhenPluggedIn = "iphone.button.whenPluggedIn"
        /// Mirror, which shows the page on the paired iPhone itself. Distinct from the two
        /// presenter commands above, which open a *Mac* window.
        static let togglePhoneMirror = "mirror.toggle"
        static let saveBaseline = "view.saveBaseline"
        static let sessionInfo = "view.info"
        static let shell = "view.shell"
        static let displayPanel = "view.displayPanel"
        static let statusCard = "view.statusCard"
        static let showHiddenProjects = "view.showHiddenProjects"
        static let hideProject = "project.hide"
        static let projectRemoteHost = "project.remoteHost"
        static let projectDefaultAccounts = "project.defaultAccounts"
        static let triggers = "view.triggers"
        static let projectAutomations = "view.project-automations"
        static let currentTheme = "view.currentTheme"
        static let componentGallery = "view.componentGallery"
        static let biggerText = "view.biggerText"
        static let smallerText = "view.smallerText"

        static let previousTab = "tab.previous"
        static let nextTab = "tab.next"
        static let splitTabLeft = "tab.split.left"
        static let splitTabRight = "tab.split.right"
        static let splitTabAbove = "tab.split.above"
        static let splitTabBelow = "tab.split.below"
        static let splitTab = [splitTabLeft, splitTabRight, splitTabAbove, splitTabBelow]

        static let navigateBack = "nav.back"
        static let navigateForward = "nav.forward"

        static let previousTurn = "conversation.previousTurn"
        static let nextTurn = "conversation.nextTurn"
        static let previousStep = "conversation.previousStep"
        static let nextStep = "conversation.nextStep"

        /// `tab.select.1` … `tab.select.9` — one id per ⌘-digit, stable like every other.
        static func selectTab(_ number: Int) -> String { "tab.select.\(number)" }
        static let selectTabNumbers = 1...9

        /// Still `inspect.element` after the two commands merged, because an id is what a
        /// stored shortcut override keys on — renaming it would silently drop the binding of
        /// anyone who had rebound the one command that survived.
        static let inspectElement = "inspect.element"

        static let checkForUpdates = "app.checkForUpdates"
        static let refreshModels = "app.refreshModels"
        static let allowClaudeKeychainAccess = "app.allowClaudeKeychainAccess"

        static let silenceSounds = "app.silenceSounds"
    }

    // MARK: Editable

    /// Threading's own commands, in the order the page lists them.
    static let editable: [AppCommand] = [
        AppCommand(id: ID.extendWorkroomLink, group: .system, title: "Extend Workroom Link…",
                   defaultShortcut: nil, isEditable: true, iconName: "calendar.badge.clock"),
        AppCommand(id: ID.newMarkdown, group: .system, title: "New Markdown Document",
                   defaultShortcut: nil, isEditable: true, iconName: "doc.badge.plus"),
        AppCommand(id: ID.openMarkdown, group: .system, title: "Open Markdown Document…",
                   defaultShortcut: nil, isEditable: true, iconName: "doc.text"),
        AppCommand(id: ID.closeMarkdown, group: .system, title: "Close Markdown Document",
                   defaultShortcut: nil, isEditable: true),
        AppCommand(id: ID.saveMarkdown, group: .system, title: "Save Markdown Document",
                   defaultShortcut: nil, isEditable: true),
        AppCommand(id: ID.saveMarkdownAs, group: .system, title: "Save Markdown Document As…",
                   defaultShortcut: nil, isEditable: true),
        AppCommand(id: ID.refreshModels, group: .system, title: "Refresh Models",
                   detail: "Reload available models for all enabled Codex accounts.",
                   defaultShortcut: nil, isEditable: true, iconName: "arrow.clockwise"),
        AppCommand(id: ID.allowClaudeKeychainAccess, group: .system,
                   title: "Allow Keychain Access for Claude Logins…",
                   detail: "Asks macOS, once per waiting Claude login, to let Threading read live usage.",
                   defaultShortcut: nil, isEditable: true, iconName: "key"),
        AppCommand(id: ID.newSession, group: .session, title: "New Session",
                   defaultShortcut: KeyboardShortcut(key: "n", modifiers: .command), isEditable: true,
                   scope: .project),
        AppCommand(id: ID.newManager, group: .session, title: "New Manager…",
                   detail: "Opens this project's composer with the Manager role selected.",
                   defaultShortcut: nil, isEditable: true, scope: .project,
                   risk: .ordinary, iconName: "person.3"),
        AppCommand(id: ID.makeManager, group: .session, title: "Make Manager",
                   detail: "Grants the selected chat authority to coordinate this project.",
                   defaultShortcut: nil, isEditable: true, scope: .session,
                   risk: .destructive, iconName: "person.3"),
        AppCommand(id: ID.revokeManager, group: .session, title: "Revoke Manager Role",
                   detail: "Immediately removes the selected manager's extra authority.",
                   defaultShortcut: nil, isEditable: true, scope: .session,
                   risk: .destructive, iconName: "person.3.sequence.fill"),
        // Opens a guide rather than changing anything: every fix inside it is its own press.
        AppCommand(id: ID.keepRunning, group: .session, title: "Keep Running…",
                   detail: "Shows whether the selected chat keeps running and moves to another login when its own runs out.",
                   defaultShortcut: nil, isEditable: true, scope: .session,
                   iconName: "infinity"),
        AppCommand(id: ID.newProject, group: .session, title: "New Project…",
                   defaultShortcut: nil, isEditable: true),
        AppCommand(id: ID.addProject, group: .session, title: "Add Existing Project…",
                   defaultShortcut: KeyboardShortcut(key: "n", modifiers: [.command, .shift]), isEditable: true),
        // ⌘W closes the *tab*, as every tabbed app spells it; stopping the agent is a bigger
        // decision than a reflex chord, so Close Session keeps its menu item and lost only
        // the default binding — stored overrides survive, they key on the id.
        AppCommand(id: ID.closeTab, group: .session, title: "Close Tab",
                   defaultShortcut: KeyboardShortcut(key: "w", modifiers: .command), isEditable: true),
        AppCommand(id: ID.closeSession, group: .session, title: "Close Session",
                   defaultShortcut: nil, isEditable: true, scope: .session),
        AppCommand(id: ID.renameSession, group: .session, title: "Rename Session…",
                   defaultShortcut: KeyboardShortcut(key: "r", modifiers: .command),
                   isEditable: true, scope: .session),
        AppCommand(id: ID.chooseSessionCheckout, group: .session, title: "Choose Existing Checkout…",
                   defaultShortcut: nil, isEditable: true, scope: .session,
                   iconName: "arrow.forward.folder"),
        AppCommand(id: ID.toggleCheckoutNotices, group: .session, title: "Toggle Checkout Notices",
                   detail: "Mutes or unmutes checkout-move notices for this chat.",
                   defaultShortcut: nil, isEditable: true, scope: .session),
        // The session menu's Auto-Compact choices, reachable from the keyboard: a size, auto, or
        // back to what the chat's settings files say.
        AppCommand(id: ID.setAutoCompactWindow, group: .session, title: "Set Auto-Compact Window…",
                   detail: "Chooses how full a Claude chat’s context may get before it compacts.",
                   defaultShortcut: nil, isEditable: true, scope: .session,
                   iconName: "arrow.down.right.and.arrow.up.left"),
        AppCommand(id: ID.toggleAllCheckoutNotices, group: .session, title: "Toggle All Checkout Notices",
                   detail: "Mutes or unmutes checkout-move notices across all chats.",
                   defaultShortcut: nil, isEditable: true),
        AppCommand(id: ID.find, group: .session, title: "Find…",
                   defaultShortcut: KeyboardShortcut(key: "f", modifiers: .command), isEditable: true),
        AppCommand(id: ID.findNext, group: .session, title: "Find Next",
                   defaultShortcut: KeyboardShortcut(key: "g", modifiers: .command), isEditable: true),
        AppCommand(id: ID.findPrevious, group: .session, title: "Find Previous",
                   defaultShortcut: KeyboardShortcut(key: "g", modifiers: [.command, .shift]),
                   isEditable: true),
        AppCommand(id: ID.searchEverywhere, group: .session, title: "Search Everywhere…",
                   detail: "Searches projects, sessions, terminals, commands, settings and indexed history.",
                   defaultShortcut: KeyboardShortcut(key: "f", modifiers: [.command, .shift]),
                   isEditable: true),
        AppCommand(id: ID.commandPalette, group: .view, title: "Command Palette…",
                   detail: "Searches every currently available app and extension command.",
                   defaultShortcut: KeyboardShortcut(key: "p", modifiers: [.command, .shift]), isEditable: true),
        // ⌘O is the platform's Open, and this is the only opening this app does: it has no
        // documents of its own, and a checkout is what "open" means here. The app it opens in
        // is the one used last, which is why the title cannot name one.
        AppCommand(id: ID.openIn, group: .session, title: "Open in External App",
                   detail: "Opens the checkout in the editor, terminal or Finder you last chose.",
                   defaultShortcut: KeyboardShortcut(key: "o", modifiers: .command), isEditable: true,
                   scope: .project),

        // Bare ⌘S toggles the main window's sidebar. A standalone Markdown document claims
        // the platform's document keys locally before the application menu sees them.
        AppCommand(id: ID.toggleSidebar, group: .view, title: "Toggle Sidebar",
                   defaultShortcut: KeyboardShortcut(key: "s", modifiers: .command), isEditable: true),
        // Xcode's Go Back chords, for Xcode's gesture: retrace the window's page selection.
        // The ⌃⌘ layer is already this app's window-structure layer (⌃⌘B, ⌃⌘F) — and the
        // bare ⌃-arrow belongs to Spaces, while ⌃←/→ *in the terminal* stays xterm word motion.
        AppCommand(id: ID.navigateBack, group: .view, title: "Go Back",
                   defaultShortcut: KeyboardShortcut(key: "\u{F702}", modifiers: [.command, .control]), isEditable: true),
        AppCommand(id: ID.navigateForward, group: .view, title: "Go Forward",
                   defaultShortcut: KeyboardShortcut(key: "\u{F703}", modifiers: [.command, .control]), isEditable: true),
        // The vertical siblings of Go Back / Go Forward, on the same ⌃⌘ layer and the same arrow
        // keys: those retrace the window's pages, these retrace one conversation's exchanges.
        // Mission Control owns the *bare* ⌃↑/↓, not these.
        AppCommand(id: ID.previousTurn, group: .view, title: "Previous Turn",
                   detail: "Jumps to the exchange before the one at the top of the conversation.",
                   defaultShortcut: KeyboardShortcut(key: "\u{F700}", modifiers: [.command, .control]), isEditable: true,
                   scope: .session),
        AppCommand(id: ID.nextTurn, group: .view, title: "Next Turn",
                   defaultShortcut: KeyboardShortcut(key: "\u{F701}", modifiers: [.command, .control]), isEditable: true,
                   scope: .session),
        // The ⌥⌘ layer of the same keys, the way Group by Branch's ⌃⌘B refines to ⌥⌘B: one idea
        // at two depths, the turn and the steps inside it. Steps in a folded turn are skipped,
        // because a folded turn is one line by the reader's own choice.
        AppCommand(id: ID.previousStep, group: .view, title: "Previous Step",
                   detail: "Jumps to the previous tool call, within a turn that is showing its work.",
                   defaultShortcut: KeyboardShortcut(key: "\u{F700}", modifiers: [.command, .option]), isEditable: true,
                   scope: .session),
        AppCommand(id: ID.nextStep, group: .view, title: "Next Step",
                   defaultShortcut: KeyboardShortcut(key: "\u{F701}", modifiers: [.command, .option]), isEditable: true,
                   scope: .session),
        // B for branch, on the sidebar-toggle's own ⌃⌘ layer — ⇧⌘B is the browser's. The
        // lone-branch refinement takes the ⌥⌘ layer of the same key, so the pair reads as
        // one idea at two depths.
        AppCommand(id: ID.groupByBranch, group: .view, title: "Group Sessions by Branch",
                   defaultShortcut: KeyboardShortcut(key: "b", modifiers: [.command, .control]), isEditable: true),
        AppCommand(id: ID.loneBranchHeadings, group: .view, title: "Headings for Lone Branches",
                   defaultShortcut: KeyboardShortcut(key: "b", modifiers: [.command, .option]), isEditable: true),
        // No default chord: density is set once and lived in, not toggled mid-thought the way
        // grouping is. Rebindable for anyone who disagrees.
        AppCommand(id: ID.compactTree, group: .view, title: "Compact Tree",
                   detail: "Starts every sidebar row at the same edge, separating projects "
                       + "with spacing and a rule instead of indentation.",
                   defaultShortcut: nil, isEditable: true),
        // No default chord either, for the same reason: how much of a project the list shows is
        // a standing preference, and "Show 5 more" is the in-the-moment control.
        AppCommand(id: ID.chatPreview, group: .view, title: "Show Five Chats per Project",
                   detail: "Ends each project's chat list after five chats with Show 5 more, "
                       + "the way the iPhone app does.",
                   defaultShortcut: nil, isEditable: true),
        // ⌘T for the terminal, which is what T means everywhere else. The browser keeps ⇧⌘B
        // rather than taking ⌘T from it.
        AppCommand(id: ID.newTerminalTab, group: .view, title: "Terminal",
                   defaultShortcut: KeyboardShortcut(key: "t", modifiers: .command), isEditable: true,
                   scope: .session),
        AppCommand(id: ID.browser, group: .view, title: "Browser",
                   defaultShortcut: KeyboardShortcut(key: "b", modifiers: [.command, .shift]), isEditable: true,
                   scope: .application),
        AppCommand(id: ID.files, group: .view, title: "Activity",
                   defaultShortcut: KeyboardShortcut(key: "p", modifiers: .command), isEditable: true,
                   scope: .session),
        AppCommand(id: ID.review, group: .view, title: "Git Review",
                   defaultShortcut: KeyboardShortcut(key: "r", modifiers: [.command, .shift]), isEditable: true,
                   scope: .session),
        AppCommand(id: ID.attachments, group: .view, title: "Attachments",
                   defaultShortcut: nil, isEditable: true, scope: .session),
        AppCommand(id: ID.jumpToReviewFile, group: .view, title: "Jump to Review File…",
                   detail: "Searches the files changed in the active Git Review.",
                   defaultShortcut: KeyboardShortcut(key: "j", modifiers: .command), isEditable: true,
                   scope: .session),
        AppCommand(id: ID.simulatorAutomaticLayout, group: .view, title: "Simulator Layout: Automatic",
                   defaultShortcut: nil, isEditable: true, scope: .session, iconName: "rectangle.split.2x2"),
        AppCommand(id: ID.simulatorRowLayout, group: .view, title: "Simulator Layout: Row",
                   defaultShortcut: nil, isEditable: true, scope: .session, iconName: "rectangle.split.2x2"),
        AppCommand(id: ID.simulatorColumnLayout, group: .view, title: "Simulator Layout: Column",
                   defaultShortcut: nil, isEditable: true, scope: .session, iconName: "rectangle.split.2x2"),
        AppCommand(id: ID.simulatorGridLayout, group: .view, title: "Simulator Layout: Grid",
                   defaultShortcut: nil, isEditable: true, scope: .session, iconName: "rectangle.split.2x2"),
        AppCommand(id: ID.simulatorFocusLayout, group: .view, title: "Simulator Layout: Focus",
                   defaultShortcut: nil, isEditable: true, scope: .session, iconName: "rectangle.split.2x2"),
        AppCommand(id: ID.addSimulator, group: .view, title: "Add Simulator", defaultShortcut: nil, isEditable: true, scope: .session),
        AppCommand(id: ID.removeSimulator, group: .view, title: "Remove selected Simulator", defaultShortcut: nil, isEditable: true, scope: .session),
        AppCommand(id: ID.enableSimulatorAnnotations, group: .view, title: "Enable Simulator Annotations",
                   defaultShortcut: nil, isEditable: true, scope: .session, iconName: "plus.bubble"),
        AppCommand(id: ID.disableSimulatorAnnotations, group: .view, title: "Disable Simulator Annotations",
                   defaultShortcut: nil, isEditable: true, scope: .session, iconName: "plus.bubble"),
        AppCommand(id: ID.showSimulatorScenarios, group: .view, title: "Simulator Scenarios…",
                   defaultShortcut: nil, isEditable: true, scope: .session, iconName: "play.rectangle.on.rectangle"),
        AppCommand(id: ID.nextSimulatorScenarioStep, group: .view, title: "Next Scenario Step",
                   defaultShortcut: nil, isEditable: true, scope: .session, iconName: "forward.frame"),
        AppCommand(id: ID.previousSimulatorScenarioStep, group: .view, title: "Previous Scenario Step",
                   defaultShortcut: nil, isEditable: true, scope: .session, iconName: "backward.frame"),
        AppCommand(id: ID.playSimulatorScenario, group: .view, title: "Play or Pause Scenario",
                   defaultShortcut: nil, isEditable: true, scope: .session, iconName: "play"),
        // No default chords: Simulator's own ⌘S/⌃⌘C would collide with app commands, and these
        // earn a key only when someone assigns one on the shortcuts page.
        AppCommand(id: ID.saveIPhoneScreenshot, group: .view, title: "Save iPhone Screenshot",
                   defaultShortcut: nil, isEditable: true, scope: .session, iconName: "camera"),
        AppCommand(id: ID.copyIPhoneScreenshot, group: .view, title: "Copy iPhone Screenshot",
                   defaultShortcut: nil, isEditable: true, scope: .session, iconName: "doc.on.clipboard"),
        AppCommand(id: ID.toggleIPhoneRecording, group: .view, title: "Start or Stop iPhone Recording",
                   defaultShortcut: nil, isEditable: true, scope: .session, iconName: "record.circle"),
        AppCommand(id: ID.toggleIPhoneTouches, group: .view, title: "Show or Hide iPhone Touches",
                   defaultShortcut: nil, isEditable: true, scope: .session, iconName: "hand.tap"),
        AppCommand(id: ID.toggleIPhonePresenter, group: .view, title: "Open or Close iPhone Presenter Window",
                   defaultShortcut: nil, isEditable: true, scope: .session, iconName: "macwindow.on.rectangle"),
        AppCommand(id: ID.toggleSimulatorRecording, group: .view, title: "Start or Stop Simulator Recording",
                   detail: "Records the adopted Simulator with its touches.",
                   defaultShortcut: nil, isEditable: true, scope: .session,
                   iconName: "record.circle"),
        AppCommand(id: ID.toggleSimulatorTouches, group: .view, title: "Show or Hide Simulator Touches",
                   detail: "Draws taps and swipes over the device, in the pane and when shared.",
                   defaultShortcut: nil, isEditable: true, scope: .session,
                   iconName: "hand.tap"),
        AppCommand(id: ID.toggleSimulatorPresenter, group: .view, title: "Open or Close Simulator Presenter Window",
                   detail: "Shows the device alone in its own window, to share in Meet or Zoom.",
                   defaultShortcut: nil, isEditable: true, scope: .session,
                   iconName: "macwindow.on.rectangle"),
        AppCommand(id: ID.toggleSimulatorPhoneControl, group: .view, title: "Allow or Stop iPhone Control of Simulator",
                   detail: "Lets your paired iPhone tap, swipe and type in the Simulator. It can always watch.",
                   defaultShortcut: nil, isEditable: true, scope: .session,
                   iconName: "iphone"),
        AppCommand(id: ID.toggleKeepingLastSeconds, group: .view, title: "Keep the Last 30 Seconds",
                   detail: "Keeps the visible screen's last 30 seconds in memory, ready to send to the chat.",
                   defaultShortcut: nil, isEditable: true, scope: .session,
                   iconName: "clock.arrow.circlepath"),
        AppCommand(id: ID.sendLastSeconds, group: .view, title: "Send Last 30 Seconds",
                   detail: "Sends the visible screen's last 30 seconds to its chat as a movie.",
                   defaultShortcut: nil, isEditable: true, scope: .session,
                   iconName: "paperplane"),
        AppCommand(id: ID.toggleAgentScreenView, group: .view, title: "Let the Agent See This Screen",
                   detail: "Lets the chat's agent look at the visible iPhone until you turn it off or close the tab.",
                   defaultShortcut: nil, isEditable: true, scope: .session,
                   iconName: "eye"),
        // The way back while the button is gone: the switch also sits on the button's own
        // secondary click, but only where there is a button to click.
        AppCommand(id: ID.toggleIPhoneButtonWhenPluggedIn, group: .view,
                   title: "Show iPhone Button When Plugged In",
                   detail: "Shows the iPhone button in the pane header whenever a trusted iPhone is plugged in.",
                   defaultShortcut: nil, isEditable: true, iconName: "iphone"),
        AppCommand(id: ID.togglePhoneMirror, group: .view, title: "Start or Stop Mirroring to iPhone",
                   detail: "Shows the visible page full screen on your iPhone, rendered by the phone itself.",
                   defaultShortcut: nil, isEditable: true, scope: .session,
                   iconName: "iphone.radiowaves.left.and.right"),
        // No default chord. It is a real command with a real menu item, and the plan it comes from
        // is explicit that a baseline capture has not yet earned permanent space — not on the
        // browser strip, and not in the app's small stock of unclaimed two-modifier keys. The
        // Keyboard page lets anyone who uses it constantly bind one.
        AppCommand(id: ID.saveBaseline, group: .view, title: "Save as Baseline…",
                   detail: "Keeps the visible browser page as this project's approved picture of it.",
                   defaultShortcut: nil, isEditable: true, scope: .session),
        AppCommand(id: ID.sessionInfo, group: .view, title: "Session Info",
                   defaultShortcut: KeyboardShortcut(key: "i", modifiers: [.command, .shift]), isEditable: true,
                   scope: .session),
        AppCommand(id: ID.shell, group: .view, title: "Shell",
                   defaultShortcut: KeyboardShortcut(key: "`", modifiers: .control), isEditable: true,
                   scope: .session),
        AppCommand(id: ID.displayPanel, group: .view, title: "Display Panel",
                   defaultShortcut: nil, isEditable: true, scope: .session),
        AppCommand(id: ID.statusCard, group: .view, title: "Session Status Card",
                   defaultShortcut: nil, isEditable: true, scope: .session),
        AppCommand(id: ID.showHiddenProjects, group: .view, title: "Show/Hide Hidden Projects",
                   defaultShortcut: nil, isEditable: true),
        AppCommand(id: ID.hideProject, group: .view, title: "Hide/Show Project",
                   defaultShortcut: nil, isEditable: true, scope: .project),
        AppCommand(id: ID.projectRemoteHost, group: .view, title: "Remote Host…",
                   defaultShortcut: nil, isEditable: true, scope: .project),
        AppCommand(id: ID.projectDefaultAccounts, group: .view, title: "Default Accounts…",
                   defaultShortcut: nil, isEditable: true, scope: .project),
        AppCommand(id: ID.projectAutomations, group: .view, title: "Project Automations",
                   defaultShortcut: nil, isEditable: true, scope: .project),
        AppCommand(id: ID.triggers, group: .view, title: "All Automations",
                   defaultShortcut: nil, isEditable: true),
        AppCommand(id: ID.currentTheme, group: .view, title: "Current Theme",
                   defaultShortcut: nil, isEditable: true, scope: .session),
        AppCommand(id: ID.componentGallery, group: .view, title: "Component Gallery",
                   defaultShortcut: nil, isEditable: true),
        AppCommand(id: ID.biggerText, group: .view, title: "Bigger",
                   defaultShortcut: KeyboardShortcut(key: "+", modifiers: .command), isEditable: true),
        AppCommand(id: ID.smallerText, group: .view, title: "Smaller",
                   defaultShortcut: KeyboardShortcut(key: "-", modifiers: .command), isEditable: true),
        // ⇧⌘[ and ⇧⌘] are what every tabbed mac app answers to; ⌃Tab is deliberately not the
        // default — an NSMenu key equivalent on ⌃Tab is swallowed often enough to feel broken.
        AppCommand(id: ID.previousTab, group: .view, title: "Previous Tab",
                   defaultShortcut: KeyboardShortcut(key: "[", modifiers: [.command, .shift]), isEditable: true),
        AppCommand(id: ID.nextTab, group: .view, title: "Next Tab",
                   defaultShortcut: KeyboardShortcut(key: "]", modifiers: [.command, .shift]), isEditable: true),
        // The tab menu's Split rows, reachable from the palette. No default chords: these earn a
        // key only when someone assigns one on the shortcuts page.
        AppCommand(id: ID.splitTabLeft, group: .view, title: "Split Tab Left",
                   detail: "Moves the active tab into a new pane on its left.",
                   defaultShortcut: nil, isEditable: true, scope: .session,
                   iconName: "rectangle.lefthalf.inset.filled"),
        AppCommand(id: ID.splitTabRight, group: .view, title: "Split Tab Right",
                   detail: "Moves the active tab into a new pane on its right.",
                   defaultShortcut: nil, isEditable: true, scope: .session,
                   iconName: "rectangle.righthalf.inset.filled"),
        AppCommand(id: ID.splitTabAbove, group: .view, title: "Split Tab Above",
                   detail: "Moves the active tab into a new pane above it.",
                   defaultShortcut: nil, isEditable: true, scope: .session,
                   iconName: "rectangle.tophalf.inset.filled"),
        AppCommand(id: ID.splitTabBelow, group: .view, title: "Split Tab Below",
                   detail: "Moves the active tab into a new pane below it.",
                   defaultShortcut: nil, isEditable: true, scope: .session,
                   iconName: "rectangle.bottomhalf.inset.filled"),

        // One command, not two. Element and freeflow are read from the modifiers held while
        // pointing, so the old ⌥⇧⌘I still opens freeflow — it arrives with ⇧ already down.
        AppCommand(id: ID.inspectElement, group: .inspect, title: "Inspect…",
                   defaultShortcut: KeyboardShortcut(key: "i", modifiers: [.command, .option]), isEditable: true),

        // Threading's own errand listed beside the platform's chords, since "the app itself"
        // is what the System section means to a reader. No default chord — checking for
        // updates is a Help-menu visit, not a reflex — but a command, so it can earn one.
        AppCommand(id: ID.checkForUpdates, group: .system, title: "Check for Updates…",
                   detail: "Asks the release feed whether a newer Threading exists.",
                   defaultShortcut: nil, isEditable: true),

        // Beside Check for Updates for the same reason: this is the app itself rather than a
        // view of anything, it works with no window on screen, and it is the one quiet switch
        // macOS cannot supply — a Focus silences the notification sounds that ride a posted
        // `UNNotificationSound`, but not the bell, which this app plays itself through
        // `NSSound`. Standalone Markdown windows claim ⇧⌘S locally for Save As.
        AppCommand(id: ID.silenceSounds, group: .system, title: "Silence Sounds",
                   detail: "Holds every sound Threading makes — notification alerts and the "
                       + "terminal bell alike — without changing what either is set to.",
                   defaultShortcut: KeyboardShortcut(key: "s", modifiers: [.command, .shift]),
                   isEditable: true)
    ]

    // MARK: Fixed

    /// Listed so the page can answer "what owns this chord", never rebindable. These are the
    /// platform's, and the app only borrows them.
    static let fixed: [AppCommand] = [
        AppCommand(id: "system.preferences", group: .system, title: "Preferences…",
                   defaultShortcut: KeyboardShortcut(key: ",", modifiers: .command), isEditable: false),
        AppCommand(id: "system.hide", group: .system, title: "Hide Threading",
                   defaultShortcut: KeyboardShortcut(key: "h", modifiers: .command), isEditable: false),
        AppCommand(id: "system.quit", group: .system, title: "Quit Threading",
                   defaultShortcut: KeyboardShortcut(key: "q", modifiers: .command), isEditable: false),
        AppCommand(id: "system.undo", group: .system, title: "Undo",
                   defaultShortcut: KeyboardShortcut(key: "z", modifiers: .command), isEditable: false),
        AppCommand(id: "system.cut", group: .system, title: "Cut",
                   defaultShortcut: KeyboardShortcut(key: "x", modifiers: .command), isEditable: false),
        AppCommand(id: "system.copy", group: .system, title: "Copy",
                   defaultShortcut: KeyboardShortcut(key: "c", modifiers: .command), isEditable: false),
        AppCommand(id: "system.paste", group: .system, title: "Paste",
                   defaultShortcut: KeyboardShortcut(key: "v", modifiers: .command), isEditable: false),
        AppCommand(id: "system.selectAll", group: .system, title: "Select All",
                   defaultShortcut: KeyboardShortcut(key: "a", modifiers: .command), isEditable: false),
        AppCommand(id: "system.fullScreen", group: .system, title: "Enter Full Screen",
                   defaultShortcut: KeyboardShortcut(key: "f", modifiers: [.command, .control]), isEditable: false),
        AppCommand(id: "system.minimize", group: .system, title: "Minimize",
                   defaultShortcut: KeyboardShortcut(key: "m", modifiers: .command), isEditable: false)
    ]
    // ⌘1–⌘9 select a tab by its place in the strip. Listed so the page can answer "what owns
    // ⌘3", fixed because nine recorder rows would drown the list for a binding nobody re-maps.
    + ID.selectTabNumbers.map { number in
        AppCommand(id: ID.selectTab(number), group: .view, title: "Tab \(number)",
                   defaultShortcut: KeyboardShortcut(key: "\(number)", modifiers: .command),
                   isEditable: false)
    }

    static let all: [AppCommand] = editable + PanelCommands.additionalCommands + fixed

    static func command(id: String) -> AppCommand? {
        all.first { $0.id == id }
    }

    /// The page's sections, in order, skipping any that ended up empty.
    static func grouped() -> [(group: AppCommand.Group, commands: [AppCommand])] {
        AppCommand.Group.allCases.compactMap { group in
            let commands = all.filter { $0.group == group }
            return commands.isEmpty ? nil : (group, commands)
        }
    }
}
