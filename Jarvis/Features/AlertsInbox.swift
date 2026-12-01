import SwiftUI

/// An alert incident from GET /api/alerts (one per group: e.g. a CI workflow on a branch). Server rules decided whether
/// it interrupted; `why` says why.
struct AlertItem: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let project: String
    let category: String
    let title: String
    let status: String          // Open | Resolved
    let severity: String
    let episode: Int
    let failureCount: Int
    let duplicateCount: Int
    let lastStep: String?
    let url: String?
    let lastEventAt: Date
    let resolvedAt: Date?
    let readAt: Date?
    let snoozedUntil: Date?
    let remindAt: Date?
    let pushCount: Int
    let decision: String
    let why: String
    let isFixture: Bool

    var resolved: Bool { status == "Resolved" }
    var unread: Bool { readAt == nil }
}

struct AlertDetail: Codable, Sendable {
    struct Event: Codable, Sendable, Identifiable, Hashable { let id: String; let outcome: String; let change: String; let decision: String; let reasons: String; let occurredAt: Date; let step: String? }
    struct Delivery: Codable, Sendable, Identifiable, Hashable { let id: String; let status: String; let timeSensitive: Bool; let providerAccepted: Int; let createdAt: Date; let openedAt: Date?; let acknowledgedAt: Date?; let error: String? }
    let incident: AlertItem
    let why: String
    let events: [Event]
    let deliveries: [Delivery]
}

/// "Today" at a glance (GET /api/daily/today): voice one tap away, the last conversation, the few things that matter.
struct DailyToday: Codable, Sendable {
    struct Item: Codable, Sendable, Identifiable, Hashable { let id: String; let kind: String; let title: String; let say: String }
    struct Last: Codable, Sendable, Hashable { let at: Date; let channel: String; let you: String; let jarvis: String? }
    let opening: String
    let pendingCount: Int
    let decisions: [Item]
    let lastConversation: Last?
}

struct SnoozeBody: Encodable, Sendable { let minutes: Int; let remind: Bool }
struct ReadBody: Encodable, Sendable { let read: Bool }
struct OpenedBody: Encodable, Sendable { let deliveryId: String? }

/// Top of the Inbox: talk (one tap), the last exchange, and today's decisions count.
struct TodayStrip: View {
    let today: DailyToday?

    var body: some View {
        Card(tint: Theme.accent) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(today.map { $0.pendingCount == 0 ? "Nothing needs you" : "\($0.pendingCount) need\($0.pendingCount == 1 ? "s" : "") you today" } ?? "Today")
                        .font(.headline)
                    if let l = today?.lastConversation {
                        Text("Last: \(l.you)").font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        if let j = l.jarvis { Text(j).font(.caption).foregroundStyle(.tertiary).lineLimit(2) }
                    }
                }
                Spacer()
                Button { AppRouter.shared.open(.voice) } label: {
                    Image(systemName: "waveform").font(.title2.weight(.semibold)).frame(width: 52, height: 52)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Talk to Jarvis")
                .accessibilityIdentifier("today.talk")
            }
        }
    }
}

/// One alert card in the Inbox. Tap → detail (current state); menu → read, snooze, snooze with reminder, why.
struct AlertCard: View {
    let item: AlertItem
    var onChange: () async -> Void = {}
    @State private var showWhy = false

    var body: some View {
        NavigationLink(value: Route.alert(item.id)) {
            Card(tint: item.resolved ? Theme.ok : item.severity == "High" || item.severity == "Critical" ? Theme.urgent : Theme.waiting) {
                HStack {
                    Label(item.resolved ? "Resolved" : "Build alert", systemImage: item.resolved ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(item.resolved ? Theme.ok : Theme.urgent)
                    if item.failureCount > 1 { StatusPill(text: "×\(item.failureCount)") }
                    if item.unread { Circle().fill(Theme.accent).frame(width: 8, height: 8).accessibilityLabel("Unread") }
                    Spacer()
                    Text(item.lastEventAt.ago).font(.caption).foregroundStyle(.tertiary)
                }
                Text(item.title).font(.headline).foregroundStyle(.primary).multilineTextAlignment(.leading)
                if let s = item.snoozedUntil, s > Date() { Text("Snoozed until \(s.clock)").font(.caption).foregroundStyle(.secondary) }
                if showWhy { Text(item.why).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(item.unread ? "Mark as read" : "Mark as unread", systemImage: item.unread ? "envelope.open" : "envelope.badge") { act { try await API.shared.post("/api/alerts/\(item.id)/read", ReadBody(read: item.unread)) } }
            Button("Snooze 1 hour", systemImage: "moon.zzz") { act { try await API.shared.post("/api/alerts/\(item.id)/snooze", SnoozeBody(minutes: 60, remind: false)) } }
            Button("Remind me in 1 hour", systemImage: "bell") { act { try await API.shared.post("/api/alerts/\(item.id)/snooze", SnoozeBody(minutes: 60, remind: true)) } }
            Button("Why did I get this?", systemImage: "questionmark.circle") { withAnimation { showWhy.toggle() } }
        }
        .accessibilityIdentifier("inbox.alert")
    }

    private func act(_ work: @escaping () async throws -> Void) {
        Task { await Toaster.shared.run(nil, work); Refresh.shared.bump(); await onChange() }
    }
}

/// The exact item, fetched fresh (after a notification tap too): status, why, what happened, delivery trail.
struct AlertDetailView: View {
    let id: String
    var deliveryId: String? = nil
    @State private var res: Resource<AlertDetail>

    init(id: String, deliveryId: String? = nil) {
        self.id = id
        self.deliveryId = deliveryId
        _res = State(initialValue: Resource<AlertDetail>("/api/alerts/\(id)"))
    }

    var body: some View {
        List {
            if let e = res.error, res.value == nil { ErrorBanner(text: e) }
            if let d = res.value {
                Section {
                    Text(d.incident.title).font(.headline)
                    LabeledContent("Status", value: d.incident.resolved ? "Resolved \(d.incident.resolvedAt?.ago ?? "")" : "Open")
                    LabeledContent("Failures", value: "\(d.incident.failureCount)\(d.incident.duplicateCount > 0 ? " (+\(d.incident.duplicateCount) duplicates absorbed)" : "")")
                    if let s = d.incident.lastStep { LabeledContent("Failing step", value: s) }
                    if let u = d.incident.url, let url = URL(string: u) { Link("Open the run on GitHub", destination: url) }
                }
                Section("Why did I get this?") { Text(d.why).font(.subheadline) }
                Section {
                    Button(d.incident.unread ? "Mark as read" : "Mark as unread") { act { try await API.shared.post("/api/alerts/\(id)/read", ReadBody(read: d.incident.unread)) } }
                    Button("Snooze 1 hour") { act { try await API.shared.post("/api/alerts/\(id)/snooze", SnoozeBody(minutes: 60, remind: false)) } }
                    Button("Remind me in 1 hour") { act { try await API.shared.post("/api/alerts/\(id)/snooze", SnoozeBody(minutes: 60, remind: true)) } }
                }
                Section("What happened") {
                    ForEach(d.events) { e in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack { Text(e.change).font(.subheadline.weight(.semibold)); Spacer(); Text(e.occurredAt.ago).font(.caption).foregroundStyle(.tertiary) }
                            Text("\(e.decision.replacingOccurrences(of: "_", with: " ")) · \(e.reasons)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if !d.deliveries.isEmpty {
                    Section("Notifications") {
                        ForEach(d.deliveries) { x in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(x.status)\(x.timeSensitive ? " · Time Sensitive" : "") · \(x.createdAt.ago)").font(.subheadline)
                                Text("accepted by \(x.providerAccepted) device(s)\(x.openedAt != nil ? " · opened" : "")\(x.acknowledgedAt != nil ? " · read" : "")\(x.error.map { " · \($0)" } ?? "")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Alert")
        .task {
            // Opened from a notification: record the open (separate from provider acceptance), then show current state.
            try? await API.shared.post("/api/alerts/\(id)/opened", OpenedBody(deliveryId: deliveryId))
            await res.load()
        }
        .refreshable { await res.load() }
    }

    private func act(_ work: @escaping () async throws -> Void) {
        Task { await Toaster.shared.run(nil, work); await res.load(); Refresh.shared.bump() }
    }
}
