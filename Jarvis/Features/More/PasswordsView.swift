import SwiftUI

// MARK: Passwords & 2FA (the credential broker, docs/CREDENTIAL_BROKER.md)

struct CredentialsState: Decodable, Sendable {
    struct Login: Decodable, Sendable, Hashable, Identifiable {
        let id: String
        let label: String
        let domains: [String]
        let status: String
        let hasUsername: Bool
        let hasPassword: Bool
        let hasTotp: Bool
        let mailSenders: [String]
        let trustHours: Int
        let pendingActionId: String?
        let lastUsedAt: Date?
    }
    struct Grant: Decodable, Sendable, Hashable, Identifiable { let id: String; let login: String; let domain: String; let taskId: String?; let taskTitle: String?; let expiresAt: Date }
    struct Use: Decodable, Sendable, Hashable, Identifiable { let id: Int; let at: Date; let login: String?; let taskTitle: String?; let site: String; let field: String; let outcome: String; let reason: String }
    let enabled: Bool
    let on: Bool
    let keyVersion: Int?
    let needsRotation: Bool
    let items: [Login]
    let grants: [Grant]
    let uses: [Use]
}

struct CredentialSave: Encodable, Sendable {
    let label: String
    let domains: [String]
    let username: String?
    let password: String?
    let totp: String?
    let mailSenders: [String]
    let trustHours: Int
    let replacesId: String?
}

struct CredentialSaved: Decodable, Sendable { let id: String; let actionId: String }
struct CredentialSwitch: Encodable, Sendable { let on: Bool }
struct CredentialRotate: Encodable, Sendable { let newKey: Bool }

/// Logins and 2FA keys Jarvis's agent may use in his browser. Entered here (never in chat or voice), encrypted, never
/// shown again, typed straight into the right site's field. Saving and the first use per site and task need Face ID.
struct PasswordsView: View {
    @State private var state = Resource<CredentialsState>("/api/credentials")
    @State private var editing: CredentialsState.Login?
    @State private var adding = false
    @State private var revoking: CredentialsState.Login?

    var body: some View {
        Form {
            if let e = state.error, state.value == nil { ErrorBanner(text: e) }
            if let s = state.value {
                if !s.enabled {
                    Section { Text("Passwords aren't set up on the server yet: it needs a credential key.").foregroundStyle(Theme.urgent) }
                }
                Section {
                    Toggle(isOn: Binding(get: { s.on }, set: { on in
                        Task {
                            await Toaster.shared.run(on ? "Sign-ins back on" : "Sign-ins off. Every approval ended.") { try await API.shared.put("/api/credentials/switch", CredentialSwitch(on: on)) }
                            await state.load()
                        }
                    })) {
                        VStack(alignment: .leading) {
                            Text("Sign-ins with your logins")
                            Text(s.on ? "Off stops all of them at once." : "Nothing is typed until you turn this on.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("passwords.switch")
                } footer: { Text("Jarvis types them. He never sees them.") }

                Section("Your logins") {
                    if s.items.isEmpty { Text("No logins yet.").foregroundStyle(.secondary) }
                    ForEach(s.items) { l in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(l.label).font(.headline)
                                Spacer()
                                if l.status == "Pending" { StatusPill(text: "Needs Face ID", color: Theme.statusColor("AwaitingAuthorization")) }
                                else if l.trustHours > 0 { StatusPill(text: "Trusted 24 h", color: Theme.muted) }
                            }
                            Text(l.domains.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                            Text(fields(l)).font(.caption).foregroundStyle(.secondary)
                            HStack {
                                if l.status == "Pending", let a = l.pendingActionId {
                                    Button("Confirm with Face ID") { Task { await Toaster.shared.run("Saved") { try await Approvals.approve(a) }; await state.load() } }.buttonStyle(.pill)
                                } else {
                                    Button("Replace") { editing = l }.buttonStyle(.quiet)
                                }
                                Button("Revoke", role: .destructive) { revoking = l }.buttonStyle(.quiet)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    Button { adding = true } label: { Label("Add a login", systemImage: "plus") }
                        .disabled(!s.enabled)
                        .accessibilityIdentifier("passwords.add")
                }

                Section {
                    if s.grants.isEmpty { Text("Nothing approved right now.").foregroundStyle(.secondary) }
                    ForEach(s.grants) { g in
                        HStack {
                            VStack(alignment: .leading) {
                                Text("\(g.login) on \(g.domain)")
                                Text(g.taskId == nil ? "Any task (trusted site)" : "For “\(g.taskTitle ?? "a task")”").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("End", role: .destructive) { Task { await Toaster.shared.run("Approval ended") { try await API.shared.post("/api/credentials/grants/\(g.id)/revoke") }; await state.load() } }
                        }
                    }
                    if !s.grants.isEmpty {
                        Button("End all approvals", role: .destructive) { Task { await Toaster.shared.run("Every approval ended") { try await API.shared.post("/api/credentials/grants/revoke-all") }; await state.load() } }
                    }
                } header: { Text("Approved right now") } footer: { Text("Jarvis asks you with Face ID the first time he needs a login on a site.") }

                Section {
                    if s.uses.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) }
                    ForEach(s.uses.prefix(30)) { u in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(outcome(u.outcome)) \(field(u.field)) on \(u.site)").foregroundStyle(u.outcome == "filled" ? Theme.ok : u.outcome == "refused" || u.outcome == "denied" ? Theme.urgent : .primary)
                            Text([u.at.ago, u.taskTitle, u.reason.isEmpty ? nil : u.reason.replacingOccurrences(of: "_", with: " ")].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } header: { Text("Recent use") } footer: { Text("Time, task, site and field only. Values are never logged.") }

                if s.needsRotation {
                    Section {
                        Button("Re-encrypt with the new key") { Task { await Toaster.shared.run("Re-encrypted") { try await API.shared.post("/api/credentials/rotate", CredentialRotate(newKey: false)) }; await state.load() } }
                    } footer: { Text("Key version \(s.keyVersion ?? 0). The key lives only on the server.") }
                }
            }
        }
        .navigationTitle("Passwords")
        .live(state, every: 15)
        .sheet(isPresented: $adding) { NavigationStack { LoginFormView(login: nil) { adding = false; Task { await state.load() } } } }
        .sheet(item: $editing) { l in NavigationStack { LoginFormView(login: l) { editing = nil; Task { await state.load() } } } }
        .confirmationDialog("Revoke \(revoking?.label ?? "")? Jarvis can never type it again.", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }), titleVisibility: .visible) {
            Button("Revoke", role: .destructive) {
                if let l = revoking { Task { await Toaster.shared.run("Revoked and wiped") { try await API.shared.post("/api/credentials/\(l.id)/revoke") }; await state.load() } }
                revoking = nil
            }
        }
    }

    private func fields(_ l: CredentialsState.Login) -> String {
        [l.hasUsername ? "user name" : nil, l.hasPassword ? "password" : nil, l.hasTotp ? "2FA key" : nil, l.mailSenders.isEmpty ? nil : "email codes", l.lastUsedAt.map { "used \($0.ago)" } ?? "not used yet"]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func outcome(_ o: String) -> String {
        ["filled": "Typed", "failed": "Failed", "refused": "Refused", "approval_requested": "Asked you", "denied": "You denied"][o] ?? o
    }

    private func field(_ f: String) -> String {
        ["username": "user name", "password": "password", "totp": "2FA code", "mail_code": "email code"][f] ?? f
    }
}

/// Add or replace a login. Secure fields; values leave the phone once, over the signed-in session, and are never shown again.
struct LoginFormView: View {
    let login: CredentialsState.Login?
    var done: () -> Void
    @State private var label = ""
    @State private var domains = ""
    @State private var username = ""
    @State private var password = ""
    @State private var totp = ""
    @State private var senders = ""
    @State private var trust = false
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section { TextField("Name, e.g. GitHub", text: $label) } header: { Text("Name") }
            Section {
                TextField("github.com", text: $domains, axis: .vertical).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            } header: { Text("Exact sites") } footer: { Text("One per line. Typed only on these: never on lookalikes or other subdomains.") }
            Section {
                TextField(login?.hasUsername == true ? "Stored. Leave empty to keep it." : "User name", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(nil)
                SecureField(login?.hasPassword == true ? "Stored. Leave empty to keep it." : "Password", text: $password).textContentType(nil)
                SecureField(login?.hasTotp == true ? "Stored. Leave empty to keep it." : "2FA setup key or otpauth:// link", text: $totp).textContentType(nil)
            } header: { Text("Login") } footer: { Text("The 2FA key is the one shown when you set up an authenticator app.") }
            Section {
                TextField("noreply@github.com", text: $senders, axis: .vertical).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.emailAddress)
            } header: { Text("Email codes from") } footer: { Text("Optional. SMS codes work once forwarded to your email.") }
            Section {
                Toggle("Trust these sites for 24 hours", isOn: $trust)
            } footer: { Text("One Face ID covers every task on them for a day. Off: each task asks once.") }
        }
        .navigationTitle(login == nil ? "Add a login" : "Replace \(login!.label)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss(); done() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(busy ? "Saving…" : "Save") { Task { await save() } }
                    .disabled(busy || label.trimmingCharacters(in: .whitespaces).isEmpty || domains.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onAppear {
            if let l = login { label = l.label; domains = l.domains.joined(separator: "\n"); senders = l.mailSenders.joined(separator: "\n"); trust = l.trustHours > 0 }
        }
    }

    private func lines(_ s: String) -> [String] { s.split(whereSeparator: { $0 == "\n" || $0 == "," }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }

    private func save() async {
        busy = true
        defer { busy = false }
        let body = CredentialSave(label: label, domains: lines(domains), username: username.isEmpty ? nil : username, password: password.isEmpty ? nil : password,
                                  totp: totp.isEmpty ? nil : totp, mailSenders: lines(senders), trustHours: trust ? 24 : 0, replacesId: login?.id)
        let ok = await Toaster.shared.run(login == nil ? "Saved" : "Replaced") {
            let r = try await API.shared.post("/api/credentials", body, as: CredentialSaved.self)
            try await Approvals.approve(r.actionId) // Face ID for this level-3 change
        }
        if ok { password = ""; totp = ""; username = ""; dismiss(); done() }
    }
}
