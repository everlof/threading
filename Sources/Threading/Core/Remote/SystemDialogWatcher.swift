import CoreGraphics
import Foundation

/// Notices a macOS security prompt that may be holding up an agent, so a person following from
/// their phone hears about it while it is up rather than from the agent's summary afterwards.
///
/// A Keychain access request or an administrator password prompt is drawn by SecurityAgent. It
/// blocks whatever process asked — an agent's `security find-generic-password`, a deploy script
/// reading a stored credential — until someone answers it on the Mac, and nothing about it
/// reaches the session: the tool call simply never returns. **It cannot be answered from
/// anywhere else, and that is by design.** SecurityAgent publishes no accessibility tree to other
/// processes (probed with Accessibility granted: every window reads back as the application
/// element) and ignores synthetic input, so the most Threading can honestly do is say that the
/// prompt is there. Which process asked is not observable either, so the alert names the chats
/// that had a turn open when it appeared as the ones that *may* be waiting, never as the cause.
///
/// **Bounded.** It looks only while a chat has a turn open and a paired device is registered for
/// alerts, once every `interval`, with one `CGWindowListCopyWindowInfo` call off the main actor
/// (about a millisecond on an Apple-silicon Mac with forty windows on screen). Owner names need
/// no Screen Recording grant; window titles, which would, are never read. A prompt must be seen
/// on two consecutive looks before it is reported and missed on two before it is withdrawn, so a
/// dialog flickering through its own animation is one alert, not several.
@MainActor
final class SystemDialogWatcher {
    static let interval: Duration = .seconds(2)
    /// Looks in a row that must agree before an appearance or a dismissal counts.
    static let confirmingLooks = 2
    /// Processes whose on-screen window means macOS is waiting for a person's answer. Only
    /// SecurityAgent, whose windows are always authentication; UserNotificationCenter also draws
    /// privacy prompts but just as often an informational alert that blocks nothing.
    nonisolated static let promptOwners: Set<String> = ["SecurityAgent"]
    /// Smaller than any real prompt; keeps a zero-size or parked helper window from counting.
    nonisolated static let minimumPromptSide: CGFloat = 80

    struct Reporter {
        /// The chats with a turn open when the prompt was confirmed, most recently used first.
        let appeared: @MainActor ([SessionID]) -> Void
        let dismissed: @MainActor ([SessionID]) -> Void
    }

    static let shared = SystemDialogWatcher(
        isPromptOnScreen: { SystemDialogWatcher.isPromptOnScreen(SystemDialogWatcher.onScreenWindows()) },
        sessionsWithOpenTurns: SystemDialogWatcher.sessionsWithOpenTurns,
        canDeliver: { RemoteNotificationService.shared.activeSubscriptionCount > 0 },
        reporter: Reporter(
            appeared: { RemoteNotificationService.shared.systemDialogAppeared(sessionIDs: $0) },
            dismissed: { RemoteNotificationService.shared.systemDialogDismissed(sessionIDs: $0) }
        )
    )

    private let isPromptOnScreen: @Sendable () -> Bool
    private let sessionsWithOpenTurns: @MainActor () -> [SessionID]
    private let canDeliver: @MainActor () -> Bool
    private let reporter: Reporter
    private let observations = AppEventObservations()
    private var isStarted = false
    private var loop: Task<Void, Never>?
    private var agreeingLooks = 0
    private var lastLook = false
    /// The chats an appearance was reported for; non-nil exactly while one is reported.
    private var reported: [SessionID]?

    init(
        isPromptOnScreen: @escaping @Sendable () -> Bool,
        sessionsWithOpenTurns: @escaping @MainActor () -> [SessionID],
        canDeliver: @escaping @MainActor () -> Bool,
        reporter: Reporter
    ) {
        self.isPromptOnScreen = isPromptOnScreen
        self.sessionsWithOpenTurns = sessionsWithOpenTurns
        self.canDeliver = canDeliver
        self.reporter = reporter
    }

    /// Follows turn edges from now on. Idempotent.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        observations.observe(SessionRuntimeDidChange.self) { [weak self] _ in
            self?.reconsider()
        }
        reconsider()
    }

    /// Starts or stops looking to match whether anyone could be told.
    func reconsider() {
        if shouldLook {
            guard loop == nil else { return }
            loop = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self, let look = self.lookIfStillWanted() else { return }
                    let present = await look()
                    self.record(present)
                    do { try await Task.sleep(for: Self.interval) } catch { return }
                }
            }
        } else {
            loop?.cancel()
            loop = nil
            agreeingLooks = 0
            lastLook = false
            withdraw()
        }
    }

    /// One look's outcome. Internal so a test can drive the hysteresis without a clock.
    func record(_ present: Bool) {
        agreeingLooks = present == lastLook ? agreeingLooks + 1 : 1
        lastLook = present
        guard agreeingLooks >= Self.confirmingLooks else { return }
        if present, reported == nil {
            let sessions = sessionsWithOpenTurns()
            guard !sessions.isEmpty else { return }
            reported = sessions
            reporter.appeared(sessions)
        } else if !present {
            withdraw()
        }
    }

    var isReporting: Bool { reported != nil }

    // MARK: - Private Methods

    private var shouldLook: Bool { canDeliver() && !sessionsWithOpenTurns().isEmpty }

    private func lookIfStillWanted() -> (@Sendable () async -> Bool)? {
        guard shouldLook else {
            reconsider()
            return nil
        }
        let isPromptOnScreen = isPromptOnScreen
        return { await Task.detached(priority: .utility) { isPromptOnScreen() }.value }
    }

    private func withdraw() {
        guard let sessions = reported else { return }
        reported = nil
        reporter.dismissed(sessions)
    }

    // MARK: - Reading the Window List

    /// Whether any listed window is a prompt from `promptOwners`. Pure, so the rule is testable
    /// against a recorded list.
    nonisolated static func isPromptOnScreen(_ windows: [[String: Any]]) -> Bool {
        windows.contains { window in
            guard let owner = window[kCGWindowOwnerName as String] as? String,
                  promptOwners.contains(owner),
                  (window[kCGWindowIsOnscreen as String] as? Bool) ?? true,
                  ((window[kCGWindowAlpha as String] as? Double) ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else {
                return false
            }
            return rect.width >= minimumPromptSide && rect.height >= minimumPromptSide
        }
    }

    nonisolated private static func onScreenWindows() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
    }

    private static func sessionsWithOpenTurns() -> [SessionID] {
        let runtime = AgentRuntime.shared
        return runtime.runningSessionIDs
            .filter { runtime.runtimeSnapshot(sessionID: $0).hasOpenTurn }
            .compactMap { ProjectStore.shared.session(withID: $0) }
            .sorted { $0.lastUsedAt > $1.lastUsedAt }
            .map(\.id)
    }
}
