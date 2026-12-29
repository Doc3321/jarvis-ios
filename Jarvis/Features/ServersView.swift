import SwiftUI

// Servers: Jarvis's own computer first (watch it, take it over), then the server he runs on, from GET /api/ops.

struct OpsIncident: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let title: String
    let detail: String
    let cause: String
    let nextStep: String
    let status: String
    let severity: String
    let container: String?
    let restartActionId: String?
    let openedAt: Date
    let resolvedAt: Date?
}

struct OpsContainer: Codable, Sendable, Hashable, Identifiable {
    let name: String
    let project: String?
    let state: String
    let health: String?
    let restartCount: Int?
    let restartPolicy: String?
    var id: String { name }
    var bad: Bool { state != "running" || health == "unhealthy" }
    var stateText: String {
        var s = state == "running" ? (health == "unhealthy" ? "Unhealthy" : "Running") : state.capitalized
        if let r = restartCount, r > 0 { s += " · \(r) restarts" }
        return s
    }
}

struct OpsState: Codable, Sendable {
    struct Memory: Codable, Sendable { let totalBytes: Double?; let availableBytes: Double? }
    struct Disk: Codable, Sendable, Hashable { let mount: String; let totalBytes: Double; let freeBytes: Double; let usedPct: Double }
    struct Host: Codable, Sendable { let load: [Double]?; let memory: Memory?; let disks: [Disk]? }
    struct Backup: Codable, Sendable, Hashable { let slug: String; let at: String; let ok: Bool; let detail: String? }
    struct Backups: Codable, Sendable { let readable: Bool; let latest: [Backup] }
    struct Site: Codable, Sendable, Hashable { let host: String; let status: Int?; let error: String?; let certNotAfter: String?; let up: Bool }
    struct Summary: Codable, Sendable { let host: Host?; let containers: [OpsContainer]?; let backups: Backups?; let sites: [Site]? }
    let configured: Bool
    let checkedAt: Date?
    let error: String?
    let summary: Summary?
    let incidents: [OpsIncident]
    let autoRestart: Bool

    struct App: Identifiable, Hashable { let name: String; let containers: [OpsContainer]; var id: String { name }; var bad: Bool { containers.contains(where: \.bad) } }
    /// One-off containers (restart policy "no") are finished jobs, not apps.
    var apps: [App] {
        let live = (summary?.containers ?? []).filter { $0.restartPolicy != "no" }
        return Dictionary(grouping: live) { $0.project ?? "Other" }.map { App(name: $0.key, containers: $0.value.sorted { $0.name < $1.name }) }
            .sorted { $0.bad != $1.bad ? $0.bad : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

struct ComputerStatus: Codable, Sendable {
    struct Control: Codable, Sendable { let state: String }
    struct Desktop: Codable, Sendable { let state: String? }
    let configured: Bool
    let enabled: Bool
    let switchedOff: Bool
    let control: Control
    let desktop: Desktop?

    var line: String {
        if !configured { return "Not set up on the server." }
        if switchedOff || !enabled { return "Switched off." }
        guard desktop != nil else { return "Not answering." }
        switch control.state {
        case "Owner": return "You have the controls."
        case "Jarvis": return "Jarvis is working on it."
        default: return "Free. Take it over any time."
        }
    }
    var usable: Bool { configured && enabled && !switchedOff }
}

struct ServersView: View {
    @State private var ops = Resource<OpsState>("/api/ops")
    @State private var fleet = Resource<FleetState>("/api/fleet")
    @State private var computer = Resource<ComputerStatus>("/api/computer")
    @State private var tasks = Resource<[ComputerTask]>("/api/computer/tasks?take=8")
    @Binding var showControl: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    computerCard
                    ForEach((tasks.value ?? []).filter(\.isOpen)) { t in ComputerTaskCard(t: t, actions: true) }
                    if let f = fleet.value, f.configured { FleetSection(fleet: f) }
                    if let e = ops.error, ops.value == nil { ErrorBanner(text: e) }
                    if let o = ops.value { server(o) } else if ops.error == nil { ProgressView().frame(maxWidth: .infinity).padding(40) }
                }
                .padding(.horizontal, 16).padding(.bottom, 32)
            }
            .navigationTitle("Servers")
            .toolbar { ControlButton(show: $showControl) }
            .navigationDestination(for: Route.self) { $0.view }
            .live(every: 10) {
                async let a: Void = ops.load(); async let b: Void = computer.load(); async let c: Void = tasks.load(); async let d: Void = fleet.load()
                _ = await (a, b, c, d)
            }
        }
    }

    /// Without a computer on the server there is only the agents' browser: that is the card then, not a dead button.
    private var computerCard: some View {
        let onlyBrowser = computer.value?.configured == false
        return Card {
            VStack(alignment: .leading, spacing: 4) {
                Text(onlyBrowser ? "Jarvis's browser." : "Jarvis's computer.").foregroundStyle(Theme.text)
                Text(onlyBrowser ? "Watch his agents work, or take over." : computer.value?.line ?? computer.error ?? "Checking").foregroundStyle(Theme.subtle)
            }
            .font(.title2.weight(.semibold))
            if onlyBrowser {
                NavigationLink(value: Route.browser) { Text("Open the browser").frame(maxWidth: .infinity) }
                    .buttonStyle(.pill).controlSize(.large)
            } else {
                NavigationLink(value: Route.computer) { Text("Open the screen").frame(maxWidth: .infinity) }
                    .buttonStyle(.pill).controlSize(.large)
                    .disabled(computer.value?.usable == false)
                    .accessibilityIdentifier("servers.computer")
                NavigationLink(value: Route.browser) { Text("Agent browser").frame(maxWidth: .infinity) }
                    .buttonStyle(.quiet).controlSize(.large)
            }
        }
    }

    @ViewBuilder private func server(_ o: OpsState) -> some View {
        // With all servers connected, their cards carry the health and apps; this part keeps what only Jarvis's own monitor knows.
        let all = fleet.value?.configured == true
        SectionHeader(title: all ? "Where Jarvis runs" : "This server")
        if !o.configured {
            Card { Text("The server monitor isn't switched on, so there is nothing to show yet.").foregroundStyle(Theme.muted) }
        } else {
            if !all { hostCard(o) }
            if !o.incidents.isEmpty {
                SectionHeader(title: "Needs a look", count: o.incidents.count)
                ForEach(o.incidents) { i in IncidentCard(i: i) { await ops.load() } }
            }
            if !all && !o.apps.isEmpty {
                SectionHeader(title: "Apps", count: o.apps.count)
                appsCard(o.apps)
            }
            if let sites = o.summary?.sites, !sites.isEmpty {
                SectionHeader(title: "Sites", count: sites.count)
                Card { ForEach(sites, id: \.host) { s in SiteRow(s: s) } }
            }
            if let b = o.summary?.backups {
                SectionHeader(title: "Backups")
                Card {
                    if !b.readable { Text("The backup log can't be read.").foregroundStyle(Theme.urgent) }
                    ForEach(b.latest, id: \.slug) { x in BackupRow(b: x) }
                }
            }
            restartCard(o)
        }
    }

    private func hostCard(_ o: OpsState) -> some View {
        let down = o.apps.filter(\.bad).count
        let wrong = o.error != nil || down > 0
        return Card {
            HStack(alignment: .firstTextBaseline) {
                Text(Config.baseURL.host ?? "Server").font(.headline).lineLimit(1)
                Spacer()
                StatusPill(text: o.error != nil ? "Not answering" : down > 0 ? "\(down) down" : "All running", color: wrong ? Theme.urgent : Theme.ok)
            }
            if let m = o.summary?.host?.memory, let total = m.totalBytes, let free = m.availableBytes, total > 0 {
                Meter(name: "Memory", used: 1 - free / total, detail: "\(Self.gb(free)) free of \(Self.gb(total))")
            }
            ForEach(o.summary?.host?.disks ?? [], id: \.mount) { d in
                Meter(name: d.mount == "/" ? "Disk" : "Disk \(d.mount)", used: d.usedPct / 100, detail: "\(Self.gb(d.freeBytes)) free of \(Self.gb(d.totalBytes))")
            }
            if let l = o.summary?.host?.load, !l.isEmpty {
                HStack { Text("Load"); Spacer(); Text(l.map { String(format: "%.1f", $0) }.joined(separator: "  ")).foregroundStyle(Theme.subtle).monospacedDigit() }.font(.subheadline)
            }
            Text(o.error ?? "Checked \(o.checkedAt?.ago ?? "never").").font(.footnote).foregroundStyle(o.error == nil ? Theme.subtle : Theme.urgent)
        }
    }

    private func appsCard(_ apps: [OpsState.App]) -> some View {
        Card {
            ForEach(apps) { a in
                NavigationLink { ServerAppView(app: a) } label: {
                    HStack(spacing: 12) {
                        Circle().fill(a.bad ? Theme.urgent : Theme.ok).frame(width: 8, height: 8)
                        Text(a.name).foregroundStyle(Theme.text)
                        Spacer()
                        Text("\(a.containers.filter { !$0.bad }.count) of \(a.containers.count)").font(.subheadline).foregroundStyle(Theme.subtle).monospacedDigit()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.subtle)
                    }
                    .frame(minHeight: 32).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("servers.app")
            }
        }
    }

    private func restartCard(_ o: OpsState) -> some View {
        Card {
            Toggle(isOn: Binding(get: { o.autoRestart }, set: { on in
                Task { await Toaster.shared.run(on ? "Automatic restarts are on" : "Automatic restarts are off") { try await API.shared.put("/api/ops/auto-restart", ["enabled": on]) }; await ops.load() }
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Restart crashed apps")
                    Text("After two failed checks. Never databases.").font(.footnote).foregroundStyle(Theme.subtle)
                }
            }
            .tint(Theme.ok)
        }
    }

    static func gb(_ b: Double) -> String { String(format: "%.0f GB", b / 1e9) }
}

private struct SiteRow: View {
    let s: OpsState.Site
    private var days: Int? { s.certNotAfter.flatMap(API.parseDate).map { Int($0.timeIntervalSinceNow / 86400) } }
    private var note: String {
        if !s.up { return s.error ?? "HTTP \(s.status ?? 0)" }
        return days.map { "Certificate \($0)d" } ?? "Up"
    }
    private var color: Color { !s.up ? Theme.urgent : (days ?? 99) < 14 ? Theme.waiting : Theme.subtle }

    var body: some View {
        HStack {
            Text(s.host).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(note).font(.footnote).lineLimit(1).foregroundStyle(color)
        }
        .font(.subheadline)
    }
}

private struct BackupRow: View {
    let b: OpsState.Backup
    private var at: Date? { API.parseDate(b.at) }
    private var color: Color { !b.ok ? Theme.urgent : (at?.timeIntervalSinceNow ?? 0) < -30 * 3600 ? Theme.waiting : Theme.subtle }

    var body: some View {
        HStack { Text(b.slug); Spacer(); Text(b.ok ? (at?.ago ?? "Done") : "Failed").foregroundStyle(color) }.font(.subheadline)
    }
}

struct Meter: View {
    let name: String
    let used: Double
    let detail: String
    private var color: Color { used > 0.93 ? Theme.urgent : used > 0.85 ? Theme.waiting : Theme.text }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text(name); Spacer(); Text(detail).foregroundStyle(Theme.subtle).monospacedDigit() }.font(.subheadline)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule().fill(color).frame(width: g.size.width * min(1, max(0.02, used)))
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(Int(used * 100)) percent used")
    }
}

private struct IncidentCard: View {
    let i: OpsIncident
    let reload: () async -> Void
    @State private var busy = false

    var body: some View {
        Card {
            HStack {
                StatusPill(text: i.status == "Acknowledged" ? "Seen" : i.severity, color: i.severity == "Critical" ? Theme.urgent : Theme.waiting)
                Spacer()
                Text(i.openedAt.ago).font(.footnote).foregroundStyle(Theme.subtle)
            }
            Text(i.title).font(.headline)
            Text("\(i.detail)\nLikely cause: \(i.cause). Next: \(i.nextStep).").font(.subheadline).foregroundStyle(Theme.muted)
            if i.restartActionId != nil { Text("A restart is waiting for your OK in the Inbox.").font(.footnote).foregroundStyle(Theme.waiting) }
            HStack(spacing: 8) {
                if let c = i.container { NavigationLink { ServerLogView(container: c) } label: { Text("Logs") }.buttonStyle(.quiet) }
                if i.status == "Open" {
                    Button("Mark as seen") {
                        busy = true
                        Task { await Toaster.shared.run("No more reminders for this one") { try await API.shared.post("/api/ops/incidents/\(i.id)/ack") }; await reload(); busy = false }
                    }
                    .buttonStyle(.quiet).disabled(busy)
                }
            }
        }
    }
}

struct ServerAppView: View {
    let app: OpsState.App

    var body: some View {
        ScrollView {
            Card {
                ForEach(app.containers) { c in
                    NavigationLink { ServerLogView(container: c.name) } label: {
                        HStack(spacing: 12) {
                            Circle().fill(c.bad ? Theme.urgent : Theme.ok).frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.name).foregroundStyle(Theme.text)
                                Text(c.stateText).font(.footnote).foregroundStyle(c.bad ? Theme.urgent : Theme.subtle)
                            }
                            Spacer()
                            Text("Logs").font(.subheadline).foregroundStyle(Theme.accent)
                        }
                        .frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
        .navigationTitle(app.name)
    }
}

/// The last lines of one container's log. Secrets are removed on the server.
struct ServerLogView: View {
    struct Log: Decodable, Sendable { let log: String }
    let container: String
    @State private var res: Resource<Log>

    init(container: String) {
        self.container = container
        _res = State(initialValue: Resource("/api/ops/logs?lines=200&container=\(container.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? container)"))
    }

    var body: some View {
        ScrollView {
            if let e = res.error, res.value == nil { ErrorBanner(text: e).padding(16) }
            if let l = res.value {
                Text(l.log.isEmpty ? "Nothing logged." : String(l.log.suffix(30_000)))
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(Theme.muted)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            } else if res.error == nil { ProgressView().padding(40) }
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .navigationTitle(container)
        .navigationBarTitleDisplayMode(.inline)
        .task { await res.load() }              // one read per visit: every read is written to the audit log
        .refreshable { await res.load() }
    }
}
