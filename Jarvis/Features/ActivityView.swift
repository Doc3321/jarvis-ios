import SwiftUI

/// Activity: what Jarvis and his agent are doing right now, and what they did.
struct ActivityView: View {
    @State private var tasks = Resource<[AgentTask]>("/api/agent-tasks")
    @State private var today = Resource<Today>("/api/today")
    @State private var runs = Resource<[Run]>("/api/activity?limit=40")
    @State private var newTask = false
    @Binding var showControl: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let e = tasks.error, tasks.value == nil { ErrorBanner(text: e) }
                    let open = (tasks.value ?? []).filter(\.isOpen)
                    if !open.isEmpty {
                        SectionHeader(title: "Working on", count: open.count)
                        ForEach(open) { t in NavigationLink(value: Route.agent) { TaskCard(t: t) }.buttonStyle(.plain) }
                    }
                    let adv = today.value?.advanced ?? []
                    if !adv.isEmpty {
                        SectionHeader(title: "Moved forward")
                        ForEach(Array(adv.enumerated()), id: \.offset) { _, a in
                            Card {
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: icon(a.kind)).font(.title3).foregroundStyle(Theme.accent).frame(width: 28)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(a.title).font(.headline)
                                        if !a.detail.isEmpty { Text(a.detail).font(.subheadline).foregroundStyle(.secondary) }
                                        Text(a.at.ago).font(.caption).foregroundStyle(.tertiary)
                                    }
                                }
                            }
                        }
                    }
                    let done = (tasks.value ?? []).filter { !$0.isOpen }.prefix(12)
                    if !done.isEmpty {
                        SectionHeader(title: "Agent results")
                        ForEach(Array(done)) { t in NavigationLink(value: Route.agent) { TaskCard(t: t) }.buttonStyle(.plain) }
                    }
                    if let r = runs.value, !r.isEmpty {
                        SectionHeader(title: "Why he acted")
                        ForEach(r.prefix(15)) { run in RunCard(run: run) }
                    }
                    if tasks.value?.isEmpty == true && today.value?.advanced?.isEmpty != false && runs.value?.isEmpty != false {
                        EmptyState(symbol: "sparkles", title: "Quiet so far", detail: "Give him a task with + and watch it here.")
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 30)
            }
            .navigationTitle("Activity")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink(value: Route.browser) { Image(systemName: "safari") }.accessibilityLabel("Agent browser")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { newTask = true } label: { Image(systemName: "plus") }.accessibilityLabel("New agent task").accessibilityIdentifier("activity.new")
                }
                ControlButton(show: $showControl)
            }
            .navigationDestination(for: Route.self) { $0.view }
            .live(every: 8) {
                async let a: Void = tasks.load(); async let b: Void = today.load(); async let c: Void = runs.load()
                _ = await (a, b, c)
            }
            .sheet(isPresented: $newTask) { NewTaskSheet().presentationDetents([.medium]) }
        }
    }

    private func icon(_ kind: String) -> String {
        switch kind {
        case "email": "envelope.fill"
        case "agent": "globe"
        case "research": "magnifyingglass"
        case "calendar": "calendar"
        default: "sparkle"
        }
    }
}

struct TaskCard: View {
    let t: AgentTask
    var body: some View {
        Card(tint: Theme.statusColor(t.status)) {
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
                        Task { await Toaster.shared.run("On it") { try await API.shared.post("/api/agent-tasks", ["instruction": t]) } }
                        dismiss()
                    }
                    .disabled(text.trimmed.isEmpty)
                }
            }
        }
    }
}

/// The agent's tasks with their live log, cancel, and approvals.
struct AgentView: View {
    @State private var tasks = Resource<[AgentTask]>("/api/agent-tasks")
    @State private var selected: String?

    var body: some View {
        List {
            if let e = tasks.error, tasks.value == nil { ErrorBanner(text: e) }
            ForEach(tasks.value ?? []) { t in
                VStack(alignment: .leading, spacing: 8) {
                    TaskCard(t: t)
                    if let a = t.approval, t.status == "WaitingApproval" {
                        HStack(spacing: 10) {
                            Button("Approve") { Task { await Toaster.shared.run("Approved") { try await Approvals.approve(a.id) } } }
                                .buttonStyle(.glassProminent).tint(Theme.ok).frame(maxWidth: .infinity)
                            Button("Deny") { Task { await Toaster.shared.run("Denied — the agent stops that step") { try await Approvals.deny(a.id, reason: "denied in the iPhone app") } } }
                                .buttonStyle(.glass).frame(maxWidth: .infinity)
                        }
                    }
                    HStack {
                        Button(selected == t.id ? "Hide log" : "Show log") { selected = selected == t.id ? nil : t.id }.font(.caption)
                        Spacer()
                        if t.isOpen {
                            Button("Cancel", role: .destructive) { Task { await Toaster.shared.run("Cancelled") { try await API.shared.post("/api/agent-tasks/\(t.id)/cancel") } } }.font(.caption)
                        }
                    }
                    .buttonStyle(.borderless)
                    if selected == t.id { TaskLog(id: t.id) }
                }
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            }
        }
        .listStyle(.plain)
        .navigationTitle("Agent")
        .live(tasks, every: 6)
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
        .background(.background.tertiary, in: .rect(cornerRadius: 12))
        .live(res, every: 4)
    }
}

/// The agent's own Chromium on the server, live (noVNC page). The owner signs in or solves a CAPTCHA here himself.
struct BrowserView: View {
    var body: some View {
        WebScreen(path: "/ai/browser", title: "Agent browser")
    }
}
