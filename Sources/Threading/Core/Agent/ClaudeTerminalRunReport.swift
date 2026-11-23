import Foundation

// MARK: - Claude Terminal Run Report

/// What a Claude terminal last told its status line it was running, beside the choice it was
/// launched with.
///
/// A chat's stored model and effort are launch arguments: every relaunch states them again as
/// `--model` and `--effort`, and the CLI ranks a command-line flag above every setting —
/// including the default `/model` saves. So a chat started on one model and switched to another
/// inside its terminal went back to the first at every relaunch (an app restart, a checkout move,
/// an idle-stopped agent woken by a prompt) and said nothing. A user's report measured it: about
/// 1,050 replies of one chat ran on a model the user had switched away from, each stretch on the
/// chosen one ending at the next launch.
///
/// Claude hands its status line the running model and effort on every refresh (`model.id`,
/// `effort.level`, measured on 2.1.304), and Threading already owns that command in every local
/// terminal it launches. `ClaudeStatusLineSettings.feedCommand` therefore also saves the input for
/// this one chat, stamped with the choice the launch stated, and before the next relaunch
/// `correctedChoice(stored:report:)` decides whether the chat changed itself.
///
/// The launch travels inside the file because nothing else records it, and because the stored
/// choice can change while no terminal runs: the native surface's own picker writes it. A report
/// stamped with a choice the record no longer holds describes a run Threading has since
/// overridden, so it is not evidence about the current choice.
enum ClaudeTerminalRunReport {

    // MARK: - Types

    /// The two values a Claude launch states, exactly as the session record holds them.
    struct Choice: Codable, Equatable, Sendable {
        var model: String?
        var reasoningEffort: String?

        init(model: String?, reasoningEffort: String?) {
            self.model = model
            self.reasoningEffort = reasoningEffort
        }

        init(_ session: AgentSession) {
            self.init(model: session.model, reasoningEffort: session.reasoningEffort)
        }
    }

    /// One saved report: the choice its run was launched with and what Claude said it ran.
    struct Reading: Equatable, Sendable {
        let launch: Choice
        let model: String?
        let reasoningEffort: String?
    }

    /// Where the status line saves one chat's report, and the launch it stamps it with.
    struct Destination: Equatable, Sendable {
        let file: URL
        let launch: Choice
    }

    /// The file as the status-line command writes it: the launch around Claude's own input.
    private struct Envelope: Decodable {
        let launch: Choice
        let status: Status
    }

    /// The two facts read out of Claude's status-line input. Everything else in it is ignored.
    private struct Status: Decodable {
        struct Model: Decodable {
            let id: String?
        }

        struct Effort: Decodable {
            let level: String?
        }

        let model: Model?
        let effort: Effort?
    }

    // MARK: - Public Methods

    /// Where this session's terminal saves its report, stamped with the choice it launches with.
    static func destination(for session: AgentSession) -> Destination {
        Destination(
            file: MCPSessionRegistry.statusLineReportFile(for: session.id),
            launch: Choice(session)
        )
    }

    /// The stamp the status-line command writes ahead of Claude's input.
    static func launchJSON(_ choice: Choice) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(choice) else {
            return ClaudeTerminalRunReportDefaults.emptyLaunchJSON
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// The report a terminal saved, or nil when there is none or it cannot be read.
    ///
    /// A bounded file read, so never on the main actor: a relaunch asks for it from
    /// `AgentSessionViewController`'s preflight, off the main queue.
    static func read(from file: URL) -> Reading? {
        guard let data = try? BoundedFileReader.read(
            file,
            maximumBytes: ClaudeTerminalRunReportDefaults.maximumBytes
        ),
            let envelope = try? JSONDecoder().decode(Envelope.self, from: data)
        else { return nil }

        return Reading(
            launch: envelope.launch,
            model: nonEmpty(envelope.status.model?.id),
            reasoningEffort: nonEmpty(envelope.status.effort?.level)
        )
    }

    /// The choice a relaunch should state so the chat resumes on what it last ran, or nil to
    /// keep the stored one.
    ///
    /// - **A report from a launch the record no longer matches is not evidence.** Threading has
    ///   replaced that choice since, and the newer choice stands.
    /// - **A pinned model the chat no longer runs is dropped, not replaced.** `/model` saves its
    ///   answer as the login's default (2.1.304 says "saved as your default for new sessions"),
    ///   so a relaunch with no `--model` resumes on exactly what was picked, `[1m]` included —
    ///   which the status line's `model.id` does not carry. Naming the reported id instead would
    ///   freeze an alias at one version and could lose the long context.
    /// - **A pinned effort the chat no longer runs is replaced by the one it does.** `/effort`
    ///   lasts "this session only", so the stored value is the only thing that can carry it
    ///   across a relaunch.
    /// - **Nothing pinned, nothing to correct.** With no flag the CLI's own defaults decide,
    ///   exactly as they would for `claude --resume` outside Threading.
    /// - **A model this cannot read is never judged.** `opusplan` or an organisation's own id may
    ///   legitimately run under another name.
    static func correctedChoice(stored: Choice, report: Reading) -> Choice? {
        guard report.launch == stored else { return nil }

        var corrected = stored
        if let pinned = stored.model,
           let running = report.model,
           runs(running, insteadOf: pinned) {
            corrected.model = nil
        }
        if let pinned = stored.reasoningEffort,
           let running = report.reasoningEffort,
           running != pinned,
           AgentDefaults.claudeReasoningEfforts.contains(running) {
            corrected.reasoningEffort = running
        }
        return corrected == stored ? nil : corrected
    }

    // MARK: - Private Methods

    /// Whether the running id names a different model from the pinned one, by tier and version.
    ///
    /// An alias pins a tier only, so any version of that tier still counts as the pin. The
    /// long-context suffix is ignored, because the status line reports the id without one.
    private static func runs(_ running: String, insteadOf pinned: String) -> Bool {
        guard let pin = ModelName.read(pinned),
              let run = ModelName.read(running)
        else { return false }

        guard ModelName.tier(of: pinned) == ModelName.tier(of: running) else { return true }
        guard let pinnedVersion = pin.version, let runningVersion = run.version else { return false }
        return pinnedVersion != runningVersion
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

// MARK: - Defaults

enum ClaudeTerminalRunReportDefaults {
    /// The CLI's input is a couple of kilobytes (2.1.304); a file far beyond that is not one
    /// this wrote, and is ignored rather than read.
    static let maximumBytes = 64 * 1024

    /// The `printf` format the status-line command writes the file with: the launch stamp, then
    /// Claude's input verbatim. Its keys are `Envelope`'s.
    static let envelopeFormat = #"{"launch":%s,"status":%s}"#

    /// A launch that pins nothing, which is also what an unencodable one reads as.
    static let emptyLaunchJSON = "{}"
}
