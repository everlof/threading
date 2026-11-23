import Foundation
import ThreadingUsage

// MARK: - Claude Transcript Context

/// How full a Claude conversation's context was at its last answer, read back from its own
/// transcript.
///
/// The native composer learns this from each `result` event, but a **terminal** session reports
/// nothing while it runs and a dormant one reports nothing at all — and how close a chat is to its
/// auto-compact window is a question about both. The transcript answers it for every surface:
/// each assistant record carries the request's usage, and the context it occupied is that
/// request's prompt, cache reads, cache writes and completion together (`ClaudeWireUsage
/// .contextTokens` sums the same four). A compaction leaves a `compact_boundary` record whose
/// `compactMetadata.postTokens` is the context the summary left behind, which is the honest
/// reading until the next answer lands.
///
/// The caching, the size gate and the queue hop are `TranscriptFactReader`'s, as for the model
/// reader beside it; what stays here is the scan.
@MainActor
enum ClaudeTranscriptContext {

    // MARK: - Properties

    private static let reader = TranscriptFactReader<Int> { url in
        newestContextTokens(at: url)
    }

    // MARK: - Public Methods

    /// What has already been read for this transcript. Touches no disk.
    static func known(at url: URL) -> Int? {
        reader.known(at: url)
    }

    /// Re-reads in the background when the transcript has grown, calling back only if the
    /// reading changed.
    static func revalidate(
        at url: URL,
        completion: @escaping @MainActor @Sendable (Int?) -> Void
    ) {
        reader.revalidate(at: url, completion: completion)
    }

    /// Forgets what has been read. For tests, and for a reset that should re-ask.
    static func forgetAll() {
        reader.forgetAll()
    }

    /// The context the newest main-conversation answer occupied, or what a compaction left
    /// behind when that is newer, or nil when neither lies within the budget.
    ///
    /// Subagent records (`isSidechain`) are skipped: they describe a different context. So is an
    /// answer whose usage adds up to nothing — the CLI's synthetic error records carry zeros.
    nonisolated static func newestContextTokens(at url: URL) -> Int? {
        var tokens: Int?
        JSONLReader.forEachRecordFromEnd(at: url, limit: TranscriptModelDefaults.scanBytes) { record in
            guard record[TranscriptContextDefaults.sidechainKey] as? Bool != true else { return true }

            let type = record[TranscriptContextDefaults.typeKey] as? String
            if type == TranscriptContextDefaults.systemType,
               record[TranscriptContextDefaults.subtypeKey] as? String
                == TranscriptContextDefaults.compactBoundarySubtype {
                let metadata = record[TranscriptContextDefaults.compactMetadataKey] as? [String: Any]
                tokens = (metadata?[TranscriptContextDefaults.postTokensKey] as? NSNumber)?.intValue
                return false
            }

            guard type == TranscriptContextDefaults.assistantType,
                  let message = record[TranscriptModelDefaults.messageKey] as? [String: Any],
                  let usage = message[TranscriptContextDefaults.usageKey] as? [String: Any]
            else { return true }

            let total = TranscriptContextDefaults.contextUsageKeys.reduce(0) { sum, key in
                sum + ((usage[key] as? NSNumber)?.intValue ?? 0)
            }
            guard total > 0 else { return true }
            tokens = total
            return false
        }
        return tokens
    }
}

// MARK: - Defaults

enum TranscriptContextDefaults {
    static let typeKey = "type"
    static let subtypeKey = "subtype"
    static let sidechainKey = "isSidechain"
    static let assistantType = "assistant"
    static let systemType = "system"
    static let compactBoundarySubtype = "compact_boundary"
    static let compactMetadataKey = "compactMetadata"
    static let postTokensKey = "postTokens"
    static let usageKey = "usage"

    /// The four counts a request's context is made of, as the stream's `contextTokens` sums them.
    static let contextUsageKeys = [
        "input_tokens",
        "cache_creation_input_tokens",
        "cache_read_input_tokens",
        "output_tokens"
    ]
}
