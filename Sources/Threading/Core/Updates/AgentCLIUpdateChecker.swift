import Foundation

// MARK: - Catalog

/// How a provider publishes the current version of its command-line agent.
///
/// Four runtimes publish an official npm package. Cursor's native installer is itself the
/// installer manifest: it pins the build directory and download URL that a fresh install receives.
/// Antigravity's installer reads a per-platform JSON manifest whose `version` names the release.
/// All three are small, public, credential-free reads.
enum AgentCLIReleaseSource: Equatable, Sendable {
    case npm(packageName: String)
    case cursorInstaller
    case antigravityManifest

    var url: URL {
        let string: String
        switch self {
        case .npm(let packageName):
            string = "https://registry.npmjs.org/\(packageName)/latest"
        case .cursorInstaller:
            string = "https://cursor.com/install"
        case .antigravityManifest:
            string = AgentCLIUpdateDefaults.antigravityManifestURL
        }
        guard let url = URL(string: string) else {
            preconditionFailure("Authored agent release URL is invalid: \(string)")
        }
        return url
    }

    func latestVersion(in data: Data) throws -> String {
        switch self {
        // The npm `latest` document and Antigravity's manifest both name the release in a
        // top-level `version` string; neither decoder reads anything else.
        case .npm, .antigravityManifest:
            let response: NPMLatestPackageResponse
            do {
                response = try JSONDecoder().decode(NPMLatestPackageResponse.self, from: data)
            } catch {
                throw AgentCLIUpdateFailure.Reason.invalidSourceResponse
            }
            guard response.version.utf8.count <= AgentCLIUpdateDefaults.maximumVersionBytes,
                  AgentCLIVersion(response.version) != nil else {
                throw AgentCLIUpdateFailure.Reason.invalidSourceResponse
            }
            return response.version

        case .cursorInstaller:
            guard let script = String(data: data, encoding: .utf8),
                  let finalDirectoryLine = script.split(separator: "\n").first(where: {
                      AgentCLIReleaseSource.declaresCursorBuildDirectory(String($0))
                  }),
                  let version = AgentCLIVersion(String(finalDirectoryLine)),
                  version.numericComponents.count == AgentCLIUpdateDefaults.cursorVersionParts
            else {
                throw AgentCLIUpdateFailure.Reason.invalidSourceResponse
            }
            return version.display
        }
    }

    /// Cursor's installer pins the build directory it is about to create, so that assignment is
    /// the published version. The match allows the shell's two ordinary declaration prefixes
    /// because either is a rename away; everything after it stays strict, since a loose read of
    /// this file would offer the user an update to a version that does not exist.
    static func declaresCursorBuildDirectory(_ line: String) -> Bool {
        var candidate = line.trimmingCharacters(in: .whitespaces)
        for declaration in AgentCLIUpdateDefaults.shellDeclarationPrefixes
        where candidate.hasPrefix(declaration) {
            candidate = String(candidate.dropFirst(declaration.count))
                .trimmingCharacters(in: .whitespaces)
            break
        }
        return candidate.hasPrefix(AgentCLIUpdateDefaults.cursorBuildDirectoryAssignment)
    }
}

enum AgentCLIVersionComparison: Equatable, Sendable {
    /// SemVer ordering, including prerelease identifiers.
    case semantic
    /// Cursor's date parts are ordered; its trailing commit hash is identity, not precedence.
    case datedBuild
}

struct AgentCLIUpdateDefinition: Equatable, Sendable {
    let id: String
    let displayName: String
    let executable: String
    let versionArguments: [String]
    let source: AgentCLIReleaseSource
    let comparison: AgentCLIVersionComparison
    let updateArguments: [String]
}

extension AgentKind {
    /// Release metadata for every runtime in the authoritative `AgentKind` inventory.
    ///
    /// The switch is exhaustive on purpose: adding a runtime cannot silently make discovery and
    /// launching support it while leaving update health unaware of it.
    var cliUpdateDefinition: AgentCLIUpdateDefinition {
        switch self {
        case .claude:
            return AgentCLIUpdateDefinition(
                id: rawValue,
                displayName: displayName,
                executable: executableName,
                versionArguments: ["--version"],
                source: .npm(packageName: "@anthropic-ai/claude-code"),
                comparison: .semantic,
                updateArguments: ["update"]
            )
        case .codex:
            return AgentCLIUpdateDefinition(
                id: rawValue,
                displayName: displayName,
                executable: executableName,
                versionArguments: ["--version"],
                source: .npm(packageName: "@openai/codex"),
                comparison: .semantic,
                updateArguments: ["update"]
            )
        case .grok:
            return AgentCLIUpdateDefinition(
                id: rawValue,
                displayName: displayName,
                executable: executableName,
                versionArguments: ["version"],
                source: .npm(packageName: "@xai-official/grok"),
                comparison: .semantic,
                updateArguments: ["update"]
            )
        case .openCode:
            return AgentCLIUpdateDefinition(
                id: rawValue,
                displayName: displayName,
                executable: executableName,
                versionArguments: ["--version"],
                source: .npm(packageName: "opencode-ai"),
                comparison: .semantic,
                updateArguments: ["upgrade"]
            )
        case .cursor:
            return AgentCLIUpdateDefinition(
                id: rawValue,
                displayName: displayName,
                executable: executableName,
                versionArguments: ["--version"],
                source: .cursorInstaller,
                comparison: .datedBuild,
                updateArguments: ["update"]
            )
        case .antigravity:
            return AgentCLIUpdateDefinition(
                id: rawValue,
                displayName: displayName,
                executable: executableName,
                versionArguments: ["--version"],
                source: .antigravityManifest,
                comparison: .semantic,
                updateArguments: ["update"]
            )
        }
    }
}

enum AgentCLIUpdateCatalog {
    static let all = AgentKind.allCases.map(\.cliUpdateDefinition)
}

// MARK: - Values

struct AgentCLIInstalledTool: Equatable, Sendable {
    let id: String
    let displayName: String
    let version: String
    let executablePath: String?

    init(id: String, displayName: String, version: String, executablePath: String? = nil) {
        self.id = id
        self.displayName = displayName
        self.version = version
        self.executablePath = executablePath
    }
}

/// One CLI as resolved through the user's login environment.
///
/// `executablePath` is absolute so execution never asks a different shell to interpret PATH.
/// The PATH itself travels with it because several provider launchers use `/usr/bin/env` in
/// their shebang and therefore still need the interpreter directories their login shell exports.
struct ResolvedAgentCLI: Equatable, Sendable {
    let executablePath: String
    let effectivePATH: String
    let version: String
    var managed = false
}

struct AgentCLIUpdate: Equatable, Sendable {
    let id: String
    let displayName: String
    let executable: String
    let versionArguments: [String]
    let comparison: AgentCLIVersionComparison
    let installedVersion: String
    let latestVersion: String
    let updateArguments: [String]
    /// The exact approved catalog release offered by this check, carried to the installer.
    var managedRelease: ManagedAgentRelease? = nil
}

struct AgentCLIUpdateFailure: Equatable, Sendable {
    enum Stage: String, Equatable, Sendable {
        case installedVersion
        case releaseSource
    }

    enum Reason: Error, Equatable, Sendable {
        case versionCommandTimedOut
        case versionCommandFailed(status: Int32?)
        case versionOutputTooLarge
        case unreadableVersionOutput
        case loginEnvironmentUnavailable
        case executableNotFound
        case managedInstallation
        case transport
        case httpStatus(Int)
        case responseTooLarge
        case invalidSourceResponse

        var logValue: String {
            switch self {
            case .versionCommandTimedOut: return "version-command-timeout"
            case .versionCommandFailed(let status):
                return "version-command-exit-\(status.map(String.init) ?? "spawn")"
            case .versionOutputTooLarge: return "version-output-too-large"
            case .unreadableVersionOutput: return "unreadable-version-output"
            case .loginEnvironmentUnavailable: return "login-environment-unavailable"
            case .executableNotFound: return "executable-not-found"
            case .managedInstallation: return "managed-installation"
            case .transport: return "transport"
            case .httpStatus(let status): return "http-\(status)"
            case .responseTooLarge: return "response-too-large"
            case .invalidSourceResponse: return "invalid-source-response"
            }
        }

        var terminalDescription: String {
            switch self {
            case .versionCommandTimedOut: return "the version command timed out"
            case .versionCommandFailed(let status):
                return status.map { "the version command exited with status \($0)" }
                    ?? "the version command could not be started"
            case .versionOutputTooLarge: return "the version output exceeded the safety limit"
            case .unreadableVersionOutput: return "the installed version could not be read"
            case .loginEnvironmentUnavailable:
                return "the configured login environment could not be read"
            case .executableNotFound: return "the executable is no longer on the login PATH"
            case .managedInstallation: return "use the managed installer in Settings ▸ General ▸ Agent tools"
            case .transport: return "the release source could not be reached"
            case .httpStatus(let status): return "the release source returned HTTP \(status)"
            case .responseTooLarge: return "the release response exceeded the safety limit"
            case .invalidSourceResponse: return "the release source returned invalid or untrusted release metadata"
            }
        }
    }

    let toolID: String
    let stage: Stage
    let reason: Reason
}

struct AgentCLIUpdateReport: Equatable, Sendable {
    let installed: [AgentCLIInstalledTool]
    let updates: [AgentCLIUpdate]
    let failures: [AgentCLIUpdateFailure]
    let checkedSourceCount: Int
    let missingCount: Int
}

// MARK: - Version ordering

/// A bounded version token extracted from human-oriented CLI output.
///
/// The tools currently answer shapes such as `2.1.237 (Claude Code)`, `codex-cli 0.148.0`,
/// and `2026.08.11-e8db854`. Reading the first dotted numeric token keeps the parser independent
/// of provider prose while still refusing a bare build number or an arbitrary line.
struct AgentCLIVersion: Equatable, Comparable, Sendable {
    let display: String
    fileprivate let numericComponents: [Int]
    private let prerelease: [PrereleaseIdentifier]?

    private enum PrereleaseIdentifier: Equatable, Sendable {
        case number(Int)
        case text(String)
    }

    init?(_ output: String) {
        let bytes = Array(output.utf8.prefix(AgentCLIUpdateDefaults.maximumVersionInputBytes))
        var start = 0

        while start < bytes.count {
            guard Self.isDigit(bytes[start]) else {
                start += 1
                continue
            }

            var cursor = start
            var components: [Int] = []
            while cursor < bytes.count {
                let numberStart = cursor
                while cursor < bytes.count, Self.isDigit(bytes[cursor]) { cursor += 1 }
                guard numberStart < cursor,
                      let number = Int(String(decoding: bytes[numberStart..<cursor], as: UTF8.self))
                else { break }
                components.append(number)

                guard cursor < bytes.count, bytes[cursor] == Self.period,
                      cursor + 1 < bytes.count, Self.isDigit(bytes[cursor + 1]) else { break }
                cursor += 1
            }

            guard components.count >= AgentCLIUpdateDefaults.minimumVersionParts else {
                start = max(cursor, start + 1)
                continue
            }

            var end = cursor
            var parsedPrerelease: [PrereleaseIdentifier]?
            if end < bytes.count, bytes[end] == Self.hyphen {
                let suffixStart = end + 1
                var suffixEnd = suffixStart
                while suffixEnd < bytes.count, Self.isVersionSuffix(bytes[suffixEnd]) {
                    suffixEnd += 1
                }
                if suffixStart < suffixEnd {
                    let suffix = String(decoding: bytes[suffixStart..<suffixEnd], as: UTF8.self)
                    parsedPrerelease = suffix.split(separator: ".").map { part in
                        if let number = Int(part) { return .number(number) }
                        return .text(String(part))
                    }
                    end = suffixEnd
                }
            }

            display = String(decoding: bytes[start..<end], as: UTF8.self)
            numericComponents = components
            prerelease = parsedPrerelease
            return
        }
        return nil
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        compareNumeric(lhs.numericComponents, rhs.numericComponents) == .orderedSame
            && lhs.prerelease == rhs.prerelease
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        switch compareNumeric(lhs.numericComponents, rhs.numericComponents) {
        case .orderedAscending: return true
        case .orderedDescending: return false
        case .orderedSame: break
        }

        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil): return false
        case (nil, _?): return false
        case (_?, nil): return true
        case (.some(let left), .some(let right)):
            for index in 0..<min(left.count, right.count) {
                guard left[index] != right[index] else { continue }
                switch (left[index], right[index]) {
                case (.number(let lhs), .number(let rhs)): return lhs < rhs
                case (.number, .text): return true
                case (.text, .number): return false
                case (.text(let lhs), .text(let rhs)): return lhs < rhs
                }
            }
            return left.count < right.count
        }
    }

    func isOlder(than latest: AgentCLIVersion, comparison: AgentCLIVersionComparison) -> Bool {
        switch comparison {
        case .semantic:
            return self < latest
        case .datedBuild:
            return Self.compareNumeric(numericComponents, latest.numericComponents)
                == .orderedAscending
        }
    }

    private static func compareNumeric(_ lhs: [Int], _ rhs: [Int]) -> ComparisonResult {
        for index in 0..<max(lhs.count, rhs.count) {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left < right { return .orderedAscending }
            if left > right { return .orderedDescending }
        }
        return .orderedSame
    }

    private static func isDigit(_ byte: UInt8) -> Bool { byte >= zero && byte <= nine }
    private static func isVersionSuffix(_ byte: UInt8) -> Bool {
        isDigit(byte)
            || (byte >= uppercaseA && byte <= uppercaseZ)
            || (byte >= lowercaseA && byte <= lowercaseZ)
            || byte == period
            || byte == hyphen
    }

    private static let zero = Character("0").asciiValue!
    private static let nine = Character("9").asciiValue!
    private static let uppercaseA = Character("A").asciiValue!
    private static let uppercaseZ = Character("Z").asciiValue!
    private static let lowercaseA = Character("a").asciiValue!
    private static let lowercaseZ = Character("z").asciiValue!
    private static let period = Character(".").asciiValue!
    private static let hyphen = Character("-").asciiValue!
}

// MARK: - Installed version

/// The one authority for resolving and reading an installed provider CLI.
///
/// The user's login shell is consulted once for its exported PATH. Everything after that is an
/// absolute executable launch with that PATH in the environment, so checking and updating cannot
/// disagree because one happened to use Bash while the other happened to use `/bin/sh`.
final class AgentCLILocalResolver: @unchecked Sendable {
    private enum PATHState {
        case unresolved
        case resolved(String?)
    }

    private let shell: String
    private let lock = NSLock()
    private var pathState = PATHState.unresolved

    init(shell: String) {
        self.shell = shell
    }

    func resolve(
        _ definition: AgentCLIUpdateDefinition
    ) -> Result<ResolvedAgentCLI?, AgentCLIUpdateFailure.Reason> {
        resolve(
            executable: definition.executable,
            versionArguments: definition.versionArguments
        )
    }

    func resolve(
        _ update: AgentCLIUpdate
    ) -> Result<ResolvedAgentCLI?, AgentCLIUpdateFailure.Reason> {
        resolve(executable: update.executable, versionArguments: update.versionArguments)
    }

    private func resolve(
        executable: String,
        versionArguments: [String]
    ) -> Result<ResolvedAgentCLI?, AgentCLIUpdateFailure.Reason> {
        let kind = AgentKind.allCases.first { $0.executableName == executable }
        let store = AgentLocalLaunch.store
        let effectivePATH: String
        let executablePath: String
        let managed: Bool
        if let store, let kind {
            effectivePATH = loginPATH() ?? ManagedAgentCatalog.systemPATH
            let selected = store.selection(for: kind)
            executablePath = selected.executable
            managed = selected.managed
            guard FileManager.default.isExecutableFile(atPath: executablePath) else { return .success(nil) }
        } else {
            guard let path = loginPATH() else { return .failure(.loginEnvironmentUnavailable) }
            guard let found = AgentCLIProbe.locate(executable, on: path) else { return .success(nil) }
            effectivePATH = path
            executablePath = found
            managed = false
        }
        var environment = AgentEnvironment.launchEnvironment()
        environment[EnvironmentKeys.path] = effectivePATH
        var arguments = versionArguments
        if managed, let kind {
            environment.merge(ManagedAgentRuntimeStore.managedEnvironment(for: kind)) { _, value in value }
            arguments = ManagedAgentRuntimeStore.managedArguments(for: kind) + arguments
        }

        let result: BoundedChildResult
        do {
            result = try BoundedChildProcess.run(
                executable: executablePath,
                arguments: arguments,
                environment: environment,
                timeout: AgentCLIUpdateDefaults.versionCommandTimeout,
                maximumOutputBytes: AgentCLIUpdateDefaults.maximumVersionOutputBytes,
                output: .standardOutput
            )
        } catch {
            return .failure(.versionCommandFailed(status: nil))
        }

        switch result.termination {
        case .timedOut:
            return .failure(.versionCommandTimedOut)
        case .exited(let status) where status != 0:
            return .failure(.versionCommandFailed(status: status))
        case .exited:
            break
        }
        guard !result.outputWasTruncated else { return .failure(.versionOutputTooLarge) }
        guard let version = AgentCLIVersion(
            String(decoding: result.output, as: UTF8.self)
        ) else { return .failure(.unreadableVersionOutput) }

        return .success(ResolvedAgentCLI(
            executablePath: executablePath,
            effectivePATH: effectivePATH,
            version: version.display,
            managed: managed
        ))
    }

    /// The first caller performs the bounded shell probe while holding the lock; the remaining
    /// fixed-catalog workers wait and reuse that exact answer. This is never called on the main
    /// actor, and avoids starting one profile-sourcing shell per provider.
    private func loginPATH() -> String? {
        lock.lock()
        defer { lock.unlock() }

        switch pathState {
        case .resolved(let path):
            return path
        case .unresolved:
            let path: String?
            if let store = AgentLocalLaunch.store {
                store.refresh(shell: shell)
                path = store.effectivePATH
            } else {
                path = AgentCLIProbe.loginShellPATH(shell: shell)
            }
            pathState = .resolved(path)
            return path
        }
    }
}

// MARK: - Checker

struct AgentCLIUpdateHTTPResponse: Sendable {
    let data: Data
    let statusCode: Int
}

struct AgentCLIUpdateChecker: Sendable {
    typealias LocalReader = @Sendable (
        AgentCLIUpdateDefinition
    ) -> Result<ResolvedAgentCLI?, AgentCLIUpdateFailure.Reason>
    typealias Transport = @Sendable (URLRequest) async throws -> AgentCLIUpdateHTTPResponse

    /// Constructs the live reader with the login shell already resolved on the main actor.
    /// Background probes must not reach back through `ProfileStorage` to ask for it later.
    static func live(
        shell: String,
        transport: @escaping Transport = { request in try await liveTransport(request) }
    ) -> AgentCLIUpdateChecker {
        return AgentCLIUpdateChecker(
            definitions: AgentCLIUpdateCatalog.all,
            localReaderFactory: {
                let resolver = AgentCLILocalResolver(shell: shell)
                return { definition in resolver.resolve(definition) }
            },
            transport: transport
        )
    }

    private let definitions: [AgentCLIUpdateDefinition]
    private let localReaderFactory: @Sendable () -> LocalReader
    private let transport: Transport
    private let managedReleases: ManagedAgentReleaseResolver

    init(
        definitions: [AgentCLIUpdateDefinition],
        localReader: @escaping LocalReader,
        transport: @escaping Transport,
        managedReleases: ManagedAgentReleaseResolver? = nil
    ) {
        self.init(definitions: definitions, localReaderFactory: { localReader }, transport: transport,
                  managedReleases: managedReleases)
    }

    private init(
        definitions: [AgentCLIUpdateDefinition],
        localReaderFactory: @escaping @Sendable () -> LocalReader,
        transport: @escaping Transport,
        managedReleases: ManagedAgentReleaseResolver? = nil
    ) {
        // Truncating here would defeat `cliUpdateDefinition`'s exhaustive switch: the compiler
        // would force a sixth runtime's definition to be authored and this initializer would
        // then drop it with no diagnostic. The bound is the runtime inventory itself, so the
        // real catalog can never reach it.
        precondition(
            definitions.count <= AgentCLIUpdateDefaults.maximumTools,
            "An update check cannot exceed the runtime inventory"
        )
        self.definitions = definitions
        self.localReaderFactory = localReaderFactory
        self.transport = transport
        self.managedReleases = managedReleases ?? ManagedAgentReleaseResolver(transport: transport)
    }

    func check() async -> AgentCLIUpdateReport {
        // Capture PATH once per sweep, not once for the lifetime of a cached Settings page or
        // the daily coordinator. Installing a tool can change the user's login environment.
        let localReader = localReaderFactory()
        return await withTaskGroup(of: IndexedOutcome.self) { group in
            for (index, definition) in definitions.enumerated() {
                group.addTask {
                    let outcome = await check(definition, localReader: localReader)
                    return IndexedOutcome(index: index, outcome: outcome)
                }
            }

            var outcomes: [IndexedOutcome] = []
            outcomes.reserveCapacity(definitions.count)
            for await outcome in group { outcomes.append(outcome) }
            outcomes.sort { $0.index < $1.index }

            var installed: [AgentCLIInstalledTool] = []
            var updates: [AgentCLIUpdate] = []
            var failures: [AgentCLIUpdateFailure] = []
            var checkedSourceCount = 0
            var missingCount = 0

            for indexed in outcomes {
                switch indexed.outcome {
                case .missing:
                    missingCount += 1
                case .failed(let installedTool, let failure):
                    if let installedTool { installed.append(installedTool) }
                    failures.append(failure)
                case .checked(let installedTool, let update):
                    checkedSourceCount += 1
                    installed.append(installedTool)
                    if let update { updates.append(update) }
                }
            }

            return AgentCLIUpdateReport(
                installed: installed,
                updates: updates,
                failures: failures,
                checkedSourceCount: checkedSourceCount,
                missingCount: missingCount
            )
        }
    }

    private func check(_ definition: AgentCLIUpdateDefinition, localReader: @escaping LocalReader) async -> Outcome {
        let localResult = await readLocalVersion(definition, reader: localReader)
        let resolvedCLI: ResolvedAgentCLI
        switch localResult {
        case .success(nil):
            return .missing
        case .success(.some(let resolved)):
            resolvedCLI = resolved
        case .failure(let reason):
            return .failed(
                installed: nil,
                failure: AgentCLIUpdateFailure(
                    toolID: definition.id,
                    stage: .installedVersion,
                    reason: reason
                )
            )
        }

        guard let installedVersion = AgentCLIVersion(resolvedCLI.version) else {
            return .failed(
                installed: nil,
                failure: AgentCLIUpdateFailure(
                    toolID: definition.id,
                    stage: .installedVersion,
                    reason: .unreadableVersionOutput
                )
            )
        }
        let installed = AgentCLIInstalledTool(
            id: definition.id,
            displayName: definition.displayName,
            version: installedVersion.display,
            executablePath: resolvedCLI.executablePath
        )

        let latestVersionText: String
        var managedRelease: ManagedAgentRelease?
        do {
            if resolvedCLI.managed, let kind = AgentKind(rawValue: definition.id) {
                let release = try await managedReleases.latest(for: kind)
                managedRelease = release
                latestVersionText = release.version
            } else {
                var request = URLRequest(
                    url: definition.source.url,
                    cachePolicy: .reloadIgnoringLocalCacheData,
                    timeoutInterval: AgentCLIUpdateDefaults.requestTimeout
                )
                request.httpMethod = "GET"
                request.setValue(AgentCLIUpdateDefaults.userAgent, forHTTPHeaderField: "User-Agent")
                let response = try await transport(request)
                guard (200...299).contains(response.statusCode) else {
                    throw AgentCLIUpdateFailure.Reason.httpStatus(response.statusCode)
                }
                guard response.data.count <= AgentCLIUpdateDefaults.maximumResponseBytes else {
                    throw AgentCLIUpdateFailure.Reason.responseTooLarge
                }
                latestVersionText = try definition.source.latestVersion(in: response.data)
            }
        } catch let reason as AgentCLIUpdateFailure.Reason {
            return .failed(
                installed: installed,
                failure: AgentCLIUpdateFailure(
                    toolID: definition.id,
                    stage: .releaseSource,
                    reason: reason
                )
            )
        } catch {
            ThreadingLogger.updates.error(
                "Agent CLI release-source transport failed tool=\(definition.id, privacy: .public) host=\(definition.source.url.host ?? "unknown", privacy: .public): \(error.localizedDescription, privacy: .private(mask: .hash))"
            )
            return .failed(
                installed: installed,
                failure: AgentCLIUpdateFailure(
                    toolID: definition.id,
                    stage: .releaseSource,
                    reason: .transport
                )
            )
        }

        guard let latestVersion = AgentCLIVersion(latestVersionText) else {
            return .failed(
                installed: installed,
                failure: AgentCLIUpdateFailure(
                    toolID: definition.id,
                    stage: .releaseSource,
                    reason: .invalidSourceResponse
                )
            )
        }
        let update: AgentCLIUpdate? = installedVersion.isOlder(
            than: latestVersion,
            comparison: definition.comparison
        ) ? AgentCLIUpdate(
            id: definition.id,
            displayName: definition.displayName,
            executable: definition.executable,
            versionArguments: definition.versionArguments,
            comparison: definition.comparison,
            installedVersion: installedVersion.display,
            latestVersion: latestVersion.display,
            updateArguments: definition.updateArguments,
            managedRelease: managedRelease
        ) : nil

        return .checked(installed: installed, update: update)
    }

    private func readLocalVersion(
        _ definition: AgentCLIUpdateDefinition,
        reader: @escaping LocalReader
    ) async -> Result<ResolvedAgentCLI?, AgentCLIUpdateFailure.Reason> {
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: reader(definition))
            }
        }
    }

    static func liveTransport(
        _ request: URLRequest
    ) async throws -> AgentCLIUpdateHTTPResponse {
        let maximumResponseBytes = request.url == ManagedAgentReleaseResolver.catalogURL
            ? ManagedAgentReleaseResolver.maximumMetadataBytes : AgentCLIUpdateDefaults.maximumResponseBytes
        let (bytes, response) = try await AgentCLIUpdateHTTP.session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url?.scheme == "https" else {
            throw AgentCLIUpdateFailure.Reason.transport
        }

        // A status failure needs no body. Dropping the byte sequence cancels the transfer rather
        // than accepting an error page whose size and format are irrelevant to the result.
        guard (200...299).contains(http.statusCode) else {
            return AgentCLIUpdateHTTPResponse(data: Data(), statusCode: http.statusCode)
        }

        let expectedLength = http.expectedContentLength
        guard expectedLength == NSURLSessionTransferSizeUnknown
                || expectedLength <= Int64(maximumResponseBytes) else {
            throw AgentCLIUpdateFailure.Reason.responseTooLarge
        }

        // The byte sequence rather than `data(for:)` because the cap has to bound the transfer,
        // not just the result: a server that declares no length would otherwise be downloaded in
        // full and only then rejected. Accumulating into a `[UInt8]` keeps that early abort
        // without paying a `Data` append per byte.
        var buffer: [UInt8] = []
        buffer.reserveCapacity(
            expectedLength > 0
                ? min(Int(expectedLength), maximumResponseBytes)
                : AgentCLIUpdateDefaults.initialResponseCapacity
        )
        for try await byte in bytes {
            guard buffer.count < maximumResponseBytes else {
                throw AgentCLIUpdateFailure.Reason.responseTooLarge
            }
            buffer.append(byte)
        }
        return AgentCLIUpdateHTTPResponse(data: Data(buffer), statusCode: http.statusCode)
    }

    private struct IndexedOutcome: Sendable {
        let index: Int
        let outcome: Outcome
    }

    private enum Outcome: Sendable {
        case missing
        case failed(installed: AgentCLIInstalledTool?, failure: AgentCLIUpdateFailure)
        case checked(installed: AgentCLIInstalledTool, update: AgentCLIUpdate?)
    }
}

private struct NPMLatestPackageResponse: Decodable {
    let version: String
}

private enum AgentCLIUpdateHTTP {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = AgentCLIUpdateDefaults.requestTimeout
        configuration.timeoutIntervalForResource = AgentCLIUpdateDefaults.requestTimeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()
}

private enum AgentCLIUpdateDefaults {
    /// Derived, never a literal: the check covers the runtime inventory exactly.
    static let maximumTools = AgentKind.allCases.count
    static let minimumVersionParts = 2
    static let cursorVersionParts = 3
    static let maximumVersionBytes = 128
    static let maximumVersionInputBytes = 16 * 1_024
    /// Provider version commands are small, but a broken CLI must not be able to grow an
    /// in-memory response without limit.
    static let maximumVersionOutputBytes = 64 * 1_024
    static let maximumResponseBytes = 256 * 1_024
    static let initialResponseCapacity = 16 * 1_024
    /// Version reads are direct absolute-path launches. Login-environment discovery has its own
    /// shorter bound in `AgentCLIProbe`.
    static let versionCommandTimeout: TimeInterval = 10
    static let requestTimeout: TimeInterval = 10
    static let userAgent = "Threading-Agent-CLI-Update-Check"
    static let cursorBuildDirectoryAssignment = "FINAL_DIR="
    static let shellDeclarationPrefixes = ["export ", "readonly "]
    /// The manifest `https://antigravity.google/cli/install.sh` reads for Apple Silicon Macs.
    static let antigravityManifestURL =
        "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/darwin_arm64.json"
}
