import Foundation
import ThreadingRemoteKit

/// Tunables for remote access: the second HTTP/WebSocket server, bound on the doors the owner
/// selected, so a session can be watched and driven from a browser or the iOS app.
///
/// This server is deliberately separate from `MCPServer` and `ExtensionHostService`: those
/// endpoints broker tool permissions and host extensions, and a remote client must never reach
/// them. A value here is a decision about the one surface a remote client can touch.
enum RemoteAccessDefaults {
    // MARK: - Listener

    /// The loopback address. Bound whenever Remote Access is on, because the Hosted Direct
    /// bridge and Tailscale Serve both forward to it, and never advertised to another device.
    static let host = "127.0.0.1"

    /// The scheme loopback speaks, permanently: a bridge and a Serve handler talk plain HTTP to
    /// it, and it reaches this Mac only, so it already answers "who can see the traffic".
    static let cleartextScheme = "http"

    /// The port `https` implies, and therefore the one a status line does not print.
    static let defaultTLSPort = 443

    /// The scheme every routable door speaks. A LAN door over plain HTTP would put a bearer
    /// token on whatever Wi-Fi this Mac has joined, so there is no cleartext fallback for one:
    /// a door with no identity to present reports itself unreachable instead.
    static let tlsScheme = "https"

    /// The port tried first, and the one a paired client remembers.
    ///
    /// The listener used to take an ephemeral port, so the Mac's address changed on every launch
    /// and pairing could not survive a restart. The value itself belongs to `RemoteListenerPorts`
    /// in the shared kit, because the phone walks the same list before deciding this Mac has
    /// moved: two copies of it would drift and cost a re-pair the first time they did.
    static let defaultListenerPort = RemoteListenerPorts.defaultPort

    /// Where the port may land when the configured one is taken.
    ///
    /// Small, fixed and public: a client walks the same list before deciding the Mac has moved,
    /// so one collision does not cost a re-pair. Exhausting it is a named failure, never a
    /// silent ephemeral port, which is the behaviour this replaces. Same shared source as
    /// `defaultListenerPort`, for the same reason.
    static let listenerPortFallbackRange = RemoteListenerPorts.fallbackRange

    /// Privileged ports are refused. Threading is not a root process and a person who types `80`
    /// into a port field is describing a listener this app must not try to open.
    static let minimumListenerPort = 1024
    static let maximumListenerPort = 65535

    /// How long the whole listener may take to answer before the start is called failed.
    ///
    /// A wait with no deadline is not a state. Without this the settings page would sit in
    /// Starting for the life of the process when a listener never leaves `waiting`, which is the
    /// failure shape a transport with no startup deadline already produced once.
    static let listenerStartTimeout: TimeInterval = 10

    /// How long `stop()` waits for the kernel to release the listener's port. Cancellation is
    /// milliseconds in practice; the bound is here so a wedged listener cannot hold the caller.
    static let listenerCancelTimeout: TimeInterval = 2

    /// How long a sticky-port retry yields after Network.framework reports a collision that the
    /// kernel says is no longer real. Ten milliseconds keeps cancellation residue off the hot
    /// loop while remaining invisible beside the listener's ordinary ready transition.
    static let listenerRebindRetryDelay: TimeInterval = 0.01

    /// One interface change arrives as several path updates while the interface settles. The
    /// listener set rebuilds once per burst rather than once per callback.
    static let pathChangeCoalescing: TimeInterval = 0.5

    /// Where the system configuration store keeps the interface carrying the default IPv4
    /// route. A pairing code names one address, and this is how it picks which.
    static let globalIPv4StateKey = "State:/Network/Global/IPv4"

    /// What macOS calls this Mac on the local network. Advertised beside the LAN addresses
    /// because it survives a DHCP move that the addresses do not.
    static let localHostnameSuffix = ".local"

    /// A hostname override is a name, not a document. This bounds what a `defaults write` can
    /// put in front of the URL builder.
    static let maximumAdvertisedHostnameBytes = 253

    /// How long the Application Firewall probe may take before its answer is "unknown".
    ///
    /// Two `socketfilterfw` reads that each returned in under 20 ms on the development machine.
    /// The bound exists because it is a child process on a status path, not because it is slow.
    static let firewallProbeTimeout: TimeInterval = 3
    static let firewallProbeOutputBytes = 4 * 1024

    // MARK: - Wake on Demand

    /// The service a Bonjour Sleep Proxy advertises itself under. Apple's, not ours: an Apple TV,
    /// a HomePod or a capable router publishes it, and its presence is half of what decides
    /// whether a connection can wake this Mac.
    static let sleepProxyServiceType = "_sleep-proxy._udp"

    /// How long the sleep-proxy browse runs before answering "none".
    ///
    /// A proxy on the network answers a query in well under a second; measured on the development
    /// network, the local proxy appeared immediately. Three seconds is generous for a fact that
    /// is only ever rendered as a status line, and it is a ceiling rather than a wait: the browse
    /// finishes the moment a proxy answers.
    static let sleepProxyBrowseTimeout: TimeInterval = 3

    /// How long `pmset -g` may take before "wake for network access" stays unknown.
    static let wakeSettingProbeTimeout: TimeInterval = 3
    static let wakeSettingProbeOutputBytes = 8 * 1024

    /// The serial queue that owns the listener, every connection's I/O, WebSocket framing and
    /// the broadcast fan-out. Stores and AppKit are main-only, so anything touching them hops.
    static let queueLabel = "codes.threading.remote"

    /// Ceiling on concurrent connections. A routable door is reachable by everything else on
    /// that network; a flood of half-open sockets should cost a bounded amount of memory, not an
    /// unbounded one.
    static let maximumConnections = 32

    // MARK: - HTTP phase

    /// A request that never completes must not grow a connection's buffer forever.
    static let maximumRequestBytes = 1 * 1024 * 1024
    /// A reset mutation carries four scalar fields. Refuse oversized JSON before decoding.
    static let maximumUsageResetRequestBytes = 4 * 1024

    /// How long one silent stretch of the HTTP phase may last before the connection is closed:
    /// from accept to a complete request, from a request to its response leaving, and from a
    /// keep-alive response to the next request. An open port attracts probes that open a socket
    /// and say nothing; a connection that keeps being used is never closed for its age.
    static let httpIdleSeconds: TimeInterval = 60

    // MARK: - WebSocket

    /// Largest single WebSocket frame (and reassembled message) accepted from a client. Terminal
    /// input and control messages are tiny; anything approaching this is a client misbehaving.
    static let maximumFrameBytes = 1 * 1024 * 1024

    /// The frame ceiling protects the parser; these action-specific ceilings protect the main
    /// actor from a valid-token client queuing megabyte-sized keystrokes or prompts faster than
    /// AppKit can consume them. A terminal paste may still be substantial, while a native prompt
    /// gets more room for code and logs.
    static let maximumBearerTokenBytes = 256
    static let maximumDeviceIDBytes = 128
    static let maximumMemberNameBytes = 120

    /// What a name field may weigh **before** it is normalized.
    ///
    /// `normalizedMemberName` strips control characters and collapses runs of whitespace, so it
    /// cannot judge the length until it has done that work — and the work is one `String` per
    /// scalar. A megabyte frame of spaces therefore bought a megabyte of allocation to produce a
    /// name that was going to be refused for being empty. The result can only ever shrink, so
    /// the ceiling is generous rather than exact: sixteen times the answer's own limit leaves
    /// room for any real name plus padding, and refuses the frame-sized ones outright.
    static let maximumNameInputBytes = maximumMemberNameBytes * 16
    /// Shared with the composing clients rather than restated here: a phone that pastes a whole
    /// file into a PTY gets no acknowledgement back for a raw write, so it has to ask the same
    /// question before sending instead of pasting into silence.
    static let maximumTerminalInputBytes = RemoteTerminalPaste.maximumBytes
    static let maximumPromptBytes = 256 * 1024
    static let maximumPermissionIDBytes = 256
    static let maximumThemeIDBytes = 256
    static let maximumSessionTitleBytes = 1 * 1024
    static let maximumLaunchIdentifierBytes = 256
    static let maximumRepositoryPathBytes = 16 * 1024
    static let maximumAttachmentBytes = 24 * 1024 * 1024
    static let maximumPushDeviceTokenBytes = 256
    static let maximumNotificationTitleBytes = 160
    static let maximumNotificationBodyBytes = 1500
    static let attentionRequestCooldown: TimeInterval = 30
    /// A guest can cross a brief network handoff without losing control. After this grace the
    /// Mac owner gets control back, so a dead phone cannot strand a shared terminal.
    static let focusedControllerDisconnectGrace: TimeInterval = 30

    /// A freshly upgraded socket must send its `auth` frame within this window or be closed. The
    /// browser `WebSocket` API cannot set headers, so the token arrives in the first frame — an
    /// unauthenticated socket that lingers is refused rather than served.
    static let authDeadlineSeconds: TimeInterval = 5

    /// Protocol-level ping cadence, and how many consecutive missed pongs close the socket. Also
    /// the tick on which expiry and revocation are swept.
    static let pingIntervalSeconds: TimeInterval = 30
    static let missedPongLimit = 2

    /// A slow remote consumer is dropped rather than buffered: if a connection's unsent outbound
    /// bytes exceed this, it is closed (1013). A live terminal must never back-pressure the mirror.
    static let outboundHighWaterBytes = 2 * 1024 * 1024

    /// Finite HTTP responses include catalogues and attachments, independently of the live
    /// WebSocket backlog limit. Keep one bounded response and hand Network.framework at most
    /// one chunk at a time. The margin admits a maximum-size attachment plus its HTTP head.
    static let maximumHTTPResponseBytes = maximumAttachmentBytes + 64 * 1024
    static let httpResponseChunkBytes = 64 * 1024
    static let maximumSearchResponseBytes = 1 * 1024 * 1024

    /// The initial conversation window and each requested history page stay well below the
    /// connection high-water mark. Live changes travel as row deltas after that first window.
    static let maximumRemoteConversationRows = 160
    static let maximumRemoteConversationPageRows = 64
    static let maximumRemoteConversationContentBytes = 128 * 1024
    static let maximumRemoteConversationFieldBytes = 32 * 1024
    static let maximumRemoteStreamingBytes = 32 * 1024
    static let maximumRemoteRunPlanPageSteps = 64
    static let maximumRemoteRunPlanTitleBytes = RunProgressLimits.maximumTitleUTF8Bytes
    static let maximumRemotePermissionBytes = 64 * 1024
    static let maximumRemoteComposerCapabilities = 256
    static let maximumRemoteComposerCapabilityBytes = 64 * 1024

    // MARK: - Terminal mirror

    /// Per-session ring of the most recent raw PTY bytes, replayed verbatim into a joining
    /// client that states no replay budget so it sees roughly the current screen. Large enough
    /// to hold a full TUI repaint.
    static let ringBufferBytes = 512 * 1024

    /// The floor a stated replay budget is raised to.
    ///
    /// This is a floor on *scrollback*, not on correctness: the screen is restated by its own
    /// repaint whatever the history holds, so a tiny budget costs history rather than a
    /// right-looking screen. It exists so a client that states a budget still gets history
    /// worth scrolling through — far below this it is a few lines of a wide grid and the ask is
    /// more plausibly a mistake than an intention.
    static let minimumTerminalReplayBudgetBytes = 16 * 1024

    /// How much scrollback is copied from the Mac's emulator for a client that stated a replay
    /// budget, in cells of the Mac's width: about 300 rows of a 135-column window.
    ///
    /// The copy and its encoding run on the main actor, under the terminal lock for the copy,
    /// so they are bounded by cells and not only by the encoded bytes. This is one repaint of
    /// the largest grid a client may lease (240×160), a cost attach already pays: 500 dense
    /// 128-column rows measured 26 ms to copy and 22 ms to encode in a Debug build. It also
    /// roughly fills the phone, which keeps SwiftTerm's default 500 rows of scrollback and wraps
    /// a full 135-column row onto two of them.
    static let terminalHistoryCellLimit = 240 * 160

    /// How long a released viewport lease keeps holding its grid before the Mac's own frame
    /// decides again.
    ///
    /// A lease change is a real `SIGWINCH` and a full TUI repaint, and backgrounding the iOS app
    /// drops the socket exactly as a deliberate close does — so a glance at a notification used
    /// to cost a working agent two reflows. Two minutes covers that glance, an app switch, a
    /// lock and unlock, or a walk between rooms, and is short enough that a phone genuinely put
    /// down leaves the Mac wrong for at most that long, with the banner on screen saying why.
    static let viewportLeaseGraceSeconds = 120

    /// The floor is zero and it is a real value: it means "release immediately", which is the
    /// behaviour this grace replaced and therefore the one-line way back to it. The ceiling is
    /// generous rather than exact — past a quarter of an hour a held grid stops being a
    /// returning viewer and becomes a Mac stuck at phone width with nothing to explain it.
    static let minimumViewportLeaseGraceSeconds = 0
    static let maximumViewportLeaseGraceSeconds = 900

    // MARK: - Auth rate limiting

    /// Failed-auth attempts (bad token, unapproved device rejected) are counted per device and
    /// globally over this rolling window; past the limit the source is refused without detail.
    static let failedAuthWindow: TimeInterval = 60
    static let failedAuthLimitPerDevice = 10
    static let failedAuthLimitGlobal = 60

    // MARK: - Shares

    /// A minted share expires after this unless the caller chose otherwise. An unused invitation
    /// is a bearer lying around in somebody's messages, so it closes on its own rather than
    /// staying open until someone remembers to revoke it.
    static let defaultShareExpiry: TimeInterval = 24 * 60 * 60

    /// A consumed owner bootstrap is cached just long enough for the same device to retry a lost
    /// acceptance response. The QR rotates immediately, so a photographed old code cannot pair a
    /// second device during this window.
    /// `POST /api/mirror/end` carries one mirror id.
    static let maximumMirrorEndRequestBytes = 1_024
    static let pairingRetrySeconds: TimeInterval = 60
    /// What the hosted service's owner claims begin with (`owner-link.ts`). An accepted bearer of
    /// this shape is redeemed with the service rather than looked up here.
    static let ownerClaimPrefix = "th_claim_"
    /// The same for a Linked Workroom member's claim (`workroom-members.ts`): a device signed into
    /// the account that claimed one of this Mac's people's invitations.
    static let memberClaimPrefix = "th_member_"
    /// The share that holds a workroom person's account-backed devices, one per person, beside
    /// the shares their single-device invitations made. Its id is all that marks it, so an older
    /// build that rewrites the guest-share record keeps it as an ordinary membership.
    static let workroomAccountSharePrefix = "account-"

    // MARK: - Mutation replay

    static let maximumMutationRequestIDBytes = 80
    static let maximumMutationReplayEntries = 256
    static let maximumMutationReplayWaiters = 8
    static let mutationReplayLifetime: TimeInterval = 5 * 60

    /// WebSocket prompts become safely retryable only while their compact result remains in this
    /// in-memory cache. Nothing here persists prompt text; only a SHA-256 fingerprint and status
    /// are retained, bounded across all live sessions.
    static let maximumPromptReplayEntries = 256
    static let promptReplayLifetime: TimeInterval = 5 * 60

    /// How long the device-approval poll (`GET /api/me` returning `pendingApproval`) waits
    /// between polls, echoed to the client so the two agree.
    static let approvalPollSeconds: TimeInterval = 2
}

/// How an interface name and address become a door.
///
/// Names rather than numbers, because that is what the platform gives us and what the rules are
/// actually about. Everything here is a prefix or a range that BSD, Apple or Tailscale defines;
/// nothing is a preference.
enum RemoteInterfaceDefaults {
    /// Wi-Fi, Ethernet and Thunderbolt bridges all appear as `en*`.
    static let lanInterfacePrefix = "en"

    /// Every VPN and the tailnet arrive on a `utun*`.
    static let tunnelInterfacePrefix = "utun"

    /// The kernel's own loopback interface.
    static let loopbackInterfacePrefix = "lo"

    /// Apple's peer-to-peer radios. They carry link-local addresses only, no phone can route to
    /// them, and binding them would put a listener on a link the user never chose. They do not
    /// match the LAN prefix today; they are named because the rule is about them, not about the
    /// spelling of their names.
    static let excludedInterfaceNames: Set<String> = ["awdl0", "llw0"]

    /// `169.254.0.0/16`. A self-assigned address means DHCP did not answer.
    static let ipv4LinkLocalPrefix = "169.254."

    /// `fe80::/10`. Needs a zone identifier that no advertised URL can carry.
    static let ipv6LinkLocalPrefixes = ["fe8", "fe9", "fea", "feb"]

    /// `100.64.0.0/10`, the carrier-grade NAT range Tailscale assigns tailnet addresses from.
    /// A `utun` holding one of these is the tailnet; any other `utun` is somebody's VPN.
    static let tailscaleCGNATFirstOctet: UInt8 = 100
    static let tailscaleCGNATSecondOctets: ClosedRange<UInt8> = 64 ... 127
}
