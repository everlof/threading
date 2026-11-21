import Foundation

@MainActor
extension SessionCoordinator {
    /// Creates, adopts, and only then launches a managed child. The supervision row is durable
    /// before the child can speak, so a launch failure never leaves running work outside the
    /// manager's fleet and a manager recovering from compaction can list the child immediately.
    func spawnSupervisedSession(
        plan: ScheduledSessionPlan,
        brief: String,
        sideChatParentID: SessionID?,
        managerID: SessionID
    ) -> Result<AgentSession, SupervisionActionFailure> {
        let opening = guardrailedBrief(brief, from: managerID)
        let session: AgentSession?
        if let sideChatParentID {
            session = environment.projectStore.addSideChat(
                of: sideChatParentID,
                title: SessionNaming.promptTitle(from: brief)
            )
        } else {
            session = startSessionUnattended(plan: plan, title: brief)
        }
        guard let session else {
            return .failure(.init(L10n.string("The child session could not be created.")))
        }

        switch ControlGrantStore.shared.adopt(
            childID: session.id,
            by: managerID,
            brief: brief
        ) {
        case .adopted, .alreadyManaged:
            break
        case .released, .refused:
            discardUnlaunchedSupervisedSession(session)
            return .failure(.init(L10n.string("The supervision record could not be saved.")))
        }

        guard container.launchInBackground(sessionID: session.id, initialPrompt: opening) else {
            _ = ControlGrantStore.shared.release(
                childID: session.id,
                by: managerID,
                outcome: "Launch failed"
            )
            discardUnlaunchedSupervisedSession(session)
            return .failure(.init(L10n.string("The child session could not be launched.")))
        }

        sidebar.reload()
        onPresentationChanged()
        environment.eventLog.record(.session, "Manager spawned supervised session", [
            "manager": managerID.uuidString,
            "child": session.id.uuidString,
            "sideChat": sideChatParentID?.uuidString ?? "none",
        ])
        return .success(session)
    }

    /// Starts a subagent: a chat `parentID` starts for its own task, nested under it.
    ///
    /// The same three steps as a manager's child — create, record the tenure, launch — with
    /// the lineage set at birth so the row first appears under its parent, and the brief framed
    /// to say its reply goes back by mail. A failed step undoes the earlier ones.
    ///
    /// `checkoutPath`, already validated as a root of the parent's repository, files the
    /// subagent under that checkout's project — added the way the user adds a folder when it is
    /// not one yet — because a chat belongs to the checkout it runs in, exactly as a checkout
    /// move files it. Its lineage still names the parent, which keeps it the parent's to bound,
    /// stop and archive wherever it is filed.
    func spawnSubagent(
        plan: ScheduledSessionPlan,
        brief: String,
        parentID: SessionID,
        checkoutPath: String? = nil
    ) -> Result<AgentSession, SupervisionActionFailure> {
        guard let parent = environment.projectStore.session(withID: parentID) else {
            return .failure(.init(L10n.string("The subagent could not be created.")))
        }
        var plan = plan
        var addedCheckout: ProjectID?
        if let checkoutPath {
            let folder = URL(fileURLWithPath: checkoutPath, isDirectory: true)
            let canonical = ProjectDirectory.canonicalURL(folder).path
            let wasProject = environment.projectStore.projects.contains { $0.folderPath == canonical }
            guard let checkout = environment.projectStore.addProject(folderURL: folder) else {
                return .failure(.init(L10n.string("The subagent's checkout could not be added.")))
            }
            if !wasProject { addedCheckout = checkout.id }
            plan.projectID = checkout.id
        }
        // A checkout added for this start goes again if the start does not happen, so a failed
        // call leaves no empty row behind in the user's sidebar.
        let discardAddedCheckout = { [environment] in
            guard let addedCheckout,
                  environment.projectStore.project(withID: addedCheckout)?.holdsNothing == true else { return }
            _ = environment.projectStore.removeProject(id: addedCheckout)
        }
        guard let session = startSessionUnattended(
            plan: plan,
            title: brief,
            lineage: .subagent(of: parentID)
        ) else {
            discardAddedCheckout()
            return .failure(.init(L10n.string("The subagent could not be created.")))
        }

        switch ControlGrantStore.shared.adopt(childID: session.id, by: parentID, brief: brief) {
        case .adopted, .alreadyManaged:
            break
        case .released, .refused:
            discardUnlaunchedSupervisedSession(session)
            discardAddedCheckout()
            return .failure(.init(L10n.string("The supervision record could not be saved.")))
        }

        let opening = WorkspaceControlPlane.subagentBriefPrefixed(brief, from: parent)
        guard container.launchInBackground(sessionID: session.id, initialPrompt: opening) else {
            _ = ControlGrantStore.shared.release(
                childID: session.id,
                by: parentID,
                outcome: "Launch failed"
            )
            discardUnlaunchedSupervisedSession(session)
            discardAddedCheckout()
            return .failure(.init(L10n.string("The subagent could not be launched.")))
        }

        sidebar.reload()
        onPresentationChanged()
        environment.eventLog.record(.session, "Chat started a subagent", [
            "parent": parentID.uuidString,
            "child": session.id.uuidString,
            "kind": session.kind.rawValue,
        ])
        return .success(session)
    }

    func resumeSupervisedSession(_ sessionID: SessionID) -> Bool {
        let launched = container.launchInBackground(sessionID: sessionID)
        if launched {
            sidebar.refreshRows()
            onPresentationChanged()
        }
        return launched
    }

    func moveSupervisedSession(
        _ sessionID: SessionID,
        to account: AgentAccount,
        managerID: SessionID
    ) async -> Result<String, SupervisionActionFailure> {
        guard let session = environment.projectStore.session(withID: sessionID) else {
            return .failure(.init(L10n.string("The child session is no longer available.")))
        }
        let oldAccount = AgentAccountDiscovery.account(
            for: session.kind,
            handle: session.accountHandle
        )
        guard await moveSessionWithoutConfirmation(sessionID, to: account) else {
            return .failure(.init(L10n.string("The conversation could not be moved.")))
        }

        if let supervision = ControlGrantStore.shared.activeManager(of: sessionID) {
            _ = ControlGrantStore.shared.appendEvent(
                .moved,
                detail: "\(oldAccount?.displayName ?? session.accountHandle.name) → \(account.displayName)",
                to: supervision
            )
        }
        ManagerActionNoticeStore.shared.recordMove(
            sessionID: sessionID,
            managerID: managerID,
            from: oldAccount,
            to: account
        )
        return .success(oldAccount?.displayName ?? session.accountHandle.name)
    }

    func finishSupervisedWorkspace(_ sessionID: SessionID, managerID: SessionID) -> Bool {
        guard environment.projectStore.session(withID: sessionID) != nil else { return false }
        if let supervision = ControlGrantStore.shared.activeManager(of: sessionID) {
            _ = ControlGrantStore.shared.appendEvent(
                .workspaceFinished,
                detail: "Requested by manager \(managerID.uuidString.lowercased())",
                to: supervision
            )
        }
        archiveAtAgentRequest(
            sessionID,
            reason: "Finished by manager",
            requestedByManagerID: managerID
        )
        return true
    }

    private func guardrailedBrief(_ brief: String, from managerID: SessionID) -> String {
        guard let manager = environment.projectStore.session(withID: managerID) else { return brief }
        return WorkspaceControlPlane.provenancePrefixed(brief, from: manager)
    }

    private func discardUnlaunchedSupervisedSession(_ session: AgentSession) {
        if let workspace = session.managedWorkspace {
            try? ManagedGitWorkspace.discardUnstarted(workspace)
        }
        _ = environment.projectStore.removeSession(id: session.id)
        sidebar.reload()
    }
}
