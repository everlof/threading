import Foundation
import ThreadingRemoteKit

/// One live handoff per phone, at most 16 globally. Ten-second receipt deadline, no replay queue.
@MainActor
final class SessionIOSInstallService {
    struct Endpoint {
        let id: ObjectIdentifier
        let participantID: String
        let isCurrent: @MainActor () -> Bool
        let send: @MainActor (RemoteIOSInstallRequest) -> Void
    }

    private struct Pending {
        let endpointID: ObjectIdentifier
        let sessionID: SessionID
        let completion: @MainActor @Sendable (MCPToolResult) -> Void
        let timeout: Task<Void, Never>
    }
    private var pending: [String: Pending] = [:]
    private let receiptTimeout: Duration

    init(receiptTimeout: Duration = .seconds(10)) { self.receiptTimeout = receiptTimeout }

    func open(
        sessionID: SessionID, participantID: String, endpoints: [Endpoint],
        publish: () throws -> RemoteSessionActions,
        completion: @escaping @MainActor @Sendable (MCPToolResult) -> Void
    ) {
        let candidates = endpoints.filter { $0.participantID == participantID && $0.isCurrent() }
        guard candidates.count == 1, let endpoint = candidates.first else {
            completion(.failure(candidates.isEmpty
                ? "No compatible iPhone is attached to this terminal chat. Open this chat on the updated iPhone and retry, or use show_actions to offer an install button. Nothing was opened."
                : "More than one iPhone connection matches. Keep this chat open on only the intended phone and retry. Nothing was opened."))
            return
        }
        guard pending.count < 16, !pending.values.contains(where: { $0.endpointID == endpoint.id }) else {
            completion(.failure("An iPhone install handoff is already in progress. Do not retry until its receipt arrives."))
            return
        }
        let publication: RemoteSessionActions
        do { publication = try publish() }
        catch let refusal as SessionActionStore.Refusal { completion(.failure(refusal.message)); return }
        catch { completion(.failure("Could not prepare the install action.")); return }
        guard let action = publication.actions.first, action.kind == .install,
              publication.actions.count == 1, publication.isValid() else {
            completion(.failure("The install action is invalid.")); return
        }
        let requestID = UUID().uuidString
        let timeout = Task { [weak self, receiptTimeout] in
            do { try await Task.sleep(for: receiptTimeout) } catch { return }
            self?.finish(requestID, .failure("No iOS handoff receipt arrived. Opening is unconfirmed; do not automatically retry. The install action remains available on the phone."))
        }
        pending[requestID] = Pending(endpointID: endpoint.id, sessionID: sessionID,
            completion: completion, timeout: timeout)
        endpoint.send(RemoteIOSInstallRequest(requestID: requestID,
            publicationID: publication.publicationID, actionID: action.id,
            expiresAt: min(publication.expiresAt, Date().timeIntervalSince1970 + RemoteIOSInstallRequest.lifetime)))
    }

    func receive(requestID: String, result: RemoteIOSInstallResult, endpointID: ObjectIdentifier, sessionID: SessionID) {
        guard let request = pending[requestID], request.endpointID == endpointID, request.sessionID == sessionID else { return }
        let receipt: MCPToolResult
        switch result {
        case .opened:
            receipt = .success("Handed the installer to iOS. The user must still press the system Install button; installation is NOT confirmed. The action stays in the keyboard toolbar until expiry for a manual retry.")
        case .inactive:
            receipt = .failure("The intended terminal chat is not active on the iPhone. Nothing was opened; the install button remains available.")
        case .expired:
            receipt = .failure("The handoff expired before the phone could open it. Nothing was opened.")
        case .invalid:
            receipt = .failure("The iPhone rejected the install request. Nothing was opened.")
        case .busy:
            receipt = .failure("The iPhone is already opening an action. Use the existing install button after it finishes.")
        case .failed:
            receipt = .failure("iOS could not open the installer. The install button remains available for a manual retry.")
        }
        finish(requestID, receipt)
    }

    func disconnect(_ endpointID: ObjectIdentifier) {
        for id in pending.keys.filter({ pending[$0]?.endpointID == endpointID }) {
            finish(id, .failure("The iPhone disconnected before its receipt. Opening is unconfirmed; do not automatically retry."))
        }
    }

    private func finish(_ id: String, _ result: MCPToolResult) {
        guard let request = pending.removeValue(forKey: id) else { return }
        request.timeout.cancel()
        request.completion(result)
    }
}
