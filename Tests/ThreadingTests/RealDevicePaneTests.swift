import AppKit
import AVFoundation
import os
import ThreadingRemoteKit
import ThreadingScreenKit
import XCTest
@testable import Threading

@MainActor
final class RealDevicePaneTests: HostedStoreTestCase {
    func testLiveDragCoalescesMovesButPreservesDownUpAndQueuedTaps() async throws {
        let control = RealDeviceControlFake(support: .available(supportedMediaFeatures: 140), liveTouch: true)
        let authorizer = PhysicalDeviceInputAuthorizerFake(approval: true)
        let controller = RealDevicePaneViewController(control: control, inputAuthorizer: authorizer)
        _ = controller.view
        defer { controller.terminate() }
        controller.setPresented(true)
        try await eventually { controller.frameImageForTesting != nil && controller.controlSupportForTesting != nil }
        XCTAssertTrue(controller.controlButtonForTesting.performPrimaryAction())
        try await eventually { controller.screenInteractionStateForTesting == .ready(touch: true, keyboard: false) }
        let screen = controller.screenViewForTesting
        screen.onTouchBegan?(CGPoint(x: 0.1, y: 0.2))
        for index in 0..<1000 { screen.onTouchMoved?(CGPoint(x: Double(index) / 1000, y: 0.5)) }
        screen.onTouchEnded?(CGPoint(x: 0.9, y: 0.5))
        screen.onTap?(CGPoint(x: 0.3, y: 0.4))
        screen.onTap?(CGPoint(x: 0.6, y: 0.7))
        try await eventually { await control.inputs().count == 5 }
        let events = await control.inputs()
        XCTAssertEqual(events, [
            .touchDown(x: 0.1, y: 0.2), .touchMove(x: 0.999, y: 0.5), .touchUp(x: 0.9, y: 0.5),
            .tap(x: 0.3, y: 0.4), .tap(x: 0.6, y: 0.7),
        ])
        controller.setPresented(false)
        screen.onTap?(CGPoint(x: 0.5, y: 0.5))
        await Task.yield()
        let after = await control.inputs()
        XCTAssertEqual(after, events)
    }
    func testMissingToolingInstallsFromThePaneWithoutTouchingThePhone() async throws {
        let control = RealDeviceControlFake(
            support: .unknown(.probeToolUnavailable),
            screenshotFailure: .screenshotToolUnavailable
        )
        let installs = OSAllocatedUnfairLock(initialState: 0)
        let tooling = Pymobiledevice3Tooling(
            initialState: .absent,
            readStatus: { .absent },
            install: {
                installs.withLock { $0 += 1 }
                throw Pymobiledevice3InstallError.commandFailed(.installPackage)
            },
            notificationCenter: NotificationCenter()
        )
        let controller = RealDevicePaneViewController(control: control, tooling: tooling)
        _ = controller.view
        defer { controller.terminate() }

        controller.setPresented(true)
        try await eventually { controller.statusForTesting.contains("Setup required") }
        let button = controller.toolingButtonForTesting
        XCTAssertFalse(button.isHidden)
        XCTAssertEqual(button.title, "Install iPhone Tooling")
        XCTAssertTrue(controller.emptyLabelForTesting.stringValue.contains("200 MB"),
                      "The pane says what the press downloads before anyone presses it")
        XCTAssertFalse(controller.emptyLabelForTesting.stringValue.contains("Connect and unlock"))

        XCTAssertTrue(button.performPrimaryAction())
        XCTAssertEqual(button.title, "Installing…")
        XCTAssertFalse(button.isEnabled, "A second press cannot start a second download")
        XCTAssertTrue(controller.statusForTesting.contains("Installing iPhone tooling…"))
        XCTAssertFalse(controller.controlButtonForTesting.isEnabled)

        try await eventually { button.isEnabled }
        XCTAssertEqual(installs.withLock { $0 }, 1)
        XCTAssertEqual(button.title, "Try Again")
        XCTAssertEqual(
            controller.emptyLabelForTesting.stringValue,
            Pymobiledevice3InstallError.commandFailed(.installPackage).localizedDescription,
            "A failed download says why where the button is"
        )
        let counts = await control.counts()
        XCTAssertEqual(counts.preparations, 0, "Installing the tool cannot prepare or control a phone")
        let inputs = await control.inputs()
        XCTAssertTrue(inputs.isEmpty)
    }

    func testOlderToolOffersUpdateAndPreservesAnExistingPreview() async throws {
        let installs = OSAllocatedUnfairLock(initialState: 0)
        let tooling = Pymobiledevice3Tooling(
            initialState: .absent,
            readStatus: { .absent },
            install: {
                installs.withLock { $0 += 1 }
                throw Pymobiledevice3InstallError.commandFailed(.installPackage)
            },
            notificationCenter: NotificationCenter()
        )
        let controller = RealDevicePaneViewController(
            control: RealDeviceControlFake(support: .unknown(.probeVersionUnsupported)),
            tooling: tooling
        )
        _ = controller.view
        defer { controller.terminate() }
        controller.setPresented(true)
        try await eventually {
            controller.frameImageForTesting != nil && controller.controlSupportForTesting != nil
        }
        XCTAssertEqual(controller.toolingButtonForTesting.title, "Update iPhone Tooling")
        XCTAssertEqual(controller.controlButtonForTesting.toolTip, "Update iPhone Tooling")
        XCTAssertTrue(controller.controlButtonForTesting.performPrimaryAction())
        XCTAssertTrue(controller.statusForTesting.contains("Installing iPhone tooling…"),
                      "With the picture up, the status line is where the download shows")
        try await eventually { installs.withLock { $0 } == 1 }
        XCTAssertNotNil(controller.frameImageForTesting)
    }

    func testSuccessfulInstallationRetriesOnlyPresentedPanesWithoutGrantingControl() async throws {
        let center = NotificationCenter()
        let control = RealDeviceControlFake(
            support: .unknown(.probeToolUnavailable),
            screenshotFailure: .screenshotToolUnavailable
        )
        let tooling = Pymobiledevice3Tooling(
            initialState: .absent,
            readStatus: { .absent },
            install: { throw Pymobiledevice3InstallError.unsupportedVersion },
            notificationCenter: center
        )
        let controller = RealDevicePaneViewController(control: control, tooling: tooling)
        _ = controller.view
        defer { controller.terminate() }
        controller.setPresented(true)
        try await eventually { controller.statusForTesting.contains("Setup required") }

        controller.setPresented(false)
        let before = await control.counts()
        center.post(Pymobiledevice3ToolDidInstall())
        await Task.yield()
        let after = await control.counts()
        XCTAssertEqual(before.available, after.available)
        XCTAssertEqual(before.screenshots, after.screenshots)

        controller.setPresented(true)
        try await eventually { controller.statusForTesting.contains("Setup required") }
        await control.installTooling()
        center.post(Pymobiledevice3ToolDidInstall())
        try await eventually {
            controller.frameImageForTesting != nil
                && controller.controlSupportForTesting == .available(supportedMediaFeatures: 140)
        }
        XCTAssertTrue(controller.toolingButtonForTesting.isHidden)
        XCTAssertEqual(controller.screenInteractionStateForTesting, .unavailable)
    }

    func testUnrelatedCaptureFailureDoesNotOfferToolInstallation() async throws {
        let controller = RealDevicePaneViewController(control: RealDeviceControlFake(
            screenshotFailure: .invalidScreenshot
        ))
        _ = controller.view
        defer { controller.terminate() }
        controller.setPresented(true)
        try await eventually { controller.statusForTesting.contains("valid screenshot") }
        XCTAssertTrue(controller.toolingButtonForTesting.isHidden)
    }

    func testCaptureRunsOnlyWhileThePaneIsPresented() async throws {
        let control = RealDeviceControlFake()
        let controller = RealDevicePaneViewController(control: control)
        _ = controller.view
        defer { controller.terminate() }

        XCTAssertEqual(controller.presentationState, .idle)
        let initialCounts = await control.counts()
        XCTAssertEqual(initialCounts.screenshots, 0)

        controller.setPresented(true)
        try await eventually {
            controller.frameImageForTesting != nil
                && controller.controlSupportForTesting != nil
        }
        XCTAssertEqual(controller.selectedDeviceID, physicalDeviceTestFixture.id)
        XCTAssertTrue(controller.statusForTesting.contains("View only"))
        XCTAssertTrue(controller.statusForTesting.contains("Preview fallback"))
        XCTAssertTrue(controller.statusForTesting.contains("Media streaming unavailable"))
        XCTAssertEqual(
            controller.controlSupportForTesting,
            .unavailable(.mediaStreamingUnavailable)
        )

        var openedLogsFor: PhysicalDeviceID?
        controller.onOpenDeviceLogs = { openedLogsFor = $0 }
        XCTAssertTrue(controller.logsButtonForTesting.performPrimaryAction())
        XCTAssertEqual(openedLogsFor, physicalDeviceTestFixture.id)

        controller.setPresented(false)
        let hiddenCount = await control.counts().screenshots
        try await Task.sleep(for: .milliseconds(1_100))
        let finalCounts = await control.counts()
        XCTAssertEqual(finalCounts.screenshots, hiddenCount)
        XCTAssertFalse(controller.isPresentedForTesting)
    }

    func testDiscoveryFailureStaysInsideThePane() async throws {
        let control = RealDeviceControlFake(failure: .noAvailableIPhones)
        let controller = RealDevicePaneViewController(control: control)
        _ = controller.view
        defer { controller.terminate() }

        controller.setPresented(true)
        try await eventually {
            if case .failed = controller.presentationState { return true }
            return false
        }

        XCTAssertTrue(controller.statusForTesting.contains("No paired iPhone"))
        XCTAssertTrue(controller.isPresentedForTesting)
        XCTAssertFalse(controller.emptyLabelForTesting.isHidden)
    }

    func testSelectingADeviceWhileHiddenDoesNotDiscoverIt() async {
        let control = RealDeviceControlFake()
        let controller = RealDevicePaneViewController(control: control)
        _ = controller.view
        defer { controller.terminate() }

        controller.selectDevice(physicalDeviceTestFixture.id)

        let counts = await control.counts()
        XCTAssertEqual(counts.available, 0)
        XCTAssertEqual(counts.screenshots, 0)
        XCTAssertEqual(controller.selectedDeviceID, physicalDeviceTestFixture.id)
        XCTAssertEqual(controller.presentationState, .idle)
    }

    func testPhysicalDeviceInputRequiresApprovalAndIsRevokedWhenHidden() async throws {
        let control = RealDeviceControlFake(
            support: .available(supportedMediaFeatures: 140)
        )
        let authorizer = PhysicalDeviceInputAuthorizerFake(approval: true)
        let controller = RealDevicePaneViewController(
            control: control,
            inputAuthorizer: authorizer
        )
        _ = controller.view
        defer { controller.terminate() }

        controller.setPresented(true)
        try await eventually {
            controller.frameImageForTesting != nil
                && controller.controlSupportForTesting != nil
        }
        XCTAssertEqual(controller.screenInteractionStateForTesting, .unavailable)
        XCTAssertTrue(controller.statusForTesting.contains("Click to enable control"))

        XCTAssertTrue(controller.controlButtonForTesting.performPrimaryAction())
        XCTAssertEqual(
            controller.screenInteractionStateForTesting,
            .ready(touch: true, keyboard: false)
        )
        XCTAssertTrue(controller.statusForTesting.contains("Control ready"))

        XCTAssertTrue(controller.screenViewForTesting.performPrimaryAction())
        try await eventually { await control.inputs() == [.tap(x: 0.5, y: 0.5)] }

        controller.setPresented(false)
        XCTAssertEqual(controller.screenInteractionStateForTesting, .unavailable)
        XCTAssertNil(authorizer.decision(for: physicalDeviceTestFixture.id))
    }

    func testApprovedPhysicalDeviceKeyboardTypesOnlyWhilePaneOwnsControl() async throws {
        let control = RealDeviceControlFake(
            support: .available(supportedMediaFeatures: 140),
            liveTouch: true,
            keyboardInput: true
        )
        let controller = RealDevicePaneViewController(
            control: control,
            inputAuthorizer: PhysicalDeviceInputAuthorizerFake(approval: true)
        )
        _ = controller.view
        defer { controller.terminate() }

        controller.setPresented(true)
        try await eventually {
            controller.frameImageForTesting != nil
                && controller.controlSupportForTesting != nil
        }
        XCTAssertTrue(controller.controlButtonForTesting.performPrimaryAction())
        try await eventually {
            controller.screenInteractionStateForTesting == .ready(touch: true, keyboard: true)
        }

        controller.screenViewForTesting.onText?("Az!")
        try await eventually { await control.inputs().count == 3 }
        let typed = await control.inputs()
        XCTAssertEqual(typed, [
            .key(usage: 0x04, shift: true),
            .key(usage: 0x1D, shift: false),
            .key(usage: 0x1E, shift: true),
        ])

        controller.setPresented(false)
        controller.screenViewForTesting.onText?("x")
        await Task.yield()
        let afterHide = await control.inputs()
        XCTAssertEqual(afterHide.count, 3)
    }

    func testFailedProbeOffersExplicitDeveloperSupportPreparation() async throws {
        let control = RealDeviceControlFake(
            support: .unknown(.probeFailed),
            preparedSupport: .available(supportedMediaFeatures: 140)
        )
        let controller = RealDevicePaneViewController(
            control: control,
            inputAuthorizer: PhysicalDeviceInputAuthorizerFake(approval: true)
        )
        _ = controller.view
        defer { controller.terminate() }

        controller.setPresented(true)
        try await eventually {
            controller.controlSupportForTesting == .unknown(.probeFailed)
        }
        XCTAssertEqual(
            controller.controlButtonForTesting.toolTip,
            "Prepare iPhone Control"
        )

        XCTAssertTrue(controller.controlButtonForTesting.performPrimaryAction())
        try await eventually {
            controller.controlSupportForTesting == .available(supportedMediaFeatures: 140)
        }
        let counts = await control.counts()
        XCTAssertEqual(counts.preparations, 1)
    }

    func testPreparationFailureExplainsThatTheExactPhoneNeedsUSB() async throws {
        let control = RealDeviceControlFake(
            support: .unknown(.probeFailed),
            preparationFailure: .controlPreparationRequiresUSB
        )
        let controller = RealDevicePaneViewController(control: control)
        _ = controller.view
        defer { controller.terminate() }

        controller.setPresented(true)
        try await eventually {
            controller.controlSupportForTesting == .unknown(.probeFailed)
        }

        XCTAssertTrue(controller.controlButtonForTesting.performPrimaryAction())
        try await eventually {
            controller.statusForTesting.contains(
                "Connect this iPhone with a cable, unlock it, then retry."
            )
        }
        let counts = await control.counts()
        XCTAssertEqual(counts.preparations, 1)
    }

    func testPhysicalDeviceConsentIsExactDeviceScopedAndRevocable() throws {
        var presentedRequest: ConfirmationRequest?
        var presentedCompletion: (@MainActor (Bool) -> Void)?
        let authorizer = PhysicalDeviceInputConsentController { request, _, completion in
            presentedRequest = request
            presentedCompletion = completion
        }

        var result: Bool?
        authorizer.authorize(device: physicalDeviceTestFixture, in: nil) { result = $0 }

        XCTAssertEqual(presentedRequest?.prompt, .controlPhysicalDevice)
        XCTAssertTrue(presentedRequest?.message.contains("exact iPhone") == true)
        XCTAssertTrue(presentedRequest?.message.contains("type") == true)
        XCTAssertNil(authorizer.decision(for: physicalDeviceTestFixture.id))
        try XCTUnwrap(presentedCompletion)(true)
        XCTAssertEqual(result, true)
        XCTAssertEqual(authorizer.decision(for: physicalDeviceTestFixture.id), true)

        authorizer.revokeDecision(for: physicalDeviceTestFixture.id)
        XCTAssertNil(authorizer.decision(for: physicalDeviceTestFixture.id))
    }

    func testPhysicalDeviceConsentDenialDoesNotRepromptUntilExplicitReset() throws {
        var presentationCount = 0
        var presentedCompletion: (@MainActor (Bool) -> Void)?
        let authorizer = PhysicalDeviceInputConsentController { _, _, completion in
            presentationCount += 1
            presentedCompletion = completion
        }

        var firstResult: Bool?
        authorizer.authorize(device: physicalDeviceTestFixture, in: nil) { firstResult = $0 }
        try XCTUnwrap(presentedCompletion)(false)
        XCTAssertEqual(firstResult, false)

        var rememberedResult: Bool?
        authorizer.authorize(device: physicalDeviceTestFixture, in: nil) {
            rememberedResult = $0
        }
        XCTAssertEqual(rememberedResult, false)
        XCTAssertEqual(presentationCount, 1)

        authorizer.resetDecision(for: physicalDeviceTestFixture.id)
        authorizer.authorize(device: physicalDeviceTestFixture, in: nil) { _ in }
        XCTAssertEqual(presentationCount, 2)
    }

    func testDisplayPanePersistsOnePhysicalDeviceTabAndRestoresItLazily() async throws {
        let sessionID = SessionID()
        defer { DisplayPaneStore.shared.removeSession(sessionID) }
        let control = RealDeviceControlFake()
        let pane = DisplayPaneController(physicalDeviceControl: control)

        let first = pane.activateRealDevice(
            for: sessionID,
            deviceID: physicalDeviceTestFixture.id
        )
        let second = pane.activateRealDevice(for: sessionID)

        XCTAssertTrue(first === second)
        XCTAssertEqual(pane.tabs(for: sessionID).filter { $0.realDevice != nil }.count, 1)
        let stored = try XCTUnwrap(
            DisplayPaneStore.shared.loadLayout(for: sessionID)?.panelTabs.first
        )
        XCTAssertEqual(stored.kind, .realDevice)
        XCTAssertEqual(stored.physicalDeviceID, physicalDeviceTestFixture.id.rawValue)
        XCTAssertEqual(
            DisplayPaneStore.shared.loadLayout(for: sessionID)?.requiredFormatVersion,
            4
        )
        let unpresentedCounts = await control.counts()
        XCTAssertEqual(unpresentedCounts.available, 0)

        let restoredControl = RealDeviceControlFake()
        let restored = DisplayPaneController(physicalDeviceControl: restoredControl)
        let restoredTab = try XCTUnwrap(restored.tabs(for: sessionID).first)
        XCTAssertEqual(restoredTab.realDevice?.selectedDeviceID, physicalDeviceTestFixture.id)
        let restoredCounts = await restoredControl.counts()
        XCTAssertEqual(restoredCounts.available, 0)
    }

    func testScreenshotSavesDisplayedFrameWithoutGrantingInput() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = RealDeviceControlFake(frame: try captureFrame())
        var saved: URL?
        let controller = RealDevicePaneViewController(control: control, captureDirectory: directory,
            revealCapture: { saved = $0 })
        _ = controller.view
        defer { controller.terminate() }
        controller.setPresented(true)
        try await eventually { controller.canCapture }
        XCTAssertEqual(controller.captureButtonForTesting.accessibilityTitle(), L10n.string("Save Screenshot"))
        XCTAssertTrue(controller.captureButtonForTesting.performPrimaryAction())
        try await eventually { saved != nil }
        let image = try XCTUnwrap(NSImage(contentsOf: XCTUnwrap(saved)))
        XCTAssertEqual(image.size, NSSize(width: 48, height: 64))
        let inputs = await control.inputs()
        XCTAssertTrue(inputs.isEmpty)
        XCTAssertEqual(controller.screenInteractionStateForTesting, .unavailable)
    }

    func testRecordingSurvivesHiddenPaneAndFinishesAPlayableMovie() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = RealDeviceControlFake(support: .available(supportedMediaFeatures: 140),
            frame: try captureFrame(), interval: .milliseconds(40))
        var saved: URL?
        let controller = RealDevicePaneViewController(control: control,
            inputAuthorizer: PhysicalDeviceInputAuthorizerFake(approval: true),
            captureDirectory: directory, revealCapture: { saved = $0 })
        _ = controller.view
        defer { controller.terminate() }
        controller.setPresented(true)
        try await eventually { controller.canRecord && controller.controlSupportForTesting != nil }
        XCTAssertTrue(controller.controlButtonForTesting.performPrimaryAction())
        XCTAssertTrue(controller.recordButtonForTesting.performPrimaryAction())
        try await eventually { controller.recordingHasStartedForTesting }
        XCTAssertFalse(controller.recordingBadgeForTesting.isHidden)
        XCTAssertTrue(controller.screenViewForTesting.isRecording)
        controller.setPresented(false)
        XCTAssertEqual(controller.screenInteractionStateForTesting, .unavailable)
        let before = await control.counts().screenshots
        try await eventually { await control.counts().screenshots >= before + 3 }
        controller.stopRecording()
        try await eventually { controller.recordingHasFinishedForTesting }
        XCTAssertTrue(controller.recordingBadgeForTesting.isHidden)
        let asset = AVURLAsset(url: try XCTUnwrap(saved))
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let size = try await XCTUnwrap(tracks.first).load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 48, height: 64))
        let after = await control.counts().screenshots
        try await Task.sleep(for: .milliseconds(160))
        let stopped = await control.counts().screenshots
        XCTAssertEqual(after, stopped)
    }

    func testPresenterKeepsPreviewButCannotKeepInputConsentWhenPaneHides() async throws {
        let control = RealDeviceControlFake(support: .available(supportedMediaFeatures: 140),
            frame: try captureFrame(), interval: .milliseconds(40))
        var presenter: SimulatorPresenterWindowController?
        let controller = RealDevicePaneViewController(control: control,
            inputAuthorizer: PhysicalDeviceInputAuthorizerFake(approval: true),
            showPresenter: { presenter = $0 })
        _ = controller.view
        defer { controller.terminate() }
        controller.setPresented(true)
        try await eventually { controller.canCapture && controller.controlSupportForTesting != nil }
        XCTAssertTrue(controller.controlButtonForTesting.performPrimaryAction())
        XCTAssertTrue(controller.presenterButtonForTesting.performPrimaryAction())
        let mirror = try XCTUnwrap(presenter).screenView
        XCTAssertEqual(mirror.image?.size, controller.frameImageForTesting?.size)
        controller.setPresented(false)
        XCTAssertEqual(mirror.interactionState, .unavailable)
        mirror.onTap?(CGPoint(x: 0.5, y: 0.5))
        let inputs = await control.inputs()
        XCTAssertTrue(inputs.isEmpty)
        let before = await control.counts().screenshots
        try await eventually { await control.counts().screenshots > before }
        controller.togglePresenterWindow()
        let closed = await control.counts().screenshots
        try await Task.sleep(for: .milliseconds(160))
        let after = await control.counts().screenshots
        XCTAssertEqual(closed, after)
    }

    func testTouchOverlayOnlyDrawsAuthorizedInputAndClearsOnRevocation() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = SimulatorTouchPreferences(defaults: defaults)
        preferences.showsLiveTouches = true
        let controller = RealDevicePaneViewController(
            control: RealDeviceControlFake(support: .available(supportedMediaFeatures: 140)),
            inputAuthorizer: PhysicalDeviceInputAuthorizerFake(approval: true), touchPreferences: preferences)
        _ = controller.view
        defer { controller.terminate() }
        controller.setPresented(true)
        try await eventually { controller.canCapture && controller.controlSupportForTesting != nil }
        let screen = controller.screenViewForTesting
        screen.onTap?(CGPoint(x: 0.2, y: 0.3))
        XCTAssertNil(screen.touchIndicators)
        XCTAssertTrue(controller.controlButtonForTesting.performPrimaryAction())
        screen.onTap?(CGPoint(x: 0.2, y: 0.3))
        XCTAssertEqual(screen.touchIndicators?.ripples.first?.point, CGPoint(x: 0.2, y: 0.3))
        controller.setPresented(false)
        XCTAssertNil(screen.touchIndicators)
    }

    func testCaptureFailureFinishesRecordingAndDisablesNewCapture() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = RealDeviceControlFake(frame: try captureFrame(), interval: .milliseconds(40))
        var saved: URL?
        let controller = RealDevicePaneViewController(control: control, captureDirectory: directory,
            revealCapture: { saved = $0 })
        _ = controller.view
        defer { controller.terminate() }
        controller.setPresented(true)
        try await eventually { controller.canRecord }
        controller.toggleRecording()
        try await eventually { controller.recordingHasStartedForTesting }
        await control.failScreenshot()
        try await eventually { controller.recordingHasFinishedForTesting && !controller.canCapture }
        XCTAssertNotNil(saved)
        XCTAssertFalse(controller.recordButtonForTesting.isEnabled)
        XCTAssertFalse(controller.captureButtonForTesting.isEnabled)
    }

    func testImmediateStopFinalizesStartupWithoutLeavingRecordingActive() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var saved: [URL] = []
        let controller = RealDevicePaneViewController(control: RealDeviceControlFake(frame: try captureFrame()),
            captureDirectory: directory, revealCapture: { saved.append($0) })
        _ = controller.view
        defer { controller.terminate() }
        controller.setPresented(true)
        try await eventually { controller.canRecord }
        for count in 1...3 {
            controller.toggleRecording()
            controller.stopRecording()
            try await eventually { controller.recordingHasFinishedForTesting }
            XCTAssertEqual(saved.count, count)
            XCTAssertTrue(controller.canRecord)
            XCTAssertFalse(controller.screenViewForTesting.isRecording)
        }
    }

    func testRotationFinishesMovieAndRevokesControl() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = RealDeviceControlFake(support: .available(supportedMediaFeatures: 140),
            frame: try captureFrame(), interval: .milliseconds(40))
        var saved: URL?
        let controller = RealDevicePaneViewController(control: control,
            inputAuthorizer: PhysicalDeviceInputAuthorizerFake(approval: true),
            captureDirectory: directory, revealCapture: { saved = $0 })
        _ = controller.view
        defer { controller.terminate() }
        controller.setPresented(true)
        try await eventually { controller.canRecord && controller.controlSupportForTesting != nil }
        XCTAssertTrue(controller.controlButtonForTesting.performPrimaryAction())
        controller.toggleRecording()
        try await eventually { controller.recordingHasStartedForTesting }
        await control.replaceFrame(try captureFrame(width: 64, height: 48))
        try await eventually { controller.frameImageForTesting?.size == NSSize(width: 64, height: 48) }
        try await eventually { controller.recordingHasFinishedForTesting }
        XCTAssertEqual(controller.screenInteractionStateForTesting, .unavailable)
        let asset = AVURLAsset(url: try XCTUnwrap(saved))
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let size = try await XCTUnwrap(tracks.first).load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 48, height: 64), "A new orientation must not be stretched into the old movie")
    }

    private func captureFrame(width: Int = 48, height: Int = 64) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    // MARK: - Live video

    func testLiveVideoReplacesScreenshotsAndStopsWhenThePaneHides() async throws {
        let feed = LiveScreenFeed()
        let control = RealDeviceControlFake(live: [.live(feed.screen)])
        let controller = RealDevicePaneViewController(control: control)
        _ = controller.view
        defer { controller.terminate() }

        controller.setPresented(true)
        try await eventually { await control.counts().liveOpenings == 1 }
        feed.send(width: 6, height: 13)
        try await eventually { controller.frameImageForTesting?.size == NSSize(width: 6, height: 13) }
        XCTAssertTrue(controller.statusForTesting.contains("Live video"))
        XCTAssertFalse(controller.statusForTesting.contains("Preview fallback"))
        XCTAssertFalse(controller.statusForTesting.contains("Live broadcast"))
        feed.send(width: 6, height: 13)
        feed.send(width: 6, height: 13)
        let screenshots = await control.counts().screenshots
        XCTAssertEqual(screenshots, 0, "A live phone is never also polled for screenshots")

        controller.setPresented(false)
        try await eventually { feed.isStopped }
    }

    func testEndedLiveVideoFallsBackToScreenshotsAndSaysWhy() async throws {
        let feed = LiveScreenFeed()
        let control = RealDeviceControlFake(live: [.live(feed.screen)])
        let controller = RealDevicePaneViewController(control: control)
        _ = controller.view
        defer { controller.terminate() }

        controller.setPresented(true)
        try await eventually { await control.counts().liveOpenings == 1 }
        feed.send(width: 1, height: 1)
        try await eventually { controller.statusForTesting.contains("Live video") }
        feed.end()
        try await eventually { await control.counts().screenshots > 0 }
        try await eventually { controller.statusForTesting.contains("Live video stopped") }
        XCTAssertTrue(controller.statusForTesting.contains("Preview fallback"))
        XCTAssertNotNil(controller.frameImageForTesting)
    }

    func testRefusedLiveVideoKeepsScreenshotsWithTheReason() async throws {
        let control = RealDeviceControlFake(live: [.unavailable(.ambiguous)])
        let controller = RealDevicePaneViewController(control: control)
        _ = controller.view
        defer { controller.terminate() }

        controller.setPresented(true)
        try await eventually { controller.frameImageForTesting != nil }
        XCTAssertTrue(controller.statusForTesting.contains("Preview fallback · Live video needs one iPhone on USB"))
        let counts = await control.counts()
        XCTAssertEqual(counts.liveOpenings, 1)
        XCTAssertGreaterThan(counts.screenshots, 0)
    }

    func testLiveVideoIsRetriedWhileThePhoneIsStillReconnecting() async throws {
        let feed = LiveScreenFeed()
        let control = RealDeviceControlFake(live: [.unavailable(.noCaptureDevice), .live(feed.screen)])
        let controller = RealDevicePaneViewController(control: control, liveRetryInterval: .milliseconds(50))
        _ = controller.view
        defer { controller.terminate() }

        controller.setPresented(true)
        try await eventually { controller.statusForTesting.contains("Preview fallback · Waiting for live video") }
        try await eventually { await control.counts().liveOpenings == 2 }
        feed.send(width: 6, height: 13)
        try await eventually { controller.statusForTesting.contains("Live video") && !controller.statusForTesting.contains("Waiting") }
        let screenshots = await control.counts().screenshots
        feed.send(width: 6, height: 13)
        try await Task.sleep(for: .milliseconds(100))
        let later = await control.counts().screenshots
        XCTAssertEqual(screenshots, later, "Screenshots stop once live video takes over")
    }

    func testLiveVideoNeedsNoToolingAndReplacesTheSetupPrompt() async throws {
        let feed = LiveScreenFeed()
        let control = RealDeviceControlFake(
            support: .unknown(.probeToolUnavailable),
            screenshotFailure: .screenshotToolUnavailable,
            live: [.unavailable(.noCaptureDevice), .live(feed.screen)]
        )
        let controller = RealDevicePaneViewController(control: control, liveRetryInterval: .milliseconds(50))
        _ = controller.view
        defer { controller.terminate() }

        controller.setPresented(true)
        try await eventually { controller.statusForTesting.contains("Setup required") }
        try await eventually { await control.counts().liveOpenings == 2 }
        feed.send(width: 6, height: 13)
        try await eventually { controller.statusForTesting.contains("Live video") }
        XCTAssertNotNil(controller.frameImageForTesting)
        XCTAssertEqual(controller.toolingButtonForTesting.title, "Install iPhone Tooling",
                       "Control still needs the tooling; only the preview does not")
    }

    func testARefusalThatNeedsThePersonIsNotRetried() async throws {
        let control = RealDeviceControlFake(live: [.unavailable(.cameraAccessDenied)])
        let controller = RealDevicePaneViewController(control: control, liveRetryInterval: .milliseconds(20))
        _ = controller.view
        defer { controller.terminate() }

        controller.setPresented(true)
        try await eventually { controller.statusForTesting.contains("Live video needs Camera access") }
        try await Task.sleep(for: .milliseconds(150))
        let openings = await control.counts().liveOpenings
        XCTAssertEqual(openings, 1)
    }

    func testSwitchingToLiveVideoAtAnotherSizeKeepsTheControlGrant() async throws {
        let feed = LiveScreenFeed()
        let control = RealDeviceControlFake(
            support: .available(supportedMediaFeatures: 140), liveTouch: true,
            live: [.unavailable(.noCaptureDevice), .live(feed.screen)]
        )
        let controller = RealDevicePaneViewController(
            control: control, inputAuthorizer: PhysicalDeviceInputAuthorizerFake(approval: true),
            liveRetryInterval: .milliseconds(200)
        )
        _ = controller.view
        defer { controller.terminate() }

        controller.setPresented(true)
        try await eventually { controller.frameImageForTesting?.size == NSSize(width: 1, height: 1) }
        try await eventually { controller.controlSupportForTesting != nil }
        XCTAssertTrue(controller.controlButtonForTesting.performPrimaryAction())
        try await eventually { controller.screenInteractionStateForTesting == .ready(touch: true, keyboard: false) }
        try await eventually { await control.counts().liveOpenings == 2 }
        feed.send(width: 2, height: 2)
        try await eventually { controller.statusForTesting.contains("Live video") }
        XCTAssertEqual(controller.screenInteractionStateForTesting, .ready(touch: true, keyboard: false),
                       "The same screen at another size moves no normalized touch")
    }

    func testLiveRotationEndsTheRecordingInsteadOfSplicingGeometry() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("live-rotation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let feed = LiveScreenFeed()
        let controller = RealDevicePaneViewController(
            control: RealDeviceControlFake(live: [.live(feed.screen)]),
            captureDirectory: directory,
            revealCapture: { _ in }
        )
        _ = controller.view
        defer { controller.terminate() }

        controller.setPresented(true)
        feed.send(width: 48, height: 64)
        try await eventually { controller.frameImageForTesting?.size == NSSize(width: 48, height: 64) }
        controller.toggleRecording()
        try await eventually { controller.recordingHasStartedForTesting }
        feed.send(width: 64, height: 48)
        try await eventually { controller.frameImageForTesting?.size == NSSize(width: 64, height: 48) }
        try await eventually { controller.recordingHasFinishedForTesting }
        XCTAssertFalse(feed.isStopped, "Rotating keeps the live stream; only the movie ends")
    }

    // MARK: - Broadcast

    func testABroadcastIsShownLiveOverWiFi() async throws {
        let feed = LiveScreenFeed(route: .broadcast)
        let control = RealDeviceControlFake(live: [.live(feed.screen)])
        let controller = RealDevicePaneViewController(control: control)
        _ = controller.view
        defer { controller.terminate() }

        controller.setPresented(true)
        try await eventually { await control.counts().liveOpenings == 1 }
        feed.send(width: 6, height: 13)
        try await eventually { controller.frameImageForTesting?.size == NSSize(width: 6, height: 13) }
        XCTAssertTrue(controller.statusForTesting.contains("Live broadcast"))
        XCTAssertFalse(controller.statusForTesting.contains("Live video"))
        XCTAssertFalse(controller.statusForTesting.contains("Preview fallback"))
        XCTAssertEqual(controller.shareStatus, .live, "a broadcast is live to everyone taking the tab's pictures")
        let screenshots = await control.counts().screenshots
        XCTAssertEqual(screenshots, 0, "A broadcasting phone is not also polled for screenshots")

        controller.setPresented(false)
        try await eventually { feed.isStopped }
    }

    /// A Wi-Fi phone has no live video until it broadcasts, and the pane hears a broadcast that
    /// starts after it settled for screenshots.
    func testABroadcastThatStartsLaterReachesThePaneShowingThatPhone() async throws {
        let broadcasts = NotificationCenter()
        let feed = LiveScreenFeed(route: .broadcast)
        let control = RealDeviceControlFake(
            interval: .milliseconds(20), live: [.unavailable(.notUSB), .live(feed.screen)]
        )
        let controller = RealDevicePaneViewController(control: control, broadcastCenter: broadcasts)
        _ = controller.view
        defer { controller.terminate() }

        controller.setPresented(true)
        try await eventually { controller.frameImageForTesting != nil }
        XCTAssertTrue(controller.statusForTesting.contains("Preview fallback"))

        broadcasts.post(PhoneBroadcastDidChange(device: otherPhysicalDeviceTestID))
        try await Task.sleep(for: .milliseconds(100))
        let openings = await control.counts().liveOpenings
        XCTAssertEqual(openings, 1, "another phone's broadcast is not this pane's")

        broadcasts.post(PhoneBroadcastDidChange(device: physicalDeviceTestFixture.id))
        try await eventually { await control.counts().liveOpenings == 2 }
        feed.send(width: 6, height: 13)
        try await eventually { controller.statusForTesting.contains("Live broadcast") }
        let screenshots = await control.counts().screenshots
        try await Task.sleep(for: .milliseconds(100))
        let later = await control.counts().screenshots
        XCTAssertEqual(screenshots, later, "Screenshots stop once the broadcast takes over")
    }

    /// A pane nobody looks at asks for nothing, and the cable's video already on screen stays: the
    /// cable wins.
    func testABroadcastLeavesAHiddenPaneAndTheCablesVideoAlone() async throws {
        let broadcasts = NotificationCenter()
        let hiddenControl = RealDeviceControlFake(live: [.unavailable(.notUSB)])
        let hidden = RealDevicePaneViewController(control: hiddenControl, broadcastCenter: broadcasts)
        _ = hidden.view
        defer { hidden.terminate() }
        hidden.setPresented(true)
        try await eventually { hidden.frameImageForTesting != nil }
        hidden.setPresented(false)

        let cable = LiveScreenFeed()
        let cabledControl = RealDeviceControlFake(live: [.live(cable.screen)])
        let cabled = RealDevicePaneViewController(control: cabledControl, broadcastCenter: broadcasts)
        _ = cabled.view
        defer { cabled.terminate() }
        cabled.setPresented(true)
        cable.send(width: 6, height: 13)
        try await eventually { cabled.statusForTesting.contains("Live video") }

        broadcasts.post(PhoneBroadcastDidChange(device: physicalDeviceTestFixture.id))
        try await Task.sleep(for: .milliseconds(100))
        let hiddenOpenings = await hiddenControl.counts().liveOpenings
        let cabledOpenings = await cabledControl.counts().liveOpenings
        XCTAssertEqual(hiddenOpenings, 1, "a hidden pane nobody watches opens nothing")
        XCTAssertEqual(cabledOpenings, 1, "the cable's video is not opened again")
        XCTAssertFalse(cable.isStopped)
        XCTAssertTrue(cabled.statusForTesting.contains("Live video"))
    }

    /// The person plugs in the phone the pane shows by its broadcast: the cable's video takes over
    /// and the broadcast's screen closes, so the phone stops encoding.
    func testPluggingInAPhoneShownByItsBroadcastHandsItToTheCable() async throws {
        let broadcast = LiveScreenFeed(route: .broadcast)
        let cable = LiveScreenFeed()
        let control = RealDeviceControlFake(live: [.live(broadcast.screen), .live(cable.screen)])
        let presence = CabledIPhonePresence(
            watcher: nil, discover: { return [cabledPhysicalDeviceTestFixture] }, schedule: [.zero]
        )
        let controller = RealDevicePaneViewController(control: control, presence: presence)
        _ = controller.view
        defer { controller.terminate() }

        controller.setPresented(true)
        broadcast.send(width: 6, height: 13)
        try await eventually { controller.statusForTesting.contains("Live broadcast") }

        presence.serialsChanged([cabledPhysicalDeviceTestFixture.id.usbSerialNumber])
        try await eventually { await control.counts().liveOpenings == 2 }
        let opened = await control.liveOpenedDevices()
        XCTAssertEqual(opened.map(\.connection), [.localNetwork, .usb], "the cable opens only for a phone on USB")
        try await eventually { broadcast.isStopped }
        cable.send(width: 12, height: 26)
        try await eventually { controller.statusForTesting.contains("Live video") }
        XCTAssertTrue(controller.statusForTesting.contains("USB"))
        XCTAssertFalse(controller.statusForTesting.contains("Live broadcast"))
    }

    /// The phone stopped broadcasting: screenshots carry on and say why, and live video is asked
    /// for again after the usual wait, as when the cable's video ends.
    func testAnEndedBroadcastFallsBackAndIsAskedForAgain() async throws {
        let first = LiveScreenFeed(route: .broadcast)
        let second = LiveScreenFeed(route: .broadcast)
        let control = RealDeviceControlFake(
            interval: .milliseconds(20), live: [.live(first.screen), .live(second.screen)]
        )
        let controller = RealDevicePaneViewController(control: control, liveRetryInterval: .milliseconds(200))
        _ = controller.view
        defer { controller.terminate() }

        controller.setPresented(true)
        first.send(width: 6, height: 13)
        try await eventually { controller.statusForTesting.contains("Live broadcast") }
        first.end()
        try await eventually { controller.statusForTesting.contains("Preview fallback · Live video stopped") }
        let screenshots = await control.counts().screenshots
        XCTAssertGreaterThan(screenshots, 0)
        try await eventually { await control.counts().liveOpenings == 2 }
        second.send(width: 6, height: 13)
        try await eventually { controller.statusForTesting.contains("Live broadcast") }
    }

    // MARK: - Sharing

    func testTheIPhoneTabKeepsTheSharedScreenContract() async throws {
        try await SharedScreenSourceContract.verify(IPhoneTabFixture())
    }

    /// A broadcast is one more way the same tab's pictures arrive, not a screen of its own.
    func testTheIPhoneTabKeepsTheSharedScreenContractOverABroadcast() async throws {
        try await SharedScreenSourceContract.verify(IPhoneTabFixture(route: .broadcast))
    }

    func testTheLastSecondsFollowRecordingInTheMenuAndShowInTheStatusLine() async throws {
        let feed = LiveScreenFeed()
        let controller = RealDevicePaneViewController(
            preferredDeviceID: physicalDeviceTestFixture.id, control: RealDeviceControlFake(live: [.live(feed.screen)])
        )
        _ = controller.view
        defer { controller.terminate() }
        controller.setPresented(true)
        feed.send(width: 6, height: 13)
        try await eventually { controller.shareStatus == .live }

        let titles = controller.screenMenuEntries().menuTitles
        let record = try XCTUnwrap(titles.firstIndex(of: "Record Video"))
        XCTAssertEqual(Array(titles[(record + 1)...(record + 2)]), ["Keep the Last 30 Seconds", "Send Last 30 Seconds"],
                       "the same two rows follow recording on every kind of screen")

        controller.toggleKeepingLastSeconds()
        defer { if controller.isKeepingLastSeconds { controller.toggleKeepingLastSeconds() } }
        XCTAssertTrue(controller.isKeepingLastSeconds)
        XCTAssertTrue(controller.statusForTesting.contains("Keeping the last 30 seconds"))
    }

    /// The person's own phone: the chat's agent sees it only while they allow it from its menu,
    /// and the tab says so while it stands.
    func testThePersonLetsTheAgentSeeTheirPhoneFromItsMenu() async throws {
        let feed = LiveScreenFeed()
        let controller = RealDevicePaneViewController(
            preferredDeviceID: physicalDeviceTestFixture.id, control: RealDeviceControlFake(live: [.live(feed.screen)])
        )
        _ = controller.view
        defer { controller.terminate() }
        controller.setPresented(true)
        feed.send(width: 6, height: 13)
        try await eventually { controller.shareStatus == .live }

        XCTAssertTrue(controller.shareTraits.isPersonal)
        XCTAssertFalse(AgentScreenView.mayView(controller), "nobody has allowed it yet")
        let titles = controller.screenMenuEntries().menuTitles
        let send = try XCTUnwrap(titles.firstIndex(of: "Send Last 30 Seconds"))
        XCTAssertEqual(titles[send + 1], "Let the Agent See This Screen", "the permission follows what can be sent")

        let row = try XCTUnwrap(controller.screenMenuEntries().compactMap(\.item).first {
            $0.title == "Let the Agent See This Screen"
        })
        XCTAssertFalse(row.isSelected)
        row.onChoose?()

        XCTAssertTrue(AgentScreenView.mayView(controller))
        XCTAssertTrue(controller.statusForTesting.contains("The agent can see this screen"))
        controller.toggleAgentView()
        XCTAssertFalse(AgentScreenView.mayView(controller))
        XCTAssertFalse(controller.statusForTesting.contains("The agent can see this screen"))

        // The permission names the phone it was given for, so one given for another phone, as
        // when the tab switches phones, allows nothing here.
        controller.agentViewGrant = SharedScreenID(iPhone: try XCTUnwrap(PhysicalDeviceID("00008101-000F0A1B2C3D401E")))
        XCTAssertNotNil(controller.shareScreenID)
        XCTAssertFalse(AgentScreenView.mayView(controller))
    }

    func testALiveFrameKeepsTheTimeItReachedTheMac() async throws {
        let feed = LiveScreenFeed()
        let controller = RealDevicePaneViewController(
            preferredDeviceID: physicalDeviceTestFixture.id, control: RealDeviceControlFake(live: [.live(feed.screen)])
        )
        _ = controller.view
        defer { controller.terminate() }
        let watcher = RecordingScreenConsumer()
        controller.addShareConsumer(SharedScreenConsumerID(), consumer: watcher)
        let arrived = DispatchTime.now().uptimeNanoseconds - 40_000_000
        feed.send(width: 6, height: 13, arrivedUptimeNanoseconds: arrived)
        try await eventually { watcher.pictures.last?.time == SharedScreenTime(uptimeNanoseconds: arrived) }
    }

    /// A restored tab nobody has opened yet: a paired phone watching it finds the iPhone, keeps
    /// its video coming while the tab stays hidden, and lets it go when it leaves.
    func testAWatchingPhoneKeepsAHiddenTabsVideoUntilItLeaves() async throws {
        let feed = LiveScreenFeed()
        let control = RealDeviceControlFake(live: [.live(feed.screen)])
        let controller = RealDevicePaneViewController(
            preferredDeviceID: physicalDeviceTestFixture.id, control: control
        )
        _ = controller.view
        defer { controller.terminate() }
        let watcher = RecordingScreenConsumer()
        let viewer = SharedScreenConsumerID()
        XCTAssertEqual(controller.shareScreenID, SharedScreenID(iPhone: physicalDeviceTestFixture.id))

        controller.addShareConsumer(viewer, consumer: watcher)
        try await eventually { await control.counts().liveOpenings == 1 }
        feed.send(width: 6, height: 13)
        try await eventually { watcher.pictures.count == 1 }

        XCTAssertFalse(controller.isPresentedForTesting)
        XCTAssertEqual(controller.shareStatus, .live)
        XCTAssertEqual(controller.shareScreenName, physicalDeviceTestFixture.name)
        XCTAssertEqual(controller.shareRuntimeName, physicalDeviceTestFixture.runtimeName)
        XCTAssertTrue(controller.statusForTesting.contains("Shown on iPhone"))
        XCTAssertGreaterThan(watcher.changes, 0, "the phone heard the tab go from connecting to live")

        controller.removeShareConsumer(viewer)
        try await eventually { feed.isStopped }
        XCTAssertFalse(controller.statusForTesting.contains("Shown on iPhone"))
    }

    func testAPhoneArrivingGetsThePictureOnScreenAndCannotTouchThePhone() async throws {
        let feed = LiveScreenFeed()
        let control = RealDeviceControlFake(live: [.live(feed.screen)])
        let controller = RealDevicePaneViewController(control: control)
        _ = controller.view
        defer { controller.terminate() }
        controller.setPresented(true)
        try await eventually { await control.counts().liveOpenings == 1 }
        feed.send(width: 6, height: 13)
        try await eventually { controller.frameImageForTesting != nil }

        let watcher = RecordingScreenConsumer()
        let viewer = SharedScreenConsumerID()
        controller.addShareConsumer(viewer, consumer: watcher)
        XCTAssertEqual(watcher.pictures.count, 1, "the phone does not wait for the screen to change")

        var tapOutcome: SharedScreenInputOutcome?
        controller.shareTap(at: CGPoint(x: 0.5, y: 0.5), from: viewer) { tapOutcome = $0 }
        XCTAssertEqual(tapOutcome, .refused(.viewOnly))
        XCTAssertEqual(controller.shareTouch(.began, at: CGPoint(x: 0.5, y: 0.5), from: viewer), .refused(.viewOnly))
        XCTAssertNil(controller.shareTouchOwner)
        XCTAssertEqual(controller.shareTraits.input, .none, "the center offers it to watch only")
        let inputs = await control.inputs()
        XCTAssertTrue(inputs.isEmpty)

        controller.removeShareConsumer(viewer)
        feed.send(width: 6, height: 13)
        try await eventually { controller.frameImageForTesting != nil }
        XCTAssertFalse(feed.isStopped, "the tab is still on screen, so its video stays")
    }

    private func eventually(
        timeout: Duration = .seconds(3),
        _ condition: @MainActor () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !(await condition()) {
            guard clock.now < deadline else {
                XCTFail("Timed out waiting for the physical-device pane.")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

private let physicalDeviceTestFixture = PhysicalDevice(
    id: PhysicalDeviceID("00008140-000C208C1108801C")!,
    coreDeviceIdentifier: UUID(uuidString: "ECE91967-105E-5BAE-9110-E49CBB0DEBD3")!,
    name: "David’s iPhone",
    productType: "iPhone17,1",
    osVersion: "26.6.2",
    connection: .localNetwork,
    developerModeEnabled: true,
    developerServicesAvailable: true
)

/// The same phone once it is plugged in, as CoreDevice then lists it.
private let cabledPhysicalDeviceTestFixture = PhysicalDevice(
    id: physicalDeviceTestFixture.id,
    coreDeviceIdentifier: physicalDeviceTestFixture.coreDeviceIdentifier,
    name: physicalDeviceTestFixture.name,
    productType: physicalDeviceTestFixture.productType,
    osVersion: physicalDeviceTestFixture.osVersion,
    connection: .usb,
    developerModeEnabled: true,
    developerServicesAvailable: true
)

private let otherPhysicalDeviceTestID = PhysicalDeviceID("00008101-000F0A1B2C3D401E")!

/// The iPhone tab as the shared-screen contract drives it: a restored tab nobody has opened, its
/// phone ready to stream over the cable or by its broadcast.
@MainActor
private final class IPhoneTabFixture: SharedScreenSourceFixture {
    private let route: PhysicalDeviceLiveRoute
    private var phones: [ObjectIdentifier: (control: RealDeviceControlFake, feed: LiveScreenFeed)] = [:]

    init(route: PhysicalDeviceLiveRoute = .cable) {
        self.route = route
    }

    func makeHiddenSource() async throws -> RealDevicePaneViewController {
        let feed = LiveScreenFeed(route: route)
        let control = RealDeviceControlFake(live: [.live(feed.screen)])
        let controller = RealDevicePaneViewController(preferredDeviceID: physicalDeviceTestFixture.id, control: control)
        _ = controller.view
        phones[ObjectIdentifier(controller)] = (control, feed)
        return controller
    }

    func isCapturing(_ source: RealDevicePaneViewController) async -> Bool {
        guard let phone = phones[ObjectIdentifier(source)] else { return false }
        return await phone.control.counts().liveOpenings > 0 && !phone.feed.isStopped
    }

    func showNewPicture(on source: RealDevicePaneViewController) async throws {
        phones[ObjectIdentifier(source)]?.feed.send(width: 6, height: 13)
    }

    func close(_ source: RealDevicePaneViewController) {
        source.terminate()
        phones[ObjectIdentifier(source)] = nil
    }
}

/// A live stream the test drives: frames it sends, an end it chooses, and whether the pane
/// stopped it. It comes over the cable unless it is the phone's broadcast.
private final class LiveScreenFeed: Sendable {
    let screen: PhysicalDeviceLiveScreen
    private let continuation: AsyncStream<PhysicalDeviceLiveFrame>.Continuation
    private let stopped = OSAllocatedUnfairLock(initialState: false)

    init(route: PhysicalDeviceLiveRoute = .cable) {
        let (frames, continuation) = AsyncStream.makeStream(
            of: PhysicalDeviceLiveFrame.self, bufferingPolicy: .bufferingNewest(1)
        )
        self.continuation = continuation
        let stopped = stopped
        screen = PhysicalDeviceLiveScreen(frames: frames, route: route, stop: {
            stopped.withLock { $0 = true }
            continuation.finish()
        })
    }

    var isStopped: Bool { stopped.withLock { $0 } }

    func send(width: Int, height: Int, arrivedUptimeNanoseconds: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        continuation.yield(PhysicalDeviceLiveFrame(
            image: context.makeImage()!, surface: nil, arrivedUptimeNanoseconds: arrivedUptimeNanoseconds
        ))
    }

    /// The cable came out: the stream finishes without the pane asking.
    func end() { continuation.finish() }
}

private actor RealDeviceControlFake: PhysicalDeviceControlling {
    nonisolated let frameInterval: Duration
    private var frame: Data?
    nonisolated let supportsLiveTouch: Bool
    nonisolated let supportsKeyboardInput: Bool
    struct Counts: Sendable {
        var available = 0
        var screenshots = 0
        var preparations = 0
        var liveOpenings = 0
    }

    private let failure: PhysicalDeviceControlError?
    private var support: PhysicalDeviceControlSupport
    private var screenshotFailure: PhysicalDeviceControlError?
    private let preparedSupport: PhysicalDeviceControlSupport?
    private let preparationFailure: PhysicalDeviceControlError?
    private var callCounts = Counts()
    private var sentInputs: [PhysicalDeviceInput] = []
    private var liveOpenings: [PhysicalDeviceLiveScreenOpening]
    private var liveOpened: [PhysicalDevice] = []

    init(
        failure: PhysicalDeviceControlError? = nil,
        support: PhysicalDeviceControlSupport = .unavailable(.mediaStreamingUnavailable),
        preparedSupport: PhysicalDeviceControlSupport? = nil,
        preparationFailure: PhysicalDeviceControlError? = nil,
        screenshotFailure: PhysicalDeviceControlError? = nil,
        liveTouch: Bool = false,
        keyboardInput: Bool = false,
        frame: Data? = nil,
        interval: Duration = .seconds(1),
        live: [PhysicalDeviceLiveScreenOpening] = []
    ) {
        liveOpenings = live
        self.frame = frame
        frameInterval = interval
        self.failure = failure
        self.support = support
        self.preparedSupport = preparedSupport
        self.preparationFailure = preparationFailure
        self.screenshotFailure = screenshotFailure
        supportsLiveTouch = liveTouch
        supportsKeyboardInput = keyboardInput
    }

    func replaceFrame(_ frame: Data) { self.frame = frame }

    func failScreenshot() { screenshotFailure = .invalidScreenshot }

    func installTooling() {
        screenshotFailure = nil
        support = .available(supportedMediaFeatures: 140)
    }

    func counts() -> Counts { callCounts }
    func inputs() -> [PhysicalDeviceInput] { sentInputs }
    /// The phone each live opening was asked for, as the pane knew it then.
    func liveOpenedDevices() -> [PhysicalDevice] { liveOpened }

    func availableDevices() async throws -> [PhysicalDevice] {
        callCounts.available += 1
        if let failure { throw failure }
        return [physicalDeviceTestFixture]
    }

    func controlSupport(of device: PhysicalDevice) async throws -> PhysicalDeviceControlSupport {
        if callCounts.preparations > 0, let preparedSupport { return preparedSupport }
        return support
    }

    func prepareControl(of device: PhysicalDevice) async throws {
        callCounts.preparations += 1
        if let preparationFailure { throw preparationFailure }
    }

    func sendInput(_ input: PhysicalDeviceInput, to device: PhysicalDevice) async throws {
        sentInputs.append(input)
    }

    func openLiveScreen(of device: PhysicalDevice, among catalogue: [PhysicalDevice]) async
        -> PhysicalDeviceLiveScreenOpening {
        callCounts.liveOpenings += 1
        liveOpened.append(device)
        // Each scripted outcome is used once; a control scripted for live video then finds no
        // live route, as a pulled cable would, and one never scripted has none at all.
        guard !liveOpenings.isEmpty else {
            return callCounts.liveOpenings == 1 ? .unavailable(.unsupported) : .unavailable(.notUSB)
        }
        return liveOpenings.removeFirst()
    }

    func screenshot(of device: PhysicalDevice) async throws -> Data {
        callCounts.screenshots += 1
        if let screenshotFailure { throw screenshotFailure }
        return frame ?? Data(base64Encoded: Self.onePixelPNG)!
    }

    private static let onePixelPNG =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/"
        + "ScLhWQAAAABJRU5ErkJggg=="
}

@MainActor
private final class PhysicalDeviceInputAuthorizerFake: PhysicalDeviceInputAuthorizing {
    private let approval: Bool
    private var decisions: [PhysicalDeviceID: Bool] = [:]

    init(approval: Bool) {
        self.approval = approval
    }

    func decision(for deviceID: PhysicalDeviceID) -> Bool? {
        decisions[deviceID]
    }

    func resetDecision(for deviceID: PhysicalDeviceID) {
        decisions.removeValue(forKey: deviceID)
    }

    func revokeDecision(for deviceID: PhysicalDeviceID) {
        decisions.removeValue(forKey: deviceID)
    }

    func authorize(
        device: PhysicalDevice,
        in window: NSWindow?,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        decisions[device.id] = approval
        completion(approval)
    }
}
