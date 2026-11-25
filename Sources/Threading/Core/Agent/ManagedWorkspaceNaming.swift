import Foundation

/// Where `ManagedGitWorkspace.provision` puts one checkout.
enum ManagedWorkspacePlacement: Equatable, Sendable {
    /// Where the person's setting says. Beside the repository still gives way to Threading's
    /// folder where a sibling would do harm; see `ManagedWorkspaceNaming.worktreeRoot`.
    case preferred(ManagedWorkspaceLocation)

    /// Inside a directory the caller names, under the session's plain name. How a test keeps
    /// every checkout it makes inside its own temporary container.
    case inside(URL)
}

/// Names the directory a managed workspace checks out into.
///
/// That basename is not an implementation detail. It is the agent's working directory, so it is
/// what its own status line, its shell prompt, `pwd`, and every path it prints for the rest of
/// the session are made of. Named by the session UUID, all of those read
/// `63baa514-da0f-4789-9756-221dc0df3d89@HEAD`: thirty-six characters that say nothing about the
/// task and, with nine parallel workspaces of one repository on disk, do not even say which one
/// this is.
///
/// So the name is the session's own title — the words the sidebar row shows — followed by the
/// first group of its UUID. The group keeps two sessions started from the same sentence apart,
/// stays matchable against the full id in the stored record and in the worktree's lock reason,
/// and is short enough that the session's part of the name never exceeds the UUID it replaces.
/// A checkout made beside its repository leads with the project's folder name as well; see
/// `worktreeRoot`.
///
/// The name is chosen once, at provisioning, and never recomputed. Renaming the session later
/// must not move the checkout: the agent is running with this path as its working directory, and
/// provider transcript lookup can derive a conversation's identity from it.
enum ManagedWorkspaceNaming {

    // MARK: - Properties

    /// Threading's own folder for managed checkouts: where `.applicationSupport` puts every one,
    /// and where `.besideRepository` puts one that cannot sit beside its repository.
    static var defaultRoot: URL {
        AppDataLocations.supportDirectory.appendingPathComponent(
            ManagedWorkspaceNamingDefaults.rootDirectoryName,
            isDirectory: true
        )
    }

    // MARK: - Public Methods

    /// The directory one session's checkout is made in, decided once, at provisioning.
    ///
    /// Beside the repository the name leads with the source checkout's own folder name —
    /// `AnotherTerminal-fix-login-crash-63baa514` — because there it sits among every other
    /// folder in `~/repo`, and the project's name is what groups it with the checkout it came
    /// from. In Threading's folder, where nothing else lives, the session's name is enough.
    ///
    /// A sibling gives way to Threading's folder where it would do harm rather than merely be
    /// somewhere else:
    ///
    /// - **Inside another repository's working tree** — the source is a submodule, or a
    ///   repository nested in another one's folder. The checkout would be an untracked directory
    ///   of the outer repository, which makes that checkout dirty, and a dirty source refuses
    ///   every merge-and-clean made from it.
    /// - **In a folder this user cannot write to** — the repository is a volume's root, or its
    ///   parent belongs to somebody else — where `git worktree add` could only fail.
    ///
    /// Neither is a downgrade of what the person asked for: isolation is the promise, and a
    /// checkout in Threading's folder is exactly as isolated.
    static func worktreeRoot(
        for sessionID: SessionID,
        title: String?,
        sourceRoot: URL,
        placement: ManagedWorkspacePlacement
    ) -> URL {
        let plainName = directoryName(for: sessionID, title: title)
        switch placement {
        case .inside(let parent):
            return parent.appendingPathComponent(plainName, isDirectory: true)
        case .preferred(.applicationSupport):
            return defaultRoot.appendingPathComponent(plainName, isDirectory: true)
        case .preferred(.besideRepository):
            let parent = sourceRoot.deletingLastPathComponent()
            if let refusal = siblingRefusal(in: parent) {
                ThreadingLogger.git.notice(
                    "Managed workspace placed in Threading's folder session=\(sessionID.uuidString, privacy: .public) reason=\(refusal, privacy: .public)"
                )
                return defaultRoot.appendingPathComponent(plainName, isDirectory: true)
            }
            return parent.appendingPathComponent(
                siblingDirectoryName(for: sessionID, title: title, beside: sourceRoot),
                isDirectory: true
            )
        }
    }

    /// The directory name for a checkout made beside the one it came from: that checkout's own
    /// folder name, the session's words, and the first group of its UUID.
    ///
    /// Untitled, it is the folder name and the group alone — `AnotherTerminal-63baa514` — rather
    /// than the full UUID `directoryName` falls back to. That fallback exists because a bare
    /// group says nothing; here the project's name already says which checkout this is, and the
    /// group is still the prefix a person matches against the full id.
    static func siblingDirectoryName(
        for sessionID: SessionID,
        title: String?,
        beside sourceRoot: URL
    ) -> String {
        let unique = String(
            sessionID.uuidString.lowercased().prefix(ManagedWorkspaceNamingDefaults.uniqueLength)
        )
        let words = title.map(slug(from:)) ?? ""
        return [sourceRoot.lastPathComponent, words, unique]
            .filter { !$0.isEmpty }
            .joined(separator: ManagedWorkspaceNamingDefaults.separator)
    }

    /// The directory name for one session's managed checkout.
    ///
    /// Falls back to the plain UUID when the title yields no letters or digits at all — no title,
    /// or one written entirely in punctuation or emoji — because a name is worth having only
    /// while it is still a name.
    static func directoryName(for sessionID: SessionID, title: String?) -> String {
        let identifier = sessionID.uuidString.lowercased()
        let stem = title.map(slug(from:)) ?? ""
        guard !stem.isEmpty else { return identifier }

        let unique = String(identifier.prefix(ManagedWorkspaceNamingDefaults.uniqueLength))
        return stem + ManagedWorkspaceNamingDefaults.separator + unique
    }

    /// The title as lower-case ASCII words joined by hyphens, cut at a word boundary.
    ///
    /// Transliterated before it is filtered, never after: a Swedish or Japanese title filtered
    /// straight to ASCII loses every character it was made of and comes back empty, which would
    /// quietly put exactly those titles back on the UUID.
    static func slug(from title: String) -> String {
        let latin = title.applyingTransform(.toLatin, reverse: false) ?? title
        let plain = latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin
        let spelled = plain.filter { !ManagedWorkspaceNamingDefaults.apostrophes.contains($0) }
        let words = spelled.lowercased().split { character in
            !(character.isASCII && (character.isLetter || character.isNumber))
        }

        var stem = ""
        for word in words {
            guard !stem.isEmpty else {
                stem = String(word.prefix(ManagedWorkspaceNamingDefaults.slugLimit))
                continue
            }
            // Stops at the first word that does not fit rather than skipping ahead to a shorter
            // one: the name then reads as the opening of the title instead of as words picked
            // out of the middle of it.
            let joined = stem.count + ManagedWorkspaceNamingDefaults.separator.count + word.count
            guard joined <= ManagedWorkspaceNamingDefaults.slugLimit else { break }
            stem += ManagedWorkspaceNamingDefaults.separator + word
        }
        return stem
    }

    // MARK: - Private Methods

    /// Why a checkout may not be made in `parent`, beside its repository, or nil when it may.
    /// The answer is a log word, not copy: the person sees where the checkout went, not why.
    ///
    /// Bounded by the parent's depth: the repository walk asks one `.git` per ancestor.
    private static func siblingRefusal(in parent: URL) -> String? {
        if GitInfo.repositoryRoot(for: parent.path) != nil { return "inside_repository" }
        if !FileManager.default.isWritableFile(atPath: parent.path) { return "not_writable" }
        return nil
    }
}

enum ManagedWorkspaceNamingDefaults {
    /// Threading's folder under Application Support for managed checkouts.
    static let rootDirectoryName = "ManagedWorkspaces"

    /// Longest the words part may be. With the separator and the unique group this keeps the
    /// session's part of the name inside the thirty-six characters a UUID took, so nothing that
    /// fitted on screen before this stops fitting now. A checkout beside its repository adds the
    /// project's folder name in front, and its whole path is still far shorter than one under
    /// `~/Library/Application Support/Threading/ManagedWorkspaces/`.
    static let slugLimit = 24

    /// The UUID's first group: enough to keep two sessions of the same task apart, and the
    /// prefix a person reads to match a directory against the id in the session record.
    static let uniqueLength = 8

    static let separator = "-"

    /// Dropped rather than split on, so a possessive stays one word: "a running child's output"
    /// becomes `running-childs`, not `running-child-s`.
    static let apostrophes: Set<Character> = ["'", "\u{2019}"]
}
