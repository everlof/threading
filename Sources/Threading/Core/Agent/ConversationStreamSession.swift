import Foundation

/// The transport behind Threading's native conversation surface.
///
/// Claude and Codex expose different wire protocols, but the view only needs this common
/// conversation-shaped surface. Provider capabilities that do not belong in the parent
/// transcript, such as child-agent reporting, are separate optional protocols.
@MainActor
protocol ConversationStreamSession: AnyObject {
    var onEvent: ((StreamEvent) -> Void)? { get set }
    var onExit: ((Int32) -> Void)? { get set }
    /// A process that never started. Separate from `onExit` so the surface can persist the
    /// reason before it crosses the ordinary dormant-session exit boundary.
    var onLaunchFailure: ((Error) -> Void)? { get set }

    /// Fired whenever an interaction gated by live transport state may have changed.
    ///
    /// A transport may finish establishing a thread, learn the provider's active turn identity,
    /// complete a turn, or lose its process without a parent transcript event carrying every
    /// resulting change to send, Stop, steering, and configuration controls.
    var onInteractionAvailabilityChange: (() -> Void)? { get set }

    /// Whether the logical conversation is open, not merely whether a turn subprocess exists.
    var isRunning: Bool { get }
    var canSend: Bool { get }
    /// The provider has accepted a foreground turn that has not settled yet. This remains true
    /// while a permission or question blocks it, unlike whether Stop is currently available.
    var hasActiveTurn: Bool { get }

    /// Whether the transport will accept a change to *how* the next work is done — model,
    /// reasoning effort, service tier — right now.
    ///
    /// Deliberately not `canSend`, and deliberately not a fact about the runtime. The two
    /// existing answers differ in exactly this: a persistent control channel applies a change
    /// to the next model round-trip of a turn already in flight, so it stays open while the
    /// agent works, while a transport that carries configuration on the turn request itself
    /// needs that turn to have finished first.
    ///
    /// This was a `switch` over `AgentKind` in the conversation view, which meant a new
    /// transport inherited whichever branch its runtime happened to fall into. The default
    /// below is the honest answer for a transport that has not stated one: the chips are
    /// shown disabled rather than offering a change nothing will apply.
    var acceptsConfigurationChange: Bool { get }

    /// Whether the transport states the conversation's permission mode again before every turn,
    /// so a change made between turns reaches the next one without a restart.
    var statesPermissionModeEachTurn: Bool { get }

    /// The live transport process, when one exists — the root of the tree the info panel walks
    /// to find what a natively rendered session is running.
    ///
    /// This is the *subprocess*, so it is deliberately not `isRunning`: logical session state
    /// and transport lifetime are related but are not the same fact.
    ///
    /// Only a pid in this kernel, so a child on a remote host answers nil. Every reader walks this
    /// Mac's process table beneath it — the info panel, an extension's runtime snapshot and the
    /// process observer, which would offer to move the chat to wherever an unrelated local
    /// process with the same number happens to be working.
    var rootProcessIdentifier: pid_t? { get }

    /// Whether the CLI behind this conversation lives in `threading-ptyd` rather than in this
    /// process, and can therefore outlive it.
    ///
    /// A fact about the running child rather than about the runtime: the same transport answers
    /// yes on one launch and no on the next. A supplied plan is an ownership promise: if the host
    /// cannot start it, the stream reports a launch failure instead of creating an app-owned
    /// child. See [`pty-host.md`](../../../../docs/architecture/pty-host.md).
    var isHostBacked: Bool { get }

    func start()

    /// Sends a turn, returning false when the transport cannot accept one yet.
    @discardableResult
    func send(_ text: String) -> Bool

    func finish()
    func terminate()

    /// Hands the CLI to the background host instead of ending it, and answers whether it did.
    ///
    /// The counterpart of `terminate()` on the one path that is not a stop: a quit. A transport
    /// whose child is in this process has nothing to hand over and answers false, and
    /// `terminate()` is still its ending. **Blocking, bounded by `deadline`** — the frame has to
    /// have left before the process does.
    func detachFromBackgroundHost(by deadline: Date) -> Bool

    func detachFromBackgroundHost(by deadline: Date, idleExpiresAt: Date?) -> Bool
}

/// A transport that can expose the provider's execution-bearing wire objects before its
/// conversation adapter flattens them for display.
///
/// This is deliberately separate from `onEvent`: the timeline wants provider-neutral rows,
/// while an audit wants the original tool name, arguments, result object, and lifecycle update.
@MainActor
protocol ProviderExecutionReportingConversation: AnyObject {
    var onProviderExecution: ((ProviderExecutionEvent) -> Void)? { get set }
}

/// A transport whose next turn reads a reasoning-effort choice without restarting.
///
/// The model catalog decides whether levels exist; this protocol answers the separate live-wire
/// question. Codex reads its configuration provider on every `turn/start`. Claude currently
/// accepts effort only at process launch, so its opening composer may offer the choice while its
/// reply composer does not promise a mid-session change the control channel cannot deliver.
@MainActor
protocol ReasoningEffortConfigurableConversation: AnyObject {}

extension ConversationStreamSession {
    var hasActiveTurn: Bool { false }
    var acceptsConfigurationChange: Bool { false }
    var statesPermissionModeEachTurn: Bool { false }

    /// Defaults so a transport with no host-backed path — and every test double — is unchanged
    /// by the background host existing.
    var isHostBacked: Bool { false }

    func detachFromBackgroundHost(by deadline: Date) -> Bool { false }

    func detachFromBackgroundHost(by deadline: Date, idleExpiresAt: Date?) -> Bool {
        detachFromBackgroundHost(by: deadline)
    }

    /// The shared context boundary. Providers continue to own only their text wire protocol;
    /// every reference and comment reaches Claude, Codex, and ACP in the same durable envelope.
    @discardableResult
    func send(_ prompt: ConversationPrompt) -> Bool {
        send(prompt.transportText)
    }
}

/// Optional provider-owned conversation metadata reported outside the transcript.
///
/// ACP exposes this as `session_info_update`; Codex app-server exposes `Thread.name` and
/// `thread/name/updated`. Keeping it separate from the transport contract lets providers that
/// have no live title channel remain honest about that limitation.
@MainActor
protocol SessionTitleReportingConversation: AnyObject {
    var onSessionTitleChange: ((String) -> Void)? { get set }

    /// Authority of every title this transport reports. Most are transient observations;
    /// transports backed by canonical provider metadata opt into the stronger source.
    var sessionTitleSource: AgentTitleSource { get }
}

extension SessionTitleReportingConversation {
    var sessionTitleSource: AgentTitleSource { .reported }
}
