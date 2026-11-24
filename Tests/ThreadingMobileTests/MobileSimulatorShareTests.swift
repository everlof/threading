import ThreadingRemoteKit
import UIKit
import XCTest
@testable import ThreadingMobile

/// The phone's half of simulator sharing: how a finger becomes taps and drags, where on the
/// picture it lands, what the socket's messages mean, and what the stage lets through.
final class MobileSimulatorTouchClassifierTests: XCTestCase {
    func testAQuickStillTouchIsOneTap() {
        var classifier = MobileSimulatorTouchClassifier()
        XCTAssertEqual(classifier.down(at: CGPoint(x: 100, y: 200)), [])
        XCTAssertEqual(classifier.move(to: CGPoint(x: 103, y: 202)), [], "a finger's wobble is not a drag")
        XCTAssertEqual(classifier.up(at: CGPoint(x: 104, y: 203)), [.tap(CGPoint(x: 100, y: 200))])
        XCTAssertFalse(classifier.isTracking)
    }

    func testMovingPastTheThresholdStartsAContinuousTouchWhereTheFingerLanded() {
        var classifier = MobileSimulatorTouchClassifier()
        _ = classifier.down(at: CGPoint(x: 100, y: 200))
        XCTAssertEqual(classifier.move(to: CGPoint(x: 100, y: 230)),
                       [.began(CGPoint(x: 100, y: 200)), .moved(CGPoint(x: 100, y: 230))])
        XCTAssertEqual(classifier.move(to: CGPoint(x: 100, y: 260)), [.moved(CGPoint(x: 100, y: 260))])
        XCTAssertEqual(classifier.up(at: CGPoint(x: 100, y: 280)), [.ended(CGPoint(x: 100, y: 280))])
    }

    func testAStillHoldBecomesALongPress() {
        var classifier = MobileSimulatorTouchClassifier()
        _ = classifier.down(at: CGPoint(x: 50, y: 50))
        XCTAssertEqual(classifier.holdElapsed(), [.began(CGPoint(x: 50, y: 50))])
        XCTAssertTrue(classifier.isStreaming)
        XCTAssertEqual(classifier.holdElapsed(), [], "the hold begins once")
        XCTAssertEqual(classifier.up(at: CGPoint(x: 50, y: 50)), [.ended(CGPoint(x: 50, y: 50))])
    }

    func testACancelledTouchLiftsOnlyWhatWasDown() {
        var classifier = MobileSimulatorTouchClassifier()
        _ = classifier.down(at: .zero)
        XCTAssertEqual(classifier.cancel(), [], "an undecided tap sends nothing")
        _ = classifier.down(at: .zero)
        _ = classifier.holdElapsed()
        XCTAssertEqual(classifier.cancel(), [.cancelled])
        XCTAssertEqual(classifier.up(at: .zero), [], "nothing is down any more")
    }

    func testADownWithoutAnUpEndsTheStreamFirst() {
        var classifier = MobileSimulatorTouchClassifier()
        _ = classifier.down(at: .zero)
        _ = classifier.holdElapsed()
        XCTAssertEqual(classifier.down(at: CGPoint(x: 10, y: 10)), [.cancelled])
    }
}

final class MobileSimulatorScreenGeometryTests: XCTestCase {
    func testThePictureIsFittedAndCentred() {
        let rect = MobileSimulatorScreenView.pictureRect(
            imageSize: CGSize(width: 1_000, height: 2_000),
            in: CGRect(x: 0, y: 0, width: 400, height: 1_000)
        )
        XCTAssertEqual(rect, CGRect(x: 0, y: 100, width: 400, height: 800))
    }

    func testPointsAreNormalizedFromTheTopLeftAndClamped() {
        let picture = CGRect(x: 0, y: 100, width: 400, height: 800)
        let middle = MobileSimulatorScreenView.normalized(CGPoint(x: 200, y: 500), in: picture)
        XCTAssertEqual(middle.0, 0.5, accuracy: 0.0001)
        XCTAssertEqual(middle.1, 0.5, accuracy: 0.0001)
        let outside = MobileSimulatorScreenView.normalized(CGPoint(x: -20, y: 950), in: picture)
        XCTAssertEqual(outside.0, 0)
        XCTAssertEqual(outside.1, 1)
    }
}

@MainActor
final class MobileSimulatorConnectionTests: XCTestCase {
    func testStateAndRefusalsAreReadAndEverythingElseIgnored() throws {
        let state = RemoteSimulatorStateDTO(
            deviceID: "A", deviceName: "iPhone 17 Pro", access: .control, status: .paused, reason: .deviceBusy
        )
        let stateText = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        XCTAssertEqual(MobileSimulatorConnection.decodeEvent(stateText), .state(state))

        let refusal = String(
            decoding: try JSONEncoder().encode(RemoteSimulatorRefusedDTO(refusal: .touchHeld)),
            as: UTF8.self
        )
        XCTAssertEqual(MobileSimulatorConnection.decodeEvent(refusal), .refused(.touchHeld))
        XCTAssertEqual(MobileSimulatorConnection.decodeEvent(#"{"type":"somethingNewer"}"#), .ignored)
        XCTAssertEqual(MobileSimulatorConnection.decodeEvent("not json"), .ignored)
    }

    func testAFrameIsDecodedWithItsSequence() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 16))
        let jpeg = try XCTUnwrap(renderer.image { context in
            UIColor.systemPurple.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 16))
        }.jpegData(compressionQuality: 0.8))
        let frame = RemoteSimulatorFrame(tag: .jpeg, sequence: 41, payload: jpeg)
        let decoded = try XCTUnwrap(MobileSimulatorConnection.decodeFrame(frame.encoded))
        XCTAssertEqual(decoded.sequence, 41)
        XCTAssertNotNil(decoded.image)

        let corrupt = RemoteSimulatorFrame(tag: .jpeg, sequence: 42, payload: Data([1, 2, 3]))
        let unreadable = try XCTUnwrap(MobileSimulatorConnection.decodeFrame(corrupt.encoded))
        XCTAssertEqual(unreadable.sequence, 42, "an unreadable picture is still acknowledged")
        XCTAssertNil(unreadable.image)
        XCTAssertNil(MobileSimulatorConnection.decodeFrame(Data([7, 0, 0, 0, 1, 9])))
    }

    func testAnEndingTheMacMeantIsNotRetried() {
        for code in [4001, 4003, 4004, 4010] {
            XCTAssertTrue(MobileSimulatorConnection.closeEndsViewer(URLSessionWebSocketTask.CloseCode(rawValue: code)!))
        }
        XCTAssertFalse(MobileSimulatorConnection.closeEndsViewer(.abnormalClosure))
        XCTAssertFalse(MobileSimulatorConnection.closeEndsViewer(.goingAway))
    }

    func testReconnectingBacksOffAndStaysBounded() {
        XCTAssertEqual(MobileSimulatorConnectionDefaults.reconnectDelay(afterFailures: 1), 1)
        XCTAssertEqual(MobileSimulatorConnectionDefaults.reconnectDelay(afterFailures: 2), 2)
        XCTAssertEqual(MobileSimulatorConnectionDefaults.reconnectDelay(afterFailures: 3), 4)
        XCTAssertEqual(MobileSimulatorConnectionDefaults.reconnectDelay(afterFailures: 30),
                       MobileSimulatorConnectionDefaults.maximumReconnectDelay)
    }
}

@MainActor
final class MobileSimulatorStageModelTests: XCTestCase {
    func testOnlyAControllingLiveStageForwardsTouches() {
        let model = MobileSimulatorStageModel(
            deviceName: "iPhone 17 Pro", macName: "MacBook Pro", access: .view, showsGestureHint: false
        )
        XCTAssertFalse(model.forwardsTouches, "connecting")
        model.apply(.init(deviceName: "iPhone 17 Pro", access: .view, phase: .live, touchHolder: .nobody))
        XCTAssertFalse(model.forwardsTouches, "watching only")
        model.apply(.init(deviceName: "iPhone 17 Pro", access: .control, phase: .live, touchHolder: .nobody))
        XCTAssertTrue(model.forwardsTouches)
        model.apply(.init(deviceName: "iPhone 17 Pro", access: .control, phase: .paused(.deviceBusy), touchHolder: .nobody))
        XCTAssertFalse(model.forwardsTouches, "a paused device takes no touches")
        model.apply(.init(deviceName: "iPhone 17 Pro", access: .unknown("drive"), phase: .live, touchHolder: .nobody))
        XCTAssertFalse(model.forwardsTouches, "a mode this build does not know is watched")
    }

    func testAnEndedStageHidesItsControls() {
        let model = MobileSimulatorStageModel(
            deviceName: "iPhone 17 Pro", macName: nil, access: .control, showsGestureHint: false
        )
        model.revealControls()
        XCTAssertTrue(model.showsControls)
        model.apply(.init(deviceName: "iPhone 17 Pro", access: .control, phase: .ended(.removed), touchHolder: .nobody))
        XCTAssertTrue(model.isEnded)
        XCTAssertFalse(model.showsControls)
    }

    func testARefusedTouchIsExplained() {
        let model = MobileSimulatorStageModel(
            deviceName: "iPhone 17 Pro", macName: nil, access: .control, showsGestureHint: false
        )
        model.flash(.touchHeld)
        XCTAssertEqual(model.notice, MobileSimulatorStageText.refusal(.touchHeld))
    }

    /// A cabled iPhone on the Mac is only watched: the stage never calls it a Simulator and never
    /// suggests allowing control on the Mac, since nothing there can.
    func testAnIPhoneStageSpeaksOfTheIPhone() {
        let model = MobileSimulatorStageModel(
            deviceName: "David’s 16 Pro", macName: nil, access: .view, isIPhone: true, showsGestureHint: false
        )
        model.flash(.deliveryFailed)
        XCTAssertEqual(model.notice, MobileL10n.string("You can only watch this iPhone"))
        XCTAssertEqual(MobileSimulatorStageText.ended(.removed, isIPhone: true),
                       MobileL10n.string("The iPhone was closed on the Mac."))
        XCTAssertEqual(MobileSimulatorStageText.paused(.deviceUnavailable, isIPhone: true),
                       MobileL10n.string("The iPhone isn’t connected to the Mac"))
        XCTAssertEqual(MobileSimulatorStageText.ended(.removed),
                       MobileL10n.string("The Simulator was closed on the Mac."))
    }

    func testAnOlderMacsDevicesAreSimulators() throws {
        let json = #"{"id":"AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA","name":"iPhone 17 Pro","access":"view"}"#
        let listed = try JSONDecoder().decode(RemoteSimulatorDTO.self, from: Data(json.utf8))
        XCTAssertNil(listed.kind)
        XCTAssertFalse(listed.isIPhone)
        let phone = RemoteSimulatorDTO(id: "iphone:00008140-000C208C1108801C", name: "David’s 16 Pro",
                                       access: .view, kind: .iPhone)
        XCTAssertTrue(try JSONDecoder().decode(RemoteSimulatorDTO.self, from: JSONEncoder().encode(phone)).isIPhone)
    }

    func testTheArrivalHintIsShownAFewTimesPerPhone() throws {
        let suite = "MobileSimulatorStageHints.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let hints = MobileSimulatorStageHints(defaults: defaults)
        let shown = (0..<5).map { _ in hints.takeArrivalHint() }
        XCTAssertEqual(shown, [true, true, true, false, false])
    }
}

@MainActor
final class MobileWorkspaceSimulatorActivityTests: XCTestCase {
    func testASimulatorChangeRefreshesTheWorkspaceWithoutAnUnreadHint() throws {
        let suite = "MobileWorkspaceSimulatorActivity.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let activity = MobileWorkspaceActivity(sessionID: "session", defaults: defaults)
        let before = activity.changeSequence
        activity.receive(RemoteWorkspaceChangedDTO(kind: .simulator, activityID: "ignored"))
        XCTAssertEqual(activity.changeSequence, before + 1)
        XCTAssertFalse(activity.hasUnseenBrowser)
        XCTAssertNil(activity.latestBrowserActivityID)
    }
}

/// The phone's video decoder, fed frames from the Mac's own encoder.
final class MobileSimulatorVideoDecoderTests: XCTestCase {
    // `SimulatorShareVideoEncoder` at a 128-pixel long side: a 64×128 picture of grey 0.3 as a
    // keyframe, then the same picture at grey 0.7 as a delta.
    private static let keyframe = Data(base64Encoded:
        "AgAWJ2QMFKwTFBAMEeBB5uAgICDwgEIQgAAEKO48sAAAAEsluABAAIV/tUBrn1XgJSqv+81rIlpwZgAD743QKOZ9UJA0lnG2Y8kizUWcP5X8uwl/22AAClF0mwABvRzIGDZvbGxtrnPTIez6wEA="
    )!
    private static let delta = Data(base64Encoded:
        "AAAALyHgAgASVnWFf6idAamff/xAmbe5s3vbzm9XFcwTrFZpIsny599Id0LzUEELIjHE"
    )!

    func testTheMacsKeyframeAndDeltaDecodeToTheirPictures() throws {
        let decoder = MobileSimulatorVideoDecoder()
        let first = decoder.decode(RemoteSimulatorFrame(tag: .h264Key, sequence: 1, payload: Self.keyframe))
        XCTAssertFalse(first.asksForKeyframe)
        let picture = try XCTUnwrap(first.image?.cgImage)
        XCTAssertEqual(picture.width, 64)
        XCTAssertEqual(picture.height, 128)
        XCTAssertEqual(try shade(of: picture), 0.3, accuracy: 0.05)

        let second = decoder.decode(RemoteSimulatorFrame(tag: .h264Delta, sequence: 2, payload: Self.delta))
        XCTAssertEqual(try shade(of: try XCTUnwrap(second.image?.cgImage)), 0.7, accuracy: 0.08)
    }

    func testADeltaWithoutItsKeyframeAsksOnceAndWaits() {
        let decoder = MobileSimulatorVideoDecoder()
        let delta = RemoteSimulatorFrame(tag: .h264Delta, sequence: 1, payload: Self.delta)
        let lost = decoder.decode(delta)
        XCTAssertNil(lost.image)
        XCTAssertTrue(lost.asksForKeyframe, "a delta with nothing to build on asks for a keyframe")
        for _ in 1..<MobileSimulatorVideoDecoder.reaskAfterSkippedFrames {
            XCTAssertEqual(decoder.decode(delta), .init(image: nil, asksForKeyframe: false),
                           "while waiting, deltas are skipped without asking again")
        }
        XCTAssertTrue(decoder.decode(delta).asksForKeyframe, "a keyframe slow to come is asked for again")

        XCTAssertNotNil(decoder.decode(RemoteSimulatorFrame(tag: .h264Key, sequence: 2, payload: Self.keyframe)).image)
        XCTAssertNotNil(decoder.decode(delta).image, "the keyframe gives the deltas something to build on")
    }

    func testAKeyframeThatCannotBeReadAsksForAnother() {
        let decoder = MobileSimulatorVideoDecoder()
        let output = decoder.decode(RemoteSimulatorFrame(tag: .h264Key, sequence: 1, payload: Data([1, 0, 1, 0x67])))
        XCTAssertNil(output.image)
        XCTAssertTrue(output.asksForKeyframe)
    }

    func testTheConnectionRoutesVideoThroughItsDecoderAndAsksForVideo() throws {
        let encoded = RemoteSimulatorFrame(tag: .h264Key, sequence: 5, payload: Self.keyframe).encoded
        let decoded = try XCTUnwrap(MobileSimulatorConnection.decodeFrame(encoded, video: MobileSimulatorVideoDecoder()))
        XCTAssertEqual(decoded.sequence, 5)
        XCTAssertNotNil(decoded.image)

        let undecoded = try XCTUnwrap(MobileSimulatorConnection.decodeFrame(encoded))
        XCTAssertEqual(undecoded.sequence, 5, "a frame with no decoder is still acknowledged")
        XCTAssertNil(undecoded.image)

        XCTAssertEqual(MobileSimulatorConnection.decodedCodecs, [.h264])
    }

    /// The grey at the centre of a picture.
    private func shade(of image: CGImage) throws -> Double {
        let data = try XCTUnwrap(image.dataProvider?.data)
        let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
        let offset = image.height / 2 * image.bytesPerRow + image.width / 2 * image.bitsPerPixel / 8
        return Double(bytes[offset + 1]) / 255
    }
}
