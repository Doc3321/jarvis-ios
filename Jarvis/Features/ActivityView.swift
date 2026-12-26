import SwiftUI

/// Agents: what they are doing now, what they finished, and the ways to put them to work.
struct AgentsView: View {
    @State private var tasks = Resource<[AgentTask]>("/api/agent-tasks")
    @State private var runs = Resource<[Run]>("/api/activity?limit=40")
    @State private var team = Resource<[TeamRunSummary]>("/api/team/runs")
    @State private var newTask = false
    @Binding var showControl: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    // Also over an old list: otherwise a lost connection looks like agents that are stuck.
                    if let e = tasks.error { ErrorBanner(text: e) }
                    let threads = AgentThread.build(tasks.value ?? [])
                    let open = threads.filter(\.active)
                    if tasks.value != nil && open.isEmpty {
                        EmptyState(symbol: "person.2", title: "No one is working", detail: "Give an agent a job and follow it here.")
                    }
                    Button { newTask = true } label: { Text("New task").frame(maxWidth: .infinity) }
                        .buttonStyle(.pill).controlSize(.large)
                        .accessibilityIdentifier("agents.new")
                    if !open.isEmpty {
                        SectionHeader(title: "Working on", count: open.count)
                        ForEach(open) { th in threadCard(th) }
                    }
                    teamSection
                    links
                    let done = Array(threads.filter { !$0.active }.prefix(12))
                    if !done.isEmpty {
                        SectionHeader(title: "Finished")
                        ForEach(done) { th in threadCard(th) }
                    }
                    if let r = runs.value, !r.isEmpty {
                        SectionHeader(title: "Why he acted")
                        ForEach(r.prefix(15)) { run in RunCard(run: run) }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 32)
            }
            .navigationTitle("Agents")
            .toolbar { ControlButton(show: $showControl) }
            .navigationDestination(for: Route.self) { $0.view }
            .live(every: 8) {
                async let a: Void = tasks.load(); async let c: Void = runs.load(); async let d: Void = team.load()
                _ = await (a, c, d)
            }
            .sheet(isPresented: $newTask) { NewTaskSheet().presentationDetents([.medium]) }
        }
    }

    private func threadCard(_ th: AgentThread) -> some View {
        NavigationLink { AgentThreadView(threadId: th.root) } label: { TaskCard(t: th.last) }.buttonStyle(.plain)
    }

    @ViewBuilder private var teamSection: some View {
        let teamRuns: [TeamRunSummary] = (team.value ?? []).filter { $0.showInActivity }
        if !teamRuns.isEmpty {
            SectionHeader(title: "Team", count: teamRuns.filter { $0.isActive }.count)
            ForEach(teamRuns) { r in NavigationLink(value: Route.teamRun(r.id)) { TeamRunRow(run: r) }.buttonStyle(.plain) }
        }
    }

    private var links: some View {
        Card {
            link(.team, "person.3", "Research team", "Several agents, sources, one brief").accessibilityIdentifier("agents.team")
            link(.workspaceTasks, "terminal", "Claude Code on the server", "Coding sessions")
            link(.codeHandoffs, "arrow.triangle.branch", "Code handoffs")
            link(.work, "square.grid.2x2", "Sections and specialists")
            link(.group, "bubble.left.and.bubble.right", "The group", "Everyone in one room")
            link(.aiChats, "text.bubble", "Claude and ChatGPT", "Plain chats on your accounts")
        }
        .padding(.top, 8)
    }

    private func link(_ r: Route, _ symbol: String, _ title: String, _ detail: String? = nil) -> some View {
        NavigationLink(value: r) { LinkRow(symbol: symbol, title: title, detail: detail) }.buttonStyle(.plain)
    }
}

struct TaskCard: View {
    let t: AgentTask
    var body: some View {
        Card {
            HStack {
                StatusPill(text: t.statusLabel, color: Theme.statusColor(t.status))
                if t.status == "Running" { ProgressView().controlSize(.mini) }
                Spacer()
                Text((t.completedAt ?? t.createdAt).ago).font(.caption).foregroundStyle(.tertiary)
            }
            Text(t.title).font(.headline).foregroundStyle(.primary).multilineTextAlignment(.leading)
            if let r = t.result, !r.isEmpty { Text(r).font(.subheadline).foregroundStyle(.secondary).lineLimit(4).multilineTextAlignment(.leading) }
            if let e = t.error, !e.isEmpty { Text(e).font(.subheadline).foregroundStyle(Theme.urgent).lineLimit(3) }
            if let h = t.help { Label(h, systemImage: "hand.point.up.left.fill").font(.subheadline).foregroundStyle(Theme.waiting) }
        }
    }
}

struct RunCard: View {
    let run: Run
    @State private var open = false
    var body: some View {
        Card {
            Button { withAnimation(.snappy) { open.toggle() } } label: {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(run.whatHappened).font(.headline).foregroundStyle(.primary).multilineTextAlignment(.leading)
                        Text(run.actionChosen).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    }
                    Spacer()
                    Image(systemName: "chevron.down").rotationEffect(.degrees(open ? 180 : 0)).foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)
            if open {
                WhyRow(label: "Why it matters", text: run.whyConnected)
                WhyRow(label: "What he did", text: run.whatItDid)
                if let w = run.whyContacted { WhyRow(label: "Why he contacted you", text: w) }
                ForEach(run.checks, id: \.name) { c in
                    Label("\(c.name): \(c.detail)", systemImage: c.passed ? "checkmark.circle" : "xmark.circle").font(.caption).foregroundStyle(c.passed ? Theme.ok : Theme.urgent)
                }
            }
            Text(run.createdAt.ago).font(.caption).foregroundStyle(.tertiary)
        }
    }
}

struct NewTaskSheet: View {
    @State private var text = ""
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("e.g. Find a guard shoe under 500 NIS and compare the top 3", text: $text, axis: .vertical)
                        .lineLimit(3...8)
                        .accessibilityIdentifier("task.input")
                } footer: {
                    Text("His agent works in its own browser on your server. Buying, paying, posting and deleting always come back to you first.")
                }
            }
            .navigationTitle("New agent task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start") {
                        let t = text.trimmed
                        busy = true
                        Task {
                            if await Toaster.shared.run("On it", { try await API.shared.post("/api/agent-tasks", ["instruction": t]) }) { dismiss() }
                            busy = false
                        }
                    }
                    .disabled(text.trimmed.isEmpty || busy)
                }
            }
        }
    }
}

struct TaskLog: View {
    struct Log: Decodable, Sendable { let log: String; let status: String }
    let id: String
    @State private var res: Resource<Log>

    init(id: String) {
        self.id = id
        _res = State(initialValue: Resource("/api/agent-tasks/\(id)/log"))
    }

    var body: some View {
        ScrollView {
            Text(res.value?.log.isEmpty == false ? String(res.value!.log.suffix(6000)) : "No log yet")
                .font(.system(.caption2, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .frame(maxHeight: 260)
        .padding(10)
        .background(Theme.raised, in: .rect(cornerRadius: 12))
        .live(res, every: 4)
    }
}

/// The agent's own Chromium on the server, live (noVNC page). The owner signs in or solves a CAPTCHA here himself.
/// The agent's own Chromium on the server. Native around a live view: status, "Jarvis needs you" cards and Restart are
/// native; only the live screen (the remote browser's video stream, with Take over / keyboard) is the streamed page.
struct BrowserView: View {
    @State private var tasks = Resource<[AgentTask]>("/api/agent-tasks")
    @State private var status = Resource<JSONValue>("/api/workspace/browser")
    @State private var reloadKey = 0

    private var needsYou: [AgentTask] { (tasks.value ?? []).filter { $0.status == "WaitingOwner" && $0.help != nil } }
    private var stateText: String {
        if status.value?["switchedOff"] == .bool(true) { return "Switched off in Mission Control" }
        return status.value?["browser"]?["state"]?.string.map { $0.capitalized } ?? "Connecting…"
    }

    var body: some View {
        VStack(spacing: 10) {
            ForEach(needsYou) { t in
                VStack(alignment: .leading, spacing: 8) {
                    Label("Jarvis needs you", systemImage: "hand.raised.fill").font(.caption.weight(.semibold)).foregroundStyle(Theme.waiting)
                    Text(t.help ?? "").font(.subheadline.weight(.semibold))
                    Text("Tap Take over in the live view, do it yourself, then continue. Jarvis never types passwords or solves CAPTCHAs.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button { Task { await Toaster.shared.run("Thanks: the agent continues") { try await API.shared.post("/api/agent-tasks/\(t.id)/help-done") } } } label: {
                        Text("Done, continue").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.pill)
                }
                .padding(14)
                .background(Theme.surface, in: .rect(cornerRadius: 20, style: .continuous))
            }
            WebContainer(path: "/ai/browser?embed=1")
                .id(reloadKey)
                .clipShape(.rect(cornerRadius: 18, style: .continuous))
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
        .navigationTitle("Agent browser")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text("Agent browser").font(.headline)
                    Text(stateText).font(.caption2).foregroundStyle(.secondary)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { reloadKey += 1 } label: { Label("Reconnect the live view", systemImage: "arrow.clockwise") }
                    Button(role: .destructive) {
                        Task { await Toaster.shared.run("Restarting the browser") { try await API.shared.post("/api/workspace/browser/restart") }; reloadKey += 1 }
                    } label: { Label("Restart the browser", systemImage: "power") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .live(every: 4) {
            async let a: Void = tasks.load(); async let b: Void = status.load()
            _ = await (a, b)
        }
    }
}
