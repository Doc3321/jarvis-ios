import XCTest

private struct Row: ChatRow {
    var id: String
    var clientMessageId = "c"
    var role = "jarvis"
    var text = ""
    var channel = "app"
    var createdAt = Date(timeIntervalSince1970: 0)
    var linksJson: String?
}

/// The conversation: its rules (run directly) and how it behaves in the hand.
extension ScreenshotTests {
    func test09_ChatRules() {
        func row(_ n: Int) -> Row { Row(id: "\(n)", createdAt: Date(timeIntervalSince1970: Double(n))) }
        XCTAssertEqual(ChatRules.merge([row(3), row(4)], [row(1), row(3)]).map(\.id), ["1", "3", "4"])
        XCTAssertTrue(ChatRules.mergeLatest([row(1)], (100..<150).map(row)).reset, "no silent hole after a long absence")
        XCTAssertFalse(ChatRules.mergeLatest([row(1)], [row(1), row(2)]).reset)
        XCTAssertEqual(ChatRules.answered([Row(id: "1", clientMessageId: "a"), Row(id: "2", clientMessageId: "b:reply")]), ["b"], "saved isn't answered")

        for s in [nil, 0, 401, 429, 502, 503, 504] as [Int?] { XCTAssertEqual(ChatRules.afterFailure(status: s, attempts: 40), .waiting) }
        XCTAssertEqual(ChatRules.afterFailure(status: 500, attempts: 1), .waiting)
        XCTAssertEqual(ChatRules.afterFailure(status: 500, attempts: 5), .failed)
        XCTAssertEqual(ChatRules.afterFailure(status: 400, attempts: 1), .failed)
        for s in [400, 404, 500, 502, 503] { XCTAssertNil(ChatRules.sayError(s, nil).rangeOfCharacter(from: .decimalDigits)) }

        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Jerusalem")!
        let now = Date(timeIntervalSince1970: 1_798_372_800)      // 27 Dec 2026, 12:00 UTC
        XCTAssertEqual(ChatRules.dayLabel(now.addingTimeInterval(-13.5 * 3600), now: now, calendar: cal), "Today", "00:30 in Israel")
        XCTAssertEqual(ChatRules.dayLabel(now.addingTimeInterval(-14.5 * 3600), now: now, calendar: cal), "Yesterday")
        XCTAssertEqual(ChatRules.dayLabel(now.addingTimeInterval(-3 * 86400), now: now, calendar: cal), "Thu 24 December")

        let link = #"[{"label":"Open","ref":"agent:77"}]"#
        let done = ChatRules.report(Row(id: "1", text: "Done: Check the **shop**\n\nAll good.", channel: "brief", linksJson: link))
        XCTAssertEqual(done?.title, "Check the shop"); XCTAssertEqual(done?.state, .done); XCTAssertEqual(done?.agentId, "77"); XCTAssertEqual(done?.body, "All good.")
        let late = ChatRules.report(Row(id: "1", text: "Done: Sign in\n\nI waited.\n\n**COULD_NOT_FINISH**\n\nNo access.", channel: "brief", linksJson: link))
        XCTAssertEqual(late?.state, .failed, "unfinished work never says done"); XCTAssertEqual(late?.body.contains("COULD_NOT"), false)
        XCTAssertNil(ChatRules.report(Row(id: "1", text: "The shop page works on a phone, sir.", channel: "brief", linksJson: link)), "his own words are a message")
        XCTAssertNil(ChatRules.report(Row(id: "1", text: "Quiet day, sir.", channel: "brief")))
        XCTAssertNil(ChatRules.report(Row(id: "1", text: String(repeating: "x ", count: 400))))
        XCTAssertEqual(ChatRules.links("{broken"), [])
        XCTAssertEqual(ChatRules.approveLabel(tool: "agent", action: "agent_step", kind: "payment"), "Pay"); XCTAssertEqual(ChatRules.approveLabel(tool: "x", action: "y"), "Approve")
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(ChatRules.weekday(Date(timeIntervalSince1970: 0), utc), "thu")

        let titles = ["Fix the menu on the shop page", "Write the menu text", "Check the printer"]
        XCTAssertEqual(ChatRules.matching("the shop menu task", in: titles), [0], "both words, not one of two")
        XCTAssertEqual(ChatRules.matching("menu", in: titles), [0, 1]); XCTAssertEqual(ChatRules.matching("the task", in: titles), []); XCTAssertEqual(ChatRules.matching("bank", in: titles), [])

        let live = ["shop-ios", "shop", "salt-and-pepper", "notes"]
        XCTAssertEqual(ChatRules.find("Shop", in: live), "shop"); XCTAssertEqual(ChatRules.find("Salt & Pepper", in: live), "salt-and-pepper")
        XCTAssertEqual(ChatRules.find("the salt and pepper page", in: live), "salt-and-pepper"); XCTAssertNil(ChatRules.find("bank", in: live)); XCTAssertNil(ChatRules.find("", in: live))
        XCTAssertTrue(ChatRules.sayProject("notes", state: "InSync", live: true).contains("is live")); XCTAssertFalse(ChatRules.sayProject("notes", state: "InSync", live: nil).contains("is live"))
        XCTAssertTrue(ChatRules.sayProject("notes", state: "InSync", live: false).contains("isn't answering")); XCTAssertTrue(ChatRules.sayProject("notes", state: "New", live: true).contains("can't tell"))

        XCTAssertTrue(ChatRules.isRTL("**שלום** Sam")); XCTAssertFalse(ChatRules.isRTL("1. Hello שלום"))
        XCTAssertEqual(ChatRules.logLine("\u{26A0}\u{FE0F} careful"), "careful")
        let notes = ChatRules.notes("[2026-12-27T10:00:00Z] first\nsecond line\n[2026-12-27T10:05:00Z] next")
        XCTAssertEqual(notes.map(\.text), ["first\nsecond line", "next"])
        XCTAssertEqual(ChatRules.markdown("# T\ntext\n- a\n  - b\n1. c\n> q\n---\n```\nx **y**\n```\n| a | b |\n|---|---|\n| 1 | 2 |"), [
            .heading(1, "T"), .paragraph("text"), .item(marker: "•", depth: 0, text: "a"), .item(marker: "•", depth: 1, text: "b"), .item(marker: "1.", depth: 0, text: "c"),
            .quote("q"), .rule, .code("x **y**"), .table([["a", "b"], ["1", "2"]])])
    }

    /// Opens at the bottom, stays put while he reads, loads earlier messages without jumping, and leads back.
    func test09b_ChatReading() {
        let app = launch(tab: "talk", extra: ["-chat-long"])
        XCTAssertTrue(app.staticTexts["Any time, sir."].waitForExistence(timeout: 10))
        sleep(1)
        XCTAssertTrue(app.staticTexts["Any time, sir."].isHittable, "opens at the newest message")
        XCTAssertFalse(app.buttons["chat.latest"].exists)
        shot(app, "20-chat")
        app.swipeDown(); app.swipeDown()
        let latest = app.buttons["chat.latest"]
        XCTAssertTrue(latest.waitForExistence(timeout: 5))
        sleep(2)
        let anchor = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Old answer'")).allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(anchor)
        let label = anchor?.label ?? "", y = anchor?.frame.minY ?? 0
        let new = NSPredicate(format: "label == 'New messages below'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: new, object: latest)], timeout: 25), .completed)
        XCTAssertEqual(app.staticTexts[label].frame.minY, y, accuracy: 3, "an arriving message doesn't move what he reads")
        shot(app, "21-chat-reading")
        let earlier = app.buttons["chat.earlier"]
        for _ in 0..<12 where !(earlier.exists && earlier.isHittable) { app.swipeDown() }
        XCTAssertTrue(earlier.isHittable)
        earlier.tap()
        XCTAssertTrue(app.buttons["chat.latest"].exists)
        for _ in 0..<14 where !app.staticTexts["Old question 1"].exists { app.swipeDown() }
        XCTAssertTrue(app.staticTexts["Old question 1"].waitForExistence(timeout: 5))
        shot(app, "22-chat-earlier")
        app.buttons["chat.latest"].tap()
        XCTAssertTrue(app.staticTexts["Arrived while you were reading."].waitForExistence(timeout: 5))
    }

    /// Jarvis restarts while he sends: calm words, no error number, and it goes through by itself.
    func test09c_ChatRestart() {
        let app = launch(tab: "talk", extra: ["-chat-restart"])
        let input = app.textViews["composer.input"].exists ? app.textViews["composer.input"] : app.textFields["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("hey")
        app.buttons["composer.send"].tap()
        XCTAssertTrue(app.staticTexts["outgoing.waiting"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["chat.latest"].waitForExistence(timeout: 2), "he is at the bottom: nothing covers what he sent")
        shot(app, "23-chat-restarting")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '502'")).count, 0)
        XCTAssertTrue(app.staticTexts["Hey. Quiet afternoon so far."].waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts["outgoing.waiting"].exists)
    }

    /// An agent's result is one line; the full report opens on tap; holding a message offers Copy.
    func test09d_ChatReports() {
        let app = launch(tab: "talk", extra: ["-chat-long"])
        let report = app.buttons["Done: Check the demo shop page"]
        XCTAssertTrue(report.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Couldn't finish: Sign in to the demo account"].exists)
        let knew = app.buttons["chat.knew"]
        XCTAssertTrue(knew.waitForExistence(timeout: 5), "news that needed nothing from him")
        XCTAssertEqual(app.buttons.matching(identifier: "chat.knew").count, 1, "only there")
        knew.tap()
        XCTAssertTrue(app.staticTexts["chat.knew.said"].waitForExistence(timeout: 5))
        report.tap()
        XCTAssertTrue(app.staticTexts["What I checked"].waitForExistence(timeout: 20))
        sleep(1)
        shot(app, "24-chat-report")
        app.buttons["Done"].firstMatch.tap()
        let words = app.staticTexts["Any time, sir."]
        XCTAssertTrue(words.waitForExistence(timeout: 5))
        sleep(1)
        words.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Copy"].waitForExistence(timeout: 20))
        shot(app, "25-chat-copy")
    }
}
