import SwiftUI

/// Agents: what they are doing now, what they finished, and the ways to put them to work.
struct AgentsView: View {
    @State private var tasks = Resource<[AgentTask]>("/api/agent-tasks")
    @State private var runs = Resource<[Run]>("/api/activity?limit=40")
    @State private var team = Resource<[TeamRunSummary]>("/api/team/runs")
    @State private var jobs = Resource<[LeadJob]>("/api/lead-jobs")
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
                    if tasks.value != nil && open.isEmpty && !(jobs.value ?? []).contains(where: \.isOpen) {
                        EmptyState(symbol: "person.2", title: "No one is working", detail: "Give an agent a job and follow it here.")
                    }
                    Button { newTask = true } label: { Text("New task").frame(maxWidth: .infinity) }
                        .buttonStyle(.pill).controlSize(.large)
                        .accessibilityIdentifier("agents.new")
                    jobSection("Jobs Jarvis leads", (jobs.value ?? []).filter(\.isOpen))
                    openSection("Waiting for you", open.filter { $0.stage == .waiting })
                    openSection("Working", open.filter { $0.stage == .working })
                    openSection("Queued", open.filter { $0.stage == .queued })
                    teamSection
                    links
                    jobSection("Finished jobs", Array((jobs.value ?? []).filter { !$0.isOpen }.prefix(5)))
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
                async let a: Void = tasks.load(); async let c: Void = runs.load(); async let d: Void = team.load(); async let j: Void = jobs.load()
                _ = await (a, c, d, j)
            }
            .sheet(isPresented: $newTask) { NewTaskSheet().presentationDetents([.medium]) }
        }
    }

    @ViewBuilder private func openSection(_ title: String, _ list: [AgentThread]) -> some View {
        if !list.isEmpty {
            SectionHeader(title: title, count: list.count)
            ForEach(list) { th in threadCard(th) }
        }
    }

    @ViewBuilder private func jobSection(_ title: String, _ list: [LeadJob]) -> some View {
        if !list.isEmpty {
            SectionHeader(title: title, count: list.count)
            ForEach(list) { j in NavigationLink { LeadJobView(id: j.id) } label: { LeadJobCard(job: j) }.buttonStyle(.plain).accessibilityIdentifier("agents.job") }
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

/// The agent's own Chromium on the server, live (the web page /ai/browser, docs/TAKE_CONTROL.md). The owner signs in or solves a CAPTCHA here himself.
/// The agent's own Chromium on the server. Native around a live view: status, "Jarvis needs you" cards and Restart are
/// native; only the live screen (the remote browser's video stream, with Take control and the keyboard) is the streamed page.
struct BrowserView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var ready = false
    @State private var reloadKey = 0

    // The page draws everything, in the shape of this phone: tabs, address, take control, what Jarvis asked and the X.
    var body: some View {
        WebContainer(path: "/ai/browser?embed=1", onClose: { dismiss() }, onReady: { ready = $0 })
            .id(reloadKey)
            .ignoresSafeArea()
            .background(Color.black.ignoresSafeArea())
            .overlay(alignment: .top) { if !ready { wayOut } }
            .toolbar(.hidden, for: .navigationBar, .tabBar)
            .onAppear { Orientation.allow(.allButUpsideDown) }
            .onDisappear { Orientation.allow(.portrait) }
    }

    /// Until the page is there, and when it can't be reached.
    private var wayOut: some View {
        HStack {
            Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                .accessibilityLabel("Close")
                .accessibilityIdentifier("browser.close")
            Spacer()
            Button { reloadKey += 1 } label: { Image(systemName: "arrow.clockwise").frame(width: 44, height: 44) }
                .accessibilityLabel("Try again")
        }
        .font(.body.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
    }
}

/// The app is upright everywhere except on the live browser.
@MainActor enum Orientation {
    static private(set) var allowed: UIInterfaceOrientationMask = .portrait

    static func allow(_ mask: UIInterfaceOrientationMask) {
        guard allowed != mask else { return }
        allowed = mask
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                var top = window.rootViewController
                while let next = top?.presentedViewController { top = next }
                top?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            if mask == .portrait { scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in } }
        }
    }
}
