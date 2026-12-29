import AVFoundation
import Observation
import QuickLook
import SwiftUI

/// A message on its way to Jarvis. Its id never changes, so sending it again can't create a second message.
struct Outgoing: Codable, Sendable, Hashable, Identifiable {
    let id: String              // clientMessageId
    let text: String
    let media: [MediaRef]
    let at: Date
    var phase = SendPhase.sending
    var attempts = 0
    var why: String?            // what the server said when it refused

    init(id: String, text: String, media: [MediaRef], at: Date) { self.id = id; self.text = text; self.media = media; self.at = at }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        text = try c.decode(String.self, forKey: .text)
        media = try c.decode([MediaRef].self, forKey: .media)
        at = try c.decode(Date.self, forKey: .at)
        // Written by an older version of the app: without a phase, so it is simply sent again.
        phase = try c.decodeIfPresent(SendPhase.self, forKey: .phase) ?? .waiting
        attempts = try c.decodeIfPresent(Int.self, forKey: .attempts) ?? 0
        why = try c.decodeIfPresent(String.self, forKey: .why)
    }
}

struct ChatSendBody: Encodable, Sendable {
    let clientMessageId: String
    let text: String
    let mediaIds: [String]
    init(_ o: Outgoing) { clientMessageId = o.id; text = o.text; mediaIds = o.media.map(\.id) }
}

/// Messages that aren't answered yet, kept on the phone. Whatever doesn't get through (offline, Jarvis restarting, the app
/// closed) is sent again by itself with growing pauses, and at once when the app comes back. One outbox per conversation
/// for the whole app, so leaving a screen and returning never sends twice.
@MainActor @Observable
final class Outbox {
    private(set) var items: [Outgoing] = []
    @ObservationIgnored var deliver: ((Outgoing) async throws -> Void)?
    @ObservationIgnored private var running: Set<String> = []
    @ObservationIgnored private var timers: [String: Task<Void, Never>] = [:]
    private let key: String
    private static var open: [String: Outbox] = [:]

    static func named(_ name: String) -> Outbox {
        if let o = open[name] { return o }
        let o = Outbox(name)
        open[name] = o
        return o
    }

    private init(_ name: String) {
        key = "outbox-\(name)"
        guard !Config.demo, let d = Config.shared.data(forKey: key), let saved = try? JSONDecoder().decode([Outgoing].self, from: d) else { return }
        items = saved.map { var o = $0; if o.phase == .sending { o.phase = .waiting }; return o }
    }

    var isSending: Bool { items.contains { $0.phase == .sending } }

    func send(_ o: Outgoing) {
        guard !items.contains(where: { $0.id == o.id }) else { return }
        items.append(o)
        save()
        run(o.id)
    }

    /// "Send again" on a refused message.
    func retry(_ id: String) {
        update(id) { $0.attempts = 0; $0.phase = .waiting }
        run(id)
    }

    /// The app is back, or the screen opened: everything that waits goes now.
    func wake() { for o in items where o.phase == .waiting { run(o.id) } }

    func remove(_ id: String) { remove(ids: [id]) }
    func remove(ids: Set<String>) {
        guard items.contains(where: { ids.contains($0.id) }) else { return }
        items.removeAll { ids.contains($0.id) }
        for id in ids { timers.removeValue(forKey: id)?.cancel() }
        save()
    }

    private func run(_ id: String) {
        guard let deliver, !running.contains(id), let o = items.first(where: { $0.id == id }) else { return }
        running.insert(id)
        timers.removeValue(forKey: id)?.cancel()
        update(id) { $0.phase = .sending; $0.why = nil }
        Task {
            // Leaving the app right after "send" still gets the message out.
            var pass = UIBackgroundTaskIdentifier.invalid
            pass = UIApplication.shared.beginBackgroundTask { UIApplication.shared.endBackgroundTask(pass); pass = .invalid }
            defer { if pass != .invalid { UIApplication.shared.endBackgroundTask(pass) } }
            do {
                try await deliver(o)
                running.remove(id)
                remove(id)
            } catch {
                running.remove(id)
                let api = error as? APIError
                let attempts = o.attempts + 1
                // "Still answering" is not a refusal: the answer is on its way.
                let phase = api?.code == "busy" ? SendPhase.waiting : ChatRules.afterFailure(status: api?.status, attempts: attempts)
                update(id) { $0.attempts = attempts; $0.phase = phase; $0.why = error.localizedDescription }
                guard phase == .waiting else { return }
                timers[id] = Task { try? await Task.sleep(for: .seconds(ChatRules.retryDelay(attempts))); if !Task.isCancelled { run(id) } }
            }
        }
    }

    private func update(_ id: String, _ change: (inout Outgoing) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
        save()
    }

    private func save() {
        guard !Config.demo else { return }
        if items.isEmpty { Config.shared.removeObject(forKey: key) } else { Config.shared.set(try? JSONEncoder().encode(items), forKey: key) }
    }
}

/// The one message bar: text, photos, videos, files, voice messages and (in Talk) the voice conversation.
/// The draft is saved as he types. Without a `box` it is text only.
struct Composer: View {
    let placeholder: String
    var draftKey: String? = nil
    var box: AttachmentBox? = nil
    var disabled = false
    var onTalk: (() -> Void)? = nil
    let onSend: (Outgoing) -> Void

    @State private var text = ""
    @State private var source: AttachSource?
    @State private var recorder = VoiceRecorder()
    @State private var pressed = false
    @GestureState private var touching = false
    @State private var pressedAt = Date.distantPast
    @State private var cancelling = false
    @State private var locked = false        // records without a finger on the button
    @State private var sendWhenReady = false
    @FocusState private var focused: Bool

    private var hasContent: Bool { !text.trimmed.isEmpty || !(box?.isEmpty ?? true) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let box { AttachmentChips(box: box) }
            if recorder.recording && !recorder.words.isEmpty {
                Text(recorder.words.count > 220 ? "…" + recorder.words.suffix(220) : recorder.words)
                    .font(.callout).foregroundStyle(Theme.muted).lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.layoutDirection, ChatRules.isRTL(recorder.words) ? .rightToLeft : .leftToRight)
                    .accessibilityHidden(true)
            }
            if sendWhenReady { Text("Sends when the upload finishes.").font(.footnote).foregroundStyle(Theme.muted) }
            HStack(alignment: .bottom, spacing: 8) {
                if recorder.recording { recordingBar.transition(.opacity) } else {
                    if box != nil {
                        AttachMenu(source: $source) {
                            Image(systemName: "plus").font(.body.weight(.semibold)).foregroundStyle(Theme.text)
                                .frame(width: 44, height: 44).background(Theme.raised, in: .circle)
                        }
                    }
                    TextField(placeholder, text: $text, axis: .vertical)
                        .lineLimit(1...6)
                        .focused($focused)
                        .padding(.horizontal, 16).padding(.vertical, 11)
                        .background(Theme.raised, in: .rect(cornerRadius: 22, style: .continuous))
                        .accessibilityIdentifier("composer.input")
                }
                trailing
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Theme.ground)
        .modifier(OptionalPickers(box: box, source: $source))
        .animation(.snappy(duration: 0.2), value: hasContent)
        .animation(.snappy(duration: 0.2), value: recorder.recording)
        .animation(.snappy(duration: 0.2), value: locked)
        .onAppear { if let k = draftKey, text.isEmpty, let d = Config.shared.string(forKey: "draft-\(k)") { text = d } }
        .onChange(of: text) { if let k = draftKey { if text.isEmpty { Config.shared.removeObject(forKey: "draft-\(k)") } else { Config.shared.set(text, forKey: "draft-\(k)") } } }
        .onChange(of: box?.items) {
            guard sendWhenReady, let box else { return }
            if box.failed || (box.isEmpty && text.trimmed.isEmpty) { sendWhenReady = false } else if box.ready && !disabled { send() }
        }
        .onChange(of: disabled) { if !disabled, sendWhenReady, box?.ready == true { send() } }
        .onChange(of: touching) {
            // iOS took the touch away (a permission question, a call) or he slid up to lock: onEnded never comes. Nothing is
            // sent and nothing is lost: it goes on without the finger, with Delete and Send in view.
            guard !touching else { return }
            Task { if pressed && !touching { pressed = false; cancelling = false; locked = true } }
        }
        .onDisappear { if recorder.recording { keepForLater() } }
    }

    @ViewBuilder private var trailing: some View {
        if hasContent && !recorder.recording {
            Button { send() } label: {
                if sendWhenReady { ProgressView().tint(.black) } else { Image(systemName: "arrow.up") }
            }
            .buttonStyle(.round)
            .disabled(disabled || sendWhenReady || box?.failed == true)
            .accessibilityLabel("Send")
            .accessibilityIdentifier("composer.send")
        } else {
            if recorder.recording && locked {
                Button { finishRecording(keep: true) } label: { Image(systemName: "arrow.up") }
                    .buttonStyle(.round)
                    .accessibilityLabel("Send the recording")
                    .accessibilityIdentifier("composer.record.send")
            } else if box != nil {
                Image(systemName: "mic").font(.body.weight(.semibold))
                    .foregroundStyle(recorder.recording ? Color.black : Theme.text)
                    .frame(width: 44, height: 44)
                    .background(recorder.recording ? Theme.text : Theme.raised, in: .circle)
                    .scaleEffect(recorder.recording ? 1.2 : 1)
                    .overlay(alignment: .top) {
                        if recorder.recording {
                            Image(systemName: "lock").font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
                                .frame(width: 36, height: 36).background(Theme.raised, in: .circle)
                                .offset(y: -56).transition(.opacity).accessibilityHidden(true)
                        }
                    }
                    .contentShape(.circle)
                    .gesture(press)
                    .accessibilityElement()
                    .accessibilityLabel("Record a voice message")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { locked = true; startRecording() }
                    .accessibilityIdentifier("composer.record")
            }
            if let onTalk, !recorder.recording {
                Button(action: onTalk) { Image(systemName: "waveform") }
                    .buttonStyle(.round)
                    .accessibilityLabel("Talk out loud")
                    .accessibilityIdentifier("talk.voice")
            }
        }
    }

    private var recordingBar: some View {
        HStack(spacing: 8) {
            if locked {
                Button { finishRecording(keep: false) } label: {
                    Image(systemName: "trash").font(.body.weight(.semibold)).foregroundStyle(Theme.text)
                        .frame(width: 44, height: 44).background(Theme.raised, in: .circle)
                }
                .accessibilityLabel("Delete the recording")
                .accessibilityIdentifier("composer.record.delete")
            }
            HStack(spacing: 12) {
                Circle().fill(Theme.urgent).frame(width: 8, height: 8)
                Text(Duration.seconds(recorder.seconds).formatted(.time(pattern: .minuteSecond))).monospacedDigit()
                    .accessibilityIdentifier("composer.record.time")
                if locked {
                    VoiceLevels(levels: recorder.levels)
                } else {
                    Spacer(minLength: 0)
                    Text(cancelling ? "Let go to delete" : "Slide left to cancel").font(.footnote).lineLimit(1)
                        .foregroundStyle(cancelling ? Theme.urgent : Theme.muted)
                }
            }
            .padding(.horizontal, 16).frame(minHeight: 44)
            .background(Theme.raised, in: .capsule)
        }
    }

    /// One tap records hands-free until he sends or deletes. Holding records while held: let go to send, slide left to
    /// cancel, slide up to lock.
    private var press: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($touching) { _, t, _ in t = true }
            .onChanged { v in
                if !pressed { pressed = true; pressedAt = v.time; cancelling = false; locked = false; startRecording() }
                if v.translation.height < -60 && recorder.recording {
                    pressed = false; cancelling = false; locked = true
                    UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                    return
                }
                cancelling = v.translation.width < -80
            }
            .onEnded { v in
                guard pressed else { return }
                pressed = false
                // The finger's own times: on a busy phone the end arrives late, and a tap must not count as a hold and send.
                let tap = v.time.timeIntervalSince(pressedAt) < VoiceRecorder.shortest
                if cancelling { finishRecording(keep: false) }
                else if tap || recorder.elapsed < VoiceRecorder.shortest { locked = true }      // a tap, or iOS is still asking
                else { finishRecording(keep: true) }
                cancelling = false
            }
    }

    private func startRecording() {
        focused = false
        Task {
            if let problem = await recorder.start() { locked = false; Toaster.shared.show(problem, error: true) }
        }
    }

    private func finishRecording(keep: Bool) {
        locked = false
        guard let url = recorder.finish(keep: keep) else {
            if keep { Toaster.shared.show("That was too short to send.") }
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if attach(url) { sendWhenReady = true }
    }

    /// He left the screen while recording: the recording waits on the message bar, unsent.
    private func keepForLater() {
        locked = false; pressed = false
        if let url = recorder.finish(keep: true) { _ = attach(url) }
    }

    private func attach(_ url: URL) -> Bool {
        guard let box else { return false }
        if box.add(file: url, name: "voice.m4a", removeSource: true) { return true }
        // No room next to the files already there: say so instead of waiting for an upload that never starts.
        try? FileManager.default.removeItem(at: url)
        Toaster.shared.show("At most \(AttachmentBox.limit) files on one message. Send these first.", error: true)
        return false
    }

    private func send() {
        guard hasContent, !disabled else { return }
        if let box, !box.ready { sendWhenReady = !box.failed; return }
        sendWhenReady = false
        let t = text.trimmed
        let media = box?.take() ?? []
        text = ""
        onSend(Outgoing(id: clientId(), text: t, media: media, at: Date()))
    }
}

private struct OptionalPickers: ViewModifier {
    let box: AttachmentBox?
    @Binding var source: AttachSource?
    func body(content: Content) -> some View {
        if let box { content.modifier(AttachPickers(box: box, source: $source)) } else { content }
    }
}

/// How loud the last moments were, newest on the right.
private struct VoiceLevels: View {
    let levels: [Double]
    var body: some View {
        GeometryReader { g in
            HStack(alignment: .center, spacing: 3) {
                ForEach(Array(levels.suffix(max(1, Int(g.size.width / 6))).enumerated()), id: \.offset) { _, v in
                    Capsule().fill(Theme.text).frame(width: 3, height: 3 + 21 * v)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        }
        .frame(height: 24)
        .accessibilityHidden(true)
    }
}

/// Records a voice message: AAC in an .m4a file, mono, straight to disk. An .m4a can't be read before it is finished, so a
/// second, small recording (.aac) runs beside it only to show his words while he speaks. Without it nothing else changes.
@MainActor @Observable
final class VoiceRecorder {
    private(set) var recording = false
    private(set) var seconds = 0.0
    private(set) var levels: [Double] = []
    var elapsed: Double { recorder?.currentTime ?? 0 }
    static let shortest = 0.6
    /// What he is saying, roughly: for the eye only. The finished recording is what gets sent and transcribed.
    private(set) var words = ""
    private var recorder: AVAudioRecorder?
    private var draft: AVAudioRecorder?
    private var follower: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var wanted = false

    /// Returns a sentence for the owner when it can't record.
    func start() async -> String? {
        wanted = true
        seconds = 0
        levels = []
        guard await AVAudioApplication.requestRecordPermission() else { wanted = false; return "Allow the microphone for Jarvis in Settings." }
        guard wanted, !recording else { return nil }          // let go while iOS was asking
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try s.setActive(true)
            let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).m4a")
            let r = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000])
            r.isMeteringEnabled = true
            guard r.record() else { return "The microphone is busy right now." }
            recorder = r
            recording = true
            showWords()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            ticker = Task {
                while !Task.isCancelled {
                    seconds = max(seconds, r.currentTime)
                    r.updateMeters()
                    levels = (levels + [Self.level(r.averagePower(forChannel: 0))]).suffix(80)
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            return nil
        } catch { return "Couldn't record: \(error.localizedDescription)" }
    }

    private struct Words: Decodable, Sendable { let text: String; let settled: Bool; let until: Double }

    /// Asks again and again for the words so far. What came before a pause stays; only the piece after it is asked for again.
    private func showWords() {
        words = ""
        let url = FileManager.default.temporaryDirectory.appending(path: "words-\(UUID().uuidString).aac")
        guard !Config.demo, let d = try? AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000]),
              d.record() else { try? FileManager.default.removeItem(at: url); return }
        draft = d
        follower = Task {
            var done = "", from = 0.0, nothing = 0
            while !Task.isCancelled, nothing < 4 {
                try? await Task.sleep(for: .milliseconds(nothing == 0 ? 600 : 1800))
                guard !Task.isCancelled, let data = try? Data(contentsOf: url), !data.isEmpty else { nothing += 1; continue }
                if data.count > 2_900_000 { return }          // the server refuses more than 3 MB
                var req = API.shared.request("POST", "/api/voice/draft?from=\(from)")
                req.setValue("audio/aac", forHTTPHeaderField: "Content-Type")
                req.httpBody = data
                req.timeoutInterval = 10
                guard let answer = try? await API.shared.send(req), let w = try? API.decoder.decode(Words.self, from: answer) else { nothing += 1; continue }
                guard !Task.isCancelled else { return }
                nothing = 0
                let all = (done + " " + w.text).trimmed
                if !all.isEmpty { words = all }
                if w.settled { done = all; from = w.until }
            }
        }
    }

    private func hideWords() {
        follower?.cancel(); follower = nil
        if let d = draft { d.stop(); try? FileManager.default.removeItem(at: d.url) }
        draft = nil
        words = ""
    }

    /// Decibels (-50 is a quiet room, 0 the loudest) as 0...1.
    nonisolated static func level(_ db: Float) -> Double { Double(min(1, max(0, (db + 50) / 45))) }

    func finish(keep: Bool) -> URL? {
        wanted = false
        ticker?.cancel(); ticker = nil
        hideWords()
        guard let r = recorder else { return nil }
        seconds = max(seconds, r.currentTime)        // zero once a call has stopped the recorder
        r.stop()
        recorder = nil
        recording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if keep && seconds >= Self.shortest { return r.url }
        try? FileManager.default.removeItem(at: r.url)
        return nil
    }
}

// MARK: Showing messages

/// One message, his or Jarvis's: files first, then the words. Tapping a photo or a video opens it full screen; holding the
/// words copies exactly them.
struct MessageBubble: View {
    let text: String
    let mine: Bool
    var media: [MediaRef] = []
    var time: Date? = nil
    var voice = false
    var failed = false
    @State private var expanded = false

    private var shown: String { ChatRules.shownText(text, hasMedia: !media.isEmpty) }

    var body: some View {
        let long = shown.count > 1200
        HStack(spacing: 0) {
            if mine { Spacer(minLength: 48) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
                ForEach(media) { MediaView(ref: $0) }
                if !shown.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        RichText(text: long && !expanded ? String(shown.prefix(900)) + "…" : shown, markdown: !mine)
                        if long { Button(expanded ? "Show less" : "Show more") { withAnimation { expanded.toggle() } }.font(.footnote.weight(.semibold)).frame(minHeight: 32) }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .foregroundStyle(failed ? Theme.urgent : Theme.text)
                    .background(mine ? Color(hex: 0x2C2C2E) : Theme.surface, in: .rect(cornerRadius: Theme.bubble, style: .continuous))
                    .contentShape(.contextMenuPreview, .rect(cornerRadius: Theme.bubble, style: .continuous))
                    .copyable(shown)
                }
                if let time {
                    HStack(spacing: 4) { if voice { Image(systemName: "waveform") }; Text(time.clock) }
                        .font(.caption2).foregroundStyle(Theme.subtle)
                }
            }
            if !mine { Spacer(minLength: 48) }
        }
    }
}

/// A message still on its way.
struct OutgoingBubble: View {
    let o: Outgoing
    let retry: () -> Void
    let discard: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            MessageBubble(text: o.text, mine: true, media: o.media).opacity(o.phase == .sending ? 1 : 0.7)
            SendState(o: o, retry: retry, discard: discard)
        }
    }
}

/// Under a message that isn't through: it waits calmly and goes by itself, or the server refused it and says why.
struct SendState: View {
    let o: Outgoing
    let retry: () -> Void
    let discard: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            switch o.phase {
            case .sending: EmptyView()
            case .waiting: Text("Waiting for a connection. It sends by itself.").foregroundStyle(Theme.muted).accessibilityIdentifier("outgoing.waiting")
            case .failed:
                Text("Not sent. \(o.why ?? "")").foregroundStyle(Theme.urgent).multilineTextAlignment(.trailing)
                HStack(spacing: 8) {
                    Button("Delete", role: .destructive, action: discard).buttonStyle(.quiet)
                    Button("Send again", action: retry).buttonStyle(.pill).accessibilityIdentifier("outgoing.retry")
                }
            }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

struct MediaView: View {
    let ref: MediaRef
    @State private var local: URL?
    @State private var preview: URL?
    @State private var busy = false
    @State private var problem = false

    var body: some View {
        Group {
            switch ref.kind {
            case .audio: AudioRow(ref: ref)
            case .image:
                tile { if let local { FileThumbnail(url: local, maxPixels: 900) } }
                    .task(id: ref) { await fetch() }
            case .video:
                tile { Image(systemName: "play.fill").font(.title).foregroundStyle(Theme.text) }
            case .file:
                tile {
                    VStack(spacing: 8) {
                        Image(systemName: "doc.text").font(.title).foregroundStyle(Theme.text)
                        Text(ref.name).font(.footnote).foregroundStyle(Theme.muted).lineLimit(2).multilineTextAlignment(.center)
                    }
                    .padding(12)
                }
            }
        }
        .quickLookPreview($preview)
    }

    private func tile<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        ZStack {
            Theme.raised
            content()
            if busy { ProgressView() }
            if problem { Label("Tap to load", systemImage: "arrow.clockwise").font(.footnote).foregroundStyle(Theme.muted) }
        }
        .frame(width: 220, height: ref.kind == .image ? 220 : 140)
        .clipShape(.rect(cornerRadius: Theme.bubble, style: .continuous))
        .contentShape(.rect)
        .onTapGesture { Task { await fetch(); preview = local } }
        .accessibilityElement()
        .accessibilityLabel(ref.kind == .image ? "Photo" : ref.kind == .file ? "Document, \(ref.name)" : "Video")
        .accessibilityAddTraits(.isButton)
    }

    private func fetch() async {
        guard local == nil, !busy else { return }
        busy = true; problem = false
        do { local = try await MediaFiles.local(ref) } catch { problem = !(error is CancellationError) }
        busy = false
    }
}

/// A voice message or recording: play, pause.
private struct AudioRow: View {
    let ref: MediaRef
    @State private var player: AVAudioPlayer?
    @State private var playing = false
    @State private var busy = false

    var body: some View {
        Button { Task { await toggle() } } label: {
            HStack(spacing: 12) {
                if busy { ProgressView().frame(width: 24) } else { Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 24) }
                Image(systemName: "waveform").foregroundStyle(Theme.muted)
                Text(player.map { Duration.seconds($0.duration).formatted(.time(pattern: .minuteSecond)) } ?? "Voice").font(.subheadline).monospacedDigit()
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 16).frame(minHeight: 48)
            .background(Color(hex: 0x2C2C2E), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playing ? "Pause the recording" : "Play the recording")
        .task(id: playing) {
            while playing, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                if player?.isPlaying != true { playing = false }
            }
        }
        .onDisappear { player?.stop(); playing = false }
    }

    private func toggle() async {
        if playing { player?.pause(); playing = false; return }
        if player == nil {
            busy = true
            defer { busy = false }
            do { player = try AVAudioPlayer(contentsOf: try await MediaFiles.local(ref)) } catch { Toaster.shared.show("Couldn't play it: \(error.localizedDescription)", error: true); return }
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        playing = player?.play() ?? false
    }
}

/// Text only, for places that can't take files (agent replies, the group, AI chats). The screen owns the text.
struct TextBar: View {
    let placeholder: String
    @Binding var text: String
    var disabled = false
    let send: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(1...6)
                .padding(.horizontal, 16).padding(.vertical, 11)
                .background(Theme.raised, in: .rect(cornerRadius: 22, style: .continuous))
            Button(action: send) { Image(systemName: "arrow.up") }
                .buttonStyle(.round)
                .disabled(disabled || text.trimmed.isEmpty)
                .accessibilityLabel("Send")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Theme.ground)
    }
}
