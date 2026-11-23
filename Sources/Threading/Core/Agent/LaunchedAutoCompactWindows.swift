import Foundation
import os

// MARK: - Launched Auto-Compact Windows

/// The auto-compact choice each chat's process was last started with.
///
/// A choice made while a chat runs reaches the record and not the process — Claude reads
/// `--autocompact` once — so a surface that names the window has two answers to give and needs
/// both: what the next start will use, and whether that is still waiting for one. Recorded where
/// the launch line is built, which is the only place that knows what the process was told.
///
/// Memory only, by design: a process that outlived the app under `threading-ptyd` was started by a
/// previous run, and an unknown launch says nothing rather than claim a restart is owed.
enum LaunchedAutoCompactWindows {

    // MARK: - Types

    /// What a launch stated. `chosen` is nil for a launch that left Claude's files deciding.
    struct Launch: Equatable, Sendable {
        let chosen: ClaudeAutoCompactWindow?
    }

    // MARK: - Properties

    /// Bounded by the sessions launched in one run of the app, and keyed by session.
    private static let launches = OSAllocatedUnfairLock(initialState: [SessionID: Launch]())

    // MARK: - Public Methods

    static func record(_ chosen: ClaudeAutoCompactWindow?, for sessionID: SessionID) {
        launches.withLock { $0[sessionID] = Launch(chosen: chosen) }
    }

    /// What the running process was told, or nil when this run of the app never launched it.
    static func launch(for sessionID: SessionID) -> Launch? {
        launches.withLock { $0[sessionID] }
    }

    /// Whether a choice made since the last launch is still waiting for the next one.
    static func isPending(_ chosen: ClaudeAutoCompactWindow?, for sessionID: SessionID) -> Bool {
        guard let launch = launch(for: sessionID) else { return false }
        return launch.chosen != chosen
    }

    /// Drops every record, so a test starts from nothing.
    static func forgetAll() {
        launches.withLock { $0.removeAll() }
    }
}
