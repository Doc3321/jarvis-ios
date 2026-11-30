import AuthenticationServices
import SwiftUI

// MARK: Action history

struct ActionFull: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let tool: String
    let action: String
    let recipient: String?
    let payloadJson: String
    let status: String
    let authorizationNote: String?
    let riskLevel: Risk?
    let error: String?
    let providerRef: String?
    let isFixture: Bool
    let createdAt: Date
    let updatedAt: Date

    var summary: String {
        guard let d = payloadJson.data(using: .utf8), let j = try? JSONDecoder().decode(JSONValue.self, from: d) else { return "" }
        return j["summary"]?.string ?? j["subject"]?.string ?? j["text"]?.string ?? ""
    }
}

struct ActionHistoryView: View {
    @State private var res = Resource<[ActionFull]>("/api/actions")
    @State private var filter = "All"

    var body: some View {
        let all = res.value ?? []
        let shown = filter == "All" ? all : all.filter { a in
            switch filter {
            case "Needs you": a.status == "AwaitingAuthorization" || a.status == "Uncertain"
            case "Done": a.status == "Succeeded"
            default: ["Failed", "Denied", "Cancelled"].contains(a.status)
            }
        }
        List {
            Picker("Show", selection: $filter) { ForEach(["All", "Needs you", "Done", "Stopped"], id: \.self) { Text($0) } }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
            ForEach(shown) { a in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(ReportTitle.of(a.tool, a.action)).font(.headline)
                        Spacer()
                        StatusPill(text: a.status == "AwaitingAuthorization" ? "Needs your OK" : a.status, color: Theme.statusColor(a.status))
                    }
                    if !a.summary.isEmpty { Text(a.summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(3) }
                    if let r = a.recipient { Text("To \(r)").font(.caption).foregroundStyle(.secondary) }
                    if let e = a.error { Text(e).font(.caption).foregroundStyle(Theme.urgent) }
                    Text(a.updatedAt.ago).font(.caption2).foregroundStyle(.tertiary)
                    if a.status == "AwaitingAuthorization" {
                        HStack {
                            Button("Approve") { Task { await Toaster.shared.run("Approved") { try await Approvals.approve(a.id) }; await res.load() } }.buttonStyle(.glassProminent).tint(Theme.ok)
                            Button("Deny") { Task { await Toaster.shared.run("Denied") { try await Approvals.deny(a.id, reason: "denied in the iPhone app") }; await res.load() } }.buttonStyle(.glass)
                        }
                    }
                    if a.status == "Uncertain" {
                        HStack {
                            Button("It went out") { Task { await Toaster.shared.run("Marked as sent") { try await API.shared.post("/api/actions/\(a.id)/reconcile", ["happened": true]) }; await res.load() } }.buttonStyle(.glassProminent)
                            Button("It didn't") { Task { await Toaster.shared.run("Marked as not sent") { try await API.shared.post("/api/actions/\(a.id)/reconcile", ["happened": false]) }; await res.load() } }.buttonStyle(.glass)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            if res.value != nil && shown.isEmpty { Text("Nothing here.").foregroundStyle(.secondary) }
        }
        .navigationTitle("Action history")
        .live(res, every: 15)
    }
}

enum ReportTitle {
    static func of(_ tool: String, _ action: String) -> String {
        (tool.isEmpty ? tool : tool.prefix(1).uppercased() + tool.dropFirst()) + ": " + action.replacingOccurrences(of: "_", with: " ")
    }
}

// MARK: Apps & accounts

struct AppAccount: Codable, Sendable, Hashable {
    let id: String?
    let label: String
    let status: String
    let lastError: String?
    let isDefault: Bool?
}

struct AppRow: Codable, Sendable, Hashable, Identifiable {
    let key: String
    let nameHe: String
    let configured: Bool
    let setup: String?
    let kind: String
    let accounts: [AppAccount]
    let account: AppAccount?
    let tokenHint: String?
    var id: String { key }
    var name: String { key.prefix(1).uppercased() + key.dropFirst() }
    var connected: Bool { kind == "server" ? account != nil : !accounts.isEmpty }
}

struct AppsView: View {
    @State private var apps = Resource<[AppRow]>("/api/connections/apps")
    @State private var tokenFor: AppRow?
    @State private var auth = WebAuth()

    var body: some View {
        List {
            if let e = apps.error, apps.value == nil { ErrorBanner(text: e) }
            ForEach(apps.value ?? []) { app in
                Section {
                    HStack {
                        Text(app.name).font(.headline)
                        Spacer()
                        StatusPill(text: app.connected ? "Connected" : app.configured ? "Not connected" : "Not set up", color: app.connected ? Theme.ok : .secondary)
                    }
                    ForEach(app.accounts, id: \.self) { acc in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(acc.label)
                                if let e = acc.lastError { Text(e).font(.caption).foregroundStyle(Theme.urgent).lineLimit(2) }
                            }
                            Spacer()
                            if acc.status == "NeedsReauth" { Button("Reconnect") { connect(app) }.buttonStyle(.glass) }
                        }
                        .swipeActions {
                            Button("Disconnect", role: .destructive) {
                                let path = acc.id.map { "/api/connections/\(app.key)/\($0)" } ?? "/api/connections/\(app.key)"
                                Task { await Toaster.shared.run("Disconnected") { try await API.shared.delete(path) }; await apps.load() }
                            }
                        }
                    }
                    if app.configured && app.kind != "server" {
                        Button(app.connected ? "Add another account" : "Connect") { app.kind == "token" ? (tokenFor = app) : connect(app) }
                    } else if let s = app.setup, !app.configured {
                        Text(s).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Apps & accounts")
        .live(apps, every: 60)
        .sheet(item: $tokenFor) { app in TokenSheet(app: app) { Task { await apps.load() } } }
    }

    /// OAuth in Apple's secure sign-in sheet; the provider returns to Jarvis's /control/apps page, which ends the sheet.
    private func connect(_ app: AppRow) {
        Task {
            do {
                struct Start: Decodable, Sendable { let url: String }
                let s: Start = try await API.shared.post("/api/connections/\(app.key)/start", as: Start.self)
                guard let url = URL(string: s.url) else { return }
                let result = try await auth.start(url)
                let ok = result.query?.contains("connected=") == true
                Toaster.shared.show(ok ? "\(app.name) connected" : "Couldn't connect \(app.name)", error: !ok)
            } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            } catch { Toaster.shared.show(error.localizedDescription, error: true) }
            await apps.load()
        }
    }
}

@MainActor
final class WebAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func start(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { c in
            let s = ASWebAuthenticationSession(url: url, callback: .https(host: Config.baseURL.host ?? "", path: "/control/apps")) { result, error in
                if let result { c.resume(returning: result) } else { c.resume(throwing: error ?? ASWebAuthenticationSessionError(.canceledLogin)) }
            }
            s.presentationContextProvider = self
            s.prefersEphemeralWebBrowserSession = false
            session = s
            s.start()
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor() }
    }
}

/// Apps that use an access token you create on their site (pasted by you; Jarvis stores it encrypted).
struct TokenSheet: View {
    let app: AppRow
    var onDone: () -> Void
    @State private var token = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Access token", text: $token).textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: { Text(app.tokenHint ?? "Create a token on \(app.name)'s site and paste it here.") }
                if let error { Section { ErrorBanner(text: error) } }
            }
            .navigationTitle("Connect \(app.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect") {
                        Task {
                            do { try await API.shared.post("/api/connections/\(app.key)/token", ["token": token.trimmed]); onDone(); dismiss() }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                    .disabled(token.trimmed.isEmpty)
                }
            }
        }
    }
}

// MARK: Knowledge (import notes / documents into memory)

struct KnowledgeView: View {
    struct Activity: Decodable, Sendable {
        struct Imp: Decodable, Sendable, Hashable, Identifiable { let id: String; let name: String; let status: String; let totalChunks: Int; let doneChunks: Int; let error: String?; let createdAt: Date }
        let imports: [Imp]
        let embeddings: Int?
    }
    @State private var res = Resource<Activity>("/api/knowledge/activity")
    @State private var name = ""
    @State private var text = ""

    var body: some View {
        Form {
            Section {
                TextField("Name (e.g. My business notes)", text: $name)
                TextField("Paste notes, a document or a profile…", text: $text, axis: .vertical).lineLimit(4...14)
                Button("Import into memory") {
                    let b = ImportBody(name: name.trimmed, text: text, sourceType: "markdown")
                    Task { await Toaster.shared.run("Importing") { try await API.shared.post("/api/knowledge/imports", b) }; name = ""; text = ""; await res.load() }
                }
                .disabled(name.trimmed.isEmpty || text.trimmed.count < 20)
            } header: { Text("Teach Jarvis") } footer: { Text("Jarvis splits it into facts, keeps the source, and marks private parts so they never leave your server.") }

            if let imps = res.value?.imports, !imps.isEmpty {
                Section("Imports") {
                    ForEach(imps) { i in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { Text(i.name).font(.headline); Spacer(); StatusPill(text: i.status, color: Theme.statusColor(i.status == "Completed" ? "Succeeded" : i.status)) }
                            if i.totalChunks > 0 { ProgressView(value: Double(i.doneChunks), total: Double(max(i.totalChunks, 1))) }
                            if let e = i.error { Text(e).font(.caption).foregroundStyle(Theme.urgent) }
                            Text(i.createdAt.ago).font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            Section {
                NavigationLink { MemoryView() } label: { Label("What he remembers", systemImage: "brain") }
                NavigationLink { PersonaView() } label: { Label("His personality", systemImage: "person.crop.circle") }
            }
        }
        .navigationTitle("Knowledge")
        .live(res, every: 20)
    }
}

private struct ImportBody: Encodable, Sendable { let name: String; let text: String; let sourceType: String }

// MARK: Calls & phone

struct CallPrefs: Codable, Sendable { var mode: String; var rings: Int; var ringIntervalSeconds: Int; var answerWindowSeconds: Int }

struct CallsSettingsView: View {
    @State private var prefs: CallPrefs?
    @State private var error: String?

    var body: some View {
        Form {
            if let error { ErrorBanner(text: error) }
            if let p = Binding($prefs) {
                Section {
                    Picker("When Jarvis calls", selection: p.mode) {
                        Text("In the app").tag("App")
                        Text("App, then phone").tag("AppThenPhone")
                        Text("Phone call").tag("Phone")
                    }
                    Stepper("Ring up to \(p.wrappedValue.rings) times", value: p.rings, in: 1...6)
                    Stepper("Every \(p.wrappedValue.ringIntervalSeconds) s", value: p.ringIntervalSeconds, in: 20...600, step: 10)
                    Stepper("Answer within \(p.wrappedValue.answerWindowSeconds) s", value: p.answerWindowSeconds, in: 15...300, step: 5)
                } footer: { Text("Jarvis only calls for urgent things you'd want to be interrupted for. In-app calls ring on your lock screen.") }
                Button("Save") {
                    let v = p.wrappedValue
                    Task { await Toaster.shared.run("Saved") { try await API.shared.put("/api/calls/prefs", v) } }
                }
            } else { ProgressView() }
        }
        .navigationTitle("Calls")
        .task {
            do { prefs = try await API.shared.get("/api/calls/prefs", as: CallPrefs.self) } catch { self.error = error.localizedDescription }
        }
    }
}
