import AppIntents
import Foundation

/// Siri, Spotlight, Shortcuts and the Action button. "Hey Siri, ask Jarvis …" answers without opening the app;
/// "Talk to Jarvis" opens straight into voice mode; "Jarvis dock mode" opens the clap-to-wake bedside screen.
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

struct DockModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Jarvis dock mode"
    static let description = IntentDescription("Bedside / desk screen: clock, and clap twice to talk.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRouter.shared.open(.dock)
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

/// Opens a screen from outside the view tree (intents, notifications, the Action button).
@MainActor @Observable
final class AppRouter {
    static let shared = AppRouter()
    enum Destination: Equatable { case voice, dock, browser, alert(id: String, deliveryId: String?) }
    var destination: Destination?
    func open(_ d: Destination) { destination = d }
    var alertTarget: (id: String, deliveryId: String?)? { if case .alert(let id, let deliveryId) = destination { return (id, deliveryId) }; return nil }
}
