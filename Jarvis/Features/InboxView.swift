import SwiftUI

/// Everything that needs the owner, from every source, in one list (same rules as the web Inbox).
enum InboxItem: Identifiable, Hashable {
    case decision(Decision)
    case approval(id: String, actionId: String, title: String, detail: String?, risk: Int, yes: String, letter: String?, at: Date)
    case browser(taskId: String, title: String, detail: String, at: Date)
    case sending(actionId: String, title: String, detail: String, until: Date, at: Date)
    case uncertain(actionId: String, title: String, detail: String, at: Date)
    case handoff(HandoffAgent)
    case ask(OwnerAsk)
    case computer(ComputerTask)

    var id: String {
        switch self {
        case .decision(let d): "d:\(d.id)"
        case .approval(let id, _, _, _, _, _, _, _): "a:\(id)"
        case .browser(let t, _, _, _): "b:\(t)"
        case .sending(let a, _, _, _, _): "s:\(a)"
        case .uncertain(let a, _, _, _): "u:\(a)"
        case .handoff(let h): "h:\(h.id)"
        case .ask(let a): "k:\(a.id)"
        case .computer(let t): "c:\(t.id)"
        }
    }

    var at: Date {
        switch self {
        case .decision(let d): d.createdAt
        case .approval(_, _, _, _, _, _, _, let at), .browser(_, _, _, let at), .uncertain(_, _, _, let at), .sending(_, _, _, _, let at): at
        case .handoff(let h): h.lastUpdateAt
        case .ask(let a): a.createdAt
        case .computer(let t): t.updatedAt ?? t.createdAt
        }
    }

    var hasDeadline: Bool {
        if case .decision(let d) = self { return d.deadlineUtc != nil }
        if case .ask(let a) = self { return a.timeSensitive }
        if case .sending = self { return true }
        return false
    }

    static func build(today: Today?, tasks: [AgentTask]?, actions: [ExternalAction]?, asks: [OwnerAsk]? = nil, computer: [ComputerTask]? = nil) -> [InboxItem] {
        var items: [InboxItem] = []
        // A computer-use click approval is also an ExternalAction: show it once, on the computer card.
        let taskApprovals = Set((tasks ?? []).compactMap { $0.approval?.id }).union((computer ?? []).compactMap(\.pendingApprovalId))
        for t in computer ?? [] where t.status == "WaitingOwner" || (t.status == "WaitingApproval" && t.pendingApprovalId != nil) { items.append(.computer(t)) }
        for d in today?.decisions ?? [] { items.append(.decision(d)) }
        for t in tasks ?? [] {
            if t.status == "WaitingApproval", let a = t.approval {
                items.append(.approval(id: a.id, actionId: a.id, title: a.summary ?? t.title, detail: a.details ?? "Agent task: \(t.title)", risk: a.riskLevel.level, yes: ChatRules.approveLabel(tool: "agent", action: a.action, kind: a.kind), letter: nil, at: t.createdAt))
            }
            if t.status == "WaitingOwner" {
                items.append(.browser(taskId: t.id, title: t.help ?? "The agent needs you in the browser", detail: t.title, at: t.createdAt))
            }
        }
        for a in actions ?? [] {
            if a.status == "AwaitingAuthorization", !taskApprovals.contains(a.id) {
                let title = "\(a.tool): \(a.action)" + (a.recipient.map { " → \($0)" } ?? "")
                items.append(.approval(id: a.id, actionId: a.id, title: title, detail: a.payloadText.isEmpty ? a.authorizationNote : a.payloadText, risk: a.riskLevel?.level ?? 0, yes: ChatRules.approveLabel(tool: a.tool, action: a.action), letter: a.letter, at: a.updatedAt))
            }
            if a.status == "Authorized", let until = a.undoUntil, until > .now {
                items.append(.sending(actionId: a.id, title: "Letter" + (a.recipient.map { " to \($0)" } ?? ""), detail: a.payloadText, until: until, at: a.updatedAt))
            }
            if a.status == "Uncertain" {
                items.append(.uncertain(actionId: a.id, title: "Did this go out? \(a.tool): \(a.action)", detail: a.payloadText, at: a.updatedAt))
            }
        }
        for h in today?.agents ?? [] where h.nextActionOwner == "owner" { items.append(.handoff(h)) }
        // Attention-broker asks without a native card above (Claude Code, sign-ins, reconnects); snoozed ones stay hidden.
        for a in asks ?? [] where !a.nativeCard && a.status != "Snoozed" { items.append(.ask(a)) }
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
    let asks = Resource<[OwnerAsk]>("/api/asks")
    let alerts = Resource<[AlertItem]>("/api/alerts")
    let daily = Resource<DailyToday>("/api/daily/today")
    let computer = Resource<[ComputerTask]>("/api/computer/tasks?take=10")
    /// Alerts worth showing: open ones, plus resolved ones he hasn't read yet (so a tap on an old push lands on "resolved").
    var visibleAlerts: [AlertItem] { (alerts.value ?? []).filter { !$0.resolved || $0.unread }.prefix(10).map { $0 } }

    var items: [InboxItem] { InboxItem.build(today: today.value, tasks: tasks.value, actions: actions.value, asks: asks.value, computer: computer.value) }
    var loaded: Bool { today.value != nil }
    var error: String? { today.error ?? tasks.error ?? actions.error }

    func load() async {
        async let a: Void = today.load()
        async let b: Void = tasks.load()
        async let c: Void = actions.load()
        async let d: Void = asks.load()
        async let e: Void = alerts.load()
        async let f: Void = daily.load()
        async let g: Void = computer.load()
        _ = await (a, b, c, d, e, f, g)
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
                    TodayStrip(today: model.daily.value)
                    ForEach(model.visibleAlerts) { a in AlertCard(item: a) { await model.load() } }
                    if model.loaded && items.isEmpty && model.visibleAlerts.isEmpty {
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
        Card {
            Label("Jarvis is paused", systemImage: "pause.circle.fill").font(.headline)
            Text("He won't act or contact anyone until you resume.").font(.subheadline).foregroundStyle(.secondary)
            Button("Resume") { Task { await Toaster.shared.run("Jarvis is back to work") { try await API.shared.post("/api/control/resume") } } }
                .buttonStyle(.pill)
        }
    }
}

/// A letter waiting for his OK: the whole text, which he may rewrite first. Approving sends exactly what is shown.
struct LetterText: View {
    let actionId: String
    let text: String
    @State private var editing = false
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
            Button("Edit") { draft = text; editing = true }.font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("inbox.edit")
        }
        .sheet(isPresented: $editing) {
            NavigationStack {
                TextEditor(text: $draft).font(.body).padding(.horizontal, 12)
                    .navigationTitle("Edit the letter").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") {
                                let new = draft, path = "/api/actions/\(actionId)/letter"
                                editing = false
                                Task { await Toaster.shared.run("Saved. It still waits for your OK.") { try await API.shared.put(path, ["text": new]) } }
                            }
                            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
            }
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
                Card {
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

        case .approval(_, let actionId, let title, let detail, let risk, let yes, let letter, let at):
            Card {
                HStack {
                    Label(risk >= 3 ? "Needs your OK · Face ID" : "Needs your OK", systemImage: risk >= 3 ? "faceid" : "hand.raised.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(risk >= 3 ? Theme.urgent : Theme.waiting)
                    Spacer()
                    Text(at.ago).font(.caption).foregroundStyle(.tertiary)
                }
                Text(title).font(.headline)
                if let letter {
                    LetterText(actionId: actionId, text: letter)
                } else if let detail, !detail.isEmpty {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Button { act("Approved") { try await Approvals.approve(actionId) } } label: { Label(yes, systemImage: "checkmark").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity) }
                        .buttonStyle(.pill)
                        .accessibilityIdentifier("inbox.approve")
                    Button { act("Denied") { try await Approvals.deny(actionId, reason: "denied in the iPhone app") } } label: { Label("Deny", systemImage: "xmark").frame(maxWidth: .infinity) }
                        .buttonStyle(.quiet)
                }
                .controlSize(.large)
                .disabled(busy)
            }

        case .browser(let taskId, let title, let detail, let at):
            Card {
                HStack {
                    Label("Needs you in the browser", systemImage: "globe").font(.caption.weight(.semibold)).foregroundStyle(Theme.waiting)
                    Spacer()
                    Text(at.ago).font(.caption).foregroundStyle(.tertiary)
                }
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    NavigationLink(value: Route.browser) { Label("Browser", systemImage: "safari").lineLimit(1).frame(maxWidth: .infinity) }
                        .buttonStyle(.pill)
                    Button { act("Thanks: the agent continues") { try await API.shared.post("/api/agent-tasks/\(taskId)/help-done") } } label: { Text("Done, continue").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity) }
                        .buttonStyle(.quiet)
                }
                .controlSize(.large)
                .disabled(busy)
            }

        case .sending(let actionId, let title, let detail, let until, _):
            Card {
                HStack(spacing: 4) {
                    Image(systemName: "paperplane.fill")
                    Text("Leaves in")
                    Text(timerInterval: Date.now...max(until, .now), countsDown: true).monospacedDigit()
                }
                .font(.caption.weight(.semibold)).foregroundStyle(Theme.waiting)
                Text(title).font(.headline)
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(3) }
                Button { act("Stopped. It was not sent.") { try await API.shared.post("/api/actions/\(actionId)/undo") } } label: { Label("Undo", systemImage: "arrow.uturn.backward").frame(maxWidth: .infinity) }
                    .buttonStyle(.quiet).disabled(busy)
                    .accessibilityIdentifier("inbox.undo")
            }

        case .uncertain(let actionId, let title, let detail, _):
            Card {
                Label("Not sure it went out", systemImage: "questionmark.circle.fill").font(.caption.weight(.semibold)).foregroundStyle(Theme.waiting)
                Text(title).font(.headline)
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                HStack(spacing: 10) {
                    Button("It went out") { act("Marked as sent") { try await API.shared.post("/api/actions/\(actionId)/reconcile", ["happened": true]) } }
                        .buttonStyle(.pill).frame(maxWidth: .infinity)
                    Button("It didn't") { act("Marked as not sent") { try await API.shared.post("/api/actions/\(actionId)/reconcile", ["happened": false]) } }
                        .buttonStyle(.quiet).frame(maxWidth: .infinity)
                }
                .disabled(busy)
            }

        case .ask(let a):
            AskCard(ask: a)

        case .computer(let t):
            ComputerTaskCard(t: t, actions: true)

        case .handoff(let h):
            NavigationLink(value: Route.assignment(h.id)) {
                Card {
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
    case aboutYou
    case browser
    case computer
    case agent
    case routines
    case autonomy
    case passwords
    case emailReplies
    case voice
    case memory
    case persona
    case mission
    case context
    case aiChats, goals, knowledge, actionsHistory, apps, codeHandoffs, workspaceTasks, calls
    case finance
    case goal(String)
    case assignment(String)
    case team
    case teamRun(String)
    case alert(String)
    case alertSettings, costs, brief
    case work, group, uploads
    case section(String)
    case specialist(String)
    case specialistThread(String)

    @MainActor @ViewBuilder
    var view: some View {
        switch self {
        case .decision(let id): DecisionView(id: id)
        case .alert(let id): AlertDetailView(id: id)
        case .alertSettings: AlertSettingsView()
        case .costs: CostsView()
        case .brief: ProjectBriefView()
        case .browser: BrowserView()
        case .computer: ComputerView()
        case .agent: AgentView()
        case .routines: RoutinesView()
        case .autonomy: AutonomyView()
        case .passwords: PasswordsView()
        case .emailReplies: EmailRepliesView()
        case .voice: VoiceSettingsView()
        case .memory: MemoryView()
        case .persona: PersonaView()
        case .mission: MissionView()
        case .context: PhoneContextView()
        case .aiChats: AIChatsView()
        case .goals: GoalsListView()
        case .knowledge: KnowledgeView()
        case .aboutYou: AboutYouView()
        case .actionsHistory: ActionHistoryView()
        case .apps: AppsView()
        case .codeHandoffs: CodeHandoffsView()
        case .workspaceTasks: WorkspaceTasksView()
        case .calls: CallsSettingsView()
        case .finance: FinanceView()
        case .goal(let id): GoalDetailView(id: id)
        case .assignment(let id): AssignmentView(id: id)
        case .team: TeamListView()
        case .teamRun(let id): TeamRunView(id: id)
        case .work: WorkView()
        case .group: GroupView()
        case .uploads: UploadsView()
        case .section(let key): WorkSectionView(key: key)
        case .specialist(let key): SpecialistView(key: key)
        case .specialistThread(let id): SpecialistThreadView(threadId: id)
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

/// One attention-broker ask: a Claude Code permission (Approve / Deny; Face ID for push, deploy, delete), a sign-in
/// (the link opens in Safari on this phone; passwords and codes are typed there, never to Jarvis), or "waiting for you".
struct AskCard: View {
    let ask: OwnerAsk
    @State private var busy = false
    @Environment(\.openURL) private var openURL

    private var tint: Color { ask.timeSensitive ? Theme.urgent : Theme.accent }
    private var label: String {
        if ask.isPermission { return ask.needsPasskey ? "Claude Code needs your OK · Face ID" : "Claude Code needs your OK" }
        if ask.isSignIn { return "Sign in on this phone" }
        if ask.kind == "cc_waiting" { return "Claude Code is waiting" }
        return "Jarvis needs you"
    }
    private var symbol: String { ask.isPermission ? (ask.needsPasskey ? "faceid" : "hand.raised.fill") : ask.isSignIn ? "key.fill" : "terminal.fill" }

    var body: some View {
        Card {
            HStack {
                Label(label, systemImage: symbol).font(.caption.weight(.semibold)).foregroundStyle(tint)
                Spacer()
                Text(ask.createdAt.ago).font(.caption).foregroundStyle(.tertiary)
            }
            Text(ask.title).font(.headline)
            if let detail = ask.detail, !detail.isEmpty {
                if ask.isPermission {
                    Text(detail).font(.system(.footnote, design: .monospaced)).foregroundStyle(.secondary).lineLimit(6)
                        .environment(\.layoutDirection, .leftToRight)
                } else {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            if ask.isSignIn {
                Text("Opens \(ask.urlHost ?? "the page") in Safari. Type passwords and codes there, never to Jarvis.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                if ask.isPermission {
                    Button { act(ask.needsPasskey ? "Approved with Face ID" : "Approved") { try await Asks.answer(ask, "approve") } } label: {
                        Label("Approve", systemImage: ask.needsPasskey ? "faceid" : "checkmark").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.pill)
                    .accessibilityIdentifier("inbox.ask.approve")
                    Button { act("Denied") { try await Asks.answer(ask, "deny") } } label: { Label("Deny", systemImage: "xmark").frame(maxWidth: .infinity) }
                        .buttonStyle(.quiet)
                } else if ask.isSignIn {
                    if let s = ask.url, let url = URL(string: s) {
                        Button {
                            openURL(url)
                            Task { try? await Asks.acknowledge(ask.id) }
                        } label: { Label("Open", systemImage: "safari").frame(maxWidth: .infinity) }
                        .buttonStyle(.pill)
                    }
                    Button { act("Thanks") { try await Asks.answer(ask, "done") } } label: { Text("Done").frame(maxWidth: .infinity) }
                        .buttonStyle(.quiet)
                } else if let runId = ask.teamRunId {
                    // The team (CEO + workers): a budget pause (continue / finish / cancel) or "the brief is ready".
                    if ask.options.contains("continue") {
                        Button { act("Continuing") { try await Asks.answer(ask, "continue") } } label: { Text("Continue").frame(maxWidth: .infinity) }
                            .buttonStyle(.pill)
                            .accessibilityIdentifier("inbox.team.continue")
                        Button { act("Finishing with what we have") { try await Asks.answer(ask, "finish") } } label: { Text("Finish").frame(maxWidth: .infinity) }
                            .buttonStyle(.quiet)
                    } else {
                        NavigationLink(value: Route.teamRun(runId)) { Label("Open brief", systemImage: "doc.text.magnifyingglass").frame(maxWidth: .infinity) }
                            .buttonStyle(.pill)
                    }
                    if ask.options.contains("continue") {
                        NavigationLink(value: Route.teamRun(runId)) { Image(systemName: "person.3").frame(minWidth: 36, minHeight: 36) }
                            .buttonStyle(.quiet)
                            .accessibilityLabel("Open the team run")
                    }
                } else if ask.options.contains("done") {
                    Button { act("Marked done") { try await Asks.answer(ask, "done") } } label: { Text("Done").frame(maxWidth: .infinity) }
                        .buttonStyle(.pill)
                }
                Menu {
                    Button("Later (30 min)", systemImage: "clock") { act("Snoozed for 30 minutes") { try await Asks.snooze(ask.id) } }
                    if ask.isPermission {
                        Button("Answer on the PC", systemImage: "desktopcomputer") { act("Left for the PC prompt") { try await Asks.cancel(ask.id) } }
                    } else if ask.options.contains("dismiss") {
                        Button("Dismiss", systemImage: "xmark.circle") { act("Dismissed") { try await Asks.answer(ask, "dismiss") } }
                    }
                    if ask.options.contains("cancel") {
                        Button("Cancel the run", systemImage: "stop.circle", role: .destructive) { act("Cancelled") { try await Asks.answer(ask, "cancel") } }
                    }
                } label: { Image(systemName: "ellipsis").frame(minWidth: 36, minHeight: 36) }
                .buttonStyle(.quiet)
                .accessibilityLabel("More")
            }
            .controlSize(.large)
            .disabled(busy)
        }
    }

    private func act(_ success: String, _ work: @escaping () async throws -> Void) {
        busy = true
        Task { await Toaster.shared.run(success, work); busy = false }
    }
}
