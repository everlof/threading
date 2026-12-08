import Foundation
import ThreadingUsage

// MARK: - Claude Transcript Usage Limit

/// Whether a Claude **terminal** session's last exchange was refused for a spent usage limit,
/// read back from its own transcript.
///
/// Nothing else tells the app. A refused request raises no lifecycle hook — there is no turn to
/// start and none to finish — and the CLI answers the user by printing a sentence into its TUI,
/// which the host sees only as bytes. So a session that stopped at its limit went on drawing
/// whatever it was drawing before: a spinner, for hours, for a conversation that had already
/// stopped. See [`session-activity.md`](../../../../docs/architecture/session-activity.md).
///
/// Claude normally writes the refusal down as a synthetic assistant record:
///
/// ```json
/// {"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","apiErrorStatus":429,
///  "message":{"model":"<synthetic>","content":[{"type":"text",
///  "text":"You've hit your session limit · resets 1:20pm (Europe/Rome)"}]}}
/// ```
///
/// **The flag is the fact; the text is only the words.** `error` and `apiErrorStatus` say a
/// request was refused for the limit whatever the sentence reads like, so a CLI that rewords
/// itself still stops the session — `UsageLimitStop.recognised(in:)` is asked for the reset hint
/// and not for permission.
///
/// The record's shape, the newest-provider-outcome walk and the rule that a sidechain's refusal
/// is not the session's are `ClaudeTranscriptAPIError`'s, shared with
/// `ClaudeTranscriptTurnRefusal` — which reads the *other* half of the same record: the failures
/// that are not the allowance. This reader answers only for `isRateLimit`, and that one predicate
/// is the whole boundary between them.
///
/// The caching, the size gate and the background hop are `TranscriptFactReader`'s, shared with
/// `ClaudeTranscriptModel` and `ClaudeTranscriptPermissionMode`. Callers in the app should ask
/// `ObservedUsageLimit`, which is where the choice of *which* runtime can answer is made.
///
/// One second shape exists after delegated work: a completed root turn can receive a failed
/// `<task-notification>` whose summary carries the limit failure, while the CLI leaves the root
/// terminal at its limit chooser without appending another assistant record. That child failure
/// is only a candidate here. `UsageLimitObservation` requires the live terminal chooser or notice
/// before the coordinator is allowed to turn it into a session stop.
@MainActor
enum ClaudeTranscriptUsageLimit {

    // MARK: - Properties

    private static let reader = TranscriptFactReader<UsageLimitObservation> { url in
        standingObservation(at: url)
    }

    /// The refusals account moves have already observed, oldest first, by conversation and record.
    ///
    /// Not keyed by path, because the path is what cannot be relied on after a move: the copy is
    /// installed at one spelling and the relaunched CLI's hook may report another, and either way
    /// the CLI appends to the file before it has answered anything. Read by the background scan,
    /// so behind a lock rather than on the main actor.
    private nonisolated static let migratedRefusals = LockedState(
        initialState: [MigratedUsageLimit]()
    )

    // MARK: - Public Methods

    /// What has already been read for this transcript. Touches no disk, so a caller painting a
    /// view can ask on the main thread.
    static func known(at url: URL) -> UsageLimitStop? {
        knownObservation(at: url)?.stop
    }

    static func knownObservation(at url: URL) -> UsageLimitObservation? {
        reader.known(at: url)
    }

    /// Re-reads in the background when the transcript has grown, calling back only if the answer
    /// changed.
    static func revalidate(
        at url: URL,
        completion: @escaping @MainActor @Sendable (UsageLimitStop?) -> Void
    ) {
        revalidateObservation(at: url) { observation in
            completion(observation?.stop)
        }
    }

    static func revalidateObservation(
        at url: URL,
        completion: @escaping @MainActor @Sendable (UsageLimitObservation?) -> Void
    ) {
        reader.revalidate(at: url, completion: completion)
    }

    /// Answers once with the refusal the transcript stands on now, moved or not: for a caller that
    /// must not act before recovery has looked (`LimitRecoveryCoordinator.examineStopNow`).
    static func currentObservation(
        at url: URL,
        completion: @escaping @MainActor @Sendable (UsageLimitObservation?) -> Void
    ) {
        reader.current(at: url, completion: completion)
    }

    /// Puts refusals an earlier run's moves copied back into the memory the reader consults,
    /// from the session's own record (`CopiedRefusalRecord`). Idempotent and bounded by the
    /// memory's own cap, so asking on every read costs a lock and a short scan.
    nonisolated static func rememberMigratedRefusals(_ refusals: [MigratedUsageLimit]) {
        guard !refusals.isEmpty else { return }
        migratedRefusals.withLock { remembered in
            for refusal in refusals where !remembered.contains(refusal) {
                remembered.append(refusal)
            }
            let excess = remembered.count - UsageLimitDefaults.migratedRefusalMemory
            if excess > 0 { remembered.removeFirst(excess) }
        }
    }

    /// Marks the refusal an account move copied as already observed, wherever the conversation's
    /// file is read from next, without carrying the stop to the destination.
    ///
    /// The destination is an exact copy, so its old tail is already observed. The refusal itself
    /// belonged to the account the conversation left, though: treating it as a live refusal on the
    /// destination immediately offers a second migration before that account has attempted a turn.
    ///
    /// **The byte boundary alone did not hold.** Seeding the reader with the copied size keeps the
    /// first poll quiet only until the file changes, and the relaunched CLI changes it before it
    /// answers anything: on `--resume`, CLI 2.1.304's `reAppendSessionMetadata` appends the
    /// conversation's metadata again (`last-prompt`, `custom-title`, `ai-title`, `permission-mode`).
    /// None of those is an assistant record, so the next scan finds the copied 429 still the newest
    /// outcome and, the seeded answer being nil, announced it as the destination's own refusal —
    /// 2 to 22 seconds after 19 moves between 2026-11-25 and 2026-12-06, from the Mac and the
    /// iPhone alike, none with a prompt in between. So the copied tail's own refusal is also
    /// remembered by its record, and the scan reports it as history until the conversation speaks
    /// again. The copy is read once here, off the main actor, before the move returns and so before
    /// anything can relaunch the session.
    ///
    /// Answers the refusal it remembered, so the move can keep it on the session's record too: the
    /// memory here dies with the app, and the copied transcript's newest outcome does not.
    @discardableResult
    static func acknowledgeAccountMigration(
        to destination: URL,
        copiedByteCount: Int
    ) async -> MigratedUsageLimit? {
        reader.seedCopiedTranscript(at: destination, byteCount: copiedByteCount, value: nil)

        let copied = await Task.detached(priority: .utility) {
            ClaudeTranscriptUsageLimit.newestObservation(at: destination)
        }.value
        guard let refusal = copied.flatMap({ MigratedUsageLimit(observation: $0, at: destination) })
        else { return nil }

        migratedRefusals.withLock { remembered in
            remembered.removeAll { $0 == refusal }
            remembered.append(refusal)
            let excess = remembered.count - UsageLimitDefaults.migratedRefusalMemory
            if excess > 0 { remembered.removeFirst(excess) }
        }
        return refusal
    }

    /// Forgets what has been read, the refusals account moves observed included. For tests, and
    /// for a reset that should re-ask.
    static func forgetAll() {
        reader.forgetAll()
        migratedRefusals.withLock { $0.removeAll() }
    }

    /// The refusal the transcript ends on, or nil when the conversation has said anything since.
    ///
    /// Kept out of the memo and off the actor so the read itself is testable without a queue —
    /// the same split the two readers beside it keep. Callers in the app should ask
    /// `known`/`revalidate` instead; this touches the disk.
    nonisolated static func newestStop(at url: URL) -> UsageLimitStop? {
        newestObservation(at: url)?.stop
    }

    /// What the reader reports: the newest observation, unless an account move already observed
    /// it (`acknowledgeAccountMigration`), in which case nothing new stands over the conversation.
    nonisolated static func standingObservation(at url: URL) -> UsageLimitObservation? {
        guard let observation = newestObservation(at: url) else { return nil }
        guard let migrated = MigratedUsageLimit(observation: observation, at: url) else {
            return observation
        }
        return migratedRefusals.withLock { $0.contains(migrated) } ? nil : observation
    }

    /// The newest root refusal, or a background-task limit candidate following a completed root
    /// turn. One bounded backwards walk keeps the relative ordering of those two record shapes.
    nonisolated static func newestObservation(at url: URL) -> UsageLimitObservation? {
        var candidate: UsageLimitObservation?
        var answer: UsageLimitObservation?

        JSONLReader.forEachRecordFromEnd(at: url, limit: UsageLimitDefaults.scanBytes) { record in
            guard record[ClaudeAPIErrorDefaults.sidechainKey] as? Bool != true else { return true }

            if candidate == nil,
               let notification = taskNotification(in: record),
               notification.isFailed,
               let recognised = UsageLimitStop.recognised(in: notification.summary) {
                let identity = notification.identity
                    ?? ClaudeTranscriptAPIError.identity(of: record)
                candidate = UsageLimitObservation(
                    stop: UsageLimitStop(
                        message: recognised.message,
                        resetHint: recognised.resetHint,
                        recordID: "task-notification:\(identity)"
                    ),
                    evidence: .failedBackgroundTask
                )
            }

            guard record[ClaudeAPIErrorDefaults.typeKey] as? String == "assistant" else {
                return true
            }

            if let failure = ClaudeTranscriptAPIError.parse(record), failure.isRateLimit {
                let recognised = UsageLimitStop.recognised(in: failure.text)
                answer = UsageLimitObservation(
                    stop: UsageLimitStop(
                        message: recognised?.message
                            ?? failure.text
                            ?? TranscriptUsageLimitDefaults.unstatedRefusal,
                        resetHint: recognised?.resetHint,
                        recordID: ClaudeTranscriptAPIError.identity(of: record)
                    ),
                    evidence: .providerRefusal
                )
            } else if assistantCompletedTurn(record) {
                answer = candidate
            }
            return false
        }

        return answer
    }

    private nonisolated static func taskNotification(
        in record: [String: Any]
    ) -> ClaudeTaskNotification? {
        guard record[ClaudeAPIErrorDefaults.typeKey] as? String == "queue-operation",
              record["operation"] as? String == "enqueue",
              let content = record[ClaudeAPIErrorDefaults.contentKey] as? String
        else { return nil }
        return ClaudeTaskNotification.parse(content)
    }

    private nonisolated static func assistantCompletedTurn(_ record: [String: Any]) -> Bool {
        guard let message = record[ClaudeAPIErrorDefaults.messageKey] as? [String: Any] else {
            return false
        }
        return message["stop_reason"] as? String == "end_turn"
    }
}

// MARK: - Migrated Usage Limit

/// A refusal an account move carried into a conversation's new home: the conversation it is
/// history in, and the record that stated it.
///
/// The conversation is the transcript's file name, which every copy of it shares whichever
/// account directory, project slug or spelling it is read under, and which no other conversation
/// has. The record is the provider's own identity for the line, so a genuinely new refusal by the
/// destination, a new record, is never mistaken for it.
struct MigratedUsageLimit: Equatable, Sendable {
    let conversation: String
    let recordID: String

    /// One remembered on a session's record by an earlier run (`CopiedRefusalRecord`).
    init(conversation: String, recordID: String) {
        self.conversation = conversation
        self.recordID = recordID
    }

    /// Nil for an observation whose record cannot be told apart from another one: the reader's
    /// stand-in identity for a line that named neither a uuid nor a timestamp. Remembering that
    /// would hide every later unnamed refusal in the conversation, and a missed refusal strands a
    /// session where a repeated one only flags it.
    init?(observation: UsageLimitObservation, at url: URL) {
        guard let recordID = observation.stop.recordID,
              !recordID.hasSuffix(ClaudeAPIErrorDefaults.unidentifiedRecord)
        else { return nil }
        conversation = url.deletingPathExtension().lastPathComponent.lowercased()
        self.recordID = recordID
    }
}

// MARK: - Defaults

enum TranscriptUsageLimitDefaults {
    /// Shown when the CLI recorded the refusal but no sentence with it, so a mark still has
    /// something to say rather than an empty line.
    static let unstatedRefusal = L10n.string("Usage limit reached")
}
