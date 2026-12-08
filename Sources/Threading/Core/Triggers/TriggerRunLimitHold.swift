import Foundation

// MARK: - Trigger Run Limit Hold

/// Whether an automation run stays open while its chat is carried past a usage limit
/// (`companies.md` D7).
///
/// A refusal ends the turn, and the turn ending is what settles a run that reported nothing
/// (`SessionCoordinator.settleUnreportedTriggerRun`). Under **Follow Company** that would settle
/// a run whose chat recovery is moving to another login, or has parked to continue at a reset,
/// and the run's receipt would say it ended without a result while its work carried on under it.
/// So while recovery carries the chat (`LimitRecoveryCoordinator.isCarrying`), the run stays
/// open, and it settles when the chat ends, when recovery gives up (`LimitRecoveryDidGiveUp`),
/// or at its own maximum runtime, whichever comes first. **Stop** writes `flagOnly` as the chat's
/// own answer when the run starts, so nothing carries it and the run settles on the refusal as it
/// always did.
///
/// The rule is pure so it is asserted without a run, a chat or a coordinator; the registry beside
/// it is the in-memory list of runs being held, read by the edges that release them.
enum TriggerRunLimitHold {

    /// The answer a run's chat is given for itself when the run starts: Stop's `flagOnly`, or
    /// nothing under Follow Company, so the chat follows its checkout, its login's company, then
    /// Settings like any other.
    static func sessionPolicy(for choice: AutomationLimitChoice) -> LimitRecoveryPolicy? {
        switch choice {
        case .followCompany: nil
        case .stop: .flagOnly
        }
    }

    /// Whether a run that stopped without a result stays open rather than settling now.
    static func keepsOpen(
        _ choice: AutomationLimitChoice,
        recoveryCarriesChat: Bool,
        deadline: Date,
        now: Date = Date()
    ) -> Bool {
        choice == .followCompany && recoveryCarriesChat && now < deadline
    }

    /// When a held run settles anyway: its maximum runtime, counted from when it started.
    static func deadline(startedAt: Date?, maximumRuntimeMinutes: Int, now: Date = Date()) -> Date {
        (startedAt ?? now).addingTimeInterval(TimeInterval(maximumRuntimeMinutes) * 60)
    }
}

// MARK: - Held Runs

/// The chats whose automation runs are being held open for recovery, so the edges that release
/// them (a give-up, the chat ending, the deadline) cost nothing for every other chat.
@MainActor
final class TriggerRunLimitHolds {

    static let shared = TriggerRunLimitHolds()

    private var held: Set<SessionID> = []

    func hold(_ sessionID: SessionID) {
        held.insert(sessionID)
    }

    /// Releases a held run, answering whether there was one to release.
    @discardableResult
    func release(_ sessionID: SessionID) -> Bool {
        held.remove(sessionID) != nil
    }

    func isHeld(_ sessionID: SessionID) -> Bool {
        held.contains(sessionID)
    }
}
