import SwiftUI

// All the owner's servers, from GET /api/fleet: one card each, then its apps, then one container's log and restart.

struct FleetContainer: Codable, Sendable, Hashable, Identifiable {
    let name: String
    let project: String?
    let state: String
    let status: String?
    let health: String?
    let exitCode: Int?
    let restartable: Bool
    var id: String { name }
    /// Exited with 0 = a one-off job that finished, not something down.
    var finished: Bool { state == "exited" && exitCode == 0 }
    var bad: Bool { !finished && (state != "running" || health == "unhealthy") }
    var stateText: String {
        if finished { return "Finished" }
        if state == "running" { return health == "unhealthy" ? "Unhealthy" : (status ?? "Running") }
        return status ?? state.capitalized
    }
    var color: Color { finished ? Theme.subtle : bad ? Theme.urgent : Theme.ok }
}

struct FleetHost: Codable, Sendable, Hashable, Identifiable {
    let name: String
    let label: String
    let ok: Bool
    let error: String?
    let load: [Double]?
    let cpus: Int?
    let memTotalBytes: Double?
    let memAvailableBytes: Double?
    let diskUsedPct: Double?
    let diskFreeBytes: Double?
    let diskTotalBytes: Double?
    let uptimeSeconds: Double?
    let rebootRequired: Bool
    let containers: [FleetContainer]?
    var id: String { name }

    struct App: Identifiable, Hashable { let name: String; let containers: [FleetContainer]; var id: String { name }; var bad: Bool { containers.contains(where: \.bad) } }
    var apps: [App] {
        Dictionary(grouping: containers ?? []) { $0.project ?? "Other" }
            .map { App(name: $0.key, containers: $0.value.sorted { $0.name < $1.name }) }
            .sorted { $0.bad != $1.bad ? $0.bad : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    var down: Int { (containers ?? []).filter(\.bad).count }
    var stateText: String { !ok ? "Not answering" : down > 0 ? "\(down) down" : "All running" }
    var color: Color { !ok || down > 0 ? Theme.urgent : Theme.ok }
}

struct FleetState: Codable, Sendable {
    let configured: Bool
    let error: String?
    let at: Date?
    let hosts: [FleetHost]
}

struct FleetSection: View {
    let fleet: FleetState

    var body: some View {
        SectionHeader(title: "Servers", count: fleet.hosts.count)
        if let e = fleet.error { ErrorBanner(text: e) }
        ForEach(fleet.hosts) { h in
            NavigationLink { FleetHostView(name: h.name, first: h) } label: { Card { FleetHostSummary(h: h, link: true) } }
                .buttonStyle(.plain)
                .accessibilityIdentifier("servers.host.\(h.name)")
        }
    }
}

private struct FleetHostSummary: View {
    let h: FleetHost
    var link = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(h.label).font(.headline).foregroundStyle(Theme.text)
            Spacer()
            StatusPill(text: h.stateText, color: h.color)
            if link { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.subtle) }
        }
        if let e = h.error { Text(e).font(.footnote).foregroundStyle(Theme.urgent) }
        if let total = h.memTotalBytes, let free = h.memAvailableBytes, total > 0 {
            Meter(name: "Memory", used: 1 - free / total, detail: "\(ServersView.gb(free)) free of \(ServersView.gb(total))")
        }
        if let pct = h.diskUsedPct {
            Meter(name: "Disk", used: pct / 100, detail: h.diskFreeBytes.map { "\(ServersView.gb($0)) free" + (h.diskTotalBytes.map { " of \(ServersView.gb($0))" } ?? "") } ?? "\(Int(pct))% used")
        }
        if h.rebootRequired { Text("Needs a reboot to finish updates.").font(.footnote).foregroundStyle(Theme.waiting) }
    }
}

struct FleetHostView: View {
    let name: String
    let first: FleetHost
    @State private var fleet = Resource<FleetState>("/api/fleet")
    private var h: FleetHost { fleet.value?.hosts.first { $0.name == name } ?? first }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                Card {
                    FleetHostSummary(h: h)
                    if let l = h.load, !l.isEmpty {
                        row("Load", l.map { String(format: "%.1f", $0) }.joined(separator: "  ") + (h.cpus.map { "  on \($0) cores" } ?? ""))
                    }
                    if let u = h.uptimeSeconds { row("Up", "\(Int(u / 86400)) days") }
                }
                ForEach(h.apps) { a in
                    SectionHeader(title: a.name)
                    Card {
                        ForEach(a.containers) { c in
                            NavigationLink { FleetContainerView(host: name, hostLabel: h.label, c: c) } label: {
                                HStack(spacing: 12) {
                                    Circle().fill(c.color).frame(width: 8, height: 8)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(c.name).foregroundStyle(Theme.text)
                                        Text(c.stateText).font(.footnote).foregroundStyle(c.bad ? Theme.urgent : Theme.subtle)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.subtle)
                                }
                                .frame(minHeight: 44).contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("servers.container.\(c.name)")
                        }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 32)
        }
        .navigationTitle(h.label)
        .live(fleet, every: 10)
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack { Text(name); Spacer(); Text(value).foregroundStyle(Theme.subtle).monospacedDigit() }.font(.subheadline)
    }
}

struct FleetContainerView: View {
    struct RestartBody: Encodable, Sendable { let host: String; let container: String; let requestId: String }
    let host: String
    let hostLabel: String
    let c: FleetContainer
    @State private var log: Resource<ServerLogView.Log>
    @State private var asking = false
    @State private var busy = false
    @State private var requestId: String?       // kept while a restart failed to send, so a retry is the same restart

    init(host: String, hostLabel: String, c: FleetContainer) {
        self.host = host; self.hostLabel = hostLabel; self.c = c
        func q(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }
        _log = State(initialValue: Resource("/api/fleet/logs?host=\(q(host))&container=\(q(c.name))"))
    }

    var body: some View {
        ScrollView {
            if let e = log.error, log.value == nil { ErrorBanner(text: e).padding(16) }
            if let l = log.value {
                Text(l.log.isEmpty ? "Nothing logged." : String(l.log.suffix(30_000)))
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(Theme.muted)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            } else if log.error == nil { ProgressView().padding(40) }
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if c.restartable {
                    Button { asking = true } label: { Text(busy ? "Restarting" : requestId == nil ? "Restart" : "Try the restart again").frame(maxWidth: .infinity) }
                        .buttonStyle(.pill).controlSize(.large).disabled(busy)
                        .accessibilityIdentifier("servers.restart")
                } else {
                    Text("Databases are never restarted from here.").font(.footnote).foregroundStyle(Theme.subtle)
                }
            }
            .frame(maxWidth: .infinity).padding(16).background(Theme.ground)
        }
        .confirmationDialog("Restart \(c.name) on \(hostLabel)?", isPresented: $asking, titleVisibility: .visible) {
            Button("Restart", role: .destructive) { restart() }
        } message: { Text("It is unavailable for a moment while it starts.") }
        .navigationTitle(c.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await log.load() }              // one read per visit: every read is written to the audit log
        .refreshable { await log.load() }
    }

    private func restart() {
        guard !busy else { return }
        busy = true
        let id = requestId ?? clientId()
        requestId = id
        let body = RestartBody(host: host, container: c.name, requestId: id)
        Task {
            if await Toaster.shared.run("Restart sent", { try await API.shared.post("/api/fleet/restart", body) }) {
                requestId = nil
                try? await Task.sleep(for: .seconds(8))
                await log.load()
            }
            busy = false
        }
    }
}
