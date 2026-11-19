import AVFoundation
import CoreImage
import CoreMediaIO
import Foundation
import os

// MARK: - Opening

/// Why a phone is shown through screenshots rather than live video. Every case falls back to the
/// screenshot preview; none is a failure the pane reports in red.
enum PhysicalDeviceLiveScreenRefusal: Error, Equatable, Sendable {
    /// This control has no live route: the command-only fallback, test fakes and hosted tests.
    case unsupported
    /// Apple's screen-capture route exists only over a cable; Wi-Fi keeps screenshots.
    case notUSB
    case cameraAccessDenied
    /// No screen-capture device appeared: the phone is locked, has not trusted this Mac, or is
    /// still reconnecting after another process stopped capturing it (up to a minute or so after
    /// that process quits; a stop and reopen inside one process is immediate).
    case noCaptureDevice
    /// More than one phone could be the one streaming, or the one present disagrees with the
    /// selected phone.
    case ambiguous
    /// The stream ended: the cable came out or AVFoundation stopped the session.
    case ended

    /// A refusal that can clear without anyone acting in Threading, so the pane asks again.
    var clearsByItself: Bool { self == .noCaptureDevice || self == .ended }

    /// The reason shown beside "Preview fallback"; nil where the connection already says it.
    var summary: String? {
        switch self {
        case .unsupported, .notUSB: nil
        case .cameraAccessDenied: L10n.string("Live video needs Camera access")
        case .noCaptureDevice: L10n.string("Waiting for live video")
        case .ambiguous: L10n.string("Live video needs one iPhone on USB")
        case .ended: L10n.string("Live video stopped")
        }
    }
}

enum PhysicalDeviceLiveScreenOpening: Sendable {
    case live(PhysicalDeviceLiveScreen)
    case unavailable(PhysicalDeviceLiveScreenRefusal)
}

/// A running live stream of one phone's screen. Frames are newest-only: a consumer that falls
/// behind sees the latest picture, never a queue. `stop()` is idempotent and safe from any
/// thread, and a consumer that stops iterating stops the stream too.
final class PhysicalDeviceLiveScreen: Sendable {
    let frames: AsyncStream<CGImage>
    private let stopHandler: @Sendable () -> Void

    init(frames: AsyncStream<CGImage>, stop: @escaping @Sendable () -> Void) {
        self.frames = frames
        stopHandler = stop
    }

    func stop() { stopHandler() }
}

// MARK: - Identity

/// One screen-capture device as AVFoundation lists it. CoreMediaIO's unique ID matches neither
/// the hardware UDID nor CoreDevice's identifier, so a selected phone cannot be looked up by it.
struct PhysicalDeviceScreenCaptureCandidate: Equatable, Sendable {
    let uniqueID: String
    let name: String
}

enum PhysicalDeviceLiveScreenBinding {
    /// Binds the selected phone to a capture device only when no other phone could be the one
    /// streaming: exactly one paired iPhone on USB, it is the selected one, and exactly one
    /// capture device exists. The name is a cross-check that can only refuse (an iPad charging
    /// beside a locked phone), never the way a phone is found.
    static func resolve(
        selected: PhysicalDevice,
        catalogue: [PhysicalDevice],
        candidates: [PhysicalDeviceScreenCaptureCandidate]
    ) -> Result<String, PhysicalDeviceLiveScreenRefusal> {
        guard selected.connection == .usb else { return .failure(.notUSB) }
        guard !candidates.isEmpty else { return .failure(.noCaptureDevice) }
        let cabled = catalogue.filter { $0.connection == .usb }
        guard cabled.count == 1, cabled[0].id == selected.id,
              candidates.count == 1, candidates[0].name == selected.name else {
            return .failure(.ambiguous)
        }
        return .success(candidates[0].uniqueID)
    }
}

// MARK: - CoreMediaIO capture

/// QuickTime's route to a cabled iPhone's screen: CoreMediaIO publishes the phone as a muxed
/// capture device once a process opts in, and an ordinary `AVCaptureSession` reads it. The phone
/// encodes in hardware, so the Mac receives real video (about 55 fps at native resolution on an
/// iPhone 16 Pro) where the screenshot route manages about six. While it streams, iOS shows its
/// clean status bar (9:41, full signal and battery), as it does for QuickTime.
enum PhysicalDeviceScreenCapture {
    private enum Limits {
        /// Screen-capture devices appear asynchronously after the opt-in; 0.4 s was measured.
        static let settleAfterOptIn: Duration = .seconds(3)
        static let discoveryPoll: Duration = .milliseconds(100)
        static let maximumCandidates = 8
    }

    /// The process-wide opt-in, made once on first use rather than at launch. It also lists cabled
    /// phones among this process's video devices, which nothing else here enumerates.
    private static let optedInAt: ContinuousClock.Instant? = {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var allow: UInt32 = 1
        let status = CMIOObjectSetPropertyData(
            CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil,
            UInt32(MemoryLayout<UInt32>.size), &allow
        )
        return status == OSStatus(kCMIOHardwareNoError) ? .now : nil
    }()

    static func open(_ device: PhysicalDevice, among catalogue: [PhysicalDevice]) async -> PhysicalDeviceLiveScreenOpening {
        // A hosted test must never raise the Camera prompt or touch a real phone.
        guard !StateManager.isHostedTest else { return .unavailable(.unsupported) }
        guard device.connection == .usb else { return .unavailable(.notUSB) }
        guard await cameraAccessGranted() else { return .unavailable(.cameraAccessDenied) }
        guard let optedInAt else { return .unavailable(.unsupported) }

        var devices = screenCaptureDevices()
        while devices.isEmpty, ContinuousClock.now < optedInAt.advanced(by: Limits.settleAfterOptIn) {
            do { try await Task.sleep(for: Limits.discoveryPoll) } catch { return .unavailable(.unsupported) }
            devices = screenCaptureDevices()
        }
        let candidates = devices.prefix(Limits.maximumCandidates).map {
            PhysicalDeviceScreenCaptureCandidate(uniqueID: $0.uniqueID, name: $0.localizedName)
        }
        let uniqueID: String
        switch PhysicalDeviceLiveScreenBinding.resolve(selected: device, catalogue: catalogue, candidates: candidates) {
        case .success(let bound): uniqueID = bound
        case .failure(let refusal): return .unavailable(refusal)
        }
        guard let captureDevice = devices.first(where: { $0.uniqueID == uniqueID }),
              let stream = ScreenCaptureStream(device: captureDevice) else {
            return .unavailable(.ended)
        }
        guard await stream.start(), !Task.isCancelled else {
            stream.stop()
            return .unavailable(.ended)
        }
        return .live(PhysicalDeviceLiveScreen(frames: stream.frames, stop: { stream.stop() }))
    }

    private static func cameraAccessGranted() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    private static func screenCaptureDevices() -> [AVCaptureDevice] {
        let type: AVCaptureDevice.DeviceType
        if #available(macOS 14.0, *) { type = .external } else { type = .externalUnknown }
        return AVCaptureDevice.DiscoverySession(
            deviceTypes: [type], mediaType: .muxed, position: .unspecified
        ).devices
    }
}

/// One `AVCaptureSession` on its own queues. Sample buffers are converted to `CGImage` on the
/// video queue, the way the Simulator's decoder hands frames on, and yielded newest-only.
private final class ScreenCaptureStream: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate,
                                         @unchecked Sendable {
    let frames: AsyncStream<CGImage>
    private let continuation: AsyncStream<CGImage>.Continuation
    private let session = AVCaptureSession()
    private let device: AVCaptureDevice
    private let sessionQueue = DispatchQueue(label: "codes.threading.physical-device.live-screen", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "codes.threading.physical-device.live-frames", qos: .userInitiated)
    /// Touched only on `videoQueue`.
    private let context = CIContext(options: [.cacheIntermediates: false])
    /// Notification tokens are opaque and only ever removed; nil once the stream has stopped.
    private struct Observers: @unchecked Sendable { var tokens: [NSObjectProtocol] }
    private let observers = OSAllocatedUnfairLock<Observers?>(initialState: Observers(tokens: []))

    init?(device: AVCaptureDevice) {
        self.device = device
        let (frames, continuation) = AsyncStream.makeStream(of: CGImage.self, bufferingPolicy: .bufferingNewest(1))
        self.frames = frames
        self.continuation = continuation
        super.init()
        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return nil }
        session.addInput(input)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: videoQueue)
        guard session.canAddOutput(output) else { return nil }
        session.addOutput(output)
        continuation.onTermination = { [weak self] _ in self?.stop() }
    }

    func start() async -> Bool {
        let center = NotificationCenter.default
        let ended: @Sendable (Notification) -> Void = { [weak self] _ in self?.stop() }
        let added = [
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session,
                               queue: nil, using: ended),
            center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: device,
                               queue: nil, using: ended),
        ]
        let tokens = Observers(tokens: added)
        let registered = observers.withLock { current -> Bool in
            guard current != nil else { return false }
            current = tokens
            return true
        }
        guard registered else {
            added.forEach { center.removeObserver($0) }
            return false
        }
        return await withCheckedContinuation { result in
            sessionQueue.async { [self] in
                session.startRunning()
                result.resume(returning: session.isRunning)
            }
        }
    }

    func stop() {
        guard let removed = observers.withLock({ current -> Observers? in
            defer { current = nil }
            return current
        }) else { return }
        removed.tokens.forEach { NotificationCenter.default.removeObserver($0) }
        continuation.finish()
        sessionQueue.async { [self] in session.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0, width <= PhysicalDeviceDefaults.maximumScreenshotPixels / height else { return }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        guard let frame = context.createCGImage(image, from: image.extent) else { return }
        continuation.yield(frame)
    }
}
