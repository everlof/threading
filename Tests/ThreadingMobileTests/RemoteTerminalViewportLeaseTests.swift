import Combine
import SwiftTerm
import ThreadingRemoteKit
import UIKit
import XCTest
@testable import ThreadingMobile

/// A pinch, a keyboard, or an animated layout reports one grid per crossed cell boundary, and
/// each forwarded grid soft-resets and reflows the Mac's emulator and SIGWINCHes the agent into
/// a whole-screen repaint. The Mac's journal showed nineteen leases from one gesture, and every
/// hello behind that churn stalled for seconds — which read on the phone as "entering a chat
/// with smaller text is very much slower". Only the first grid of a lease and the settled grid
/// after a storm may reach the wire.
///
/// The demo script plays the Mac's half in-process and answers an accepted lease with `resize`,
/// so the applied grid is observable as `terminalColumns`/`terminalRows` without a socket.
final class RemoteTerminalViewportLeaseTests: XCTestCase {

    @MainActor
    func testWebLinksOpenFromFingerTapsWithoutHoverInTheMountedTerminal() async {
        let connection = RemoteSessionConnection.demoTerminal()
        let terminal = RemoteTerminalView(frame: CGRect(x: 0, y: 0, width: 360, height: 500),
            font: UIFont.monospacedSystemFont(ofSize: 13, weight: .regular))
        let layout = RemoteTerminalLayoutView(frame: terminal.frame, terminalView: terminal,
            contentInset: 0, theme: RemoteThemePalette(nil))
        let window = UIWindow(frame: layout.frame)
        let controller = UIViewController()
        window.rootViewController = controller
        controller.view.addSubview(layout)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; _ = terminal.updateUiClosed() }
        let coordinator = TerminalViewRepresentable.Coordinator(connection: connection,
            allowsInput: true, keyBridge: TerminalKeyBridge(), initialScrollProgress: nil,
            onScrollProgress: { _ in })
        coordinator.attach(to: terminal, in: layout)
        coordinator.bindRenderer(to: connection)
        terminal.terminalDelegate = coordinator
        terminal.setAuthoritativeGrid(cols: 40, rows: 30)
        var opened: [URL] = []
        let handoffs = expectation(description: "Both web links reach the phone URL opener")
        handoffs.expectedFulfillmentCount = 2
        coordinator.openURL = { url, completion in
            opened.append(url)
            completion(true)
            handoffs.fulfill()
        }
        let url = "https://downloads.example.com/" + String(repeating: "a", count: 60) + "/"
        terminal.feed(text: "\u{1b}[?1003h\u{1b}[?1006h\u{1b}[2J\u{1b}[H" + url)
        XCTAssertTrue(opened.isEmpty, "Output alone never opens the browser")
        XCTAssertFalse(terminal.isFirstResponder)
        let wrappedTap = EndedTerminalLinkTap(column: 5, row: 1, on: terminal)
        terminal.perform(Selector(("singleTap:")), with: wrappedTap)

        terminal.feed(text: "\u{1b}[2J\u{1b}[H\u{1b}]8;id=update;" + url + "\u{1b}\\Open update page\u{1b}]8;;\u{1b}\\")
        let labelTap = EndedTerminalLinkTap(column: 5, row: 0, on: terminal)
        terminal.perform(Selector(("singleTap:")), with: labelTap)
        await fulfillment(of: [handoffs], timeout: 2)
        XCTAssertEqual(opened.map(\.absoluteString), [url, url])
        XCTAssertFalse(terminal.isFirstResponder, "Opening a link must not raise the keyboard")

        terminal.linkReporting = .none
        XCTAssertFalse(terminal.activateLink(at: Position(col: 5, row: 0)))
        terminal.linkReporting = .explicit
        terminal.feed(text: "\u{1b}[2J\u{1b}[H" + url)
        XCTAssertFalse(terminal.activateLink(at: Position(col: 5, row: 0)))
        terminal.linkReporting = .implicit
        terminal.linkHighlightMode = .hoverWithModifier
        XCTAssertFalse(terminal.activateLink(at: Position(col: 5, row: 0)))
        terminal.linkHighlightMode = .hover
        terminal.feed(text: "\u{1b}[2J\u{1b}[Hfile:///private/tmp/not-a-web-link")
        XCTAssertFalse(terminal.activateLink(at: Position(col: 5, row: 0)))
        TerminalViewRepresentable.dismantleUIView(layout, coordinator: coordinator)
        coordinator.openTerminalLink(url, sourceID: ObjectIdentifier(terminal))
        XCTAssertEqual(opened.count, 2, "A detached terminal cannot open the browser")
    }

    @MainActor
    func testInstallLinkFromTerminalRequiresTapAndHandsOffOnlyOnce() async throws {
        let connection = RemoteSessionConnection.demoTerminal()
        let terminal = RemoteTerminalView(frame: CGRect(x: 0, y: 0, width: 360, height: 500),
            font: UIFont.monospacedSystemFont(ofSize: 13, weight: .regular))
        let layout = RemoteTerminalLayoutView(frame: terminal.frame, terminalView: terminal,
            contentInset: 0, theme: RemoteThemePalette(nil))
        let window = UIWindow(frame: layout.frame)
        let controller = UIViewController()
        window.rootViewController = controller
        controller.view.addSubview(layout)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; _ = terminal.updateUiClosed() }
        let coordinator = TerminalViewRepresentable.Coordinator(connection: connection,
            allowsInput: true, keyBridge: TerminalKeyBridge(), initialScrollProgress: nil,
            onScrollProgress: { _ in })
        coordinator.attach(to: terminal, in: layout)
        coordinator.bindRenderer(to: connection)
        terminal.terminalDelegate = coordinator
        var opened: [URL] = []
        coordinator.openURL = { url, completion in opened.append(url); completion(true) }
        let link = "itms-services://?action=download-manifest&url=https%3A%2F%2Fdownloads.example.com%2Fprobe%2Fmanifest.plist"
        terminal.feed(text: "\u{1b}[2J\u{1b}[H" + link + "\r\n")
        XCTAssertTrue(opened.isEmpty, "Receiving terminal output never starts installation")
        XCTAssertTrue(terminal.activateLink(at: Position(col: 5, row: 0)))
        XCTAssertTrue(terminal.activateLink(at: Position(col: 5, row: 0)))
        for _ in 0..<10 { await Task.yield() }
        let offer = try XCTUnwrap(MobileAppInstallLink(title: "Install app", destination: link))
        XCTAssertEqual(opened, [offer.url], "A double tap must hand off exactly once")
        XCTAssertEqual(coordinator.appInstallHandoff.state?.phase, .handedOff)

        terminal.feed(text: "\u{1b}[2J\u{1b}[Hitms-services://?action=download-manifest&url=http%3A%2F%2Finsecure.example%2Fmanifest.plist\r\n")
        XCTAssertFalse(terminal.activateLink(at: Position(col: 5, row: 0)))
        coordinator.openTerminalLink("itms-services://?action=delete", sourceID: ObjectIdentifier(terminal))
        XCTAssertEqual(opened.count, 1)
        TerminalViewRepresentable.dismantleUIView(layout, coordinator: coordinator)
        coordinator.openTerminalLink(link, sourceID: ObjectIdentifier(terminal))
        XCTAssertEqual(opened.count, 1, "A detached terminal has no authority to open an installer")
    }

    @MainActor
    func testTerminalInstallLookupRejectsOversizedWrappedContent() {
        let terminal = RemoteTerminalView(frame: CGRect(x: 0, y: 0, width: 360, height: 500),
            font: UIFont.monospacedSystemFont(ofSize: 13, weight: .regular))
        defer { _ = terminal.updateUiClosed() }
        terminal.acceptsUnhoveredLinkTap = { MobileAppInstallLink(title: "Install app", destination: $0) != nil }
        terminal.feed(text: "itms-services://?action=download-manifest&url=https%3A%2F%2Fexample.com%2F" + String(repeating: "a", count: 20_000))
        XCTAssertFalse(terminal.activateLink(at: Position(col: 5, row: 0)))
    }

    // MARK: - Constants

    private enum Fixture {
        static let settleDelay: Duration = .milliseconds(40)
        static let hydrationQuietDelay: Duration = .milliseconds(80)
        static let hydrationHalfDelay: Duration = .milliseconds(40)
        static let staticDemoHydrationWait: Duration = .milliseconds(1_200)
        /// Comfortably past the settle delay, far short of flaking on a busy machine.
        static let settleTimeout: TimeInterval = 2
        /// The grids one pinch from 9 to 13 points reports, oldest first.
        static let pinchLadder = [(62, 54), (56, 47), (52, 43), (48, 41)]
        static let entryGrid = (cols: 69, rows: 59)
    }

    private var cancellables: Set<AnyCancellable> = []

    override func tearDown() {
        cancellables.removeAll()
        super.tearDown()
    }

    // MARK: - Tests

    @MainActor
    func testTheFirstGridOfALeaseIsSentImmediately() async {
        let connection = Self.demoConnection()
        connection.connect()

        connection.updateTerminalViewport(
            cols: Fixture.entryGrid.cols,
            rows: Fixture.entryGrid.rows
        )

        let leaseApplied = await Self.eventually {
            connection.terminalColumns == Fixture.entryGrid.cols
                && connection.terminalRows == Fixture.entryGrid.rows
        }
        XCTAssertTrue(leaseApplied)
        XCTAssertEqual(connection.terminalColumns, Fixture.entryGrid.cols)
        XCTAssertEqual(connection.terminalRows, Fixture.entryGrid.rows)
    }

    @MainActor
    func testAViewportStormLeasesOnlyTheSettledGrid() async {
        let connection = Self.demoConnection()
        connection.connect()
        connection.updateTerminalViewport(
            cols: Fixture.entryGrid.cols,
            rows: Fixture.entryGrid.rows
        )
        let openingLeaseApplied = await Self.eventually {
            connection.terminalColumns == Fixture.entryGrid.cols
                && connection.terminalRows == Fixture.entryGrid.rows
        }
        XCTAssertTrue(openingLeaseApplied)
        var appliedGrids: [(Int, Int)] = []
        // Rows publish after columns in `updateTerminalGrid`, so sampling on the rows change
        // sees the whole applied grid.
        connection.$terminalRows
            .dropFirst()
            .sink { [weak connection] rows in
                appliedGrids.append((connection?.terminalColumns ?? 0, rows))
            }
            .store(in: &cancellables)

        for grid in Fixture.pinchLadder {
            connection.updateTerminalViewport(cols: grid.0, rows: grid.1)
        }

        XCTAssertTrue(
            appliedGrids.isEmpty,
            "A grid still in motion is not a lease, got \(appliedGrids)"
        )

        let settled = expectation(description: "the settled grid is leased")
        connection.$terminalColumns
            .filter { $0 == Fixture.pinchLadder.last?.0 }
            .prefix(1)
            .sink { _ in settled.fulfill() }
            .store(in: &cancellables)
        await fulfillment(of: [settled], timeout: Fixture.settleTimeout)

        XCTAssertEqual(appliedGrids.count, 1, "One settled lease, got \(appliedGrids)")
        XCTAssertEqual(appliedGrids.first?.0, Fixture.pinchLadder.last?.0)
        XCTAssertEqual(appliedGrids.first?.1, Fixture.pinchLadder.last?.1)
    }

    @MainActor
    func testReleasingTheViewportCancelsAPendingLease() async throws {
        let connection = Self.demoConnection()
        connection.connect()
        connection.updateTerminalViewport(
            cols: Fixture.entryGrid.cols,
            rows: Fixture.entryGrid.rows
        )
        let openingLeaseApplied = await Self.eventually {
            connection.terminalColumns == Fixture.entryGrid.cols
                && connection.terminalRows == Fixture.entryGrid.rows
        }
        XCTAssertTrue(openingLeaseApplied)

        connection.updateTerminalViewport(cols: 48, rows: 41)
        connection.releaseTerminalViewport()
        try await Task.sleep(for: Fixture.settleDelay * 4)

        XCTAssertEqual(
            connection.terminalColumns,
            Fixture.entryGrid.cols,
            "A lease cancelled by release must not resize the Mac afterwards"
        )
    }

    /// Codex answers a resize by clearing and re-emitting terminal-owned history in many PTY
    /// reads. The emulator must keep parsing those reads, but the phone must not reveal the
    /// clear and partial reflow states between them.
    @MainActor
    func testInitialTerminalStaysHydratingUntilOutputIsQuietAfterTheViewport() async throws {
        let connection = Self.wireFixtureConnection(
            hydrationQuietDelay: Fixture.hydrationQuietDelay
        )
        connection.onTerminalOutput = { _ in }

        // Model an older host: it knows the ordinary terminal protocol but does not advertise
        // the ordered hydration boundary. The phone must retain its conservative silence
        // fallback for compatibility.
        connection.receiveServerTextForTesting(Self.encoded(RemoteHelloDTO(
            surface: .terminal,
            capability: .interact,
            cols: 80,
            rows: 24,
            title: "Legacy terminal",
            features: []
        )))

        XCTAssertTrue(connection.isTerminalHydrating)
        connection.updateTerminalViewport(
            cols: Fixture.entryGrid.cols,
            rows: Fixture.entryGrid.rows
        )
        try await Task.sleep(for: Fixture.hydrationHalfDelay)
        XCTAssertTrue(connection.isTerminalHydrating)

        // Another repaint chunk restarts the quiet boundary instead of exposing a partial frame.
        connection.receiveServerTerminalOutputForTesting(Data("late repaint chunk".utf8))
        try await Task.sleep(for: Fixture.hydrationHalfDelay)
        XCTAssertTrue(connection.isTerminalHydrating)
        try await Task.sleep(for: Fixture.hydrationQuietDelay)
        XCTAssertFalse(connection.isTerminalHydrating)
    }

    /// A current Mac puts `terminalReady` behind the resize repaint and final screen seed, so a
    /// one-second phone timer is both slower and less accurate than the ordered wire boundary.
    @MainActor
    func testCurrentHostRevealsOnTheMatchingTerminalBoundary() async {
        let connection = Self.demoConnection(hydrationQuietDelay: .seconds(2))
        connection.onTerminalOutput = { _ in }
        connection.connect()

        XCTAssertTrue(connection.isTerminalHydrating)
        connection.updateTerminalViewport(
            cols: Fixture.entryGrid.cols,
            rows: Fixture.entryGrid.rows
        )

        let hydrationCompleted = await Self.eventually { !connection.isTerminalHydrating }
        XCTAssertTrue(hydrationCompleted)
        XCTAssertFalse(
            connection.isTerminalHydrating,
            "The host boundary must avoid the old fixed quiet tax"
        )
    }

    /// WebSocket ordering alone is insufficient when the SwiftTerm view has not mounted: the
    /// binary frames can be buffered in the connection while the later ready text is decoded.
    /// Reveal follows renderer delivery, not merely socket receipt.
    @MainActor
    func testTerminalBoundaryWaitsForBufferedOutputToReachSwiftTerm() async {
        let connection = Self.demoConnection(hydrationQuietDelay: .seconds(2))
        connection.connect()
        connection.updateTerminalViewport(
            cols: Fixture.entryGrid.cols,
            rows: Fixture.entryGrid.rows
        )

        XCTAssertTrue(connection.isTerminalHydrating)
        var received = Data()
        connection.onTerminalOutput = { received.append($0) }

        let renderingCompleted = await Self.eventually {
            !received.isEmpty && !connection.isTerminalHydrating
        }
        XCTAssertTrue(renderingCompleted)
        XCTAssertFalse(received.isEmpty)
        XCTAssertFalse(connection.isTerminalHydrating)
    }

    /// A settled layout can supersede the first grid while its repaint is still in flight. A
    /// delayed boundary from that older generation must not uncover the newer resize.
    @MainActor
    func testAStaleTerminalBoundaryCannotRevealANewerViewportGeneration() throws {
        let connection = Self.demoConnection(hydrationQuietDelay: .seconds(2))
        connection.onTerminalOutput = { _ in }
        connection.receiveServerTextForTesting(Self.encoded(RemoteHelloDTO(
            surface: .terminal,
            capability: .interact,
            cols: 80,
            rows: 24,
            title: "Current terminal",
            features: [RemoteWebSocketFeature.terminalHydrationBoundary.rawValue]
        )))
        connection.updateTerminalViewport(
            cols: Fixture.entryGrid.cols,
            rows: Fixture.entryGrid.rows
        )
        let requestID = try XCTUnwrap(connection.terminalHydrationRequestIDForTesting)

        connection.receiveServerTextForTesting(Self.encoded(
            RemoteTerminalReadyDTO(requestID: "stale-viewport-generation")
        ))
        XCTAssertTrue(connection.isTerminalHydrating)

        connection.receiveServerTextForTesting(Self.encoded(
            RemoteTerminalReadyDTO(requestID: requestID)
        ))
        XCTAssertFalse(connection.isTerminalHydrating)
    }

    /// A layout can briefly cross another cell count and then settle back on the grid already
    /// leased to the Mac. The duplicate lease is intentionally not sent; its newly constructed
    /// request id must not replace the id of the viewport that really did cross the wire.
    @MainActor
    func testAnUnsentDuplicateViewportCannotReplaceTheHydrationGeneration() async throws {
        let session = RemoteSessionSummaryDTO(
            id: "0e6f7d1c-5716-470b-933c-d68310644b4f",
            title: "Codex · AnotherTerminal",
            agentKind: "codex",
            surface: .terminal,
            state: .idle,
            projectName: "AnotherTerminal"
        )
        let connection = RemoteSessionConnection(
            session: session,
            client: RemoteClient(
                link: RemoteConnectionLink(
                    string: "https://viewport-generation.invalid/#fixture"
                )!
            ),
            viewportSettleDelay: Fixture.settleDelay,
            terminalHydrationQuietDelay: .seconds(2),
            terminalHydrationMaximumDelay: .seconds(2)
        )
        connection.receiveServerTextForTesting(Self.encoded(RemoteHelloDTO(
            surface: .terminal,
            capability: .interact,
            cols: 80,
            rows: 24,
            title: "Current terminal",
            features: [RemoteWebSocketFeature.terminalHydrationBoundary.rawValue]
        )))

        connection.updateTerminalViewport(cols: 48, rows: 41)
        let sentRequestID = try XCTUnwrap(connection.terminalHydrationRequestIDForTesting)
        connection.updateTerminalViewport(cols: 47, rows: 41)
        connection.updateTerminalViewport(cols: 48, rows: 41)
        try await Task.sleep(for: Fixture.settleDelay * 2)

        XCTAssertEqual(connection.terminalHydrationRequestIDForTesting, sentRequestID)
        connection.receiveServerTextForTesting(Self.encoded(
            RemoteTerminalReadyDTO(requestID: sentRequestID)
        ))
        XCTAssertFalse(connection.isTerminalHydrating)
    }

    /// The screenshot fixtures preload terminal bytes before SwiftUI mounts the representable.
    /// Taking that buffer must start the same hydration transaction as a real socket frame;
    /// otherwise the animated opening placeholder remains forever and no evidence can stabilize.
    @MainActor
    func testBufferedStaticDemoOutputCompletesHydrationAfterTheViewport() async throws {
        let connection = RemoteSessionConnection.demoTerminal()
        var received = Data()

        connection.onTerminalOutput = { received.append($0) }
        connection.updateTerminalViewport(
            cols: Fixture.entryGrid.cols,
            rows: Fixture.entryGrid.rows
        )
        try await Task.sleep(for: Fixture.staticDemoHydrationWait)

        XCTAssertFalse(received.isEmpty)
        XCTAssertFalse(connection.isTerminalHydrating)
    }

    /// SwiftUI may mount a replacement representable before UIKit dismantles the outgoing one.
    /// The old teardown must not clear the new renderer's callback or release its viewport: that
    /// leaves a healthy socket buffering typed repaints until the chat is opened yet again.
    @MainActor
    func testStaleRendererTeardownCannotDetachItsReplacement() async {
        let connection = Self.demoConnection()
        connection.connect()
        let connected = await Self.eventually { connection.phase == .connected }
        XCTAssertTrue(connected)
        let outgoing = NSObject()
        let replacement = NSObject()
        var replacementOutput = Data()

        connection.mountTerminalRenderer(outgoing, output: { _ in }, gridChange: { _, _ in })
        connection.updateTerminalViewport(
            cols: Fixture.entryGrid.cols,
            rows: Fixture.entryGrid.rows
        )
        connection.mountTerminalRenderer(
            replacement,
            output: { replacementOutput.append($0) },
            gridChange: { _, _ in }
        )

        XCTAssertFalse(connection.unmountTerminalRenderer(outgoing))
        XCTAssertTrue(connection.isTerminalRendererOwner(replacement))

        let repaint = Data("typed repaint".utf8)
        connection.receiveDemoTerminalOutput(repaint)

        let repaintArrived = await Self.eventually {
            replacementOutput.suffix(repaint.count) == repaint
        }
        XCTAssertTrue(repaintArrived)
        XCTAssertEqual(replacementOutput.suffix(repaint.count), repaint)
    }

    @MainActor
    func testDismantlingCapturesTheViewportButDefersItsPersistenceCallback() async {
        let connection = RemoteSessionConnection.demoTerminal()
        let terminal = RemoteTerminalView(frame: CGRect(x: 0, y: 0, width: 300, height: 200),
            font: UIFont.monospacedSystemFont(ofSize: 13, weight: .regular))
        let layout = RemoteTerminalLayoutView(frame: terminal.frame, terminalView: terminal,
            contentInset: 0, theme: RemoteThemePalette(nil))
        var isDismantling = true
        var positions: [Double] = []
        let coordinator = TerminalViewRepresentable.Coordinator(connection: connection,
            allowsInput: true, keyBridge: TerminalKeyBridge(), initialScrollProgress: nil,
            onScrollProgress: { progress in
                XCTAssertFalse(isDismantling, "Persistence must not publish during SwiftUI graph destruction")
                positions.append(progress)
            })
        coordinator.attach(to: terminal, in: layout)
        coordinator.bindRenderer(to: connection)
        XCTAssertTrue(connection.hasPresentedTerminalOutput)
        terminal.contentSize = CGSize(width: 300, height: 1_000)
        terminal.setContentOffset(CGPoint(x: 0, y: 400), animated: false)
        var teardownPublications = 0
        let observation = connection.objectWillChange.sink { teardownPublications += 1 }

        TerminalViewRepresentable.dismantleUIView(layout, coordinator: coordinator)

        XCTAssertTrue(positions.isEmpty)
        XCTAssertEqual(teardownPublications, 0,
            "Removing the output callback must not publish into the graph being destroyed")
        isDismantling = false
        let delivered = await Self.eventually {
            positions.count == 1 && !connection.hasPresentedTerminalOutput
        }
        XCTAssertTrue(delivered, "The final position must survive detaching the terminal")
        XCTAssertEqual(positions, [0.5])
        withExtendedLifetime(observation) {}
    }

    @MainActor
    func testDeferredRendererRemovalCannotClearAReplacementScreen() async throws {
        let connection = RemoteSessionConnection.demoTerminal()
        let outgoing = NSObject()
        let replacement = NSObject()
        var replacementOutput = Data()
        connection.mountTerminalRenderer(outgoing, output: { _ in }, gridChange: { _, _ in })
        XCTAssertTrue(connection.hasPresentedTerminalOutput)

        XCTAssertTrue(connection.unmountTerminalRenderer(outgoing))
        connection.mountTerminalRenderer(replacement,
            output: { replacementOutput.append($0) }, gridChange: { _, _ in })
        let bytes = Data("replacement".utf8)
        connection.receiveServerTerminalOutputForTesting(bytes)
        try await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(replacementOutput, bytes)
        XCTAssertTrue(connection.isTerminalRendererOwner(replacement))
        XCTAssertTrue(connection.hasPresentedTerminalOutput)
    }

    @MainActor
    func testReplacementWithoutOutputDoesNotInheritTheDetachedScreen() async {
        let connection = RemoteSessionConnection.demoTerminal()
        let outgoing = NSObject()
        let replacement = NSObject()
        connection.mountTerminalRenderer(outgoing, output: { _ in }, gridChange: { _, _ in })
        XCTAssertTrue(connection.hasPresentedTerminalOutput)

        XCTAssertTrue(connection.unmountTerminalRenderer(outgoing))
        connection.mountTerminalRenderer(replacement, output: { _ in }, gridChange: { _, _ in })
        let cleared = await Self.eventually { !connection.hasPresentedTerminalOutput }

        XCTAssertTrue(cleared, "A new renderer has no previous screen until it receives bytes")
        XCTAssertTrue(connection.isTerminalRendererOwner(replacement))
    }

    /// `updateUIView` runs for every published change on the connection, and reinstalling an
    /// identical palette clears SwiftTerm's attribute caches and marks the whole screen dirty —
    /// a cold whole-grid repaint per presence or status tick, growing with cell count as the
    /// font shrinks.
    @MainActor
    func testReapplyingAnUnchangedThemeDoesNotRepaintTheWholeScreen() {
        let view = RemoteTerminalView(
            frame: CGRect(x: 0, y: 0, width: 393, height: 720),
            font: UIFont.monospacedSystemFont(ofSize: 9, weight: .regular)
        )
        TerminalViewRepresentable.apply(Self.theme(background: "#101010"), to: view)
        XCTAssertEqual(view.themeApplicationCount, 1)
        XCTAssertEqual(view.nativeBackgroundColor,
            TerminalViewRepresentable.backgroundColor(for: Self.theme(background: "#101010")))

        TerminalViewRepresentable.apply(Self.theme(background: "#101010"), to: view)

        XCTAssertEqual(
            view.themeApplicationCount,
            1,
            "An unchanged theme must not invalidate a single row"
        )

        TerminalViewRepresentable.apply(Self.theme(background: "#202020"), to: view)

        XCTAssertEqual(
            view.themeApplicationCount,
            2,
            "A changed theme still repaints"
        )
    }

    @MainActor
    func testTheFallbackThemeIsAppliedOnceNotPerUpdate() {
        let view = RemoteTerminalView(
            frame: CGRect(x: 0, y: 0, width: 393, height: 720),
            font: UIFont.monospacedSystemFont(ofSize: 9, weight: .regular)
        )
        TerminalViewRepresentable.apply(nil, to: view)
        XCTAssertEqual(view.themeApplicationCount, 1)
        XCTAssertEqual(view.nativeBackgroundColor, TerminalViewRepresentable.backgroundColor(for: nil),
            "The action pills and terminal must share the same fallback ground")

        TerminalViewRepresentable.apply(nil, to: view)

        XCTAssertEqual(view.themeApplicationCount, 1)
    }

    /// A paste prompt or Control Center resigns active without the socket ever dropping: the
    /// lock goes on (the switcher card is softened) and comes off the moment the app is back,
    /// with no reconnect and no replay.
    @MainActor
    func testAPromptThatNeverBackgroundsReleasesTheLockAtOnce() async {
        let connection = await Self.presentedConnection()
        connection.noteResigningActive()
        XCTAssertTrue(connection.isAwaitingResume)

        connection.resumeAfterActivation(now: Date())

        XCTAssertFalse(connection.isAwaitingResume)
        XCTAssertFalse(connection.holdsPreviousScreen)
        XCTAssertEqual(connection.phase, .connected)
    }

    /// A long background has almost certainly cost the socket on the Mac's side: the return
    /// reconnects outright, keeping the last screen on display until the replay has arrived —
    /// the held reset and replay reach the terminal as one ordered delivery, and the lock is
    /// released behind them.
    @MainActor
    func testALongBackgroundReconnectsOutrightKeepingTheScreen() async {
        let connection = await Self.presentedConnection()
        var deliveries: [Data] = []
        connection.onTerminalOutput = { deliveries.append($0) }
        let left = Date(timeIntervalSince1970: 1_800_000_000)
        connection.noteResigningActive()
        connection.noteEnteringBackground(at: left)
        XCTAssertTrue(connection.isAwaitingResume)

        connection.resumeAfterActivation(now: left.addingTimeInterval(120))

        let replayArrived = await Self.eventually {
            !deliveries.isEmpty
                && connection.phase == .connected
                && !connection.isTerminalHydrating
                && !connection.holdsPreviousScreen
                && !connection.isAwaitingResume
        }
        XCTAssertTrue(replayArrived)
        // The held frame first, opening with the reset; what the Mac paints after the viewport
        // — the demo's whole seed, a real Mac's post-resize repaint — is live output behind it.
        XCTAssertFalse(deliveries.isEmpty, "the reconnect reached the terminal")
        XCTAssertEqual(deliveries.first?.prefix(2), Data([0x1b, 0x63]), "behind one reset")
        XCTAssertGreaterThan(deliveries.reduce(0) { $0 + $1.count }, 2, "and a screen followed")
        XCTAssertEqual(connection.phase, .connected)
        XCTAssertFalse(connection.isTerminalHydrating)
        XCTAssertFalse(connection.holdsPreviousScreen)
        XCTAssertFalse(connection.isAwaitingResume, "released once the replay was in")
    }

    /// A short background asks the socket before replacing anything. The demo Mac has no socket
    /// to ask, so the lock is released as the answer nothing could change; a real socket is
    /// pinged with a one-second deadline.
    @MainActor
    func testAShortBackgroundReplaysNothingOnItsOwn() async {
        let connection = await Self.presentedConnection()
        var deliveries: [Data] = []
        connection.onTerminalOutput = { deliveries.append($0) }
        let left = Date(timeIntervalSince1970: 1_800_000_000)
        connection.noteResigningActive()
        connection.noteEnteringBackground(at: left)

        connection.resumeAfterActivation(now: left.addingTimeInterval(5))

        XCTAssertTrue(deliveries.isEmpty, "no replay for a background this short")
        XCTAssertEqual(connection.phase, .connected)
        XCTAssertFalse(connection.holdsPreviousScreen)
    }

    // MARK: - Private Methods

    /// A connection that has shown a screen: connected, hydrated, with a renderer attached.
    @MainActor
    private static func presentedConnection() async -> RemoteSessionConnection {
        let connection = demoConnection(hydrationQuietDelay: .seconds(2))
        connection.onTerminalOutput = { _ in }
        connection.connect()
        connection.updateTerminalViewport(
            cols: Fixture.entryGrid.cols,
            rows: Fixture.entryGrid.rows
        )
        let presented = await eventually {
            connection.phase == .connected
                && !connection.isTerminalHydrating
                && connection.hasPresentedTerminalOutput
        }
        XCTAssertTrue(presented, "the demo opening must reach a mounted renderer")
        return connection
    }

    @MainActor
    private static func demoConnection(
        hydrationQuietDelay: Duration = .milliseconds(500)
    ) -> RemoteSessionConnection {
        let session = RemoteSessionSummaryDTO(
            id: "0e6f7d1c-5716-470b-933c-d68310644b4f",
            title: "Claude Code · AnotherTerminal",
            agentKind: "claude",
            surface: .terminal,
            state: .idle,
            projectName: "AnotherTerminal"
        )
        let link = RemoteConnectionLink(string: "https://demo.threading.invalid/#terminal-lease")!
        return RemoteSessionConnection(
            session: session,
            client: RemoteClient(link: link),
            viewportSettleDelay: Fixture.settleDelay,
            terminalHydrationQuietDelay: hydrationQuietDelay,
            terminalHydrationMaximumDelay: .seconds(2)
        )
    }

    @MainActor
    private static func wireFixtureConnection(
        hydrationQuietDelay: Duration
    ) -> RemoteSessionConnection {
        let session = RemoteSessionSummaryDTO(
            id: "0e6f7d1c-5716-470b-933c-d68310644b4f",
            title: "Claude Code · AnotherTerminal",
            agentKind: "claude",
            surface: .terminal,
            state: .idle,
            projectName: "AnotherTerminal"
        )
        return RemoteSessionConnection(
            session: session,
            client: RemoteClient(
                link: RemoteConnectionLink(
                    string: "https://terminal-wire-fixture.invalid/#lease"
                )!
            ),
            viewportSettleDelay: Fixture.settleDelay,
            terminalHydrationQuietDelay: hydrationQuietDelay,
            terminalHydrationMaximumDelay: .seconds(2)
        )
    }

    @MainActor
    private static func eventually(
        attempts: Int = 200,
        condition: @escaping @MainActor () -> Bool
    ) async -> Bool {
        for _ in 0..<attempts {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    private static func theme(background: String) -> RemoteTerminalThemeDTO {
        RemoteTerminalThemeDTO(
            id: "lease-test",
            name: "Lease Test",
            foreground: "#e6e6e6",
            background: background,
            cursor: "#ffcc00",
            selection: "#334455",
            ansi: [
                "#000000", "#cc0000", "#00cc00", "#cccc00",
                "#0000cc", "#cc00cc", "#00cccc", "#cccccc",
                "#333333", "#ff3333", "#33ff33", "#ffff33",
                "#3333ff", "#ff33ff", "#33ffff", "#ffffff",
            ]
        )
    }

    private static func encoded<T: Encodable>(_ value: T) -> String {
        String(decoding: try! JSONEncoder().encode(value), as: UTF8.self)
    }
}

/// Reaches the actual single-tap gesture action, including its link/TUI/focus decision.
private final class EndedTerminalLinkTap: UITapGestureRecognizer {
    private let point: CGPoint

    init(column: Int, row: Int, on view: RemoteTerminalView) {
        point = CGPoint(x: (CGFloat(column) + 0.5) * view.cellSize.width,
                        y: (CGFloat(row) + 0.5) * view.cellSize.height)
        super.init(target: nil, action: nil)
        view.addGestureRecognizer(self)
    }

    override var state: UIGestureRecognizer.State {
        get { .ended }
        set { super.state = newValue }
    }

    override func location(in view: UIView?) -> CGPoint { point }
}
