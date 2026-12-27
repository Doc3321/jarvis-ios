import ActivityKit
import Foundation

/// Keeps one Live Activity per open agent task (lock screen + Dynamic Island), updated whenever the app refreshes
/// its task list. Finished tasks show their result for a few minutes, then disappear.
@MainActor
enum AgentActivities {
    static func sync(_ tasks: [AgentTask]) { Task { await apply(tasks) } }

    /// A report arrived while the app is closed: close or update what the lock screen shows. Returns when iOS has it.
    static func refresh() async {
        guard !Config.demo, API.shared.hasSession,
              let tasks = try? await API.shared.get("/api/agent-tasks", as: [AgentTask].self) else { return }
        await apply(tasks)
    }

    private static func apply(_ tasks: [AgentTask]) async {
        guard !Config.demo, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let running = Activity<AgentActivityAttributes>.activities
        for t in tasks.prefix(10) {
            let state = AgentActivityAttributes.ContentState(status: t.status, detail: detail(t), updatedAt: Date())
            let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(30 * 60))
            if let a = running.first(where: { $0.attributes.taskId == t.id }) {
                guard a.content.state.status != t.status || a.content.state.detail != state.detail else { continue }
                if state.isFinal { await a.end(content, dismissalPolicy: .after(Date().addingTimeInterval(5 * 60))) }
                else { await a.update(content) }
            } else if t.isOpen && Date().timeIntervalSince(t.createdAt) < 6 * 3600 {
                _ = try? Activity.request(attributes: AgentActivityAttributes(taskId: t.id, title: t.title), content: content)
            }
        }
        // Tasks that vanished from the list (deleted or too old): close their activities.
        let ids = Set(tasks.map(\.id))
        for a in running where !ids.contains(a.attributes.taskId) { await a.end(nil, dismissalPolicy: .immediate) }
    }

    private static func detail(_ t: AgentTask) -> String {
        if let h = t.help, t.status == "WaitingOwner" { return h }
        if let a = t.approval, t.status == "WaitingApproval" { return a.summary ?? "Approve in Jarvis" }
        if let r = t.result, t.status == "Succeeded" { return String(r.prefix(140)) }
        if let e = t.error, t.status == "Failed" { return String(e.prefix(140)) }
        return t.status == "Queued" ? "Waiting to start" : "Working on it"
    }
}
