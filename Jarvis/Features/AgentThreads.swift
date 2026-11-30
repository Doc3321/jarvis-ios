import SwiftUI

/// Conversations with Jarvis's agent (several at once). A follow-up task points at the task it continues.
struct AgentThread: Identifiable, Hashable {
    let root: String
    let items: [AgentTask]          // oldest first
    var id: String { root }
    var last: AgentTask { items[items.count - 1] }
    var title: String { items[0].title }
    var active: Bool { items.contains { $0.isOpen } }

    static func build(_ tasks: [AgentTask]) -> [AgentThread] {
        let byId = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func rootOf(_ t: AgentTask) -> String {
            var r = t; var seen = Set<String>()
            while let p = r.parentTaskId, let parent = byId[p], !seen.contains(r.id) { seen.insert(r.id); r = parent }
            return r.id
        }
        let groups = Dictionary(grouping: tasks, by: rootOf)
        return groups.map { AgentThread(root: $0.key, items: $0.value.sorted { $0.createdAt < $1.createdAt }) }
            .sorted { a, b in a.active != b.active ? a.active : (a.last.updatedAt ?? a.last.createdAt) > (b.last.updatedAt ?? b.last.createdAt) }
    }
}

/// Agent home: start a conversation, and the list of conversations.
struct AgentView: View {
    @State private var tasks = Resource<[AgentTask]>("/api/agent-tasks")
    @State private var newText = ""
    @State private var starting = false
    @State private var openThread: String?

    var body: some View {
        let threads = AgentThread.build(tasks.value ?? [])
        List {
            Section {
                TextField("Ask the agent to do something…", text: $newText, axis: .vertical)
                    .lineLimit(2...6)
                    .accessibilityIdentifier("agent.new")
                Button {
                    let t = newText.trimmed
                    starting = true
                    Task {
                        do {
                            let r: IdResult = try await API.shared.post("/api/agent-tasks", ["instruction": t], as: IdResult.self)
                            newText = ""
                            await tasks.load()
                            openThread = r.id
                        } catch { Toaster.shared.show(error.localizedDescription, error: true) }
                        starting = false
                    }
                } label: { Label(starting ? "Starting…" : "Start", systemImage: "paperplane.fill") }
                .disabled(newText.trimmed.count < 5 || starting)
            } header: { Text("New conversation") } footer: {
                Text("It works in its own browser on your server and asks you before buying, paying, sending, posting or deleting.")
            }

            Section("Conversations") {
                if tasks.value == nil { ProgressView() }
                if tasks.value?.isEmpty == true { Text("No agent tasks yet.").foregroundStyle(.secondary) }
                ForEach(threads) { th in
                    NavigationLink(value: th.root) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(th.title).font(.headline).lineLimit(1)
                                Spacer()
                                StatusPill(text: th.last.statusLabel, color: Theme.statusColor(th.last.status))
                            }
                            Text(preview(th.last)).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                            if th.items.count > 1 { Text("\(th.items.count) messages").font(.caption2).foregroundStyle(.tertiary) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Agent")
        .navigationDestination(for: String.self) { AgentThreadView(threadId: $0) }
        .navigationDestination(item: $openThread) { AgentThreadView(threadId: $0) }
        .live(tasks, every: 5)
    }

    private func preview(_ t: AgentTask) -> String {
        if t.status == "WaitingOwner", let h = t.help { return h }
        if t.status == "WaitingApproval", let s = t.approval?.summary { return s }
        return String((t.result ?? t.error ?? t.instruction ?? "").prefix(160))
    }
}

/// One conversation: your messages, the agent's replies, live progress, approvals and help inline, and a reply bar.
struct AgentThreadView: View {
    let threadId: String
    @State private var tasks = Resource<[AgentTask]>("/api/agent-tasks")
    @State private var text = ""
    @State private var sending = false
    @FocusState private var focused: Bool

    private var thread: AgentThread? {
        AgentThread.build(tasks.value ?? []).first { $0.root == threadId || $0.items.contains { $0.id == threadId } }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    if let th = thread {
                        ForEach(th.items) { t in TaskTurn(task: t) }
                    } else if tasks.value == nil {
                        ProgressView().padding(40)
                    } else {
                        EmptyState(symbol: "questionmark.bubble", title: "Not found", detail: "This conversation isn't in the last 40 agent tasks.")
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 14).padding(.top, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .onChange(of: thread?.items.count) { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
        }
        .safeAreaInset(edge: .bottom) { if let th = thread { replyBar(th) } }
        .navigationTitle(thread?.title ?? "Agent")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let th = thread, th.last.isOpen {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) {
                        Task { await Toaster.shared.run("Stopped") { try await API.shared.post("/api/agent-tasks/\(th.last.id)/cancel") } }
                    } label: { Image(systemName: "stop.circle") }
                    .accessibilityLabel("Stop")
                }
            }
        }
        .live(tasks, every: 4)
    }

    private func replyBar(_ th: AgentThread) -> some View {
        GlassEffectContainer(spacing: 10) {
            HStack(alignment: .bottom, spacing: 10) {
                TextField(th.last.isOpen ? "Message the agent while it works…" : "Reply to continue…", text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focused)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22, style: .continuous))
                Button { send(to: th.last) } label: {
                    Image(systemName: "arrow.up").font(.title3.weight(.bold)).frame(width: 46, height: 46)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .disabled(text.trimmed.isEmpty || sending)
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 6)
    }

    private func send(to last: AgentTask) {
        let m = text.trimmed
        guard !m.isEmpty else { return }
        sending = true
        Task {
            do {
                try await API.shared.post("/api/agent-tasks/\(last.id)/reply", ["message": m])
                text = ""
                Toaster.shared.show(last.isOpen ? "Sent: the agent reads it at its next step" : "Continuing this conversation")
                await tasks.load()
            } catch { Toaster.shared.show(error.localizedDescription, error: true) }
            sending = false
        }
    }
}

/// One run in a thread: Ilay's instruction, his mid-run messages, cards that need him, then the agent's reply.
private struct TaskTurn: View {
    let task: AgentTask

    private var notes: [(String, String)] {
        (task.notesLog ?? "").split(separator: "\n").map { line in
            let s = String(line)
            if s.hasPrefix("["), let close = s.firstIndex(of: "]") {
                let textStart = s.index(close, offsetBy: 2, limitedBy: s.endIndex) ?? s.endIndex
                return (String(s[s.index(after: s.startIndex)..<close]), String(s[textStart...]))
            }
            return ("", s)
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            ChatBubble(text: task.instruction ?? task.title, mine: true, time: task.createdAt)
            ForEach(Array(notes.enumerated()), id: \.offset) { _, n in
                ChatBubble(text: n.1, mine: true, time: API.parseDate(n.0))
            }
            if task.status == "WaitingOwner", let h = task.help {
                Card(tint: Theme.waiting) {
                    Label("Needs you", systemImage: "hand.raised.fill").font(.caption.weight(.semibold)).foregroundStyle(Theme.waiting)
                    Text(h).font(.subheadline.weight(.semibold))
                    HStack(spacing: 10) {
                        NavigationLink { BrowserView() } label: { Label("Browser", systemImage: "safari").frame(maxWidth: .infinity) }
                            .buttonStyle(.glassProminent)
                        Button { Task { await Toaster.shared.run("Thanks: it continues") { try await API.shared.post("/api/agent-tasks/\(task.id)/help-done") } } } label: {
                            Text("Done, continue").lineLimit(1).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
            if task.status == "WaitingApproval", let a = task.approval {
                Card(tint: a.riskLevel.isHigh ? Theme.urgent : Theme.waiting) {
                    Label(a.riskLevel.isHigh ? "Needs your OK · Face ID" : "Needs your OK", systemImage: a.riskLevel.isHigh ? "faceid" : "hand.raised.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(a.riskLevel.isHigh ? Theme.urgent : Theme.waiting)
                    Text(a.summary ?? a.action).font(.subheadline.weight(.semibold))
                    if let d = a.details, !d.isEmpty { Text(d).font(.caption).foregroundStyle(.secondary) }
                    HStack(spacing: 10) {
                        Button { Task { await Toaster.shared.run("Approved") { try await Approvals.approve(a.id) } } } label: { Text("Approve").frame(maxWidth: .infinity) }
                            .buttonStyle(.glassProminent).tint(Theme.ok)
                        Button { Task { await Toaster.shared.run("Denied") { try await Approvals.deny(a.id, reason: "denied in the iPhone app") } } } label: { Text("Deny").frame(maxWidth: .infinity) }
                            .buttonStyle(.glass)
                    }
                }
            }
            if let r = task.result ?? task.error {
                ChatBubble(text: r, mine: false, time: task.completedAt ?? task.updatedAt, failed: task.status == "Failed")
            } else if task.status == "Running" || task.status == "Queued" {
                LiveProgress(task: task)
            } else if !task.isOpen {
                Text(task.statusLabel).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct ChatBubble: View {
    let text: String
    let mine: Bool
    var time: Date? = nil
    var failed = false
    @State private var expanded = false

    var body: some View {
        let long = text.count > 1200
        HStack {
            if mine { Spacer(minLength: 40) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(long && !expanded ? String(text.prefix(900)) + "…" : text)
                        .textSelection(.enabled)
                    if long {
                        Button(expanded ? "Show less" : "Show more") { withAnimation { expanded.toggle() } }
                            .font(.footnote.weight(.semibold))
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .foregroundStyle(mine ? .white : (failed ? Theme.urgent : .primary))
                .background(mine ? AnyShapeStyle(Theme.accent.gradient) : AnyShapeStyle(.background.secondary), in: .rect(cornerRadius: 20, style: .continuous))
                if let time { Text(time.clock).font(.caption2).foregroundStyle(.tertiary) }
            }
            if !mine { Spacer(minLength: 40) }
        }
    }
}

/// Live: what the agent is doing right now (its latest message / step), refreshed every few seconds.
private struct LiveProgress: View {
    struct Log: Decodable, Sendable { let log: String; let status: String }
    let task: AgentTask
    @State private var res: Resource<Log>
    @State private var showAll = false

    init(task: AgentTask) {
        self.task = task
        _res = State(initialValue: Resource("/api/agent-tasks/\(task.id)/log"))
    }

    var body: some View {
        let lines = (res.value?.log ?? "").split(separator: "\n").map(String.init).filter { !$0.trimmed.isEmpty }
        let said = lines.last { $0.hasPrefix("💬") }.map { String($0.dropFirst(2)).trimmed }
        let step = lines.last.map { String($0.drop { "🔧💬⚠️ ".contains($0) }).prefix(140) }
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(task.status == "Queued" ? "Waiting for the agent to be free" : "Working").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                }
                if let said, !said.isEmpty { Text(said).font(.callout).foregroundStyle(.secondary).lineLimit(6) }
                if let step, said == nil || !(said ?? "").hasPrefix(String(step.prefix(20))) {
                    Text(String(step)).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(2)
                }
                if !lines.isEmpty {
                    Button(showAll ? "Hide steps" : "Show all steps") { showAll.toggle() }.font(.caption)
                }
                if showAll {
                    ScrollView { Text(String((res.value?.log ?? "").suffix(6000))).font(.caption2.monospaced()).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                        .frame(maxHeight: 260)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.background.secondary, in: .rect(cornerRadius: 20, style: .continuous))
            Spacer(minLength: 40)
        }
        .live(res, every: 3)
    }
}
