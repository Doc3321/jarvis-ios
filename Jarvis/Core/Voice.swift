import AVFoundation
import Foundation
import Observation
import Speech

/// Talk mode: listen on-device (Apple speech recognition, English + Hebrew), send the words to POST /api/voice/turn,
/// and play Jarvis's streamed voice (frames: 4-byte big-endian header length, JSON header, PCM16 LE mono).
/// States: idle → listening → thinking → speaking → (listening again in hands-free mode) | idle.
///
/// Audio rules (2026-12-01 rewrite, after "buggy and laggy" reports):
/// - ONE audio session configuration for the whole conversation (.playAndRecord, no category flips between listening and
///   speaking or for auditions); Bluetooth A2DP output for headphones (high quality), speaker otherwise.
/// - ONE playback engine and player node, connected once at 24 kHz and kept alive; it is restarted after route changes
///   and engine configuration changes, and a phone call / Siri interruption ends the turn cleanly.
/// - Every turn has a generation number: audio, text and completion callbacks from an older turn are dropped, so an
///   interruption can never leak old audio or double playback.
/// - End of utterance: 0.65 s after the last change in the transcript (or the recognizer's final result), instead of a
///   fixed 1.1 s; push-to-talk ends when the finger lifts.
/// - Interrupting (tap or press while he speaks): cancel the request (the server stops generation and synthesis), flush
///   queued audio, and listen again. Time to first audio and interruption latency are measured and reported.
@MainActor @Observable
final class VoiceSession {
    enum Phase: Equatable { case idle, listening, thinking, speaking, failed(String) }

    private(set) var phase: Phase = .idle
    private(set) var heard = ""          // live transcript while listening
    private(set) var replyText = ""      // Jarvis's words as they stream
    private(set) var level: Float = 0    // mic level 0…1 for the orb
    private(set) var routeName = ""      // "Speaker", "AirPods Pro", …
    private(set) var lastFirstAudioMs: Double?   // end of his speech → first audio of the reply
    private(set) var lastInterruptMs: Double?    // tap → Jarvis silent
    private(set) var pushToTalk = false
    var handsFree = true
    var onTurnSaved: (() -> Void)?

    /// Silence after the last transcript change that ends his turn.
    static let endpointSilence: TimeInterval = 0.65
    /// Listening with no speech at all for this long ends the turn (mic off, back to idle).
    static let noSpeechTimeout: TimeInterval = 8
    /// Thinking with nothing heard back for this long is reported instead of spinning forever.
    static let thinkingTimeout: TimeInterval = 30
    static let sampleRate: Double = 24_000

    private var micEngine = AVAudioEngine()
    private let engine = AVAudioEngine()          // playback only, kept alive
    private let player = AVAudioPlayerNode()
    private let playFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: VoiceSession.sampleRate, channels: 1, interleaved: false)!
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Timer?
    private var watchdog: Timer?
    private var streamTask: Task<Void, Never>?
    private var gen = 0                   // current turn; anything tagged with an older one is ignored
    private var pendingBuffers = 0
    private var streamEnded = false
    private var listenAfter = true        // after this playback, listen again (hands-free)
    private var speechEndAt: Date?        // last transcript change = end of his speech
    private var turnSentAt: Date?
    private var firstAudioAt: Date?
    private var sessionReady = false
    private var observers: [NSObjectProtocol] = []
    private var newsTask: Task<Void, Never>?     // while a conversation is open: jobs that finish are told here

    init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: playFormat)
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.routeChanged() }
        })
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.engineReconfigured() }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let began = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .began
            Task { @MainActor in if began { self?.cancel() } }
        })
    }

    // MARK: permissions + session

    static func authorize() async -> Bool {
        let speech = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
        let mic = await AVAudioApplication.requestRecordPermission()
        return speech && mic
    }

    /// One configuration for listening AND speaking: no flips mid-conversation (a flip restarts the audio hardware,
    /// which was the main source of glitches and the earpiece/speaker jumps).
    private func configureSession() throws {
        let s = AVAudioSession.sharedInstance()
        if !sessionReady || s.category != .playAndRecord {
            try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            sessionReady = true
        }
        try s.setActive(true)
        updateRoute()
    }

    private func updateRoute() {
        let out = AVAudioSession.sharedInstance().currentRoute.outputs.first
        routeName = out.map { $0.portType == .builtInSpeaker ? "Speaker" : $0.portType == .builtInReceiver ? "iPhone" : $0.portName } ?? ""
    }

    private func routeChanged() {
        updateRoute()
        // Headphones unplugged / Bluetooth gone: the engine may have stopped; keep playing on the new route.
        if phase == .speaking { ensureEngine(); if !player.isPlaying { player.play() } }
    }

    private func engineReconfigured() {
        // The system stopped the engine (route or sample-rate change). Reconnect and carry on; queued buffers may be lost,
        // in which case the turn finishes as soon as the stream ends.
        engine.disconnectNodeOutput(player)
        engine.connect(player, to: engine.mainMixerNode, format: playFormat)
        if phase == .speaking || phase == .thinking { ensureEngine(); if phase == .speaking { player.play() } }
        if phase == .speaking && !player.isPlaying { pendingBuffers = 0; maybeFinished() }
    }

    @discardableResult
    private func ensureEngine() -> Bool {
        if !engine.isRunning { engine.prepare(); try? engine.start() }
        return engine.isRunning
    }

    // MARK: conversation

    /// A NEW voice conversation: Jarvis greets first ("Hello, sir." + at most one line about what needs him), then listens.
    func startConversation() async {
        cancel()
        let mine = gen               // closing the sheet (cancel) moves gen on: nothing below may touch the mic after that
        let allowed = await Self.authorize()
        guard gen == mine, !Task.isCancelled else { return }
        guard allowed else { phase = .failed("Allow the microphone and speech recognition in Settings."); return }
        do { try configureSession() } catch { phase = .failed("Audio: \(error.localizedDescription)"); return }
        let opening = (try? await API.shared.get("/api/voice/opening", as: VoiceOpening.self))?.text ?? "Hello, sir."
        guard gen == mine, !Task.isCancelled else { return }
        replyText = opening
        play(path: "/api/voice/tts", body: ["text": opening], thenListen: true)
        followNews()
    }

    /// A job that ends during the conversation is told in it, in a quiet moment: never over him, and never over Jarvis.
    private func followNews() {
        newsTask?.cancel()
        newsTask = Task { [weak self] in
            var cursor = (try? await API.shared.get("/api/voice/news", as: VoiceNews.self))?.cursor
            var waiting: [String] = []
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(waiting.isEmpty ? 6 : 1))
                guard let self, !Task.isCancelled else { return }
                if waiting.isEmpty, let news = try? await API.shared.get("/api/voice/news" + (cursor.map { "?after=\($0)" } ?? ""), as: VoiceNews.self) {
                    cursor = news.cursor
                    waiting = news.items
                }
                guard !Task.isCancelled, !waiting.isEmpty, self.isQuiet else { continue }
                self.stopRecognition()
                self.speechEndAt = nil
                let text = waiting.removeFirst()
                self.replyText = text
                self.play(path: "/api/voice/tts", body: ["text": text], thenListen: self.handsFree)
            }
        }
    }

    private var isQuiet: Bool { !pushToTalk && (phase == .idle || (phase == .listening && heard.trimmed.isEmpty)) }

    /// Listen now (orb tap). Interrupts Jarvis if he is speaking or thinking.
    func start() async {
        if phase == .speaking || phase == .thinking { interrupt(); return }
        guard phase == .idle || phase.isFailed else { return }
        await beginListening(ptt: false)
    }

    /// Push-to-talk: press = interrupt + listen; release = send.
    func pressBegan() async {
        if phase == .speaking || phase == .thinking { stopTurn(measure: true) }
        pushToTalk = true            // set before any wait, so lifting the finger early is noticed
        if phase == .listening { silenceTimer?.invalidate(); return }
        await beginListening(ptt: true)
    }

    func pressEnded() {
        guard pushToTalk else { return }
        pushToTalk = false
        finishListening()
    }

    /// Stop Jarvis mid-answer: cancel the request (server stops generating), flush queued audio, listen again.
    func interrupt() {
        stopTurn(measure: true)
        let mine = gen
        Task { if gen == mine { await beginListening(ptt: false) } }
    }

    private func stopTurn(measure: Bool) {
        let t0 = Date()
        gen += 1
        streamTask?.cancel()
        streamTask = nil
        watchdog?.invalidate()
        player.stop()          // drops every scheduled buffer at once
        pendingBuffers = 0
        streamEnded = true
        if measure { lastInterruptMs = Date().timeIntervalSince(t0) * 1000; report(interrupted: true) }
        phase = .idle
    }

    private func beginListening(ptt: Bool) async {
        let mine = gen
        let allowed = await Self.authorize()
        guard gen == mine, !Task.isCancelled else { return }         // closed while iOS was asking
        guard allowed else { pushToTalk = false; phase = .failed("Allow the microphone and speech recognition in Settings."); return }
        if ptt && !pushToTalk { phase = .idle; return }              // the finger was lifted before the mic was ready
        do {
            try configureSession()
            try beginRecognition()
            heard = ""
            speechEndAt = nil
            pushToTalk = ptt
            phase = .listening
            if !ptt { armNoSpeech() }
        } catch {
            phase = .failed("Microphone: \(error.localizedDescription)")
        }
    }

    private func beginRecognition() throws {
        stopRecognition()
        // Hebrew when the phone is set to Hebrew, otherwise English. The server understands both (and answers in English).
        let lang = Locale.preferredLanguages.first?.hasPrefix("he") == true ? "he-IL" : "en-US"
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: lang)) ?? SFSpeechRecognizer()
        guard recognizer?.isAvailable == true else { throw APIError(status: 0, code: "no_speech", message: "Speech recognition isn't available right now.") }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        if recognizer?.supportsOnDeviceRecognition == true { req.requiresOnDeviceRecognition = true }
        request = req
        // A fresh microphone engine each time, created after the session is active, so its format matches the hardware.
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
        let myGen = gen
        task = recognizer?.recognitionTask(with: req) { [weak self] result, error in
            Task { @MainActor in
                guard let self, self.gen == myGen, self.phase == .listening else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    if text != self.heard { self.heard = text; self.speechEndAt = Date(); self.armSilence() }
                    if result.isFinal && !self.pushToTalk { self.finishListening() }
                } else if error != nil {
                    // Recognizer ended (no speech, or an error): send what we have, or go idle.
                    if !self.pushToTalk { self.finishListening() }
                }
            }
        }
    }

    private func armSilence() {
        silenceTimer?.invalidate()
        guard !pushToTalk else { return }
        silenceTimer = Timer.scheduledTimer(withTimeInterval: Self.endpointSilence, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.finishListening() }
        }
    }

    private func armNoSpeech() {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: Self.noSpeechTimeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.phase == .listening, self.heard.trimmed.isEmpty else { return }
                self.stopRecognition(); self.phase = .idle
            }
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
        silenceTimer?.invalidate()
        micEngine.inputNode.removeTap(onBus: 0)
        if micEngine.isRunning { micEngine.stop() }
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        level = 0
    }

    func cancel() {
        newsTask?.cancel()
        newsTask = nil
        stopRecognition()
        stopTurn(measure: false)
        pushToTalk = false
        if engine.isRunning { engine.stop() }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        sessionReady = false
    }

    // MARK: the turn

    func send(_ text: String) {
        let speechEndMs = speechEndAt.map { max(0, Date().timeIntervalSince($0) * 1000) }
        var body = ["clientMessageId": clientId(), "text": text]
        if let speechEndMs { body["speechEndMs"] = String(Int(speechEndMs)) }
        replyText = ""
        play(path: "/api/voice/turn", body: body, thenListen: handsFree)
    }

    /// Speaks given text in Jarvis's voice (voice auditions in Settings). Same session configuration, no flip.
    func speak(_ text: String, voice: String? = nil) {
        stopRecognition()
        stopTurn(measure: false)
        do { try configureSession() } catch {}
        var body = ["text": text]
        if let voice { body["voice"] = voice }
        speechEndAt = nil
        play(path: "/api/voice/tts", body: body, thenListen: false)
    }

    private func play(path: String, body: [String: String], thenListen: Bool) {
        gen += 1
        let myGen = gen
        streamTask?.cancel()
        player.stop()
        pendingBuffers = 0
        streamEnded = false
        listenAfter = thenListen
        firstAudioAt = nil
        turnSentAt = Date()
        phase = .thinking
        armWatchdog(myGen)
        streamTask = Task { await self.stream(path: path, body: body, gen: myGen) }
    }

    private func armWatchdog(_ myGen: Int) {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: Self.thinkingTimeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.gen == myGen, self.phase == .thinking else { return }
                self.stopTurn(measure: false)
                self.phase = .failed("Jarvis took too long to answer. Tap to try again.")
            }
        }
    }

    private func stream(path: String, body: [String: String], gen myGen: Int) async {
        var req = API.shared.request("POST", path, body: AnyCodableDict(body))
        req.timeoutInterval = 120
        do {
            let (bytes, res) = try await API.shared.session.bytes(for: req)
            let status = (res as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 { NotificationCenter.default.post(name: .jarvisSignedOut, object: nil); throw APIError(status: 401, code: "unauthorized", message: "Sign-in required") }
            guard (200..<300).contains(status) else { throw APIError(status: status, code: "voice", message: status == 503 ? "Jarvis's voice is offline right now" : "Voice error \(status)") }
            var parser = FrameParser()
            var chunk = Data()
            chunk.reserveCapacity(8192)
            for try await b in bytes {
                if Task.isCancelled || gen != myGen { return }
                chunk.append(b)
                // Small threshold: the first audio frame (~160 ms = 7.7 KB) and text deltas get through without waiting.
                if chunk.count < 1024 { continue }
                try handle(parser.feed(chunk), gen: myGen); chunk.removeAll(keepingCapacity: true)
            }
            if gen != myGen { return }
            if !chunk.isEmpty { try handle(parser.feed(chunk), gen: myGen) }
            streamEnded = true
            onTurnSaved?()
            maybeFinished()
        } catch is CancellationError {
        } catch {
            if Task.isCancelled || gen != myGen { return }
            if (error as? URLError)?.code == .cancelled { return }
            watchdog?.invalidate()
            player.stop(); pendingBuffers = 0
            phase = .failed(error.localizedDescription)
        }
    }

    private func handle(_ frames: [(FrameHeader, Data)], gen myGen: Int) throws {
        guard gen == myGen else { return }
        for (h, pcm) in frames {
            if let err = h.error { throw APIError(status: 0, code: "voice", message: err) }
            if h.type == "text" { replyText += h.delta ?? ""; continue }
            if h.type == "reply" { if let t = h.text, replyText.isEmpty { replyText = t }; continue }
            if h.end == true { streamEnded = true; continue }
            guard let sr = h.sr, !pcm.isEmpty else { continue }
            schedule(pcm, sampleRate: Double(sr), gen: myGen)
        }
    }

    private func schedule(_ pcm: Data, sampleRate: Double, gen myGen: Int) {
        let frames = pcm.count / 2
        guard frames > 0 else { return }
        // The engine runs at 24 kHz; any other rate is reconnected once (never per buffer).
        var format = playFormat
        if sampleRate != Self.sampleRate, let f = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false) { format = f }
        if player.outputFormat(forBus: 0).sampleRate != format.sampleRate {
            // A buffer must match the player's connection format, or iOS throws (crash).
            engine.disconnectNodeOutput(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
        }
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
        buf.frameLength = AVAudioFrameCount(frames)
        let out = buf.floatChannelData![0]
        pcm.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0..<frames { out[i] = Float(Int16(littleEndian: s[i])) / 32768 }
        }
        // Never play on a stopped engine (iOS raises an exception = crash); show the text instead.
        guard ensureEngine() else { phase = .failed("Couldn't play Jarvis's voice (audio unavailable). His answer is in Talk."); return }
        pendingBuffers += 1
        player.scheduleBuffer(buf) { [weak self] in
            Task { @MainActor in
                guard let self, self.gen == myGen else { return }
                self.pendingBuffers = max(0, self.pendingBuffers - 1)
                self.maybeFinished()
            }
        }
        if !player.isPlaying { player.play() }
        if firstAudioAt == nil {
            firstAudioAt = Date()
            watchdog?.invalidate()
            if let end = speechEndAt { lastFirstAudioMs = firstAudioAt!.timeIntervalSince(end) * 1000 }
            else if let sent = turnSentAt { lastFirstAudioMs = firstAudioAt!.timeIntervalSince(sent) * 1000 }
        }
        phase = .speaking
    }

    private func maybeFinished() {
        guard streamEnded, pendingBuffers <= 0 else { return }
        guard phase == .thinking || phase == .speaking else { return }
        watchdog?.invalidate()
        if firstAudioAt != nil && speechEndAt != nil { report(interrupted: false) }
        phase = .idle
        let mine = gen
        if listenAfter { Task { if gen == mine { await beginListening(ptt: false) } } }
        listenAfter = handsFree
    }

    /// Client-side timing to the server (no content): Control → Voice shows it next to the server stages.
    private func report(interrupted: Bool) {
        let metrics = ClientVoiceMetrics(firstAudioMs: interrupted ? nil : lastFirstAudioMs.map { Int($0) },
                                         interruptMs: interrupted ? lastInterruptMs.map { Int($0) } : nil,
                                         endpointMs: Int(Self.endpointSilence * 1000), route: routeName)
        Task.detached { try? await API.shared.post("/api/voice/client-metrics", metrics) }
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

struct VoiceOpening: Decodable, Sendable { let text: String }
struct VoiceNews: Decodable, Sendable { let cursor: Int64; let items: [String] }

struct ClientVoiceMetrics: Encodable, Sendable {
    let firstAudioMs: Int?
    let interruptMs: Int?
    let endpointMs: Int
    let route: String
}

/// A [String: Any] body for the voice routes (speechEndMs goes out as a number).
struct AnyCodableDict: Encodable, Sendable {
    let values: [String: String]
    init(_ d: [String: String]) { values = d }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        for (k, v) in values {
            if k == "speechEndMs", let n = Double(v) { try c.encode(n, forKey: Key(k)) } else { try c.encode(v, forKey: Key(k)) }
        }
    }
    struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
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
