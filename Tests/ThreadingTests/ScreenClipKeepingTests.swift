import AVFoundation
import CoreGraphics
import ThreadingRemoteKit
import ThreadingScreenKit
import XCTest
@testable import Threading

/// The last 30 seconds as Threading keeps them: per tab and only while on, four at most, ended
/// with the tab, and sent to the chat as a movie, or a reason why not.
@MainActor
final class ScreenClipKeepingTests: XCTestCase {
    private var staged: [(movie: URL, name: String, session: SessionID)] = []
    private var chatTakesContext = true
    private var keeping: ScreenClipKeeping!
    private var copies: URL!

    override func setUp() async throws {
        staged = []
        chatTakesContext = true
        copies = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScreenClipKeepingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
        keeping = ScreenClipKeeping(destination: ScreenClipKeeping.Destination(
            canReceive: { [weak self] _ in self?.chatTakesContext ?? false },
            stage: { [weak self] movie, name, session in
                guard let self else { return false }
                // The movie's folder is gone once staging returns, as the attachment store's copy
                // would have been taken by then.
                let copy = self.copies.appendingPathComponent(movie.lastPathComponent)
                try? FileManager.default.copyItem(at: movie, to: copy)
                self.staged.append((copy, name, session))
                return true
            }
        ))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: copies)
    }

    func testATabKeepsItsLastSecondsAsARingUntilItIsTurnedOff() {
        let tab = ClipTestScreen()
        XCTAssertTrue(keeping.toggleKeeping(tab))
        XCTAssertTrue(keeping.isKeeping(tab))
        XCTAssertTrue(tab.consumers.summary.keepsLastMoments,
                      "the ring is one more consumer, so the screen keeps capturing while it is hidden")

        XCTAssertFalse(keeping.toggleKeeping(tab))
        XCTAssertFalse(keeping.isKeeping(tab))
        XCTAssertTrue(tab.consumers.isEmpty, "turning it off lets the screen go")
    }

    func testFourTabsKeepAtMostAndATabShowingNothingKeepsNothing() {
        let tabs = (0..<ScreenClipKeeping.maximumKeepers).map { _ in ClipTestScreen() }
        tabs.forEach { XCTAssertTrue(keeping.toggleKeeping($0)) }
        let fifth = ClipTestScreen()
        XCTAssertFalse(keeping.toggleKeeping(fifth))
        XCTAssertFalse(keeping.canStartKeeping(fifth))

        keeping.toggleKeeping(tabs[0])
        let empty = ClipTestScreen()
        empty.shareScreenID = nil
        XCTAssertFalse(keeping.toggleKeeping(empty), "a tab that shows no screen has nothing to keep")
        XCTAssertTrue(keeping.toggleKeeping(fifth), "a ring that stops makes room")
    }

    func testATabThatClosesTakesItsRingWithIt() {
        let tab = ClipTestScreen()
        keeping.toggleKeeping(tab)
        tab.consumers.goAway(from: tab)
        XCTAssertEqual(keeping.keeperCount, 0)
        XCTAssertFalse(keeping.isKeeping(tab))
    }

    func testSendingSaysWhyNothingWasSent() async throws {
        let tab = ClipTestScreen()
        let session = SessionID()
        var outcome = await keeping.sendLastSeconds(of: tab, to: session)
        XCTAssertEqual(outcome, .notKeeping)

        keeping.toggleKeeping(tab)
        outcome = await keeping.sendLastSeconds(of: tab, to: session)
        XCTAssertEqual(outcome, .nothingKeptYet)

        try tab.showMovingScreen(seconds: 1)
        chatTakesContext = false
        outcome = await keeping.sendLastSeconds(of: tab, to: session)
        XCTAssertEqual(outcome, .chatUnavailable)
        XCTAssertTrue(staged.isEmpty, "nothing is written for a chat that cannot take it")
        keeping.toggleKeeping(tab)
    }

    func testSendingStagesAMovieOfTheLastSecondsInTheChat() async throws {
        let tab = ClipTestScreen()
        let session = SessionID()
        keeping.toggleKeeping(tab)
        try tab.showMovingScreen(seconds: 2)

        let outcome = await keeping.sendLastSeconds(of: tab, to: session)

        XCTAssertEqual(outcome, .sent)
        let sent = try XCTUnwrap(staged.first)
        XCTAssertEqual(sent.session, session)
        XCTAssertEqual(sent.name, tab.shareScreenName)
        XCTAssertTrue(sent.movie.lastPathComponent.hasPrefix("iPhone 17 Pro last 30 seconds "))
        XCTAssertEqual(sent.movie.pathExtension, "mp4")
        let asset = AVURLAsset(url: sent.movie)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)
        let duration = try await asset.load(.duration)
        XCTAssertGreaterThan(duration.seconds, 1.9, "the movie holds the seconds the screen showed")
        keeping.toggleKeeping(tab)
    }

    func testEveryKindOfScreenSaysTheSameWords() {
        XCTAssertEqual(SharedScreenStatusWords.parts(for: SharedScreenConsumerSummary()), [])
        XCTAssertEqual(SharedScreenStatusWords.parts(for: SharedScreenConsumerSummary(viewers: 2)), ["Shown on iPhone"])
        XCTAssertEqual(
            SharedScreenStatusWords.parts(for: SharedScreenConsumerSummary(viewers: 1, keepsLastMoments: true),
                                          viewerHoldsFinger: true),
            ["iPhone is touching", "Keeping the last 30 seconds"]
        )
    }
}

/// A screen that keeps its consumers the way the panes do.
@MainActor
private final class ClipTestScreen: SharedScreenSource {
    var shareScreenID: SharedScreenID? = .simulator("AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")
    let shareScreenName = "iPhone 17 Pro"
    let shareRuntimeName: String? = nil
    let shareStatus: SharedScreenStatus = .live
    let shareTraits = SharedScreenTraits(input: .oneFinger)
    let shareTouchOwner: SharedScreenTouchOwner? = nil
    var consumers = SharedScreenConsumers()

    func addShareConsumer(_ id: SharedScreenConsumerID, consumer: any SharedScreenConsumer) {
        consumers.add(consumer, as: id)
    }

    func removeShareConsumer(_ id: SharedScreenConsumerID) {
        consumers.remove(id)
    }

    func shareTap(
        at point: CGPoint,
        from viewer: SharedScreenConsumerID,
        completion: @escaping @MainActor (SharedScreenInputOutcome) -> Void
    ) {
        completion(.ignored)
    }

    func shareTouch(
        _ phase: RemoteSimulatorTouchPhase,
        at point: CGPoint,
        from viewer: SharedScreenConsumerID
    ) -> SharedScreenInputOutcome {
        .ignored
    }

    /// Thirty pictures a second of a changing grey, on a clock that starts now.
    func showMovingScreen(seconds: Int) throws {
        let start = SharedScreenTime.now.uptimeNanoseconds
        for index in 0..<(seconds * 30) {
            let time = SharedScreenTime(uptimeNanoseconds: start + UInt64(index) * 33_400_000)
            consumers.show(try picture(width: 64, height: 128, shade: CGFloat(index % 20) / 20), at: time, from: self)
        }
    }
}
