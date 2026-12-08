import Foundation

// MARK: - Observed Usage Limit

/// Whether a session's agent is stopped on its account's usage limit right now.
///
/// **This is the seam, not the reader**, and the same shape as `ObservedPermissionMode` beside
/// it for the same reason: a surface asks here, a runtime declares
/// `AgentCapabilities.transcriptUsageLimitRecord` and names what its refusal is read out of, and
/// a fifth `AgentKind` is a build error in this file rather than a silent `nil` under whichever
/// `else` was written first.
///
/// It will not guess. A runtime that records nothing answers nil, and so does one whose session
/// has never been launched — the account may well be spent, and `AccountUsageService` can even
/// say so from the toolbar, but "this account has no allowance left" is not the same statement as
/// "this conversation asked and was refused", and only the second one may stop a row's spinner.
@MainActor
enum ObservedUsageLimit {

    // MARK: - Types

    /// Where a runtime writes a refusal down.
    ///
    /// A named case rather than a bool so the *reason* a runtime can be read survives in the
    /// type. A second one need not use a transcript at all — a runtime whose stream states the
    /// refusal is read by the conversation that owns the stream, which is why native sessions do
    /// not come through here.
    enum Record: Equatable {
        /// Claude appends a synthetic assistant record carrying `error: "rate_limit"` to the
        /// session's own transcript. See `ClaudeTranscriptUsageLimit`.
        case claudeTranscript
    }

    // MARK: - Public Methods

    /// What a runtime writes its refusals into, or nil when it writes none.
    ///
    /// The exhaustive switch is the table and `AgentCapabilities.transcriptUsageLimitRecord` is
    /// the contract surfaces ask before they have a session in hand. `ObservedUsageLimitTests`
    /// holds the two to each other, so a runtime cannot claim the capability and answer nothing,
    /// or answer while claiming nothing.
    static func record(for kind: AgentKind) -> Record? {
        switch kind {
        case .claude:
            return .claudeTranscript

        case .codex, .grok, .openCode, .cursor, .antigravity:
            return nil
        }
    }

    /// What has already been read for this session, or nil when nothing has been or nothing can
    /// be. Touches no disk, so a view may ask while it paints.
    static func known(for session: AgentSession, in project: Project) -> UsageLimitStop? {
        knownObservation(for: session, in: project)?.stop
    }

    /// The cached evidence as well as its words. Recovery needs the distinction because a
    /// background-task failure must be checked against the live terminal before it can park the
    /// parent session; presentation callers that already own a stop keep using `known` above.
    static func knownObservation(
        for session: AgentSession,
        in project: Project
    ) -> UsageLimitObservation? {
        guard let source = source(for: session, in: project) else { return nil }
        return source.known(source.url)
    }

    /// Re-reads behind the paint, calling back only when the answer moved.
    ///
    /// The completion never fires for a session whose runtime records nothing, which is what
    /// lets a caller ask unconditionally and leave the decision to the table.
    static func revalidate(
        for session: AgentSession,
        in project: Project,
        completion: @escaping @MainActor @Sendable (UsageLimitStop?) -> Void
    ) {
        revalidateObservation(for: session, in: project) { observation in
            completion(observation?.stop)
        }
    }

    static func revalidateObservation(
        for session: AgentSession,
        in project: Project,
        completion: @escaping @MainActor @Sendable (UsageLimitObservation?) -> Void
    ) {
        guard let source = source(for: session, in: project) else { return }
        source.revalidate(source.url, completion)
    }

    /// What the session's record says now, read once off the main actor whether or not the answer
    /// moved: for a caller that must not act before recovery has looked
    /// (`LimitRecoveryCoordinator.examineStopNow`). Nil for a runtime that records nothing.
    static func readObservationNow(
        for session: AgentSession,
        in project: Project
    ) async -> UsageLimitObservation? {
        guard let source = source(for: session, in: project) else { return nil }
        return await withCheckedContinuation { continuation in
            source.current(source.url) { continuation.resume(returning: $0) }
        }
    }

    /// A transcript moved between accounts is byte-for-byte old output at a new path, not a new
    /// refusal by the destination account. Transfer that observation through the capability seam
    /// so no poll after the relaunch reports the copied refusal, whatever the relaunched CLI
    /// appends first and whichever spelling of the file its hook reports; only a genuinely newer
    /// outcome does. Awaited by the move, so it is in place before anything can relaunch.
    ///
    /// Answers the copied refusal it acknowledged, which the move keeps on the session's record
    /// (`CopiedRefusalRecord`) so a relaunch of the app knows it too.
    @discardableResult
    static func transcriptWasMigrated(
        for kind: AgentKind,
        to destination: URL,
        copiedByteCount: Int
    ) async -> CopiedRefusalRecord? {
        switch record(for: kind) {
        case .claudeTranscript:
            let acknowledged = await ClaudeTranscriptUsageLimit.acknowledgeAccountMigration(
                to: destination,
                copiedByteCount: copiedByteCount
            )
            return acknowledged.map {
                CopiedRefusalRecord(conversation: $0.conversation, recordID: $0.recordID)
            }

        case nil:
            return nil
        }
    }

    // MARK: - Private Methods

    /// One session's readable refusal: the file it is in, and the reader that answers for it.
    private struct Source {
        let url: URL
        let known: @MainActor (URL) -> UsageLimitObservation?
        let revalidate:
            @MainActor (
                URL,
                @escaping @MainActor @Sendable (UsageLimitObservation?) -> Void
            ) -> Void
        let current:
            @MainActor (
                URL,
                @escaping @MainActor @Sendable (UsageLimitObservation?) -> Void
            ) -> Void
    }

    /// What earlier runs' moves copied into a conversation, handed to the reader before anything
    /// reads it: the in-memory acknowledgement did not survive the relaunch, the session's record
    /// did (`AgentSession.copiedRefusals`).
    static func rememberCopiedRefusals(of session: AgentSession) {
        ClaudeTranscriptUsageLimit.rememberMigratedRefusals(session.copiedRefusals.map {
            MigratedUsageLimit(conversation: $0.conversation, recordID: $0.recordID)
        })
    }

    private static func source(for session: AgentSession, in project: Project) -> Source? {
        switch record(for: session.kind) {
        case .claudeTranscript:
            guard let transcriptID = session.resumeState.transcriptID,
                  let url = ClaudeTranscript.url(sessionID: transcriptID, for: session, in: project)
            else { return nil }

            rememberCopiedRefusals(of: session)
            return Source(
                url: url,
                known: { ClaudeTranscriptUsageLimit.knownObservation(at: $0) },
                revalidate: {
                    ClaudeTranscriptUsageLimit.revalidateObservation(at: $0, completion: $1)
                },
                current: {
                    ClaudeTranscriptUsageLimit.currentObservation(at: $0, completion: $1)
                }
            )

        case nil:
            return nil
        }
    }
}
