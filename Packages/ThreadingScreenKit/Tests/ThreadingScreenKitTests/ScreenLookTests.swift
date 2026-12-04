import CoreGraphics
import ImageIO
import ThreadingRemoteKit
import XCTest
@testable import ThreadingScreenKit

@MainActor
final class ScreenLookTests: XCTestCase {
    func testALookTakesThePictureOnScreenAtOnceAndLeaves() async throws {
        let screen = LookedAtScreen()
        let shownAt = SharedScreenTime.now
        screen.onScreen = (try picture(width: 300, height: 600, shade: 0.5), shownAt)

        let taken = try await ScreenLook.take(of: screen, settle: .seconds(60)).get()

        XCTAssertEqual(taken.time, shownAt, "A picture shown as the look began needs no wait")
        XCTAssertEqual([taken.pixelWidth, taken.pixelHeight], [300, 600])
        XCTAssertEqual(screen.joinedRoles, [.look])
        XCTAssertTrue(screen.consumers.isEmpty, "A look leaves as soon as it has its picture")
        let decoded = try XCTUnwrap(CGImageSourceCreateWithData(taken.jpeg as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(decoded) as String?, "public.jpeg")
    }

    /// A hidden tab has no picture until the look starts it capturing.
    func testALookWaitsForTheFirstPictureOfAScreenThatHasNoneYet() async throws {
        let screen = LookedAtScreen()
        let look = Task { await ScreenLook.take(of: screen) }
        await screen.waitForAConsumer()

        let first = SharedScreenTime.now
        screen.consumers.show(try picture(width: 64, height: 128, shade: 0.2), at: first, from: screen)
        screen.consumers.show(try picture(width: 64, height: 128, shade: 0.8), at: .now, from: screen)

        let taken = try await look.value.get()
        XCTAssertEqual(taken.time, first, "The first picture is the look's")
        XCTAssertTrue(screen.consumers.isEmpty)
    }

    /// A tab that stopped capturing hands over its last picture; the look waits for the screen as
    /// it is now.
    func testAnOldPictureIsHeldWhileANewerOneIsAwaited() async throws {
        let screen = LookedAtScreen()
        screen.onScreen = (try picture(width: 64, height: 128, shade: 0.1), SharedScreenTime(uptimeNanoseconds: 42))
        let look = Task { await ScreenLook.take(of: screen, settle: .seconds(60)) }
        await screen.waitForAConsumer()

        let now = SharedScreenTime.now
        screen.consumers.show(try picture(width: 64, height: 128, shade: 0.9), at: now, from: screen)

        let taken = try await look.value.get()
        XCTAssertEqual(taken.time, now)
    }

    /// A still screen shows nothing newer, so the older picture is the screen as it is.
    func testAnOldPictureIsTheLooksWhenNothingNewerComes() async throws {
        let screen = LookedAtScreen()
        screen.onScreen = (try picture(width: 64, height: 128, shade: 0.1), SharedScreenTime(uptimeNanoseconds: 42))

        let taken = try await ScreenLook.take(of: screen, settle: .milliseconds(50)).get()

        XCTAssertEqual(taken.time, SharedScreenTime(uptimeNanoseconds: 42), "Its time says how old it is")
        XCTAssertTrue(screen.consumers.isEmpty)
    }

    func testALookScalesAPhoneScreenToTheLongSideAModelReads() async throws {
        let screen = LookedAtScreen()
        screen.onScreen = (try picture(width: 1_179, height: 2_556, shade: 0.4), .now)

        let taken = try await ScreenLook.take(of: screen, settle: .seconds(60)).get()

        XCTAssertEqual(taken.pixelHeight, ScreenLook.maximumLongSide)
        XCTAssertEqual(taken.pixelWidth, 723)
        let decoded = try XCTUnwrap(CGImageSourceCreateWithData(taken.jpeg as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(decoded, 0, nil))
        XCTAssertEqual([image.width, image.height], [723, ScreenLook.maximumLongSide])
    }

    func testALookThatGetsNoPictureGivesUpAndLeaves() async {
        let screen = LookedAtScreen()

        let result = await ScreenLook.take(of: screen, timeout: .milliseconds(50))

        XCTAssertEqual(result, .failure(.noPicture))
        XCTAssertTrue(screen.consumers.isEmpty, "A look that gave up leaves, so a hidden tab stops capturing")
    }

    func testALookAtATabThatClosesSaysSo() async {
        let screen = LookedAtScreen()
        let look = Task { await ScreenLook.take(of: screen) }
        await screen.waitForAConsumer()

        screen.consumers.goAway(from: screen)

        let result = await look.value
        XCTAssertEqual(result, .failure(.wentAway))
    }

    /// A look is gone before the tab's row could say anything about it.
    func testALookIsNotCountedInTheTabsSummary() {
        var consumers = SharedScreenConsumers()
        consumers.add(RoleOnlyConsumer(role: .look), as: SharedScreenConsumerID())

        XCTAssertEqual(consumers.summary, SharedScreenConsumerSummary())
        XCTAssertFalse(consumers.isEmpty, "While it waits, a look is demand like any consumer")
    }

    func testAScreenIsMadeForTheWorkUnlessItSaysItIsPersonal() {
        XCTAssertFalse(SharedScreenTraits(input: .oneFinger).isPersonal)
        XCTAssertTrue(SharedScreenTraits(input: .none, isPersonal: true).isPersonal)
    }
}

/// A screen that shows a joining consumer the picture already on it, the way the panes do.
@MainActor
private final class LookedAtScreen: SharedScreenSource {
    let shareScreenID: SharedScreenID? = .iPhone("00008140-000A1B2C3D4E5F60")
    let shareScreenName = "Test iPhone"
    let shareRuntimeName: String? = nil
    let shareStatus: SharedScreenStatus = .live
    let shareTraits = SharedScreenTraits(input: .none, isPersonal: true)
    let shareTouchOwner: SharedScreenTouchOwner? = nil
    var consumers = SharedScreenConsumers()
    var onScreen: (image: CGImage, time: SharedScreenTime)?
    private(set) var joinedRoles: [SharedScreenConsumerRole] = []

    func addShareConsumer(_ id: SharedScreenConsumerID, consumer: any SharedScreenConsumer) {
        consumers.add(consumer, as: id)
        joinedRoles.append(consumer.shareRole)
        if let onScreen { consumer.shareSource(self, didShow: onScreen.image, at: onScreen.time) }
    }

    func removeShareConsumer(_ id: SharedScreenConsumerID) {
        consumers.remove(id)
    }

    func shareTap(
        at point: CGPoint,
        from viewer: SharedScreenConsumerID,
        completion: @escaping @MainActor (SharedScreenInputOutcome) -> Void
    ) {
        completion(.refused(.viewOnly))
    }

    func shareTouch(
        _ phase: RemoteSimulatorTouchPhase,
        at point: CGPoint,
        from viewer: SharedScreenConsumerID
    ) -> SharedScreenInputOutcome {
        .refused(.viewOnly)
    }

    /// Lets a look that was started on the main actor reach the point where it has joined.
    func waitForAConsumer() async {
        for _ in 0..<1_000 where consumers.isEmpty {
            await Task.yield()
        }
    }
}

@MainActor
private final class RoleOnlyConsumer: SharedScreenConsumer {
    let shareRole: SharedScreenConsumerRole

    init(role: SharedScreenConsumerRole) {
        shareRole = role
    }

    func shareSource(_ source: any SharedScreenSource, didShow image: CGImage, at time: SharedScreenTime) {}
    func shareSourceDidChange(_ source: any SharedScreenSource) {}
    func shareSourceDidGoAway(_ source: any SharedScreenSource) {}
}
