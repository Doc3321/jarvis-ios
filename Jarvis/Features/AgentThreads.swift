import SwiftUI

/// Conversations with Jarvis's agent (several at once). A follow-up task points at the task it continues.
struct AgentThread: Identifiable, Hashable {
    let root: String
    let items: [AgentTask]          // oldest first
    var id: String { root }
    var last: AgentTask { items[items.count - 1] }
    var title: String { items[0].title }
    var active: Bool { items.contains { $0.isOpen } }
    enum Stage { case waiting, working, queued }
    /// Of an open conversation: what needs the owner comes first, and a queued task isn't work yet.
    var stage: Stage {
        if items.contains(where: { $0.status == "WaitingOwner" || $0.status == "WaitingApproval" }) { return .waiting }
        return items.contains { $0.status == "Running" } ? .working : .queued
    }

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
                                StatusPill(text: th.last.statusLabel, color: Theme.statusColor(th.last.shownStatus))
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
        if let h = t.helpMissed { return "Needs you: \(h)" }
        if t.status == "WaitingOwner", let h = t.help { return h }
        if t.status == "WaitingApproval", let s = t.approval?.summary { return s }
        return ChatRules.plain(String(ChatRules.withoutMarker(t.result ?? t.error ?? t.instruction ?? "").prefix(160)).replacingOccurrences(of: "\n", with: " "))
    }
}

/// One conversation: your messages, the agent's replies, live progress, approvals and help inline, and a reply bar.
struct AgentThreadView: View {
    let threadId: String
    @State private var tasks: Resource<[AgentTask]>
    @State private var text = ""
    @State private var sending = false
    @State private var sent = 0

    /// A "Full report" link can point at a task older than the latest 40: the server adds that task's whole thread.
    init(threadId: String) {
        self.threadId = threadId
        let id = UUID(uuidString: threadId).map { "?thread=\($0.uuidString.lowercased())" } ?? ""
        _tasks = State(initialValue: Resource<[AgentTask]>("/api/agent-tasks" + id))
    }

    private var thread: AgentThread? {
        AgentThread.build(tasks.value ?? []).first { $0.root == threadId || $0.items.contains { $0.id == threadId } }
    }

    var body: some View {
        ChatScroll(last: thread.map { "\($0.last.id)-\($0.last.status)-\($0.last.notesLog?.count ?? 0)" }, own: sent) {
            LazyVStack(spacing: 12) {
                if let th = thread {
                    ForEach(th.items) { t in TaskTurn(task: t) }
                } else if tasks.value == nil {
                    if let e = tasks.error { ErrorBanner(text: e) } else { ProgressView().padding(40) }
                } else {
                    EmptyState(symbol: "questionmark.bubble", title: "Not found", detail: "This conversation no longer exists.")
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { if let th = thread { replyBar(th) } }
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
        .onAppear { if text.isEmpty, let d = Config.shared.string(forKey: draft) { text = d } }
        .onChange(of: text) { if text.isEmpty { Config.shared.removeObject(forKey: draft) } else { Config.shared.set(text, forKey: draft) } }
        .live(tasks, every: 4)
    }

    private var draft: String { "draft-agent-\(threadId)" }

    private func replyBar(_ th: AgentThread) -> some View {
        TextBar(placeholder: th.last.isOpen ? "Message the agent while it works" : "Reply to continue", text: $text, disabled: sending) { send(to: th.last) }
    }

    private func send(to last: AgentTask) {
        let m = text.trimmed
        guard !m.isEmpty, !sending else { return }
        sending = true
        Task {
            do {
                try await API.shared.post("/api/agent-tasks/\(last.id)/reply", ["message": m])
                text = ""
                sent += 1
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

    @State private var busy = false     // one tap, one action: the buttons rest until the answer is in

    private func act(_ success: String, _ work: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task { await Toaster.shared.run(success, work); busy = false }
    }

    var body: some View {
        VStack(spacing: 10) {
            DayTitle(date: task.createdAt)
            MessageBubble(text: task.instruction ?? task.title, mine: true, time: task.createdAt)
            ForEach(Array(ChatRules.notes(task.notesLog).enumerated()), id: \.offset) { _, n in
                MessageBubble(text: n.text, mine: true, time: API.parseDate(n.at))
            }
            if task.status == "WaitingOwner", let h = task.help {
                Card {
                    Label("Needs you", systemImage: "hand.raised.fill").font(.caption.weight(.semibold)).foregroundStyle(Theme.waiting)
                    Text(h).font(.subheadline.weight(.semibold))
                    HStack(spacing: 10) {
                        NavigationLink { BrowserView() } label: { Label("Browser", systemImage: "safari").frame(maxWidth: .infinity) }
                            .buttonStyle(.pill)
                        Button { act("Thanks. It continues.") { try await API.shared.post("/api/agent-tasks/\(task.id)/help-done") } } label: {
                            Text("Done, continue").lineLimit(1).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.quiet)
                    }
                    .disabled(busy)
                }
            }
            if task.status == "WaitingApproval", let a = task.approval {
                Card {
                    Label(a.riskLevel.isHigh ? "Needs your OK · Face ID" : "Needs your OK", systemImage: a.riskLevel.isHigh ? "faceid" : "hand.raised.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(a.riskLevel.isHigh ? Theme.urgent : Theme.waiting)
                    Text(a.summary ?? a.action).font(.subheadline.weight(.semibold))
                    if let d = a.details, !d.isEmpty { Text(d).font(.caption).foregroundStyle(.secondary) }
                    HStack(spacing: 10) {
                        Button { act("Approved") { try await Approvals.approve(a.id) } } label: { Text(ChatRules.approveLabel(tool: "agent", action: a.action, kind: a.kind)).lineLimit(1).frame(maxWidth: .infinity) }
                            .buttonStyle(.pill)
                        Button { act("Denied") { try await Approvals.deny(a.id, reason: "denied in the iPhone app") } } label: { Text("Deny").frame(maxWidth: .infinity) }
                            .buttonStyle(.quiet)
                    }
                    .disabled(busy)
                }
            }
            if let r = task.result ?? task.error {
                MessageBubble(text: ChatRules.withoutMarker(r), mine: false, time: task.completedAt ?? task.updatedAt, failed: task.status == "Failed")
            } else if task.status == "Running" || task.status == "Queued" {
                LiveProgress(task: task)
            } else if !task.isOpen {
                Text(task.statusLabel).font(.caption).foregroundStyle(.secondary)
            }
            if let h = task.helpMissed {
                Card {
                    Text("It stopped because this was still open. Do it now and it goes on.").font(.caption).foregroundStyle(.secondary)
                    Text(h).font(.subheadline.weight(.semibold))
                    HStack(spacing: 10) {
                        NavigationLink { BrowserView() } label: { Label("Browser", systemImage: "safari").frame(maxWidth: .infinity) }
                            .buttonStyle(.pill)
                        Button { act("Thanks. It goes on.") { try await API.shared.post("/api/agent-tasks/\(task.id)/help-done") } } label: {
                            Text("Done, go on").lineLimit(1).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.quiet)
                    }
                    .disabled(busy)
                }
            }
            if task.status == "Succeeded", let instruction = task.instruction, instruction.count <= 2000 {
                Menu {
                    Button("Every day") { again(instruction, "daily 08:00", "Every day") }
                    Button("Sunday to Thursday") { again(instruction, "weekdays 08:00", "Sunday to Thursday") }
                    Button("Every week") { again(instruction, "weekly \(ChatRules.weekday(.now)) 08:00", "Every week") }
                } label: { Label("Do this again", systemImage: "repeat").font(.caption.weight(.semibold)) }
                .disabled(busy)
                .accessibilityIdentifier("agent.again")
            }
            if task.status == "NotLive" {
                HStack {
                    Text(task.statusLabel).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.waiting)
                    Spacer()
                    Button("It's live now") { Task { await Toaster.shared.run("Marked as live") { try await API.shared.post("/api/agent-tasks/\(task.id)/live") } } }
                        .buttonStyle(.quiet)
                }
            }
        }
    }

    /// The finished task as a scheduled one, at eight in the morning; the rest is changed in Scheduled tasks.
    private func again(_ instruction: String, _ schedule: String, _ words: String) {
        let body = ["name": String(task.title.prefix(120)), "instruction": instruction, "schedule": schedule, "kind": "agent"]
        act("\(words) at 08:00. Change it in Plan.") { try await API.shared.post("/api/routines", body) }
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
        let said = lines.last { ChatRules.isSpoken($0) }.map { ChatRules.plain(ChatRules.logLine($0)).trimmed }
        let step = lines.last.map { ChatRules.logLine($0).prefix(140) }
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
                    ScrollView { Text(lines.suffix(120).map(ChatRules.logLine).joined(separator: "\n")).font(.caption2.monospaced()).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                        .frame(maxHeight: 260)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Theme.surface, in: .rect(cornerRadius: 20, style: .continuous))
            Spacer(minLength: 40)
        }
        .live(res, every: 3)
    }
}
