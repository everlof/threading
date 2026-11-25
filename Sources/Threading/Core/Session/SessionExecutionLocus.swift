import Foundation

// MARK: - Observed Checkout

/// A checkout an agent was observed working in, resolved once so no reader has to shell out.
///
/// Carried rather than re-derived because every consumer is main-actor UI and `GitInfo`'s
/// resolution is a child process on a cold path. The resolution happens once, off-main, at the
/// moment the drift is classified; a sidebar row asking what to draw reads these fields.
struct ObservedCheckout: Equatable, Sendable {

    /// The checkout's own root, which is what a move must be asked for — never the reported
    /// directory itself. An agent reports the directory it is *in*, and that is routinely a
    /// subdirectory: two of the three drifting chats measured here reported paths several
    /// levels down inside their worktree, and `SessionCheckoutCoordinator.validate` refuses
    /// anything but a checkout root (`targetNotCheckoutRoot`).
    let root: String

    let worktreeIdentity: String
    let repositoryIdentity: String

    /// The branch the checkout stands on, for display only. Nil on a detached head, which is
    /// also a checkout no chat can be moved to.
    let branch: String?

    /// What to call this checkout in a row: the linked worktree's name where there is one, the
    /// root's own last component for a repository's main tree.
    let displayName: String
}

// MARK: - Session Execution Drift

/// Where a session's agent is executing, measured against the checkout that owns the chat.
///
/// The distinction this type exists to keep is the one the app was missing. A chat's **owned
/// checkout** is where Threading launches and resumes it, it is durable, and it moves only
/// through `SessionCheckoutCoordinator`. Where the agent is **executing** is a separate,
/// observed fact that an ordinary `cd` moves without asking anyone. Threading modelled only the
/// first and displayed it as though it were also the second, so a chat that had spent an hour
/// building in a sibling worktree was still filed, grouped and labelled under the branch it
/// launched from.
enum SessionExecutionDrift: Equatable, Sendable {

    /// The agent is inside the checkout that owns the chat — its root or any subdirectory.
    /// The overwhelmingly common answer, and the one that must cost nothing to reach.
    case none

    /// Another checkout of the same repository. Ownership can follow this one.
    case siblingCheckout(ObservedCheckout)

    /// Somewhere ownership cannot follow: another repository, or no repository at all.
    ///
    /// Kept rather than discarded because the sidebar still owes the user the truth. A chat
    /// working outside its repository is not a chat Threading may silently re-file, but it is
    /// also not a chat whose row may go on naming a branch it is not standing on.
    case unrelated(path: String)
}

/// A live descendant is positive evidence of execution, even when the activity tracker has
/// not yet read a hookless goal start. Only a provider finish can waive the next-turn fence.
enum SessionExecutionObservationPhase: Equatable, Sendable {
    case executing(observedAt: Date)
    case turnFinished

    func requiresTurnBoundary(after lastBoundary: Date?) -> Bool {
        guard case .executing(let observedAt) = self else { return false }
        return lastBoundary.map { $0 < observedAt } ?? true
    }
}

/// A child cwd proves where a tool worked, not where the parent should resume.
enum SessionExecutionObservationSource: String, Sendable {
    case lifecycle
    case descendantProcess = "descendant_process"
}

// MARK: - Session Execution Locus Tracker

/// Reconciles what agents report about their working directory against the checkouts that own
/// their chats.
///
/// **Execution is observed, never inferred from command text.** A provider lifecycle report is
/// the cheapest source when its `cwd` follows tool execution. Some runtimes instead keep that
/// value and the PTY root process in the launch directory while spawning each tool beneath a
/// temporary `cd x && …`; for those, a coalesced sample of the root's live descendants supplies
/// the missing fact. The host therefore follows ordinary Git use without teaching the model a
/// special spelling or parsing shell commands whose quoting and composition are unbounded.
///
/// **Scaling.** These reports arrive on every turn boundary and every brokered tool call of
/// every running session, which is the highest-frequency callback in the app that carries a
/// path. So the hot path is one dictionary read and one string comparison, and an unchanged
/// directory — practically all of them — spawns nothing, touches no disk and posts no event.
/// Only a *changed* directory is resolved, that resolution runs off the main actor because
/// `GitInfo.repositoryRoot` is a child process, and `GitInfo`'s own memo then absorbs the
/// repeat traffic from the subdirectories a single agent walks through.
@MainActor
final class SessionExecutionLocusTracker {

    // MARK: - Properties

    static let shared = SessionExecutionLocusTracker()

    /// Resolves a reported directory to the checkout containing it. Injected so tests can
    /// classify without a repository on disk and without a child process.
    typealias Resolver = @Sendable (String) -> ObservedCheckout?

    /// What each session last reported, verbatim and uninterpreted. The comparison that keeps
    /// this callback cheap happens against these strings, before anything is resolved.
    private var lastReportedPath: [SessionID: String] = [:]

    /// The bounded descendant sample last considered for each sampled session. Kept separate
    /// from `lastReportedPath`: a lifecycle report that repeats the launch directory after a
    /// tool ran elsewhere says nothing new and must not erase that stronger execution evidence.
    private var lastProcessPathSignature: [SessionID: String] = [:]

    private var drifts: [SessionID: SessionExecutionDrift] = [:]
    private var observationSources: [SessionID: SessionExecutionObservationSource] = [:]

    /// How many times each session's ownership has moved beneath this tracker.
    ///
    /// The number itself means nothing; equality does. A lifecycle report is stamped with the
    /// epoch current when it *arrived*, and is classified only if ownership has not moved since.
    /// The Stop hook is the case this exists for: its checkout fence commits the pending move
    /// first and the same report is relayed afterwards, so its `cwd` — the directory the old
    /// root process was launched in — would otherwise be read against the checkout the chat has
    /// just moved to, and name the source as fresh drift 0.6 s after every observed commit. The
    /// dwell in `SessionCheckoutCoordinator` refused that reversal; this stops it being asked.
    private var ownershipEpochs: [SessionID: UInt64] = [:]

    /// How many reported directories have been resolved and classified.
    ///
    /// The one seam tests have on a step that is deliberately asynchronous: the classification
    /// runs off the main actor because it may start `git rev-parse`, so "nothing changed" and
    /// "not finished yet" are otherwise the same observation. It also states the property the
    /// scaling argument rests on — that this number stays far below the number of reports — in
    /// a form a test can assert rather than a comment can claim.
    private(set) var classificationsApplied = 0

    private let projects: ProjectStore
    private let resolver: Resolver
    private let resolutionQueue: DispatchQueue

    // MARK: - Initialization

    init(
        projects: ProjectStore = .shared,
        resolutionQueue: DispatchQueue = DispatchQueue(
            label: SessionExecutionLocusDefaults.queueLabel,
            qos: .utility
        ),
        resolver: @escaping Resolver = SessionExecutionLocusTracker.gitResolver
    ) {
        self.projects = projects
        self.resolutionQueue = resolutionQueue
        self.resolver = resolver
    }

    // MARK: - Public Methods

    /// Records one lifecycle report's working directory.
    ///
    /// Every early return here is on the hot path and each is one comparison. A report that
    /// names no directory is a runtime without the capability or a user with lifecycle
    /// reporting off, and both mean *unknown* rather than *unchanged* — so the previous
    /// classification is left alone rather than being cleared to `.none`, which would have the
    /// sidebar assert the chat came home when nothing said so.
    func observe(_ report: HookLifecycleReport) {
        guard let reported = report.workingDirectory else { return }

        // A report that arrived before ownership moved describes the checkout the chat has just
        // left, however truthfully. It is not evidence about the new ownership, and reading it as
        // such is the reversal the whole damping section of `sessions.md` was written about.
        if let captured = report.capturedOwnershipEpoch,
           captured != ownershipEpoch(forSessionID: report.sessionID) {
            EventLog.shared.record(.session, "Checkout observation discarded", [
                "session": report.sessionID.uuidString,
                "event": report.event.rawValue,
                "reason": "ownershipMoved"
            ])
            return
        }

        guard lastReportedPath[report.sessionID] != reported else { return }

        // Asked *before* the path is recorded, and the order is load-bearing. Recording first
        // would mark a directory as already handled even when nothing handled it, so a session
        // whose record was not yet readable — or whose managed workspace was later disposed —
        // would need the agent to move somewhere else before it could ever be classified, and
        // an agent that stays in one directory would never be classified at all. Two dictionary
        // reads on a report this cheap is the right side of that trade.
        guard let owned = ownedCheckoutPath(forSessionID: report.sessionID) else { return }

        // Recorded before the resolution is dispatched, so the reports that keep arriving while
        // it runs are filtered by the comparison above instead of queueing a second pass.
        lastReportedPath[report.sessionID] = reported

        let sessionID = report.sessionID
        let phase: SessionExecutionObservationPhase = report.event == .turnFinished
            ? .turnFinished : .executing(observedAt: Date())
        let source: SessionExecutionObservationSource = report.subagentID != nil
            || report.event == .subagentStarted || report.event == .subagentStopped
            ? .descendantProcess : .lifecycle
        let resolver = self.resolver
        resolutionQueue.async { [weak self] in
            let reportedCheckout = resolver(reported)
            let ownedCheckout = resolver(owned)
            Task { @MainActor [weak self] in
                self?.apply(
                    reportedCheckout,
                    against: ownedCheckout,
                    reportedPath: reported,
                    sessionID: sessionID,
                    phase: phase,
                    source: source
                )
            }
        }
    }

    /// Records the working directories of a bounded set of live tool descendants.
    ///
    /// The process observer has already paid for one shared process-table walk and supplies at
    /// most `SessionExecutionLocusDefaults.processCandidatesPerSession` paths. Only paths outside
    /// the project's lexical root reach Git resolution. A project may itself be a subdirectory
    /// of its checkout, so resolution still decides whether those paths are truly elsewhere.
    func observeProcessWorkingDirectories(
        _ paths: [String], sessionID: SessionID, observedAt: Date = Date()
    ) {
        let unique = Array(Set(paths.filter { !$0.isEmpty })).sorted()
        guard !unique.isEmpty,
              let owned = ownedCheckoutPath(
                forSessionID: sessionID,
                requiresLifecycleCapability: false
              ) else { return }

        let signature = unique.joined(separator: "\u{0}")
        guard lastProcessPathSignature[sessionID] != signature else { return }
        lastProcessPathSignature[sessionID] = signature

        let ownedRoot = URL(fileURLWithPath: owned, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath().path
        let candidates = unique.filter {
            let path = URL(fileURLWithPath: $0, isDirectory: true)
                .standardizedFileURL.resolvingSymlinksInPath().path
            return path != ownedRoot && !path.hasPrefix(ownedRoot + "/")
        }
        if candidates.isEmpty {
            classificationsApplied &+= 1
            applyDrift(.none, sessionID: sessionID, phase: .executing(observedAt: observedAt), source: .descendantProcess)
            return
        }

        let resolver = self.resolver
        resolutionQueue.async { [weak self] in
            let reported = candidates.compactMap(resolver)
            let ownedCheckout = resolver(owned)
            Task { @MainActor [weak self] in
                self?.applyProcessObservation(
                    reported,
                    against: ownedCheckout,
                    signature: signature,
                    sessionID: sessionID,
                    observedAt: observedAt
                )
            }
        }
    }

    /// What the sidebar and the session inspector draw. `.none` for anything never observed,
    /// which is the same thing they drew before this existed.
    func drift(forSessionID sessionID: SessionID) -> SessionExecutionDrift {
        drifts[sessionID] ?? .none
    }

    /// The value a report arriving now should be stamped with; see `ownershipEpochs`.
    func ownershipEpoch(forSessionID sessionID: SessionID) -> UInt64 {
        ownershipEpochs[sessionID] ?? 0
    }

    /// Drops a session's observation.
    ///
    /// Called when its ownership moves and when it ends. A committed move makes every stored
    /// reading stale in the same instant: the directory the agent reported has not changed, but
    /// what it is measured *against* has, so keeping the old classification would leave a
    /// just-repaired chat marked as drifting until its next turn.
    func forget(sessionID: SessionID) {
        ownershipEpochs[sessionID, default: 0] &+= 1
        observationSources[sessionID] = nil
        lastReportedPath[sessionID] = nil
        lastProcessPathSignature[sessionID] = nil
        SessionExecutionProcessObserver.shared.forget(sessionID: sessionID)
        guard drifts.removeValue(forKey: sessionID) != nil else { return }
        NotificationCenter.default.post(SessionExecutionDriftDidChange(
            sessionID: sessionID, phase: .executing(observedAt: Date()),
            drift: .none, source: .lifecycle
        ))
    }

    // MARK: - Private Methods

    /// The checkout that owns a chat, or nil where the question does not arise.
    ///
    /// A managed workspace is excluded at the top rather than left to be refused later: its
    /// whole purpose is to run in a worktree of Threading's own making, so every report it ever
    /// sends would classify as drift, and the coordinator would refuse every one of them
    /// (`.managedWorkspace`) after paying for the git resolution first.
    private func ownedCheckoutPath(
        forSessionID sessionID: SessionID,
        requiresLifecycleCapability: Bool = true
    ) -> String? {
        guard let session = projects.session(withID: sessionID),
              session.managedWorkspace == nil, session.automationWorkspace == nil,
              (!requiresLifecycleCapability
                || session.kind.supports(.lifecycleReportedWorkingDirectory)),
              let project = projects.project(forSessionID: sessionID) else { return nil }
        return project.folderPath
    }

    /// Applies descendant evidence only when it names one unambiguous sibling checkout.
    /// Incidental children in `/tmp` or another repository are not ownership evidence, and two
    /// sibling roots active at once do not tell the host which one should own the chat.
    private func applyProcessObservation(
        _ reported: [ObservedCheckout],
        against owned: ObservedCheckout?,
        signature: String,
        sessionID: SessionID,
        observedAt: Date
    ) {
        guard lastProcessPathSignature[sessionID] == signature,
              let owned else { return }

        var siblingsByIdentity: [String: ObservedCheckout] = [:]
        for checkout in reported
        where checkout.repositoryIdentity == owned.repositoryIdentity
            && checkout.worktreeIdentity != owned.worktreeIdentity {
            siblingsByIdentity[checkout.worktreeIdentity] = checkout
        }
        classificationsApplied &+= 1
        if siblingsByIdentity.isEmpty,
           reported.contains(where: { $0.worktreeIdentity == owned.worktreeIdentity }) {
            applyDrift(.none, sessionID: sessionID, phase: .executing(observedAt: observedAt), source: .descendantProcess)
            return
        }
        guard siblingsByIdentity.count == 1,
              let checkout = siblingsByIdentity.values.first else { return }

        applyDrift(
            .siblingCheckout(checkout), sessionID: sessionID,
            phase: .executing(observedAt: observedAt), source: .descendantProcess
        )
    }

    private func apply(
        _ reported: ObservedCheckout?,
        against owned: ObservedCheckout?,
        reportedPath: String,
        sessionID: SessionID,
        phase: SessionExecutionObservationPhase,
        source: SessionExecutionObservationSource
    ) {
        // The report may have been overtaken while the resolution ran, or the session may have
        // gone away entirely. Either way this answer is about a question nobody is asking now.
        guard lastReportedPath[sessionID] == reportedPath else { return }

        let drift: SessionExecutionDrift
        switch (reported, owned) {
        case let (reported?, owned?) where reported.worktreeIdentity == owned.worktreeIdentity:
            drift = .none
        case let (reported?, owned?) where reported.repositoryIdentity == owned.repositoryIdentity:
            drift = .siblingCheckout(reported)
        default:
            drift = .unrelated(path: reportedPath)
        }

        classificationsApplied &+= 1
        applyDrift(drift, sessionID: sessionID, phase: phase, source: source)
    }

    private func applyDrift(
        _ drift: SessionExecutionDrift,
        sessionID: SessionID,
        phase: SessionExecutionObservationPhase,
        source: SessionExecutionObservationSource = .lifecycle
    ) {
        if let pending = projects.session(withID: sessionID)?.pendingCheckoutMove {
            switch drift {
            case .siblingCheckout(let checkout)
            where checkout.worktreeIdentity == pending.worktreeIdentity:
                break
            case .none:
                // A requested destination survives incidental readings. An automatic inference
                // can be revoked when execution returns home before its boundary.
                if pending.authorityBasis != .observedExecution { return }
            case .siblingCheckout(let checkout):
                EventLog.shared.record(.session, "Checkout observation conflicted with pending move", [
                    "session": sessionID.uuidString,
                    "pending": pending.checkoutPath,
                    "observed": checkout.root
                ])
                return
            case .unrelated(let path):
                EventLog.shared.record(.session, "Checkout observation conflicted with pending move", [
                    "session": sessionID.uuidString,
                    "pending": pending.checkoutPath,
                    "observed": path
                ])
                return
            }
        }
        // Absent *is* `.none`, so a chat that has only ever worked where it belongs — nearly all
        // of them — stores nothing and announces nothing. Only a chat that leaves, or returns,
        // is news.
        let previous = drifts[sessionID] ?? .none
        guard previous != drift || (observationSources[sessionID] != nil
            && observationSources[sessionID] != source) else { return }
        observationSources[sessionID] = source
        drifts[sessionID] = drift == .none ? nil : drift
        NotificationCenter.default.post(SessionExecutionDriftDidChange(
            sessionID: sessionID, phase: phase, drift: drift, source: source
        ))

        guard case .siblingCheckout(let checkout) = drift else { return }
        // Announced rather than acted on. Reconciling ownership means a policy decision, a
        // possible confirmation and a receipt in a band, none of which belong to a Core type
        // that knows nothing about windows — the same division `SessionArchiveScheduler` keeps.
        // The event above is the announcement; `SessionCoordinator` is what listens.
        EventLog.shared.record(.session, "Chat observed in another checkout", [
            "session": sessionID.uuidString,
            "source": source.rawValue,
            "checkout": checkout.root,
            "branch": checkout.branch ?? ""
        ])
    }

    /// The production resolver. Runs off the main actor by construction: `GitInfo` memoizes per
    /// path, but the first reading of any path is `git rev-parse`.
    private static let gitResolver: Resolver = { path in
        guard let location = GitInfo.worktreeLocation(for: path) else { return nil }
        return ObservedCheckout(
            root: location.root.standardizedFileURL.resolvingSymlinksInPath().path,
            worktreeIdentity: location.worktreeIdentity,
            repositoryIdentity: location.repositoryIdentity,
            branch: GitInfo.currentBranch(for: location.root.path),
            displayName: location.worktreeName ?? location.root.lastPathComponent
        )
    }
}

// MARK: - Events

/// One session's observed execution location changed relative to the checkout that owns it.
struct SessionExecutionDriftDidChange: AppEvent {
    static let name = Notification.Name("sessionExecutionDriftDidChange")
    let sessionID: SessionID
    let phase: SessionExecutionObservationPhase
    let drift: SessionExecutionDrift
    let source: SessionExecutionObservationSource
}

// MARK: - Defaults

enum SessionExecutionLocusDefaults {
    static let queueLabel = "com.threading.session-execution-locus"
    static let processQueueLabel = "com.threading.session-execution-process"
    static let processInitialDelay: TimeInterval = 0.12
    static let processMinimumScanInterval: TimeInterval = 1.0
    static let processCandidatesPerSession = 8

    /// How far a parentage walk may climb. Generous for any real tool tree, and it stops a
    /// malformed table — or a pid recycled into a cycle — from looping.
    static let processAncestryLimit = 32
}

// MARK: - Descendant Process Evidence

/// A descendant kept for re-reading because it was found working outside the agent root's own
/// directory. The start time makes it *this* process rather than a later one handed its pid.
struct SessionExecutionProcessEvidence: Equatable, Sendable {
    let pid: pid_t
    let startTime: ProcessStartTime?
}

/// One bounded reading of where a root's descendants are working.
struct SessionExecutionProcessSample: Equatable, Sendable {

    /// Distinct working directories, which is all the tracker classifies.
    let paths: [String]

    /// The processes the next sample re-reads: at most one per directory outside the root's,
    /// each the oldest process found working there.
    let evidence: [SessionExecutionProcessEvidence]
}

// MARK: - Descendant Process Observation

/// One process-table snapshot shared by every session whose output arrived in the same burst.
///
/// Building parentage is O(system processes) once. Agent roots are disjoint, so walking their
/// descendants is O(the descendants that actually exist), and the retained candidates are a
/// fixed eight per session even for a build that fans out into thousands of workers.
struct SessionExecutionProcessSnapshot {
    private let table: [pid_t: ProcessSummary]
    private let childrenByParent: [pid_t: [pid_t]]

    init(table: [pid_t: ProcessSummary]) {
        self.table = table
        self.childrenByParent = Dictionary(grouping: table.values, by: \.parentPid)
            .mapValues { $0.map(\.pid) }
    }

    func candidateProcessIDs(
        below rootPID: pid_t,
        limit: Int = SessionExecutionLocusDefaults.processCandidatesPerSession
    ) -> [pid_t] {
        guard rootPID > 0, limit > 0 else { return [] }

        var visited: Set<pid_t> = [rootPID]
        var pending = childrenByParent[rootPID] ?? []
        var candidates: [ProcessSummary] = []
        candidates.reserveCapacity(limit)

        while let pid = pending.popLast() {
            guard visited.insert(pid).inserted else { continue }
            if let summary = table[pid] {
                insertNewest(summary, into: &candidates, limit: limit)
            }
            pending.append(contentsOf: childrenByParent[pid] ?? [])
        }

        return candidates.map(\.pid)
    }

    /// Samples where `rootPID`'s descendants are working.
    ///
    /// The newest descendants alone are a moving window, and an agent with a handful of polling
    /// loops refills it every second. A corpus run it started ten minutes earlier in a sibling
    /// checkout fell out of that window and back in, and every pass read as the chat coming home
    /// and leaving again: one chat was announced in the same checkout 791 times in a day, each
    /// announcement a fresh Move Chat band. Absence from a bounded sample is not absence.
    ///
    /// So a process found working outside the root's own directory is anchored — climbed to its
    /// oldest ancestor still working there or in a directory containing it, which is the job
    /// rather than whichever leaf happened to be sampled — and re-read on every later sample
    /// until it exits or leaves. The evidence ends when the work does, not when the window moves.
    ///
    /// Bounded like the window it complements: at most `limit` retained reads, `limit` newest
    /// reads and one for the root, plus a climb of at most `processAncestryLimit` reads for a
    /// directory not already evidenced, which stops at the first ancestor already retained.
    func sample(
        below rootPID: pid_t,
        retaining retained: [SessionExecutionProcessEvidence],
        workingDirectory: (pid_t) -> String?,
        limit: Int = SessionExecutionLocusDefaults.processCandidatesPerSession
    ) -> SessionExecutionProcessSample {
        let rootDirectory = workingDirectory(rootPID)
        var paths: [String] = []
        var seenPaths: Set<String> = []
        var evidence: [SessionExecutionProcessEvidence] = []
        var evidencedPaths: Set<String> = []
        var evidencedPIDs: Set<pid_t> = []
        var read: Set<pid_t> = []

        // Retained evidence first, so a job that is still running keeps its slot ahead of the
        // newer arrivals competing for it.
        for kept in retained.prefix(limit) where isLiveDescendant(kept, of: rootPID) {
            read.insert(kept.pid)
            guard let path = workingDirectory(kept.pid) else { continue }
            if seenPaths.insert(path).inserted { paths.append(path) }
            guard Self.isOutside(path, rootDirectory),
                  evidencedPaths.insert(path).inserted else { continue }
            evidencedPIDs.insert(kept.pid)
            evidence.append(kept)
        }

        for pid in candidateProcessIDs(below: rootPID, limit: limit) where read.insert(pid).inserted {
            guard let path = workingDirectory(pid) else { continue }
            if seenPaths.insert(path).inserted { paths.append(path) }
            guard evidence.count < limit, Self.isOutside(path, rootDirectory),
                  evidencedPaths.insert(path).inserted else { continue }
            let anchor = anchor(
                pid, workingIn: path, below: rootPID, rootDirectory: rootDirectory,
                stoppingAt: evidencedPIDs, workingDirectory: workingDirectory
            )
            guard evidencedPIDs.insert(anchor).inserted else { continue }
            evidence.append(SessionExecutionProcessEvidence(
                pid: anchor, startTime: table[anchor]?.startTime
            ))
        }

        return SessionExecutionProcessSample(paths: paths, evidence: evidence)
    }

    /// Climbs from `pid` to its oldest ancestor beneath `rootPID` still working outside the
    /// root's directory, in `path` or a directory containing it. A build tool runs at its
    /// workspace root while its compilers run in each crate; the tool is the job.
    private func anchor(
        _ pid: pid_t,
        workingIn path: String,
        below rootPID: pid_t,
        rootDirectory: String?,
        stoppingAt evidenced: Set<pid_t>,
        workingDirectory: (pid_t) -> String?
    ) -> pid_t {
        var anchor = pid
        var anchorPath = path
        for _ in 0..<SessionExecutionLocusDefaults.processAncestryLimit {
            guard let parent = table[anchor]?.parentPid, parent != rootPID,
                  table[parent] != nil else { break }
            if evidenced.contains(parent) { return parent }
            guard let parentPath = workingDirectory(parent),
                  Self.isOutside(parentPath, rootDirectory),
                  !Self.isOutside(anchorPath, parentPath) else { break }
            anchor = parent
            anchorPath = parentPath
        }
        return anchor
    }

    /// Whether retained evidence is still the same process, still beneath this root.
    private func isLiveDescendant(
        _ evidence: SessionExecutionProcessEvidence,
        of rootPID: pid_t
    ) -> Bool {
        guard let summary = table[evidence.pid],
              summary.startTime == evidence.startTime else { return false }
        var parent = summary.parentPid
        for _ in 0..<SessionExecutionLocusDefaults.processAncestryLimit {
            if parent == rootPID { return true }
            guard let next = table[parent] else { return false }
            parent = next.parentPid
        }
        return false
    }

    /// Outside `directory`, which is neither `path` nor one of its ancestors. An unreadable
    /// root evidences nothing, since there is then nothing to be outside of.
    private static func isOutside(_ path: String, _ directory: String?) -> Bool {
        guard let directory else { return false }
        let prefix = directory.hasSuffix("/") ? directory : directory + "/"
        return path != directory && !path.hasPrefix(prefix)
    }

    private func insertNewest(
        _ candidate: ProcessSummary,
        into candidates: inout [ProcessSummary],
        limit: Int
    ) {
        let insertion = candidates.firstIndex { isNewer(candidate, than: $0) }
            ?? candidates.endIndex
        candidates.insert(candidate, at: insertion)
        if candidates.count > limit { candidates.removeLast() }
    }

    private func isNewer(_ lhs: ProcessSummary, than rhs: ProcessSummary) -> Bool {
        switch (lhs.startTime, rhs.startTime) {
        case let (left?, right?):
            if left.seconds != right.seconds { return left.seconds > right.seconds }
            if left.microseconds != right.microseconds {
                return left.microseconds > right.microseconds
            }
        case (.some, .none): return true
        case (.none, .some): return false
        case (.none, .none): break
        }
        return lhs.pid > rhs.pid
    }
}

/// Coalesces terminal-output edges, and the working state of rendered conversations, into a
/// bounded, background process sample.
///
/// Expected load is one to ten simultaneously working sessions on a machine with hundreds of
/// processes; the stress boundary is every live session working together. They share one
/// process-table walk per second, and each contributes at most eight newest-descendant cwd
/// reads, eight re-reads of retained evidence and one of its root. The output callback itself
/// only replaces one dictionary value and schedules work on the main queue.
@MainActor
final class SessionExecutionProcessObserver: @unchecked Sendable {
    static let shared = SessionExecutionProcessObserver()

    typealias TableReader = @Sendable () -> [pid_t: ProcessSummary]
    typealias WorkingDirectoryReader = @Sendable (pid_t) -> String?
    typealias Delivery = @MainActor (_ paths: [String], _ sessionID: SessionID, _ observedAt: Date) -> Void

    private struct Request: Sendable {
        let rootPID: pid_t
        let generation: UInt64
    }

    private struct Observation: Sendable {
        let request: Request
        let sample: SessionExecutionProcessSample
        let observedAt: Date
    }

    private let scanQueue: DispatchQueue
    private let tableReader: TableReader
    private let workingDirectoryReader: WorkingDirectoryReader
    private let deliver: Delivery
    private let initialDelay: TimeInterval
    private let minimumScanInterval: TimeInterval
    private var pending: [SessionID: Request] = [:]
    private var generations: [SessionID: UInt64] = [:]

    /// The rendered conversations whose agent is working, each with the root it is sampled under.
    ///
    /// A terminal session is sampled on its output, and its CLI goes on drawing while a tool
    /// runs. A rendered conversation's stream is silent for exactly that stretch, which is when
    /// the descendants worth reading exist, so its state is declared rather than inferred from
    /// bytes: every finished scan asks again for each session here, which samples it at this
    /// observer's own interval, sharing the one table walk, until it is declared idle.
    private(set) var workingRoots: [SessionID: pid_t] = [:]

    /// What each session's next sample re-reads; see `SessionExecutionProcessSnapshot.sample`.
    private var evidence: [SessionID: [SessionExecutionProcessEvidence]] = [:]
    private var scanScheduled = false
    private var scanInFlight = false
    private var lastScanAt: TimeInterval = 0

    init(
        scanQueue: DispatchQueue = DispatchQueue(
            label: SessionExecutionLocusDefaults.processQueueLabel,
            qos: .utility
        ),
        tableReader: @escaping TableReader = { ProcessUtility.processTable() },
        workingDirectoryReader: @escaping WorkingDirectoryReader = {
            ProcessUtility.workingDirectory(forPid: $0)?.path
        },
        initialDelay: TimeInterval = SessionExecutionLocusDefaults.processInitialDelay,
        minimumScanInterval: TimeInterval = SessionExecutionLocusDefaults.processMinimumScanInterval,
        deliver: @escaping Delivery = { paths, sessionID, observedAt in
            SessionExecutionLocusTracker.shared.observeProcessWorkingDirectories(
                paths, sessionID: sessionID, observedAt: observedAt
            )
        }
    ) {
        self.scanQueue = scanQueue
        self.tableReader = tableReader
        self.workingDirectoryReader = workingDirectoryReader
        self.initialDelay = initialDelay
        self.minimumScanInterval = minimumScanInterval
        self.deliver = deliver
    }

    func noteOutput(sessionID: SessionID, rootPID: pid_t) {
        guard rootPID > 0 else { return }
        pending[sessionID] = Request(
            rootPID: rootPID,
            generation: generations[sessionID, default: 0]
        )
        scheduleIfNeeded()
    }

    /// Samples `rootPID`'s descendants now and at every later scan, until `noteIdle`.
    func noteWorking(sessionID: SessionID, rootPID: pid_t) {
        guard rootPID > 0 else {
            noteIdle(sessionID: sessionID)
            return
        }
        workingRoots[sessionID] = rootPID
        noteOutput(sessionID: sessionID, rootPID: rootPID)
    }

    /// Ends `noteWorking`'s repetition. A sample already requested still runs, once.
    func noteIdle(sessionID: SessionID) {
        workingRoots[sessionID] = nil
    }

    func forget(sessionID: SessionID) {
        generations[sessionID, default: 0] &+= 1
        pending[sessionID] = nil
        evidence[sessionID] = nil
        workingRoots[sessionID] = nil
    }

    private func scheduleIfNeeded() {
        guard !pending.isEmpty, !scanScheduled, !scanInFlight else { return }
        scanScheduled = true
        let elapsed = ProcessInfo.processInfo.systemUptime - lastScanAt
        let intervalDelay = max(minimumScanInterval - elapsed, 0)
        let delay = max(initialDelay, intervalDelay)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated { self?.startScan() }
        }
    }

    private func startScan() {
        scanScheduled = false
        guard !pending.isEmpty else { return }
        let requests = pending
        pending.removeAll(keepingCapacity: true)
        let retained = requests.keys.reduce(into: [SessionID: [SessionExecutionProcessEvidence]]()) {
            $0[$1] = evidence[$1]
        }
        scanInFlight = true
        lastScanAt = ProcessInfo.processInfo.systemUptime
        let tableReader = self.tableReader
        let workingDirectoryReader = self.workingDirectoryReader

        scanQueue.async { [self] in
            let observedAt = Date()
            let snapshot = SessionExecutionProcessSnapshot(table: tableReader())
            var pathsBySession: [SessionID: Observation] = [:]
            pathsBySession.reserveCapacity(requests.count)
            for (sessionID, request) in requests {
                pathsBySession[sessionID] = Observation(
                    request: request,
                    sample: snapshot.sample(
                        below: request.rootPID,
                        retaining: retained[sessionID] ?? [],
                        workingDirectory: workingDirectoryReader
                    ),
                    observedAt: observedAt
                )
            }
            let completed = pathsBySession
            DispatchQueue.main.async { [self, completed] in
                MainActor.assumeIsolated {
                    finishScan(completed)
                }
            }
        }
    }

    private func finishScan(_ observations: [SessionID: Observation]) {
        scanInFlight = false
        for (sessionID, observation) in observations
        where generations[sessionID, default: 0] == observation.request.generation {
            evidence[sessionID] = observation.sample.evidence.isEmpty
                ? nil : observation.sample.evidence
            deliver(observation.sample.paths, sessionID, observation.observedAt)
        }
        for (sessionID, rootPID) in workingRoots where pending[sessionID] == nil {
            pending[sessionID] = Request(
                rootPID: rootPID,
                generation: generations[sessionID, default: 0]
            )
        }
        scheduleIfNeeded()
    }
}
