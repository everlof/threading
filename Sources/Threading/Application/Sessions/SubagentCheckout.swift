import Foundation

// MARK: - Subagent Checkout

/// An existing checkout a subagent was asked to run in, validated against its parent's.
///
/// The rules are `SessionCheckoutCoordinator.validate`'s for moving a chat — the absolute root of
/// a branch-attached Git checkout of the same repository, never one of Threading's own managed
/// workspaces — asked about a chat that does not exist yet. There is no source session to fence,
/// so none of the move's own conditions apply, and the words are a start's rather than a move's.
///
/// `nonisolated` throughout: it reads Git metadata from disk, so the start runs it on a worker
/// and hands the immutable answer back to the main actor.
enum SubagentCheckout {

    // MARK: - Types

    enum Refusal: Error, Equatable, Sendable {
        case pathMustBeAbsolute
        case missing
        case notDirectory
        case notCheckout
        case notCheckoutRoot
        case parentNotCheckout
        case otherRepository
        case managedWorkspace
        case detachedHead

        /// Words for the agent that named the path: what is wrong, and what would be right.
        var words: String {
            switch self {
            case .pathMustBeAbsolute:
                "checkout_path must be an absolute path to the checkout's root."
            case .missing:
                "No folder exists at checkout_path."
            case .notDirectory:
                "checkout_path names a file, not a checkout's folder."
            case .notCheckout:
                "checkout_path is not inside a Git checkout."
            case .notCheckoutRoot:
                "checkout_path is inside a checkout but is not its root. Name the folder that holds its .git."
            case .parentNotCheckout:
                "This chat's own folder is not a Git checkout, so it has no other checkouts to start a subagent in."
            case .otherRepository:
                "checkout_path belongs to a different repository. A subagent runs only in a checkout of this chat's own repository."
            case .managedWorkspace:
                "checkout_path is a Threading-managed workspace, which belongs to its own session. Use managed_workspace_plan for an isolated worktree instead."
            case .detachedHead:
                "That checkout has a detached HEAD. Check out a branch there first; a chat belongs to a branch-attached checkout."
            }
        }
    }

    // MARK: - Public Methods

    /// The checkout at `path`, or why a subagent may not run there.
    ///
    /// `parentFolder` is the parent's own project folder; its repository is the one the target
    /// must share. A managed workspace is recognised the three ways the checkout coordinator
    /// recognises one: under `managedRoot`, Threading's own folder for them (injected so a test
    /// can name a temporary one); by the lock Threading writes on every one, which is what
    /// still marks a checkout beside its repository once its session is gone; or at any root a
    /// session's `managedWorkspace` records — `managedWorktreeRoots`, gathered from the store
    /// on the main actor by the caller.
    nonisolated static func validate(
        path: String,
        parentFolder: String,
        managedRoot: URL = ManagedWorkspaceNaming.defaultRoot,
        managedWorktreeRoots: Set<String> = []
    ) -> Result<ValidatedSessionCheckout, Refusal> {
        guard path.hasPrefix("/") else { return .failure(.pathMustBeAbsolute) }
        let requested = URL(fileURLWithPath: path, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: requested.path, isDirectory: &isDirectory) else {
            return .failure(.missing)
        }
        guard isDirectory.boolValue else { return .failure(.notDirectory) }
        guard let target = GitInfo.worktreeLocation(for: requested.path, refresh: true) else {
            return .failure(.notCheckout)
        }
        let root = target.root.standardizedFileURL.resolvingSymlinksInPath().path
        guard root == requested.path else { return .failure(.notCheckoutRoot) }

        let parentPath = URL(fileURLWithPath: parentFolder, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath().path
        guard let parent = GitInfo.worktreeLocation(for: parentPath, refresh: true) else {
            return .failure(.parentNotCheckout)
        }
        guard parent.repositoryIdentity == target.repositoryIdentity else {
            return .failure(.otherRepository)
        }

        let managed = managedRoot.standardizedFileURL.resolvingSymlinksInPath().path
        let recorded = managedWorktreeRoots.contains {
            URL(fileURLWithPath: $0, isDirectory: true)
                .standardizedFileURL.resolvingSymlinksInPath().path == root
        }
        guard root != managed, !root.hasPrefix(managed + "/"), !recorded,
              !ManagedGitWorkspace.isLockedByThreading(target) else {
            return .failure(.managedWorkspace)
        }
        guard let branch = GitInfo.currentBranch(for: target) else {
            return .failure(.detachedHead)
        }
        return .success(ValidatedSessionCheckout(
            path: root,
            repositoryIdentity: target.repositoryIdentity,
            worktreeIdentity: target.worktreeIdentity,
            branch: branch
        ))
    }
}
