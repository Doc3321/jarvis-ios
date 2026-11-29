import XCTest

/// Launches the app on demo data and captures every main screen (attached to the test results; CI uploads them).
/// Also checks the core interactions work: tabs, opening a decision, voice orb, Control, a new agent task sheet.
final class ScreenshotTests: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    private func launch(tab: String = "inbox", control: Bool = false, dark: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        if dark { app.launchEnvironment["JARVIS_DARK"] = "1" }
        app.launchEnvironment["JARVIS_TAB"] = tab
        if control { app.launchEnvironment["JARVIS_CONTROL"] = "1" }
        app.launch()
        return app
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    func test01_Tabs() {
        let app = launch()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 10))
        sleep(2)
        shot(app, "01-inbox")

        app.tabBars.buttons["Talk"].tap()
        XCTAssertTrue(app.navigationBars["Talk"].waitForExistence(timeout: 5))
        sleep(2)
        shot(app, "02-talk")

        app.tabBars.buttons["Activity"].tap()
        XCTAssertTrue(app.navigationBars["Activity"].waitForExistence(timeout: 5))
        sleep(2)
        shot(app, "03-activity")

        app.tabBars.buttons["Plan"].tap()
        XCTAssertTrue(app.navigationBars["Plan"].waitForExistence(timeout: 5))
        sleep(2)
        shot(app, "04-plan")
    }

    func test02_Decision() {
        let app = launch()
        let card = app.buttons["inbox.decision"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        XCTAssertTrue(app.navigationBars["Decision"].waitForExistence(timeout: 5))
        sleep(2)
        shot(app, "05-decision")
    }

    func test03_Control() {
        let app = launch(control: true)
        XCTAssertTrue(app.navigationBars["Control"].waitForExistence(timeout: 10))
        sleep(1)
        shot(app, "06-control")
        app.buttons["Autonomy"].tap()
        XCTAssertTrue(app.navigationBars["Autonomy"].waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "07-autonomy")
        app.navigationBars.buttons.firstMatch.tap()
        app.swipeUp()
        if app.buttons["Voice"].waitForExistence(timeout: 3) { app.buttons["Voice"].tap(); sleep(1); shot(app, "08-voice"); app.navigationBars.buttons.firstMatch.tap() }
        if app.buttons["Memory"].waitForExistence(timeout: 3) { app.buttons["Memory"].tap(); sleep(1); shot(app, "09-memory"); app.navigationBars.buttons.firstMatch.tap() }
        if app.buttons["Routines"].waitForExistence(timeout: 3) { app.buttons["Routines"].tap(); sleep(1); shot(app, "10-routines") }
    }

    func test04_NewTaskAndTyping() {
        let app = launch(tab: "activity")
        let plus = app.buttons["activity.new"]
        XCTAssertTrue(plus.waitForExistence(timeout: 10))
        plus.tap()
        let field = app.textViews["task.input"].exists ? app.textViews["task.input"] : app.textFields["task.input"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Find guard shoes under 500 NIS")
        shot(app, "11-new-task")
    }

    func test05_TalkSend() {
        let app = launch(tab: "talk")
        let input = app.textViews["talk.input"].exists ? app.textViews["talk.input"] : app.textFields["talk.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("hey")
        app.buttons["talk.send"].tap()
        XCTAssertTrue(app.staticTexts["Hey. Quiet afternoon so far."].waitForExistence(timeout: 8))
        shot(app, "12-talk-sent")
    }

    func test06_Dark() {
        let app = launch(dark: true)
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 10))
        sleep(2)
        shot(app, "13-inbox-dark")
    }
}
