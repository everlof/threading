import Foundation
import ThreadingController
import ThreadingRemoteKit

/// Tells the owner a workroom message is for them: the person wrote to them instead of the agent
/// that asked, or the agent brought them in. A banner on this Mac opens the question in the asking
/// chat's Workroom tab; a notification on the owner's paired phones opens it in their Linked
/// Workroom, with the message as its body only on a phone that consented to previews.
@MainActor
enum WorkroomOwnerNotifier {
    enum Moment: Equatable {
        /// The person, by name, wrote to the owner.
        case personWrote(String)
        /// The asking chat, by name, brought the owner in.
        case agentWrote(String)
    }

    static func notify(_ moment: Moment, text: String, about question: WorkroomQuestion) {
        let title: String
        var writer: Set<String> = []
        switch moment {
        case let .personWrote(name):
            title = L10n.format("%@ wrote to you", name)
            // An owner phone that holds the person's membership too is where they just wrote it.
            writer = RemoteAccessCoordinator.shared.workroomDeviceIDs(for: question.person)
        case let .agentWrote(name): title = L10n.format("%@ asks for you", name)
        }
        let eventID = UUID().uuidString.lowercased()
        if question.asker.kind == .session {
            AttentionAlertCenter.shared.postRequestedUpdate(
                eventID: eventID, sessionID: SessionID(question.asker.id), title: title, body: text,
                destination: .session, workroomQuestionID: question.id.description
            )
        }
        func event(body: String) -> RemoteNotificationEventDTO {
            RemoteNotificationEventDTO(
                id: eventID, kind: .workroom, hostID: RemoteHostIdentity.current.id,
                sessionID: question.id.description,
                title: WorkroomAppNotifier.clipped(title),
                body: WorkroomAppNotifier.clipped(body)
            )
        }
        RemoteNotificationService.shared.deliverWorkroomToOwner(
            event(body: text),
            withoutPreview: event(body: L10n.format("About “%@”", question.draft.title)),
            sparing: writer
        )
    }
}
