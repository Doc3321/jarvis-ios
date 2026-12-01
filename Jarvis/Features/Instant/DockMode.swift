import AVFoundation
import Observation
import SoundAnalysis
import SwiftUI

/// Dock mode: a calm bedside / desk screen (big clock, next alarm, what needs you). Two claps (or a snap-snap) wakes
/// Jarvis into voice mode. Uses Apple's built-in sound classifier on the phone; nothing is recorded or sent while waiting.
/// iOS only lets an app listen while it's on screen, so this works with the phone docked and the app open.
@MainActor @Observable
final class ClapDetector: NSObject {
    private(set) var listening = false
    private(set) var lastHeard: String?
    var onDoubleClap: (() -> Void)?

    private let engine = AVAudioEngine()
    private var analyzer: SNAudioStreamAnalyzer?
    private let queue = DispatchQueue(label: "jarvis.claps")
    private var claps: [Date] = []

    func start() {
        guard !listening else { return }
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .defaultToSpeaker])
            try s.setActive(true)
            let format = engine.inputNode.outputFormat(forBus: 0)
            let analyzer = SNAudioStreamAnalyzer(format: format)
            let req = try SNClassifySoundRequest(classifierIdentifier: .version1)
            req.windowDuration = CMTimeMakeWithSeconds(0.5, preferredTimescale: 48_000)
            req.overlapFactor = 0.5
            try analyzer.add(req, withObserver: self)
            self.analyzer = analyzer
            engine.inputNode.removeTap(onBus: 0)
            engine.inputNode.installTap(onBus: 0, bufferSize: 8192, format: format) { [queue] buf, when in
                queue.async { analyzer.analyze(buf, atAudioFramePosition: when.sampleTime) }
            }
            engine.prepare()
            try engine.start()
            listening = true
        } catch {
            lastHeard = "Mic unavailable: \(error.localizedDescription)"
        }
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        analyzer?.removeAllRequests()
        analyzer = nil
        listening = false
    }

    fileprivate func heard(_ label: String) {
        let now = Date()
        claps = claps.filter { now.timeIntervalSince($0) < 1.6 } + [now]
        lastHeard = label
        // Two separate claps within 1.6 s (windows overlap, so ignore hits closer than 0.25 s).
        if claps.count >= 2, let first = claps.first, now.timeIntervalSince(first) > 0.25 {
            claps.removeAll()
            onDoubleClap?()
        }
    }
}

extension ClapDetector: SNResultsObserving {
    nonisolated func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let r = result as? SNClassificationResult else { return }
        let hit = r.classifications.first { ["clapping", "finger_snapping", "applause"].contains($0.identifier) && $0.confidence > 0.6 }
        if let hit { let id = hit.identifier; Task { @MainActor in self.heard(id) } }
    }
}

struct DockModeView: View {
    @State private var detector = ClapDetector()
    @State private var voice = VoiceSession()
    @State private var inbox = Resource<Today>("/api/today")
    @State private var now = Date()
    @State private var talking = false
    @Environment(\.dismiss) private var dismiss
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 10) {
                Spacer()
                Text(now.formatted(.dateTime.hour().minute()))
                    .font(.system(size: 96, weight: .thin, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
                Text(now.formatted(.dateTime.weekday(.wide).day().month(.wide))).font(.title3).foregroundStyle(.white.opacity(0.5))
                if let a = AlarmStore.shared.alarms.first(where: \.enabled) {
                    Label("\(a.timeText) · \(a.mission.title)", systemImage: "alarm").foregroundStyle(.white.opacity(0.5)).padding(.top, 6)
                }
                if let n = inbox.value?.decisions.count, n > 0 {
                    Label("\(n) need\(n == 1 ? "s" : "") you", systemImage: "tray.full").foregroundStyle(Theme.waiting).padding(.top, 4)
                }
                Spacer()
                if talking {
                    VoiceSheet(voice: voice).frame(maxHeight: 420)
                } else {
                    Label(detector.listening ? "Clap twice to talk" : "Tap to talk", systemImage: "hands.clap")
                        .font(.headline).foregroundStyle(.white.opacity(0.7))
                        .padding(.horizontal, 18).padding(.vertical, 12)
                        .glassEffect(.regular, in: .capsule)
                        .onTapGesture { wake() }
                }
                Button("Exit dock mode") { dismiss() }.font(.footnote).foregroundStyle(.white.opacity(0.4)).padding(.top, 8)
            }
            .padding(24)
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onReceive(tick) { now = $0 }
        .live(inbox, every: 60)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            UIScreen.main.brightness = max(0.15, UIScreen.main.brightness * 0.5)
            detector.onDoubleClap = { wake() }
            if !Config.demo { detector.start() }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            detector.stop()
            voice.cancel()
        }
        .onChange(of: voice.phase) {
            // Back to waiting for claps once the conversation ends.
            if voice.phase == .idle && talking { talking = false; detector.start() }
        }
    }

    private func wake() {
        guard !talking else { return }
        detector.stop()
        talking = true
        voice.handsFree = false
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task { await voice.startConversation() }
    }
}
