import AVKit
import SwiftUI

/// Talk: the conversation with Jarvis. Type, send photos, videos and files, hold the mic to send a voice message, or
/// tap the wave to talk out loud.
struct TalkView: View {
    @State private var messages = Resource<[Message]>("/api/messages")
    @State private var recent: [Message] = []           // answered just now, until the list has them
    @State private var outbox = Outbox("talk")
    @State private var box = AttachmentBox()
    @State private var voice = VoiceSession()
    @State private var voiceOpen = false
    @State private var looking = false
    @Binding var showControl: Bool

    private var all: [Message] {
        let saved = (messages.value ?? []).sorted { $0.createdAt < $1.createdAt }
        let ids = Set(saved.map(\.clientMessageId))
        return saved + recent.filter { !ids.contains($0.clientMessageId) }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if let e = messages.error, messages.value == nil { ErrorBanner(text: e) }
                        if messages.value?.isEmpty == true && recent.isEmpty && outbox.items.isEmpty {
                            EmptyState(symbol: "bubble.left.and.text.bubble.right", title: "Say anything", detail: "Type, send a photo, or hold the mic.")
                        }
                        ForEach(all) { m in
                            MessageBubble(text: m.text, mine: m.isOwner, media: m.media, time: m.createdAt, voice: m.channel == "voice")
                        }
                        ForEach(outbox.items) { o in OutgoingBubble(o: o, retry: { send(o) }, discard: { outbox.remove(o.id) }) }
                        if outbox.isSending { TypingDots().frame(maxWidth: .infinity, alignment: .leading) }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.bottom)
                .onChange(of: all.count + outbox.items.count) { withAnimation(.snappy) { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Composer(placeholder: "Message Jarvis", draftKey: "talk", box: box,
                         onTalk: { voiceOpen = true; Task { await voice.startConversation() } }, onSend: { send($0) })
            }
            .navigationTitle("Talk")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { looking = true } label: { Image(systemName: "doc.viewfinder") }.accessibilityLabel("Scan a document and ask")
                }
                ControlButton(show: $showControl)
            }
            .sheet(isPresented: $looking) { LookView() }
            .live(every: 12) { await load() }
            .sheet(isPresented: $voiceOpen, onDismiss: { voice.cancel(); Task { await load() } }) {
                VoiceSheet(voice: voice)
                    .presentationDetents([.medium, .large])
                    .presentationBackground(Theme.surface)
            }
        }
    }

    private func load() async {
        await messages.load()
        // Answered on the server even if this phone never heard back.
        let ids = Set((messages.value ?? []).map(\.clientMessageId))
        outbox.remove(ids: ids)
        recent.removeAll { ids.contains($0.clientMessageId) }
    }

    private func send(_ o: Outgoing) {
        outbox.sending(o)
        Task {
            do {
                // Reading a photo or a video can take Jarvis a few minutes.
                let r: ChatResult = try await API.shared.postSlow("/api/messages", ChatSendBody(o), as: ChatResult.self, timeout: 300)
                outbox.remove(o.id)
                recent.append(r.owner); recent.append(r.jarvis)
                await load()
            } catch {
                outbox.failed(o.id, error.localizedDescription)
            }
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
        .background(Theme.surface, in: .capsule)
        .onAppear { on = true }
    }
}

/// Voice mode: a circle that breathes with the mic and Jarvis's voice. Tap to talk / interrupt; hold to talk
/// (push-to-talk: speak while holding, release to send). Shows the audio route and the last measured timings.
struct VoiceSheet: View {
    let voice: VoiceSession
    @Environment(\.dismiss) private var dismiss
    @State private var pressStart: Date?
    @State private var holding = false

    var body: some View {
        VStack(spacing: 18) {
            Capsule().frame(width: 40, height: 5).foregroundStyle(Theme.subtle).padding(.top, 8)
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
                Button("Done") { voice.cancel(); dismiss() }.buttonStyle(.quiet)
            }
        }
        .padding(.horizontal, 24).padding(.bottom, 20)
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
            Circle().fill(tint.opacity(0.15)).frame(width: 170, height: 170).scaleEffect(scale * 1.1)
            Circle().fill(tint).frame(width: 150, height: 150).scaleEffect(scale)
            Image(systemName: icon).font(.system(size: 40, weight: .semibold)).foregroundStyle(phase == .idle ? Theme.text : Color.black).symbolEffect(.variableColor.iterative, isActive: phase == .speaking)
        }
        .frame(width: 210, height: 210)
        .animation(.spring(duration: 0.18), value: level)
        .onAppear { withAnimation(.easeInOut(duration: 1.4).repeatForever()) { breathe = true } }
    }

    private var tint: Color {
        switch phase {
        case .listening, .speaking: Theme.text
        case .thinking: Theme.subtle
        case .failed: Theme.urgent
        case .idle: Color(hex: 0x2C2C2E)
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
