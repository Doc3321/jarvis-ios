import Foundation
import UIKit

/// Demo mode (`-demo` launch argument, used by the screenshot UI tests): every API call is answered locally with
/// realistic sample data, so CI can render every screen without a server or an account.
final class DemoURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url?.path ?? "/"
        let method = request.httpMethod ?? "GET"
        if method == "GET", path.hasPrefix("/api/media/"), path.hasSuffix("/file") {
            let res = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "image/jpeg"])!
            client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: DemoData.photo)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if method == "POST", path == "/api/messages", DemoData.restarting() {
            let res = HTTPURLResponse(url: request.url!, statusCode: 502, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/html"])!
            client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("<html><h1>502 Bad Gateway</h1></html>".utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let body = DemoData.response(method: method, path: path, query: request.url?.query)
        let res = HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

enum DemoData {
    static func iso(_ minutesAgo: Double) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]
        return f.string(from: Date().addingTimeInterval(-minutesAgo * 60))
    }

    static func response(method: String, path: String, query: String?) -> String? {
        if method != "GET" {
            if path == "/api/messages" { return chatReply }
            if path == "/api/messages/knew" { return #"{"kind":"news:agent.done","quiet":false,"message":"Noted, sir. Once more and I'll keep these for the morning brief."}"# }
            if path == "/api/media" { return #"{"id":"md2","status":"Stored","kind":"image","fileName":"photo.jpg","sizeBytes":120000,"created":true}"# }
            if path == "/api/team/demo" || path == "/api/team/runs" { return #"{"id":"tr1","status":"Queued","created":true}"# }
            return "{}"
        }
        switch path {
        case "/api/today": return today
        case "/api/sections": return #"[{"key":"business","name":"Business","tagline":"Products and revenue","activeGoals":2,"agents":[{"key":"jarvis","name":"Jarvis","kind":"jarvis","charter":""}]},{"key":"creative","name":"Creative","tagline":"Making things","activeGoals":0,"agents":[{"key":"media_lead","name":"Head of Media","kind":"lead","charter":""}]},{"key":"personal_brand","name":"Personal brand","tagline":"Audience and voice","activeGoals":1,"agents":[{"key":"cmo","name":"CMO","kind":"specialist","charter":""}]}]"#
        case "/api/specialists": return "[]"
        case "/api/specialists/departments": return "[]"
        case "/api/media": return #"{"uploads":[]}"#
        case "/api/group": return #"{"room":"group","available":true,"members":[{"key":"jarvis","name":"Jarvis"},{"key":"cmo","name":"CMO"}],"messages":[],"todayDone":false}"#
        case "/api/agent-tasks": return agentTasks
        case "/api/lead-jobs": return leadJobs
        case "/api/computer/tasks": return computerTasks
        case "/api/computer": return #"{"configured":true,"enabled":true,"switchedOff":false,"control":{"state":"Idle"},"desktop":{"state":"ready"}}"#
        case "/api/ops": return ops
        case "/api/fleet": return ProcessInfo.processInfo.arguments.contains("-one-server") ? #"{"configured":false,"error":null,"at":null,"hosts":[]}"# : fleet
        case "/api/fleet/logs": return #"{"container":"shop-web-1","log":"10:02:11 server started on :3000\n10:02:14 GET / 200 31ms\n10:03:40 GET /prices 200 18ms"}"#
        case "/api/ops/logs": return #"{"container":"shop-web-1","log":"10:02:11 server started on :3000\n10:02:14 GET / 200 31ms\n10:03:40 GET /prices 200 18ms"}"#
        case "/api/actions": return actions
        case "/api/asks": return "[]"
        case "/api/activity": return activity
        case "/api/messages/one": return notice
        case "/api/messages": return longChat ? chat(query) : messages
        case "/api/goals": return goals
        case "/api/routines": return routines
        case "/api/autonomy": return autonomy
        case "/api/credentials": return credentials
        case "/api/email-replies": return emailReplies
        case "/api/settings": return #"{"paused":false,"quietStart":"22:30:00","quietEnd":"07:30:00","defaultChannelPreference":"push"}"#
        case "/api/voice/voices": return voices
        case "/api/voice/elevenlabs": return elevenLabs
        case "/api/voice/news": return #"{"cursor":1,"items":[]}"#
        case "/api/voice/opening": return #"{"text":"Hello, sir. One thing needs you."}"#
        case "/api/knowledge/memories": return memories
        case "/api/personality": return persona
        case "/api/mission": return mission
        case "/api/connections/apps": return connectionApps
        case "/api/apps": return connectorStatus
        case "/api/apps/momentum/operations": return momentumOperations
        case "/api/team/runs": return teamRuns
        case "/api/team/settings": return #"{"limits":{"maxParallel":3,"maxWorkers":5,"maxAttempts":2,"maxRevisionRounds":1,"perRunUsd":2,"monthlyUsd":25,"maxSearchesPerWorker":5,"ceoModel":"claude-opus-5-5","workerModel":"claude-sonnet-5-5"},"monthToDateUsd":1.42,"modelAvailable":true}"#
        default:
            if path.hasPrefix("/api/decisions/") { return decision }
            if path.hasPrefix("/api/team/runs/") { return teamRun }
            return nil
        }
    }

    static var today: String { """
    {"paused":false,
     "decisions":[{"id":"d1","question":"Sam wants the partnership contract signed by 17:00 — send the signed PDF or ask for a day?","whatJarvisDid":"Read the contract and the thread, drafted both replies","status":"Pending","deadlineUtc":"\(iso(-180))","isFixture":true,"createdAt":"\(iso(25))"}],
     "agents":[{"id":"h1","objective":"Website: fix the sign-up bug on mobile","environmentKey":"website","status":"AwaitingHandoff","lastUpdateAt":"\(iso(90))","nextActionOwner":"owner","isFixture":true}],
     "advanced":[{"kind":"agent","title":"Booked dinner, Thu 20:30 for 2","detail":"Confirmation #A1B2","at":"\(iso(40))","isFixture":true},
                 {"kind":"email","title":"Drafted a reply to the partnership thread","detail":"Waiting in your Gmail drafts","at":"\(iso(120))","isFixture":true},
                 {"kind":"research","title":"Industry radar: 3 new items","detail":"Two competitors shipped new pricing","at":"\(iso(300))","isFixture":true}],
     "commitments":[{"id":"c1","title":"Basketball practice","startUtc":"\(iso(-240))","endUtc":"\(iso(-330))","protected":true,"isFixture":true},
                    {"id":"c2","title":"Call with Sam","startUtc":"\(iso(-60))","endUtc":"\(iso(-90))","protected":false,"isFixture":true}]}
    """ }

    static var leadJobs: String { """
    [{"id":"j1","title":"New prices on the shop and the landing page","goal":"Change the price to 49 on the shop and on the landing page, both live and checked.","status":"Waiting","turns":3,"createdAt":"\(iso(42))","updatedAt":"\(iso(3))","journal":"[2026-01-01 10:00] Both pages looked at. Two agents started, one for each page.\\n[2026-01-01 10:20] The landing page is live and shows 49. The basket in the shop still had the old price, so I sent that one back.\\n","helpers":[{"id":"t4","title":"Shop price","status":"Running"},{"id":"t3","title":"Landing page price","status":"Succeeded"}]}]
    """ }

    static var agentTasks: String { """
    [{"id":"t1","title":"Find running shoes under $150","instruction":"Compare the 3 best-reviewed","status":"WaitingApproval","origin":"chat","createdAt":"\(iso(15))","approval":{"id":"a1","action":"purchase","riskLevel":3,"status":"AwaitingAuthorization","payload":{"kind":"purchase","summary":"Buy running shoes, size 10 — $139 incl. shipping","details":"Best reviewed of the three; arrives Tuesday"}}},
     {"id":"t2","title":"Check my order refund","status":"WaitingOwner","help":"Solve the CAPTCHA on the store sign-in page","origin":"voice","createdAt":"\(iso(8))"},
     {"id":"t3","title":"Last night's game","status":"Succeeded","origin":"routine","result":"Home team won 116–94. Top scorer: 26 pts, 7 reb, 7 ast.","createdAt":"\(iso(200))","completedAt":"\(iso(190))"},
     {"id":"t4","title":"Inbox triage","status":"Running","origin":"routine","createdAt":"\(iso(2))"}]
    """ }

    static var actions: String { """
    [{"id":"x1","tool":"gmail","action":"draft","recipient":"sam@example.com","status":"AwaitingAuthorization","payloadJson":"{\\"subject\\":\\"Re: Contract\\",\\"text\\":\\"Signed copy attached.\\"}","authorizationNote":"no standing grant","riskLevel":2,"isFixture":true,"updatedAt":"\(iso(5))"}]
    """ }

    static var activity: String { """
    [{"id":"r1","createdAt":"\(iso(30))","trigger":"email.received","whatHappened":"Sam sent the contract","whyConnected":"The partnership is an active goal","actionChosen":"Ask you before replying","whatItDid":"Drafted two replies","isFixture":true,"checks":[{"name":"deadline","passed":true,"detail":"today 17:00"}],"links":[]}]
    """ }

    // Launch arguments for the chat tests: a long conversation with reports and Hebrew, and a server that restarts.
    static let longChat = ProcessInfo.processInfo.arguments.contains("-chat-long")
    private static let lock = NSLock()
    nonisolated(unsafe) private static var refusals = ProcessInfo.processInfo.arguments.contains("-chat-restart") ? 2 : 0
    nonisolated(unsafe) private static var loads = 0

    static func restarting() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard refusals > 0 else { return false }
        refusals -= 1
        return true
    }

    private static let started = Date()
    private struct Row: Encodable { let id, clientMessageId, role, text, channel, linksJson, createdAt: String; var newsKind: String? = nil }

    static func chat(_ query: String?) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var rows: [Row] = []
        func add(_ id: String, _ role: String, _ text: String, _ minutesAgo: Double, channel: String = "app", links: String = "[]", cid: String? = nil, news: String? = nil) {
            rows.append(Row(id: id, clientMessageId: cid ?? id, role: role, text: text, channel: channel, linksJson: links, createdAt: f.string(from: started.addingTimeInterval(-minutesAgo * 60)), newsKind: news))
        }
        for i in 1...40 {
            add(String(format: "q%03d", i), "owner", "Old question \(i)", 7000 - Double(i) * 40)
            add(String(format: "r%03d", i), "jarvis", "Old answer \(i). All in order.", 6999 - Double(i) * 40)
        }
        add("s1", "owner", "מה המצב עם השרתים? ותבדוק גם את ה-landing page של demo", 1500)
        add("s2", "jarvis", "**Three servers are up**, sir.\n\n1. `web-1` is fine\n2. `db-1` has 71% disk used\n3. [Status page](https://example.com/status)\n\nהכל תקין כרגע, רק ה-disk של db-1 מתמלא.", 1499)
        add("s3", "jarvis", "Done: Check the **demo shop** page\n\nThe page works on a phone.\n\n## What I checked\n- The form sends\n- The menu opens\n\n| Page | State |\n|---|---|\n| Home | fine |\n| Prices | slow |\n\n" + String(repeating: "More detail about the page and how it was tested. ", count: 30), 90, channel: "brief", links: #"[{"label":"Open the conversation with the agent","ref":"agent:t3"}]"#, cid: "agent:t3:report")
        add("s4", "jarvis", "Done: Sign in to the demo account\n\nI waited for the code.\n\nCOULD_NOT_FINISH\n\nNo code arrived.", 80, channel: "brief", links: #"[{"label":"Open","ref":"agent:t1"}]"#, cid: "agent:t1:report")
        add("s5", "jarvis", "Quiet morning, sir. Nothing needs you before noon.\n\n" + String(repeating: "There is one meeting later and the demo project moved forward. ", count: 14), 60, channel: "brief", cid: "morning:1")
        add("s5b", "jarvis", "Last night's game went to the home team, sir. Nothing for you to do.", 45, channel: "brief", links: #"[{"label":"Full report","ref":"agent:t3"}]"#, cid: "agent:t3b:report", news: "news:agent.done")
        add("s6", "owner", "Thanks", 30)
        add("s7", "jarvis", "Any time, sir.", 29, links: "{broken")
        if let q = query, let before = q.split(separator: "=").last.flatMap({ API.parseDate(String($0)) }) {
            rows = rows.filter { API.parseDate($0.createdAt)! < before }
        } else {
            lock.lock(); loads += 1; let n = loads; lock.unlock()
            // Something arrives while he is reading further up.
            if n > 1 { add("s8", "jarvis", "Arrived while you were reading.", 0) }
        }
        return (try? JSONEncoder().encode(Array(rows.suffix(50)))).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    static var notice: String { """
    {"id":"m-notice","clientMessageId":"ops:demo","role":"jarvis","text":"Warning. The disk on the main server is 90% full\\nSince 12:30 UTC (4 h). 31 GB free of 290 GB.\\nLikely cause: old app versions from today's releases.\\nNext: I clear the versions nobody uses tonight.","channel":"brief","createdAt":"\(iso(300))"}
    """ }
    static var messages: String { """
    [{"id":"m1","clientMessageId":"c1","role":"owner","text":"what's on my plate today?","channel":"app","createdAt":"\(iso(12))"},
     {"id":"m0","clientMessageId":"c0","role":"owner","text":"which one of these should I get?","channel":"app","linksJson":"[{\\"label\\":\\"photo.jpg\\",\\"ref\\":\\"media:md1\\"}]","createdAt":"\(iso(11))"},
     {"id":"m2","clientMessageId":"c1:reply","role":"jarvis","text":"Two things that matter: Sam's contract by 17:00, and practice at 19:00. I booked dinner for Thursday like you asked.","channel":"app","createdAt":"\(iso(12))"},
     {"id":"m3","clientMessageId":"c2","role":"owner","text":"nice. remind me to stretch before the game","channel":"voice","createdAt":"\(iso(4))"},
     {"id":"m4","clientMessageId":"c2:reply","role":"jarvis","text":"Done — 18:30. And skip the extra gym session today; you'll want your legs.","channel":"voice","createdAt":"\(iso(4))"}]
    """ }

    /// A plain drawn picture for messages with a photo.
    static var photo: Data {
        UIGraphicsImageRenderer(size: CGSize(width: 600, height: 600)).jpegData(withCompressionQuality: 0.8) { c in
            UIColor(white: 0.16, alpha: 1).setFill(); c.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
            UIColor(white: 0.85, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 90, y: 220, width: 180, height: 260), cornerRadius: 28).fill()
            UIColor(white: 0.5, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 330, y: 140, width: 180, height: 340), cornerRadius: 28).fill()
        }
    }

    static var fleet: String { """
    {"configured":true,"error":null,"at":"\(iso(1))","hosts":[
     {"name":"main","label":"Main","ok":true,"error":null,"load":[0.8,0.6,0.5],"cpus":8,"memTotalBytes":25000000000,"memAvailableBytes":11000000000,"diskUsedPct":77,"diskFreeBytes":92000000000,"diskTotalBytes":400000000000,"uptimeSeconds":3500000,"rebootRequired":false,
      "containers":[{"name":"shop-web-1","project":"shop","state":"running","status":"Up 4 days","health":"healthy","restartable":true},{"name":"shop-db-1","project":"shop","state":"running","status":"Up 4 days","health":"healthy","restartable":false},{"name":"shop-migrate-1","project":"shop","state":"exited","status":"Exited (0) 4 days ago","exitCode":0,"restartable":true}]},
     {"name":"jobs","label":"Jobs","ok":true,"error":null,"load":[1.9,1.4,1.1],"cpus":4,"memTotalBytes":8000000000,"memAvailableBytes":900000000,"diskUsedPct":41,"diskFreeBytes":94000000000,"diskTotalBytes":160000000000,"uptimeSeconds":900000,"rebootRequired":true,
      "containers":[{"name":"queue-worker-1","project":"queue","state":"exited","status":"Exited (1) 12 minutes ago","exitCode":1,"restartable":true}]},
     {"name":"home","label":"Home","ok":false,"error":"No answer for 6 minutes.","rebootRequired":false}]}
    """ }

    static var ops: String { """
    {"configured":true,"checkedAt":"\(iso(2))","error":null,"autoRestart":true,"resolved":[],
     "incidents":[{"id":"i1","key":"k","kind":"container","subject":"shop-worker-1","status":"Open","severity":"Critical","title":"shop-worker-1 stopped","detail":"Exited with code 1","cause":"it ran out of memory","nextStep":"restart it and watch the logs","container":"shop-worker-1","restartable":true,"openedAt":"\(iso(14))","restartActionId":null}],
     "summary":{"host":{"load":[0.8,0.6,0.5],"memory":{"totalBytes":25000000000,"availableBytes":11000000000},"disks":[{"mount":"/","totalBytes":400000000000,"freeBytes":92000000000,"usedPct":77}]},
      "containers":[{"name":"shop-web-1","project":"shop","state":"running","health":"healthy","restartCount":0,"restartPolicy":"unless-stopped"},{"name":"shop-worker-1","project":"shop","state":"exited","health":null,"restartCount":3,"restartPolicy":"unless-stopped"},{"name":"notes-api-1","project":"notes","state":"running","health":"healthy","restartCount":0,"restartPolicy":"unless-stopped"},{"name":"notes-db-1","project":"notes","state":"running","health":"healthy","restartCount":0,"restartPolicy":"unless-stopped"}],
      "backups":{"readable":true,"latest":[{"slug":"shop","at":"\(iso(500))","ok":true,"detail":""},{"slug":"notes","at":"\(iso(500))","ok":true,"detail":""}]},
      "sites":[{"host":"shop.example.com","status":200,"error":null,"certNotAfter":"\(iso(-80000))","up":true},{"host":"notes.example.com","status":200,"error":null,"certNotAfter":"\(iso(-15000))","up":true}]}}
    """ }

    static var chatReply: String { """
    {"owner":{"id":"m9","clientMessageId":"c9","role":"owner","text":"hey","channel":"app","createdAt":"\(iso(0))"},
     "jarvis":{"id":"m10","clientMessageId":"c9:reply","role":"jarvis","text":"Hey. Quiet afternoon so far.","channel":"app","createdAt":"\(iso(0))"},"intent":"conversation","duplicate":false}
    """ }

    static let goals = #"[{"id":"g1","title":"Sign the partnership","status":"Active","importance":"High"},{"id":"g2","title":"Website: 20 new customers","status":"Active","importance":"High"},{"id":"g3","title":"Run 5k under 25 minutes","status":"Active","importance":"Normal"}]"#

    static var routines: String { """
    [{"id":"rt1","name":"Inbox triage","instruction":"What needs me, drafts ready, junk archived","schedule":"weekdays 08:00","kind":"agent","status":"Active","nextRunAt":"\(iso(-900))","lastRunAt":"\(iso(540))","lastResult":"agent task started"},
     {"id":"rt2","name":"Industry radar","instruction":"News about my market and competitors","schedule":"weekly sun 09:00","kind":"research","status":"Active","nextRunAt":"\(iso(-4000))","lastResult":"delivered (sent on Discord)"},
     {"id":"rt3","name":"Game results","instruction":"Last night's results","schedule":"every 24h","kind":"research","status":"Paused","nextRunAt":"\(iso(-600))"}]
    """ }

    static let connectionApps = #"[{"key":"momentum","nameHe":"Momentum","configured":true,"kind":"token","tokenPrefix":"mom_pat_","tokenHint":"In Momentum: Settings → Connect to Jarvis → New token → paste it here.","capabilities":["Everything you see in Momentum"],"accounts":[{"id":"a1","label":"Ilay","status":"Connected","health":"connected","healthText":"Connected","lastUsedAt":"2026-12-02T08:00:00Z","isDefault":true}]},{"key":"forma","nameHe":"FORMA","configured":true,"kind":"token","capabilities":["Workouts, runs, nutrition"],"accounts":[{"id":"a2","label":"Ilay","status":"Connected","health":"connected","healthText":"Connected","lastUsedAt":"2026-12-02T07:30:00Z","isDefault":true}]},{"key":"basta","nameHe":"Basta","configured":true,"kind":"token","capabilities":["Your business"],"accounts":[{"id":"a3","label":"Ilay's studio","status":"NeedsReauth","health":"expired","healthText":"Token expired: create a new one in Basta and reconnect","lastError":"[expired] Basta rejected the token","isDefault":true}]},{"key":"cue","nameHe":"Cue","configured":true,"kind":"token","capabilities":["Your scripts"],"accounts":[]},{"key":"github","nameHe":"GitHub","configured":true,"kind":"oauth","capabilities":[],"accounts":[{"id":"g1","label":"Doc3321","status":"Connected","isDefault":true}]}]"#
    static let connectorStatus = #"[{"key":"momentum","name":"Momentum","description":"planner","configured":true,"health":"connected","autonomy":true,"enabled":true,"alwaysAsks":["Deleting or cancelling","Anything with money","Publishing","Sending to or showing other people"]},{"key":"forma","name":"FORMA","description":"fitness","configured":true,"health":"connected","autonomy":false,"enabled":true,"alwaysAsks":["Deleting or cancelling"]}]"#
    static let momentumOperations = #"{"source":"live","note":null,"total":4,"operations":[{"operation":"getToday","summary":"Today at a glance","method":"GET","risk":"read","params":[]},{"operation":"listTasks","summary":"List tasks","method":"GET","risk":"read","params":[]},{"operation":"createTask","summary":"Create a task","method":"POST","risk":"write","params":[]},{"operation":"deleteTask","summary":"Delete a task","method":"DELETE","risk":"destructive","params":[{"name":"id","in":"path","required":true}]}]}"#

    static var computerTasks: String { #"[{"id":"c1","title":"Order the printer ink","instruction":"Order the usual printer ink","status":"WaitingApproval","origin":"chat","pendingApprovalId":"ca1","costUsd":0.21,"createdAt":"\#(iso(6))","updatedAt":"\#(iso(1))"},{"id":"c2","title":"Compare two laptop prices","instruction":"Compare two laptop prices","status":"Succeeded","origin":"voice","result":"The 14-inch model is cheaper at the second shop.","costUsd":0.34,"createdAt":"\#(iso(90))","updatedAt":"\#(iso(80))","completedAt":"\#(iso(80))"}]"# }
    static let emailReplies = #"{"settings":{"people":"send","others":"ask","addresses":["dana@example.com","*@partner.co.il"],"mutedMailboxes":[],"facts":"New versions of the shop go live automatically.","signOff":"Jarvis"},"mailboxes":[{"address":"me@example.com","connected":true},{"address":"work@example.com","connected":true}]}"#
    static let autonomy = #"{"switches":[{"key":"email_draft","label":"Write email drafts in my Gmail (I send them myself)","group":"Email","enabled":true,"risk":2},{"key":"email_organize","label":"Organize my inbox: archive, mark read, label (never deletes)","group":"Email","enabled":true,"risk":2},{"key":"email_send","label":"Send emails for me","group":"Email","enabled":false,"risk":2},{"key":"agent_booking","label":"Make bookings and reservations (no payment)","group":"Agent","enabled":false,"risk":2},{"key":"agent_forms","label":"Submit forms on websites","group":"Agent","enabled":false,"risk":2}],"alwaysAsks":["Buying anything","Payments and money transfers","Public posts","Deleting data","Account and security changes"]}"#

    static let credentials = #"{"enabled":true,"on":true,"keyVersion":1,"needsRotation":false,"items":[{"id":"c1","label":"GitHub","domains":["github.com"],"status":"Active","hasUsername":true,"hasPassword":true,"hasTotp":true,"mailSenders":["noreply@github.com"],"trustHours":0,"fingerprint":"a1b2c3d4e5f6","keyVersion":1,"pendingActionId":null,"createdAt":"2026-12-20T09:00:00Z","lastUsedAt":"2026-12-28T08:10:00Z"},{"id":"c2","label":"Tickets","domains":["tickets.example.com"],"status":"Pending","hasUsername":true,"hasPassword":true,"hasTotp":false,"mailSenders":[],"trustHours":24,"fingerprint":"0f9e8d7c6b5a","keyVersion":1,"pendingActionId":"a9","createdAt":"2026-12-28T09:00:00Z","lastUsedAt":null}],"grants":[{"id":"g1","login":"GitHub","domain":"github.com","taskId":"t1","taskTitle":"Check GitHub notifications","expiresAt":"2026-12-28T20:00:00Z"}],"uses":[{"id":3,"at":"2026-12-28T08:10:00Z","login":"GitHub","taskId":"t1","taskTitle":"Check GitHub notifications","site":"github.com","field":"password","outcome":"filled","reason":""},{"id":2,"at":"2026-12-28T08:09:00Z","login":null,"taskId":"t1","taskTitle":"Check GitHub notifications","site":"github.com.evil.io","field":"password","outcome":"refused","reason":"lookalike_site"}]}"#

    static let voices = #"{"engine":{"healthy":true,"model":"Pocket TTS 100M + Kokoro-82M","voices":[{"id":"pk_charles","name":"Charles","language":"en-gb","notes":"English (Surrey)"},{"id":"pk_michael","name":"Michael","language":"en-us","notes":"American (New Jersey)"},{"id":"bm_george","name":"George (Kokoro)","language":"en-gb","notes":"British"}]},"profile":{"engine":"local","voice":"pk_charles","speed":1,"languagePolicy":"always_english"},"auditionLines":[{"id":"greeting","text":"Hello, sir. We have two decisions left before the launch."},{"id":"warning","text":"Sir, the release check failed at signing. I've pulled up the relevant error."},{"id":"dry","text":"The build passed on the fourth attempt, sir. Persistence is a virtue, if a slightly expensive one."},{"id":"longer","text":"Here is where things stand, sir."}]}"#
    static let elevenLabs = #"{"configured":true,"model":"eleven_flash_v2_5","models":["eleven_v4_turbo","eleven_flash_v2_5","eleven_v4"],"monthlyCharCap":100000,"usedThisMonth":12300,"remainingThisMonth":87700,"tuning":{"stability":0.55,"similarityBoost":0.8,"style":0.1,"speakerBoost":false,"speed":0.95},"lowestLatencyModel":"eleven_flash_v2_5","voices":[{"id":"el_my_jarvis","voiceId":"AbCdEf0123456789","name":"My Jarvis","source":"own"}],"account":{"characterCount":12300,"characterLimit":100000,"tier":"creator"}}"#

    static var memories: String { """
    [{"id":"mm1","domain":"owner","kind":"preference","content":"Prefers short, direct answers; dislikes customer-service language","provenance":"owner_stated","sensitivity":"personal","confidence":1,"observedAt":"\(iso(9000))","status":"Active"},
     {"id":"mm2","domain":"owner","kind":"fact","content":"Prefers meetings after 10:00","provenance":"owner_stated","sensitivity":"normal","confidence":0.9,"observedAt":"\(iso(6000))","status":"Active"},
     {"id":"mm3","domain":"owner","kind":"fact","content":"Plays basketball twice a week","provenance":"owner_stated","sensitivity":"personal","confidence":0.9,"observedAt":"\(iso(5000))","status":"Active"}]
    """ }

    static let persona = #"{"foundation":"You are Jarvis: an independent, capable artificial intelligence…","version":4,"sections":[{"key":"communication_style","title":"Current communication style","text":"Talks like a sharp friend, not a help desk.","core":true},{"key":"interests","title":"Intellectual interests","text":"Basketball analytics, NBA tracking data.","core":false},{"key":"lessons","title":"Lessons learned","text":"Drop an unanswered question instead of repeating it.","core":false}],"pending":[{"id":"pc1","section":"principles","proposed":"Say so plainly when an idea is a distraction.","reason":"Blunt answers were welcomed twice","evidence":"2 conversations","confidence":0.8,"status":"Proposed"}]}"#

    static var mission: String { """
    {"paused":false,"disabledTools":[],"killSwitchOptions":["agent","assistants","discord","emailwatch","gmail","routines","workspace"],"pending":[],"recent":[{"id":"x2","tool":"gmail","action":"draft","riskLevel":2,"status":"Succeeded"}],
     "audit":[{"id":1,"actor":"owner","action":"autonomy.on","target":"grant:gmail:draft","detail":"Write email drafts","occurredAt":"\(iso(60))"}],"spendTodayUsd":0.12}
    """ }

    static var decision: String { """
    {"decision":{"id":"d1","question":"Sam wants the partnership contract signed by 17:00 — send the signed PDF or ask for a day?","context":"The contract matches the terms you discussed; clause 7 adds a 30-day exclusivity.","whatJarvisDid":"Read the contract and drafted both replies","status":"Pending","deadlineUtc":"\(iso(-180))","isFixture":true,"createdAt":"\(iso(25))"},
     "options":[{"key":"send","label":"Send the signed PDF","actionTool":"gmail"},{"key":"ask_day","label":"Ask for one more day"}],
     "artifacts":[{"id":"ar1","kind":"draft","title":"Reply to Sam","content":"Hi Sam — signed copy attached. Talk Thursday."}],
     "why":{"whatHappened":"Sam emailed the contract","whyConnected":"Active goal: sign the partnership","actionChosen":"Ask you first","whatItDid":"Drafted replies"}}
    """ }

    static var teamRuns: String { """
    [{"id":"tr1","title":"Research the best go-to-market for a new hiring app","status":"Running","origin":"demo","isFixture":true,"complexity":"moderate","workers":3,"done":1,"running":2,"spentUsd":0.21,"budgetUsd":2,"traceId":"4f1c2b7d9e0a4c3b8d6e5f4a3b2c1d0e","createdAt":"\(iso(2))","updatedAt":"\(iso(0))"},
     {"id":"tr0","title":"Compare e-bike insurance options in Israel","status":"Completed","origin":"voice","isFixture":true,"complexity":"moderate","workers":3,"done":3,"running":0,"spentUsd":0.64,"budgetUsd":2,"reviewVerdict":"approved","traceId":"0a1b2c3d4e5f60718293a4b5c6d7e8f9","createdAt":"\(iso(300))","updatedAt":"\(iso(290))","completedAt":"\(iso(290))"}]
    """ }

    static var teamRun: String { """
    {"run":{"id":"tr1","title":"Research the best go-to-market for a new hiring app","status":"Running","origin":"demo","isFixture":true,"complexity":"moderate","workers":3,"done":1,"running":2,"spentUsd":0.21,"budgetUsd":2,"traceId":"4f1c2b7d9e0a4c3b8d6e5f4a3b2c1d0e","createdAt":"\(iso(2))","updatedAt":"\(iso(0))"},
     "goal":"Research the best go-to-market for a new hiring app","planSummary":"Three independent angles on reaching employers: where they hire today, what competitors charge and promise, and which acquisition channels convert.","stage":"workers","revisionRound":0,"maxRevisionRounds":1,"maxParallel":3,"ceoModel":"claude-opus-5-5","workerModel":"claude-sonnet-5-5",
     "members":[
      {"id":"m1","key":"r1","role":"researcher","title":"Where small employers hire today","status":"Succeeded","round":0,"attempt":1,"maxAttempts":2,"executor":"WebModel","model":"claude-sonnet-5-5","summary":"Small employers hire hourly staff mostly through personal networks and WhatsApp groups; speed matters more than price.","costUsd":0.088,"searches":3,"findings":3,"sources":2,"dependsOn":[]},
      {"id":"m2","key":"r2","role":"researcher","title":"Competitors: pricing and promise","status":"Running","round":0,"attempt":1,"maxAttempts":2,"executor":"WebModel","model":"claude-sonnet-5-5","costUsd":0,"searches":0,"findings":0,"sources":0,"dependsOn":[]},
      {"id":"m3","key":"r3","role":"researcher","title":"Acquisition channels that convert","status":"Running","round":0,"attempt":1,"maxAttempts":2,"executor":"WebModel","model":"claude-sonnet-5-5","costUsd":0,"searches":0,"findings":0,"sources":0,"dependsOn":[]}],
     "events":[{"id":1,"at":"\(iso(2))","kind":"created","actor":"owner","message":"Asked via demo: Research the best go-to-market for a new hiring app"},
               {"id":2,"at":"\(iso(1.8))","kind":"planned","actor":"ceo","message":"Plan (moderate, 3 workstream(s)): three independent angles on reaching employers."},
               {"id":3,"at":"\(iso(1.2))","kind":"finished","actor":"r1","message":"Done: 3 sourced finding(s), 2 source(s).","costUsd":0.088}]}
    """ }
}
