import CoreGraphics
import ThreadingRemoteKit
import ThreadingScreenKit
import XCTest
@testable import Threading

/// What every kind of shared screen promises the consumers that take its pictures. A new kind of
/// screen passes this before anything else is written against it: a consumer keeps a hidden tab
/// capturing and the last one to leave lets the device go, an arriving consumer gets the picture on
/// screen at once, pictures carry their times in order, closing the tab ends every consumer, a
/// screen that takes no input refuses every touch, and an agent's look takes one picture and
/// lets the device go.
///
/// It lives with Threading's tests while Threading is the only host. The kit is a static library
/// linked into the app, so a test product of its own linked into this hosted bundle would put a
/// second copy of the kit's types in the process.
@MainActor
protocol SharedScreenSourceFixture {
    associatedtype Source: SharedScreenSource
    /// A source whose device is ready, in a tab nobody is looking at.
    func makeHiddenSource() async throws -> Source
    /// Whether the source is taking pictures from its device.
    func isCapturing(_ source: Source) async -> Bool
    /// The device shows a new picture.
    func showNewPicture(on source: Source) async throws
    /// The tab closes.
    func close(_ source: Source)
}

@MainActor
enum SharedScreenSourceContract {
    static func verify<Fixture: SharedScreenSourceFixture>(
        _ fixture: Fixture,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        try await aConsumerKeepsAHiddenSourceCapturingUntilTheLastLeaves(fixture, file: file, line: line)
        try await anArrivingConsumerGetsThePictureOnScreenAtOnce(fixture, file: file, line: line)
        try await picturesCarryTheirTimesInOrder(fixture, file: file, line: line)
        try await closingTheTabEndsEveryConsumer(fixture, file: file, line: line)
        try await aScreenThatTakesNoInputRefusesEveryTouch(fixture, file: file, line: line)
        try await aLookTakesOnePictureAndLetsTheDeviceGo(fixture, file: file, line: line)
    }

    private static func aConsumerKeepsAHiddenSourceCapturingUntilTheLastLeaves<Fixture: SharedScreenSourceFixture>(
        _ fixture: Fixture, file: StaticString, line: UInt
    ) async throws {
        let source = try await fixture.makeHiddenSource()
        defer { fixture.close(source) }
        try await eventually("a hidden source with nobody taking its pictures stops capturing", file: file, line: line) {
            await !fixture.isCapturing(source)
        }
        let first = SharedScreenConsumerID()
        let second = SharedScreenConsumerID()
        source.addShareConsumer(first, consumer: RecordingScreenConsumer())
        source.addShareConsumer(second, consumer: RecordingScreenConsumer())
        try await eventually("a consumer keeps a hidden source capturing", file: file, line: line) {
            await fixture.isCapturing(source)
        }
        source.removeShareConsumer(first)
        try await Task.sleep(for: .milliseconds(100))
        let stillCapturing = await fixture.isCapturing(source)
        XCTAssertTrue(stillCapturing, "one consumer leaving does not let the device go while another stays",
                      file: file, line: line)
        source.removeShareConsumer(second)
        try await eventually("the last consumer leaving lets the device go", file: file, line: line) {
            await !fixture.isCapturing(source)
        }
    }

    private static func anArrivingConsumerGetsThePictureOnScreenAtOnce<Fixture: SharedScreenSourceFixture>(
        _ fixture: Fixture, file: StaticString, line: UInt
    ) async throws {
        let source = try await fixture.makeHiddenSource()
        defer { fixture.close(source) }
        let watching = RecordingScreenConsumer()
        source.addShareConsumer(SharedScreenConsumerID(), consumer: watching)
        let shown = watching.pictures.count
        try await fixture.showNewPicture(on: source)
        try await eventually("a picture reaches a consumer", file: file, line: line) {
            watching.pictures.count > shown
        }

        let arriving = RecordingScreenConsumer()
        source.addShareConsumer(SharedScreenConsumerID(), consumer: arriving)
        XCTAssertEqual(arriving.pictures.count, 1, "an arriving consumer does not wait for the screen to change",
                       file: file, line: line)
        XCTAssertEqual(arriving.pictures.first?.time, watching.pictures.last?.time,
                       "the picture on screen keeps the time it was shown", file: file, line: line)
    }

    private static func picturesCarryTheirTimesInOrder<Fixture: SharedScreenSourceFixture>(
        _ fixture: Fixture, file: StaticString, line: UInt
    ) async throws {
        let source = try await fixture.makeHiddenSource()
        defer { fixture.close(source) }
        let watching = RecordingScreenConsumer()
        source.addShareConsumer(SharedScreenConsumerID(), consumer: watching)
        let before = SharedScreenTime.now
        let shown = watching.pictures.count
        for count in 1...3 {
            try await fixture.showNewPicture(on: source)
            try await eventually("each new picture reaches the consumer", file: file, line: line) {
                watching.pictures.count >= shown + count
            }
        }
        let after = SharedScreenTime.now
        let times = watching.pictures.dropFirst(shown).map(\.time)
        XCTAssertEqual(times, times.sorted(), "pictures arrive in the order they were taken", file: file, line: line)
        XCTAssertTrue(times.allSatisfy { before <= $0 && $0 <= after },
                      "each time is on this Mac's uptime clock, between the picture's request and its arrival",
                      file: file, line: line)
    }

    private static func closingTheTabEndsEveryConsumer<Fixture: SharedScreenSourceFixture>(
        _ fixture: Fixture, file: StaticString, line: UInt
    ) async throws {
        let source = try await fixture.makeHiddenSource()
        let consumers = [RecordingScreenConsumer(), RecordingScreenConsumer()]
        consumers.forEach { source.addShareConsumer(SharedScreenConsumerID(), consumer: $0) }
        fixture.close(source)
        XCTAssertEqual(consumers.map(\.wentAway), [1, 1], "every consumer hears the tab close, once",
                       file: file, line: line)
    }

    private static func aScreenThatTakesNoInputRefusesEveryTouch<Fixture: SharedScreenSourceFixture>(
        _ fixture: Fixture, file: StaticString, line: UInt
    ) async throws {
        let source = try await fixture.makeHiddenSource()
        defer { fixture.close(source) }
        guard source.shareTraits.input == .none else { return }
        let viewer = SharedScreenConsumerID()
        source.addShareConsumer(viewer, consumer: RecordingScreenConsumer())
        var tap: SharedScreenInputOutcome?
        source.shareTap(at: CGPoint(x: 0.5, y: 0.5), from: viewer) { tap = $0 }
        try await eventually("a tap is answered", file: file, line: line) { tap != nil }
        XCTAssertEqual(tap, .refused(.viewOnly), file: file, line: line)
        XCTAssertEqual(source.shareTouch(.began, at: CGPoint(x: 0.5, y: 0.5), from: viewer), .refused(.viewOnly),
                       file: file, line: line)
        XCTAssertNil(source.shareTouchOwner, "nobody holds a finger on a screen that takes none", file: file, line: line)
    }

    /// An agent's look joins, takes one picture and leaves: a hidden source captures for it and
    /// lets the device go once it has its picture.
    private static func aLookTakesOnePictureAndLetsTheDeviceGo<Fixture: SharedScreenSourceFixture>(
        _ fixture: Fixture, file: StaticString, line: UInt
    ) async throws {
        let source = try await fixture.makeHiddenSource()
        defer { fixture.close(source) }
        let look = Task { await ScreenLook.take(of: source, settle: .milliseconds(200)) }
        try await eventually("a look keeps a hidden source capturing", file: file, line: line) {
            await fixture.isCapturing(source)
        }
        try await fixture.showNewPicture(on: source)
        let picture = try await look.value.get()
        XCTAssertGreaterThan(picture.pixelWidth, 0, file: file, line: line)
        try await eventually("the look leaving lets the device go", file: file, line: line) {
            await !fixture.isCapturing(source)
        }
    }

    private static func eventually(
        _ what: String,
        timeout: Duration = .seconds(3),
        file: StaticString,
        line: UInt,
        _ condition: @MainActor () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !(await condition()) {
            guard clock.now < deadline else { return XCTFail("Timed out: \(what).", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// A consumer that keeps what it was told.
@MainActor
final class RecordingScreenConsumer: SharedScreenConsumer {
    let shareRole: SharedScreenConsumerRole
    private(set) var pictures: [(image: CGImage, time: SharedScreenTime)] = []

    init(role: SharedScreenConsumerRole = .viewer) {
        shareRole = role
    }
    private(set) var changes = 0
    private(set) var wentAway = 0

    func shareSource(_ source: any SharedScreenSource, didShow image: CGImage, at time: SharedScreenTime) {
        pictures.append((image, time))
    }

    func shareSourceDidChange(_ source: any SharedScreenSource) { changes += 1 }

    func shareSourceDidGoAway(_ source: any SharedScreenSource) { wentAway += 1 }
}

/// The contract has to be able to fail: a source that keeps capturing after its last consumer, makes
/// an arriving one wait, and closes without a word breaks it.
@MainActor
final class SharedScreenSourceContractTests: XCTestCase {
    func testASourceThatBreaksItFails() async throws {
        let options = XCTExpectedFailure.Options()
        options.issueMatcher = { $0.type == .assertionFailure }
        XCTExpectFailure("a careless source breaks the contract", options: options)
        try await SharedScreenSourceContract.verify(CarelessScreenFixture())
    }
}

/// A source that only ever forwards pictures: it captures from the first consumer on and never
/// stops, gives an arriving consumer nothing, and lets its consumers go without telling them.
@MainActor
private final class CarelessScreen: SharedScreenSource {
    var shareScreenID: SharedScreenID? = .iPhone("00008140-000C208C1108801C")
    let shareScreenName = "iPhone"
    let shareRuntimeName: String? = nil
    let shareStatus: SharedScreenStatus = .live
    let shareTraits = SharedScreenTraits(input: .none)
    let shareTouchOwner: SharedScreenTouchOwner? = nil
    private(set) var isCapturing = false
    private var consumers: [SharedScreenConsumerID: any SharedScreenConsumer] = [:]

    func addShareConsumer(_ viewer: SharedScreenConsumerID, consumer: any SharedScreenConsumer) {
        consumers[viewer] = consumer
        isCapturing = true
    }

    func removeShareConsumer(_ viewer: SharedScreenConsumerID) {
        consumers[viewer] = nil
    }

    func shareTap(
        at point: CGPoint,
        from viewer: SharedScreenConsumerID,
        completion: @escaping @MainActor (SharedScreenInputOutcome) -> Void
    ) {
        completion(.accepted)
    }

    func shareTouch(
        _ phase: RemoteSimulatorTouchPhase,
        at point: CGPoint,
        from viewer: SharedScreenConsumerID
    ) -> SharedScreenInputOutcome {
        .accepted
    }

    func show() throws {
        let image = try picture(width: 8, height: 16, shade: 0.5)
        consumers.values.forEach { $0.shareSource(self, didShow: image, at: .now) }
    }

    func close() {
        consumers.removeAll()
    }
}

@MainActor
private struct CarelessScreenFixture: SharedScreenSourceFixture {
    func makeHiddenSource() async throws -> CarelessScreen { CarelessScreen() }
    func isCapturing(_ source: CarelessScreen) async -> Bool { source.isCapturing }
    func showNewPicture(on source: CarelessScreen) async throws { try source.show() }
    func close(_ source: CarelessScreen) { source.close() }
}

extension Array where Element == ThemedMenuEntry {
    /// The titles of the rows, in order, without separators or headers.
    var menuTitles: [String] {
        compactMap { entry in
            if case .item(let item) = entry { return item.title }
            return nil
        }
    }
}
