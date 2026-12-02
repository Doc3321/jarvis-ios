import SwiftUI

/// One own app as a Jarvis connector (GET /api/apps): may Jarvis use it, may it make everyday changes on its own,
/// what always asks, and the operations generated from the app's API.
struct ConnectorStatus: Codable, Sendable, Hashable, Identifiable {
    let key: String
    let name: String
    let description: String
    let configured: Bool
    let health: String
    let autonomy: Bool
    let enabled: Bool
    let alwaysAsks: [String]
    var id: String { key }
}

struct ConnectorSections: View {
    let key: String
    let name: String
    @State private var status = Resource<[ConnectorStatus]>("/api/apps")

    private var me: ConnectorStatus? { status.value?.first { $0.key == key } }

    var body: some View {
        if let me {
            Section {
                Toggle("Jarvis may use \(name)", isOn: Binding(get: { me.enabled }, set: { on in
                    Task { await Toaster.shared.run(on ? "\(name) on" : "\(name) off") { try await API.shared.put("/api/apps/\(key)/enabled", ["enabled": on]) }; await status.load() }
                }))
                Toggle("Everyday changes without asking", isOn: Binding(get: { me.autonomy }, set: { on in
                    Task { await Toaster.shared.run("Saved") { try await API.shared.put("/api/autonomy", ConnectorAutonomyBody(key: "app_\(key)", enabled: on)) }; await status.load() }
                }))
                .disabled(!me.enabled)
            } header: { Text("Jarvis in \(name)") } footer: {
                Text("Always asks you: \(me.alwaysAsks.joined(separator: ", ").lowercased()).")
            }
            Section {
                NavigationLink { ConnectorOperationsView(key: key, name: name) } label: { Label("What Jarvis can do here", systemImage: "list.bullet.rectangle") }
            } footer: { Text("Or just ask in Talk: \u{201C}what's on in \(name) today?\u{201D}") }
        } else {
            Section { ProgressView() }.task { await status.load() }
        }
    }
}

private struct ConnectorAutonomyBody: Encodable, Sendable { let key: String; let enabled: Bool }

struct ConnectorOperation: Codable, Sendable, Hashable, Identifiable {
    struct Param: Codable, Sendable, Hashable { let name: String; let `in`: String; let required: Bool }
    let operation: String
    let summary: String
    let method: String
    let risk: String
    let params: [Param]
    var id: String { operation }
    var viewable: Bool { risk == "read" && !params.contains { $0.required } }
}

struct ConnectorOperations: Codable, Sendable { let source: String; let note: String?; let total: Int; let operations: [ConnectorOperation] }

/// The app's operations (searchable). Reads without required inputs open the data; changes are done by asking Jarvis,
/// which routes them through approvals.
struct ConnectorOperationsView: View {
    let key: String
    let name: String
    @State private var ops: Resource<ConnectorOperations>
    @State private var query = ""
    @State private var result: (op: String, text: String)?

    init(key: String, name: String) {
        self.key = key; self.name = name
        _ops = State(initialValue: Resource("/api/apps/\(key)/operations"))
    }

    private var filtered: [ConnectorOperation] {
        let all = ops.value?.operations ?? []
        let q = query.trimmed.lowercased()
        return q.isEmpty ? all : all.filter { $0.summary.lowercased().contains(q) || $0.operation.lowercased().contains(q) }
    }

    var body: some View {
        List {
            if let e = ops.error { ErrorBanner(text: e) }
            if let n = ops.value?.note { Section { Text(n).font(.caption).foregroundStyle(.secondary) } }
            if let r = result {
                Section(r.op) { Text(r.text).font(.caption.monospaced()).textSelection(.enabled) }
            }
            Section("\(filtered.count) of \(ops.value?.total ?? 0)") {
                ForEach(filtered) { op in
                    Button { if op.viewable { Task { await read(op) } } } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(op.summary).font(.callout).foregroundStyle(.primary)
                                Text(op.operation).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                            }
                            Spacer()
                            StatusPill(text: label(op), color: op.risk == "read" ? Theme.ok : op.risk == "write" ? Theme.accent : Theme.urgent)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            if ops.value == nil && ops.error == nil { ProgressView() }
        }
        .searchable(text: $query, prompt: "Search \(name)")
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await ops.load() }
    }

    private func label(_ op: ConnectorOperation) -> String {
        switch op.risk {
        case "read": op.viewable ? "View" : "Read"
        case "write": "Asks"
        default: "Always asks"
        }
    }

    private func read(_ op: ConnectorOperation) async {
        struct Body: Encodable, Sendable { let operation: String }
        do {
            let r: JSONValue = try await API.shared.post("/api/apps/\(key)/read", Body(operation: op.operation), as: JSONValue.self)
            if let e = r["error"]?.string { result = (op.summary, e); return }
            let data = (try? JSONEncoder.pretty.encode(r["data"] ?? .null)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            result = (op.summary, String(data.prefix(6000)))
        } catch { result = (op.summary, error.localizedDescription) }
    }
}

extension JSONEncoder {
    static var pretty: JSONEncoder { let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e }
}
