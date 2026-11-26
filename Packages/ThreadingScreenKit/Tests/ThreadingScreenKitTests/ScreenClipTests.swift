import AVFoundation
import CoreGraphics
import CoreMedia
import ThreadingRemoteKit
import XCTest
@testable import ThreadingScreenKit

/// The last thirty seconds: a ring of whole groups of pictures, bounded by time and bytes, filled
/// by a recorder with a keyframe every two seconds, and written to a movie sample for sample.
final class ScreenClipRingTests: XCTestCase {
    private let second: UInt64 = 1_000_000_000
    private let base: UInt64 = 1_000 * 1_000_000_000

    func testTheRingKeepsWholeGroupsThatCoverTheTime() throws {
        var ring = ScreenClipRing(duration: .seconds(10), maximumBytes: .max)
        appendGroups(every: 2, through: 20, to: &ring)

        let clip = try XCTUnwrap(ring.clip(endingAt: at(20)))
        XCTAssertTrue(try XCTUnwrap(clip.frames.first).isKeyframe, "a clip starts at a keyframe")
        XCTAssertEqual(clip.start, at(10), "the newest group that still covers ten seconds is the first kept")
        XCTAssertEqual(clip.end, at(20))
    }

    func testAClipCutLaterStartsLaterButNeverInsideAGroup() throws {
        var ring = ScreenClipRing(duration: .seconds(10), maximumBytes: .max)
        appendGroups(every: 2, through: 20, to: &ring)

        let clip = try XCTUnwrap(ring.clip(endingAt: at(23)))
        XCTAssertEqual(clip.start, at(12))
        XCTAssertEqual(clip.end, at(23), "the last picture lasts until the clip is cut")
    }

    func testTheOldestGroupGoesFirstWhenTheBytesRunOver() throws {
        var ring = ScreenClipRing(duration: .seconds(60), maximumBytes: 1_000)
        for index in 0..<6 {
            ring.append(keyframe(at: at(UInt64(index) * 2), bytes: 300))
        }
        XCTAssertLessThanOrEqual(ring.byteCount, 1_000)
        XCTAssertEqual(try XCTUnwrap(ring.clip(endingAt: at(10))).start, at(6), "the newest groups that fit stay")
    }

    func testADeltaWithNothingToBuildOnIsDropped() {
        var ring = ScreenClipRing(duration: .seconds(10), maximumBytes: .max)
        ring.append(ScreenClipFrame(isKeyframe: false, payload: Data([1, 2, 3]), time: at(0)))
        XCTAssertTrue(ring.isEmpty)
        XCTAssertNil(ring.clip(endingAt: at(1)))
    }

    func testANewStreamStartsTheRingOver() throws {
        var ring = ScreenClipRing(duration: .seconds(10), maximumBytes: .max)
        appendGroups(every: 2, through: 6, to: &ring)
        ring.append(keyframe(at: at(7), bytes: 50, parameterSets: [Data([9, 9, 9])]))

        let clip = try XCTUnwrap(ring.clip(endingAt: at(8)))
        XCTAssertEqual(clip.start, at(7), "a clip is one stream; a rotation starts a new one")
        XCTAssertEqual(clip.frames.count, 1)
    }

    // MARK: Helpers

    private func at(_ seconds: UInt64) -> SharedScreenTime {
        SharedScreenTime(uptimeNanoseconds: base + seconds * second)
    }

    /// A keyframe every `every` seconds from zero through `last`, each followed by a delta a second
    /// later.
    private func appendGroups(every: UInt64, through last: UInt64, to ring: inout ScreenClipRing) {
        for start in stride(from: UInt64(0), through: last, by: Int(every)) {
            ring.append(keyframe(at: at(start), bytes: 100))
            if start + 1 <= last {
                ring.append(ScreenClipFrame(isKeyframe: false, payload: Data(count: 20), time: at(start + 1)))
            }
        }
    }

    private func keyframe(at time: SharedScreenTime, bytes: Int, parameterSets: [Data] = [Data([1, 2, 3])]) -> ScreenClipFrame {
        let payload = RemoteSimulatorVideoKeyframe(parameterSets: parameterSets, sample: Data(count: bytes)).payload!
        return ScreenClipFrame(isKeyframe: true, payload: payload, time: time)
    }
}

final class ScreenClipRecorderTests: XCTestCase {
    private let base: UInt64 = 2_000 * 1_000_000_000
    private let frameInterval: UInt64 = 33_400_000

    func testAKeyframeEveryTwoSecondsOfTheScreensTime() async throws {
        let recorder = ScreenClipRecorder()
        let times = try offerMovingScreen(to: recorder, seconds: 5)

        let clip = try await XCTUnwrapAsync(await recorder.clip(endingAt: times.last!))
        let keyframes = clip.frames.filter(\.isKeyframe).map { ($0.time.uptimeNanoseconds - base) / 1_000_000_000 }
        XCTAssertTrue(clip.frames.first!.isKeyframe)
        XCTAssertEqual(keyframes, [0, 2, 4], "a keyframe every two seconds, by the screen's own clock")
        XCTAssertEqual(clip.frames.count, times.count, "a moving screen keeps every picture at thirty a second")
    }

    func testAStillScreenCostsAKeyframeEveryTwoSeconds() async throws {
        let recorder = ScreenClipRecorder()
        let still = try picture(width: 64, height: 128, shade: 0.3)
        var time = base
        for _ in 0..<150 {
            recorder.offer(still, at: SharedScreenTime(uptimeNanoseconds: time))
            time += frameInterval
        }
        let clip = try await XCTUnwrapAsync(await recorder.clip(endingAt: SharedScreenTime(uptimeNanoseconds: time)))
        XCTAssertEqual(clip.frames.filter(\.isKeyframe).count, 3)
        XCTAssertLessThan(clip.frames.count, 15, "after a keyframe and its settle frames, a still screen costs nothing")
    }

    func testPicturesFasterThanThirtyASecondKeepTheNewest() async throws {
        let recorder = ScreenClipRecorder()
        for index in 0..<10 {
            let shade = CGFloat(index) / 10
            recorder.offer(try picture(width: 64, height: 128, shade: shade),
                           at: SharedScreenTime(uptimeNanoseconds: base + UInt64(index) * 1_000_000))
        }
        try await Task.sleep(for: .milliseconds(150))
        let clip = try await XCTUnwrapAsync(await recorder.clip(endingAt: SharedScreenTime(uptimeNanoseconds: base + 1_000_000_000)))
        XCTAssertEqual(clip.frames.count, 2, "the first picture, then the newest once the interval passed")
        XCTAssertEqual(clip.frames.last?.time, SharedScreenTime(uptimeNanoseconds: base + 9_000_000))
    }

    func testResetForgetsEverything() async throws {
        let recorder = ScreenClipRecorder()
        let times = try offerMovingScreen(to: recorder, seconds: 1)
        recorder.reset()
        let clip = await recorder.clip(endingAt: times.last!)
        XCTAssertNil(clip)
    }

    func testOverItsBytesTheRingKeepsOnlyTheNewestGroup() async throws {
        let recorder = ScreenClipRecorder(maximumBytes: 16 * 1_024)
        let times = try offerMovingScreen(to: recorder, seconds: 4, noisy: true)
        let clip = try await XCTUnwrapAsync(await recorder.clip(endingAt: times.last!))
        XCTAssertEqual(clip.frames.filter(\.isKeyframe).count, 1,
                       "a screen too busy for the bytes keeps only the group it is in")
        // The encoder may start a group of its own on noise, so the group is at least as new as
        // the last one asked for.
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(clip.start), SharedScreenTime(uptimeNanoseconds: base + 60 * frameInterval))
        XCTAssertEqual(recorder.byteCountForTesting(), clip.byteCount)
    }

    // MARK: Helpers

    /// Thirty pictures a second, each of a different grey, for `seconds` of the screen's time.
    @discardableResult
    private func offerMovingScreen(to recorder: ScreenClipRecorder, seconds: Int, noisy: Bool = false) throws -> [SharedScreenTime] {
        var times: [SharedScreenTime] = []
        for index in 0..<(seconds * 30) {
            let time = SharedScreenTime(uptimeNanoseconds: base + UInt64(index) * frameInterval)
            let image = noisy
                ? try noise(width: 160, height: 320, seed: index)
                : try picture(width: 64, height: 128, shade: CGFloat(index % 20) / 20)
            recorder.offer(image, at: time)
            times.append(time)
        }
        return times
    }
}

final class ScreenClipWriterTests: XCTestCase {
    func testAClipIsWrittenSampleForSampleAtItsTimes() async throws {
        let recorder = ScreenClipRecorder()
        let base: UInt64 = 3_000 * 1_000_000_000
        for index in 0..<90 {
            recorder.offer(try picture(width: 64, height: 128, shade: CGFloat(index % 20) / 20),
                           at: SharedScreenTime(uptimeNanoseconds: base + UInt64(index) * 33_400_000))
        }
        let end = SharedScreenTime(uptimeNanoseconds: base + 3_500_000_000)
        let clip = try await XCTUnwrapAsync(await recorder.clip(endingAt: end))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScreenClipWriterTests-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }

        try await ScreenClipWriter.write(clip, to: url)

        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 3.5, accuracy: 0.001, "the movie lasts until the clip was cut")
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let formats = try await track.load(.formatDescriptions)
        XCTAssertEqual(formats.first.map(CMFormatDescriptionGetMediaSubType), kCMVideoCodecType_H264)

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var samples: [(data: Data, time: CMTime, isSync: Bool)] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            var data = Data(count: CMBlockBufferGetDataLength(block))
            data.withUnsafeMutableBytes { bytes in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: bytes.baseAddress!)
            }
            samples.append((data, CMSampleBufferGetPresentationTimeStamp(sample), isSync(sample)))
        }

        XCTAssertEqual(samples.count, clip.frames.count, "one sample for every picture kept")
        let firstKeyframe = try XCTUnwrap(RemoteSimulatorVideoKeyframe(payload: clip.frames[0].payload))
        XCTAssertEqual(samples.first?.data, firstKeyframe.sample, "the picture goes in as it was encoded")
        XCTAssertEqual(samples.dropFirst().first?.data, clip.frames[1].payload)
        let start = clip.frames[0].time.uptimeNanoseconds
        for (sample, frame) in zip(samples, clip.frames) {
            XCTAssertEqual(sample.time.seconds, Double(frame.time.uptimeNanoseconds - start) / 1e9, accuracy: 0.000_02,
                           "each picture keeps the time the screen showed it")
        }
        XCTAssertEqual(samples.map(\.isSync), clip.frames.map(\.isKeyframe), "the file knows where a reader can start")
    }

    func testNothingIsWrittenOfAnEmptyClip() async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        do {
            try await ScreenClipWriter.write(ScreenClip(frames: [], end: .now), to: url)
            XCTFail("an empty clip is no movie")
        } catch {
            XCTAssertEqual(error as? ScreenClipWriter.Failure, .empty)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    private func isSync(_ sample: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first else { return true }
        return (first[kCMSampleAttachmentKey_NotSync] as? Bool) != true
    }
}

// MARK: - Fixtures

func XCTUnwrapAsync<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
    try XCTUnwrap(value, file: file, line: line)
}

/// A picture of noise that changes with `seed`, which compresses badly on purpose.
func noise(width: Int, height: Int, seed: Int) throws -> CGImage {
    var state = UInt64(seed &+ 1) &* 0x9E37_79B9_7F4A_7C15
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    for index in stride(from: 0, to: pixels.count, by: 4) {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        let value = UInt8(truncatingIfNeeded: state)
        pixels[index] = value
        pixels[index + 1] = value &+ 40
        pixels[index + 2] = value &+ 80
    }
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
    return try XCTUnwrap(CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
        space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    ))
}

@MainActor
final class ScreenClipKeeperTests: XCTestCase {
    func testAKeeperIsARingConsumerThatKeepsEveryPicture() async throws {
        let source = KeptScreen()
        let keeper = ScreenClipKeeper()
        keeper.keep(source)
        XCTAssertEqual(source.consumers.summary, SharedScreenConsumerSummary(keepsLastMoments: true))

        let shown = try source.showMovingScreen(seconds: 1)
        let clip = try await XCTUnwrapAsync(await keeper.clip(endingAt: shown))
        XCTAssertEqual(clip.frames.count, 30)

        keeper.stop()
        XCTAssertTrue(source.consumers.isEmpty, "stopping lets the screen go")
    }

    func testAnotherScreenStartsTheRingOver() async throws {
        let source = KeptScreen()
        let keeper = ScreenClipKeeper()
        keeper.keep(source)
        let shown = try source.showMovingScreen(seconds: 1)

        source.shareScreenID = .simulator("BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")
        source.consumers.changed(source)
        let clip = await keeper.clip(endingAt: shown)
        XCTAssertNil(clip, "a clip is of one screen")
        keeper.stop()
    }

    func testTheScreenGoingAwayEndsTheKeeper() {
        let source = KeptScreen()
        let keeper = ScreenClipKeeper()
        var ended = 0
        keeper.onEnded = { ended += 1 }
        keeper.keep(source)
        source.consumers.goAway(from: source)
        XCTAssertEqual(ended, 1)
        XCTAssertTrue(source.consumers.isEmpty)
    }
}

/// A screen that keeps its consumers the way the panes do.
@MainActor
private final class KeptScreen: SharedScreenSource {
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

    /// Thirty pictures a second of a changing grey, on a clock that starts now; returns the last
    /// picture's time.
    func showMovingScreen(seconds: Int) throws -> SharedScreenTime {
        let start = SharedScreenTime.now.uptimeNanoseconds
        var time = SharedScreenTime(uptimeNanoseconds: start)
        for index in 0..<(seconds * 30) {
            time = SharedScreenTime(uptimeNanoseconds: start + UInt64(index) * 33_400_000)
            consumers.show(try picture(width: 64, height: 128, shade: CGFloat(index % 20) / 20), at: time, from: self)
        }
        return time
    }
}
