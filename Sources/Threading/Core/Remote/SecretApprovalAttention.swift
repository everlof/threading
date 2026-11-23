import Foundation

/// What keyvault is waiting on in each chat, mirrored from `SecretApprovalBroker` for the main
/// actor.
///
/// A request keyvault sends with the chat's session token belongs to that chat: the chat reads as
/// waiting for an approval on the Mac and the phone (`AgentRuntime.runtimeSnapshot`), the phone
/// finds the request when it opens the chat (`RemoteWorkspaceBridge`), and a notice of something
/// only the Mac can answer becomes the chat's "keyvault is waiting for you at your Mac" alert. The
/// broker is an actor and these readers are synchronous, so it sends a whole snapshot after every
/// change and the newest one wins.
@MainActor
final class SecretApprovalAttention {
    typealias Item = SecretApprovalBroker.Attention.Item

    static let shared = SecretApprovalAttention(changed: SecretApprovalAttention.publish)

    private(set) var bySession: [SessionID: [Item]] = [:]
    private var generation: UInt64 = 0
    private let changed: @MainActor (SessionID, _ before: [Item], _ after: [Item]) -> Void

    init(changed: @escaping @MainActor (SessionID, _ before: [Item], _ after: [Item]) -> Void = { _, _, _ in }) {
        self.changed = changed
    }

    /// Snapshots can cross the actor boundary out of order; an older one never undoes a newer.
    func update(_ attention: SecretApprovalBroker.Attention) {
        guard attention.generation > generation else { return }
        generation = attention.generation
        let before = bySession
        bySession = attention.bySession
        for sessionID in Set(before.keys).union(bySession.keys) {
            let old = before[sessionID] ?? []
            let new = bySession[sessionID] ?? []
            if old != new { changed(sessionID, old, new) }
        }
    }

    func isWaiting(_ sessionID: SessionID) -> Bool {
        bySession[sessionID]?.isEmpty == false
    }

    /// What the chat's phone screen should show first: an approval before a notice, oldest first.
    func head(for sessionID: SessionID) -> Item? {
        bySession[sessionID]?.first
    }

    func hasNotice(_ sessionID: SessionID) -> Bool {
        bySession[sessionID]?.contains { $0.kind == .notice } == true
    }

    private static func publish(_ sessionID: SessionID, before: [Item], after: [Item]) {
        AgentRuntime.shared.publishRuntimeChange(sessionID: sessionID)
        // The invalidation an open chat on the phone listens for; it then reads the workspace,
        // which names what waits here.
        RemoteSessionMirrorRegistry.shared.workspaceBrowserChanged(sessionID, announcesActivity: false)
        let hadNotice = before.contains { $0.kind == .notice }
        let hasNotice = after.contains { $0.kind == .notice }
        if hasNotice, !hadNotice {
            RemoteNotificationService.shared.keyvaultWaitingAtMac(sessionID: sessionID)
        } else if hadNotice, !hasNotice {
            RemoteNotificationService.shared.keyvaultResolvedAtMac(sessionID: sessionID)
        }
    }
}
