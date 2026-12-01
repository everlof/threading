import Foundation

/// Discovery for the shell workflow. Building/signing stays in the agent's checkout; the
/// helper publishes only its frozen IPA, never the app's remote-access or MCP listener.
enum IOSInstallGuide {
    static func result(bundle: Bundle = .main) -> MCPToolResult {
        guard let script = bundle.url(forResource: "ios_app_install", withExtension: "py") else {
            return .failure("This Threading build is missing its iOS install helper. Rebuild or update Threading.")
        }
        let quoted = "'" + script.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return .success("""
            Install a signed iPhone app over cellular/internet, using a free temporary Cloudflare Quick Tunnel.

            1. Build and export a development or ad-hoc IPA for the intended iPhone's registered UDID. \
            Use the project's signing configuration. Every app/extension profile must include that device \
            and be unexpired. A simulator .app or App Store IPA cannot use this workflow. \
            Keep the bundle ID and upgrade in place to preserve app data. Development builds may require Developer Mode.
            2. Requires macOS, Python 3.9+ and cloudflared (brew install cloudflared if missing). \
            The user must have requested sharing/installing this app: anyone with the complete bearer link can download it.
            3. Run in your shell, substituting exact paths and the real UDID:
            python3 \(quoted) start --ipa '/path/to/App.ipa' --device-udid 'REGISTERED-UDID' --state-dir '/path/to/private/new-install-directory'

            start validates the staged IPA's signature and device profiles, creates one isolated HTTPS \
            download, checks the public manifest and IPA range, and returns JSON when ready. \
            It supervises its own worker; no nohup or extra server is needed. --minutes is 1–60 (default 60).
            4. In a TUI/terminal chat, prefer show_actions with one action: id=install, kind=install, \
            label=the app and build, value=the returned install_url. Its iPhone button needs no terminal \
            hyperlink support. Set expires_in_seconds no longer than the hosting link has left. \
            Publishing means offered, not installed. In native chat, give the returned markdown verbatim \
            for the Install app card. If show_actions is unavailable, print install_url verbatim on its \
            own line outside a code block. In a visible shell, link --format osc8 prints a short tappable \
            label; agent tool-output renderers may strip OSC 8. Older Threading versions can use page_url \
            in Safari for the one-time bootstrap update.
            5. The person confirms with iOS and opens the installed app. A ready link, HTTP download, or \
            URL-open callback is not installation success. Verify the running build on the phone; for a \
            cellular test disable Wi-Fi in Settings and disconnect USB. Test first with a separate tiny app \
            when the person needs their existing Threading installation available.

            Reuse the same state directory with:
            python3 \(quoted) status --state-dir '/path/to/private/new-install-directory'
            python3 \(quoted) link --state-dir '/path/to/private/new-install-directory' --format markdown
            python3 \(quoted) stop --state-dir '/path/to/private/new-install-directory'

            The Mac must stay awake and online. The tunnel expires automatically and removes its staged IPA. \
            A new start needs a new directory and produces new URLs. Never reuse an expired link or commit \
            receipts/URLs. No Cloudflare account/domain purchase is needed; this is temporary test hosting, \
            without an uptime guarantee. It does not change signing, purchase services, or upload to TestFlight.
            """)
    }
}

extension MCPTools {
    static let iosInstallDeclarations: [MCPToolDefinition] = [
        MCPToolDefinition(
            tool: .iosInstallGuide, name: "ios_install_guide", groupID: "simulator", family: .simulator,
            annotations: MCPToolAnnotations(readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false),
            title: "Install iPhone apps over the internet",
            detail: "Find the signed IPA download workflow for cellular, native chat and TUI installs.",
            symbol: "arrow.down.app",
            decodeArguments: { try $0.decodeIfPresent(EmptyToolArguments.self, forKey: .arguments) ?? EmptyToolArguments() }, observesPanel: false,
            executeArguments: { _, _, _, completion in completion(IOSInstallGuide.result()) },
            description: """
                Get the command and instructions for installing a signed iOS app on an iPhone over \
                cellular/mobile data or internet, without local Wi-Fi or USB. Returns the bundled \
                temporary HTTPS hosting helper and the complete build/sign, start, status, link and \
                stop workflow. Supports Threading's native Install app card and tappable TUI links. \
                This read-only guide starts nothing; run the returned command after the user requests \
                sharing/installing the app. Requires macOS, Python 3.9+, cloudflared and a signed IPA \
                provisioned for the device. The user confirms installation with iOS.
                """,
            inputSchema: MCPInputSchema(properties: [:], required: [])
        )
    ]
}
