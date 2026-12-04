import Foundation
import XCTest
@testable import Threading

final class Pymobiledevice3InstallationTests: XCTestCase {
    func testInstallBuildsValidatesAndAtomicallyActivatesVersionedEnvironment() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let runner = InstallerRunner(version: "11.19.4\n")
        let installation = fixture.installation(runner: runner, identifier: "new")

        let installed = try installation.installLatest()

        XCTAssertEqual(installed.version, "11.19.4")
        XCTAssertEqual(installed.executable, Pymobiledevice3ManagedTool.executable(in: fixture.root))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: installed.executable.path))
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(
                atPath: Pymobiledevice3ManagedTool.currentLink(in: fixture.root).path
            ),
            fixture.candidate("new").path
        )

        let commands = runner.recordedCommands()
        XCTAssertEqual(commands.map(\.step), [
            .createEnvironment,
            .installPackage,
            .validateVersion,
        ])
        XCTAssertEqual(commands.map(\.output), [
            .merged,
            .merged,
            .standardOutput,
        ])
        XCTAssertEqual(commands[0].arguments, ["-m", "venv", fixture.candidate("new").path])
        XCTAssertTrue(commands[1].arguments.contains("--isolated"))
        XCTAssertTrue(commands[1].arguments.contains("--upgrade"))
        XCTAssertEqual(commands[1].arguments.last, "pymobiledevice3")
        XCTAssertNil(commands[0].environment["PYTHONHOME"])
        XCTAssertNil(commands[0].environment["PYTHONPATH"])
    }

    func testVersionValidationIgnoresPythonWarningsOnStandardError() throws {
        let command = Pymobiledevice3InstallCommand(
            step: .validateVersion,
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: [
                "-c",
                "printf 'LibreSSL warning\\n' >&2; printf '11.19.4\\n'",
            ],
            environment: ProcessInfo.processInfo.environment,
            timeout: 2,
            maximumOutputBytes: 4096,
            output: .standardOutput
        )

        let result = try BoundedPymobiledevice3InstallCommandRunner().run(command)

        XCTAssertEqual(result.termination, .exited(0))
        XCTAssertEqual(String(decoding: result.output, as: UTF8.self), "11.19.4\n")
    }

    func testFailedUpdateKeepsPreviouslyActiveVersion() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let old = fixture.candidate("old")
        try fixture.makeInstalledEnvironment(at: old)
        try FileManager.default.createSymbolicLink(
            atPath: Pymobiledevice3ManagedTool.currentLink(in: fixture.root).path,
            withDestinationPath: old.path
        )
        let runner = InstallerRunner(version: "11.19.4\n", failingStep: .installPackage)
        let installation = fixture.installation(runner: runner, identifier: "new")

        XCTAssertThrowsError(try installation.installLatest()) { error in
            XCTAssertEqual(
                error as? Pymobiledevice3InstallError,
                .commandFailed(.installPackage)
            )
        }

        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(
                atPath: Pymobiledevice3ManagedTool.currentLink(in: fixture.root).path
            ),
            old.path
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.candidate("new").path))
    }

    func testUnsupportedDownloadedVersionIsNeverActivated() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let installation = fixture.installation(
            runner: InstallerRunner(version: "3.0.1\n"),
            identifier: "old-version"
        )

        XCTAssertThrowsError(try installation.installLatest()) { error in
            XCTAssertEqual(error as? Pymobiledevice3InstallError, .unsupportedVersion)
        }

        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: Pymobiledevice3ManagedTool.currentLink(in: fixture.root).path
            )
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.candidate("old-version").path))
    }

    func testLaunchCleanupDeletesOnlyInactiveVersions() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let active = fixture.candidate("active")
        let stale = fixture.candidate("stale")
        try fixture.makeInstalledEnvironment(at: active)
        try fixture.makeInstalledEnvironment(at: stale)
        try FileManager.default.createSymbolicLink(
            atPath: Pymobiledevice3ManagedTool.currentLink(in: fixture.root).path,
            withDestinationPath: active.path
        )

        fixture.installation(
            runner: InstallerRunner(version: "11.19.4\n"),
            identifier: "unused"
        ).cleanupStaleVersions()

        XCTAssertTrue(FileManager.default.fileExists(atPath: active.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
    }

    func testAPythonMovedByAnXcodeUpdateIsRepointedWithoutDownloading() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let active = fixture.candidate("active")
        try fixture.makeMovedEnvironment(at: active, version: "3.9.6")
        try fixture.activate(active)
        let newer = fixture.root.appendingPathComponent("newer-xcode/python3")
        let same = fixture.root.appendingPathComponent("other-xcode/python3")
        try fixture.makeExecutable(at: newer)
        try fixture.makeExecutable(at: same)
        let runner = InstallerRunner(
            version: "11.19.4\n",
            interpreterVersions: [newer.path: "3.13\n", same.path: "3.9\n"]
        )
        let installation = fixture.installation(
            runner: runner,
            identifier: "unused",
            relinkInterpreters: [newer, same]
        )

        XCTAssertEqual(installation.repairMovedInterpreter(), .repaired)

        let commands = runner.recordedCommands()
        XCTAssertEqual(commands.map(\.step), [
            .readInterpreterVersion,
            .readInterpreterVersion,
            .relinkEnvironment,
            .validateVersion,
        ], "Re-pointing downloads nothing and installs nothing")
        XCTAssertEqual(commands[2].executable, same, "Only a Python of the environment's version")
        XCTAssertEqual(
            commands[2].arguments,
            ["-m", "venv", "--upgrade", "--without-pip", active.path]
        )
        XCTAssertNil(commands[2].environment["PYTHONHOME"])
        XCTAssertEqual(
            runner.linksSeenAtRelink(),
            [],
            "venv keeps an existing link, so the ones leading nowhere go first"
        )
        let bin = active.appendingPathComponent("bin")
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(
                atPath: bin.appendingPathComponent("python3").path
            ),
            same.path
        )
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: bin.appendingPathComponent("python-remotezip2").path
            ),
            "A console script whose name starts with python is not an interpreter"
        )
    }

    func testAHealthyEnvironmentIsLeftAlone() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let active = fixture.candidate("active")
        try fixture.makeInstalledEnvironment(at: active)
        try fixture.makeExecutable(at: active.appendingPathComponent("bin/python"))
        try fixture.activate(active)
        let runner = InstallerRunner(version: "11.19.4\n")

        let repair = fixture.installation(
            runner: runner,
            identifier: "unused",
            relinkInterpreters: [fixture.python]
        ).repairMovedInterpreter()

        XCTAssertEqual(repair, .notNeeded)
        XCTAssertTrue(runner.recordedCommands().isEmpty, "A healthy check runs no Python")
    }

    func testWithoutAPythonOfItsVersionTheEnvironmentAsksForAReinstall() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let active = fixture.candidate("active")
        try fixture.makeMovedEnvironment(at: active, version: "3.9.6")
        try fixture.activate(active)
        let runner = InstallerRunner(
            version: "11.19.4\n",
            interpreterVersions: [fixture.python.path: "3.13\n"]
        )
        let installation = fixture.installation(
            runner: runner,
            identifier: "unused",
            relinkInterpreters: [fixture.python]
        )

        XCTAssertEqual(installation.repairMovedInterpreter(), .needsReinstall)
        XCTAssertEqual(installation.status(), .damaged)
        XCTAssertFalse(runner.recordedCommands().map(\.step).contains(.relinkEnvironment))
        XCTAssertNotNil(
            try? FileManager.default.destinationOfSymbolicLink(
                atPath: active.appendingPathComponent("bin/python3").path
            ),
            "Nothing is changed when nothing can be re-pointed"
        )
    }

    func testStatusReadsARepairedEnvironmentAsInstalled() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let active = fixture.candidate("active")
        try fixture.makeMovedEnvironment(at: active, version: "3.9.6")
        try fixture.activate(active)
        let runner = InstallerRunner(
            version: "11.19.4\n",
            interpreterVersions: [fixture.python.path: "3.9\n"]
        )

        let status = fixture.installation(
            runner: runner,
            identifier: "unused",
            relinkInterpreters: [fixture.python]
        ).status()

        XCTAssertEqual(
            status,
            .installed(
                version: "11.19.4",
                executable: Pymobiledevice3ManagedTool.executable(in: fixture.root)
            )
        )
    }

    func testPhysicalDeviceResolverPrefersManagedToolAfterExplicitOverride() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let managed = fixture.root.appendingPathComponent("managed-pymobiledevice3")
        try fixture.makeExecutable(at: managed)

        XCTAssertEqual(
            PhysicalDeviceToolLocator.pymobiledevice3(
                environment: [:],
                managedExecutable: managed
            ),
            managed
        )
    }

    func testRuntimeEnvironmentUsesThreadingOwnedCacheWithoutReplacingHome() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let runtime = fixture.root.appendingPathComponent("runtime", isDirectory: true)

        let environment = try Pymobiledevice3RuntimeEnvironment.prepare(
            inherited: [
                "HOME": "/keep-user-home",
                "PYTHONPATH": "/ignore-user-python-path",
                "PYTHONNOUSERSITE": "0",
            ],
            root: runtime
        )

        let customization = runtime.appendingPathComponent("python", isDirectory: true)
        let cache = runtime.appendingPathComponent("data", isDirectory: true)
        let helper = customization.appendingPathComponent("sitecustomize.py")
        XCTAssertEqual(environment["HOME"], "/keep-user-home")
        XCTAssertEqual(environment["THREADING_PYMOBILEDEVICE3_CACHE"], cache.path)
        XCTAssertEqual(environment["PYTHONPATH"], customization.path)
        XCTAssertEqual(environment["PYTHONNOUSERSITE"], "1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.path))

        let helperSource = try String(contentsOf: helper, encoding: .utf8)
        XCTAssertTrue(helperSource.contains("pymobiledevice3.common._HOMEFOLDER"))
        XCTAssertEqual(try posixPermissions(at: runtime), 0o700)
        XCTAssertEqual(try posixPermissions(at: customization), 0o700)
        XCTAssertEqual(try posixPermissions(at: cache), 0o700)
        XCTAssertEqual(try posixPermissions(at: helper), 0o600)
    }
}

private extension Pymobiledevice3InstallationTests {
    func posixPermissions(at url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue
    }

    struct Fixture {
        let root: URL
        let python: URL

        init() throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
                "Pymobiledevice3InstallationTests-\(UUID().uuidString)",
                isDirectory: true
            )
            root = directory
            python = directory.appendingPathComponent("python3")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try makeExecutable(at: python)
        }

        func installation(
            runner: InstallerRunner,
            identifier: String,
            relinkInterpreters: [URL] = []
        ) -> Pymobiledevice3Installation {
            let pythonExecutable = python
            return Pymobiledevice3Installation(
                root: root,
                pythonExecutable: { pythonExecutable },
                relinkInterpreters: { relinkInterpreters },
                runner: runner,
                environment: ["PYTHONHOME": "/wrong", "PYTHONPATH": "/also-wrong"],
                makeIdentifier: { identifier }
            )
        }

        func candidate(_ identifier: String) -> URL {
            Pymobiledevice3ManagedTool.versionsDirectory(in: root)
                .appendingPathComponent("install-\(identifier)", isDirectory: true)
        }

        func makeInstalledEnvironment(at directory: URL) throws {
            try makeExecutable(
                at: directory.appendingPathComponent(
                    Pymobiledevice3ManagedTool.executableRelativePath
                )
            )
        }

        func makeExecutable(at url: URL) throws {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("#!/bin/sh\n".utf8).write(to: url)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: url.path
            )
        }

        func activate(_ environment: URL) throws {
            try FileManager.default.createSymbolicLink(
                atPath: Pymobiledevice3ManagedTool.currentLink(in: root).path,
                withDestinationPath: environment.path
            )
        }

        /// What an Xcode rename leaves: the launcher and packages in place, and the interpreter
        /// links leading to a Python that is no longer there.
        func makeMovedEnvironment(at directory: URL, version: String) throws {
            try makeInstalledEnvironment(at: directory)
            let bin = directory.appendingPathComponent("bin")
            try makeExecutable(at: bin.appendingPathComponent("python-remotezip2"))
            try FileManager.default.createSymbolicLink(
                atPath: bin.appendingPathComponent("python3").path,
                withDestinationPath: root.appendingPathComponent("Xcode-26.5.0.app/python3").path
            )
            for name in ["python", "python3.9"] {
                try FileManager.default.createSymbolicLink(
                    atPath: bin.appendingPathComponent(name).path,
                    withDestinationPath: "python3"
                )
            }
            let configuration = [
                "home = /Applications/Xcode-26.5.0.app/Contents/Developer/usr/bin",
                "include-system-site-packages = false",
                "version = \(version)",
            ].joined(separator: "\n") + "\n"
            try Data(configuration.utf8)
                .write(to: directory.appendingPathComponent("pyvenv.cfg"))
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    final class InstallerRunner: Pymobiledevice3InstallCommandRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var commands: [Pymobiledevice3InstallCommand] = []
        private let version: String
        private let failingStep: Pymobiledevice3InstallStep?
        private let interpreterVersions: [String: String]
        private var relinkLinks: [String]?

        init(
            version: String,
            failingStep: Pymobiledevice3InstallStep? = nil,
            interpreterVersions: [String: String] = [:]
        ) {
            self.version = version
            self.failingStep = failingStep
            self.interpreterVersions = interpreterVersions
        }

        /// The interpreter links left in `bin` when the relink began.
        func linksSeenAtRelink() -> [String]? {
            lock.lock()
            defer { lock.unlock() }
            return relinkLinks
        }

        func run(_ command: Pymobiledevice3InstallCommand) throws -> BoundedChildResult {
            lock.lock()
            commands.append(command)
            lock.unlock()

            if command.step == failingStep {
                return BoundedChildResult(
                    output: Data("failed".utf8),
                    outputWasTruncated: false,
                    termination: .exited(1)
                )
            }

            switch command.step {
            case .createEnvironment:
                let candidate = URL(fileURLWithPath: try XCTUnwrap(command.arguments.last))
                try makeExecutable(at: candidate.appendingPathComponent("bin/python"))
            case .installPackage:
                let bin = command.executable.deletingLastPathComponent()
                try makeExecutable(at: bin.appendingPathComponent("pymobiledevice3"))
            case .validateVersion:
                // A launcher execs its environment's `bin/python`; one leading nowhere fails.
                let python = command.executable.deletingLastPathComponent()
                    .appendingPathComponent("python")
                if (try? FileManager.default.destinationOfSymbolicLink(atPath: python.path)) != nil,
                   !FileManager.default.isExecutableFile(atPath: python.path) {
                    return BoundedChildResult(
                        output: Data(),
                        outputWasTruncated: false,
                        termination: .exited(127)
                    )
                }
                return BoundedChildResult(
                    output: Data(version.utf8),
                    outputWasTruncated: false,
                    termination: .exited(0)
                )
            case .readInterpreterVersion:
                guard let answer = interpreterVersions[command.executable.path] else {
                    return BoundedChildResult(
                        output: Data(),
                        outputWasTruncated: false,
                        termination: .exited(1)
                    )
                }
                return BoundedChildResult(
                    output: Data(answer.utf8),
                    outputWasTruncated: false,
                    termination: .exited(0)
                )
            case .relinkEnvironment:
                // Stands in for `venv --upgrade`, which keeps any link already there.
                let environment = URL(fileURLWithPath: try XCTUnwrap(command.arguments.last))
                let bin = environment.appendingPathComponent("bin")
                let interpreterNames = ["python", "python3", "python3.9"]
                let present = try FileManager.default.contentsOfDirectory(atPath: bin.path)
                    .filter(interpreterNames.contains)
                    .sorted()
                lock.lock()
                relinkLinks = present
                lock.unlock()
                for name in interpreterNames where !present.contains(name) {
                    try FileManager.default.createSymbolicLink(
                        atPath: bin.appendingPathComponent(name).path,
                        withDestinationPath: name == "python3" ? command.executable.path : "python3"
                    )
                }
            }

            return BoundedChildResult(
                output: Data(),
                outputWasTruncated: false,
                termination: .exited(0)
            )
        }

        func recordedCommands() -> [Pymobiledevice3InstallCommand] {
            lock.lock()
            defer { lock.unlock() }
            return commands
        }

        private func makeExecutable(at url: URL) throws {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("#!/bin/sh\n".utf8).write(to: url)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: url.path
            )
        }
    }
}
