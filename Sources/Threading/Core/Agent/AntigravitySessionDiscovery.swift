import Foundation

/// Recovers the conversation id `agy` minted for a freshly launched terminal.
///
/// `agy` takes no id for a new conversation — `--conversation <new uuid>` answers "not found" — and
/// its terminal records no directory for the conversation it opens: the `workspace_uris` its own
/// index keeps for Chat and print-mode conversations stays empty for one started in the TUI
/// (findings §6.13). Two things do tie a terminal to its conversation:
///
/// - `history.jsonl`, the TUI's input history, stores every message typed or pasted into it with the
///   `workspace` it was sent from and the `conversationId` it went to. It does not record the opening
///   passed with `--prompt-interactive`, but it does follow a `/resume` into an older conversation.
/// - The conversation's own file, `conversations/<id>.db`, appears about two seconds after a launch
///   that carries an opening message.
///
/// The history decides when it has an answer; otherwise the one conversation file created right
/// after the launch does. An id another Threading session already holds is never a candidate, and
/// two candidates stay pending, the way concurrent Codex launches do.
enum AntigravitySessionDiscovery {

    // MARK: - Public Methods

    /// Polls for the conversation this launch opened. Completion is always delivered on the main
    /// actor.
    @MainActor
    static func discoverSessionID(
        projectPath: String,
        launchedAt: Date,
        excluding claimedIDs: Set<String>,
        completion: @escaping @MainActor @Sendable (TranscriptID?) -> Void
    ) {
        let history = AntigravityDiscoveryDefaults.inputHistory
        let store = AntigravityDiscoveryDefaults.conversationStore
        DispatchQueue.global(qos: .utility).async {
            var attemptsRemaining = AntigravityDiscoveryDefaults.maxAttempts
            while attemptsRemaining > 0 {
                if let sessionID = sessionID(
                    history: history, store: store, projectPath: projectPath,
                    launchedAt: launchedAt, excluding: claimedIDs
                ) {
                    Task { @MainActor in completion(sessionID) }
                    return
                }
                attemptsRemaining -= 1
                if attemptsRemaining > 0 {
                    Thread.sleep(forTimeInterval: AntigravityDiscoveryDefaults.pollInterval)
                }
            }
            ThreadingLogger.agent.warning(
                "Antigravity conversation discovery timed out for \(projectPath, privacy: .private(mask: .hash))"
            )
            Task { @MainActor in completion(nil) }
        }
    }

    /// The pure selection, internal so fixtures can pin both sources.
    static func sessionID(
        history: URL,
        store: URL,
        projectPath: String,
        launchedAt: Date,
        excluding claimedIDs: Set<String>
    ) -> TranscriptID? {
        let cutoff = launchedAt.addingTimeInterval(-AntigravityDiscoveryDefaults.clockSlack)
        let typed = historyConversations(in: history, projectPath: projectPath, since: cutoff)
            .filter { !claimedIDs.contains($0) }
        if !typed.isEmpty {
            return typed.count == 1 ? TranscriptID(typed[0]) : nil
        }
        let opened = conversationsCreated(
            in: store,
            between: cutoff,
            and: launchedAt.addingTimeInterval(AntigravityDiscoveryDefaults.openingWindow)
        ).filter { !claimedIDs.contains($0) }
        return opened.count == 1 ? TranscriptID(opened[0]) : nil
    }

    // MARK: - Private Methods

    private struct HistoryEntry: Decodable {
        /// Milliseconds since 1970, written as a JSON number.
        let timestamp: Double
        let workspace: String
        let conversationId: String
    }

    /// The distinct conversations this directory's terminal input went to since the cutoff, in the
    /// order they were first written to. Only the newest part of the file is read.
    private static func historyConversations(in url: URL, projectPath: String, since cutoff: Date) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return [] }
        let limit = UInt64(AntigravityDiscoveryDefaults.maximumHistoryBytes)
        guard (try? handle.seek(toOffset: size > limit ? size - limit : 0)) != nil,
              let data = try? handle.readToEnd() else { return [] }

        let directories = Set([standardized(projectPath), resolved(projectPath)])
        let decoder = JSONDecoder()
        var found: [String] = []
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let entry = try? decoder.decode(HistoryEntry.self, from: Data(line)),
                  Date(timeIntervalSince1970: entry.timestamp / 1_000) >= cutoff,
                  directories.contains(standardized(entry.workspace))
                    || directories.contains(resolved(entry.workspace)),
                  UUID(uuidString: entry.conversationId) != nil,
                  !found.contains(entry.conversationId)
            else { continue }
            found.append(entry.conversationId)
        }
        return found
    }

    /// Conversation files created inside the window, by id.
    private static func conversationsCreated(in store: URL, between start: Date, and end: Date) -> [String] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: store, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        return entries.compactMap { file in
            let id = file.deletingPathExtension().lastPathComponent
            guard file.pathExtension == AntigravityDiscoveryDefaults.conversationExtension,
                  UUID(uuidString: id) != nil,
                  let created = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate,
                  created >= start, created <= end
            else { return nil }
            return id
        }
    }

    private static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }
}
