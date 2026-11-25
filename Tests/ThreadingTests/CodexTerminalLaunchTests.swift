import XCTest
@testable import Threading

final class CodexTerminalLaunchTests: XCTestCase {
    func testSupervisorKeepsCredentialPrefixOutsideItsLongLivedScript() {
        var terminal = ShellCommand(word: "env")
        terminal.append(word: "CODEX_HOME=/account's home")
        terminal.append(word: "THREADING_SESSION_TOKEN=PRIVATE_TOKEN")
        terminal.append(word: "/selected/codex")
        terminal.append(flag: "-m", value: "chosen-model")
        terminal.append(operand: "- prompt with $(touch /unexpected) and 'quotes'")
        var server = ShellCommand(word: "/selected/codex")
        server.append(word: "app-server")
        server.append(flag: "--listen", value: "unix:///private/socket")
        let script = CodexTerminalLaunch.script(server: server, socketPath: "/private/socket")
        XCTAssertFalse(script.contains("PRIVATE_TOKEN"))
        XCTAssertFalse(script.contains("prompt with"))
        let wrapped = CodexTerminalLaunch.wrap(terminal, server: server, socketPath: "/private/socket", store: nil)
        XCTAssertEqual(wrapped.executableWord, "/bin/sh")
        XCTAssertTrue(wrapped.source.hasPrefix("'env' 'CODEX_HOME="))
        XCTAssertTrue(wrapped.source.hasSuffix("-- '- prompt with $(touch /unexpected) and '\\''quotes'\\'''"))
    }

    func testPrivateSocketIsStableShortAndSessionScoped() {
        let id = SessionID()
        let path = CodexTerminalLaunch.socketPath(for: id)
        XCTAssertEqual(path, CodexTerminalLaunch.socketPath(for: id))
        XCTAssertNotEqual(path, CodexTerminalLaunch.socketPath(for: SessionID()))
        XCTAssertLessThan(path.utf8.count, 104)
    }

    func testRemoteResumeReceivesTheExecutionDirectoryExplicitly() throws {
        let root = URL(fileURLWithPath: "/private/tmp/ctl-\(UUID().uuidString)")
        let checkout = root.appendingPathComponent("a checkout's directory")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: false)
        let client = root.appendingPathComponent("codex")
        try """
        #!/usr/bin/python3
        import json, os, signal, socket, sys
        if '--help' in sys.argv:
            print('unix://PATH --remote')
        elif sys.argv[1] == 'app-server':
            server = socket.socket(socket.AF_UNIX)
            server.bind(sys.argv[-1].removeprefix('unix://'))
            server.listen()
            signal.pause()
        else:
            if '--cd' not in sys.argv:
                sys.exit('tui.resume_cwd = "current" requires --cd when using a remote workspace')
            print(json.dumps({'args': sys.argv[1:], 'cwd': os.getcwd()}))
        """.write(to: client, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: client.path)

        let socket = root.appendingPathComponent("server.sock").path
        var server = ShellCommand(word: client.path)
        server.append(word: "app-server")
        server.append(flag: "--listen", value: "unix://\(socket)")
        var terminal = ShellCommand(word: client.path)
        terminal.append(words: ["resume", "saved-conversation"])
        let command = CodexTerminalLaunch.wrap(terminal, server: server, socketPath: socket, store: nil)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command.source]
        process.currentDirectoryURL = checkout
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        let ended = expectation(description: "terminal supervisor exits")
        process.terminationHandler = { _ in ended.fulfill() }
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        wait(for: [ended], timeout: 15)
        guard !process.isRunning else { return }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let diagnostics = errors.fileHandleForReading.readDataToEndOfFile()
        XCTAssertEqual(process.terminationStatus, 0, String(decoding: diagnostics, as: UTF8.self))
        guard process.terminationStatus == 0 else { return }
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cwd = try XCTUnwrap(result["cwd"] as? String)
        XCTAssertEqual(result["args"] as? [String], [
            "--remote", "unix://\(socket)", "--cd", cwd, "resume", "saved-conversation"
        ])
        XCTAssertEqual(cwd, checkout.path)
    }

    // MARK: - Every exit says why

    /// The 0.11.1 failure: a server that refused its own flags exited before its socket existed,
    /// its words went to /dev/null, and the supervisor's bare `exit 1` left an empty screen.
    func testAServerThatDiesBeforeItsSocketIsNamedWithItsOwnLastWords() throws {
        let run = try runSupervisor(client: """
        if sys.argv[1] == 'app-server':
            sys.stderr.write('\\x1b[31mError:\\x1b[0m approval_policy = "untrusted" is no longer supported\\n')
            sys.exit(1)
        sys.exit('the terminal started without a server')
        """)
        XCTAssertEqual(run.status, 1)
        XCTAssertTrue(run.errors.contains(
            "Threading: Codex's server exited with status 1 before the chat could connect."), run.errors)
        XCTAssertTrue(run.errors.contains(
            "Error: approval_policy = \"untrusted\" is no longer supported"), run.errors)
        XCTAssertFalse(run.errors.contains("\u{1B}["), "the log tail is printed without colour codes")
        XCTAssertFalse(run.errors.contains("terminal started"))
        XCTAssertTrue(run.log.contains("is no longer supported"), "the log outlives the launch")
    }

    func testACodexThatExitsRightAfterStartingShowsTheServerLogBesideItsOwnError() throws {
        let run = try runSupervisor(client: """
        if sys.argv[1] == 'app-server':
            sys.stderr.write('ERROR codex_app_server: rejected thread/resume\\n')
            sys.stderr.flush()
            server = socket.socket(socket.AF_UNIX)
            server.bind(sys.argv[-1].removeprefix('unix://'))
            server.listen()
            signal.pause()
        sys.stderr.write('Error: Permission overrides are not supported when resuming a remote task.\\n')
        sys.exit(3)
        """)
        XCTAssertEqual(run.status, 3, "the client's own status still reaches the PTY")
        XCTAssertTrue(run.errors.contains("Permission overrides are not supported"), run.errors)
        XCTAssertTrue(run.errors.contains(
            "Threading: Codex exited with status 3 right after starting."), run.errors)
        XCTAssertTrue(run.errors.contains("ERROR codex_app_server: rejected thread/resume"), run.errors)
    }

    func testAPrivateFolderOthersCanReadIsRefusedWithItsMode() throws {
        let run = try runSupervisor(client: "sys.exit('nothing may start')", folderMode: 0o755)
        XCTAssertEqual(run.status, 1)
        XCTAssertTrue(run.errors.contains(":755 (owner:mode), not \(getuid()):700."), run.errors)
        XCTAssertFalse(run.errors.contains("nothing may start"))
    }

    func testAnOrdinaryRunAddsNothingToTheScreen() throws {
        let run = try runSupervisor(client: """
        if sys.argv[1] == 'app-server':
            server = socket.socket(socket.AF_UNIX)
            server.bind(sys.argv[-1].removeprefix('unix://'))
            server.listen()
            signal.pause()
        print('conversation')
        """)
        XCTAssertEqual(run.status, 0, run.errors)
        XCTAssertEqual(run.output, "conversation\n")
        XCTAssertFalse(run.errors.contains(CodexTerminalLaunch.messagePrefix), run.errors)
    }

    func testTerminalServerInheritsPermissionsWhenNoOverrideWasChosen() {
        let server = CodexLaunchCommand.appServer(model: nil, permissionMode: nil,
            listen: "unix:///private/socket", suppliesDefaultSandbox: false)
        XCTAssertFalse(server.source.contains("--sandbox"))
        XCTAssertTrue(server.source.contains("unix:///private/socket"))
        let native = CodexLaunchCommand.appServer(model: nil, permissionMode: nil)
        XCTAssertTrue(native.source.contains("workspace-write"))
        XCTAssertTrue(native.source.contains("stdio://"))
    }

    // MARK: - Helpers

    private struct SupervisorRun {
        let status: Int32
        let output: String
        let errors: String
        let log: String
    }

    /// Runs the real supervisor against a fake client whose `--help` advertises both transports
    /// and whose body below that is `behaviour`, in a private folder of `folderMode`.
    private func runSupervisor(client behaviour: String, folderMode: Int = 0o700) throws -> SupervisorRun {
        let root = URL(fileURLWithPath: "/private/tmp/ctl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: folderMode])
        defer { try? FileManager.default.removeItem(at: root) }
        let client = root.appendingPathComponent("codex")
        try """
        #!/usr/bin/python3
        import signal, socket, sys
        if '--help' in sys.argv:
            print('unix://PATH --remote')
            sys.exit(0)
        \(behaviour)
        """.write(to: client, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: client.path)

        let socket = root.appendingPathComponent("server.sock").path
        var server = ShellCommand(word: client.path)
        server.append(word: "app-server")
        server.append(flag: "--listen", value: "unix://\(socket)")
        let command = CodexTerminalLaunch.wrap(ShellCommand(word: client.path), server: server,
                                               socketPath: socket, store: nil)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command.source]
        process.currentDirectoryURL = root
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        let ended = expectation(description: "terminal supervisor exits")
        process.terminationHandler = { _ in ended.fulfill() }
        try process.run()
        wait(for: [ended], timeout: 15)
        let finished = !process.isRunning
        if !finished {
            process.terminate()
            process.waitUntilExit()
        }
        let log = (try? String(contentsOfFile: CodexTerminalLaunch.logPath(forSocket: socket),
                               encoding: .utf8)) ?? ""
        return SupervisorRun(
            status: finished ? process.terminationStatus : -1,
            output: String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
            errors: String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
            log: log
        )
    }
}
