import Foundation
import ThreadingRemoteKit

/// Every host-owned approval an agent waits on, with one authority for Mac and paired-owner
/// answers.
///
/// A question Threading itself puts to the person on an agent's behalf — a browser grant, control
/// of a simulator, moving the chat to another checkout, deleting build output — used to be a sheet
/// on the Mac and nothing else, so a person following the chat from their phone saw it "working"
/// while the agent sat waiting for a click nobody could give from there. Each one is enqueued here
/// instead, beside the sheet: only the head of each bounded per-session queue is projected to the
/// phone, the session reads as waiting for its person (`AgentRuntime.runtimeSnapshot`) for as long
/// as anything is queued, and removal precedes callbacks so competing devices cannot settle twice.
///
/// The wire shape is the browser grant's, `RemoteBrowserPermissionDTO`, with a `source` saying
/// what is asking: the phone keeps browser grants in Workspace → Browser and shows the rest over
/// the chat, and an older phone shows every source as it shows a browser grant.
@MainActor
final class HostApprovalRequests {
    static let maximumPending = 128
    static let maximumPerSession = 8
    static let maximumTitleBytes = 512
    static let maximumMessageBytes = 8_192
    static let lifetime: Duration = .seconds(300)
    static let shared: HostApprovalRequests = HostApprovalRequests(
        observesLifecycle: true, changed: publishChange
    )

    private static func publishChange(sessionID: SessionID, announces: Bool) {
        let head = HostApprovalRequests.shared.pending(for: sessionID)
        // Only a browser grant earns the Browser tab's unread hint. Every source still sends the
        // invalidation, which is what makes an open chat on the phone fetch the new question.
        RemoteSessionMirrorRegistry.shared.workspaceBrowserChanged(
            sessionID, announcesActivity: announces && head?.isBrowserGrant == true
        )
        AgentRuntime.shared.publishRuntimeChange(sessionID: sessionID)
        if announces, let head {
            RemoteNotificationService.shared.hostApprovalRequested(
                sessionID: sessionID, source: head.source ?? .browser
            )
        } else if head == nil {
            RemoteNotificationService.shared.hostApprovalResolved(sessionID: sessionID)
        }
    }

    private struct Pending {
        let sessionID: SessionID
        let request: RemoteBrowserPermissionDTO
        let settle: (RemoteBrowserPermissionDecision) -> Void
        let dismiss: () -> Void
        let deadline: ContinuousClock.Instant
        var expiry: Task<Void, Never>?
    }

    private var requests: [String: Pending] = [:]
    private var queues: [SessionID: [String]] = [:]
    private let observations = AppEventObservations()
    private let now: () -> ContinuousClock.Instant
    private let changed: @MainActor (SessionID, Bool) -> Void

    init(
        observesLifecycle: Bool = false,
        now: @escaping () -> ContinuousClock.Instant = { .now },
        changed: @escaping @MainActor (SessionID, Bool) -> Void = { _, _ in }
    ) {
        self.now = now
        self.changed = changed
        if observesLifecycle {
            observations.observe(TerminalSessionDidEnd.self) { [weak self] event in
                self?.cancel(sessionID: event.sessionID)
            }
            observations.observe(SessionWorkDidChange.self) { [weak self] event in
                if event.kind == .turnEnded { self?.cancel(sessionID: event.sessionID) }
            }
            observations.observe(ProjectsDidChange.self) { [weak self] _ in
                guard let self else { return }
                for sessionID in Array(self.queues.keys) where !RemoteSessionAccess.isVisible(
                    ProjectStore.shared.session(withID: sessionID)
                ) {
                    self.cancel(sessionID: sessionID)
                }
            }
        }
    }

    func pending(for sessionID: SessionID) -> RemoteBrowserPermissionDTO? {
        queues[sessionID]?.first.flatMap { requests[$0]?.request }
    }

    /// Whether a question this long can be put to the phone at all. A caller with a longer one
    /// asks on the Mac alone rather than enqueueing, which would refuse it as a denial.
    static func fits(title: String, message: String) -> Bool {
        title.utf8.count <= maximumTitleBytes && message.utf8.count <= maximumMessageBytes
    }

    func hasPending(for sessionID: SessionID) -> Bool {
        queues[sessionID]?.isEmpty == false
    }

    /// Queue saturation refuses the new call; it never evicts an unanswered grant.
    @discardableResult
    func enqueue(
        sessionID: SessionID,
        title: String,
        message: String,
        allowTitle: String = "Allow Once",
        rememberTitle: String? = "Always Allow This Host",
        allSitesTitle: String? = nil,
        denyTitle: String = "Deny",
        source: RemoteHostApprovalSource = .browser,
        dismiss: @escaping () -> Void,
        settle: @escaping (RemoteBrowserPermissionDecision) -> Void
    ) -> String? {
        guard title.utf8.prefix(Self.maximumTitleBytes + 1).count <= Self.maximumTitleBytes,
              message.utf8.prefix(Self.maximumMessageBytes + 1).count <= Self.maximumMessageBytes,
              requests.count < Self.maximumPending,
              (queues[sessionID]?.count ?? 0) < Self.maximumPerSession else {
            settle(.deny)
            return nil
        }
        let id = UUID().uuidString
        let wasEmpty = queues[sessionID]?.isEmpty ?? true
        requests[id] = Pending(
            sessionID: sessionID,
            request: .init(id: id, title: title, message: message,
                           allowTitle: allowTitle, rememberTitle: rememberTitle,
                           allSitesTitle: allSitesTitle, denyTitle: denyTitle,
                           source: source),
            settle: settle, dismiss: dismiss, deadline: now().advanced(by: Self.lifetime)
        )
        queues[sessionID, default: []].append(id)
        requests[id]?.expiry = Task { [weak self] in
            do { try await Task.sleep(for: Self.lifetime) } catch { return }
            self?.resolve(sessionID: sessionID, id: id, decision: .deny)
        }
        changed(sessionID, wasEmpty)
        return id
    }

    @discardableResult
    func resolve(
        sessionID: SessionID,
        id: String,
        decision: RemoteBrowserPermissionDecision
    ) -> Bool {
        guard let pending = requests[id], pending.sessionID == sessionID else { return false }
        guard decision != .allowRemembered || pending.request.rememberTitle != nil else { return false }
        guard decision != .allowAllSites || pending.request.allSitesTitle != nil else { return false }
        let wasHead = queues[sessionID]?.first == id
        let expired = now() >= pending.deadline
        requests.removeValue(forKey: id)
        queues[sessionID]?.removeAll { $0 == id }
        if queues[sessionID]?.isEmpty == true { queues.removeValue(forKey: sessionID) }
        pending.expiry?.cancel()
        // Closing the Mac sheet can synchronously answer its cancel callback. The identity is
        // already retired, so that answer cannot override the phone's decision.
        pending.dismiss()
        changed(sessionID, wasHead && queues[sessionID] != nil)
        pending.settle(expired ? .deny : decision)
        return !expired
    }

    func cancel(sessionID: SessionID) {
        let ids = queues.removeValue(forKey: sessionID) ?? []
        let pending = ids.compactMap { requests.removeValue(forKey: $0) }
        for request in pending {
            request.expiry?.cancel()
            request.dismiss()
            request.settle(.deny)
        }
        if !pending.isEmpty { changed(sessionID, false) }
    }

    /// The asker no longer needs the answer — a capture stopped, a device went away. The request
    /// settles as a denial, exactly as closing its sheet would have.
    func withdraw(sessionID: SessionID, id: String) {
        resolve(sessionID: sessionID, id: id, decision: .deny)
    }
}
