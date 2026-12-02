import AuthenticationServices
import SwiftUI

struct AppAccount: Codable, Sendable, Hashable {
    let id: String?
    let label: String
    let status: String
    let lastError: String?
    let lastUsedAt: Date?
    let isDefault: Bool?
    let health: String?
    let healthText: String?
}

struct AppRow: Codable, Sendable, Hashable, Identifiable {
    let key: String
    let nameHe: String
    let configured: Bool
    let setup: String?
    let kind: String
    let accounts: [AppAccount]
    let account: AppAccount?
    let capabilities: [String]?
    let tokenHint: String?
    var id: String { key }
    var connected: Bool { kind == "server" ? account != nil : !accounts.isEmpty }
    var needsReauth: Bool { accounts.contains { $0.status == "NeedsReauth" } }
    var name: String {
        switch key {
        case "github": "GitHub"
        case "whatsapp": "WhatsApp"
        case "google": "Google (Gmail + Calendar)"
        default: kind == "token" ? nameHe : key.prefix(1).uppercased() + key.dropFirst()
        }
    }
    var symbol: String {
        switch key {
        case "google": "envelope.fill"
        case "github": "chevron.left.forwardslash.chevron.right"
        case "instagram": "camera.fill"
        case "notion": "doc.text.fill"
        case "discord", "telegram", "whatsapp": "message.fill"
        case "momentum": "checklist"
        case "forma": "figure.strengthtraining.traditional"
        case "basta": "briefcase.fill"
        case "tickit": "ticket.fill"
        case "aicom": "cart.fill"
        case "cue": "text.quote"
        default: "link"
        }
    }
}

/// Apps & accounts: connected apps first (tap for actions), then ones you can connect, then ones that need server setup.
struct AppsView: View {
    @State private var apps = Resource<[AppRow]>("/api/connections/apps")
    @State private var auth = WebAuth()
    @State private var tokenFor: AppRow?

    var body: some View {
        let all = apps.value ?? []
        List {
            if let e = apps.error, apps.value == nil { ErrorBanner(text: e) }
            let connected = all.filter(\.connected)
            if !connected.isEmpty {
                Section("Connected") {
                    ForEach(connected) { app in
                        NavigationLink { AppDetailView(key: app.key) } label: { AppLine(app: app) }
                    }
                }
            }
            let available = all.filter { !$0.connected && $0.configured }
            if !available.isEmpty {
                Section("Connect") {
                    ForEach(available) { app in
                        Button {
                            if app.kind == "token" { tokenFor = app } else { Task { await AppConnect.start(app, auth: auth); await apps.load() } }
                        } label: {
                            HStack { AppLine(app: app); Spacer(); Text("Connect").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent) }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            let missing = all.filter { !$0.connected && !$0.configured }
            if !missing.isEmpty {
                Section {
                    DisclosureGroup("\(missing.count) more need setup on the server") {
                        ForEach(missing) { app in
                            VStack(alignment: .leading, spacing: 4) {
                                Label(app.name, systemImage: app.symbol)
                                if let s = app.setup { Text(s).font(.caption2).foregroundStyle(.secondary) }
                            }
                        }
                    }
                } footer: { Text("These need a developer key on your server first. Ask Jarvis to walk you through one when you want it.") }
            }
        }
        .navigationTitle("Apps & accounts")
        .live(apps, every: 60)
        .sheet(item: $tokenFor) { app in TokenSheet(app: app) { Task { await apps.load() } } }
    }
}

private struct AppLine: View {
    let app: AppRow
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: app.symbol).font(.title3).foregroundStyle(Theme.accent).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.body.weight(.medium)).foregroundStyle(.primary)
                if app.needsReauth { Text(app.accounts.first { $0.status == "NeedsReauth" }?.healthText ?? "Needs reconnecting").font(.caption).foregroundStyle(Theme.urgent) }
                else if app.connected { Text(app.accounts.map(\.label).joined(separator: " · ").ifEmpty(app.account?.label ?? "Connected")).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
    }
}

extension String { func ifEmpty(_ s: String) -> String { isEmpty ? s : self } }

enum AppConnect {
    /// OAuth in Apple's secure sign-in sheet. The server sends the provider back to jarvis://oauth, which closes it.
    @MainActor
    static func start(_ app: AppRow, auth: WebAuth) async {
        do {
            struct Start: Decodable, Sendable { let url: String }
            let s: Start = try await API.shared.post("/api/connections/\(app.key)/start?client=ios", as: Start.self)
            guard let url = URL(string: s.url) else { return }
            let result = try await auth.start(url)
            let q = URLComponents(url: result, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if q.contains(where: { $0.name == "connected" }) { Toaster.shared.show("\(app.name) connected") }
            else { Toaster.shared.show(q.first { $0.name == "connect_error" }?.value ?? "Couldn't connect \(app.name)", error: true) }
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
        } catch { Toaster.shared.show(error.localizedDescription, error: true) }
        Refresh.shared.bump()
    }
}

@MainActor
final class WebAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func start(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { c in
            let s = ASWebAuthenticationSession(url: url, callback: .customScheme("jarvis")) { result, error in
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

/// One app: its accounts (reconnect / disconnect), and what Jarvis can do with it right now.
struct AppDetailView: View {
    let key: String
    @State private var apps = Resource<[AppRow]>("/api/connections/apps")
    @State private var auth = WebAuth()
    @State private var confirmDisconnect: AppAccount?
    @State private var output: String?
    @State private var busy = false
    @State private var tokenFor: AppRow?

    private var app: AppRow? { apps.value?.first { $0.key == key } }

    var body: some View {
        List {
            if let app {
                Section("Accounts") {
                    ForEach(app.accounts.isEmpty ? [app.account].compactMap { $0 } : app.accounts, id: \.self) { acc in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(acc.label).font(.body.weight(.medium))
                                Spacer()
                                StatusPill(text: acc.status == "NeedsReauth" ? (acc.health == "expired" ? "Expired" : acc.health == "revoked" ? "Revoked" : "Reconnect") : "Connected", color: acc.status == "NeedsReauth" ? Theme.urgent : Theme.ok)
                            }
                            if let h = acc.healthText, app.kind == "token", acc.health != "connected" { Text(h).font(.caption).foregroundStyle(Theme.urgent) }
                            else if let e = acc.lastError { Text(e).font(.caption).foregroundStyle(Theme.urgent) }
                            if let u = acc.lastUsedAt { Text("Last used \(u.ago)").font(.caption2).foregroundStyle(.tertiary) }
                            HStack {
                                if acc.status == "NeedsReauth" && app.kind == "oauth" {
                                    Button("Reconnect") { Task { await AppConnect.start(app, auth: auth); await apps.load() } }.buttonStyle(.glassProminent)
                                }
                                if acc.status == "NeedsReauth" && app.kind == "token" {
                                    Button("Paste new token") { tokenFor = app }.buttonStyle(.glassProminent)
                                }
                                if app.kind == "token" {
                                    Button("Check now") {
                                        Task { await Toaster.shared.run("Checked") { try await API.shared.post("/api/apps/\(key)/check") }; await apps.load() }
                                    }.buttonStyle(.glass)
                                }
                                if app.kind != "server" {
                                    Button("Disconnect", role: .destructive) { confirmDisconnect = acc }.buttonStyle(.glass)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    if app.kind == "oauth" {
                        Button { Task { await AppConnect.start(app, auth: auth); await apps.load() } } label: { Label("Add another account", systemImage: "plus") }
                    }
                }
                if app.kind == "token" && !app.accounts.isEmpty { ConnectorSections(key: key, name: app.name) }

                let acts = actions(for: app.key)
                if !acts.isEmpty {
                    Section("Do it now") {
                        ForEach(acts, id: \.title) { a in
                            Button { run(a) } label: { Label(a.title, systemImage: a.symbol) }.disabled(busy)
                        }
                        if busy { HStack { ProgressView(); Text("Working…").foregroundStyle(.secondary) } }
                    }
                }
                if let output { Section("Result") { Text(output).font(.callout).textSelection(.enabled) } }
                if app.key == "github" { GitHubRepos() }
            } else if apps.value != nil {
                Text("This app isn't in the list anymore.").foregroundStyle(.secondary)
            } else { ProgressView() }
        }
        .navigationTitle(app?.name ?? "App")
        .navigationBarTitleDisplayMode(.inline)
        .live(apps, every: 60)
        .sheet(item: $tokenFor) { app in TokenSheet(app: app) { Task { await apps.load() } } }
        .confirmationDialog("Disconnect \(confirmDisconnect?.label ?? "")?", isPresented: Binding(get: { confirmDisconnect != nil }, set: { if !$0 { confirmDisconnect = nil } }), titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) {
                guard let acc = confirmDisconnect else { return }
                let path = acc.id.map { "/api/connections/\(key)/\($0)" } ?? "/api/connections/\(key)"
                Task { await Toaster.shared.run("Disconnected") { try await API.shared.delete(path) }; await apps.load() }
            }
        } message: { Text("Jarvis stops using this account until you connect it again.") }
    }

    struct AppAction { let title: String; let symbol: String; let path: String }

    private func actions(for key: String) -> [AppAction] {
        switch key {
        case "google": [AppAction(title: "Sync my calendar now", symbol: "calendar.badge.clock", path: "/api/connections/google/sync"),
                        AppAction(title: "Check my email now", symbol: "envelope.badge", path: "/api/connections/gmail/poll")]
        case "gmail": [AppAction(title: "Check my email now", symbol: "envelope.badge", path: "/api/connections/gmail/poll")]
        case "discord": [AppAction(title: "Send me a test message", symbol: "paperplane", path: "/api/connections/discord/test")]
        case "whatsapp": [AppAction(title: "Send me a test message", symbol: "paperplane", path: "/api/connections/whatsapp/test")]
        default: []
        }
    }

    private func run(_ a: AppAction) {
        busy = true; output = nil
        Task {
            do {
                let data = try await API.shared.send(API.shared.request("POST", a.path, body: EmptyBody()))
                let j = try? JSONDecoder().decode(JSONValue.self, from: data)
                output = j?["result"]?.string ?? "Done."
                Toaster.shared.show("Done")
            } catch { output = error.localizedDescription }
            busy = false
        }
    }
}

private struct GitHubRepos: View {
    struct Repo: Codable, Sendable, Hashable { let fullName: String; let isPrivate: Bool; let pushedAt: Date? }
    @State private var repos = Resource<[Repo]>("/api/connections/github/repos")
    var body: some View {
        Section("Your repositories") {
            if let e = repos.error { Text(e).font(.caption).foregroundStyle(Theme.urgent) }
            ForEach((repos.value ?? []).prefix(30), id: \.self) { r in
                HStack {
                    Image(systemName: r.isPrivate ? "lock.fill" : "globe").foregroundStyle(.secondary).font(.caption)
                    Text(r.fullName).font(.callout.monospaced()).lineLimit(1)
                    Spacer()
                    if let p = r.pushedAt { Text(p.ago).font(.caption2).foregroundStyle(.tertiary) }
                }
            }
            if repos.value == nil && repos.error == nil { ProgressView() }
        }
        .task { await repos.load() }
    }
}

/// Apps that use an access token you create on their site (you paste it; Jarvis stores it encrypted).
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
