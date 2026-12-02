import Foundation
import ThreadingRemoteKit

/// Ephemeral offers, not a command queue. At most 64 chats × three bounded values. No disk,
/// transcript scan or timer; publications prune expired entries and receivers expire locally.
@MainActor
final class SessionActionStore {
    static let maximumSessions = 64
    private var publications: [SessionID: RemoteSessionActions] = [:]
    var count: Int { publications.count }

    func publish(
        _ actions: [RemoteSessionAction], for sessionID: SessionID,
        lifetime: TimeInterval, now: TimeInterval = Date().timeIntervalSince1970
    ) throws -> RemoteSessionActions {
        guard lifetime.isFinite, lifetime >= 1, lifetime <= RemoteSessionActionPolicy.maximumLifetime else {
            throw Refusal(message: "expires_in_seconds must be between 1 and 3600 (default 900).")
        }
        guard actions.count <= RemoteSessionActionPolicy.maximumActions,
              Set(actions.map(\.id)).count == actions.count else {
            throw Refusal(message: "Provide at most three actions with distinct ids; [] clears the tray.")
        }
        for action in actions {
            if let error = action.validationError { throw Refusal(message: "Action \(action.id): \(error)") }
        }
        publications = publications.filter { $0.value.expiresAt > now }
        guard actions.isEmpty || publications[sessionID] != nil || publications.count < Self.maximumSessions else {
            throw Refusal(message: "The action offer limit is reached. Clear an earlier tray or wait for its expiry.")
        }
        let value = RemoteSessionActions(publicationID: UUID().uuidString, expiresAt: now + lifetime, actions: actions)
        publications[sessionID] = actions.isEmpty ? nil : value
        return value
    }

    func current(for sessionID: SessionID, now: TimeInterval = Date().timeIntervalSince1970) -> RemoteSessionActions? {
        guard let value = publications[sessionID] else { return nil }
        guard value.expiresAt > now else { publications[sessionID] = nil; return nil }
        return value
    }

    func dismiss(
        publicationID: String, actionID: String?, for sessionID: SessionID,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> RemoteSessionActions? {
        guard let old = current(for: sessionID, now: now), old.publicationID == publicationID else { return nil }
        let actions = actionID.map { id in old.actions.filter { $0.id != id } } ?? []
        guard actions != old.actions else { return nil }
        let archived = old.archivedActions + old.actions.filter { !actions.contains($0) }
        let updated = RemoteSessionActions(publicationID: old.publicationID, expiresAt: old.expiresAt,
            actions: actions, archivedActions: archived)
        publications[sessionID] = updated
        return updated
    }

    struct Refusal: Error { let message: String }
}
