import SwiftUI

/// Everything that needs the owner, from every source, in one list (same rules as the web Inbox).
enum InboxItem: Identifiable, Hashable {
    case decision(Decision)
    case approval(id: String, actionId: String, title: String, detail: String?, risk: Int, at: Date)
    case browser(taskId: String, title: String, detail: String, at: Date)
    case uncertain(actionId: String, title: String, detail: String, at: Date)
    case handoff(HandoffAgent)

    var id: String {
        switch self {
        case .decision(let d): "d:\(d.id)"
        case .approval(let id, _, _, _, _, _): "a:\(id)"
        case .browser(let t, _, _, _): "b:\(t)"
        case .uncertain(let a, _, _, _): "u:\(a)"
        case .handoff(let h): "h:\(h.id)"
        }
    }

    var at: Date {
        switch self {
        case .decision(let d): d.createdAt
        case .approval(_, _, _, _, _, let at), .browser(_, _, _, let at), .uncertain(_, _, _, let at): at
        case .handoff(let h): h.lastUpdateAt
        }
    }

    var hasDeadline: Bool { if case .decision(let d) = self { return d.deadlineUtc != nil }; return false }

    static func build(today: Today?, tasks: [AgentTask]?, actions: [ExternalAction]?) -> [InboxItem] {
        var items: [InboxItem] = []
        let taskApprovals = Set((tasks ?? []).compactMap { $0.approval?.id })
        for d in today?.decisions ?? [] { items.append(.decision(d)) }
        for t in tasks ?? [] {
            if t.status == "WaitingApproval", let a = t.approval {
                items.append(.approval(id: a.id, actionId: a.id, title: a.summary ?? t.title, detail: a.details ?? "Agent task: \(t.title)", risk: a.riskLevel.level, at: t.createdAt))
            }
            if t.status == "WaitingOwner" {
                items.append(.browser(taskId: t.id, title: t.help ?? "The agent needs you in the browser", detail: t.title, at: t.createdAt))
            }
        }
        for a in actions ?? [] {
            if a.status == "AwaitingAuthorization", !taskApprovals.contains(a.id) {
                let title = "\(a.tool): \(a.action)" + (a.recipient.map { " → \($0)" } ?? "")
                items.append(.approval(id: a.id, actionId: a.id, title: title, detail: a.payloadText.isEmpty ? a.authorizationNote : a.payloadText, risk: a.riskLevel?.level ?? 0, at: a.updatedAt))
            }
            if a.status == "Uncertain" {
                items.append(.uncertain(actionId: a.id, title: "Did this go out? \(a.tool): \(a.action)", detail: a.payloadText, at: a.updatedAt))
            }
        }
        for h in today?.agents ?? [] where h.nextActionOwner == "owner" { items.append(.handoff(h)) }
        return items.sorted { x, y in
            if x.hasDeadline != y.hasDeadline { return x.hasDeadline }
            return x.at > y.at
        }
    }
}

@MainActor @Observable
final class InboxModel {
    let today = Resource<Today>("/api/today")
    let tasks = Resource<[AgentTask]>("/api/agent-tasks")
    let actions = Resource<[ExternalAction]>("/api/actions")

    var items: [InboxItem] { InboxItem.build(today: today.value, tasks: tasks.value, actions: actions.value) }
    var loaded: Bool { today.value != nil }
    var error: String? { today.error ?? tasks.error ?? actions.error }

    func load() async {
        async let a: Void = today.load()
        async let b: Void = tasks.load()
        async let c: Void = actions.load()
        _ = await (a, b, c)
        if let t = tasks.value { AgentActivities.sync(t) }
    }
}

struct InboxView: View {
    @Environment(InboxModel.self) private var model
    @Binding var showControl: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if model.today.value?.paused == true { PausedBanner() }
                    if let e = model.error, !model.loaded { ErrorBanner(text: e) }
                    let items = model.items
                    if model.loaded && items.isEmpty {
                        EmptyState(symbol: "checkmark.seal", title: "Nothing needs you", detail: "Jarvis is handling the rest. Anything that needs your call shows up here.")
                    }
                    ForEach(items) { item in
                        InboxCard(item: item)
                            .transition(.asymmetric(insertion: .opacity, removal: .move(edge: .leading).combined(with: .opacity)))
                    }
                    if !model.loaded && model.error == nil { ProgressView().frame(maxWidth: .infinity).padding(40) }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
                .animation(.snappy, value: model.items.map(\.id))
            }
            .navigationTitle("Inbox")
            .toolbar { ControlButton(show: $showControl) }
            .navigationDestination(for: Route.self) { $0.view }
            .live(every: 15) { await model.load() }
        }
    }
}

struct PausedBanner: View {
    var body: some View {
        Card(tint: Theme.waiting) {
            Label("Jarvis is paused", systemImage: "pause.circle.fill").font(.headline)
            Text("He won't act or contact anyone until you resume.").font(.subheadline).foregroundStyle(.secondary)
            Button("Resume") { Task { await Toaster.shared.run("Jarvis is back to work") { try await API.shared.post("/api/control/resume") } } }
                .buttonStyle(.glassProminent)
        }
    }
}

struct InboxCard: View {
    let item: InboxItem
    @State private var busy = false

    var body: some View {
        switch item {
        case .decision(let d):
            NavigationLink(value: Route.decision(d.id)) {
                Card(tint: d.deadlineUtc != nil ? Theme.urgent : Theme.accent) {
                    HStack {
                        Label("Your call", systemImage: "questionmark.bubble.fill").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                        Spacer()
                        if let dl = d.deadlineUtc { StatusPill(text: "due \(dl.inTime)", color: Theme.urgent) }
                    }
                    Text(d.question).font(.headline).foregroundStyle(.primary).multilineTextAlignment(.leading)
                    Text(d.whatJarvisDid).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("inbox.decision")

        case .approval(_, let actionId, let title, let detail, let risk, let at):
            Card(tint: risk >= 3 ? Theme.urgent : Theme.waiting) {
                HStack {
                    Label(risk >= 3 ? "Needs your OK · Face ID" : "Needs your OK", systemImage: risk >= 3 ? "faceid" : "hand.raised.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(risk >= 3 ? Theme.urgent : Theme.waiting)
                    Spacer()
                    Text(at.ago).font(.caption).foregroundStyle(.tertiary)
                }
                Text(title).font(.headline)
                if let detail, !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                HStack(spacing: 10) {
                    Button { act("Approved") { try await Approvals.approve(actionId) } } label: { Label("Approve", systemImage: "checkmark").frame(maxWidth: .infinity) }
                        .buttonStyle(.glassProminent).tint(Theme.ok)
                        .accessibilityIdentifier("inbox.approve")
                    Button { act("Denied") { try await Approvals.deny(actionId, reason: "denied in the iPhone app") } } label: { Label("Deny", systemImage: "xmark").frame(maxWidth: .infinity) }
                        .buttonStyle(.glass)
                }
                .controlSize(.large)
                .disabled(busy)
            }

        case .browser(let taskId, let title, let detail, let at):
            Card(tint: Theme.waiting) {
                HStack {
                    Label("Needs you in the browser", systemImage: "globe").font(.caption.weight(.semibold)).foregroundStyle(Theme.waiting)
                    Spacer()
                    Text(at.ago).font(.caption).foregroundStyle(.tertiary)
                }
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    NavigationLink(value: Route.browser) { Label("Browser", systemImage: "safari").lineLimit(1).frame(maxWidth: .infinity) }
                        .buttonStyle(.glassProminent)
                    Button { act("Thanks: the agent continues") { try await API.shared.post("/api/agent-tasks/\(taskId)/help-done") } } label: { Text("Done, continue").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity) }
                        .buttonStyle(.glass)
                }
                .controlSize(.large)
                .disabled(busy)
            }

        case .uncertain(let actionId, let title, let detail, _):
            Card(tint: Theme.waiting) {
                Label("Not sure it went out", systemImage: "questionmark.circle.fill").font(.caption.weight(.semibold)).foregroundStyle(Theme.waiting)
                Text(title).font(.headline)
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                HStack(spacing: 10) {
                    Button("It went out") { act("Marked as sent") { try await API.shared.post("/api/actions/\(actionId)/reconcile", ["happened": true]) } }
                        .buttonStyle(.glassProminent).frame(maxWidth: .infinity)
                    Button("It didn't") { act("Marked as not sent") { try await API.shared.post("/api/actions/\(actionId)/reconcile", ["happened": false]) } }
                        .buttonStyle(.glass).frame(maxWidth: .infinity)
                }
                .disabled(busy)
            }

        case .handoff(let h):
            NavigationLink(value: Route.assignment(h.id)) {
                Card(tint: Theme.accent) {
                    Label("Your move · \(h.environmentKey)", systemImage: "arrow.triangle.branch").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                    Text(h.objective).font(.headline).foregroundStyle(.primary).multilineTextAlignment(.leading)
                    Text("Updated \(h.lastUpdateAt.ago)").font(.caption).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func act(_ success: String, _ work: @escaping () async throws -> Void) {
        busy = true
        Task { await Toaster.shared.run(success, work); busy = false }
    }
}

/// Every in-app destination, so any screen can push any other.
enum Route: Hashable {
    case decision(String)
    case browser
    case agent
    case routines
    case autonomy
    case voice
    case memory
    case persona
    case mission
    case alarms
    case minimal
    case context
    case aiChats, goals, knowledge, actionsHistory, apps, codeHandoffs, workspaceTasks, calls
    case goal(String)
    case assignment(String)

    @MainActor @ViewBuilder
    var view: some View {
        switch self {
        case .decision(let id): DecisionView(id: id)
        case .browser: BrowserView()
        case .agent: AgentView()
        case .routines: RoutinesView()
        case .autonomy: AutonomyView()
        case .voice: VoiceSettingsView()
        case .memory: MemoryView()
        case .persona: PersonaView()
        case .mission: MissionView()
        case .alarms: AlarmsView()
        case .minimal: MinimalModeView()
        case .context: PhoneContextView()
        case .aiChats: AIChatsView()
        case .goals: GoalsListView()
        case .knowledge: KnowledgeView()
        case .actionsHistory: ActionHistoryView()
        case .apps: AppsView()
        case .codeHandoffs: CodeHandoffsView()
        case .workspaceTasks: WorkspaceTasksView()
        case .calls: CallsSettingsView()
        case .goal(let id): GoalDetailView(id: id)
        case .assignment(let id): AssignmentView(id: id)
        }
    }
}

struct ControlButton: ToolbarContent {
    @Binding var show: Bool
    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button { show = true } label: { Image(systemName: "slider.horizontal.3") }
                .accessibilityLabel("Control")
                .accessibilityIdentifier("control.open")
        }
    }
}
