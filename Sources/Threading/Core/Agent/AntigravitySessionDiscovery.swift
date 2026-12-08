import Foundation

/// Recovers the conversation id `agy` minted for a freshly launched terminal.
///
/// `agy` takes no id for a new conversation — `--conversation <new uuid>` answers "not found" —
/// and `conversations list` prints ids without their directory. Each conversation is one SQLite
/// file, `~/.gemini/antigravity-cli/conversations/<id>.db`, whose metadata stores the directory it
/// runs in as a length-prefixed protobuf string, `file://<directory>` (findings §6.12). A launch's
/// conversation is the file created after it that holds exactly that string. The length prefix is
/// part of the match, so `/a/proj` can never match `/a/project`. Two such files are ambiguous and
/// stay pending, the way concurrent Codex launches do.
enum AntigravitySessionDiscovery {

    // MARK: - Public Methods

    /// Polls the conversation store for the conversation created by this launch. Completion is
    /// always delivered on the main actor.
    @MainActor
    static func discoverSessionID(
        projectPath: String,
        launchedAt: Date,
        completion: @escaping @MainActor @Sendable (TranscriptID?) -> Void
    ) {
        let store = AntigravityDiscoveryDefaults.conversationStore
        DispatchQueue.global(qos: .utility).async {
            var attemptsRemaining = AntigravityDiscoveryDefaults.maxAttempts
            while attemptsRemaining > 0 {
                if let sessionID = sessionID(in: store, projectPath: projectPath, launchedAt: launchedAt) {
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

    /// The pure selection half, internal so fixtures can pin the store's layout.
    static func sessionID(in store: URL, projectPath: String, launchedAt: Date) -> TranscriptID? {
        let keys: Set<URLResourceKey> = [.creationDateKey, .fileSizeKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: store, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ) else { return nil }

        let cutoff = launchedAt.addingTimeInterval(-AntigravityDiscoveryDefaults.clockSlack)
        let needles = directoryRecords(for: projectPath)
        var found: [TranscriptID] = []
        for file in entries where file.pathExtension == AntigravityDiscoveryDefaults.conversationExtension {
            let id = file.deletingPathExtension().lastPathComponent
            guard UUID(uuidString: id) != nil,
                  let values = try? file.resourceValues(forKeys: keys),
                  let created = values.creationDate, created >= cutoff,
                  (values.fileSize ?? 0) <= AntigravityDiscoveryDefaults.maximumConversationBytes,
                  records(needles, in: file)
            else { continue }
            found.append(TranscriptID(id))
            if found.count > 1 { return nil }
        }
        return found.first
    }

    // MARK: - Private Methods

    /// The stored form of the directory: the protobuf length prefix followed by
    /// `file://<directory>`, for the directory as launched and as resolved, raw and
    /// percent-encoded, since a launch may reach `agy` through either spelling.
    static func directoryRecords(for projectPath: String) -> [Data] {
        let logical = URL(fileURLWithPath: projectPath).standardizedFileURL.path
        let resolved = URL(fileURLWithPath: logical).resolvingSymlinksInPath().path
        var spellings: [String] = []
        for path in [logical, resolved] {
            for form in [path, path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)] {
                guard let form, !spellings.contains(form) else { continue }
                spellings.append(form)
            }
        }
        return spellings.map { path in
            let uri = Data((AntigravityDiscoveryDefaults.directoryScheme + path).utf8)
            return varint(uri.count) + uri
        }
    }

    /// Whether the conversation file, or its write-ahead log before a checkpoint, holds one of the
    /// directory records.
    private static func records(_ needles: [Data], in file: URL) -> Bool {
        for url in [file, URL(fileURLWithPath: file.path + AntigravityDiscoveryDefaults.writeAheadLogSuffix)] {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { continue }
            if needles.contains(where: { data.range(of: $0) != nil }) { return true }
        }
        return false
    }

    private static func varint(_ value: Int) -> Data {
        var remaining = UInt64(value)
        var bytes = Data()
        repeat {
            var byte = UInt8(remaining & 0x7F)
            remaining >>= 7
            if remaining != 0 { byte |= 0x80 }
            bytes.append(byte)
        } while remaining != 0
        return bytes
    }
}
