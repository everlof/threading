import Foundation
import ThreadingRemoteKit

struct ShowActionsArguments: Codable, Sendable {
    let actions: [RemoteSessionAction]?
    let expiresInSeconds: Double?
    enum CodingKeys: String, CodingKey {
        case actions
        case expiresInSeconds = "expires_in_seconds"
    }
}

extension MCPTools {
    static let sessionActionDeclarations: [MCPToolDefinition] = [
        MCPToolDefinition(
            tool: .showActions, name: "show_actions", groupID: "session-lifecycle", family: .session,
            annotations: MCPToolAnnotations(readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false),
            title: "Show action buttons",
            detail: "Offer commands, web links and app installs in the iPhone terminal.",
            symbol: "hand.tap",
            decodeArguments: { try $0.decode(ShowActionsArguments.self, forKey: .arguments) },
            observesPanel: false,
            executeArguments: { handler, arguments, sessionID, completion in
                completion(handler.showActions(arguments, for: sessionID))
            },
            description: """
                Show tappable action buttons above the keyboard in this chat's iPhone terminal/TUI. \
                Use when handing the person a command to enter, a website to open on their phone, \
                or a signed iOS app to install. Prefer this over asking them to copy and paste or \
                printing an OSC 8 hyperlink that the agent TUI may strip. Requires updated Threading \
                on both Mac and iPhone. This first version is for terminal chats on iPhone, not native \
                chat, Mac buttons or the web client.

                Publish 1–3 actions with distinct short ids, descriptive labels and exact values. \
                kind=command inserts the exact single-line value into the current terminal input \
                (or the phone's Compose draft). It NEVER presses Enter or runs a shell itself. \
                Include a prefix such as ! only when the current TUI requires it: do not add one \
                automatically. Preserve quoting; reject multiline/control sequences. No clearing of \
                the person's existing input. kind=link opens an absolute HTTP(S) URL on the tapping \
                iPhone; localhost refers to that iPhone, not this Mac. kind=install hands a validated \
                itms-services download-manifest URL to iOS after a tap; use ios_install_guide to \
                prepare it. iOS still owns confirmation and installation.

                Each call replaces this chat's whole tray. actions=[] clears it. Offers expire after \
                expires_in_seconds (1–3600, default 900), disappear after use or dismissal, and are \
                not saved across a Mac restart. Match installer expiry to the hosting link. Publish \
                once when ready; do not keep republishing dismissed actions. The reply reports \
                publication and connected compatible clients ONLY, never a click, execution or \
                installation. If no client is connected, the offer waits until expiry. Tell the \
                person where to tap and what will happen; do not tell them it already happened.

                Example: {"actions":[{"id":"tests","kind":"command","label":"Run project tests",\
                "value":"! bash scripts/test.sh"},{"id":"preview","kind":"link",\
                "label":"Open preview","value":"https://example.com/preview"}],"expires_in_seconds":900}
                """,
            inputSchema: MCPInputSchema(properties: [
                "actions": MCPPropertySchema(
                    type: .array, description: "Complete tray, at most three actions. [] removes it.",
                    items: MCPArrayItemSchema(type: .object, properties: [
                        "id": MCPPropertySchema(type: .string, description: "Unique short id: 1–48 ASCII letters, digits, hyphens or underscores."),
                        "kind": MCPPropertySchema(type: .string, description: "command, link, or install."),
                        "label": MCPPropertySchema(type: .string, description: "Short descriptive title, at most 160 UTF-8 bytes; the app adds the action verb."),
                        "value": MCPPropertySchema(type: .string, description: "Exact command or URL, at most 4096 UTF-8 bytes. Commands are single-line and never submitted automatically.")
                    ], required: ["id", "kind", "label", "value"])
                ),
                "expires_in_seconds": MCPPropertySchema(type: .number, description: "1–3600 seconds; default 900. Do not outlive an install link.")
            ], required: ["actions"])
        )
    ]
}
