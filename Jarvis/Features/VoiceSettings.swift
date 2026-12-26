import SwiftUI

/// ElevenLabs status from GET /api/voice/elevenlabs (no key = configured false; nothing is billed by looking).
struct ElevenLabsStatus: Codable, Sendable {
    struct Voice: Codable, Sendable, Identifiable, Hashable { let id: String; let voiceId: String; let name: String; let source: String }
    struct Tuning: Codable, Sendable, Hashable { var stability: Double; var similarityBoost: Double; var style: Double; var speakerBoost: Bool; var speed: Double }
    struct Account: Codable, Sendable { let characterCount: Int?; let characterLimit: Int?; let tier: String? }
    let configured: Bool
    let model: String
    let models: [String]
    let monthlyCharCap: Int
    let usedThisMonth: Int
    let remainingThisMonth: Int?
    let tuning: Tuning?
    let lowestLatencyModel: String?
    let voices: [Voice]
    let account: Account?
}

struct ElTuningBody: Encodable, Sendable {
    let model: String?
    let stability: Double?
    let similarityBoost: Double?
    let style: Double?
    let speakerBoost: Bool?
    let speed: Double?
    let monthlyCharCap: Int?
}

struct ElOwnVoiceBody: Encodable, Sendable { let voiceId: String; let name: String?; let use: Bool }
struct ElOwnVoiceResult: Decodable, Sendable { let used: Bool; let message: String? }

/// Voice: pick Jarvis's voice by hearing it (same four audition lines for every voice), switch at any time, and — with
/// ElevenLabs — paste any voice ID from his own account, tune it, and watch the monthly character cap.
struct VoiceSettingsView: View {
    @State private var info = Resource<VoiceInfo>("/api/voice/voices")
    @State private var el = Resource<ElevenLabsStatus>("/api/voice/elevenlabs")
    @State private var player = VoiceSession()
    @State private var line = "greeting"
    @State private var pasteId = ""
    @State private var pasteName = ""
    @State private var tuning: ElevenLabsStatus.Tuning?
    @State private var cap = ""

    var body: some View {
        List {
            if let e = info.error, info.value == nil { ErrorBanner(text: e) }
            if let i = info.value {
                Section {
                    Picker("Line", selection: $line) {
                        ForEach(lines(i)) { Text(label($0.id)).tag($0.id) }
                    }
                    .pickerStyle(.segmented)
                    ForEach(i.engine.voices) { v in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(v.name).font(.headline)
                                if let n = v.notes { Text(n).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Button { player.speak(text(i), voice: v.id) } label: { Image(systemName: "play.circle.fill").font(.title2) }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Play \(v.name)")
                            if i.profile.voice == v.id {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok).font(.title2)
                            } else {
                                Button("Use") { use(v.id, v.name) }.buttonStyle(.quiet)
                            }
                        }
                    }
                } header: { Text("Voices") } footer: { Text(i.engine.model ?? "") }
            }

            if let s = el.value {
                Section {
                    if !s.configured {
                        Label("Add your ElevenLabs API key in Mission Control → Keys & tokens to use these voices.", systemImage: "key")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    TextField("Voice ID from your ElevenLabs account", text: $pasteId)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().font(.body.monospaced())
                        .accessibilityIdentifier("el.voiceId")
                    TextField("Name (optional)", text: $pasteName)
                    Button("Add and use this voice") { addOwn() }
                        .disabled(pasteId.trimmed.count < 10)
                    ForEach(s.voices) { v in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(v.name)
                                Text(v.voiceId).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                            }
                            Spacer()
                            if info.value?.profile.voice == v.id {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok)
                            } else if s.configured {
                                Button("Use") { use(v.id, v.name) }.buttonStyle(.quiet)
                            }
                        }
                        .swipeActions {
                            Button("Remove", role: .destructive) {
                                Task { await Toaster.shared.run("Removed") { try await API.shared.delete("/api/voice/elevenlabs/voices/\(v.id)") }; await reload() }
                            }
                        }
                    }
                } header: { Text("ElevenLabs voices") } footer: {
                    Text("Paste any voice ID from ElevenLabs (Voices → your voice → ID). Switch back to a built-in voice any time; if the key or the cap fails, the built-in voice speaks instead and the app says so.")
                }

                Section {
                    Picker("Model", selection: Binding(get: { s.model }, set: { m in save(ElTuningBody(model: m, stability: nil, similarityBoost: nil, style: nil, speakerBoost: nil, speed: nil, monthlyCharCap: nil)) })) {
                        ForEach(s.models, id: \.self) { m in Text(modelLabel(m, fastest: s.lowestLatencyModel)).tag(m) }
                    }
                    if let t = tuning ?? s.tuning {
                        slider("Stability", value: t.stability, range: 0...1) { v in var n = tuning ?? t; n.stability = v; tuning = n }
                        slider("Similarity", value: t.similarityBoost, range: 0...1) { v in var n = tuning ?? t; n.similarityBoost = v; tuning = n }
                        slider("Style", value: t.style, range: 0...1) { v in var n = tuning ?? t; n.style = v; tuning = n }
                        slider("Speed", value: t.speed, range: 0.7...1.2) { v in var n = tuning ?? t; n.speed = v; tuning = n }
                        Toggle("Speaker boost", isOn: Binding(get: { t.speakerBoost }, set: { v in var n = tuning ?? t; n.speakerBoost = v; tuning = n }))
                        Button("Save voice settings") {
                            save(ElTuningBody(model: nil, stability: t.stability, similarityBoost: t.similarityBoost, style: t.style, speakerBoost: t.speakerBoost, speed: t.speed, monthlyCharCap: nil))
                        }
                    }
                } header: { Text("ElevenLabs tuning") } footer: { Text("Flash is the fastest to start speaking; Turbo is more expressive; Quality is slowest.") }

                Section {
                    LabeledContent("This month", value: "\(s.usedThisMonth.formatted()) of \(s.monthlyCharCap.formatted()) characters")
                    ProgressView(value: Double(min(s.usedThisMonth, max(1, s.monthlyCharCap))), total: Double(max(1, s.monthlyCharCap)))
                    if let a = s.account, let used = a.characterCount, let limit = a.characterLimit {
                        LabeledContent("ElevenLabs account", value: "\(used.formatted()) / \(limit.formatted())\(a.tier.map { " · \($0)" } ?? "")")
                    }
                    HStack {
                        TextField("Monthly cap (characters)", text: $cap).keyboardType(.numberPad)
                        Button("Set") { if let n = Int(cap) { save(ElTuningBody(model: nil, stability: nil, similarityBoost: nil, style: nil, speakerBoost: nil, speed: nil, monthlyCharCap: n)) } }
                            .disabled(Int(cap) == nil)
                    }
                } header: { Text("Monthly cap") } footer: { Text("Over the cap, Jarvis speaks with the built-in voice until next month. Nothing is charged by Jarvis itself.") }
            }
        }
        .navigationTitle("Voice")
        .live(info, every: 120)
        .live(el, every: 120)
        .onDisappear { player.cancel() }
    }

    private func lines(_ i: VoiceInfo) -> [VoiceInfo.Line] {
        let wanted = ["greeting", "warning", "dry", "longer"]
        let found = (i.auditionLines ?? []).filter { wanted.contains($0.id) }
        return found.isEmpty ? [VoiceInfo.Line(id: "greeting", text: "Hello, sir. We have two decisions left before the launch.")] : found
    }

    private func text(_ i: VoiceInfo) -> String { lines(i).first(where: { $0.id == line })?.text ?? "Hello, sir." }

    private func label(_ id: String) -> String {
        switch id { case "greeting": "Greeting"; case "warning": "Warning"; case "dry": "Dry"; case "longer": "Longer"; default: id }
    }

    private func modelLabel(_ m: String, fastest: String?) -> String {
        let name = m.contains("flash") ? "Flash" : m.contains("turbo") ? "Turbo" : "Quality"
        return m == fastest ? "\(name) (fastest)" : name
    }

    @ViewBuilder
    private func slider(_ title: String, value: Double, range: ClosedRange<Double>, set: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { Text(title); Spacer(); Text(String(format: "%.2f", value)).monospacedDigit().foregroundStyle(.secondary) }
            Slider(value: Binding(get: { value }, set: set), in: range)
        }
    }

    private func use(_ id: String, _ name: String) {
        Task { await Toaster.shared.run("Voice set to \(name)") { try await API.shared.put("/api/voice/profile", ["voice": id]) }; await reload() }
    }

    private func addOwn() {
        let body = ElOwnVoiceBody(voiceId: pasteId.trimmed, name: pasteName.trimmed.isEmpty ? nil : pasteName.trimmed, use: true)
        Task {
            let ok = await Toaster.shared.run("Voice added") {
                _ = try await API.shared.post("/api/voice/elevenlabs/voices", body, as: ElOwnVoiceResult.self)
            }
            if ok { pasteId = ""; pasteName = "" }
            await reload()
        }
    }

    private func save(_ body: ElTuningBody) {
        Task {
            if await Toaster.shared.run("Saved", { try await API.shared.put("/api/voice/elevenlabs/settings", body) }) { await reload(); tuning = nil }
        }
    }

    private func reload() async { await info.load(); await el.load() }
}
