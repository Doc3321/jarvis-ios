import SwiftUI

/// Control: everything about how Jarvis behaves. Common switches are native; rarely used admin pages open the web page.
struct ControlView: View {
    @State private var settings = Resource<OwnerSettings>("/api/settings")
    @State private var quietStart = Date()
    @State private var quietEnd = Date()
    @State private var confirmSignOut = false
    @Environment(\.dismiss) private var dismiss
    var onSignOut: () -> Void

    init(onSignOut: @escaping () -> Void) { self.onSignOut = onSignOut }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: Binding(get: { !(settings.value?.paused ?? false) }, set: { on in
                        Task { await Toaster.shared.run(on ? "Jarvis is back to work" : "Paused: pending actions cancelled") { try await API.shared.post(on ? "/api/control/resume" : "/api/control/pause") }; await settings.load() }
                    })) {
                        Label { VStack(alignment: .leading) { Text("Jarvis is working"); Text("Off pauses everything and cancels queued actions").font(.caption).foregroundStyle(.secondary) } } icon: { Image(systemName: "power") }
                    }
                    .accessibilityIdentifier("control.working")
                }

                Section("Quiet hours") {
                    DatePicker("From", selection: $quietStart, displayedComponents: .hourAndMinute)
                    DatePicker("Until", selection: $quietEnd, displayedComponents: .hourAndMinute)
                    Button("Save quiet hours") {
                        let b = ["quietStart": Self.hms(quietStart), "quietEnd": Self.hms(quietEnd)]
                        Task { await Toaster.shared.run("Saved") { try await API.shared.put("/api/settings", b) } }
                    }
                }

                Section {
                    NavigationLink(value: Route.autonomy) { Label("Autonomy", systemImage: "bolt.shield") }
                    NavigationLink(value: Route.routines) { Label("Routines", systemImage: "clock.arrow.circlepath") }
                    NavigationLink(value: Route.agent) { Label("Agent tasks", systemImage: "globe") }
                    NavigationLink(value: Route.browser) { Label("Agent browser", systemImage: "safari") }
                    NavigationLink(value: Route.alarms) { Label("Mission alarms", systemImage: "alarm") }
                    NavigationLink(value: Route.minimal) { Label("Minimal phone", systemImage: "iphone.slash") }
                    NavigationLink(value: Route.context) { Label("Phone context (places, health)", systemImage: "location.circle") }
                    Button { dismiss(); AppRouter.shared.open(.dock) } label: { Label("Dock mode (clap to talk)", systemImage: "hands.clap") }
                } header: { Text("What he does") }

                Section("Who he is") {
                    NavigationLink(value: Route.voice) { Label("Voice", systemImage: "waveform") }
                    NavigationLink(value: Route.persona) { Label("Personality", systemImage: "person.crop.circle") }
                    NavigationLink(value: Route.memory) { Label("Memory", systemImage: "brain") }
                    NavigationLink(value: Route.web("/control/knowledge", "Knowledge")) { Label("Knowledge", systemImage: "books.vertical") }
                }

                Section("Safety") {
                    NavigationLink(value: Route.mission) { Label("Mission control", systemImage: "shield.lefthalf.filled") }
                    NavigationLink(value: Route.web("/control/actions", "Actions")) { Label("Action history", systemImage: "list.bullet.rectangle") }
                }

                Section("Connections") {
                    NavigationLink(value: Route.web("/control/apps", "Apps")) { Label("Apps & accounts", systemImage: "app.connected.to.app.below.fill") }
                    NavigationLink(value: Route.web("/ai", "AI chats")) { Label("AI chats", systemImage: "bubble.left.and.bubble.right") }
                    NavigationLink(value: Route.web("/ai/handoff", "Handoffs")) { Label("Code handoffs", systemImage: "arrow.triangle.branch") }
                    NavigationLink(value: Route.web("/ai/tasks", "Workspace")) { Label("Workspace tasks", systemImage: "terminal") }
                    NavigationLink(value: Route.web("/control/voice", "Calls")) { Label("Calls & phone", systemImage: "phone") }
                }

                Section {
                    Button("Sign out", role: .destructive) { confirmSignOut = true }
                } footer: {
                    Text("Jarvis \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")) · \(Config.baseURL.host ?? "")")
                }
            }
            .navigationTitle("Control")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .navigationDestination(for: Route.self) { $0.view }
            .live(settings, every: 60)
            .onChange(of: settings.value?.quietStart) {
                if let s = settings.value { quietStart = Self.date(s.quietStart); quietEnd = Self.date(s.quietEnd) }
            }
            .confirmationDialog("Sign out of Jarvis on this iPhone?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) {
                    Task { try? await API.shared.post("/api/auth/logout"); dismiss(); onSignOut() }
                }
            }
        }
    }

    static func hms(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d:00", c.hour ?? 0, c.minute ?? 0)
    }

    static func date(_ s: String) -> Date {
        let p = s.split(separator: ":").compactMap { Int($0) }
        return Calendar.current.date(bySettingHour: p.first ?? 0, minute: p.count > 1 ? p[1] : 0, second: 0, of: Date()) ?? Date()
    }
}

/// Autonomy: what Jarvis may do without asking each time. High-risk actions always ask.
struct AutonomyView: View {
    @State private var state = Resource<AutonomyState>("/api/autonomy")

    var body: some View {
        Form {
            if let e = state.error, state.value == nil { ErrorBanner(text: e) }
            let groups = Dictionary(grouping: state.value?.switches ?? [], by: \.group)
            ForEach(groups.keys.sorted(), id: \.self) { g in
                Section(g) {
                    ForEach(groups[g] ?? []) { s in
                        Toggle(s.label, isOn: Binding(get: { s.enabled }, set: { on in
                            Task {
                                await Toaster.shared.run(on ? "Allowed" : "He'll ask first") { try await API.shared.put("/api/autonomy", AutonomyToggle(key: s.key, enabled: on)) }
                                await state.load()
                            }
                        }))
                    }
                }
            }
            if let asks = state.value?.alwaysAsks {
                Section {
                    ForEach(asks, id: \.self) { Label($0, systemImage: "lock.fill").foregroundStyle(.secondary) }
                } header: { Text("Always asks you") } footer: { Text("These never become automatic. With a passkey they need Face ID.") }
            }
        }
        .navigationTitle("Autonomy")
        .live(state, every: 60)
    }
}

struct AutonomyToggle: Encodable, Sendable { let key: String; let enabled: Bool }

/// Voice: pick Jarvis's voice by hearing it.
struct VoiceSettingsView: View {
    @State private var info = Resource<VoiceInfo>("/api/voice/voices")
    @State private var player = VoiceSession()

    var body: some View {
        List {
            if let e = info.error, info.value == nil { ErrorBanner(text: e) }
            if let i = info.value {
                Section {
                    ForEach(i.engine.voices) { v in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(v.name).font(.headline)
                                if let n = v.notes { Text(n).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Button { player.speak(i.auditionLines?.first?.text ?? "Morning. Here's what matters today.", voice: v.id) } label: { Image(systemName: "play.circle.fill").font(.title2) }
                                .buttonStyle(.borderless)
                            if i.profile.voice == v.id {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok).font(.title2)
                            } else {
                                Button("Use") {
                                    Task { await Toaster.shared.run("Voice set to \(v.name)") { try await API.shared.put("/api/voice/profile", ["voice": v.id]) }; await info.load() }
                                }
                                .buttonStyle(.glass)
                            }
                        }
                    }
                } header: { Text("Voices") } footer: { Text(i.engine.model ?? "") }
            }
        }
        .navigationTitle("Voice")
        .live(info, every: 120)
        .onDisappear { player.cancel() }
    }
}

/// Memory: what Jarvis knows, searchable; correct or forget.
struct MemoryView: View {
    @State private var res = Resource<[Memory]>("/api/knowledge/memories")
    @State private var query = ""

    var body: some View {
        List {
            if let e = res.error, res.value == nil { ErrorBanner(text: e) }
            ForEach(res.value ?? []) { m in
                VStack(alignment: .leading, spacing: 4) {
                    Text(m.content)
                    HStack(spacing: 6) {
                        StatusPill(text: m.domain)
                        StatusPill(text: m.kind)
                        if m.sensitivity != "normal" { StatusPill(text: m.sensitivity, color: Theme.waiting) }
                        Spacer()
                        Text(m.observedAt.ago).font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                .swipeActions {
                    Button("Forget", role: .destructive) {
                        Task { await Toaster.shared.run("Forgotten") { try await API.shared.delete("/api/knowledge/memories/\(m.id)") }; await res.load() }
                    }
                    Button("Confirm") {
                        Task { await Toaster.shared.run("Confirmed") { try await API.shared.post("/api/knowledge/memories/\(m.id)/confirm") } }
                    }
                    .tint(Theme.ok)
                }
            }
        }
        .navigationTitle("Memory")
        .searchable(text: $query, prompt: "Search what he knows")
        .onSubmit(of: .search) { res.path = "/api/knowledge/memories?q=" + (query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""); Task { await res.load() } }
        .onChange(of: query) { if query.isEmpty { res.path = "/api/knowledge/memories"; Task { await res.load() } } }
        .live(res, every: 120)
    }
}

/// Personality: the living persona's sections and the changes he proposes about himself.
struct PersonaView: View {
    @State private var res = Resource<PersonaState>("/api/personality")

    var body: some View {
        List {
            if let e = res.error, res.value == nil { ErrorBanner(text: e) }
            if let p = res.value {
                if !p.pending.isEmpty {
                    Section("He proposes") {
                        ForEach(p.pending) { c in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(c.proposed).font(.headline)
                                Text(c.reason).font(.subheadline).foregroundStyle(.secondary)
                                HStack {
                                    Button("Apply") { Task { await Toaster.shared.run("Applied") { try await API.shared.post("/api/personality/changes/\(c.id)/approve") }; await res.load() } }
                                        .buttonStyle(.glassProminent)
                                    Button("Reject") { Task { await Toaster.shared.run("Rejected") { try await API.shared.post("/api/personality/changes/\(c.id)/reject") }; await res.load() } }
                                        .buttonStyle(.glass)
                                }
                            }
                        }
                    }
                }
                Section { } header: { Text("Version \(p.version)") }
                ForEach(p.sections) { s in
                    Section(s.title) {
                        Text(s.text.isEmpty ? "—" : s.text).font(.callout)
                    }
                }
            }
        }
        .navigationTitle("Personality")
        .live(res, every: 120)
    }
}

/// Mission control: pause, kill switches per tool, spend, and the audit trail.
struct MissionView: View {
    @State private var res = Resource<Mission>("/api/mission")

    var body: some View {
        List {
            if let e = res.error, res.value == nil { ErrorBanner(text: e) }
            if let m = res.value {
                Section {
                    LabeledContent("Spend today", value: String(format: "$%.2f", m.spendTodayUsd))
                    LabeledContent("State", value: m.paused ? "Paused" : "Working")
                }
                Section {
                    ForEach(m.killSwitchOptions, id: \.self) { tool in
                        Toggle(tool.capitalized, isOn: Binding(get: { !m.disabledTools.contains(tool) }, set: { on in
                            let next = on ? m.disabledTools.filter { $0 != tool } : m.disabledTools + [tool]
                            Task { await Toaster.shared.run(on ? "\(tool) back on" : "\(tool) switched off") { try await API.shared.put("/api/mission/kill-switches", ["disabledTools": next]) }; await res.load() }
                        }))
                    }
                } header: { Text("Kill switches") } footer: { Text("Off stops that tool immediately, whatever its permissions.") }
                if !m.audit.isEmpty {
                    Section("Audit trail") {
                        ForEach(m.audit.prefix(30)) { a in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(a.actor) · \(a.action)").font(.subheadline.weight(.semibold))
                                Text(a.detail).font(.caption).foregroundStyle(.secondary)
                                Text(a.occurredAt.ago).font(.caption2).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Mission control")
        .live(res, every: 30)
    }
}
