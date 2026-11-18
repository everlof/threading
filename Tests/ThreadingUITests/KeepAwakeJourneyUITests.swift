import Darwin
import XCTest

/// A pinned session kept awake comes back after Threading is killed the way Xcode's Stop button
/// kills it: SIGKILL, with no quit path. The next launch therefore reads an unclean exit and holds
/// the restored selection back behind its notice — so with nothing clicked after the relaunch,
/// the second fixture launch can only be keep-awake's.
@MainActor
final class KeepAwakeJourneyUITests: XCTestCase {
    private static let conversation = "00000000-0000-0000-0000-000000000102"

    func testAPinnedSessionIsStartedAgainAfterThreadingIsKilled() throws {
        continueAfterFailure = false
        let sandbox = try UIScenarioSandbox.make()
        let fixture = try sandbox.prepareCodexFileChangeFixture()
        defer { try? sandbox.remove() }
        let launches = sandbox.root.appendingPathComponent("terminal-launches.txt")

        let first = Self.application(in: sandbox, fixture: fixture)
        defer { first.terminate() }
        sandbox.launch(first)
        XCTAssertTrue(first.windows.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(Self.wait(forLaunches: 1, at: launches), .completed,
                       "the restored selection never started its agent")
        let agent = try XCTUnwrap(Self.records(at: launches).first)

        let threading = try XCTUnwrap(Self.owningApplication(of: agent.pid),
                                      "no Threading process owns the fixture agent")
        XCTAssertEqual(kill(threading, SIGKILL), 0)
        XCTAssertTrue(first.wait(for: .notRunning, timeout: 10))

        let second = Self.application(in: sandbox, fixture: fixture)
        defer { second.terminate() }
        sandbox.launch(second)
        XCTAssertTrue(second.windows.firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(second.buttons["Restore"].waitForExistence(timeout: 20),
                      "the relaunch did not read the kill as an unclean exit")
        XCTAssertEqual(Self.wait(forLaunches: 2, at: launches), .completed,
                       "the pinned session was not started after the unclean exit")

        let records = Self.records(at: launches)
        XCTAssertEqual(records.count, 2, "one start per launch, never a second agent")
        XCTAssertNotEqual(records[1].pid, records[0].pid)
        XCTAssertEqual(records.map(\.conversation), [Self.conversation, Self.conversation],
                       "keep-awake resumed a different conversation")
    }

    // MARK: - Helpers

    private static func application(
        in sandbox: UIScenarioSandbox,
        fixture: UIScenarioSandbox.CodexScenarioFixture
    ) -> XCUIApplication {
        let app = XCUIApplication()
        sandbox.configure(app)
        fixture.configure(app, scenarioRoot: sandbox.root)
        app.launchEnvironment["THREADING_UI_SCENARIO_TERMINAL"] = "1"
        app.launchEnvironment["THREADING_UI_SCENARIO_PINNED"] = "1"
        app.launchArguments += ["-keepsPinnedSessionsAwake", "YES"]
        return app
    }

    nonisolated private static func wait(forLaunches count: Int, at url: URL) -> XCTWaiter.Result {
        let launched = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            records(at: url).count >= count
        }, object: nil)
        return XCTWaiter.wait(for: [launched], timeout: 20)
    }

    /// One line per fixture launch: the agent shell's pid, then the conversation it resumed.
    nonisolated private static func records(at url: URL) -> [(pid: pid_t, conversation: String)] {
        ((try? String(contentsOf: url, encoding: .utf8)) ?? "")
            .split(separator: "\n")
            .compactMap { line in
                let fields = line.split(separator: " ")
                guard fields.count == 2, let pid = pid_t(fields[0]) else { return nil }
                return (pid, String(fields[1]))
            }
    }

    /// The Threading process above the fixture agent. Walked rather than assumed one level up,
    /// because the launch may cross a shell before the agent's own.
    nonisolated private static func owningApplication(of pid: pid_t) -> pid_t? {
        var current = pid
        for _ in 0 ..< 8 {
            guard let parent = parentProcessID(of: current), parent > 1 else { return nil }
            if executablePath(of: parent)?.hasSuffix("/Threading.app/Contents/MacOS/Threading") == true {
                return parent
            }
            current = parent
        }
        return nil
    }

    nonisolated private static func parentProcessID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        return info.kp_eproc.e_ppid
    }

    nonisolated private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }
}
