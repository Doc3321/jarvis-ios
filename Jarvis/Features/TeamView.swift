import SwiftUI

// The team (multi-agent orchestration): Jarvis as CEO plans the work, specialists research in parallel with sources,
// a critic reviews, and the owner gets one sourced brief. Same API as the web Team page (/api/team/*).

struct TeamRunSummary: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let title: String
    let status: String
    let origin: String
    let isFixture: Bool
    let complexity: String?
    let workers: Int
    let done: Int
    let running: Int
    let spentUsd: Double
    let budgetUsd: Double
    let reviewVerdict: String?
    let waitingReason: String?
    let traceId: String
    let createdAt: Date
    let updatedAt: Date
    let completedAt: Date?

    var isActive: Bool { ["Queued", "Planning", "Running", "Synthesizing", "Reviewing", "WaitingOwner"].contains(status) }
}

struct TeamMember: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let key: String
    let role: String
    let title: String
    let status: String
    let round: Int
    let attempt: Int
    let maxAttempts: Int
    let executor: String
    let model: String?
    let summary: String?
    let error: String?
    let revisionNote: String?
    let costUsd: Double
    let searches: Int
    let findings: Int
    let sources: Int
    let agentTaskId: String?
    let dependsOn: [String]
}

struct TeamEvent: Codable, Sendable, Identifiable, Hashable {
    let id: Int
    let at: Date
    let kind: String
    let actor: String
    let message: String
    let costUsd: Double?
}

struct TeamAsk: Codable, Sendable, Hashable {
    let id: String
    let status: String
    let title: String
    let detail: String?
    let options: [String]
    let requiredProof: String
}

struct TeamRunDetail: Codable, Sendable {
    let run: TeamRunSummary
    let goal: String
    let planSummary: String?
    let stage: String
    let revisionRound: Int
    let maxRevisionRounds: Int
    let maxParallel: Int
    let ceoModel: String
    let workerModel: String
    let criticSummary: String?
    let error: String?
    let briefMarkdown: String?
    let members: [TeamMember]
    let events: [TeamEvent]
    let ask: TeamAsk?
}

struct TeamLimitsDto: Codable, Sendable {
    var maxParallel: Int
    var maxWorkers: Int
    var maxAttempts: Int
    var maxRevisionRounds: Int
    var perRunUsd: Double
    var monthlyUsd: Double
    var maxSearchesPerWorker: Int
    var ceoModel: String
    var workerModel: String
}

struct TeamSettingsDto: Codable, Sendable {
    let limits: TeamLimitsDto
    let monthToDateUsd: Double
    let modelAvailable: Bool
}

struct TeamStarted: Codable, Sendable { let id: String; let status: String; let created: Bool }

enum TeamText {
    static func runLabel(_ s: String) -> String {
        switch s {
        case "Queued": "Starting"
        case "Planning": "CEO planning"
        case "Running": "Team working"
        case "Synthesizing": "CEO merging"
        case "Reviewing": "Critic reviewing"
        case "WaitingOwner": "Needs you"
        case "Completed": "Brief ready"
        case "Failed": "Couldn't finish"
        case "Cancelled": "Stopped"
        default: s
        }
    }

    static func runColor(_ s: String) -> Color {
        switch s {
        case "WaitingOwner": Theme.waiting
        case "Completed": Theme.ok
        case "Failed": Theme.urgent
        case "Cancelled": .secondary
        default: Theme.accent
        }
    }

    static func taskLabel(_ s: String) -> String {
        switch s {
        case "Pending": "Waiting"
        case "Running": "Working"
        case "Succeeded": "Done"
        case "Failed": "Failed"
        case "Skipped": "Skipped"
        case "Cancelled": "Stopped"
        default: s
        }
    }

    static func taskColor(_ s: String) -> Color {
        switch s {
        case "Running": Theme.accent
        case "Succeeded": Theme.ok
        case "Failed": Theme.urgent
        default: .secondary
        }
    }

    static func roleSymbol(_ role: String) -> String {
        switch role {
        case "researcher": "magnifyingglass"
        case "analyst": "chart.bar.xaxis"
        case "writer": "pencil.line"
        case "engineer": "wrench.and.screwdriver"
        case "ops": "globe"
        default: "person"
        }
    }

    static func verdict(_ v: String?) -> String? {
        switch v {
        case "approved": "Approved by the critic"
        case "caveats": "Delivered with the critic's caveats"
        case "partial": "Partial (finished early)"
        case "unreviewed": "Not reviewed"
        default: v
        }
    }

    static func answerLabel(_ o: String) -> String {
        switch o {
        case "continue": "Continue (raise budget)"
        case "finish": "Finish with what we have"
        case "cancel": "Cancel"
        default: o.capitalized
        }
    }

    static func usd(_ v: Double) -> String { String(format: v < 1 ? "$%.3f" : "$%.2f", v) }

    static func elapsed(_ from: Date, _ to: Date?) -> String {
        let s = max(0, Int((to ?? Date()).timeIntervalSince(from)))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \((s % 3600) / 60)m"
    }

}

/// Team home: put the team on an outcome (or run the demo), see what's running and the finished briefs.
struct TeamListView: View {
    @State private var runs = Resource<[TeamRunSummary]>("/api/team/runs")
    @State private var settings = Resource<TeamSettingsDto>("/api/team/settings")
    @State private var goal = ""
    @State private var busy = false
    @State private var opened: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let e = runs.error, runs.value == nil { ErrorBanner(text: e) }
                Card {
                    Text("Jarvis plans the work as CEO, specialists research in parallel with sources, a critic checks it, you get one brief.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    TextField("What should the team find out?", text: $goal, axis: .vertical)
                        .lineLimit(2...5)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("team.goal")
                    HStack(spacing: 10) {
                        Button { start(demo: false) } label: { Label("Put the team on it", systemImage: "person.3.fill").frame(maxWidth: .infinity) }
                            .buttonStyle(.glassProminent)
                            .disabled(busy || goal.trimmingCharacters(in: .whitespacesAndNewlines).count < 8 || settings.value?.modelAvailable == false)
                            .accessibilityIdentifier("team.start")
                        Button { start(demo: true) } label: { Label("Demo", systemImage: "sparkles") }
                            .buttonStyle(.glass)
                            .disabled(busy)
                            .accessibilityIdentifier("team.demo")
                    }
                    .controlSize(.large)
                    if let s = settings.value {
                        Text(settingsLine(s)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                let all = runs.value ?? []
                let active = all.filter(\.isActive)
                let past = all.filter { !$0.isActive }
                if !active.isEmpty {
                    SectionHeader(title: "Working now", count: active.count)
                    ForEach(active) { r in NavigationLink { TeamRunView(id: r.id) } label: { TeamRunRow(run: r) }.buttonStyle(.plain).accessibilityIdentifier("team.run") }
                }
                if !past.isEmpty {
                    SectionHeader(title: "Briefs", count: past.count)
                    ForEach(past) { r in NavigationLink { TeamRunView(id: r.id) } label: { TeamRunRow(run: r) }.buttonStyle(.plain).accessibilityIdentifier("team.run") }
                }
                if runs.value?.isEmpty == true {
                    EmptyState(symbol: "person.3", title: "No team runs yet", detail: "Try the demo, or say \"Jarvis, have the team research …\".")
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 30)
        }
        .navigationTitle("Team")
        .live(every: 4) {
            async let a: Void = runs.load(); async let b: Void = settings.load()
            _ = await (a, b)
        }
        .navigationDestination(item: $opened) { TeamRunView(id: $0) }
    }

    private func settingsLine(_ s: TeamSettingsDto) -> String {
        if !s.modelAvailable { return "Real runs need an Anthropic API key (Settings → Keys & tokens). The demo uses fixture data and costs nothing." }
        let perRun: String = TeamText.usd(s.limits.perRunUsd)
        let month: String = TeamText.usd(s.monthToDateUsd) + " of " + TeamText.usd(s.limits.monthlyUsd)
        return "Budget " + perRun + " per run · " + month + " this month · up to " + String(s.limits.maxParallel) + " at once"
    }

    private func start(demo: Bool) {
        busy = true
        Task {
            await Toaster.shared.run(demo ? "Demo started" : "The team is on it") {
                let r: TeamStarted = demo
                    ? try await API.shared.post("/api/team/demo", as: TeamStarted.self)
                    : try await API.shared.post("/api/team/runs", ["goal": goal], as: TeamStarted.self)
                goal = ""
                opened = r.id
            }
            busy = false
        }
    }
}

struct TeamRunRow: View {
    let run: TeamRunSummary
    var body: some View {
        Card(tint: TeamText.runColor(run.status)) {
            HStack {
                StatusPill(text: TeamText.runLabel(run.status), color: TeamText.runColor(run.status))
                if run.isFixture { StatusPill(text: "Demo", color: .purple) }
                if run.isActive && run.status != "WaitingOwner" { ProgressView().controlSize(.mini) }
                Spacer()
                Text(run.createdAt.ago).font(.caption).foregroundStyle(.tertiary)
            }
            Text(run.title).font(.headline).foregroundStyle(.primary).multilineTextAlignment(.leading)
            Text(meta).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var meta: String {
        var parts: [String] = []
        if run.workers > 0 { parts.append("\(run.done)/\(run.workers) workstreams") }
        parts.append(TeamText.usd(run.spentUsd))
        parts.append(TeamText.elapsed(run.createdAt, run.completedAt))
        if let v = TeamText.verdict(run.reviewVerdict) ?? run.waitingReason { parts.append(v) }
        return parts.joined(separator: " · ")
    }
}

/// Live run view: org chart (CEO → workers → critic), progress and cost, what needs you, the brief, the timeline.
struct TeamRunView: View {
    let id: String
    @State private var detail: Resource<TeamRunDetail>
    @State private var busy = false

    init(id: String) {
        self.id = id
        _detail = State(initialValue: Resource<TeamRunDetail>("/api/team/runs/\(id)"))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let e = detail.error, detail.value == nil { ErrorBanner(text: e) }
                if let d = detail.value {
                    header(d)
                    progress(d)
                    if let ask = d.ask { askCard(ask) }
                    orgChart(d)
                    if let e = d.error { ErrorBanner(text: e) }
                    if let md = d.briefMarkdown {
                        SectionHeader(title: "Brief")
                        Card { BriefText(markdown: md) }
                    }
                    SectionHeader(title: "Timeline", count: d.events.count)
                    Card {
                        ForEach(d.events.reversed()) { e in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(e.at.formatted(date: .omitted, time: .standard)) · \(e.actor.uppercased())\(e.costUsd.map { " · \(TeamText.usd($0))" } ?? "")")
                                    .font(.caption2).foregroundStyle(.secondary)
                                Text(e.message).font(.footnote)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    Text("Trace \(d.run.traceId) · \(d.run.origin)").font(.caption2).foregroundStyle(.tertiary)
                } else if detail.error == nil {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 30)
        }
        .navigationTitle("Team run")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let d = detail.value, d.run.isActive {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) { act("Stopped") { try await API.shared.post("/api/team/runs/\(id)/cancel") } } label: { Label("Stop", systemImage: "stop.fill") }
                        .disabled(busy)
                        .accessibilityIdentifier("team.stop")
                }
            }
        }
        .live(detail, every: 2)
    }

    private func header(_ d: TeamRunDetail) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                StatusPill(text: TeamText.runLabel(d.run.status), color: TeamText.runColor(d.run.status))
                if d.run.isFixture { StatusPill(text: "Demo data", color: .purple) }
                Spacer()
            }
            Text(d.run.title).font(.title2.weight(.bold))
        }
    }

    private func latest(_ members: [TeamMember]) -> [TeamMember] {
        var byKey: [String: TeamMember] = [:]
        var order: [String] = []
        for m in members {
            if byKey[m.key] == nil { order.append(m.key) }
            if let cur = byKey[m.key], cur.round > m.round { continue }
            byKey[m.key] = m
        }
        return order.compactMap { byKey[$0] }
    }

    private func progress(_ d: TeamRunDetail) -> some View {
        let l = latest(d.members)
        let done = l.filter { $0.status == "Succeeded" }.count
        let fraction: Double = progressFraction(d, done: done, total: l.count)
        let spent: String = TeamText.usd(d.run.spentUsd) + (d.run.isFixture ? "*" : "")
        let budget: String = "of " + TeamText.usd(d.run.budgetUsd)
        let total: String = l.isEmpty ? "–" : String(l.count)
        let work: String = String(done) + "/" + total
        let running: String = String(d.run.running) + " working"
        let time: String = TeamText.elapsed(d.run.createdAt, d.run.completedAt)
        let timeSub: String = d.revisionRound > 0 ? "revision \(d.revisionRound)/\(d.maxRevisionRounds)" : "up to \(d.maxParallel) at once"
        return Card {
            ProgressView(value: min(1, fraction)).tint(Theme.accent)
            HStack {
                stat("Spent", spent, budget)
                stat("Workstreams", work, running)
                stat("Time", time, timeSub)
            }
            if d.run.isFixture { Text("* Demo: simulated cost, fixture sources (not real research).").font(.caption2).foregroundStyle(.secondary) }
        }
    }

    private func progressFraction(_ d: TeamRunDetail, done: Int, total: Int) -> Double {
        if d.run.status == "Completed" { return 1 }
        if total == 0 { return 0.05 }
        let work: Double = Double(done) / Double(total) * 0.8
        return d.stage == "critic" ? work + 0.1 : work
    }

    private func ceoLine(_ d: TeamRunDetail) -> String {
        if d.run.status == "Queued" || d.run.status == "Planning" { return "Planning the work…" }
        if d.run.status == "Synthesizing" { return "Merging the findings…" }
        return d.planSummary ?? "Plan ready"
    }

    private func criticLine(_ d: TeamRunDetail) -> String {
        if d.run.status == "Reviewing" { return "Reviewing the brief…" }
        if let v = TeamText.verdict(d.run.reviewVerdict) { return v }
        return d.criticSummary ?? "Reviews before anything reaches you"
    }

    private func answerToast(_ o: String) -> String {
        switch o {
        case "continue": return "Continuing"
        case "finish": return "Finishing with what we have"
        default: return "Cancelled"
        }
    }

    private func answerTint(_ o: String) -> Color {
        switch o {
        case "continue": return Theme.accent
        case "cancel": return Theme.urgent
        default: return Color.gray
        }
    }

    private func stat(_ label: String, _ value: String, _ sub: String) -> some View {
        VStack(spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit())
            Text(sub).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func askCard(_ ask: TeamAsk) -> some View {
        Card(tint: Theme.waiting) {
            Label(ask.title, systemImage: "hand.raised.fill").font(.headline).foregroundStyle(Theme.waiting)
            if let detail = ask.detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            ForEach(ask.options, id: \.self) { o in
                Button(role: o == "cancel" ? ButtonRole.destructive : nil) {
                    act(answerToast(o)) {
                        try await API.shared.post("/api/team/runs/\(id)/answer", ["answer": o])
                    }
                } label: { Text(TeamText.answerLabel(o)).frame(maxWidth: .infinity) }
                .buttonStyle(.glassProminent)
                .tint(answerTint(o))
                .controlSize(.large)
                .accessibilityIdentifier("team.answer.\(o)")
            }
        }
        .disabled(busy)
    }

    private func orgChart(_ d: TeamRunDetail) -> some View {
        VStack(spacing: 6) {
            SectionHeader(title: "Org chart")
            OrgNode(symbol: "crown.fill", title: "Jarvis · CEO", model: d.ceoModel, live: d.stage == "ceo",
                    line: ceoLine(d))
            Rectangle().fill(.quaternary).frame(width: 1, height: 14)
            let l = latest(d.members)
            if l.isEmpty {
                Text("Workers appear once the plan is ready.").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(l) { m in WorkerNode(m: m, earlier: d.members.filter { $0.key == m.key && $0.id != m.id }) }
            Rectangle().fill(.quaternary).frame(width: 1, height: 14)
            OrgNode(symbol: "checkmark.seal.fill", title: "Critic", model: d.ceoModel, live: d.stage == "critic",
                    line: criticLine(d))
        }
    }

    private func act(_ success: String, _ work: @escaping () async throws -> Void) {
        busy = true
        Task {
            await Toaster.shared.run(success, work)
            await detail.load()
            busy = false
        }
    }
}

struct OrgNode: View {
    let symbol: String
    let title: String
    let model: String
    let live: Bool
    let line: String
    var body: some View {
        Card(tint: live ? Theme.accent : nil) {
            HStack {
                Label(title, systemImage: symbol).font(.headline).foregroundStyle(live ? Theme.accent : .primary)
                Spacer()
                if live { ProgressView().controlSize(.mini) }
                Text(model).font(.caption2).foregroundStyle(.secondary)
            }
            Text(line).font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
        }
    }
}

struct WorkerNode: View {
    let m: TeamMember
    let earlier: [TeamMember]
    @State private var open = false

    private var meta: String {
        var parts: [String] = [m.key, m.role, TeamText.taskLabel(m.status)]
        if m.attempt > 1 { parts.append("attempt \(m.attempt)/\(m.maxAttempts)") }
        if m.round > 0 { parts.append("revision \(m.round)") }
        if m.status == "Succeeded" { parts.append("\(m.findings) findings, \(m.sources) sources") }
        parts.append(TeamText.usd(m.costUsd))
        return parts.joined(separator: " · ")
    }
    var body: some View {
        Card(tint: TeamText.taskColor(m.status)) {
            Button { withAnimation(.snappy) { open.toggle() } } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: TeamText.roleSymbol(m.role)).foregroundStyle(TeamText.taskColor(m.status))
                        Text(m.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer()
                        if m.status == "Running" { ProgressView().controlSize(.mini) }
                    }
                    Text(meta)
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
            }
            .buttonStyle(.plain)
            if let note = m.revisionNote { Text("Critic: \(note)").font(.caption).foregroundStyle(Theme.waiting) }
            if let e = m.error, m.status != "Succeeded" { Text(e).font(.caption).foregroundStyle(Theme.urgent) }
            if let a = m.agentTaskId { NavigationLink { AgentThreadView(threadId: a) } label: { Label("Open the agent task", systemImage: "globe").font(.caption.weight(.semibold)) } }
            if open, let s = m.summary { Text(s).font(.footnote).foregroundStyle(.secondary) }
            if open, !earlier.isEmpty { Text("Earlier: " + earlier.map { "round \($0.round) \(TeamText.taskLabel($0.status).lowercased())" }.joined(separator: ", ")).font(.caption2).foregroundStyle(.tertiary) }
        }
    }
}

/// The brief's markdown subset (headings, bullets, numbered sources, links, emphasis) as native text; links open in Safari.
struct BriefText: View {
    let markdown: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(markdown.components(separatedBy: "\n").enumerated()), id: \.offset) { _, raw in
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("## ") {
                    Text(inline(String(line.dropFirst(3)))).font(.headline).padding(.top, 6)
                } else if line.hasPrefix("# ") {
                    Text(inline(String(line.dropFirst(2)))).font(.title3.weight(.bold))
                } else if line.hasPrefix("- ") {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•").foregroundStyle(.secondary)
                        Text(inline(String(line.dropFirst(2)))).font(.subheadline)
                    }
                } else if !line.isEmpty {
                    Text(inline(line)).font(line.first?.isNumber == true ? Font.footnote : Font.subheadline)
                }
            }
        }
        .textSelection(.enabled)
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

extension TeamRunSummary {
    /// Activity shows running team runs and briefs finished in the last 6 hours.
    var showInActivity: Bool {
        if isActive { return true }
        guard let done = completedAt else { return false }
        return Date().timeIntervalSince(done) < 6 * 3600
    }
}
