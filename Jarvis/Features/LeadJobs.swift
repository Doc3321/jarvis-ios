import SwiftUI

/// A job Jarvis leads himself, over many turns, with agents working for him.
struct LeadJob: Codable, Sendable, Identifiable, Hashable {
    struct Helper: Codable, Sendable, Identifiable, Hashable {
        let id: String
        let title: String
        let status: String
        var label: String {
            switch status {
            case "WaitingApproval", "WaitingOwner": "Needs you"
            case "Running": "Working"
            case "Succeeded": "Finished"
            case "NotLive": "Not live yet"
            default: status
            }
        }
    }
    let id: String
    let title: String
    let goal: String
    let status: String
    let turns: Int
    let createdAt: Date
    var updatedAt: Date?
    var completedAt: Date?
    var wakeAt: Date?
    var report: String?
    var checked: String?
    var journal: String?
    var unread: Bool?
    let helpers: [Helper]

    var isOpen: Bool { ["Queued", "Working", "Waiting"].contains(status) }
    var needsYou: Bool { isOpen && helpers.contains { $0.status == "WaitingApproval" || $0.status == "WaitingOwner" } }
    var label: String {
        if needsYou { return "Needs you" }
        return switch status {
        case "Queued", "Working": "Jarvis is on it"
        case "Waiting": helpers.contains { $0.status == "Running" || $0.status == "Queued" } ? "Agents working" : "Waiting"
        case "Done": "Done"
        case "Unfinished": "Not finished"
        default: "Stopped"
        }
    }
    var color: Color { needsYou ? Theme.waiting : isOpen ? Theme.accent : status == "Done" ? Theme.ok : status == "Unfinished" ? Theme.urgent : Theme.muted }
    /// Newest first, without the date Jarvis keeps for himself.
    var notes: [String] {
        (journal ?? "").split(separator: "\n").reversed().map { line in
            guard line.hasPrefix("["), let end = line.firstIndex(of: "]") else { return String(line) }
            return ChatRules.plain(String(line[line.index(after: end)...])).trimmed
        }.filter { !$0.isEmpty }
    }
}

struct LeadJobCard: View {
    let job: LeadJob
    var body: some View {
        Card {
            HStack {
                StatusPill(text: job.label, color: job.color)
                if job.status == "Working" { ProgressView().controlSize(.mini) }
                Spacer()
                Text((job.completedAt ?? job.createdAt).ago).font(.caption).foregroundStyle(.tertiary)
            }
            Text(job.title).font(.headline).foregroundStyle(.primary).multilineTextAlignment(.leading)
            if let t = job.report ?? job.notes.first { Text(t).font(.subheadline).foregroundStyle(.secondary).lineLimit(3).multilineTextAlignment(.leading) }
            if !job.helpers.isEmpty { Text(job.helpers.count == 1 ? "1 agent" : "\(job.helpers.count) agents").font(.caption).foregroundStyle(.tertiary) }
        }
    }
}

struct LeadJobView: View {
    let id: String
    @State private var jobs = Resource<[LeadJob]>("/api/lead-jobs")
    @State private var text = ""
    @State private var busy = false
    @State private var stopping = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let e = jobs.error { ErrorBanner(text: e) }
                if let job = jobs.value?.first(where: { $0.id == id }) { content(job) }
                else if jobs.value == nil { ProgressView() }
                else { EmptyState(symbol: "tray", title: "Not in the list", detail: "Only the last 20 jobs are kept here.") }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.bottom, 32)
        }
        .navigationTitle("Job").navigationBarTitleDisplayMode(.inline)
        .live(jobs, every: 5)
        .safeAreaInset(edge: .bottom) { if jobs.value?.first(where: { $0.id == id })?.isOpen == true { bar } }
        .confirmationDialog("Stop this job and its agents?", isPresented: $stopping, titleVisibility: .visible) {
            Button("Stop the job", role: .destructive) { send { try await API.shared.post("/api/lead-jobs/\(id)/stop") } }
        }
    }

    @ViewBuilder private func content(_ job: LeadJob) -> some View {
        LeadJobCard(job: job)
        if let r = job.report {
            SectionHeader(title: "Report")
            Card {
                Text(r).textSelection(.enabled)
                if let c = job.checked, !c.isEmpty { Text("How he checked: \(c)").font(.footnote).foregroundStyle(Theme.muted) }
            }
        }
        if !job.helpers.isEmpty {
            SectionHeader(title: "Agents")
            Card {
                ForEach(job.helpers) { h in
                    NavigationLink { AgentThreadView(threadId: h.id) } label: {
                        HStack {
                            Text(h.title).foregroundStyle(Theme.text).multilineTextAlignment(.leading)
                            Spacer()
                            StatusPill(text: h.label, color: Theme.statusColor(h.status))
                        }
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        if !job.notes.isEmpty {
            SectionHeader(title: "What he did")
            Card { ForEach(Array(job.notes.prefix(30).enumerated()), id: \.offset) { _, n in Text(n).font(.subheadline).foregroundStyle(.secondary) } }
        }
        SectionHeader(title: "The job")
        Card { Text(job.goal).font(.subheadline).foregroundStyle(.secondary) }
        if job.isOpen { Button("Stop the job", role: .destructive) { stopping = true }.buttonStyle(.quiet).accessibilityIdentifier("job.stop") }
    }

    private var bar: some View {
        HStack(spacing: 8) {
            TextField("Tell Jarvis about this job", text: $text, axis: .vertical).lineLimit(1...4)
                .padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12)).accessibilityIdentifier("job.message")
            Button("Send") {
                let t = text.trimmed
                send { try await API.shared.post("/api/lead-jobs/\(id)/message", ["message": t]); text = "" }
            }
            .buttonStyle(.pill).disabled(text.trimmed.isEmpty || busy)
        }
        .padding(16).background(Theme.ground)
    }

    private func send(_ run: @escaping @MainActor () async throws -> Void) {
        busy = true
        Task {
            do { try await run(); await jobs.load() } catch { Toaster.shared.show(error.localizedDescription, error: true) }
            busy = false
        }
    }
}
