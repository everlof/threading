import Foundation

/// Posted whenever `Pymobiledevice3Tooling.state` changes, so every view of it can redraw.
struct Pymobiledevice3ToolingDidChange: AppEvent {
    static let name = Notification.Name("Pymobiledevice3ToolingDidChange")
}

enum Pymobiledevice3ToolingState: Equatable, Sendable {
    case checking
    case absent
    /// Installed but not working, and re-pointing it at another Python did not help.
    case damaged
    case installed(version: String, executable: URL)
    case installing(previous: Pymobiledevice3InstalledTool?)
    case failed(message: String, previous: Pymobiledevice3InstalledTool?)

    var installedTool: Pymobiledevice3InstalledTool? {
        switch self {
        case .installed(let version, let executable):
            return Pymobiledevice3InstalledTool(version: version, executable: executable)
        case .installing(let previous), .failed(_, let previous):
            return previous
        case .checking, .absent, .damaged:
            return nil
        }
    }

    var isWorking: Bool {
        switch self {
        case .checking, .installing:
            return true
        case .absent, .damaged, .installed, .failed:
            return false
        }
    }
}

private enum Pymobiledevice3InstallOutcome: Sendable {
    case installed(Pymobiledevice3InstalledTool)
    case failed(String)
}

/// The app's one view of the managed iPhone tool, shared by Settings and every device pane.
///
/// Either can start an installation. There is only ever one at a time, and each view shows its
/// progress. Process and filesystem work stay behind the injected closures, so a view only
/// observes a small value state. Hosted tests never inspect or write the developer's real support
/// directory; rendered states are supplied explicitly.
@MainActor
final class Pymobiledevice3Tooling {
    static let shared = Pymobiledevice3Tooling()

    private(set) var state: Pymobiledevice3ToolingState {
        didSet {
            guard state != oldValue else { return }
            notificationCenter.post(Pymobiledevice3ToolingDidChange())
        }
    }

    /// Where `Pymobiledevice3ToolingDidChange` and `Pymobiledevice3ToolDidInstall` are posted.
    let notificationCenter: NotificationCenter

    private let automaticallyRefreshes: Bool
    private let readStatus: @Sendable () -> Pymobiledevice3ManagedStatus
    private let install: @Sendable () throws -> Pymobiledevice3InstalledTool
    private var task: Task<Void, Never>?

    init(
        installation: Pymobiledevice3Installation = Pymobiledevice3Installation(),
        initialState: Pymobiledevice3ToolingState = .checking,
        automaticallyRefreshes: Bool = !StateManager.isHostedTest,
        notificationCenter: NotificationCenter = .default
    ) {
        self.state = initialState
        self.automaticallyRefreshes = automaticallyRefreshes
        self.notificationCenter = notificationCenter
        self.readStatus = { installation.status() }
        self.install = { try installation.installLatest() }
    }

    init(
        initialState: Pymobiledevice3ToolingState,
        readStatus: @escaping @Sendable () -> Pymobiledevice3ManagedStatus,
        install: @escaping @Sendable () throws -> Pymobiledevice3InstalledTool,
        notificationCenter: NotificationCenter = .default
    ) {
        state = initialState
        automaticallyRefreshes = false
        self.readStatus = readStatus
        self.install = install
        self.notificationCenter = notificationCenter
    }

    func start() {
        guard automaticallyRefreshes else { return }
        refresh()
    }

    /// Reads the installation again, unless an installation is running.
    func refresh() {
        guard task == nil else { return }
        state = .checking
        task = Task.detached(priority: .utility) { [readStatus] in
            let status = readStatus()
            await MainActor.run { [weak self] in
                guard let self else { return }
                task = nil
                switch status {
                case .absent:
                    state = .absent
                case .installed(let version, let executable):
                    state = .installed(version: version, executable: executable)
                case .damaged:
                    state = .damaged
                }
            }
        }
    }

    /// Downloads and activates the latest release. A press while one is running joins it.
    func installLatest() {
        guard task == nil else { return }
        let previous = state.installedTool
        state = .installing(previous: previous)

        task = Task.detached(priority: .userInitiated) { [install] in
            let outcome: Pymobiledevice3InstallOutcome
            do {
                outcome = .installed(try install())
            } catch {
                outcome = .failed(error.localizedDescription)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.task = nil
                switch outcome {
                case .installed(let tool):
                    self.state = .installed(version: tool.version, executable: tool.executable)
                    self.notificationCenter.post(Pymobiledevice3ToolDidInstall())
                case .failed(let message):
                    self.state = .failed(message: message, previous: previous)
                }
            }
        }
    }
}
