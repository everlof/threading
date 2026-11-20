import Combine
import SwiftUI
import ThreadingRemoteKit
import UIKit

// MARK: - Presenter

/// One of the Mac's simulators, full screen on this phone.
///
/// The stage is its own window above everything the app shows, as Mirror's is, so closing it
/// returns to the Workspace exactly as it was left. The picture fills the screen: a simulator of
/// this phone's own size arrives pixel for pixel. Nothing of the phone's chrome sits over it; two
/// fingers held on the screen bring up the controls, and in view-only mode a tap does too.
@MainActor
final class MobileSimulatorStagePresenter {
    static let shared = MobileSimulatorStagePresenter()

    private var window: UIWindow?
    private var controller: MobileSimulatorStageViewController?
    private var connection: MobileSimulatorConnection?
    private var standbyTask: Task<Void, Never>?
    private var lastActivity = ContinuousClock.now

    var isPresented: Bool { window != nil }

    func present(client: RemoteClient, sessionID: String, simulator: RemoteSimulatorDTO, macName: String?) {
        dismiss(animated: false)
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }

        let model = MobileSimulatorStageModel(
            deviceName: simulator.name,
            macName: macName,
            access: simulator.access,
            isIPhone: simulator.isIPhone,
            showsGestureHint: MobileSimulatorStageHints.shared.takeArrivalHint()
        )
        let connection = MobileSimulatorConnection(
            client: client,
            sessionID: sessionID,
            simulator: simulator,
            pixelLongSide: MobileSimulatorStageDefaults.pixelLongSide(
                screen: scene.screen,
                endpoint: client.endpointKind
            )
        )
        let controller = MobileSimulatorStageViewController(model: model)
        controller.onTouch = { [weak connection] message in connection?.send(message) }
        connection.onState = { [weak model] state in model?.apply(state) }
        connection.onFrame = { [weak controller, weak self] image in
            controller?.show(image)
            self?.noteActivity()
        }
        connection.onRefusal = { [weak model] refusal in model?.flash(refusal) }
        self.connection = connection
        show(controller, model: model, in: scene)
        connection.connect()
    }

    #if DEBUG
    /// A demo fixture: the stage over a drawn device, without a Mac.
    func showDemo(viewOnly: Bool) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            return
        }
        dismiss(animated: false)
        let model = MobileSimulatorStageModel(
            deviceName: "iPhone 17 Pro",
            macName: "MacBook Pro",
            access: viewOnly ? .view : .control,
            showsGestureHint: false
        )
        let controller = MobileSimulatorStageViewController(model: model)
        show(controller, model: model, in: scene)
        controller.show(MobileSimulatorStageDemo.picture(size: scene.screen.bounds.size))
        model.apply(.init(
            deviceName: "iPhone 17 Pro",
            access: viewOnly ? .view : .control,
            phase: .live,
            touchHolder: .nobody
        ))
        model.revealControls()
    }
    #endif

    private func show(_ controller: MobileSimulatorStageViewController, model: MobileSimulatorStageModel, in scene: UIWindowScene) {
        controller.onActivity = { [weak self] in self?.noteActivity() }
        model.onClose = { [weak self] in self?.dismiss(animated: true) }

        let window = UIWindow(windowScene: scene)
        window.windowLevel = .normal + 1
        window.rootViewController = controller
        window.backgroundColor = .black
        // Media chrome over arbitrary device content: dark whatever the system appearance.
        window.overrideUserInterfaceStyle = .dark
        window.alpha = 0
        self.window = window
        self.controller = controller
        window.makeKeyAndVisible()
        UIApplication.shared.isIdleTimerDisabled = true
        UIView.animate(withDuration: 0.25) { window.alpha = 1 }
        noteActivity()
    }

    func dismiss(animated: Bool) {
        standbyTask?.cancel()
        standbyTask = nil
        connection?.disconnect()
        connection = nil
        controller = nil
        guard let window else { return }
        self.window = nil
        UIApplication.shared.isIdleTimerDisabled = false
        let finish = {
            window.isHidden = true
            MobileInteractionMonitor.shared.appWindow?.makeKey()
        }
        guard animated else { finish(); return }
        UIView.animate(withDuration: 0.2, animations: { window.alpha = 0 }, completion: { _ in finish() })
    }

    /// A touch or a new picture keeps the stage awake; fifteen quiet minutes give the screen
    /// back its idle timer, as Mirror's stage does. Pictures arrive many times a second, so this
    /// only notes the time; one waiting task reads it.
    private func noteActivity() {
        lastActivity = .now
        if window != nil, !UIApplication.shared.isIdleTimerDisabled {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        guard standbyTask == nil else { return }
        standbyTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.window != nil else { return }
                let deadline = self.lastActivity.advanced(by: .seconds(MobileMirrorDefaults.standbyAfter))
                if ContinuousClock.now >= deadline {
                    UIApplication.shared.isIdleTimerDisabled = false
                    self.standbyTask = nil
                    return
                }
                try? await Task.sleep(until: deadline, clock: .continuous)
            }
        }
    }
}

enum MobileSimulatorStageDefaults {
    /// What a phone asks for over a direct route: sharp at phone size without spending a
    /// Wi-Fi link on pixels a phone screen cannot show.
    static let directPixelLongSide = 1_600
    /// Through the hosted tunnel every picture shares one data channel with everything else.
    static let tunnelledPixelLongSide = 1_080

    @MainActor
    static func pixelLongSide(screen: UIScreen, endpoint: RemoteHostEndpointKind?) -> Int {
        let native = Int(max(screen.nativeBounds.width, screen.nativeBounds.height))
        let ceiling: Int = switch endpoint {
        case .hosted?, .relay?: tunnelledPixelLongSide
        default: directPixelLongSide
        }
        return RemoteSimulatorShare.clampedPixelLongSide(min(native, ceiling))
    }
}

/// The first few arrivals remind of the gesture that brings up the controls. Per phone.
@MainActor
final class MobileSimulatorStageHints {
    static let shared = MobileSimulatorStageHints(defaults: .standard)
    static let arrivalHints = 3
    private static let shownKey = "threading.mobile.simulator-stage.hints-shown.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// Whether this arrival shows the hint; spends one when it does.
    func takeArrivalHint() -> Bool {
        let shown = defaults.integer(forKey: Self.shownKey)
        guard shown < Self.arrivalHints else { return false }
        defaults.set(shown + 1, forKey: Self.shownKey)
        return true
    }
}

// MARK: - State

@MainActor
final class MobileSimulatorStageModel: ObservableObject {
    enum Phase: Equatable {
        case connecting
        case live
        case paused(RemoteSimulatorReason?)
        case ended(RemoteSimulatorReason?)
    }

    @Published var deviceName: String
    @Published var macName: String?
    @Published var access: RemoteSimulatorAccess
    /// A physical iPhone on the Mac's cable rather than a Simulator. It is only ever watched.
    let isIPhone: Bool
    @Published var phase: Phase = .connecting
    @Published var touchHolder: RemoteSimulatorTouchHolder = .nobody
    @Published var hasPicture = false
    @Published var showsControls = false
    @Published var showsGestureHint: Bool
    /// A short line about a touch the Mac did not act on.
    @Published var notice: String?

    var onClose: (() -> Void)?
    private var controlsTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var hintTask: Task<Void, Never>?

    init(
        deviceName: String,
        macName: String?,
        access: RemoteSimulatorAccess,
        isIPhone: Bool = false,
        showsGestureHint: Bool
    ) {
        self.deviceName = deviceName
        self.macName = macName
        self.access = access
        self.isIPhone = isIPhone
        self.showsGestureHint = showsGestureHint
        if showsGestureHint { scheduleHintHide() }
    }

    /// Touches reach the simulator only in the mode the Mac allows, and only while it streams.
    var forwardsTouches: Bool {
        access.allowsInput && phase == .live
    }

    var isEnded: Bool {
        if case .ended = phase { return true }
        return false
    }

    func apply(_ state: MobileSimulatorConnection.State) {
        deviceName = state.deviceName
        access = state.access
        touchHolder = state.touchHolder
        phase = switch state.phase {
        case .connecting: .connecting
        case .live: .live
        case .paused(let reason): .paused(reason)
        case .ended(let reason): .ended(reason)
        }
        if isEnded { showsControls = false }
    }

    func pictureArrived() {
        guard !hasPicture else { return }
        hasPicture = true
    }

    func flash(_ refusal: RemoteSimulatorRefusal) {
        notice = MobileSimulatorStageText.refusal(refusal, isIPhone: isIPhone)
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(MobileSimulatorStageText.noticeDwell))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    /// The two-finger hold, the VoiceOver escape, or a tap in view-only mode.
    func revealControls() {
        showsGestureHint = false
        showsControls = true
        scheduleControlsHide()
    }

    func toggleControls() {
        if showsControls { showsControls = false } else { revealControls() }
    }

    /// Any touch on the capsule keeps it up for another dwell.
    func scheduleControlsHide() {
        controlsTask?.cancel()
        controlsTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(MobileMirrorDefaults.controlsDwell))
            guard !Task.isCancelled else { return }
            self?.showsControls = false
        }
    }

    func close() {
        showsControls = false
        onClose?()
    }

    private func scheduleHintHide() {
        hintTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(MobileSimulatorStageText.hintDwell))
            guard !Task.isCancelled else { return }
            self?.showsGestureHint = false
        }
    }
}

// MARK: - Controller

/// The stage itself: the device, edge to edge, with nothing of the phone's own chrome over it.
final class MobileSimulatorStageViewController: UIViewController, UIGestureRecognizerDelegate {
    var onTouch: ((RemoteSimulatorClientMessage) -> Void)?
    var onActivity: (() -> Void)?

    private let model: MobileSimulatorStageModel
    private let screen = MobileSimulatorScreenView()
    private let overlayHost = MobileMirrorPassthroughView()
    private var overlay: UIHostingController<MobileSimulatorStageOverlay>?
    private var viewOnlyTap: UITapGestureRecognizer?
    private var observations: Set<AnyCancellable> = []
    private var showsLandscape = false

    init(model: MobileSimulatorStageModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
    /// The stage follows the simulator: a landscape device turns it, a portrait one keeps it upright.
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        showsLandscape ? .landscape : .portrait
    }

    override func loadView() {
        let root = UIView()
        root.backgroundColor = .black
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        for subview in [screen, overlayHost] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
            NSLayoutConstraint.activate([
                subview.topAnchor.constraint(equalTo: view.topAnchor),
                subview.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                subview.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                subview.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
        }
        screen.accessibilityLabel = model.deviceName
        screen.onOutput = { [weak self] output in self?.forward(output) }

        let overlay = UIHostingController(rootView: MobileSimulatorStageOverlay(model: model))
        overlay.view.backgroundColor = .clear
        overlay.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(overlay)
        overlayHost.addSubview(overlay.view)
        overlayHost.hostedView = overlay.view
        NSLayoutConstraint.activate([
            overlay.view.topAnchor.constraint(equalTo: overlayHost.topAnchor),
            overlay.view.bottomAnchor.constraint(equalTo: overlayHost.bottomAnchor),
            overlay.view.leadingAnchor.constraint(equalTo: overlayHost.leadingAnchor),
            overlay.view.trailingAnchor.constraint(equalTo: overlayHost.trailingAnchor),
        ])
        overlay.didMove(toParent: self)
        self.overlay = overlay

        // Two fingers held still: the forwarded touch is a single finger, so it never uses it.
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(twoFingerHold(_:)))
        hold.numberOfTouchesRequired = 2
        hold.minimumPressDuration = MobileMirrorDefaults.controlsHoldDuration
        hold.allowableMovement = MobileMirrorDefaults.controlsHoldMovement
        // A forwarded tap's lift must not wait for the hold to fail.
        hold.delaysTouchesEnded = false
        hold.delegate = self
        view.addGestureRecognizer(hold)

        // Watching only, a tap has nothing to do on the device: it brings up the controls.
        let tap = UITapGestureRecognizer(target: self, action: #selector(viewOnlyTapped))
        tap.delegate = self
        view.addGestureRecognizer(tap)
        viewOnlyTap = tap

        model.$access.combineLatest(model.$phase)
            .sink { [weak self] _, _ in self?.applyTouchMode() }
            .store(in: &observations)
        applyTouchMode()
    }

    override func accessibilityPerformEscape() -> Bool {
        model.revealControls()
        return true
    }

    func show(_ image: UIImage) {
        screen.show(image)
        model.pictureArrived()
        let landscape = image.size.width > image.size.height
        guard landscape != showsLandscape else { return }
        showsLandscape = landscape
        setNeedsUpdateOfSupportedInterfaceOrientations()
    }

    private func applyTouchMode() {
        let forwards = model.forwardsTouches
        screen.forwardsTouches = forwards
        viewOnlyTap?.isEnabled = !forwards
    }

    private func forward(_ output: MobileSimulatorTouchClassifier.NormalizedOutput) {
        onActivity?()
        switch output {
        case let .tap(x, y): onTouch?(.tap(x: x, y: y))
        case let .began(x, y): onTouch?(.touch(.began, x: x, y: y))
        case let .moved(x, y): onTouch?(.touch(.moved, x: x, y: y))
        case let .ended(x, y): onTouch?(.touch(.ended, x: x, y: y))
        case .cancelled: onTouch?(RemoteSimulatorClientMessage(type: .touch, phase: .cancelled))
        }
    }

    @objc private func twoFingerHold(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        screen.cancelTracking()
        UISelectionFeedbackGenerator().selectionChanged()
        model.revealControls()
    }

    @objc private func viewOnlyTapped() {
        model.toggleControls()
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

// MARK: - Screen

extension MobileSimulatorTouchClassifier {
    /// An output in the picture's own coordinates: 0…1 from its top-left corner.
    enum NormalizedOutput: Equatable {
        case tap(Double, Double)
        case began(Double, Double)
        case moved(Double, Double)
        case ended(Double, Double)
        case cancelled
    }
}

/// The device's picture, aspect-fitted, and — when the stage forwards touches — one finger turned
/// into the taps and drags the Mac's pane would send.
final class MobileSimulatorScreenView: UIView {
    var onOutput: ((MobileSimulatorTouchClassifier.NormalizedOutput) -> Void)?
    var forwardsTouches = false {
        didSet { if !forwardsTouches { cancelTracking() } }
    }

    private let imageView = UIImageView()
    private var classifier = MobileSimulatorTouchClassifier()
    private weak var trackedTouch: UITouch?
    private var holdTask: Task<Void, Never>?
    private var lastMoveAt: TimeInterval = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .black
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .image
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ image: UIImage) {
        imageView.image = image
    }

    /// Where the picture is drawn inside `bounds`: aspect-fitted and centred.
    nonisolated static func pictureRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    /// A point in the picture's 0…1 space, clamped to its edges.
    nonisolated static func normalized(_ point: CGPoint, in picture: CGRect) -> (Double, Double) {
        guard picture.width > 0, picture.height > 0 else { return (0.5, 0.5) }
        let x = min(1, max(0, (point.x - picture.minX) / picture.width))
        let y = min(1, max(0, (point.y - picture.minY) / picture.height))
        return (Double(x), Double(y))
    }

    func cancelTracking() {
        holdTask?.cancel()
        holdTask = nil
        trackedTouch = nil
        emit(classifier.cancel())
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let fingers = event?.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled } ?? touches
        // Two fingers belong to the controls, never to the device.
        guard fingers.count == 1, forwardsTouches, trackedTouch == nil, let touch = touches.first else {
            if fingers.count > 1 { cancelTracking() }
            return
        }
        let point = touch.location(in: self)
        guard picture.contains(point) else { return }
        trackedTouch = touch
        emit(classifier.down(at: point))
        holdTask?.cancel()
        holdTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(MobileSimulatorTouchClassifier.holdDuration))
            guard !Task.isCancelled, let self, self.trackedTouch === touch else { return }
            self.emit(self.classifier.holdElapsed())
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        let outputs = classifier.move(to: touch.location(in: self))
        // Moves are thinned to the display's rate; the transition into a drag never is.
        if outputs.count == 1, case .moved = outputs[0] {
            let now = touch.timestamp
            guard now - lastMoveAt >= MobileSimulatorStageText.minimumMoveInterval else { return }
            lastMoveAt = now
        } else {
            holdTask?.cancel()
        }
        emit(outputs)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        holdTask?.cancel()
        trackedTouch = nil
        emit(classifier.up(at: touch.location(in: self)))
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        cancelTracking()
    }

    private var picture: CGRect {
        Self.pictureRect(imageSize: imageView.image?.size ?? .zero, in: bounds)
    }

    private func emit(_ outputs: [MobileSimulatorTouchClassifier.Output]) {
        let picture = picture
        for output in outputs {
            let normalized: MobileSimulatorTouchClassifier.NormalizedOutput
            switch output {
            case .tap(let point):
                let (x, y) = Self.normalized(point, in: picture)
                normalized = .tap(x, y)
            case .began(let point):
                let (x, y) = Self.normalized(point, in: picture)
                normalized = .began(x, y)
            case .moved(let point):
                let (x, y) = Self.normalized(point, in: picture)
                normalized = .moved(x, y)
            case .ended(let point):
                let (x, y) = Self.normalized(point, in: picture)
                normalized = .ended(x, y)
            case .cancelled:
                normalized = .cancelled
            }
            onOutput?(normalized)
        }
    }
}

#if DEBUG
/// A device-shaped picture for the demo fixtures: an app's welcome screen, drawn.
enum MobileSimulatorStageDemo {
    static func picture(size: CGSize) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { context in
            let bounds = CGRect(origin: .zero, size: size)
            UIColor(red: 0.23, green: 0.11, blue: 0.43, alpha: 1).setFill()
            context.fill(bounds)
            let margin = size.width * 0.08
            "Welcome back".draw(at: CGPoint(x: margin, y: size.height * 0.15), withAttributes: [
                .font: UIFont.systemFont(ofSize: size.width * 0.08, weight: .heavy), .foregroundColor: UIColor.white,
            ])
            UIColor(white: 1, alpha: 0.12).setFill()
            UIBezierPath(
                roundedRect: CGRect(x: margin, y: size.height * 0.29, width: size.width - margin * 2, height: size.height * 0.2),
                cornerRadius: 16
            ).fill()
            UIColor(red: 1, green: 0.54, blue: 0.24, alpha: 1).setFill()
            UIBezierPath(
                roundedRect: CGRect(x: margin, y: size.height * 0.55, width: size.width - margin * 2, height: 52),
                cornerRadius: 12
            ).fill()
        }
    }
}
#endif
