import XCTest

/// Launches the app on demo data and captures every main screen (attached to the test results; CI uploads them).
/// Also checks the core interactions work: tabs, opening a decision, voice orb, Control, a new agent task sheet.
final class ScreenshotTests: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    func launch(tab: String = "inbox", control: Bool = false, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"] + extra
        app.launchEnvironment["JARVIS_TAB"] = tab
        if control { app.launchEnvironment["JARVIS_CONTROL"] = "1" }
        app.launch()
        return app
    }

    func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    func test01_Tabs() {
        for (i, tab) in [("Inbox", "inbox"), ("Talk", "talk"), ("Servers", "servers"), ("Agents", "agents"), ("Plan", "plan")].enumerated() {
            let app = launch(tab: tab.1)
            XCTAssertTrue(app.navigationBars[tab.0].waitForExistence(timeout: 10), tab.0)
            sleep(2)
            shot(app, "0\(i + 1)-\(tab.1)")
            app.terminate()
        }
    }

    /// A tapped notification opens exactly that message, and leads on to the servers or the conversation.
    func test06_Notification() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launchEnvironment["JARVIS_NOTICE"] = "ops:demo"
        app.launch()
        let text = app.staticTexts["notice.text"]
        XCTAssertTrue(text.waitForExistence(timeout: 10))
        let whole = expectation(for: NSPredicate(format: "label CONTAINS 'versions nobody uses'"), evaluatedWith: text)
        wait(for: [whole], timeout: 5)
        shot(app, "13-notification")
        app.buttons["notice.servers"].tap()
        XCTAssertTrue(app.navigationBars["Servers"].waitForExistence(timeout: 5))
        XCTAssertFalse(text.exists)
    }

    func test07_Servers() {
        let app = launch(tab: "servers", extra: ["-one-server"])
        XCTAssertTrue(app.buttons["servers.computer"].waitForExistence(timeout: 10))
        app.swipeUp()
        sleep(1)
        shot(app, "14-servers-more")
        let row = app.buttons["servers.app"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.navigationBars["shop"].waitForExistence(timeout: 5))
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'shop-web-1'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["shop-web-1"].waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "14b-server-log")
    }

    func test07b_AllServers() {
        let app = launch(tab: "servers")
        let host = app.buttons["servers.host.main"]
        XCTAssertTrue(host.waitForExistence(timeout: 10))
        for _ in 0..<4 where !host.isHittable { app.swipeUp() }
        sleep(1)
        shot(app, "15-all-servers")
        host.tap()
        let web = app.buttons["servers.container.shop-web-1"]
        XCTAssertTrue(web.waitForExistence(timeout: 5))
        shot(app, "15b-server")
        for _ in 0..<4 where !web.isHittable { app.swipeUp() }
        web.tap()
        XCTAssertTrue(app.buttons["servers.restart"].waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "15c-container")
    }

    func test09_LeadJob() {
        let app = launch(tab: "agents")
        let job = app.buttons["agents.job"].firstMatch
        XCTAssertTrue(job.waitForExistence(timeout: 10))
        sleep(1)
        shot(app, "18-agents-jobs")
        job.tap()
        XCTAssertTrue(app.navigationBars["Job"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Landing page price"].waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "18b-job")
    }

    func test08_Team() {
        let app = launch(tab: "agents")
        let team = app.buttons["agents.team"]
        XCTAssertTrue(app.navigationBars["Agents"].waitForExistence(timeout: 10))
        for _ in 0..<6 where !(team.exists && team.isHittable) { app.swipeUp() }
        team.tap()
        XCTAssertTrue(app.navigationBars["Team"].waitForExistence(timeout: 5))
        sleep(2)
        shot(app, "15-team")
        let run = app.buttons["team.run"].firstMatch
        XCTAssertTrue(run.waitForExistence(timeout: 5))
        run.tap()
        XCTAssertTrue(app.navigationBars["Team run"].waitForExistence(timeout: 5))
        sleep(2)
        shot(app, "16-team-run")
        app.swipeUp()
        sleep(1)
        shot(app, "17-team-org-chart")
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
        app.buttons["control.emailReplies"].tap()
        XCTAssertTrue(app.navigationBars["Email replies"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["dana@example.com"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["emailReplies.save"].isEnabled) // nothing changed yet
        shot(app, "06b-email-replies")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Autonomy"].tap()
        XCTAssertTrue(app.navigationBars["Autonomy"].waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "07-autonomy")
        app.navigationBars.buttons.firstMatch.tap()
        for _ in 0..<4 where !app.buttons["control.passwords"].isHittable { app.swipeUp() }        // further down on a small screen
        app.buttons["control.passwords"].tap()
        XCTAssertTrue(app.navigationBars["Passwords"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["GitHub"].waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "07b-passwords")
        app.navigationBars.buttons.firstMatch.tap()
        app.swipeUp()
        if app.buttons["Voice"].waitForExistence(timeout: 3) { app.buttons["Voice"].tap(); sleep(1); shot(app, "08-voice"); app.swipeUp(); sleep(1); shot(app, "08b-voice-elevenlabs"); app.navigationBars.buttons.firstMatch.tap() }
        if app.buttons["Memory"].waitForExistence(timeout: 3) { app.buttons["Memory"].tap(); sleep(1); shot(app, "09-memory"); app.navigationBars.buttons.firstMatch.tap() }
        if app.buttons["Routines"].waitForExistence(timeout: 3) { app.buttons["Routines"].tap(); sleep(1); shot(app, "10-routines") }
    }

    func test04_NewTaskAndTyping() {
        let app = launch(tab: "agents")
        let plus = app.buttons["agents.new"]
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
        let input = app.textViews["composer.input"].exists ? app.textViews["composer.input"] : app.textFields["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("hey")
        app.buttons["composer.send"].tap()
        XCTAssertTrue(app.staticTexts["Hey. Quiet afternoon so far."].waitForExistence(timeout: 8))
        shot(app, "12-talk-sent")
    }

    /// One tap records hands-free; Delete throws it away; holding and letting go sends. The first tap may meet iOS's
    /// microphone question: the recording must still start once it is answered.
    func test05b_VoiceMessage() {
        let app = launch(tab: "talk")
        let mic = app.descendants(matching: .any)["composer.record"].firstMatch
        XCTAssertTrue(mic.waitForExistence(timeout: 10))
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.exists { allow.tap() }     // left by an earlier try
        mic.tap()
        let drop = app.buttons["composer.record.delete"]
        // A slow build machine can take 20 seconds to show the question.
        let end = Date().addingTimeInterval(60)
        while !drop.exists && Date() < end {
            if allow.exists { allow.tap() }
            _ = drop.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(drop.exists, "one tap keeps recording without the finger")
        sleep(3)
        XCTAssertTrue(drop.exists)
        XCTAssertTrue(app.buttons["composer.record.send"].exists)
        XCTAssertNotEqual(app.staticTexts["composer.record.time"].label, "0:00")
        shot(app, "12b-voice-recording")
        drop.tap()
        XCTAssertTrue(app.descendants(matching: .any)["composer.input"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(drop.exists)
        // Hold, slide up: locked, and it goes on after the finger leaves.
        let c = mic.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        c.press(forDuration: 1.2, thenDragTo: c.withOffset(CGVector(dx: 0, dy: -110)))
        XCTAssertTrue(drop.waitForExistence(timeout: 5), "sliding up locks the recording")
        drop.tap()
        // Hold, slide left: gone.
        XCTAssertTrue(mic.waitForExistence(timeout: 5))
        c.press(forDuration: 1.2, thenDragTo: c.withOffset(CGVector(dx: -140, dy: 0)))
        XCTAssertTrue(mic.waitForExistence(timeout: 5))
        XCTAssertFalse(drop.exists)
    }

    func test08_AppConnectors() {
        let app = launch(control: true)
        XCTAssertTrue(app.navigationBars["Control"].waitForExistence(timeout: 10))
        let apps = app.buttons["Apps & accounts"]
        for _ in 0..<4 where !apps.exists { app.swipeUp() }
        XCTAssertTrue(apps.waitForExistence(timeout: 5))
        apps.tap()
        XCTAssertTrue(app.navigationBars["Apps & accounts"].waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "15-apps")
        app.staticTexts["Momentum"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Momentum"].waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "16-app-connector")
        let ops = app.buttons["What Jarvis can do here"]
        for _ in 0..<3 where !ops.exists { app.swipeUp() }
        if ops.waitForExistence(timeout: 3) { ops.tap(); sleep(1); shot(app, "17-app-operations") }
    }
}
