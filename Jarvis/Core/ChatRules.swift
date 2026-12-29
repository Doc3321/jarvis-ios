import Foundation

/// A saved message, as the rules see it.
protocol ChatRow {
    var id: String { get }
    var clientMessageId: String { get }
    var role: String { get }
    var text: String { get }
    var channel: String { get }
    var createdAt: Date { get }
    var linksJson: String? { get }
}

/// Where a message that isn't answered yet stands. waiting = no connection, it sends itself; failed = the server refused it.
enum SendPhase: String, Codable, Sendable { case sending, waiting, failed }

struct ChatLink: Codable, Sendable, Hashable { let label: String; let ref: String }

/// An agent's report or a long brief: one line in the conversation, the whole text on tap.
struct ChatReport: Sendable, Hashable, Identifiable {
    enum State: Sendable { case done, failed, stopped, note }
    let id: String
    let title: String
    let state: State
    let body: String
    let agentId: String?
    let at: Date
}

/// The rules of the conversation, without a screen. The web chat follows the same ones (web/src/lib/chat.ts).
/// Foundation only: the UI tests run them directly.
enum ChatRules {
    static let page = 50

    // MARK: Approvals

    private static let yesByKind: [String: String] = [
        "purchase": "Buy it", "payment": "Pay", "send_message": "Send it", "public_post": "Post it", "submit_form": "Submit the form",
        "booking": "Book it", "sign_up": "Sign up", "account_change": "Change it", "delete": "Delete it",
    ]
    private static let yesByAction: [String: String] = [
        "fleet:deploy_app": "Put it live", "fleet:restart_app": "Restart it", "fleet:cleanup": "Clear it", "fleet:run_command": "Run it", "fleet:delete_data": "Delete it", "fleet:security_change": "Run it", "ops:restart_container": "Restart it",
        "github:merge": "Merge it", "github:merge_release": "Merge it", "github:draft_pr": "Open the draft",
        "github:push_draft_pr": "Open the draft", "gmail:send": "Send it", "gmail:reply": "Send it", "gmail:reply_ask": "Send it",
        "gmail:draft": "Save the draft", "gmail:reply_draft": "Save the draft",
        "kesher:talk_ask": "Send it", "instagram:publish": "Post it", "google_calendar:create_event": "Add the event",
        "credentials:use_credential": "Allow the sign-in",
    ]

    /// The button says what a yes does. "Approve" stays only where the server gives nothing more exact. The list follows web/src/lib/approve.ts, without the names that stay out of this public code.
    static func approveLabel(tool: String, action: String, kind: String? = nil) -> String {
        kind.flatMap { yesByKind[$0] } ?? yesByAction["\(tool):\(action)"] ?? "Approve"
    }

    /// The day as the server's schedules write it: sun, mon…
    static func weekday(_ d: Date, _ calendar: Calendar = .current) -> String {
        ["sun", "mon", "tue", "wed", "thu", "fri", "sat"][calendar.component(.weekday, from: d) - 1]
    }

    // MARK: Messages

    /// Each message once, by time.
    static func merge<M: ChatRow>(_ have: [M], _ rows: [M]) -> [M] {
        var byId = Dictionary(have.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for m in rows { byId[m.id] = m }
        return byId.values.sorted { $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt : $0.id < $1.id }
    }

    /// The newest page arrived. If it doesn't touch what is on screen (away for more than a page), the old part goes, so
    /// there is never a silent hole in the middle; "Earlier messages" brings it back.
    static func mergeLatest<M: ChatRow>(_ have: [M], _ latest: [M]) -> (messages: [M], reset: Bool) {
        let known = Set(have.map(\.id))
        if !have.isEmpty, latest.count >= page, !latest.contains(where: { known.contains($0.id) }) { return (merge([], latest), true) }
        return (merge(have, latest), false)
    }

    /// Messages that are answered: only then may one leave the outbox.
    static func answered<M: ChatRow>(_ rows: [M]) -> Set<String> {
        Set(rows.compactMap { $0.clientMessageId.hasSuffix(":reply") ? String($0.clientMessageId.dropLast(6)) : nil })
    }

    static func dayLabel(_ d: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(d, inSameDayAs: now) { return "Today" }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return "Yesterday" }
        let f = DateFormatter()
        f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: "en_GB")
        f.dateFormat = calendar.component(.year, from: d) == calendar.component(.year, from: now) ? "EEE d MMMM" : "EEE d MMMM yyyy"
        return f.string(from: d)
    }

    // MARK: Sending

    /// `status` nil = no answer at all (offline, connection cut, app in the background).
    static func afterFailure(status: Int?, attempts: Int) -> SendPhase {
        guard let status else { return .waiting }
        if [0, 401, 408, 425, 429, 502, 503, 504].contains(status) { return .waiting }
        if status >= 500 { return attempts < 5 ? .waiting : .failed }     // the server's own error: a few more tries, then he decides
        return .failed
    }

    static func retryDelay(_ attempts: Int) -> Double { [2, 4, 8, 15, 30][min(max(attempts, 1), 5) - 1] }

    /// A calm sentence for a failed request. Never "Error 502".
    static func sayError(_ status: Int, _ message: String?) -> String {
        if let m = message?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty { return m }
        switch status {
        case 502, 503, 504: return "Jarvis is restarting. One moment."
        case 401: return "Sign in to continue."
        case 404: return "That isn't there any more."
        case 413: return "That is too large to send."
        case 429: return "Too many requests at once. One moment."
        case 500...: return "Something went wrong on Jarvis's side. Try again."
        default: return "That didn't work. Try again."
        }
    }

    // MARK: Text

    static func links(_ json: String?) -> [ChatLink] {
        guard let d = json?.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([ChatLink].self, from: d)) ?? []
    }

    /// The placeholder for "only files" and the mark of a cut-off spoken answer are not words.
    static func shownText(_ text: String, hasMedia: Bool) -> String {
        if text == "(attached files)" && hasMedia { return "" }
        return text == "(interrupted)" ? "Stopped before he answered." : text
    }

    /// What the specialists' server stores for a message that is only files.
    static func sentText(_ s: String) -> String { s.isEmpty ? "(attached files)" : s }

    private static let unfinished = #"(?m)^[\s*#`>]*COULD_NOT_FINISH[\s.:*`]*"#
    static func withoutMarker(_ s: String) -> String { s.replacingOccurrences(of: unfinished, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines) }

    static func report<M: ChatRow>(_ m: M) -> ChatReport? {
        guard m.role == "jarvis", m.channel == "brief" else { return nil }
        let agentId = links(m.linksJson).first { $0.ref.hasPrefix("agent:") }.map { String($0.ref.dropFirst(6)) }
        let isAgent = agentId != nil || m.clientMessageId.hasPrefix("agent:")
        if !isAgent && m.text.count <= 400 { return nil }
        let parts = m.text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let first = parts.first ?? "", rest = parts.count > 1 ? parts[1] : ""
        if isAgent {
            let verdicts: [(String, ChatReport.State)] = [("Couldn't finish: ", .failed), ("Cancelled: ", .stopped), ("Done: ", .done)]
            // Since 27 Dec 2026 Jarvis says the result himself, in a sentence with a link to the full report.
            guard let v = verdicts.first(where: { first.hasPrefix($0.0) }) else { return nil }
            let gaveUp = rest.range(of: unfinished, options: .regularExpression) != nil
            return ChatReport(id: m.id, title: plain(String(first.dropFirst(v.0.count))), state: gaveUp ? .failed : v.1, body: withoutMarker(rest), agentId: agentId, at: m.createdAt)
        }
        // A routine starts with its name on its own line; a brief starts with its first sentence, which stays in the text.
        let named = !rest.isEmpty && first.count <= 80 && !(first.last.map { ".!?:".contains($0) } ?? true)
        return ChatReport(id: m.id, title: plain(first), state: .note, body: named ? rest : m.text.trimmingCharacters(in: .whitespacesAndNewlines), agentId: nil, at: m.createdAt)
    }

    /// The words of one line without markdown marks.
    static func plain(_ s: String) -> String {
        var t = s
        for (p, r) in [(#"^\s*(#{1,6}\s+|[-*•]\s+|>\s?)"#, ""), (#"\[([^\]\n]+)\]\([^)\s]+\)"#, "$1"), (#"\*\*(\S.*?)\*\*"#, "$1"), (#"`([^`]+)`"#, "$1")] {
            t = t.replacingOccurrences(of: p, with: r, options: .regularExpression)
        }
        return t
    }

    /// Hebrew or Arabic when the first letter is.
    static func isRTL(_ s: String) -> Bool {
        for u in s.unicodeScalars where u.properties.isAlphabetic {
            return (0x0590...0x08FF).contains(u.value) || (0xFB1D...0xFDFF).contains(u.value) || (0xFE70...0xFEFC).contains(u.value)
        }
        return false
    }

    /// The agent's log marks its own lines with pictures; on screen they are plain words.
    static func isSpoken(_ line: String) -> Bool { line.unicodeScalars.first?.value == 0x1F4AC }
    static func logLine(_ line: String) -> String {
        let marks: Set<UInt32> = [0x1F527, 0x1F4AC, 0x26A0, 0xFE0F, 0x20]
        var s = line.unicodeScalars[...]
        while let u = s.first, marks.contains(u.value) { s = s.dropFirst() }
        return String(String.UnicodeScalarView(s))
    }

    /// Notes he sent an agent mid-run: "[time] text" for each; one with several lines stays one note.
    static func notes(_ log: String?) -> [(at: String, text: String)] {
        var out: [(at: String, text: String)] = []
        for sub in (log ?? "").split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(sub)
            if line.range(of: #"^\[\d{4}-\d\d-\d\d[^\]]*\]"#, options: .regularExpression) != nil, let close = line.firstIndex(of: "]") {
                out.append((String(line[line.index(after: line.startIndex)..<close]), String(line[line.index(after: close)...])))
            } else if let last = out.indices.last { out[last].text += "\n" + line } else if !line.isEmpty { out.append(("", line)) }
        }
        return out.map { ($0.at, $0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }.filter { !$0.text.isEmpty }
    }

    // MARK: Markdown

    enum Block: Hashable, Sendable {
        case heading(Int, String), paragraph(String), quote(String), code(String), item(marker: String, depth: Int, text: String), table([[String]]), rule, gap
    }

    static func markdown(_ text: String) -> [Block] {
        var out: [Block] = []
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let raw = lines[i], line = raw.trimmingCharacters(in: .whitespaces)
            i += 1
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                let fence = String(line.prefix(3))
                var body: [String] = []
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { body.append(lines[i]); i += 1 }
                i += 1
                out.append(.code(body.joined(separator: "\n")))
            } else if isRow(line) {
                var rows = [cells(line)]
                while i < lines.count, isRow(lines[i].trimmingCharacters(in: .whitespaces)) {
                    let c = cells(lines[i]); i += 1
                    if !c.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-: ".contains($0) } }) { rows.append(c) }
                }
                out.append(.table(rows))
            } else if line.isEmpty {
                if let last = out.last, last != .gap { out.append(.gap) }
            } else if line.range(of: #"^([-*_])(\s*\1){2,}$"#, options: .regularExpression) != nil {
                out.append(.rule)
            } else if let r = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                out.append(.heading(line[r].filter { $0 == "#" }.count, String(line[r.upperBound...]).replacingOccurrences(of: #"\s*#+$"#, with: "", options: .regularExpression)))
            } else if let r = line.range(of: #"^([-*•+]|\d{1,3}[.)])\s+"#, options: .regularExpression) {
                let mark = line[r].trimmingCharacters(in: .whitespaces)
                let indent = raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
                out.append(.item(marker: mark.first!.isNumber ? mark : "•", depth: min(3, indent / 2), text: String(line[r.upperBound...])))
            } else if line.hasPrefix(">") {
                out.append(.quote(String(line.dropFirst()).trimmingCharacters(in: .whitespaces)))
            } else {
                out.append(.paragraph(line))
            }
        }
        while out.last == .gap { out.removeLast() }
        return out
    }

    // MARK: spoken status

    /// The project he means: "zoom and loaf" finds zoom-and-loaf, "momentum" finds momentum before momentum-ios.
    static func find(_ said: String, in names: [String]) -> String? {
        func key(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "&", with: "and").filter { $0.isLetter || $0.isNumber } }
        let k = key(said)
        guard k.count >= 2 else { return nil }
        if let exact = names.first(where: { key($0) == k }) { return exact }
        return names.filter { key($0).hasPrefix(k) || (key($0).count >= 3 && k.contains(key($0))) }.min { $0.count < $1.count }
    }

    /// Which titles he can mean, best first (their places in the list): every word he said is in the title, or most of them.
    static func matching(_ said: String, in titles: [String]) -> [Int] {
        func words(_ s: String) -> [String] { s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 2 && !["the", "task", "my", "about", "for"].contains($0) } }
        let asked = words(said)
        guard !asked.isEmpty else { return [] }
        let scored = titles.indices.map { i in (i, asked.filter { w in words(titles[i]).contains { $0.hasPrefix(w) } }.count) }
        return scored.filter { $0.1 * 2 > asked.count }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }.prefix(8).map(\.0)
    }

    /// One project in a sentence Siri can say. `state` is the server's verdict; an unknown one is never called fine.
    static func sayProject(_ name: String, state: String, live: Bool?) -> String {
        if live == false { return "\(name) isn't answering right now." }
        switch state {
        case "InSync": return live == true ? "\(name) is live, with the newest version." : "\(name) has the newest version. I haven't checked that it answers."
        case "Deploy", "Busy": return "\(name): a newer version is on its way out."
        case "Wait": return "\(name): a newer version is waiting for its tests."
        case "Manual": return "\(name) is only updated by hand."
        case "CiFailing": return "\(name): the newest code failed its tests, so the previous version stays live."
        case "Diverged": return "\(name): the live version has work that isn't in the main code yet."
        case "AlreadyTried": return "\(name): the last update didn't go live. The previous version is still running."
        default: return "I can't tell which version of \(name) is live."
        }
    }

    private static func isRow(_ s: String) -> Bool { s.count > 2 && s.hasPrefix("|") && s.hasSuffix("|") }
    private static func cells(_ s: String) -> [String] {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.dropFirst().dropLast().components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
