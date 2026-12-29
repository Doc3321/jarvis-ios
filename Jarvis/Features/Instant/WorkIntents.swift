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
    var project: ProjectEntity

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let row = try await ProjectEntity.rows().first(where: { $0.project == project.id }) else {
            return .result(dialog: IntentDialog(stringLiteral: "I don't have a project called \(project.id) any more."))
        }
        return .result(dialog: IntentDialog(stringLiteral: ChatRules.sayProject(row.project, state: row.state, live: row.verifiedLive)))
    }
}

/// A project as something Siri and Shortcuts know by name.
struct ProjectEntity: AppEntity {
    struct Row: Decodable, Sendable { let project: String; let state: String; let verifiedLive: Bool? }
    private struct Report: Decodable, Sendable { let projects: [Row] }

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Project"
    static let defaultQuery = ProjectQuery()
    let id: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(id)") }

    static func rows() async throws -> [Row] {
        let r: Report = try await API.shared.get("/api/fleet/devops")
        return r.projects
    }
}

struct ProjectQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [ProjectEntity] { identifiers.map { ProjectEntity(id: $0) } }
    func entities(matching string: String) async throws -> [ProjectEntity] {
        ChatRules.find(string, in: try await ProjectEntity.rows().map(\.project)).map { [ProjectEntity(id: $0)] } ?? []
    }
    func suggestedEntities() async throws -> [ProjectEntity] { try await ProjectEntity.rows().map { ProjectEntity(id: $0.project) } }
}

/// "Show the menu task in Jarvis": opens that task's conversation.
struct OpenTaskIntent: OpenIntent {
    static let title: LocalizedStringResource = "Show a task"
    static let description = IntentDescription("Open one of Jarvis's tasks.")
    static let openAppWhenRun = true

    @Parameter(title: "Task", requestValueDialog: "Which task?")
    var target: TaskEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRouter.shared.open(.report(taskId: target.id))
        return .result()
    }
}

/// How one task is doing, said aloud.
struct TaskStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Task status"
    static let description = IntentDescription("Hear how one of Jarvis's tasks is doing.")

    @Parameter(title: "Task", requestValueDialog: "Which task?")
    var task: TaskEntity

    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: "\(task.name): \(task.state)."))
    }
}

/// A task as something Siri and Shortcuts know by name.
struct TaskEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Task"
    static let defaultQuery = TaskQuery()
    let id: String
    let name: String
    let state: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(state)") }

    init(_ t: AgentTask) { id = t.id; name = t.title; state = t.statusLabel }
}

struct TaskQuery: EntityStringQuery {
    private func all() async throws -> [AgentTask] { try await API.shared.get("/api/agent-tasks") }

    func entities(for identifiers: [String]) async throws -> [TaskEntity] {
        try await all().filter { identifiers.contains($0.id) }.map { TaskEntity($0) }
    }
    func entities(matching string: String) async throws -> [TaskEntity] {
        let tasks = try await all()
        return ChatRules.matching(string, in: tasks.map(\.title)).map { TaskEntity(tasks[$0]) }
    }
    /// What is going on now first, then the newest.
    func suggestedEntities() async throws -> [TaskEntity] {
        let tasks = try await all()
        return (tasks.filter(\.isOpen) + tasks.filter { !$0.isOpen }).prefix(12).map { TaskEntity($0) }
    }
}
