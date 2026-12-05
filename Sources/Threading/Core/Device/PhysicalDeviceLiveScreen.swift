import AVFoundation
import CoreMediaIO
import Foundation
import IOSurface
import os
import VideoToolbox

// MARK: - Opening

/// Why a phone is shown through screenshots rather than live video. Every case falls back to the
/// screenshot preview; none is a failure the pane reports in red.
enum PhysicalDeviceLiveScreenRefusal: Error, Equatable, Sendable {
    /// This control has no live route: the command-only fallback, test fakes and hosted tests.
    case unsupported
    /// Apple's screen-capture route exists only over a cable; Wi-Fi keeps screenshots unless the
    /// phone broadcasts.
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

/// One live picture. `image` is what everything that reads pixels uses (snapshots, recordings,
/// sharing); `surface` is the same memory as the window server's own buffer, which a screen
/// view can show without a copy. Neither is ever written again while a frame holds it.
struct PhysicalDeviceLiveFrame: @unchecked Sendable {
    let image: CGImage
    let surface: IOSurface?
    /// When the frame reached this Mac, on its uptime clock (`DispatchTime.uptimeNanoseconds`).
    let arrivedUptimeNanoseconds: UInt64

    init(image: CGImage, surface: IOSurface?, arrivedUptimeNanoseconds: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        self.image = image
        self.surface = surface
        self.arrivedUptimeNanoseconds = arrivedUptimeNanoseconds
    }
}

/// Which way a phone's live pictures reach this Mac.
enum PhysicalDeviceLiveRoute: Equatable, Sendable {
    /// QuickTime's route over USB: the phone's screen at its native size, about 60 fps.
    case cable
    /// The phone's broadcast over the local network: pictures it encoded and this Mac decoded
    /// (`PhoneBroadcasts`).
    case broadcast
}

/// A running live stream of one phone's screen. Frames are newest-only: a consumer that falls
/// behind sees the latest picture, never a queue. `stop()` is idempotent and safe from any
/// thread, and a consumer that stops iterating stops the stream too.
final class PhysicalDeviceLiveScreen: Sendable {
    let frames: AsyncStream<PhysicalDeviceLiveFrame>
    /// Which way the pictures come, which the pane says beside them.
    let route: PhysicalDeviceLiveRoute
    private let stopHandler: @Sendable () -> Void

    init(
        frames: AsyncStream<PhysicalDeviceLiveFrame>,
        route: PhysicalDeviceLiveRoute = .cable,
        stop: @escaping @Sendable () -> Void
    ) {
        self.frames = frames
        self.route = route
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

// MARK: - Frame copies

/// Moves each capture buffer into one of a few reused, IOSurface-backed buffers of its own.
///
/// A frame on screen, in a recording or waiting for the pane must not hold AVFoundation's
/// capture pool, which then stops delivering. And converting a frame must not allocate:
/// `CIContext.createCGImage` rendered and read back a new 12.6 MB bitmap per frame, about a third
/// of a core at 60 fps. A row copy into a recycled buffer costs a memory copy; the `CGImage` and
/// the surface handed on are views of that buffer, not further copies. When every buffer is still
/// held the frame is dropped, so the bound is memory, never a queue.
///
/// Not thread-safe: one copier belongs to one capture queue.
final class PhysicalDeviceFrameCopier {
    /// Pending, on screen (with the window server's hold while it swaps), presenter and recording,
    /// plus one being filled.
    static let maximumBuffers = 6

    private var pool: CVPixelBufferPool?
    private var poolWidth = 0
    private var poolHeight = 0

    func copy(
        _ source: CVPixelBuffer,
        arrivedUptimeNanoseconds: UInt64 = DispatchTime.now().uptimeNanoseconds
    ) -> PhysicalDeviceLiveFrame? {
        let width = CVPixelBufferGetWidth(source)
        let height = CVPixelBufferGetHeight(source)
        guard CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA,
              width > 0, height > 0,
              width <= PhysicalDeviceDefaults.maximumScreenshotPixels / height,
              let destination = makeBuffer(width: width, height: height) else { return nil }
        guard CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard CVPixelBufferLockBaseAddress(destination, []) == kCVReturnSuccess else { return nil }
        if let from = CVPixelBufferGetBaseAddress(source), let to = CVPixelBufferGetBaseAddress(destination) {
            let fromRow = CVPixelBufferGetBytesPerRow(source)
            let toRow = CVPixelBufferGetBytesPerRow(destination)
            if fromRow == toRow {
                memcpy(to, from, fromRow * height)
            } else {
                let rowBytes = min(fromRow, toRow, width * 4)
                for row in 0..<height {
                    memcpy(to + row * toRow, from + row * fromRow, rowBytes)
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(destination, [])
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(destination, options: nil, imageOut: &image) == noErr,
              let image else { return nil }
        let surface = CVPixelBufferGetIOSurface(destination)?.takeUnretainedValue()
        return PhysicalDeviceLiveFrame(image: image, surface: surface, arrivedUptimeNanoseconds: arrivedUptimeNanoseconds)
    }

    private func makeBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        if pool == nil || poolWidth != width || poolHeight != height {
            // A rotation is a new size; buffers of the old one drain as their frames are released.
            pool = nil
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
                kCVPixelBufferCGImageCompatibilityKey: true,
            ]
            var made: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &made) == kCVReturnSuccess,
                  let made else { return nil }
            pool = made
            poolWidth = width
            poolHeight = height
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        let limit = [kCVPixelBufferPoolAllocationThresholdKey: Self.maximumBuffers] as CFDictionary
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &buffer) == kCVReturnSuccess else {
            return nil
        }
        return buffer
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

/// One `AVCaptureSession` on its own queues. Sample buffers are copied out of AVFoundation's
/// pool on the video queue and yielded newest-only.
private final class ScreenCaptureStream: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate,
                                         @unchecked Sendable {
    let frames: AsyncStream<PhysicalDeviceLiveFrame>
    private let continuation: AsyncStream<PhysicalDeviceLiveFrame>.Continuation
    private let session = AVCaptureSession()
    private let device: AVCaptureDevice
    private let sessionQueue = DispatchQueue(label: "codes.threading.physical-device.live-screen", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "codes.threading.physical-device.live-frames", qos: .userInitiated)
    /// Touched only on `videoQueue`.
    private let copier = PhysicalDeviceFrameCopier()
    /// Notification tokens are opaque and only ever removed; nil once the stream has stopped.
    private struct Observers: @unchecked Sendable { var tokens: [NSObjectProtocol] }
    private let observers = OSAllocatedUnfairLock<Observers?>(initialState: Observers(tokens: []))

    init?(device: AVCaptureDevice) {
        self.device = device
        let (frames, continuation) = AsyncStream.makeStream(
            of: PhysicalDeviceLiveFrame.self, bufferingPolicy: .bufferingNewest(1)
        )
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
        // Stamped before the copy, so the time is the frame's arrival rather than the copy's end.
        let arrived = DispatchTime.now().uptimeNanoseconds
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let frame = copier.copy(pixelBuffer, arrivedUptimeNanoseconds: arrived) else { return }
        continuation.yield(frame)
    }
}
