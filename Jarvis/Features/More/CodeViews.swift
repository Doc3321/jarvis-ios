import SwiftUI

// MARK: Code hand-offs: Claude Code / Codex changes a repo; you review the diff; Jarvis opens a draft PR.

struct HandoffRow: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let repo: String
    let request: String
    let agent: String
    let status: String
    let branch: String?
    let prUrl: String?
    let summary: String?
    let error: String?
    let createdAt: Date
    let updatedAt: Date
    var open: Bool { ["Preparing", "Running", "OpeningPr"].contains(status) }
    var label: String {
        switch status {
        case "ReadyForReview": "Ready for review"
        case "OpeningPr": "Opening PR"
        case "PrOpened": "PR opened"
        default: status
        }
    }
}

private struct Repo: Codable, Sendable, Hashable, Identifiable { let fullName: String; let isPrivate: Bool; var id: String { fullName } }

struct CodeHandoffsView: View {
    @State private var rows = Resource<[HandoffRow]>("/api/handoff")
    @State private var creating = false

    var body: some View {
        List {
            ForEach(rows.value ?? []) { h in
                NavigationLink { CodeHandoffDetail(id: h.id) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(h.repo).font(.caption.monospaced()).foregroundStyle(.secondary)
                            Spacer()
                            StatusPill(text: h.label, color: h.status == "Failed" ? Theme.urgent : h.status == "ReadyForReview" ? Theme.waiting : h.open ? Theme.accent : Theme.ok)
                        }
                        Text(h.request).lineLimit(2)
                        Text(h.updatedAt.ago).font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            }
            if rows.value?.isEmpty == true { Text("No code hand-offs yet.").foregroundStyle(.secondary) }
        }
        .navigationTitle("Code hand-offs")
        .toolbar { Button { creating = true } label: { Image(systemName: "plus") } }
        .sheet(isPresented: $creating) { NewHandoffSheet { Task { await rows.load() } } }
        .live(rows, every: 8)
    }
}

struct NewHandoffSheet: View {
    var onDone: () -> Void
    @State private var repos: [Repo] = []
    @State private var repo = ""
    @State private var prompt = ""
    @State private var agent = "claude"
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Picker("Repository", selection: $repo) {
                    Text("Choose…").tag("")
                    ForEach(repos) { Text($0.fullName).tag($0.fullName) }
                }
                Picker("Agent", selection: $agent) { Text("Claude Code").tag("claude"); Text("ChatGPT Codex").tag("chatgpt") }
                TextField("What should change?", text: $prompt, axis: .vertical).lineLimit(4...12)
                if let error { ErrorBanner(text: error) }
            }
            .navigationTitle("New hand-off")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start") {
                        Task {
                            do { try await API.shared.post("/api/handoff", ["repo": repo, "prompt": String(prompt.prefix(4000)), "agent": agent]); onDone(); dismiss() }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                    .disabled(repo.isEmpty || prompt.trimmed.count < 5)
                }
            }
            .task {
                do { repos = try await API.shared.get("/api/connections/github/repos", as: [Repo].self) }
                catch { self.error = "Couldn't list repositories (is GitHub connected?)" }
            }
        }
    }
}

struct CodeHandoffDetail: View {
    struct Detail: Codable, Sendable {
        struct Changes: Codable, Sendable { struct F: Codable, Sendable, Hashable { let path: String; let status: String; let safe: Bool }; let files: [F]; let stat: String; let diff: String; let diffTruncated: Bool }
        let handoff: HandoffRow
        let log: String?
        let changes: Changes?
        let reviewError: String?
    }
    let id: String
    @State private var res: Resource<Detail>
    @State private var showDiff = false
    @State private var showLog = false

    init(id: String) {
        self.id = id
        _res = State(initialValue: Resource("/api/handoff/\(id)"))
    }

    var body: some View {
        List {
            if let e = res.error, res.value == nil { ErrorBanner(text: e) }
            if let d = res.value {
                let h = d.handoff
                Section {
                    Text(h.request)
                    HStack { Text(h.repo).font(.caption.monospaced()); Spacer(); StatusPill(text: h.label) }
                    if h.open { HStack { ProgressView(); Text("Working…").foregroundStyle(.secondary) } }
                    if let e = h.error { Text(e).foregroundStyle(Theme.urgent) }
                }
                if let s = h.summary { Section { Text(s) } header: { Text("What it says it did") } footer: { Text("Reported by the agent, not verified. Check the changes below.") } }
                if let c = d.changes {
                    Section("Changes") {
                        Text(c.stat).font(.caption.monospaced())
                        ForEach(c.files, id: \.self) { f in
                            Label(f.path, systemImage: f.status == "A" ? "plus.square" : f.status == "D" ? "minus.square" : "square.and.pencil")
                                .font(.caption.monospaced()).foregroundStyle(f.safe ? .primary : Theme.urgent)
                        }
                        Button(showDiff ? "Hide the diff" : "Show the diff") { showDiff.toggle() }
                        if showDiff {
                            ScrollView(.horizontal) { Text(c.diff).font(.caption2.monospaced()).textSelection(.enabled) }.frame(maxHeight: 420)
                            if c.diffTruncated { Text("Diff truncated").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                if h.status == "ReadyForReview" {
                    Section {
                        Button("Open a draft PR") { Task { await Toaster.shared.run("Opening the PR") { try await API.shared.post("/api/handoff/\(id)/pr", ["title": h.request.prefix(70).description]) }; await res.load() } }
                            .buttonStyle(.pill)
                        Button("Discard", role: .destructive) { Task { await Toaster.shared.run("Discarded") { try await API.shared.post("/api/handoff/\(id)/discard") }; await res.load() } }
                    } footer: { Text("Nothing is pushed until you open the PR. You merge it yourself on GitHub.") }
                }
                if let pr = h.prUrl, let url = URL(string: pr) { Section { Link("Open the PR on GitHub", destination: url) } }
                if let log = d.log, !log.isEmpty {
                    Section {
                        Button(showLog ? "Hide the log" : "Show the agent's log") { showLog.toggle() }
                        if showLog { Text(String(log.suffix(8000))).font(.caption2.monospaced()).textSelection(.enabled) }
                    }
                }
            }
        }
        .navigationTitle("Hand-off")
        .navigationBarTitleDisplayMode(.inline)
        .live(res, every: 5)
    }
}

// MARK: Workspace tasks: Claude Code / Codex in the server workspace (shell, files, browser).

struct WorkspaceTask: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let parent: String?
    let agent: String
    let status: String
    let result: String?
    let error: String?
    let startedAt: Date
    let endedAt: Date?
}

struct WorkspaceTasksView: View {
    @State private var rows = Resource<[WorkspaceTask]>("/api/workspace/tasks")
    @State private var prompt = ""
    @State private var agent = "claude"

    var body: some View {
        List {
            Section {
                Picker("Agent", selection: $agent) { Text("Claude Code").tag("claude"); Text("ChatGPT Codex").tag("chatgpt") }.pickerStyle(.segmented)
                TextField("What should it do in the workspace?", text: $prompt, axis: .vertical).lineLimit(2...8)
                Button("Run") {
                    let p = prompt.trimmed
                    Task {
                        if await Toaster.shared.run("Started", { try await API.shared.post("/api/workspace/tasks", ["agent": agent, "prompt": p]) }) { prompt = "" }
                        await rows.load()
                    }
                }
                .disabled(prompt.trimmed.isEmpty)
            } footer: { Text("Runs on your server with its own shell, files and browser. Forgotten when the workspace restarts.") }
            Section("Recent") {
                ForEach(rows.value ?? []) { t in
                    NavigationLink { WorkspaceTaskDetail(id: t.id, agent: t.agent) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(t.agent == "codex" ? "Codex" : "Claude Code").font(.headline)
                                Spacer()
                                StatusPill(text: t.status.capitalized, color: t.status == "running" ? Theme.accent : t.status == "succeeded" ? Theme.ok : Theme.urgent)
                            }
                            Text((t.result ?? t.error ?? "").prefix(140)).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                            Text(t.startedAt.ago).font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Workspace")
        .live(rows, every: 6)
    }
}

struct WorkspaceTaskDetail: View {
    struct Full: Codable, Sendable { let id: String; let status: String; let result: String?; let error: String?; let files: [String]?; let log: String? }
    let id: String
    let agent: String
    @State private var res: Resource<Full>
    @State private var followUp = ""

    init(id: String, agent: String) {
        self.id = id; self.agent = agent
        _res = State(initialValue: Resource("/api/workspace/tasks/\(id)"))
    }

    var body: some View {
        List {
            if let t = res.value {
                Section { StatusPill(text: t.status.capitalized); if let r = t.result { Text(r).textSelection(.enabled) }; if let e = t.error { Text(e).foregroundStyle(Theme.urgent) } }
                if t.status == "running" {
                    Section { Button("Stop", role: .destructive) { Task { await Toaster.shared.run("Stopped") { try await API.shared.post("/api/workspace/tasks/\(id)/cancel") }; await res.load() } } }
                } else {
                    Section("Follow up") {
                        TextField("Continue in the same session…", text: $followUp, axis: .vertical).lineLimit(2...6)
                        Button("Send") {
                            let p = followUp.trimmed
                            Task { if await Toaster.shared.run("Continuing", { try await API.shared.post("/api/workspace/tasks", ["agent": agent == "codex" ? "chatgpt" : "claude", "prompt": p, "resume": id]) }) { followUp = "" } }
                        }
                        .disabled(followUp.trimmed.isEmpty)
                    }
                }
                if let f = t.files, !f.isEmpty { Section("Files") { ForEach(f.prefix(60), id: \.self) { Text($0).font(.caption.monospaced()) } } }
                if let log = t.log, !log.isEmpty { Section("Log") { Text(String(log.suffix(8000))).font(.caption2.monospaced()).textSelection(.enabled) } }
            } else if let e = res.error { ErrorBanner(text: e) } else { ProgressView() }
        }
        .navigationTitle("Task")
        .navigationBarTitleDisplayMode(.inline)
        .live(res, every: 4)
    }
}
