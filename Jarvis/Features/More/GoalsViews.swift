import SwiftUI

struct GoalFull: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let title: String
    let outcome: String
    let successCondition: String?
    let workspaceKey: String?
    let owner: String
    let deadlineUtc: Date?
    let importance: String
    let spendingLimitUsd: Double?
    let spentUsd: Double
    let status: String
    let isFixture: Bool
    let createdAt: Date
}

struct Assignment: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let role: String
    let environmentKey: String
    let objective: String
    let contextText: String
    let status: String
    let handoffPrompt: String?
    let nextActionOwner: String
    let verificationSummary: String?
    let deadlineUtc: Date?
    let lastUpdateAt: Date
    let createdAt: Date
}

private struct GoalDetail: Codable, Sendable {
    struct Dep: Codable, Sendable, Hashable, Identifiable { let id: String; let description: String; let waitingOn: String?; let resolved: Bool }
    struct Art: Codable, Sendable, Hashable, Identifiable { let id: String; let kind: String; let title: String; let status: String; let createdAt: Date }
    let goal: GoalFull
    let assignments: [Assignment]
    let dependencies: [Dep]
    let artifacts: [Art]
}

/// All goals: active first; add one; open one.
struct GoalsListView: View {
    @State private var goals = Resource<[GoalFull]>("/api/goals")
    @State private var adding = false

    var body: some View {
        List {
            let groups = Dictionary(grouping: goals.value ?? [], by: \.status)
            ForEach(["Active", "Idea", "Paused", "Completed"], id: \.self) { s in
                if let list = groups[s], !list.isEmpty {
                    Section(s == "Idea" ? "Ideas" : s) {
                        ForEach(list) { g in
                            NavigationLink { GoalDetailView(id: g.id) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(g.title).font(.body)
                                    HStack(spacing: 6) {
                                        if g.importance == "High" || g.importance == "Critical" { StatusPill(text: g.importance, color: Theme.urgent) }
                                        if let d = g.deadlineUtc { Text("due \(d.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if goals.value?.isEmpty == true { Text("No goals yet.").foregroundStyle(.secondary) }
        }
        .navigationTitle("Goals")
        .toolbar { Button { adding = true } label: { Image(systemName: "plus") } }
        .sheet(isPresented: $adding) { NewGoalSheet { Task { await goals.load() } } }
        .live(goals, every: 60)
    }
}

struct NewGoalSheet: View {
    var onDone: () -> Void
    @State private var title = ""
    @State private var busy = false
    @State private var hasDeadline = false
    @State private var deadline = Date().addingTimeInterval(7 * 86400)
    @State private var importance = "High"
    @State private var commitment = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("What do you want to achieve?", text: $title, axis: .vertical).lineLimit(1...4)
                Picker("Importance", selection: $importance) { ForEach(["Low", "Normal", "High", "Critical"], id: \.self) { Text($0) } }
                Toggle("Deadline", isOn: $hasDeadline)
                if hasDeadline { DatePicker("Due", selection: $deadline, displayedComponents: .date) }
                Toggle("It's a commitment (start now)", isOn: $commitment)
            }
            .navigationTitle("New goal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        let body = NewGoal(title: title.trimmed, deadlineUtc: hasDeadline ? ISO8601DateFormatter().string(from: deadline) : nil, importance: importance, commitment: commitment)
                        busy = true
                        Task {
                            if await Toaster.shared.run("Goal added", { try await API.shared.post("/api/goals", body) }) { onDone(); dismiss() }
                            busy = false
                        }
                    }
                    .disabled(title.trimmed.isEmpty || busy)
                }
            }
        }
    }
}

private struct NewGoal: Encodable, Sendable { let title: String; let deadlineUtc: String?; let importance: String; let commitment: Bool }
private struct StatusBody: Encodable, Sendable { let status: String }

struct GoalDetailView: View {
    let id: String
    @State private var res: Resource<GoalDetail>

    init(id: String) {
        self.id = id
        _res = State(initialValue: Resource("/api/goals/\(id)"))
    }

    var body: some View {
        List {
            if let e = res.error, res.value == nil { ErrorBanner(text: e) }
            if let d = res.value {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(d.goal.title).font(.title3.weight(.semibold))
                        if d.goal.outcome != d.goal.title { Text(d.goal.outcome).foregroundStyle(.secondary) }
                        HStack {
                            StatusPill(text: d.goal.status, color: Theme.statusColor(d.goal.status))
                            StatusPill(text: d.goal.importance)
                            if let dl = d.goal.deadlineUtc { Text("due \(dl.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    if let sc = d.goal.successCondition { LabeledContent("Done when", value: sc) }
                    if let lim = d.goal.spendingLimitUsd { LabeledContent("Spent", value: String(format: "$%.2f of $%.2f", d.goal.spentUsd, lim)) }
                }
                Section("Change status") {
                    ForEach(moves(d.goal.status), id: \.0) { m in
                        Button(m.1, role: m.0 == "Abandoned" ? .destructive : nil) {
                            Task { await Toaster.shared.run("Goal \(m.1.lowercased())") { try await API.shared.patch("/api/goals/\(id)", StatusBody(status: m.0)) }; await res.load() }
                        }
                    }
                }
                if !d.assignments.isEmpty {
                    Section("Work on it") {
                        ForEach(d.assignments) { a in
                            NavigationLink { AssignmentView(id: a.id) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(a.objective).lineLimit(2)
                                    Text("\(a.environmentKey) · \(a.status)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if !d.dependencies.isEmpty {
                    Section("Waiting on") {
                        ForEach(d.dependencies) { dep in
                            Label(dep.description, systemImage: dep.resolved ? "checkmark.circle.fill" : "circle").foregroundStyle(dep.resolved ? .secondary : .primary)
                        }
                    }
                }
                if !d.artifacts.isEmpty {
                    Section("Prepared") { ForEach(d.artifacts) { a in LabeledContent(a.title, value: a.status) } }
                }
            }
        }
        .navigationTitle("Goal")
        .navigationBarTitleDisplayMode(.inline)
        .live(res, every: 30)
    }

    private func moves(_ s: String) -> [(String, String)] {
        switch s {
        case "Idea": [("Active", "Start"), ("Abandoned", "Drop")]
        case "Active": [("Paused", "Pause"), ("Completed", "Mark achieved"), ("Abandoned", "Drop")]
        case "Paused": [("Active", "Resume"), ("Abandoned", "Drop")]
        default: []
        }
    }
}

/// A piece of work handed to an agent/environment (Claude Code, an app, a person): status, updates, and what's needed.
struct AssignmentView: View {
    struct Detail: Codable, Sendable {
        struct Update: Codable, Sendable, Hashable, Identifiable { let id: String; let kind: String; let message: String; let reportedBy: String; let receivedAt: Date }
        let assignment: Assignment
        let updates: [Update]
    }
    let id: String
    @State private var res: Resource<Detail>
    @State private var copied = false

    init(id: String) {
        self.id = id
        _res = State(initialValue: Resource("/api/assignments/\(id)"))
    }

    var body: some View {
        List {
            if let e = res.error, res.value == nil { ErrorBanner(text: e) }
            if let d = res.value {
                let a = d.assignment
                Section {
                    Text(a.objective).font(.headline)
                    HStack { StatusPill(text: a.status, color: Theme.statusColor(a.status)); Text(a.environmentKey).font(.caption).foregroundStyle(.secondary) }
                    if !a.contextText.isEmpty { Text(a.contextText).font(.callout).foregroundStyle(.secondary) }
                    if let v = a.verificationSummary { LabeledContent("Checked", value: v) }
                }
                if a.status == "AwaitingHandoff", let prompt = a.handoffPrompt {
                    Section {
                        Text(prompt).font(.caption.monospaced()).lineLimit(8).textSelection(.enabled)
                        Button(copied ? "Copied" : "Copy the prompt") { UIPasteboard.general.string = prompt; copied = true }
                        Button("I sent it") { Task { await Toaster.shared.run("Marked as sent") { try await API.shared.post("/api/assignments/\(id)/handoff-sent") }; await res.load() } }
                    } header: { Text("Your move") } footer: { Text("Paste this into the agent it's meant for, then tap I sent it.") }
                }
                if !d.updates.isEmpty {
                    Section("Updates") {
                        ForEach(d.updates.reversed()) { u in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(u.message).font(.callout)
                                Text("\(u.kind) · \(u.reportedBy) · \(u.receivedAt.ago)").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !["Completed", "Cancelled", "Failed", "Reported"].contains(a.status) {
                    Section { Button("Cancel this work", role: .destructive) { Task { await Toaster.shared.run("Cancelled") { try await API.shared.post("/api/assignments/\(id)/cancel") }; await res.load() } } }
                }
            }
        }
        .navigationTitle("Handoff")
        .navigationBarTitleDisplayMode(.inline)
        .live(res, every: 10)
    }
}
