import AppKit
import os
import XCTest
@testable import Threading

@MainActor
final class Pymobiledevice3ToolingTests: XCTestCase {
    func testTheToolingRowCanBeRevealedByItsTitle() {
        let controller = AdvancedPreferencesViewController(iphoneTooling:
            Pymobiledevice3Tooling(initialState: .absent, automaticallyRefreshes: false)
        )
        XCTAssertNotNil(SettingsRowAnchor.locate(
            title: AdvancedStrings.iphoneToolingTitle,
            in: controller.view
        ))
    }

    func testOnlyASuccessfulInstallPublishesTheRetryEvent() async throws {
        let center = NotificationCenter()
        let observations = AppEventObservations(center: center)
        var notifications = 0
        observations.observe(Pymobiledevice3ToolDidInstall.self) { _ in notifications += 1 }
        let tool = Pymobiledevice3InstalledTool(
            version: "11.13.1",
            executable: URL(fileURLWithPath: "/test/pymobiledevice3")
        )
        let success = Pymobiledevice3Tooling(
            initialState: .absent,
            readStatus: { .absent },
            install: { tool },
            notificationCenter: center
        )
        success.installLatest()
        success.installLatest()
        try await eventually { !success.state.isWorking }
        XCTAssertEqual(notifications, 1, "Repeated presses cannot start duplicate installations")
        XCTAssertEqual(success.state.installedTool, tool)

        let failure = Pymobiledevice3Tooling(
            initialState: .absent,
            readStatus: { .absent },
            install: { throw Pymobiledevice3InstallError.unsupportedVersion },
            notificationCenter: center
        )
        failure.installLatest()
        try await eventually { !failure.state.isWorking }
        XCTAssertEqual(notifications, 1, "A failed installation must not trigger device retries")
        guard case .failed = failure.state else { return XCTFail("Expected installation failure") }

        success.refresh()
        try await eventually { !success.state.isWorking }
        XCTAssertEqual(notifications, 1, "Inspecting Settings never triggers device work")
    }

    func testAnInstallationStartedInAPaneShowsInSettingsAndIsNotInterrupted() async throws {
        let center = NotificationCenter()
        let tool = Pymobiledevice3InstalledTool(
            version: "11.19.4",
            executable: URL(fileURLWithPath: "/test/pymobiledevice3")
        )
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let tooling = Pymobiledevice3Tooling(
            initialState: .absent,
            readStatus: {
                reads.withLock { $0 += 1 }
                return .absent
            },
            install: { tool },
            notificationCenter: center
        )
        let controller = AdvancedPreferencesViewController(iphoneTooling: tooling)
        _ = controller.view
        let button = try XCTUnwrap(
            Self.view(identified: "advanced.iphone-tooling.install", in: controller.view) as? NSControl
        )
        XCTAssertTrue(button.isEnabled)

        tooling.installLatest()
        let installing = try XCTUnwrap(
            Self.view(identified: "advanced.iphone-tooling.install", in: controller.view) as? NSControl
        )
        XCTAssertFalse(installing.isEnabled, "Settings cannot start a second download beside the pane's")
        tooling.refresh()
        XCTAssertEqual(tooling.state, .installing(previous: nil), "Opening Settings waits for it")

        try await eventually { !tooling.state.isWorking }
        XCTAssertEqual(tooling.state.installedTool, tool)
        XCTAssertEqual(reads.withLock { $0 }, 0)
        let done = try XCTUnwrap(
            Self.view(identified: "advanced.iphone-tooling.install", in: controller.view) as? NSControl
        )
        XCTAssertTrue(done.isEnabled)
    }

    func testEveryStateChangeIsAnnounced() async throws {
        let center = NotificationCenter()
        let observations = AppEventObservations(center: center)
        var changes = 0
        observations.observe(Pymobiledevice3ToolingDidChange.self) { _ in changes += 1 }
        let tooling = Pymobiledevice3Tooling(
            initialState: .absent,
            readStatus: { .damaged },
            install: { throw Pymobiledevice3InstallError.pythonUnavailable },
            notificationCenter: center
        )

        tooling.refresh()
        XCTAssertEqual(changes, 1)
        try await eventually { !tooling.state.isWorking }
        XCTAssertEqual(tooling.state, .damaged)
        XCTAssertEqual(changes, 2)
    }

    private static func view(identified identifier: String, in root: NSView) -> NSView? {
        if root.accessibilityIdentifier() == identifier { return root }
        for child in root.subviews {
            if let found = view(identified: identifier, in: child) { return found }
        }
        return nil
    }

    private func eventually(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !predicate() {
            guard ContinuousClock.now < deadline else { return XCTFail("State did not settle") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
