import ThreadingRemoteKit

struct RemoteConversationResultLink: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case workspace(SessionWorkspaceRoute)
        case install(MobileAppInstallLink)
    }
    let title: String
    let detail: String
    let symbol: String
    let action: Action

    /// Three navigation cards at most. An image is linked only when this answer names an
    /// attachment the host actually admitted. Review and Browser explicitly describe current
    /// workspace state; they never claim a historical diff or a successful test result.
    static func links(
        answer: String, attachments: [RemoteAttachmentDTO], workspace: RemoteWorkspaceDTO?
    ) -> [Self] {
        var result = MobileAppInstallLink.links(in: answer).map {
            Self(title: MobileL10n.string("Install app"), detail: "\($0.title)\n\($0.host)",
                 symbol: "arrow.down.app", action: .install($0))
        }
        result.append(Self(
            title: MobileL10n.string("Review changes"), detail: MobileL10n.string("Current working tree"),
            symbol: "plus.forwardslash.minus", action: .workspace(.review)
        ))
        if let attachment = attachments.first(where: {
            $0.kind == .image && !$0.path.isEmpty && answer.contains($0.path)
        }) {
            result.append(Self(title: MobileL10n.string("Open image"), detail: attachment.name,
                               symbol: "photo", action: .workspace(.attachment(id: attachment.id))))
        } else if !attachments.isEmpty {
            result.append(Self(title: MobileL10n.string("Attachments"), detail: MobileL10n.string("Files shared in this chat"),
                               symbol: "paperclip", action: .workspace(.attachments)))
        }
        if let tab = workspace?.browserTabs.first(where: { $0.isActive && !$0.isPrivate }) {
            result.append(Self(title: MobileL10n.string("Open browser"), detail: tab.title,
                               symbol: "globe", action: .workspace(.browser(tabID: tab.id))))
        }
        return Array(result.prefix(3))
    }
}
