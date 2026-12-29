import AppIntents

/// Siri phrases (app only; the widget extension shares the intents but not this list).
struct JarvisShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TalkToJarvisIntent(), phrases: ["Talk to \(.applicationName)", "Hey \(.applicationName)"], shortTitle: "Talk", systemImageName: "waveform")
        AppShortcut(intent: AskJarvisIntent(), phrases: ["Ask \(.applicationName)", "Tell \(.applicationName)"], shortTitle: "Ask", systemImageName: "bubble.left")
        AppShortcut(intent: InboxCountIntent(), phrases: ["What needs me in \(.applicationName)", "Check \(.applicationName)"], shortTitle: "What needs me", systemImageName: "tray.full")
        AppShortcut(intent: ApproveIntent(), phrases: ["Approve in \(.applicationName)", "Approve for \(.applicationName)"], shortTitle: "Approve", systemImageName: "checkmark")
        AppShortcut(intent: StartTaskIntent(), phrases: ["Start a \(.applicationName) task", "Give \(.applicationName) a task"], shortTitle: "Start a task", systemImageName: "play")
        AppShortcut(intent: ProjectStatusIntent(), phrases: ["Project status in \(.applicationName)", "What's live in \(.applicationName)", "Is \(\.$project) live in \(.applicationName)"], shortTitle: "Project status", systemImageName: "server.rack")
        AppShortcut(intent: OpenTaskIntent(), phrases: ["Show a task in \(.applicationName)", "Show \(\.$target) in \(.applicationName)"], shortTitle: "Show a task", systemImageName: "list.bullet")
        AppShortcut(intent: TaskStatusIntent(), phrases: ["Task status in \(.applicationName)", "How is \(\.$task) going in \(.applicationName)"], shortTitle: "Task status", systemImageName: "clock")
        AppShortcut(intent: TeamResearchIntent(), phrases: ["Have the \(.applicationName) team research", "Ask the \(.applicationName) team"], shortTitle: "Team research", systemImageName: "person.3")
    }
}

/// "Hey Siri, have the Jarvis team research …": the CEO plans, parallel agents research with sources, a critic reviews,
/// and the brief lands in the Team view (and the Inbox) when it's ready. Same budgets as every team run.
struct TeamResearchIntent: AppIntent {
    static let title: LocalizedStringResource = "Have the team research"
    static let description = IntentDescription("Put Jarvis's team on a research question: parallel agents with sources, a critic, one brief.")

    @Parameter(title: "Topic", requestValueDialog: "What should the team research?")
    var topic: String

    private struct Started: Decodable, Sendable { let id: String; let created: Bool }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let t = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        let goal = t.lowercased().hasPrefix("research") ? t : "Research \(t)"
        let r: Started = try await API.shared.post("/api/team/runs", ["goal": goal], as: Started.self)
        return .result(dialog: IntentDialog(stringLiteral: r.created ? "The team is on it. I'll tell you when the brief is ready." : "The team is already working on that."))
    }
}
