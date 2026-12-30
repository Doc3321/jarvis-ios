import AppIntents
import Foundation

/// Siri, Spotlight, Shortcuts and the Action button. "Hey Siri, ask Jarvis …" answers without opening the app;
/// "Talk to Jarvis" opens straight into voice mode.
struct AskJarvisIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Jarvis"
    static let description = IntentDescription("Send Jarvis a message and hear his answer.")

    @Parameter(title: "Message", requestValueDialog: "What should I tell Jarvis?")
    var text: String

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let r: ChatResult = try await API.shared.post("/api/messages", ["clientMessageId": UUID().uuidString.lowercased(), "text": text], as: ChatResult.self)
        return .result(value: r.jarvis.text, dialog: IntentDialog(stringLiteral: r.jarvis.text))
    }
}

struct TalkToJarvisIntent: AppIntent {
    static let title: LocalizedStringResource = "Talk to Jarvis"
    static let description = IntentDescription("Open Jarvis in voice mode.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRouter.shared.open(.voice)
        return .result()
    }
}

struct InboxCountIntent: AppIntent {
    static let title: LocalizedStringResource = "What needs me?"
    static let description = IntentDescription("Hear how many things are waiting for you.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let today: Today = try await API.shared.get("/api/today")
        let tasks: [AgentTask] = try await API.shared.get("/api/agent-tasks")
        let n = today.decisions.count + tasks.filter { $0.status == "WaitingApproval" || $0.status == "WaitingOwner" }.count
        return .result(dialog: IntentDialog(stringLiteral: n == 0 ? "Nothing needs you right now." : "\(n) thing\(n == 1 ? "" : "s") need\(n == 1 ? "s" : "") you."))
    }
}

/// One message from Jarvis, as its notification showed it.
struct Notice: Equatable, Sendable {
    let key: String, title: String, body: String
    var text: String { [title, body].filter { !$0.isEmpty }.joined(separator: "\n") }
    var aboutServers: Bool { ["ops:", "devops"].contains { key.hasPrefix($0) } }
}

/// Opens a screen from outside the view tree (intents, notifications, the Action button).
@MainActor @Observable
final class AppRouter {
    static let shared = AppRouter()
    enum Destination: Equatable { case voice, inbox, talk, servers, notice(Notice), browser, computer, alert(id: String, deliveryId: String?), report(taskId: String) }
    var destination: Destination?
    func open(_ d: Destination) { destination = d }
    var alertTarget: (id: String, deliveryId: String?)? { if case .alert(let id, let deliveryId) = destination { return (id, deliveryId) }; return nil }
    var notice: Notice? { if case .notice(let n) = destination { return n }; return nil }
    var reportTask: String? { if case .report(let id) = destination { return id }; return nil }

    /// Where a tapped update leads, from the message key the server sends: an agent's report opens that report, everything
    /// else Jarvis wrote (server alerts, briefs, routines) opens as that one message, starting with the words already on the phone.
    nonisolated static func update(forKey key: String?, title: String = "", body: String = "") -> Destination? {
        guard let key, !key.isEmpty else { return title.isEmpty && body.isEmpty ? nil : .notice(Notice(key: "", title: title, body: body)) }
        let parts = key.split(separator: ":")
        if parts.count == 3, parts[0] == "agent", parts[2] == "report", let id = uuid(String(parts[1])) { return .report(taskId: id) }
        return .notice(Notice(key: key, title: title, body: body))
    }

    /// The key carries the id without dashes; the API uses the dashed, lowercase form.
    nonisolated private static func uuid(_ s: String) -> String? {
        let h = s.replacingOccurrences(of: "-", with: "").lowercased()
        guard h.count == 32, h.allSatisfy(\.isHexDigit) else { return nil }
        var out = ""
        for (i, c) in h.enumerated() { if [8, 12, 16, 20].contains(i) { out.append("-") }; out.append(c) }
        return out
    }
}
