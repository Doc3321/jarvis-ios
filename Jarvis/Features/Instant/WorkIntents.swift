import AppIntents
import Foundation

/// Approve by voice: Siri says exactly what it is, and only his yes to that one thing approves it. The phone must be unlocked.
/// What the server guards with Face ID (push, deploy, delete, money) is never approved here; it opens in the app.
struct ApproveIntent: AppIntent {
    static let title: LocalizedStringResource = "Approve"
    static let description = IntentDescription("Hear what is waiting for your approval, and say yes or no.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let tasks: [AgentTask] = try await API.shared.get("/api/agent-tasks")
        let actions: [ExternalAction] = try await API.shared.get("/api/actions")
        let waiting = InboxItem.build(today: nil, tasks: tasks, actions: actions).compactMap { item -> (id: String, title: String)? in
            if case .approval(_, let actionId, let title, _, _, _, _, _) = item { return (actionId, title) }
            return nil
        }
        guard let first = waiting.first else { return .result(dialog: "Nothing is waiting for your approval.") }
        let rest = waiting.count > 1 ? " \(waiting.count - 1) more after this one." : ""
        try await requestConfirmation(actionName: .continue, dialog: IntentDialog(stringLiteral: "Approve this? \(first.title).\(rest)"))
        do {
            try await API.shared.post("/api/actions/\(first.id)/approve")
        } catch let e as APIError where e.code == "passkey_required" {
            return .result(dialog: "This one needs Face ID. Open Jarvis to approve it.")
        }
        return .result(dialog: IntentDialog(stringLiteral: "Approved.\(rest)"))
    }
}

/// "Hey Siri, start a Jarvis task": the same as writing it in the app; what needs his approval still asks him.
struct StartTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Start a task"
    static let description = IntentDescription("Give one of Jarvis's agents something to do.")

    @Parameter(title: "Task", requestValueDialog: "What should I get done?")
    var task: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let t = task.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw $task.needsValueError("What should I get done?") }
        try await API.shared.post("/api/agent-tasks", ["instruction": t])
        return .result(dialog: "On it. I'll tell you when it's done.")
    }
}

/// Which version of a project is live, from the same check the servers page shows.
struct ProjectStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Project status"
    static let description = IntentDescription("Hear whether a project is live and up to date.")

    @Parameter(title: "Project", requestValueDialog: "Which project?")
    var project: String

    private struct Report: Decodable, Sendable {
        struct Row: Decodable, Sendable { let project: String; let state: String; let verifiedLive: Bool? }
        let projects: [Row]
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let report: Report = try await API.shared.get("/api/fleet/devops")
        guard let name = ChatRules.find(project, in: report.projects.map(\.project)), let row = report.projects.first(where: { $0.project == name }) else {
            return .result(dialog: IntentDialog(stringLiteral: "I don't have a project called \(project)."))
        }
        return .result(dialog: IntentDialog(stringLiteral: ChatRules.sayProject(name, state: row.state, live: row.verifiedLive)))
    }
}
