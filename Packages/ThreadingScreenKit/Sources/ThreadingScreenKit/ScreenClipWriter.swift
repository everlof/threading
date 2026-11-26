import AVFoundation
import CoreMedia
import Foundation
import ThreadingRemoteKit

/// Writes a clip as an `.mp4`, sample for sample: the encoded pictures go into the file as they are,
/// each at the time the screen showed it, and nothing is encoded again. The last picture lasts
/// until the moment the clip was cut, so a screen that stopped moving is seen to have stopped.
public enum ScreenClipWriter {
    /// Video's usual clock: times to about ten microseconds, and a sample may last thirteen hours
    /// inside the file's 32-bit durations, where nanoseconds would allow four seconds.
    static let mediaTimeScale: CMTimeScale = 90_000

    public enum Failure: Error, Equatable {
        case empty
        case unreadableKeyframe
        case writerRefused(String)
    }

    public static func write(_ clip: ScreenClip, to url: URL) async throws {
        guard let first = clip.frames.first, first.isKeyframe else { throw Failure.empty }
        guard let keyframe = RemoteSimulatorVideoKeyframe(payload: first.payload),
              let format = formatDescription(for: keyframe.parameterSets) else { throw Failure.unreadableKeyframe }

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = mediaTimeScale
        guard writer.canAdd(input) else { throw Failure.writerRefused("The movie cannot take this stream.") }
        writer.add(input)
        guard writer.startWriting() else { throw Failure.writerRefused(writer.error?.localizedDescription ?? "") }
        writer.startSession(atSourceTime: .zero)

        let origin = first.time.uptimeNanoseconds
        for (index, frame) in clip.frames.enumerated() {
            let next = index + 1 < clip.frames.count ? clip.frames[index + 1].time : clip.end
            guard let sample = sampleBuffer(for: frame, until: next, from: origin, format: format) else {
                writer.cancelWriting()
                throw Failure.unreadableKeyframe
            }
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(2))
            }
            guard input.append(sample) else {
                writer.cancelWriting()
                throw Failure.writerRefused(writer.error?.localizedDescription ?? "")
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: time(of: clip.end, from: origin))
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw Failure.writerRefused(writer.error?.localizedDescription ?? "")
        }
    }

    // MARK: Private

    private static func time(of time: SharedScreenTime, from origin: UInt64) -> CMTime {
        CMTime(value: Int64(time.uptimeNanoseconds - min(origin, time.uptimeNanoseconds)), timescale: 1_000_000_000)
    }

    private static func formatDescription(for parameterSets: [Data]) -> CMVideoFormatDescription? {
        guard !parameterSets.isEmpty else { return nil }
        let pointers = parameterSets.map { set -> UnsafeMutablePointer<UInt8> in
            let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, set.count))
            set.copyBytes(to: pointer, count: set.count)
            return pointer
        }
        defer { pointers.forEach { $0.deallocate() } }
        var format: CMFormatDescription?
        let status = pointers.map { UnsafePointer($0) }.withUnsafeBufferPointer { sets in
            parameterSets.map(\.count).withUnsafeBufferPointer { sizes in
                CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: sets.count,
                    parameterSetPointers: sets.baseAddress!,
                    parameterSetSizes: sizes.baseAddress!,
                    nalUnitHeaderLength: Int32(RemoteSimulatorVideoKeyframe.naluLengthBytes),
                    formatDescriptionOut: &format
                )
            }
        }
        return status == noErr ? format : nil
    }

    private static func sampleBuffer(
        for frame: ScreenClipFrame,
        until next: SharedScreenTime,
        from origin: UInt64,
        format: CMVideoFormatDescription
    ) -> CMSampleBuffer? {
        let data: Data
        if frame.isKeyframe {
            guard let keyframe = RemoteSimulatorVideoKeyframe(payload: frame.payload) else { return nil }
            data = keyframe.sample
        } else {
            data = frame.payload
        }
        guard !data.isEmpty else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block else { return nil }
        let copied = data.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(
                with: bytes.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count
            )
        }
        guard copied == kCMBlockBufferNoErr else { return nil }

        let start = time(of: frame.time, from: origin)
        let duration = CMTimeSubtract(time(of: max(next, frame.time), from: origin), start)
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: start, decodeTimeStamp: start)
        var size = data.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample
        ) == noErr, let sample else { return nil }
        // The file marks which pictures stand alone, so a reader can start at any keyframe.
        if !frame.isKeyframe,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sample
    }
}
