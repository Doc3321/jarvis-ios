import SwiftUI

// Native screens for the daily-Jarvis features (iOS parity): alert settings, costs & savings, project brief.

struct AlertPrefsInfo: Codable, Sendable {
    struct Project: Codable, Sendable, Hashable { var project: String; var mode: String }
    struct Prefs: Codable, Sendable { var projects: [Project]; var digestFrequency: String; var timeSensitiveCategories: [String]; var watchedRepos: [String] }
    let prefs: Prefs
    let quietStart: String
    let quietEnd: String
    let timeZone: String?
    let modes: [String]
    let frequencies: [String]
}

struct AlertPrefsBody: Encodable, Sendable {
    let projects: [AlertPrefsInfo.Project]
    let digestFrequency: String
    let timeSensitiveCategories: [String]
    let watchedRepos: [String]
}

/// Settings → Alerts: watched GitHub repos, per-project mode, digest, Time Sensitive opt-in. Quiet hours live in Settings.
struct AlertSettingsView: View {
    @State private var res = Resource<AlertPrefsInfo>("/api/alerts/prefs")
    @State private var draft: AlertPrefsInfo.Prefs?
    @State private var newRepo = ""
    @State private var newProject = ""

    var body: some View {
        List {
            if let e = res.error, res.value == nil { ErrorBanner(text: e) }
            if let info = res.value, let p = draft ?? res.value?.prefs {
                Section {
                    ForEach(p.watchedRepos, id: \.self) { r in Text(r).font(.body.monospaced()) }
                        .onDelete { idx in var d = p; d.watchedRepos.remove(atOffsets: idx); draft = d }
                    HStack {
                        TextField("owner/repo=Project name", text: $newRepo).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("Add") { var d = p; d.watchedRepos.append(newRepo.trimmed); draft = d; newRepo = "" }.disabled(!newRepo.contains("/"))
                    }
                } header: { Text("Watched GitHub repos") } footer: { Text("Read-only. Failed workflow runs become one incident per workflow and branch; a green re-run resolves it. Format: owner/repo=Project name") }

                Section {
                    ForEach(Array(p.projects.enumerated()), id: \.offset) { i, pr in
                        Picker(pr.project, selection: Binding(get: { pr.mode }, set: { var d = p; d.projects[i].mode = $0; draft = d })) {
                            ForEach(info.modes, id: \.self) { Text(modeLabel($0)).tag($0) }
                        }
                    }
                    .onDelete { idx in var d = p; d.projects.remove(atOffsets: idx); draft = d }
                    HStack {
                        TextField("Project name", text: $newProject)
                        Button("Add") { var d = p; d.projects.append(.init(project: newProject.trimmed, mode: "normal")); draft = d; newProject = "" }.disabled(newProject.trimmed.isEmpty)
                    }
                } header: { Text("Per project") }

                Section {
                    Picker("Digest", selection: Binding(get: { p.digestFrequency }, set: { var d = p; d.digestFrequency = $0; draft = d })) {
                        ForEach(info.frequencies, id: \.self) { Text($0 == "twice" ? "Twice a day" : $0 == "off" ? "Off" : "Daily").tag($0) }
                    }
                    Toggle("Time Sensitive for release failures", isOn: Binding(get: { p.timeSensitiveCategories.contains("ci_release") }, set: { on in
                        var d = p; d.timeSensitiveCategories = on ? ["ci_release"] : []; draft = d }))
                    LabeledContent("Quiet hours", value: "\(info.quietStart.prefix(5))–\(info.quietEnd.prefix(5)) (\(info.timeZone ?? "Asia/Jerusalem"))")
                } footer: { Text("Time Sensitive is used only for critical events in categories you allow. Empty digests are never sent.") }

                Section {
                    Button("Save") { save(p) }.disabled(draft == nil)
                }
            }
        }
        .navigationTitle("Alerts")
        .task { await res.load() }
        .refreshable { await res.load() }
    }

    private func modeLabel(_ m: String) -> String {
        switch m { case "push_all": "Push everything"; case "digest_only": "Digest only"; case "muted": "Muted"; default: "Normal" }
    }

    private func save(_ p: AlertPrefsInfo.Prefs) {
        let body = AlertPrefsBody(projects: p.projects, digestFrequency: p.digestFrequency, timeSensitiveCategories: p.timeSensitiveCategories, watchedRepos: p.watchedRepos)
        Task {
            if await Toaster.shared.run("Saved", { try await API.shared.put("/api/alerts/prefs", body) }) { await res.load(); draft = nil }
        }
    }
}

struct CostSummary: Codable, Sendable {
    struct Workflow: Codable, Sendable, Hashable, Identifiable {
        let workflow: String; let project: String?; let provider: String; let completedRuns: Int; let failedRuns: Int
        let totalUsd: Decimal; let perCompletedRunUsd: Decimal; let cacheHitRate: Double?; let retries: Int; let fallbacks: Int; let reportedShare: Decimal
        var id: String { "\(workflow)|\(project ?? "")|\(provider)" }
    }
    struct Budget: Codable, Sendable { let monthlyUsd: Decimal; let perRunUsd: Decimal }
    let pricingDate: String
    let totalUsd: Decimal
    let reportedUsd: Decimal
    let workflows: [Workflow]
    let budget: Budget
    let monthToDateUsd: Decimal
}

struct SavingsResult: Codable, Sendable {
    struct Finding: Codable, Sendable, Hashable { let kind: String; let resource: String; let recommendation: String; let evidenceRunIds: [Int64]; let minutesAvoidable: Double; let usdAvoidable: Decimal?; let moneyNote: String; let dependsOn: String }
    struct Report: Codable, Sendable { let repo: String; let runs: Int; let minutesBefore: Double; let minutesAfter: Double; let minutesAvoidable: Double; let usdAvoidable: Decimal?; let moneyNote: String; let findings: [Finding] }
    let report: Report
    let summary: String
}

/// Settings → Costs & savings: cost per completed workflow (reported vs estimated), budgets, and the CI savings detector.
struct CostsView: View {
    @State private var res = Resource<CostSummary>("/api/costs/workflows?days=30")
    @State private var repo = ""
    @State private var prefs = Resource<AlertPrefsInfo>("/api/alerts/prefs")
    @State private var savings: SavingsResult?
    @State private var busy = false

    var body: some View {
        List {
            if let e = res.error, res.value == nil { ErrorBanner(text: e) }
            if let c = res.value {
                Section {
                    LabeledContent("This month", value: "\(usd(c.monthToDateUsd)) of \(usd(c.budget.monthlyUsd))")
                    LabeledContent("Per-run limit", value: usd(c.budget.perRunUsd))
                    LabeledContent("Last 30 days", value: "\(usd(c.totalUsd)) (\(usd(c.reportedUsd)) reported)")
                } header: { Text("AI budget") } footer: { Text("Estimates use list prices dated \(c.pricingDate). The inbox and rule-based alerts keep working when the budget runs out.") }
                Section("Cost per completed workflow") {
                    if c.workflows.isEmpty { Text("Nothing recorded yet.").foregroundStyle(.secondary) }
                    ForEach(c.workflows) { w in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack { Text(w.workflow).font(.headline); Spacer(); Text(usd(w.perCompletedRunUsd)).monospacedDigit() }
                            Text("\(w.provider)\(w.project.map { " · \($0)" } ?? "") · \(w.completedRuns) done, \(w.failedRuns) failed\(w.cacheHitRate.map { String(format: " · cache %.0f%%", $0 * 100) } ?? "")\(w.fallbacks > 0 ? " · \(w.fallbacks) fallbacks" : "")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section {
                HStack {
                    TextField("owner/repo", text: $repo).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(busy ? "Checking…" : "Check") { check() }.disabled(busy || !repo.contains("/"))
                }
                if let s = savings {
                    Text(s.summary).font(.subheadline)
                    LabeledContent("Runner minutes, before → after", value: String(format: "%.0f → %.0f", s.report.minutesBefore, s.report.minutesAfter))
                    ForEach(s.report.findings, id: \.self) { f in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(f.resource).font(.subheadline.weight(.semibold))
                            Text(f.recommendation).font(.caption)
                            Text(String(format: "%.0f min avoidable · ", f.minutesAvoidable) + (f.usdAvoidable.map { usd($0) } ?? "amount unknown") + " · \(f.evidenceRunIds.count) runs").font(.caption2).foregroundStyle(.secondary)
                            Text("Depends on: \(f.dependsOn)").font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                }
            } header: { Text("Savings: repeated CI runs") } footer: { Text("Read-only: Jarvis changes nothing on GitHub. Money is shown only with real billing data.") }
        }
        .navigationTitle("Costs & savings")
        .task {
            await res.load(); await prefs.load()
            if repo.isEmpty, let first = prefs.value?.prefs.watchedRepos.first { repo = String(first.split(separator: "=").first ?? "") }
        }
        .refreshable { await res.load() }
    }

    private func usd(_ d: Decimal) -> String { "$" + NSDecimalNumber(decimal: d).doubleValue.formatted(.number.precision(.fractionLength(d < 1 ? 4 : 2))) }

    private func check() {
        busy = true
        Task {
            defer { busy = false }
            do { savings = try await API.shared.get("/api/savings/ci?repo=\(repo.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? repo)&days=14", as: SavingsResult.self) }
            catch { Toaster.shared.show("Couldn't check: \(error.localizedDescription)", error: true) }
        }
    }
}

struct BriefResult: Codable, Sendable {
    struct Section: Codable, Sendable, Hashable { let title: String; let lines: [String] }
    let project: String
    let kind: String
    let spoken: String
    let sections: [Section]
}

struct BriefBody: Encodable, Sendable { let project: String }

/// The daily project brief (built from records, no model call): funnel, pilot experiments or story angles, depending on the project.
struct ProjectBriefView: View {
    @State private var project = ""
    @State private var list = Resource<[String]>("/api/daily/projects")
    @State private var brief: BriefResult?
    @State private var busy = false
    @State private var player = VoiceSession()

    var body: some View {
        List {
            Section {
                Picker("Project", selection: $project) { ForEach(list.value ?? [], id: \.self) { Text($0).tag($0) } }
                TextField("…or type a project", text: $project)
                Button(busy ? "Building…" : "Build today's brief") { build() }.disabled(busy || project.trimmed.isEmpty)
            }
            if let b = brief {
                Section {
                    Text(b.spoken).font(.subheadline)
                    Button { player.speak(b.spoken) } label: { Label("Hear it", systemImage: "speaker.wave.2") }
                }
                ForEach(b.sections, id: \.self) { s in
                    Section(s.title) { ForEach(s.lines, id: \.self) { Text($0).font(.subheadline) } }
                }
            }
        }
        .navigationTitle("Project brief")
        .task { await list.load(); if project.isEmpty, let f = list.value?.first { project = f } }
        .onDisappear { player.cancel() }
    }

    private func build() {
        busy = true
        Task {
            defer { busy = false }
            do { brief = try await API.shared.post("/api/daily/brief", BriefBody(project: project), as: BriefResult.self) }
            catch { Toaster.shared.show("Couldn't build it: \(error.localizedDescription)", error: true) }
        }
    }
}
