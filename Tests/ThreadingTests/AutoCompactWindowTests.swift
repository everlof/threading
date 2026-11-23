import AppKit
import XCTest
@testable import Threading

/// A Claude chat's own auto-compact window: the value and the spellings it accepts, the record
/// that keeps it, the launch line that states it, and the rows that offer it.
///
/// The launch half asserts against the tokenized launch line — the words the CLI receives — for
/// the reason `AgentPermissionModeTests` gives: a resolver can agree with itself while emitting a
/// flag the CLI never sees.
@MainActor
final class AutoCompactWindowTests: HostedStoreTestCase {

    override func setUp() {
        super.setUp()
        LaunchedAutoCompactWindows.forgetAll()
    }

    override func tearDown() {
        LaunchedAutoCompactWindows.forgetAll()
        super.tearDown()
    }

    // MARK: - Value

    /// Every spelling the CLI's own flag takes, plus the Swedish decimal comma, which is how the
    /// person this was built for writes half a million.
    func testTheCLIsOwnSpellingsParse() {
        let expected: [(String, ClaudeAutoCompactWindow)] = [
            ("auto", .auto),
            (" AUTO ", .auto),
            ("500k", .tokens(500_000)),
            ("500K", .tokens(500_000)),
            ("500000", .tokens(500_000)),
            ("500 000", .tokens(500_000)),
            ("500,000", .tokens(500_000)),
            ("0.5M", .tokens(500_000)),
            ("0,5m", .tokens(500_000)),
            ("1M", .tokens(1_000_000)),
            ("650k", .tokens(650_000)),
            ("100k", .tokens(100_000))
        ]
        for (text, window) in expected {
            XCTAssertEqual(ClaudeAutoCompactWindow(flagValue: text), window, text)
        }
    }

    /// `500` means 500k, as it does to the CLI (`--autocompact 200` is its documented shorthand).
    func testABareCountInTheShorthandRangeMeansThousands() {
        XCTAssertEqual(ClaudeAutoCompactWindow(flagValue: "500"), .tokens(500_000))
        XCTAssertEqual(ClaudeAutoCompactWindow(flagValue: "1000"), .tokens(1_000_000))
    }

    /// A size the flag would refuse is never constructed: stored, it would fail every resume.
    func testSizesTheCLIRefusesAreNeverConstructed() {
        for text in ["", "50k", "99999", "1.5M", "2m", "-500k", "lots", "500kb", "0", "auto-ish", "k"] {
            XCTAssertNil(ClaudeAutoCompactWindow(flagValue: text), text)
        }
        XCTAssertNil(ClaudeAutoCompactWindow(tokens: 99_999))
        XCTAssertNil(ClaudeAutoCompactWindow(tokens: 1_000_001))
        XCTAssertEqual(ClaudeAutoCompactWindow(tokens: 1_000_000), .tokens(1_000_000))
    }

    func testTheFlagValueRoundTrips() {
        let windows = [ClaudeAutoCompactWindow.auto] + ClaudeAutoCompactWindow.presets + [.tokens(650_000)]
        for window in windows {
            XCTAssertEqual(ClaudeAutoCompactWindow(flagValue: window.flagValue), window)
        }
        XCTAssertEqual(ClaudeAutoCompactWindow.tokens(500_000).flagValue, "500000")
        XCTAssertEqual(ClaudeAutoCompactWindow.auto.flagValue, "auto")
    }

    /// Measured against CLI 2.1.312 with `get_context_usage`: 500k compacts at 467k, 300k at
    /// 267k, and the model's 1M at 967k.
    func testCompactionFiresTheMeasuredDistanceBelowTheWindow() {
        XCTAssertEqual(ClaudeAutoCompactWindow.tokens(500_000).compactionThreshold, 467_000)
        XCTAssertEqual(ClaudeAutoCompactWindow.tokens(300_000).compactionThreshold, 267_000)
        XCTAssertEqual(ClaudeAutoCompactWindow.tokens(1_000_000).compactionThreshold, 967_000)
        XCTAssertNil(ClaudeAutoCompactWindow.auto.compactionThreshold)
    }

    func testLabelsUseTheFlagsOwnUnits() {
        XCTAssertEqual(ClaudeAutoCompactWindow.label(tokens: 500_000), "500K")
        XCTAssertEqual(ClaudeAutoCompactWindow.label(tokens: 467_000), "467K")
        XCTAssertEqual(ClaudeAutoCompactWindow.label(tokens: 38_300), "38.3K")
        XCTAssertEqual(ClaudeAutoCompactWindow.label(tokens: 1_000_000), "1M")
        XCTAssertEqual(ClaudeAutoCompactWindow.label(tokens: 512), "512")
    }

    // MARK: - Record

    func testTheChoiceSurvivesARoundTripThroughTheRecord() throws {
        var session = AgentSession(kind: .claude, title: "Chat")

        session.autoCompactWindow = .tokens(300_000)
        XCTAssertEqual(try roundTripped(session).autoCompactWindow, .tokens(300_000))

        session.autoCompactWindow = .auto
        XCTAssertEqual(try roundTripped(session).autoCompactWindow, .auto)

        session.autoCompactWindow = nil
        let encoded = String(decoding: try JSONEncoder().encode(session), as: UTF8.self)
        XCTAssertFalse(encoded.contains("autoCompactWindow"), "no choice must store no key")
    }

    /// A value this build would refuse reads as "chose none" instead of discarding the record,
    /// and nothing reaches the launch line.
    func testAnUnreadableStoredValueReadsAsNoChoice() throws {
        XCTAssertNil(try decodedClaudeSession(storing: #""2M""#).autoCompactWindow)
        XCTAssertNil(try decodedClaudeSession(storing: "500000").autoCompactWindow)
        XCTAssertEqual(try decodedClaudeSession(storing: #""650000""#).autoCompactWindow, .tokens(650_000))
    }

    func testOnlyARuntimeWithTheFlagKeepsAChoice() throws {
        var session = AgentSession(kind: .codex, title: "Codex")
        session.autoCompactWindow = .tokens(300_000)

        XCTAssertNil(try roundTripped(session).autoCompactWindow)
        XCTAssertFalse(AgentKind.codex.supports(.autoCompactWindow))
        XCTAssertTrue(AgentKind.claude.supports(.autoCompactWindow))
    }

    /// A side chat asks about the same context, so it compacts at the same point — and a nil
    /// stays a nil, following the files exactly as the parent does.
    func testASideChatInheritsItsParentsChoice() throws {
        let store = ProjectStore.shared
        let project = try XCTUnwrap(store.addProject(folderURL: try Self.folder(named: "side")))
        defer { store.removeProject(id: project.id) }
        let parent = try XCTUnwrap(store.addSession(to: project.id, kind: .claude, title: "Parent"))
        XCTAssertEqual(store.setAutoCompactWindow(.tokens(300_000), for: parent.id), .applied)
        XCTAssertTrue(store.update(sessionID: parent.id) { $0.resumeState = .resumable(TranscriptID("parent")) }.succeeded)

        let child = try XCTUnwrap(store.addSideChat(of: parent.id))
        XCTAssertEqual(child.autoCompactWindow, .tokens(300_000))
    }

    func testTheStoreRefusesARuntimeWithoutTheFlag() throws {
        let store = ProjectStore.shared
        let project = try XCTUnwrap(store.addProject(folderURL: try Self.folder(named: "codex")))
        defer { store.removeProject(id: project.id) }
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex, title: "Codex"))

        XCTAssertEqual(store.setAutoCompactWindow(.auto, for: session.id), .unsupportedValue)
        XCTAssertNil(store.session(withID: session.id)?.autoCompactWindow)
    }

    // MARK: - Launch Line

    func testAChosenWindowReachesTheTerminalLaunch() throws {
        let words = try Self.terminalWords(for: Self.session(window: .tokens(300_000)))
        XCTAssertEqual(Self.value(after: "--autocompact", in: words), "300000")
    }

    func testAChosenWindowReachesTheNativeLaunch() throws {
        let words = try Self.tokenizing(
            XCTUnwrap(try AgentLauncher.streamPlan(
                for: Self.session(window: .auto, usesNativeUI: true),
                in: Self.project
            ).arguments.last)
        )
        XCTAssertEqual(Self.value(after: "--autocompact", in: words), "auto")
    }

    /// The portable pair a remote host and the Linux preview launch with states it too, on both
    /// the resume and the fresh command.
    func testThePortableTerminalPairStatesTheWindow() throws {
        let pair = ClaudeLaunchCommand.terminalPair(
            for: Self.session(window: .tokens(650_000)),
            executable: "claude",
            permissionMode: nil,
            prompt: nil
        )
        for command in [pair.resume, pair.fresh] {
            let words = try Self.words(of: command.source)
            XCTAssertEqual(Self.value(after: "--autocompact", in: words), "650000")
        }
    }

    /// The common case has to stay silent: with no flag, Claude reads `autoCompactWindow` from
    /// the project's file, which is what every chat that chose nothing should follow.
    func testNoChoiceStatesNoFlag() throws {
        let words = try Self.terminalWords(for: Self.session(window: nil))
        XCTAssertFalse(words.contains("--autocompact"))

        let pair = ClaudeLaunchCommand.terminalPair(
            for: Self.session(window: nil), executable: "claude", permissionMode: nil, prompt: nil
        )
        XCTAssertFalse(try Self.words(of: pair.fresh.source).contains("--autocompact"))
    }

    /// What a launch stated is what a later choice is compared against.
    func testALaunchRemembersWhatItStated() throws {
        let session = Self.session(window: .tokens(300_000))
        XCTAssertFalse(LaunchedAutoCompactWindows.isPending(nil, for: session.id), "no launch, nothing owed")

        _ = try Self.terminalWords(for: session)

        XCTAssertEqual(LaunchedAutoCompactWindows.launch(for: session.id)?.chosen, .tokens(300_000))
        XCTAssertFalse(LaunchedAutoCompactWindows.isPending(.tokens(300_000), for: session.id))
        XCTAssertTrue(LaunchedAutoCompactWindows.isPending(nil, for: session.id))
        XCTAssertTrue(LaunchedAutoCompactWindows.isPending(.auto, for: session.id))
    }

    // MARK: - Resolution

    func testTheChatsOwnChoiceOutranksWhatItInherits() {
        let inherited = ResolvedAutoCompactWindow(
            window: .tokens(500_000),
            source: .settings(.project, isPerModel: false)
        )

        XCTAssertEqual(
            ResolvedAutoCompactWindow.effective(selected: .auto, inherited: inherited),
            ResolvedAutoCompactWindow(window: .auto, source: .chat)
        )
        XCTAssertEqual(ResolvedAutoCompactWindow.effective(selected: nil, inherited: inherited), inherited)
        XCTAssertTrue(inherited.isInherited)
    }

    /// The CLI takes the smaller of the window and the model's own.
    func testTheModelsWindowCapsAFixedOne() {
        let fixed = ResolvedAutoCompactWindow(window: .tokens(500_000), source: .chat)
        XCTAssertEqual(fixed.tokens(), 500_000)
        XCTAssertEqual(fixed.tokens(modelWindow: 200_000), 200_000)
        XCTAssertEqual(fixed.compactionThreshold(modelWindow: 200_000), 167_000)

        let auto = ResolvedAutoCompactWindow(window: .auto, source: .claudeDefault)
        XCTAssertNil(auto.tokens(), "auto's size is the model's, which is unknown here")
        XCTAssertEqual(auto.compactionThreshold(modelWindow: 1_000_000), 967_000)
    }

    // MARK: - Rows

    /// The row the chat follows is marked where it stands, names its file, and answers nil — so
    /// choosing it keeps the chat following the file rather than pinning today's number.
    func testTheRowTheChatFollowsNamesItsSourceAndAnswersNil() throws {
        let inherited = ResolvedAutoCompactWindow(
            window: .tokens(500_000),
            source: .settings(.project, isPerModel: false)
        )
        var chosen: [ClaudeAutoCompactWindow?] = []
        let rows = AutoCompactPresentation.rows(
            for: .init(selected: nil, inherited: inherited, contextTokens: nil),
            note: AutoCompactPresentation.nextStartNote,
            onChoose: { chosen.append($0) },
            onOtherSize: {},
            onRestart: nil
        )
        let items = Self.items(rows)
        let marked = L10n.format("%@  (%@)", "500K", AutoCompactPresentation.sourceQualifier(inherited.source))

        XCTAssertEqual(items.map(\.title), [
            AutoCompactPresentation.autoTitle, "200K", "300K", "400K", marked, "750K", "1M",
            AutoCompactPresentation.otherSizeTitle, AutoCompactPresentation.nextStartNote
        ])
        XCTAssertEqual(items.filter(\.isSelected).map(\.title), [marked])
        XCTAssertFalse(try XCTUnwrap(items.last).isEnabled, "the note is a sentence, not a choice")

        try XCTUnwrap(items.first { $0.title == marked }?.onChoose)()
        try XCTUnwrap(items.first { $0.title == "300K" }?.onChoose)()
        try XCTUnwrap(items.first { $0.title == AutoCompactPresentation.autoTitle }?.onChoose)()
        XCTAssertEqual(chosen, [nil, .tokens(300_000), .auto])
    }

    /// A size that is no preset — inherited or chosen — gets its own row in ascending order.
    func testASizeThatIsNoPresetStillGetsItsRow() {
        let inherited = ResolvedAutoCompactWindow(
            window: .tokens(450_000),
            source: .settings(.user, isPerModel: true)
        )
        let items = Self.items(AutoCompactPresentation.rows(
            for: .init(selected: .tokens(650_000), inherited: inherited, contextTokens: nil),
            note: nil,
            onChoose: { _ in },
            onOtherSize: {},
            onRestart: nil
        ))
        let marked = L10n.format("%@  (%@)", "450K", AutoCompactPresentation.sourceQualifier(inherited.source))

        XCTAssertEqual(items.map(\.title), [
            AutoCompactPresentation.autoTitle, "200K", "300K", "400K", marked, "500K", "650K",
            "750K", "1M", AutoCompactPresentation.otherSizeTitle
        ])
        XCTAssertEqual(items.filter(\.isSelected).map(\.title), ["650K"])
    }

    /// With no file stating a window, Auto is the inherited row and answers nil.
    func testWithNothingStatedAutoIsTheRowTheChatFollows() throws {
        var chosen: [ClaudeAutoCompactWindow?] = []
        let inherited = ResolvedAutoCompactWindow(window: .auto, source: .claudeDefault)
        let items = Self.items(AutoCompactPresentation.rows(
            for: .init(selected: nil, inherited: inherited, contextTokens: nil),
            note: nil,
            onChoose: { chosen.append($0) },
            onOtherSize: {},
            onRestart: nil
        ))
        let auto = try XCTUnwrap(items.first)

        XCTAssertEqual(
            auto.title,
            L10n.format("%@  (%@)", AutoCompactPresentation.autoTitle, AutoCompactPresentation.sourceQualifier(.claudeDefault))
        )
        XCTAssertTrue(auto.isSelected)
        try XCTUnwrap(auto.onChoose)()
        XCTAssertEqual(chosen, [nil])
    }

    /// A window the context has already outgrown says so before it is chosen.
    func testASizeTheContextAlreadyOutgrewSaysItCompactsAtTheNextMessage() throws {
        let items = Self.items(AutoCompactPresentation.rows(
            for: .init(
                selected: nil,
                inherited: .init(window: .tokens(500_000), source: .settings(.project, isPerModel: false)),
                contextTokens: 290_000
            ),
            note: nil,
            onChoose: { _ in },
            onOtherSize: {},
            onRestart: nil
        ))
        let now = L10n.string("Compacts at the next message")

        XCTAssertEqual(items.first { $0.title == "200K" }?.subtitle, now)
        XCTAssertEqual(items.first { $0.title == "300K" }?.subtitle, now, "300K compacts at 267K")
        XCTAssertNil(items.first { $0.title == "400K" }?.subtitle)
    }

    func testRestartIsOfferedOnlyWhenTheCallerCanRestart() throws {
        let reading = AutoCompactPresentation.Reading(
            selected: nil,
            inherited: .init(window: .auto, source: .claudeDefault),
            contextTokens: nil
        )
        var restarted = false
        let without = Self.items(AutoCompactPresentation.rows(
            for: reading, note: nil, onChoose: { _ in }, onOtherSize: {}, onRestart: nil
        ))
        let with = Self.items(AutoCompactPresentation.rows(
            for: reading, note: nil, onChoose: { _ in }, onOtherSize: {}, onRestart: { restarted = true }
        ))

        XCTAssertFalse(without.contains { $0.title == AutoCompactPresentation.restartTitle })
        let restart = try XCTUnwrap(with.last)
        XCTAssertEqual(restart.title, AutoCompactPresentation.restartTitle)
        try XCTUnwrap(restart.onChoose)()
        XCTAssertTrue(restarted)
    }

    /// The hover line every Claude chat carries names the value and the file.
    func testTheSummaryNamesTheValueAndItsSource() {
        let reading = AutoCompactPresentation.Reading(
            selected: nil,
            inherited: .init(window: .tokens(500_000), source: .settings(.project, isPerModel: false)),
            contextTokens: 38_300
        )
        XCTAssertEqual(
            AutoCompactPresentation.summary(reading),
            L10n.format("Auto-compact: %@ (%@)", "500K", AutoCompactPresentation.sourceQualifier(.settings(.project, isPerModel: false)))
        )
    }

    // MARK: - Conduct

    /// Only a chat with its own window marks its row; following the file is the quiet case.
    func testAChatWithItsOwnWindowSaysSoOnItsRow() {
        XCTAssertNil(RowConductSummary.session(
            muted: nil, inheritedMuted: false,
            limitRecovery: nil, inheritedLimitRecovery: .flagOnly,
            autoCompactWindow: nil
        ))

        let summary = RowConductSummary.session(
            muted: nil, inheritedMuted: false,
            limitRecovery: nil, inheritedLimitRecovery: .flagOnly,
            autoCompactWindow: .tokens(300_000)
        )
        XCTAssertEqual(summary?.statements, [RowConductStrings.autoCompact(.tokens(300_000))])
    }

    // MARK: - Context From The Transcript

    /// The newest main-conversation answer says how full the context is; a subagent's record
    /// after it describes a different context.
    func testTheNewestAnswerSaysHowFullTheContextIs() throws {
        let url = try Self.transcript([
            #"{"type":"assistant","isSidechain":false,"message":{"usage":{"input_tokens":2,"cache_creation_input_tokens":39645,"cache_read_input_tokens":29081,"output_tokens":700}}}"#,
            #"{"type":"assistant","isSidechain":true,"message":{"usage":{"input_tokens":9,"cache_creation_input_tokens":900000,"cache_read_input_tokens":0,"output_tokens":1}}}"#,
            #"{"type":"user","message":{"content":"ok"}}"#
        ])
        XCTAssertEqual(ClaudeTranscriptContext.newestContextTokens(at: url), 69_428)
    }

    /// A compaction is the reading until the next answer lands: what the summary left behind.
    func testACompactionIsTheReadingUntilTheNextAnswer() throws {
        let compacted = try Self.transcript([
            #"{"type":"assistant","message":{"usage":{"input_tokens":2,"cache_creation_input_tokens":0,"cache_read_input_tokens":307000,"output_tokens":791}}}"#,
            #"{"type":"system","subtype":"compact_boundary","compactMetadata":{"trigger":"auto","preTokens":307793,"postTokens":22162}}"#
        ])
        XCTAssertEqual(ClaudeTranscriptContext.newestContextTokens(at: compacted), 22_162)

        let answeredSince = try Self.transcript([
            #"{"type":"system","subtype":"compact_boundary","compactMetadata":{"postTokens":22162}}"#,
            #"{"type":"assistant","message":{"usage":{"input_tokens":1,"cache_creation_input_tokens":3000,"cache_read_input_tokens":22000,"output_tokens":500}}}"#
        ])
        XCTAssertEqual(ClaudeTranscriptContext.newestContextTokens(at: answeredSince), 25_501)
    }

    /// The CLI's synthetic error records carry zero usage; they are not a reading of zero.
    func testASyntheticRecordWithNoUsageIsNotAReading() throws {
        let url = try Self.transcript([
            #"{"type":"assistant","message":{"usage":{"input_tokens":10,"cache_creation_input_tokens":0,"cache_read_input_tokens":40000,"output_tokens":90}}}"#,
            #"{"type":"assistant","message":{"model":"<synthetic>","usage":{"input_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0}}}"#
        ])
        XCTAssertEqual(ClaudeTranscriptContext.newestContextTokens(at: url), 40_100)
    }

    // MARK: - Helpers

    private static let project = Project(name: "p", folderURL: URL(fileURLWithPath: "/tmp/p"))

    private static func session(
        window: ClaudeAutoCompactWindow?,
        usesNativeUI: Bool = false
    ) -> AgentSession {
        var session = AgentSession(kind: .claude, title: "t", usesNativeUI: usesNativeUI)
        session.autoCompactWindow = window
        return session
    }

    private func roundTripped(_ session: AgentSession) throws -> AgentSession {
        try JSONDecoder().decode(AgentSession.self, from: JSONEncoder().encode(session))
    }

    /// A Claude record with `autoCompactWindow` replaced by raw JSON, as an older or newer build
    /// might have written it.
    private func decodedClaudeSession(storing rawValue: String) throws -> AgentSession {
        let session = AgentSession(kind: .claude, title: "Chat")
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as? [String: Any]
        )
        object[ClaudeAutoCompactWindowDefaults.settingsKey] = try JSONSerialization.jsonObject(
            with: Data(rawValue.utf8),
            options: .fragmentsAllowed
        )
        return try JSONDecoder().decode(
            AgentSession.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
    }

    private static func items(_ entries: [ThemedMenuEntry]) -> [ThemedMenuItem] {
        entries.compactMap {
            guard case .item(let item) = $0 else { return nil }
            return item
        }
    }

    private static func folder(named name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("auto-compact-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func transcript(_ lines: [String]) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("auto-compact-context-\(UUID().uuidString).jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        return url
    }

    private static func terminalWords(for session: AgentSession) throws -> [String] {
        try tokenizing(XCTUnwrap(try AgentLauncher.plan(for: session, in: project).arguments.last))
    }

    private static func value(after flag: String, in words: [String]) -> String? {
        guard let index = words.firstIndex(of: flag), index + 1 < words.count else { return nil }
        return words[index + 1]
    }

    /// The words after `cd … && exec`, split by the same shell that will run them.
    private static func tokenizing(_ launchLine: String) throws -> [String] {
        let marker = "&& \(ShellCommand(word: "exec").source) "
        let prefix = try XCTUnwrap(
            launchLine.range(of: marker),
            "the launch line stopped being 'cd' … && 'exec' …"
        )
        return try words(of: String(launchLine[prefix.upperBound...]))
    }

    private static func words(of source: String) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "set -- \(source); printf '%s\u{1}' \"$@\""]

        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()

        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return String(decoding: data, as: UTF8.self)
            .split(separator: "\u{1}", omittingEmptySubsequences: false)
            .dropLast()
            .map(String.init)
    }
}
