import CoreMedia
import Foundation
import os
import ReplayKit
import ThreadingBroadcastKit

/// Threading Remote's broadcast upload extension: this iPhone's own screen, encoded as H.264 and
/// sent to the chat on the paired Mac that the person chose it from.
///
/// ReplayKit starts it after the system's Start Broadcast and its countdown, which are the person's
/// consent, and stops it from the red indicator or Control Center. Everything with rules in it is
/// in ThreadingBroadcastKit, tested on a Mac; this target adds only ReplayKit, the shared Keychain
/// and the socket (`BroadcastConnection`). When the Mac refuses or ends the broadcast, or the route
/// is lost, it finishes with a sentence the person can act on (`BroadcastWords`), and nothing
/// starts it again but the person.
///
/// **Memory.** The extension lives inside a limit of about 50 MB. It keeps no sample buffer and no
/// copy of a picture: each video sample is offered to the stream and let go, and a picture the
/// stream chooses is held only by the encoder, whose hardware works outside the limit, until its
/// frame is made. At most one frame, under the share's 768 KiB ceiling, is held while it is sent.
/// Audio samples are ignored.
final class SampleHandler: RPBroadcastSampleHandler, @unchecked Sendable {
    /// The extension's bundle identifier: its log subsystem and its errors' domain.
    static let identifier = "codes.threading.mobile.broadcast"

    private let connection = OSAllocatedUnfairLock<BroadcastConnection?>(initialState: nil)

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let started = BroadcastConnection { [weak self] ending in
            self?.finishBroadcastWithError(BroadcastWords.error(for: ending))
        }
        connection.withLock { $0 = started }
        started.start()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video,
              let connection = connection.withLock({ $0 }),
              let picture = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let tag = (CMGetAttachment(
            sampleBuffer,
            key: RPVideoSampleOrientationKey as CFString,
            attachmentModeOut: nil
        ) as? NSNumber)?.uint32Value
        // The pictures' own clock paces them; a sample without a time is paced by the wall clock.
        let presentation = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let time = presentation.isNumeric ? presentation.seconds : Date().timeIntervalSinceReferenceDate
        connection.offer(picture, orientation: BroadcastOrientation.wire(tag: tag), at: time)
    }

    override func broadcastPaused() {
        connection.withLock { $0 }?.pause()
    }

    override func broadcastResumed() {
        connection.withLock { $0 }?.resume()
    }

    override func broadcastFinished() {
        let finished = connection.withLock { connection in
            defer { connection = nil }
            return connection
        }
        finished?.close()
    }
}
