import AVKit
import SwiftUI

/// Talk: the conversation with Jarvis. Type, send photos, videos and files, tap or hold the mic to send a voice message, or
/// tap the wave to talk out loud.
struct TalkView: View {
    @State private var log = ChatLog()
    @State private var outbox = Outbox.named("talk")
    @State private var box = AttachmentBox()
    @State private var voice = VoiceSession()
    @State private var voiceOpen = false
    @State private var looking = false
    @Binding var showControl: Bool
    @Environment(\.scenePhase) private var phase

    /// The conversation with a title for each day. A message still being answered shows once, in its place.
    private enum Row: Identifiable {
        case day(Date), message(Message, Outgoing?), outgoing(Outgoing)
        var id: String {
            switch self {
            case .day(let d): "day-\(d.timeIntervalSince1970)"
            case .message(let m, _): m.clientMessageId
            case .outgoing(let o): o.id
            }
        }
    }

    private var rows: [Row] {
        var out: [Row] = []
        var day: Date?
        func title(_ d: Date) { if day.map({ !Calendar.current.isDate($0, inSameDayAs: d) }) ?? true { out.append(.day(d)); day = d } }
        let saved = log.messages ?? []
        let pending = Dictionary(outbox.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for m in saved { title(m.createdAt); out.append(.message(m, pending[m.clientMessageId])) }
        let ids = Set(saved.map(\.clientMessageId))
        for o in outbox.items where !ids.contains(o.id) { title(o.at); out.append(.outgoing(o)) }
        return out
    }

    var body: some View {
        NavigationStack {
            let rows = rows
            ChatScroll(last: rows.last?.id, own: outbox.items.count, keepPlace: log.loadingEarlier) {
                LazyVStack(spacing: 12) {
                    if log.messages == nil {
                        if let e = log.error { ErrorBanner(text: e) } else { ProgressView().padding(40) }
                    }
                    if log.hasMore {
                        Button(log.loadingEarlier ? "Loading…" : "Earlier messages") { Task { await log.earlier() } }
                            .buttonStyle(.quiet).disabled(log.loadingEarlier).accessibilityIdentifier("chat.earlier")
                    }
                    if log.messages?.isEmpty == true && outbox.items.isEmpty {
                        EmptyState(symbol: "bubble.left.and.text.bubble.right", title: "Say anything", detail: "Type, send a photo, or tap the mic.")
                    }
                    ForEach(rows) { row in
                        switch row {
                        case .day(let d): DayTitle(date: d)
                        case .message(let m, let pending):
                            if let r = ChatRules.report(m) {
                                VStack(spacing: 0) {
                                    ReportRow(report: r)
                                    if m.canKnow { KnewThat(id: m.clientMessageId).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16) }
                                }
                            } else {
                                VStack(spacing: 4) {
                                    MessageBubble(text: m.text, mine: m.isOwner, media: m.media, time: m.createdAt, voice: m.channel == "voice")
                                    ForEach(m.isOwner ? [] : ChatRules.links(m.linksJson).filter { $0.ref.hasPrefix("agent:") }, id: \.ref) { l in
                                        NavigationLink { AgentThreadView(threadId: String(l.ref.dropFirst(6))) } label: { Text(l.label) }
                                            .buttonStyle(.quiet).frame(maxWidth: .infinity, alignment: .leading)
                                            .accessibilityIdentifier("chat.fullReport")
                                    }
                                    if m.canKnow { KnewThat(id: m.clientMessageId).frame(maxWidth: .infinity, alignment: .leading) }
                                    if let pending { state(pending) }
                                }
                            }
                        case .outgoing(let o): OutgoingBubble(o: o, retry: { outbox.retry(o.id) }, discard: { outbox.remove(o.id) })
                        }
                    }
                    if outbox.isSending { TypingDots().frame(maxWidth: .infinity, alignment: .leading) }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Composer(placeholder: "Message Jarvis", draftKey: "talk", box: box,
                         onTalk: { voiceOpen = true; Task { await voice.startConversation() } }, onSend: { outbox.send($0) })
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
            .onAppear { outbox.deliver = deliver; outbox.wake() }
            .onChange(of: phase) { if phase == .active { outbox.wake() } }
            .live(every: 12) { await load() }
            .sheet(isPresented: $voiceOpen, onDismiss: { voice.cancel(); Task { await load() } }) {
                VoiceSheet(voice: voice)
                    .presentationDetents([.medium, .large])
                    .presentationBackground(Theme.surface)
            }
        }
    }

    private func state(_ o: Outgoing) -> some View { SendState(o: o, retry: { outbox.retry(o.id) }, discard: { outbox.remove(o.id) }) }

    private func load() async {
        await log.load()
        // Answered on the server even if this phone never heard back.
        outbox.remove(ids: ChatRules.answered(log.messages ?? []))
    }

    private func deliver(_ o: Outgoing) async throws {
        // Reading a photo or a video can take Jarvis a few minutes.
        let r: ChatResult = try await API.shared.postSlow("/api/messages", ChatSendBody(o), as: ChatResult.self, timeout: 300)
        log.add([r.owner, r.jarvis])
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
