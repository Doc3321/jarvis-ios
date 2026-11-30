import AVFoundation
import Foundation
import Observation
import Speech

/// Talk mode: listen on-device (Apple speech recognition, English + Hebrew), send the words to POST /api/voice/turn,
/// and play Jarvis's streamed voice (frames: 4-byte big-endian header length, JSON header, PCM16 LE mono).
/// States: idle → listening → thinking → speaking → (listening again in hands-free mode) | idle.
@MainActor @Observable
final class VoiceSession {
    enum Phase: Equatable { case idle, listening, thinking, speaking, failed(String) }

    private(set) var phase: Phase = .idle
    private(set) var heard = ""          // live transcript while listening
    private(set) var replyText = ""      // Jarvis's words as they stream
    private(set) var level: Float = 0    // mic level 0…1 for the orb
    var handsFree = true

    // Two engines on purpose: the microphone's format changes with the audio route and session mode, and reusing one
    // running engine for both listening and Jarvis's voice crashed iOS ("format mismatch") when switching between them.
    private var micEngine = AVAudioEngine()
    private let engine = AVAudioEngine()          // playback only
    private let player = AVAudioPlayerNode()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Timer?
    private var streamTask: Task<Void, Never>?
    private var pendingBuffers = 0
    private var streamEnded = false
    private var playerFormat: AVAudioFormat?
    var onTurnSaved: (() -> Void)?

    init() {
        engine.attach(player)
    }

    // MARK: permissions

    static func authorize() async -> Bool {
        let speech = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
        let mic = await AVAudioApplication.requestRecordPermission()
        return speech && mic
    }

    // MARK: listening

    func start() async {
        guard phase == .idle || phase == .speaking || phase.isFailed else { return }
        stopPlayback()
        guard await Self.authorize() else { phase = .failed("Allow the microphone and speech recognition in Settings."); return }
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            try s.setActive(true)
            try beginRecognition()
            phase = .listening
            heard = ""
            replyText = ""
        } catch {
            phase = .failed("Microphone: \(error.localizedDescription)")
        }
    }

    private func beginRecognition() throws {
        // Hebrew when the phone is set to Hebrew, otherwise English. The server understands both.
        let lang = Locale.preferredLanguages.first?.hasPrefix("he") == true ? "he-IL" : "en-US"
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: lang)) ?? SFSpeechRecognizer()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer?.supportsOnDeviceRecognition == true { req.requiresOnDeviceRecognition = true }
        request = req
        // A fresh microphone engine each time, created after the session is active, so its format matches the hardware.
        if micEngine.isRunning { micEngine.stop() }
        micEngine.inputNode.removeTap(onBus: 0)
        micEngine = AVAudioEngine()
        let input = micEngine.inputNode
        let hw = input.inputFormat(forBus: 0)
        guard hw.sampleRate > 0, hw.channelCount > 0 else {
            throw APIError(status: 0, code: "no_mic", message: "No microphone available right now (another app may be using it).")
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { [weak self] buf, _ in
            req.append(buf)
            let lvl = Self.rms(buf)
            Task { @MainActor in self?.level = lvl }
        }
        micEngine.prepare()
        try micEngine.start()
        task = recognizer?.recognitionTask(with: req) { [weak self] result, error in
            Task { @MainActor in
                guard let self, self.phase == .listening else { return }
                if let result {
                    self.heard = result.bestTranscription.formattedString
                    self.armSilence()
                    if result.isFinal { self.finishListening() }
                } else if error != nil, self.heard.isEmpty {
                    self.armSilence()
                }
            }
        }
    }

    /// 1.1 s of silence after speech ends the turn.
    private func armSilence() {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 1.1, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.finishListening() }
        }
    }

    func finishListening() {
        guard phase == .listening else { return }
        silenceTimer?.invalidate()
        stopRecognition()
        let text = heard.trimmed
        if text.isEmpty { phase = .idle; return }
        send(text)
    }

    private func stopRecognition() {
        micEngine.inputNode.removeTap(onBus: 0)
        if micEngine.isRunning { micEngine.stop() }
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        level = 0
    }

    func cancel() {
        silenceTimer?.invalidate()
        stopRecognition()
        stopPlayback()
        streamTask?.cancel()
        phase = .idle
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: the turn

    func send(_ text: String) {
        phase = .thinking
        replyText = ""
        streamEnded = false
        streamTask?.cancel()
        streamTask = Task { await self.stream(path: "/api/voice/turn", body: ["clientMessageId": clientId(), "text": text]) }
    }

    /// Speaks given text in Jarvis's voice (voice auditions in Control).
    func speak(_ text: String, voice: String? = nil) {
        cancel()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {}
        phase = .thinking
        handsFreeOnce = false
        var body = ["text": text]
        if let voice { body["voice"] = voice }
        streamTask = Task { await self.stream(path: "/api/voice/tts", body: body) }
    }

    private var handsFreeOnce = true

    private func stream(path: String, body: [String: String]) async {
        var req = API.shared.request("POST", path, body: body)
        req.timeoutInterval = 120
        do {
            let (bytes, res) = try await API.shared.session.bytes(for: req)
            let status = (res as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 { NotificationCenter.default.post(name: .jarvisSignedOut, object: nil); throw APIError(status: 401, code: "unauthorized", message: "Sign-in required") }
            guard (200..<300).contains(status) else { throw APIError(status: status, code: "voice", message: status == 503 ? "Jarvis's voice is offline right now" : "Voice error \(status)") }
            var parser = FrameParser()
            var chunk = Data()
            chunk.reserveCapacity(16384)
            for try await b in bytes {
                chunk.append(b)
                if chunk.count < 4096 { continue }
                try handle(parser.feed(chunk)); chunk.removeAll(keepingCapacity: true)
            }
            if !chunk.isEmpty { try handle(parser.feed(chunk)) }
            streamEnded = true
            onTurnSaved?()
            maybeFinished()
        } catch is CancellationError {
        } catch {
            if Task.isCancelled { return }
            phase = .failed(error.localizedDescription)
        }
    }

    private func handle(_ frames: [(FrameHeader, Data)]) throws {
        for (h, pcm) in frames {
            if let err = h.error { throw APIError(status: 0, code: "voice", message: err) }
            if h.type == "text" { replyText += h.delta ?? ""; continue }
            if h.type == "reply" { if let t = h.text, replyText.isEmpty { replyText = t }; continue }
            if h.end == true { streamEnded = true; continue }
            guard let sr = h.sr, !pcm.isEmpty else { continue }
            schedule(pcm, sampleRate: Double(sr))
        }
    }

    private func schedule(_ pcm: Data, sampleRate: Double) {
        let frames = pcm.count / 2
        guard frames > 0, let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
        buf.frameLength = AVAudioFrameCount(frames)
        let out = buf.floatChannelData![0]
        pcm.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0..<frames { out[i] = Float(Int16(littleEndian: s[i])) / 32768 }
        }
        if playerFormat != format {
            engine.disconnectNodeOutput(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            playerFormat = format
        }
        if !engine.isRunning { engine.prepare(); try? engine.start() }
        // Never play on a stopped engine (iOS raises an exception = crash); show the text instead.
        guard engine.isRunning else { phase = .failed("Couldn't play Jarvis's voice (audio unavailable). His answer is in Talk."); return }
        pendingBuffers += 1
        player.scheduleBuffer(buf) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.pendingBuffers -= 1
                self.maybeFinished()
            }
        }
        if !player.isPlaying { player.play() }
        phase = .speaking
    }

    private func maybeFinished() {
        guard streamEnded, pendingBuffers <= 0 else { return }
        if phase == .thinking || phase == .speaking {
            if handsFree && handsFreeOnce { phase = .idle; Task { await start() } }
            else { phase = .idle }
        }
        handsFreeOnce = true
    }

    private func stopPlayback() {
        player.stop()
        pendingBuffers = 0
    }

    nonisolated private static func rms(_ buf: AVAudioPCMBuffer) -> Float {
        guard let d = buf.floatChannelData?[0] else { return 0 }
        let n = Int(buf.frameLength)
        if n == 0 { return 0 }
        var sum: Float = 0
        for i in stride(from: 0, to: n, by: 4) { sum += d[i] * d[i] }
        return min(1, sqrt(sum / Float(max(1, n / 4))) * 8)
    }
}

extension VoiceSession.Phase {
    var isFailed: Bool { if case .failed = self { return true }; return false }
}

struct FrameHeader: Decodable {
    var type: String?
    var delta: String?
    var text: String?
    var sr: Int?
    var bytes: Int?
    var end: Bool?
    var error: String?
}

/// Splits the voice stream into (header, pcm) frames; keeps partial frames across chunks.
struct FrameParser {
    private var buf = Data()

    mutating func feed(_ chunk: Data) throws -> [(FrameHeader, Data)] {
        buf.append(chunk)
        var out: [(FrameHeader, Data)] = []
        while buf.count >= 4 {
            let b = [UInt8](buf.prefix(4))
            let hlen = Int(b[0]) << 24 | Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
            guard hlen > 0, hlen <= 65536 else { throw APIError(status: 0, code: "voice", message: "Bad voice frame") }
            guard buf.count >= 4 + hlen else { break }
            let start = buf.startIndex
            let header = try JSONDecoder().decode(FrameHeader.self, from: buf.subdata(in: start + 4 ..< start + 4 + hlen))
            let n = header.bytes ?? 0
            guard n >= 0, n % 2 == 0 else { throw APIError(status: 0, code: "voice", message: "Bad voice frame size") }
            guard buf.count >= 4 + hlen + n else { break }
            out.append((header, buf.subdata(in: start + 4 + hlen ..< start + 4 + hlen + n)))
            buf = buf.subdata(in: start + 4 + hlen + n ..< buf.endIndex)
        }
        return out
    }
}
