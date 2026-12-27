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
    var error: String?          // nil = sending now
}

struct ChatSendBody: Encodable, Sendable {
    let clientMessageId: String
    let text: String
    let mediaIds: [String]
    init(_ o: Outgoing) { clientMessageId = o.id; text = o.text; mediaIds = o.media.map(\.id) }
}

/// Messages that haven't arrived yet, kept on the phone: closing the app or losing the network never loses one.
@MainActor @Observable
final class Outbox {
    private(set) var items: [Outgoing] = []
    private let key: String

    init(_ name: String) {
        key = "outbox-\(name)"
        guard !Config.demo, let d = Config.shared.data(forKey: key), let saved = try? JSONDecoder().decode([Outgoing].self, from: d) else { return }
        items = saved.map { var o = $0; o.error = o.error ?? "The app closed before this was answered."; return o }
    }

    func sending(_ o: Outgoing) {
        var o = o; o.error = nil
        if let i = items.firstIndex(where: { $0.id == o.id }) { items[i] = o } else { items.append(o) }
        save()
    }
    func failed(_ id: String, _ why: String) { if let i = items.firstIndex(where: { $0.id == id }) { items[i].error = why; save() } }
    func remove(_ id: String) { items.removeAll { $0.id == id }; save() }
    func remove(ids: Set<String>) { if items.contains(where: { ids.contains($0.id) }) { items.removeAll { ids.contains($0.id) }; save() } }
    var isSending: Bool { items.contains { $0.error == nil } }

    private func save() {
        if items.isEmpty { Config.shared.removeObject(forKey: key) } else { Config.shared.set(try? JSONEncoder().encode(items), forKey: key) }
    }
}

/// The one message bar: text, photos, videos, files, hold-to-record voice and (in Talk) the voice conversation.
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
    @State private var cancelling = false
    @State private var sendWhenReady = false
    @FocusState private var focused: Bool

    private var hasContent: Bool { !text.trimmed.isEmpty || !(box?.isEmpty ?? true) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let box { AttachmentChips(box: box) }
            if sendWhenReady { Text("Sends when the upload finishes.").font(.footnote).foregroundStyle(Theme.muted) }
            HStack(alignment: .bottom, spacing: 8) {
                if recorder.recording { recordingBar } else {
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
        .onAppear { if let k = draftKey, text.isEmpty, let d = Config.shared.string(forKey: "draft-\(k)") { text = d } }
        .onChange(of: text) { if let k = draftKey { if text.isEmpty { Config.shared.removeObject(forKey: "draft-\(k)") } else { Config.shared.set(text, forKey: "draft-\(k)") } } }
        .onChange(of: box?.items) {
            guard sendWhenReady, let box else { return }
            if box.failed || (box.isEmpty && text.trimmed.isEmpty) { sendWhenReady = false } else if box.ready { send() }
        }
        .onChange(of: touching) {
            // iOS took the touch away (a permission question, a call): onEnded never comes, so nothing may be sent.
            guard !touching else { return }
            Task { if pressed && !touching { pressed = false; cancelling = false; finishRecording(keep: false) } }
        }
        .onDisappear { if recorder.recording { _ = recorder.finish(keep: false) } }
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
            if box != nil {
                Image(systemName: "mic").font(.body.weight(.semibold))
                    .foregroundStyle(recorder.recording ? Color.black : Theme.text)
                    .frame(width: 44, height: 44)
                    .background(recorder.recording ? Theme.text : Theme.raised, in: .circle)
                    .scaleEffect(recorder.recording ? 1.2 : 1)
                    .contentShape(.circle)
                    .gesture(hold)
                    .accessibilityElement()
                    .accessibilityLabel(recorder.recording ? "Send the recording" : "Record a voice message")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { if recorder.recording { finishRecording(keep: true) } else { startRecording() } }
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
        HStack(spacing: 12) {
            Circle().fill(Theme.urgent).frame(width: 8, height: 8)
            Text(Duration.seconds(recorder.seconds).formatted(.time(pattern: .minuteSecond))).monospacedDigit()
            Spacer()
            Text(cancelling ? "Let go to delete" : "Slide left to cancel").font(.footnote).foregroundStyle(cancelling ? Theme.urgent : Theme.muted)
        }
        .padding(.horizontal, 16).frame(minHeight: 44)
        .background(Theme.raised, in: .capsule)
    }

    private var hold: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($touching) { _, t, _ in t = true }
            .onChanged { v in
                if !pressed { pressed = true; cancelling = false; startRecording() }
                cancelling = v.translation.width < -80
            }
            .onEnded { _ in
                pressed = false
                finishRecording(keep: !cancelling)
                cancelling = false
            }
    }

    private func startRecording() {
        focused = false
        Task {
            if let problem = await recorder.start() { Toaster.shared.show(problem, error: true) }
        }
    }

    private func finishRecording(keep: Bool) {
        let seconds = recorder.seconds
        guard let url = recorder.finish(keep: keep) else {
            if keep && seconds < VoiceRecorder.shortest { Toaster.shared.show("Hold to record, let go to send.") }
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        box?.add(file: url, name: "voice.m4a", removeSource: true)
        sendWhenReady = true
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

/// Hold to record: AAC in an .m4a file, mono, straight to disk.
@MainActor @Observable
final class VoiceRecorder {
    private(set) var recording = false
    private(set) var seconds = 0.0
    static let shortest = 0.6
    private var recorder: AVAudioRecorder?
    private var ticker: Task<Void, Never>?
    private var wanted = false

    /// Returns a sentence for the owner when it can't record.
    func start() async -> String? {
        wanted = true
        seconds = 0
        guard await AVAudioApplication.requestRecordPermission() else { wanted = false; return "Allow the microphone for Jarvis in Settings." }
        guard wanted, !recording else { return nil }          // let go while iOS was asking
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try s.setActive(true)
            let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).m4a")
            let r = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000])
            guard r.record() else { return "The microphone is busy right now." }
            recorder = r
            recording = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            ticker = Task { while !Task.isCancelled { seconds = r.currentTime; try? await Task.sleep(for: .milliseconds(200)) } }
            return nil
        } catch { return "Couldn't record: \(error.localizedDescription)" }
    }

    func finish(keep: Bool) -> URL? {
        wanted = false
        ticker?.cancel(); ticker = nil
        guard let r = recorder else { return nil }
        seconds = r.currentTime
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

/// One message, his or Jarvis's: files first, then the words. Tapping a photo or a video opens it full screen.
struct MessageBubble: View {
    let text: String
    let mine: Bool
    var media: [MediaRef] = []
    var time: Date? = nil
    var voice = false
    var failed = false
    @State private var expanded = false

    private var shown: String { !media.isEmpty && (text == "(attached files)") ? "" : text }

    var body: some View {
        let long = shown.count > 1200
        HStack(spacing: 0) {
            if mine { Spacer(minLength: 48) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
                ForEach(media) { MediaView(ref: $0) }
                if !shown.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(long && !expanded ? String(shown.prefix(900)) + "…" : shown).textSelection(.enabled)
                        if long { Button(expanded ? "Show less" : "Show more") { withAnimation { expanded.toggle() } }.font(.footnote.weight(.semibold)) }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .foregroundStyle(failed ? Theme.urgent : Theme.text)
                    .background(mine ? Color(hex: 0x2C2C2E) : Theme.surface, in: .rect(cornerRadius: Theme.bubble, style: .continuous))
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

/// A message still on its way: sending, or not sent with a way to try again.
struct OutgoingBubble: View {
    let o: Outgoing
    let retry: () -> Void
    let discard: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            MessageBubble(text: o.text, mine: true, media: o.media).opacity(o.error == nil ? 0.7 : 1)
            if let e = o.error {
                Text("No answer yet. \(e)").font(.footnote).foregroundStyle(Theme.urgent).multilineTextAlignment(.trailing)
                HStack(spacing: 8) {
                    Button("Delete", role: .destructive, action: discard).buttonStyle(.quiet)
                    Button("Send again", action: retry).buttonStyle(.pill).accessibilityIdentifier("outgoing.retry")
                }
            }
        }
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
