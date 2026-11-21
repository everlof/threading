import Foundation

// MARK: - Session Turn Stop

/// What became of asking a session's live surface to end the turn it has in flight.
enum SessionTurnStopReceipt: Equatable, Sendable {
    /// A native chat's provider stopped the turn. Its conversation stays open.
    case stopped
    /// One Escape was typed into the terminal. The session's own report settles the turn.
    case interruptSent
    /// Escape was pressed in that terminal too recently to press again (`TerminalInterruptGate`).
    case tooSoon(retryAfter: TimeInterval)
    /// No live surface, or no turn in flight to stop.
    case notRunning
    /// A terminal Threading cannot safely press Escape in.
    case terminalNotInterruptible
    /// The provider refused or could not be reached; the turn may still be running.
    case failed(reason: String)
}

extension AgentRuntime {

    /// Ends the turn a session has in flight, the way the user's own Stop does, and leaves the
    /// session open: the native provider's interrupt, or one Escape in a terminal.
    ///
    /// The terminal half is gated exactly as the curfew ladder's Escape is, for the reasons
    /// `curfew.md` records: the runtime must be known to end a turn on Escape
    /// (`escapeInterruptsTerminalTurn`), the session must report its own turns rather than have
    /// them inferred from output, and its tracker must hold a turn open. Without all three the
    /// key could land on a restore chooser, a question, or an idle prompt — where a second Escape
    /// opens Claude's rewind chooser — so the answer is a refusal rather than a keystroke. The
    /// key itself goes through `TerminalInterruptGate`, which the curfew uses too.
    func stopTurn(
        sessionID: SessionID,
        completion: @escaping @MainActor (SessionTurnStopReceipt) -> Void
    ) {
        if let conversation = conversationRuntimeSurface(for: sessionID) {
            guard conversation.isRunning, conversation.isTurnInFlight else {
                return completion(.notRunning)
            }
            conversation.stopCurrentTurn { receipt in
                switch receipt {
                case .reported, .acknowledged: completion(.stopped)
                case .failed(let reason): completion(.failed(reason: reason))
                }
            }
            return
        }

        guard let terminal = terminalRuntimeSurface(for: sessionID), terminal.isRunning,
              terminal.activityTracker.runtimeSnapshot.hasOpenTurn else {
            return completion(.notRunning)
        }
        guard ProjectStore.shared.session(withID: sessionID)?.kind
                .supports(.escapeInterruptsTerminalTurn) == true,
              reportsOwnTurns(sessionID: sessionID) else {
            return completion(.terminalNotInterruptible)
        }
        switch TerminalInterruptGate.shared.press(terminal, sessionID: sessionID) {
        case .pressed: completion(.interruptSent)
        case .tooSoon(let retryAfter): completion(.tooSoon(retryAfter: retryAfter))
        }
    }
}

// MARK: - Terminal Interrupt Gate

/// The one place Escape is typed into an agent's terminal, and the one memory of when.
///
/// Two senders press it — the curfew ladder and a parent stopping its own subagent — and each
/// kept its own spacing at first, so one could press inside the other's: a curfew Escape and a
/// parent's stop a few seconds apart put the second at Claude's idle prompt, where it opens the
/// rewind chooser (`TerminalDefaults.interruptSequence`). Both now press through here, which
/// refuses inside `CurfewDefaults.reinterruptSpacing` of the last press in that terminal by
/// anyone. Bounded by the terminals pressed inside one spacing, and pruned on every press.
@MainActor
final class TerminalInterruptGate {

    // MARK: - Types

    enum Press: Equatable {
        case pressed
        case tooSoon(retryAfter: TimeInterval)
    }

    // MARK: - Properties

    static let shared = TerminalInterruptGate()

    private let now: @MainActor () -> Date
    private var lastPressed: [SessionID: Date] = [:]

    // MARK: - Initialization

    init(now: @escaping @MainActor () -> Date = { Date() }) {
        self.now = now
    }

    // MARK: - Public Methods

    /// Types Escape into `surface` unless that terminal took one inside the spacing.
    func press(_ surface: any AgentTerminalInputSurface, sessionID: SessionID) -> Press {
        let moment = now()
        lastPressed = lastPressed.filter {
            moment.timeIntervalSince($0.value) < CurfewDefaults.reinterruptSpacing
        }
        if let last = lastPressed[sessionID] {
            return .tooSoon(
                retryAfter: CurfewDefaults.reinterruptSpacing - moment.timeIntervalSince(last)
            )
        }
        surface.insertTerminalText(TerminalDefaults.interruptSequence)
        lastPressed[sessionID] = moment
        return .pressed
    }
}
