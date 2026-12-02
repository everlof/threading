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

struct OpenIOSInstallArguments: Codable, Sendable {
    let label: String
    let installURL: String
    let expiresInSeconds: Double?
    enum CodingKeys: String, CodingKey {
        case label
        case installURL = "install_url"
        case expiresInSeconds = "expires_in_seconds"
    }
}

extension MCPTools {
    static let sessionActionDeclarations: [MCPToolDefinition] = [
        MCPToolDefinition(
            tool: .openIOSInstall, name: "open_ios_install", groupID: "session-lifecycle", family: .session,
            annotations: MCPToolAnnotations(readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: true),
            title: "Open iPhone installer",
            detail: "Open a requested signed app installer on the active iPhone.", symbol: "arrow.down.app",
            decodeArguments: { try $0.decode(OpenIOSInstallArguments.self, forKey: .arguments) },
            observesPanel: false,
            executeArguments: { handler, arguments, sessionID, completion in
                handler.openIOSInstall(arguments, for: sessionID, completion: completion)
            },
            description: """
                Open a signed app installer directly in this chat's active iPhone terminal, ONLY when \
                the user explicitly asks to install it on their iPhone. Intent matters: a request to \
                build means build only; a request for an install link means provide the link and/or \
                show_actions install button; an explicit request to install means use this tool after \
                preparing the signed download with ios_install_guide. Do not infer installation consent \
                from a build request, a link request, or an earlier install of a different build.

                Pass the helper's exact install_url, a short app/build label, and remaining hosting \
                lifetime (1–3600 seconds). Requires updated Mac/iPhone apps and exactly one compatible \
                phone attached to this terminal chat for the requesting participant. The phone must \
                show this chat in the foreground. Publishes a replacement install action and makes one \
                immediate handoff attempt, never a deferred/reconnect attempt. No arbitrary web URL \
                opening or shell execution. iOS still shows its own Install confirmation; the user \
                must press it. The receipt confirms URL handoff only, NEVER completed installation.

                Used or dismissed actions remain behind the keyboard toolbar's Saved actions button \
                until expiry. On unavailable/inactive failure, offer show_actions or the install link. \
                On timeout/disconnection opening is unconfirmed: do not automatically retry, since \
                the system prompt might already be present. Never call this tool as a background \
                follow-up to merely generating a link.
                """,
            inputSchema: MCPInputSchema(properties: [
                "label": MCPPropertySchema(type: .string, description: "App and build title, at most 160 UTF-8 bytes."),
                "install_url": MCPPropertySchema(type: .string, description: "Exact itms-services download-manifest URL from ios_install_guide's helper; HTTPS manifest required."),
                "expires_in_seconds": MCPPropertySchema(type: .number, description: "Remaining link lifetime, 1–3600 seconds; default 900. Never outlive the download.")
            ], required: ["label", "install_url"])
        ),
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
                prepare it. iOS still owns confirmation and installation. For an explicit request to install now, use open_ios_install instead.

                Each call replaces this chat's whole tray. actions=[] clears it. Offers expire after \
                expires_in_seconds (1–3600, default 900), move into the keyboard toolbar after use or dismissal, and are \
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
