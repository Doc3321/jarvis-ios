import AVKit
import SwiftUI

/// Talk: the conversation with Jarvis. Type, or tap the orb for hands-free voice (he answers out loud).
struct TalkView: View {
    @State private var messages = Resource<[Message]>("/api/messages")
    @State private var text = ""
    @State private var sending: [Message] = []
    @State private var voice = VoiceSession()
    @State private var voiceOpen = false
    @State private var looking = false
    @FocusState private var focused: Bool
    @Binding var showControl: Bool

    private var all: [Message] {
        let saved = (messages.value ?? []).sorted { $0.createdAt < $1.createdAt }
        let ids = Set(saved.map(\.clientMessageId))
        return saved + sending.filter { !ids.contains($0.clientMessageId) }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 10) {
                        if let e = messages.error, messages.value == nil { ErrorBanner(text: e) }
                        if messages.value?.isEmpty == true && sending.isEmpty {
                            EmptyState(symbol: "bubble.left.and.text.bubble.right", title: "Say anything", detail: "Ask, tell him to do something, or tap the orb and just talk.")
                        }
                        ForEach(all) { m in Bubble(m: m).id(m.id) }
                        if sending.contains(where: { $0.id.hasPrefix("local-") }) { TypingDots().frame(maxWidth: .infinity, alignment: .leading) }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                }
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.bottom)
                .onChange(of: all.count) { withAnimation(.snappy) { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
            .safeAreaInset(edge: .bottom) { composer }
            .navigationTitle("Talk")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { looking = true } label: { Image(systemName: "doc.viewfinder") }.accessibilityLabel("Look: scan and ask")
                }
                ControlButton(show: $showControl)
            }
            .sheet(isPresented: $looking) { LookView() }
            .live(messages, every: 12)
            .sheet(isPresented: $voiceOpen, onDismiss: { voice.cancel(); Task { await messages.load() } }) {
                VoiceSheet(voice: voice)
                    .presentationDetents([.medium, .large])
                    .presentationBackground(.clear)
            }
        }
    }

    private var composer: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Message Jarvis", text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focused)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22, style: .continuous))
                    .accessibilityIdentifier("talk.input")
                if text.trimmed.isEmpty {
                    Button { voiceOpen = true; Task { await voice.startConversation() } } label: {
                        Image(systemName: "waveform").font(.title3.weight(.semibold)).frame(width: 46, height: 46)
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("Talk out loud")
                    .accessibilityIdentifier("talk.voice")
                } else {
                    Button(action: send) {
                        Image(systemName: "arrow.up").font(.title3.weight(.bold)).frame(width: 46, height: 46)
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("Send")
                    .accessibilityIdentifier("talk.send")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        .animation(.snappy, value: text.trimmed.isEmpty)
    }

    private func send() {
        let t = text.trimmed
        guard !t.isEmpty else { return }
        text = ""
        let cid = clientId()
        let pending = Message(id: "local-\(cid)", clientMessageId: cid, role: "owner", text: t, channel: "app", createdAt: Date())
        sending.append(pending)
        Task {
            do {
                let r: ChatResult = try await API.shared.post("/api/messages", ["clientMessageId": cid, "text": t], as: ChatResult.self)
                sending.removeAll { $0.clientMessageId == cid }
                sending.append(r.owner); sending.append(r.jarvis)
                await messages.load()
                let ids = Set((messages.value ?? []).map(\.clientMessageId))
                sending.removeAll { ids.contains($0.clientMessageId) }
            } catch {
                sending.removeAll { $0.clientMessageId == cid }
                text = t
                Toaster.shared.show("Not sent: \(error.localizedDescription)", error: true)
            }
        }
    }
}

struct Bubble: View {
    let m: Message
    var body: some View {
        HStack {
            if m.isOwner { Spacer(minLength: 50) }
            VStack(alignment: m.isOwner ? .trailing : .leading, spacing: 3) {
                Text(m.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .foregroundStyle(m.isOwner ? .white : .primary)
                    .background(m.isOwner ? AnyShapeStyle(Theme.accent.gradient) : AnyShapeStyle(.background.secondary), in: .rect(cornerRadius: 20, style: .continuous))
                HStack(spacing: 4) {
                    if m.channel == "voice" { Image(systemName: "waveform") }
                    Text(m.createdAt.clock)
                }
                .font(.caption2).foregroundStyle(.tertiary)
            }
            if !m.isOwner { Spacer(minLength: 50) }
        }
    }
}

struct TypingDots: View {
    @State private var on = false
    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3) { i in
                Circle().frame(width: 7, height: 7).foregroundStyle(.secondary)
                    .opacity(on ? 1 : 0.3)
                    .animation(.easeInOut(duration: 0.6).repeatForever().delay(Double(i) * 0.2), value: on)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(.background.secondary, in: .capsule)
        .onAppear { on = true }
    }
}

/// Voice mode: a glass orb that breathes with the mic and Jarvis's voice. Tap to talk / interrupt; hold to talk
/// (push-to-talk: speak while holding, release to send). Shows the audio route and the last measured timings.
struct VoiceSheet: View {
    let voice: VoiceSession
    @Environment(\.dismiss) private var dismiss
    @State private var pressStart: Date?
    @State private var holding = false

    var body: some View {
        VStack(spacing: 18) {
            Capsule().frame(width: 40, height: 5).foregroundStyle(.secondary.opacity(0.5)).padding(.top, 8)
            Text(statusText).font(.headline).foregroundStyle(.secondary).contentTransition(.opacity)
            Orb(phase: voice.phase, level: voice.level)
                .contentShape(Circle())
                .gesture(press)
                .accessibilityElement()
                .accessibilityLabel(statusText)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { tapOrb() }
                .accessibilityIdentifier("voice.orb")
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !voice.heard.isEmpty { Text(voice.heard).font(.title3).foregroundStyle(.primary) }
                    if !voice.replyText.isEmpty { Text(voice.replyText).font(.body).foregroundStyle(.secondary) }
                    if case .failed(let why) = voice.phase { ErrorBanner(text: why) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 160)
            HStack(spacing: 12) {
                RoutePicker().frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(voice.routeName.isEmpty ? "Audio" : voice.routeName).font(.caption.weight(.semibold))
                    Text(timingText).font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
                }
                Spacer()
                Toggle("Hands-free", isOn: Binding(get: { voice.handsFree }, set: { voice.handsFree = $0 }))
                    .toggleStyle(.switch).fixedSize().font(.caption)
                Button("Done") { voice.cancel(); dismiss() }.buttonStyle(.glass)
            }
        }
        .padding(.horizontal, 22).padding(.bottom, 20)
        .glassEffect(.regular, in: .rect(cornerRadius: 36, style: .continuous))
        .padding(8)
    }

    /// One gesture for tap and hold: a press longer than 0.3 s is push-to-talk (release sends); a short one is a tap.
    private var press: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard pressStart == nil else { return }
                pressStart = Date()
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    if pressStart != nil && !holding {
                        holding = true
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        await voice.pressBegan()
                    }
                }
            }
            .onEnded { _ in
                pressStart = nil
                if holding { holding = false; voice.pressEnded() } else { tapOrb() }
            }
    }

    private var statusText: String {
        switch voice.phase {
        case .idle: "Tap to talk · hold to push-to-talk"
        case .listening: voice.pushToTalk ? "Listening… release to send" : "Listening…"
        case .thinking: "Thinking…"
        case .speaking: "Tap to interrupt"
        case .failed: "Something went wrong"
        }
    }

    private var timingText: String {
        var parts: [String] = []
        if let f = voice.lastFirstAudioMs { parts.append(String(format: "first audio %.1f s", f / 1000)) }
        if let i = voice.lastInterruptMs { parts.append("stop \(Int(i)) ms") }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private func tapOrb() {
        switch voice.phase {
        case .listening: voice.finishListening()
        default: Task { await voice.start() }
        }
    }
}

/// The system audio route picker (speaker, AirPods, car…).
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.prioritizesVideoDevices = false
        return v
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

struct Orb: View {
    let phase: VoiceSession.Phase
    let level: Float
    @State private var breathe = false

    var body: some View {
        let scale = 1 + CGFloat(phase == .listening ? level * 0.35 : 0) + (breathe && phase != .idle ? 0.05 : 0)
        ZStack {
            Circle().fill(tint.gradient).blur(radius: 30).opacity(0.55).scaleEffect(scale * 1.15)
            Circle()
                .fill(tint.gradient)
                .frame(width: 150, height: 150)
                .glassEffect(.regular.tint(tint.opacity(0.4)).interactive(), in: .circle)
                .scaleEffect(scale)
            Image(systemName: icon).font(.system(size: 40, weight: .semibold)).foregroundStyle(.white).symbolEffect(.variableColor.iterative, isActive: phase == .speaking)
        }
        .frame(width: 210, height: 210)
        .animation(.spring(duration: 0.18), value: level)
        .onAppear { withAnimation(.easeInOut(duration: 1.4).repeatForever()) { breathe = true } }
    }

    private var tint: Color {
        switch phase {
        case .listening: Theme.accent
        case .thinking: .purple
        case .speaking: Theme.ok
        case .failed: Theme.urgent
        case .idle: .gray
        }
    }

    private var icon: String {
        switch phase {
        case .listening: "mic.fill"
        case .thinking: "ellipsis"
        case .speaking: "waveform"
        case .failed: "exclamationmark"
        case .idle: "mic"
        }
    }
}
