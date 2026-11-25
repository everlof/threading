import Foundation

// MARK: - Session Launch Failure

/// What a launch that died on the way up left behind.
///
/// A session whose agent exits after a long working run is *finished*; a session whose agent
/// exits a second after starting has **failed**, and the two are told apart here rather than at
/// every place that reacts to an exit. Only the second kind produces a record.
///
/// The distinction is not cosmetic. Threading's answer to an ordinary exit is to tear the
/// terminal down and offer the conversation back — which, for a failure, destroys the only
/// account of what went wrong. A resume that Codex refuses prints its reason to the terminal,
/// exits 1, and is gone from the screen inside a hundred milliseconds; the exit code was already
/// stored (`AgentSession.lastExitCode`) and read by nothing. This record is what makes that
/// moment survivable: it keeps the words, so the pane can say them, the user can copy them, a
/// report can carry them, and a recovery agent can be briefed with them.
///
/// It is provider-neutral by construction. Nothing here names a runtime — a missing executable,
/// a refused identifier, an expired login and a corrupt transcript all arrive as the same shape,
/// because the handling they need is the same and only the words differ.
struct SessionLaunchFailure: Codable, Equatable {

    static let missingProjectFolderCause = "project-folder-missing"

    // MARK: - Types

    /// Whether the process said this, or Threading knew before starting one.
    enum Origin: String, Codable {
        /// A process launched and exited without ever becoming useful.
        case processExit
        /// A preflight check refused the launch, so no process was started.
        ///
        /// Worth its own case rather than a synthetic exit code: "we did not try" and "we tried
        /// and it died" lead to different words and different offers, and a preflight refusal
        /// has no captured screen to show.
        case preflight
    }

    // MARK: - Properties

    let origin: Origin

    /// The process's exit status, when there was a process. Nil for a preflight refusal and for
    /// a process that ended without one — a signal, or a PTY that closed first.
    let exitCode: Int32?

    /// How long the process lived. Nil for a preflight refusal.
    ///
    /// Kept rather than recomputed because the threshold that classified this failure may move,
    /// and a stored record must still say what was actually measured.
    let ranFor: TimeInterval?

    let detectedAt: Date

    /// One line for the band: what happened, in the user's terms.
    let summary: String

    /// The captured evidence, already bounded and stripped of blank rows.
    ///
    /// For a process exit this is the tail of the terminal screen — whatever the agent printed
    /// on its way out. It is arbitrary program output, so it is never sent anywhere on its own:
    /// it is shown to the user, and every route off this machine puts it in front of them first.
    let detail: [String]

    /// The conversation file a recovery attempt would work on, when one is known.
    ///
    /// Stored as a path rather than resolved later because the account that owns it can be
    /// re-routed, and a record must keep naming the file that actually failed.
    let transcriptPath: String?

    /// A stable slug for a cause Threading recognises, or nil for one it does not.
    ///
    /// Recognising a cause only ever *adds* — a better sentence, a more specific offer. Nothing
    /// branches on this being nil, because the unrecognised case is the common one and must
    /// stay fully handled.
    let knownCause: String?

    /// What was being launched, as decided when the launch was planned. Nil for a record made
    /// before this existed, and for a refusal that came before any plan.
    ///
    /// Snapshotted rather than read back from the session at report time: a person who changes
    /// the mode after a failure and then reports it would otherwise send the new value as the
    /// one that failed. A report of a resumed Codex chat said "Codex stopped right after
    /// starting" and nothing else; the cause turned out to be one setting this would have named.
    let context: SessionLaunchContext?

    // MARK: - Initialization

    init(
        origin: Origin,
        exitCode: Int32? = nil,
        ranFor: TimeInterval? = nil,
        detectedAt: Date = Date(),
        summary: String,
        detail: [String] = [],
        transcriptPath: String? = nil,
        knownCause: String? = nil,
        context: SessionLaunchContext? = nil
    ) {
        self.origin = origin
        self.exitCode = exitCode
        self.ranFor = ranFor
        self.detectedAt = detectedAt
        self.summary = summary
        self.detail = SessionLaunchFailure.bounded(detail)
        self.transcriptPath = transcriptPath
        self.knownCause = knownCause
        self.context = context
    }

    /// The same record, carrying the launch it came from. A refusal is usually built where the
    /// plan is not in reach; the controller that holds both attaches it.
    func with(context: SessionLaunchContext?) -> SessionLaunchFailure {
        guard self.context == nil, let context else { return self }
        return SessionLaunchFailure(origin: origin, exitCode: exitCode, ranFor: ranFor,
                                    detectedAt: detectedAt, summary: summary, detail: detail,
                                    transcriptPath: transcriptPath, knownCause: knownCause,
                                    context: context)
    }

    // MARK: - Public Methods

    /// The stored record that will refuse a reopen of this session, if there is one.
    ///
    /// Asked in two places that must never disagree: the pane, where selecting a row is the
    /// reopen gesture, and the remote resume route, where a phone tapping the row is. The Mac
    /// answering "starting" to a resume it was never going to perform is what left a phone
    /// holding an opening loader until the startup deadline ran out (2026-09-20).
    ///
    /// A session with a live surface is excluded for the same reason the pane excludes it: the
    /// record describes an attempt that is over, and something is already running.
    static func refusingReopen(
        of session: AgentSession,
        hasLiveSurface: Bool
    ) -> SessionLaunchFailure? {
        guard let failure = session.lastLaunchFailure, !hasLiveSurface else { return nil }
        return failure
    }

    /// Whether an exit looks like a failure to launch rather than an agent finishing.
    ///
    /// Two facts, both required. A non-zero status alone would catch every agent the user quits
    /// with a signal or a non-zero `/exit`; a short life alone would catch a session opened and
    /// closed on purpose. Together they describe the thing that has no other explanation: a
    /// process that was asked to start, said something, and was gone before it could be used.
    static func looksLikeLaunchFailure(exitCode: Int32?, ranFor: TimeInterval) -> Bool {
        guard let exitCode, exitCode != 0 else { return false }
        return ranFor < SessionLaunchFailureDefaults.youngProcessWindow
    }

    /// The record as text, for Copy Details and for anything that has to read it as prose.
    ///
    /// Paths under the home folder are written from `~`: the account name is in the path and
    /// says nothing about the failure.
    var report: String {
        var lines = [summary]
        if let exitCode {
            lines.append(L10n.format("Exit code: %@", String(exitCode)))
        }
        if let ranFor {
            lines.append(L10n.format("Ran for: %@",
                                     String(format: SessionLaunchFailureDefaults.secondsFormat, ranFor)))
        }
        if let transcriptPath {
            lines.append(L10n.format("Conversation file: %@",
                                     SessionLaunchFailure.homeRelative(transcriptPath)))
        }
        if let context {
            lines.append("")
            lines.append(contentsOf: context.reportLines)
        }
        if !detail.isEmpty {
            lines.append("")
            lines.append(contentsOf: detail)
        }
        return lines.joined(separator: "\n")
    }

    static func homeRelative(_ path: String) -> String {
        let home = NSHomeDirectory()
        guard path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }

    // MARK: - Private Methods

    /// Keeps the tail, drops the blanks, and clips a line no reader benefits from.
    ///
    /// The tail rather than the head: a program that prints a banner and then fails puts the
    /// reason last, and the banner is the part already visible everywhere else. Clipping is per
    /// line as well as per record because one wrapped 400-column error would otherwise spend the
    /// whole budget saying one thing.
    private static func bounded(_ lines: [String]) -> [String] {
        let meaningful = lines
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { line -> String in
                guard line.count > SessionLaunchFailureDefaults.capturedLineLength else { return line }
                return String(line.prefix(SessionLaunchFailureDefaults.capturedLineLength))
                    + SessionLaunchFailureDefaults.clipMarker
            }

        guard meaningful.count > SessionLaunchFailureDefaults.capturedLineCount else {
            return meaningful
        }
        return Array(meaningful.suffix(SessionLaunchFailureDefaults.capturedLineCount))
    }
}

// MARK: - Defaults

enum SessionLaunchFailureDefaults {

    /// How briefly a process must live for its non-zero exit to read as a failed launch.
    ///
    /// Generous on purpose. The failures this catches are decided in milliseconds — a refused
    /// identifier, a missing executable, a transcript the runtime will not open — while the
    /// nearest false positive is a user quitting an agent they only just started, which costs
    /// them one dismissible band. The asymmetry says to be generous.
    static let youngProcessWindow: TimeInterval = 5

    /// How many screen lines a captured failure keeps.
    static let capturedLineCount = 40

    /// How wide one of them may be before it is clipped.
    static let capturedLineLength = 400

    static let clipMarker = "…"

    /// Seconds to one decimal, which is the precision `youngProcessWindow` is judged at.
    static let secondsFormat = "%.1f s"
}

// MARK: - Session Launch Context

/// The decisions behind one launch, kept with its failure so a report says what was started.
///
/// Every field is a setting or a closed token, never conversation text: the report it renders
/// into is reviewed, but nothing here needs reviewing. Provider-neutral like the record: the
/// runtime is a value carried, not a branch taken.
struct SessionLaunchContext: Codable, Equatable {

    // MARK: - Types

    enum Surface: String, Codable { case terminal, native }

    enum Start: String, Codable { case new, resume }

    /// Which program ran: the installation Threading manages, one the person selected in
    /// Settings, or whatever a remote host has.
    enum Client: String, Codable { case managed, selected, remoteHost }

    enum ModeSource: String, Codable { case chat, appDefault }

    /// Where the agent ran. A managed workspace is the one with a state worth naming.
    enum Place: String, Codable { case projectFolder, managedWorkspace, automationWorkspace }

    // MARK: - Properties

    let runtime: AgentKind
    let client: Client
    let clientVersion: String?
    let surface: Surface
    let start: Start
    let permissionMode: AgentPermissionMode?
    let permissionModeSource: ModeSource?
    /// A mode was chosen but the launch could not carry it — a resumed Codex terminal, which
    /// keeps the posture saved in its conversation.
    let permissionModeWithheld: Bool
    let model: String?
    let reasoningEffort: String?
    let fastMode: Bool?
    let usesAlternateAccount: Bool
    let place: Place
    let workspaceState: String?
    /// A log the launch keeps of its own, such as the private Codex server's standard error.
    let launcherLog: String?

    // MARK: - Report

    var reportLines: [String] {
        var lines = [L10n.string("Launch")]
        let version = clientVersion.map { "\(runtime.displayName) \($0)" } ?? runtime.displayName
        lines.append(L10n.format("Client: %@", "\(version), \(clientTitle)"))
        lines.append(L10n.format("Chat: %@", "\(surfaceTitle), \(startTitle)"))
        lines.append(L10n.format("Permission mode: %@", permissionTitle))
        if let model { lines.append(L10n.format("Model: %@", model)) }
        if let reasoningEffort { lines.append(L10n.format("Effort: %@", reasoningEffort)) }
        if let fastMode {
            lines.append(L10n.format("Speed: %@",
                                     fastMode ? L10n.string("Fast") : L10n.string("Standard")))
        }
        lines.append(L10n.format("Account: %@", usesAlternateAccount
            ? L10n.string("another login") : L10n.string("the default login")))
        lines.append(L10n.format("Runs in: %@", placeTitle))
        if let launcherLog {
            lines.append(L10n.format("Launcher log: %@", SessionLaunchFailure.homeRelative(launcherLog)))
        }
        return lines
    }

    private var clientTitle: String {
        switch client {
        case .managed: L10n.string("installed by Threading")
        case .selected: L10n.string("chosen in Settings")
        case .remoteHost: L10n.string("on the remote host")
        }
    }

    private var surfaceTitle: String {
        switch surface {
        case .terminal: L10n.string("terminal")
        case .native: L10n.string("native")
        }
    }

    private var startTitle: String {
        switch start {
        case .new: L10n.string("new conversation")
        case .resume: L10n.string("resumed conversation")
        }
    }

    private var permissionTitle: String {
        guard let permissionMode else { return L10n.string("Agent's Setting") }
        var title = permissionMode.displayName(for: runtime)
        switch permissionModeSource {
        case .chat: title += ", " + L10n.string("set on this chat")
        case .appDefault: title += ", " + L10n.string("from Settings")
        case nil: break
        }
        if permissionModeWithheld {
            title += "; " + L10n.string("not sent, the conversation keeps its own")
        }
        return title
    }

    private var placeTitle: String {
        switch place {
        case .projectFolder:
            L10n.string("the project folder")
        case .managedWorkspace:
            workspaceState.map { L10n.format("a managed workspace (%@)", $0) }
                ?? L10n.string("a managed workspace")
        case .automationWorkspace:
            L10n.string("an automation workspace")
        }
    }
}
