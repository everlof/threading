import AppKit

/// Recovery restores the app's embedded tested pin, then opens the existing editable report.
/// Restoring does not depend on sending a report, and nothing is submitted automatically.
@MainActor
enum AgentCLIRecovery {
    static func canRestore(_ kind: AgentKind, store: ManagedAgentRuntimeStore) -> Bool {
        let selection = store.selection(for: kind)
        return selection.managed && selection.version != nil
            && selection.version != ManagedAgentCatalog.release(for: kind).version
    }

    static func present(_ kind: AgentKind, from presenter: NSViewController,
                        detail: String? = nil, onRestored: (() -> Void)? = nil) {
        guard let store = AgentLocalLaunch.store, canRestore(kind, store: store),
              let failedVersion = store.selection(for: kind).version else { return }
        let known = ManagedAgentCatalog.release(for: kind)
        let window = presenter.view.window?.windowController as? MainWindowController
        let sheet = AgentCLIInstallViewController(kind: kind, runtimes: store, release: known,
                                                  isRecovery: true, install: { release in
            let installer = ManagedAgentInstaller(store: store)
            if store.receipt(for: kind)?.previous?.version == release.version {
                try await installer.rollback(kind)
            } else {
                try await installer.install(release)
            }
            store.rejectAutomaticUpdate(failedVersion, for: kind)
            return store.selection(for: kind).executable
        })
        AgentCLIInstallViewController.present(sheet, from: presenter) { installed in
            guard installed else { return }
            onRestored?()
            let summary = "\(kind.displayName) \(failedVersion)\nRestored tested version: \(known.version)"
            window?.presentReportProblem(prefill: (
                title: L10n.format("%@ update problem", kind.displayName),
                detail: [summary, detail].compactMap { $0 }.joined(separator: "\n\n")
            ), surface: "agentUpdateRecovery")
        }
    }
}
