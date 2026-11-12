import XCTest

/// The owner edits a real account grant, then sees the same authority after app relaunch.
@MainActor
final class ChatPermissionsJourneyUITests: XCTestCase {
    private var application: XCUIApplication?
    private var sandbox: UIScenarioSandbox?

    override func setUpWithError() throws {
        continueAfterFailure = false
        sandbox = try UIScenarioSandbox.make()
    }

    override func tearDownWithError() throws {
        application?.terminate()
        application = nil
        try sandbox?.remove()
        sandbox = nil
    }

    func testAccountPermissionSurvivesRelaunchAndCanBeRevoked() throws {
        let sandbox = try XCTUnwrap(sandbox)
        let fixture = try sandbox.prepareCodexQuestionFixture()
        var app = XCUIApplication()
        _ = sandbox.configure(app)
        fixture.configure(app, scenarioRoot: sandbox.root)
        application = app
        sandbox.launch(app)
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 20))
        // Create a selected chat through the ordinary composer; the synthetic provider asks a
        // question and performs no external work while we visit its permissions.
        let prompt = app.textViews["composer.prompt.text"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 20))
        prompt.click()
        prompt.typeText("Ask me how to review this chat.")
        app.buttons["composer.prompt.submit"].click()
        XCTAssertTrue(app.descendants(matching: .any)["conversation.question.option.density.0"].firstMatch.waitForExistence(timeout: 15))
        openPermissions(app)
        let account = app.descendants(matching: .any)["chat.permissions.feature.codex:default"].firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 15))
        XCTAssertLessThan(account.frame.width, window.frame.width / 2,
                          "Permissions must leave the conversation beside it usable")
        account.click()
        app.popUpButtons["Child permission ceiling"].click()
        let plan = app.menuItems["Plan"]
        XCTAssertTrue(plan.waitForExistence(timeout: 5))
        plan.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        let allow = app.buttons["chat.permissions.allow.codex:default"]
        XCTAssertTrue(allow.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Allow this account"].exists)
        allow.click()
        XCTAssertTrue(app.buttons["Revoke account permission"].waitForExistence(timeout: 5))
        try recordScenarioScreenshot(checkpoint: "permissions-saved", order: 1, title: "Account consent saved",
            description: "The owner grants this selected chat a Plan ceiling on one exact account.",
            journey: "Chat account permissions", in: sandbox, of: window)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        app.typeKey("q", modifierFlags: .command)
        let confirmQuit = app.buttons["Quit"]
        if confirmQuit.waitForExistence(timeout: 2) { confirmQuit.click() }
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10), "Complete a clean quit before relaunch")
        app = XCUIApplication()
        _ = sandbox.configure(app)
        fixture.configure(app, scenarioRoot: sandbox.root)
        application = app
        sandbox.launch(app)
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 20))
        openPermissions(app)
        let restoredAccount = app.descendants(matching: .any)["chat.permissions.feature.codex:default"].firstMatch
        XCTAssertTrue(restoredAccount.waitForExistence(timeout: 15))
        restoredAccount.click()
        let revoke = app.buttons["Revoke account permission"]
        XCTAssertTrue(revoke.waitForExistence(timeout: 5))
        XCTAssertEqual(app.popUpButtons["Child permission ceiling"].value as? String, "Plan")
        XCTAssertTrue(app.buttons["Save account permission"].exists)
        try recordScenarioScreenshot(checkpoint: "permissions-restored", order: 2, title: "Account consent survives relaunch",
            description: "The same provider, login and ceiling are read from the durable grant.",
            journey: "Chat account permissions", in: sandbox, of: app.windows.firstMatch)
        revoke.click()
        XCTAssertTrue(app.buttons["chat.permissions.allow.codex:default"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Allow this account"].exists)
        XCTAssertFalse(revoke.exists)
        try recordScenarioScreenshot(checkpoint: "permissions-revoked", order: 3, title: "Saved consent revoked",
            description: "The owner removes the exact grant without changing the chat's role.",
            journey: "Chat account permissions", in: sandbox, of: app.windows.firstMatch)
    }

    private func openPermissions(_ app: XCUIApplication) {
        app.activate()
        app.menuBars.menuBarItems["View"].click()
        let command = app.menuItems["Permissions"]
        XCTAssertTrue(command.waitForExistence(timeout: 5))
        command.click()
    }
}
