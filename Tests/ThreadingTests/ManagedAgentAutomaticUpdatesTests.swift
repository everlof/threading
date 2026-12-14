import Foundation
import XCTest
@testable import Threading

final class ManagedAgentAutomaticUpdatesTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var store: ManagedAgentRuntimeStore!

    override func setUpWithError() throws {
        suite = "AgentAutomaticUpdates.\(UUID())"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        store = ManagedAgentRuntimeStore(root: root, preferences: defaults)
        try activate("1.0.0")
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: root)
    }

    func testAutomaticSuccessConsumesTheOfferAndPreservesPreviousGeneration() async throws {
        let store = try XCTUnwrap(store)
        let updater = ManagedAgentAutomaticUpdates(store: store, install: { release in
            try store.activate(.init(version: release.version, directory: UUID().uuidString,
                                     executable: release.executable, archiveIntegrity: release.integrity),
                               for: release.kind, preserveExternalSelection: true)
        })
        let remaining = await updater.apply(report())
        XCTAssertTrue(remaining.updates.isEmpty)
        XCTAssertEqual(store.selection(for: .codex).version, "99.0.0")
        XCTAssertEqual(store.receipt(for: .codex)?.previous?.version, "1.0.0")
    }

    func testFailedInstallationKeepsTheOldSelectionAndAnActionableOffer() async {
        let updater = ManagedAgentAutomaticUpdates(store: store, install: { _ in
            throw ManagedAgentError.checksumMismatch
        })
        let remaining = await updater.apply(report())
        XCTAssertEqual(remaining.updates.count, 1)
        XCTAssertEqual(store.selection(for: .codex).version, "1.0.0")
    }

    func testRevertedVersionIsPersistentlyBlockedButANewerVersionCanBeInstalled() async {
        store.rejectAutomaticUpdate("99.0.0", for: .codex)
        let reloaded = ManagedAgentRuntimeStore(root: root, preferences: defaults)
        reloaded.loadReceipts()
        let updater = ManagedAgentAutomaticUpdates(store: reloaded, install: { _ in
            XCTFail("Reverted version must not be reinstalled")
        })
        let remaining = await updater.apply(report())
        XCTAssertTrue(remaining.updates.isEmpty, "Background checks must not nag about the rejected version")
        XCTAssertEqual(reloaded.rejectedVersion(for: .codex), "99.0.0")
        XCTAssertNotEqual(reloaded.rejectedVersion(for: .codex), "100.0.0")
    }

    func testExternalSelectionsAndChangedVersionsAreNeverAutomaticallyUpdated() async throws {
        let updater = ManagedAgentAutomaticUpdates(store: store, install: { _ in XCTFail("Stale selection updated") })
        store.selectExternal("/fixture/external", for: .codex)
        _ = await updater.apply(report())
        XCTAssertEqual(store.selection(for: .codex).executable, "/fixture/external")
        try activate("2.0.0")
        _ = await updater.apply(report())
        XCTAssertEqual(store.selection(for: .codex).version, "2.0.0")
    }

    func testExternalChoiceMadeDuringDownloadSurvivesActivation() throws {
        store.selectExternal("/fixture/new-choice", for: .codex)
        try store.activate(.init(version: "99.0.0", directory: UUID().uuidString,
                                 executable: "codex", archiveIntegrity: "fixture"),
                           for: .codex, preserveExternalSelection: true)
        XCTAssertEqual(store.selection(for: .codex).executable, "/fixture/new-choice")
        XCTAssertFalse(store.selection(for: .codex).managed)
    }

    private func activate(_ version: String) throws {
        try store.activate(.init(version: version, directory: UUID().uuidString,
                                 executable: "codex", archiveIntegrity: "fixture"), for: .codex)
    }

    private func report() -> AgentCLIUpdateReport {
        let release = ManagedAgentCatalog.release(for: .codex)
        let candidate = ManagedAgentRelease(kind: .codex, version: "99.0.0", executable: release.executable,
                                            archiveURL: release.archiveURL, integrity: release.integrity)
        let definition = AgentKind.codex.cliUpdateDefinition
        let update = AgentCLIUpdate(id: definition.id, displayName: definition.displayName,
                                    executable: definition.executable, versionArguments: definition.versionArguments,
                                    comparison: definition.comparison, installedVersion: "1.0.0",
                                    latestVersion: candidate.version, updateArguments: definition.updateArguments,
                                    managedRelease: candidate)
        return AgentCLIUpdateReport(installed: [], updates: [update], failures: [], checkedSourceCount: 1, missingCount: 0)
    }
}
