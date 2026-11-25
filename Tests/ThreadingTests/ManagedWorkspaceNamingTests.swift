import XCTest
@testable import Threading

/// The name of a managed checkout is the one string an agent reads all session: it is the
/// working directory, so it is also the status line, the prompt, and every path it prints.
final class ManagedWorkspaceNamingTests: XCTestCase {

    private let sessionID = SessionID(
        UUID(uuidString: "63BAA514-DA0F-4789-9756-221DC0DF3D89")!
    )

    func testNamesTheCheckoutAfterTheTaskAndKeepsTheUUIDsFirstGroup() {
        XCTAssertEqual(
            ManagedWorkspaceNaming.directoryName(
                for: sessionID,
                title: "Deliver a running child's output as it arrives"
            ),
            "deliver-a-running-childs-63baa514"
        )
    }

    /// The reason the words are capped at all. A name that grew past the identifier it replaced
    /// would push the parts of a status line that are actually about the agent off the end.
    func testIsNeverLongerThanTheUUIDItReplaces() {
        let titles = [
            "Deliver a running child's output as it arrives",
            "Stand up the hosted control plane's infrastructure and notifications",
            "Put the attachments fold's seam out when the hand lets go",
            "Städa förrådet före släppet"
        ]

        for title in titles {
            let name = ManagedWorkspaceNaming.directoryName(for: sessionID, title: title)
            XCTAssertLessThanOrEqual(
                name.count,
                sessionID.uuidString.count,
                "\(title) named a longer directory than its own UUID"
            )
        }
    }

    func testCutsAtAWordBoundaryRatherThanMidWord() {
        XCTAssertEqual(
            ManagedWorkspaceNaming.slug(from: "Reticulating splines exhaustively"),
            "reticulating-splines"
        )
    }

    /// A single word longer than the whole allowance is the one case that may be cut inside a
    /// word: the alternative is a name made only of a UUID.
    func testTruncatesAFirstWordThatIsLongerThanTheWholeAllowance() {
        let slug = ManagedWorkspaceNaming.slug(from: "Internationalizationalization now")

        XCTAssertEqual(slug.count, ManagedWorkspaceNamingDefaults.slugLimit)
        XCTAssertTrue("internationalizationalization".hasPrefix(slug))
    }

    func testKeepsDigitsBecauseAnIssueNumberIsMostOfWhatSaysWhichTaskThisIs() {
        XCTAssertEqual(
            ManagedWorkspaceNaming.slug(from: "Fix issue 4711"),
            "fix-issue-4711"
        )
    }

    /// Transliterated before it is filtered. Filtering first would leave nothing of a title
    /// written outside ASCII, and those titles would silently be the only ones still on a UUID.
    func testTransliteratesATitleWrittenOutsideASCII() {
        XCTAssertEqual(
            ManagedWorkspaceNaming.slug(from: "Städa förrådet före släppet"),
            "stada-forradet-fore"
        )

        let japanese = ManagedWorkspaceNaming.slug(from: "日本語のテスト")
        XCTAssertFalse(japanese.isEmpty)
        XCTAssertTrue(
            japanese.allSatisfy { character in
                character == "-" || (character.isASCII && (character.isLetter || character.isNumber))
            },
            "a transliterated title must still produce a plain ASCII directory name: \(japanese)"
        )
    }

    func testFallsBackToTheUUIDWhenTheTitleIsNotWordsAtAll() {
        let identifier = sessionID.uuidString.lowercased()

        XCTAssertEqual(
            ManagedWorkspaceNaming.directoryName(for: sessionID, title: nil),
            identifier
        )
        XCTAssertEqual(
            ManagedWorkspaceNaming.directoryName(for: sessionID, title: "   "),
            identifier
        )
        XCTAssertEqual(
            ManagedWorkspaceNaming.directoryName(for: sessionID, title: "🎉 …!"),
            identifier
        )
    }

    /// Nine of these can sit side by side under one directory, and two of them can have been
    /// started from the same sentence.
    func testTwoSessionsStartedFromOneSentenceStillGetDifferentDirectories() {
        let title = "Rename the worktree"
        let first = ManagedWorkspaceNaming.directoryName(for: SessionID(), title: title)
        let second = ManagedWorkspaceNaming.directoryName(for: SessionID(), title: title)

        XCTAssertNotEqual(first, second)
        XCTAssertTrue(first.hasPrefix("rename-the-worktree-"))
        XCTAssertTrue(second.hasPrefix("rename-the-worktree-"))
    }

    /// A directory name is not a sentence: anything a shell, a path or Git would have to be
    /// careful with is gone before it reaches the filesystem.
    func testContainsNothingAPathHasToBeCarefulWith() {
        let name = ManagedWorkspaceNaming.directoryName(
            for: sessionID,
            title: "Fix ../../etc/hosts & \"quoting\" in $PATH; now"
        )

        XCTAssertEqual(
            name.filter { !($0.isASCII && ($0.isLetter || $0.isNumber)) && $0 != "-" },
            ""
        )
        XCTAssertFalse(name.hasPrefix("-"))
        XCTAssertFalse(name.contains(".."))
    }

    // MARK: - Placement

    /// The default: next to the checkout it came from, in the folder a person already lists,
    /// led by the project's own name so it sorts beside it.
    func testBesideTheRepositoryTheCheckoutIsASiblingNamedAfterTheProjectAndTheTask() throws {
        let container = try temporaryContainer()
        let source = container.appendingPathComponent("my-app", isDirectory: true)

        let root = ManagedWorkspaceNaming.worktreeRoot(
            for: sessionID,
            title: "Deliver a running child's output as it arrives",
            sourceRoot: source,
            placement: .preferred(.besideRepository)
        )

        XCTAssertEqual(
            root.path,
            container.appendingPathComponent("my-app-deliver-a-running-childs-63baa514").path
        )
    }

    /// The session's part of a sibling's name is exactly the plain name, so every rule above —
    /// the cap, the transliteration, the UUID group — holds beside the repository too. Untitled,
    /// the project's name says what the bare UUID was there to say.
    func testASiblingsNameIsTheProjectsNameThenTheSessionsPart() {
        let source = URL(fileURLWithPath: "/Users/someone/repo/my-app", isDirectory: true)

        XCTAssertEqual(
            ManagedWorkspaceNaming.siblingDirectoryName(
                for: sessionID,
                title: "Städa förrådet före släppet",
                beside: source
            ),
            "my-app-" + ManagedWorkspaceNaming.directoryName(
                for: sessionID,
                title: "Städa förrådet före släppet"
            )
        )
        XCTAssertEqual(
            ManagedWorkspaceNaming.siblingDirectoryName(for: sessionID, title: nil, beside: source),
            "my-app-63baa514"
        )
        XCTAssertEqual(
            ManagedWorkspaceNaming.siblingDirectoryName(
                for: sessionID,
                title: "🎉 …!",
                beside: source
            ),
            "my-app-63baa514"
        )
    }

    /// A submodule, or a repository kept inside another one's folder: a sibling would be an
    /// untracked directory of the outer repository, which makes it dirty, and a dirty source
    /// refuses every merge made from it. So the checkout goes to Threading's folder instead.
    func testARepositoryInsideAnotherOnesWorkingTreeKeepsItsCheckoutInThreadingsFolder() throws {
        let container = try temporaryContainer()
        let outer = container.appendingPathComponent("outer", isDirectory: true)
        let vendor = outer.appendingPathComponent("Vendor", isDirectory: true)
        try FileManager.default.createDirectory(
            at: outer.appendingPathComponent(".git", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(at: vendor, withIntermediateDirectories: true)

        let root = ManagedWorkspaceNaming.worktreeRoot(
            for: sessionID,
            title: "Fix issue 4711",
            sourceRoot: vendor.appendingPathComponent("inner", isDirectory: true),
            placement: .preferred(.besideRepository)
        )

        XCTAssertEqual(root, threadingFolderRoot(title: "Fix issue 4711"))
    }

    /// `git worktree add` could only fail in a folder this user cannot write to.
    func testAFolderThatCannotBeWrittenKeepsItsCheckoutInThreadingsFolder() throws {
        let container = try temporaryContainer()
        let readOnly = container.appendingPathComponent("read-only", isDirectory: true)
        try FileManager.default.createDirectory(at: readOnly, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnly.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: readOnly.path
            )
        }

        let root = ManagedWorkspaceNaming.worktreeRoot(
            for: sessionID,
            title: "Fix issue 4711",
            sourceRoot: readOnly.appendingPathComponent("my-app", isDirectory: true),
            placement: .preferred(.besideRepository)
        )

        XCTAssertEqual(root, threadingFolderRoot(title: "Fix issue 4711"))
    }

    /// Threading's folder holds nothing but managed checkouts, so the plain name is enough there,
    /// and a caller naming its own parent gets the plain name inside it.
    func testThreadingsFolderAndAnExplicitParentUseThePlainName() throws {
        let source = URL(fileURLWithPath: "/Users/someone/repo/my-app", isDirectory: true)
        let parent = try temporaryContainer()

        XCTAssertEqual(
            ManagedWorkspaceNaming.worktreeRoot(
                for: sessionID,
                title: "Fix issue 4711",
                sourceRoot: source,
                placement: .preferred(.applicationSupport)
            ),
            threadingFolderRoot(title: "Fix issue 4711")
        )
        XCTAssertEqual(
            ManagedWorkspaceNaming.worktreeRoot(
                for: sessionID,
                title: "Fix issue 4711",
                sourceRoot: source,
                placement: .inside(parent)
            ).path,
            parent.appendingPathComponent("fix-issue-4711-63baa514").path
        )
    }

    /// A machine that never opened the setting gets the sibling, which is the whole request.
    @MainActor
    func testBesideTheRepositoryIsTheDefault() throws {
        let suite = "ManagedWorkspaceNamingTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)

        XCTAssertEqual(settings.managedWorkspaceLocation, .besideRepository)
        settings.managedWorkspaceLocation = .applicationSupport
        XCTAssertEqual(AppSettings(defaults: defaults).managedWorkspaceLocation, .applicationSupport)
    }

    // MARK: - Helpers

    private func threadingFolderRoot(title: String) -> URL {
        ManagedWorkspaceNaming.defaultRoot.appendingPathComponent(
            ManagedWorkspaceNaming.directoryName(for: sessionID, title: title),
            isDirectory: true
        )
    }

    private func temporaryContainer() throws -> URL {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ManagedWorkspaceNamingTests-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: container) }
        return container
    }
}
