import Foundation

/// A fixed inventory, installed sequentially through the same staging/verification transaction
/// as a manual update. No live process is restarted and external choices are never changed.
struct ManagedAgentAutomaticUpdates: Sendable {
    typealias Install = @Sendable (ManagedAgentRelease) async throws -> Void
    let store: ManagedAgentRuntimeStore
    private let install: Install

    init(store: ManagedAgentRuntimeStore, install: Install? = nil) {
        self.store = store
        self.install = install ?? {
            try await ManagedAgentInstaller(store: store).install($0, preserveExternalSelection: true)
        }
    }

    func apply(_ report: AgentCLIUpdateReport) async -> AgentCLIUpdateReport {
        var remaining: [AgentCLIUpdate] = []
        for update in report.updates {
            guard !Task.isCancelled, let release = update.managedRelease,
                  ManagedAgentReleaseResolver.usesIndependentCatalog(release.kind) else {
                remaining.append(update)
                continue
            }
            let selected = store.selection(for: release.kind)
            if store.rejectedVersion(for: release.kind) == release.version { continue }
            guard selected.managed, selected.version == update.installedVersion else {
                remaining.append(update)
                continue
            }
            do {
                try await install(release)
            } catch {
                // The installer keeps the old selection on every staging/verification failure.
                // Leave the offer actionable, and retry transient failures on the next sweep.
                remaining.append(update)
                ThreadingLogger.updates.warning("Automatic agent update failed tool=\(release.kind.rawValue, privacy: .public) version=\(release.version, privacy: .public)")
            }
        }
        return AgentCLIUpdateReport(installed: report.installed, updates: remaining, failures: report.failures,
                                    checkedSourceCount: report.checkedSourceCount, missingCount: report.missingCount)
    }
}
