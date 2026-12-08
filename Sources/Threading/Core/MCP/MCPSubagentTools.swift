import Foundation

// MARK: - Subagent Tool Arguments

/// A subagent to start: the brief it opens on, and the same frozen launch choices a manager's
/// `spawn_session` takes, so one rule (`SpawnChildChoices`) decides what an omitted choice means.
///
/// `checkoutPath` is a subagent's own: the root of an existing checkout of the parent's
/// repository to run in, named by path because a branch name is never an identity.
struct StartSubagentArguments: Codable, Sendable {
  let brief: String?
  let plan: SpawnSessionPlanArguments?
  let checkoutPath: String?

  private enum CodingKeys: String, CodingKey {
    case brief, plan
    case checkoutPath = "checkout_path"
  }

  init(brief: String?, plan: SpawnSessionPlanArguments? = nil, checkoutPath: String? = nil) {
    self.brief = brief
    self.plan = plan
    self.checkoutPath = checkoutPath
  }
}

// MARK: - Subagent Tool Declarations

extension MCPTools {
  /// The "Subagents" group, a switch of its own so the user's switch for delegation is not the
  /// same switch as messaging. Every rule — depth, bounds, the parent's ceiling, who may stop
  /// whose turn — lives in `WorkspaceControlPlane`; these declarations own only the wire contract.
  static let subagentDeclarations: [MCPToolDefinition] = [
    MCPToolDefinition(
      tool: .startSubagent,
      name: "start_subagent",
      groupID: "subagents",
      family: .subagents,
      annotations: MCPToolAnnotations(
        readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: true
      ),
      title: "Start subagent",
      detail: "Hand part of this task to another agent, on any provider, as a chat nested here.",
      symbol: "arrow.turn.down.right",
      decodeArguments: { container in
        try container.decodeIfPresent(StartSubagentArguments.self, forKey: .arguments)
          ?? StartSubagentArguments(brief: nil)
      },
      observesPanel: false,
      executeArguments: { handler, arguments, sessionID, completion in
        handler.startSubagent(arguments, for: sessionID, completion: completion)
      },
      description: """
        Start a subagent: a chat of your own, on any provider, working on a brief you write. It \
        is not your provider's built-in subagent but a real chat, nested under this one in the \
        user's sidebar, that the user can open and steer; it runs on its own login's usage. \
        Use it to hand part of your task to another agent — a second opinion from another \
        model, a piece of work to run beside yours.

        Its final reply to each turn you started comes back to you as mail: you are told mail \
        is waiting and read it with mail_inbox. Keep working meanwhile; watch_session waits for \
        its turn to settle without polling, and reports a usage limit or an exit, which send no \
        mail. Send it follow-ups with mail_send. stop_subagent ends a turn it should not finish. \
        archive_session with its session_id files it away when you are done, stopping it first \
        if it is mid-turn.

        plan.kind is claude, codex, grok or cursor. It runs in Threading's native chat unless \
        plan.uses_native_ui is false, which runs a claude subagent in its own terminal (TUI) \
        instead. On this chat's own runtime the subagent inherits its login, model, effort and \
        fast mode; on another it starts on that runtime's defaults unless plan names them. \
        permission_mode defaults to the mode this chat is running in now, or to the owner's \
        exact account grant when one applies, and may not exceed it. checkout_path runs it in \
        another existing checkout (worktree) of this repository. At most 4 live subagents, \
        6 starts per 10 minutes, and a subagent cannot start subagents of its own.

        A different login or provider requires owner consent for that exact account. The \
        owner can preapprove future starts in this chat's Permissions pane, or remember an \
        approval there until revoked. Otherwise each start asks in Threading. The user sees the exact account, model and refreshed usage before it starts. Even \
        best is resolved to one account before approval. An inherited account needs no extra \
        approval. When this chat's login is in a company that switches accounts, a subagent on \
        this runtime that names no account starts on that company's login with room instead, \
        without asking, and best never leaves the company. A denial starts nothing; do not \
        retry another account unless the user asks. \
        A login the owner blocked for this chat is never offered or chosen as best, and naming \
        it is refused without asking.
        """,
      inputSchema: MCPInputSchema(properties: [
        "brief": MCPPropertySchema(
          type: .string,
          description: "The task, written for an agent that has none of your context."
        ),
        "checkout_path": MCPPropertySchema(
          type: .string,
          description: "Optional absolute root of an existing, branch-attached checkout (worktree) of this repository to run in."
        ),
        "plan": MCPPropertySchema(
          type: .object,
          description: "Optional launch choices.",
          properties: [
            "kind": MCPPropertySchema(
              type: .string,
              description: "claude, codex, grok, cursor or antigravity; defaults to this chat's runtime."
            ),
            "account": MCPPropertySchema(
              type: .string,
              description: "Login id or best; omit for the default. Not accepted for grok, cursor or antigravity."
            ),
            "model": MCPPropertySchema(type: .string, description: "Optional model identifier."),
            "reasoning_effort": MCPPropertySchema(type: .string, description: "Optional reasoning effort."),
            "fast_mode": MCPPropertySchema(type: .boolean, description: "Optional fast-mode choice."),
            "branch": MCPPropertySchema(type: .string, description: "Optional existing checkout branch."),
            "uses_native_ui": MCPPropertySchema(
              type: .boolean,
              description: "false runs a claude subagent in its terminal (TUI); defaults to Threading's native chat."
            ),
            "permission_mode": MCPPropertySchema(
              type: .string,
              description: "Defaults to this chat's current mode, or the owner's exact account ceiling; may not exceed it."
            ),
            "managed_workspace_plan": MCPPropertySchema(
              type: .object,
              description: "Optional isolated worktree; its work is kept for the user to review.",
              properties: [
                "delivery": MCPPropertySchema(type: .string, description: "keepForReview.")
              ],
              required: ["delivery"]
            ),
          ],
          required: []
        ),
      ], required: ["brief"])
    ),
    MCPToolDefinition(
      tool: .stopSubagent,
      name: "stop_subagent",
      groupID: "subagents",
      family: .subagents,
      annotations: MCPToolAnnotations(
        readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false
      ),
      title: "Stop subagent",
      detail: "End the turn one of this chat's subagents is running, keeping its chat open.",
      symbol: "stop.circle",
      decodeArguments: { container in
        try container.decodeIfPresent(SessionReferenceArguments.self, forKey: .arguments)
          ?? SessionReferenceArguments()
      },
      observesPanel: false,
      executeArguments: { handler, arguments, sessionID, completion in
        handler.stopSubagent(arguments, for: sessionID, completion: completion)
      },
      description: """
        Stop the turn a subagent you started is running, as the user's Stop button does: its \
        provider interrupts a native chat, and Threading presses Escape in a terminal. The \
        subagent's chat stays open, keeps its work so far, and sends no mail for the stopped \
        turn; give it a corrected brief with mail_send, or archive it with archive_session. \
        Only your own subagents, and never a turn the user typed into one.
        """,
      inputSchema: MCPInputSchema(properties: [
        "session_id": MCPPropertySchema(
          type: .string,
          description: "The subagent's Threading id, as start_subagent or list_sessions named it."
        ),
      ], required: ["session_id"])
    ),
  ]
}
