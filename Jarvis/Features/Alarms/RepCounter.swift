import AVFoundation
import Observation
import SwiftUI
import Vision

/// Counts push-ups or squats from the front camera with on-device body-pose detection (nothing leaves the phone).
/// A rep = the tracked joints go down past a threshold and come back up (hysteresis, so jitter can't count).
/// Push-ups track the shoulders; squats track the hips. Works with the phone on the floor or leaning against a wall.
@MainActor @Observable
final class RepCounter: NSObject {
    private(set) var reps = 0
    private(set) var seesBody = false
    private(set) var hint = "Put the phone where it can see your whole upper body"
    let session = AVCaptureSession()

    private let mission: WakeMission
    private let queue = DispatchQueue(label: "jarvis.reps")
    nonisolated(unsafe) private var tracker = Tracker()

    init(mission: WakeMission) {
        self.mission = mission
        super.init()
    }

    func start() {
        guard session.inputs.isEmpty else { queue.async { [session] in session.startRunning() }; return }
        session.sessionPreset = .vga640x480
        guard let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let input = try? AVCaptureDeviceInput(device: cam), session.canAddInput(input) else { hint = "No camera available"; return }
        session.addInput(input)
        let out = AVCaptureVideoDataOutput()
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(out) { session.addOutput(out) }
        tracker.useHips = mission == .squats
        queue.async { [session] in session.startRunning() }
    }

    func stop() { queue.async { [session] in session.stopRunning() } }

    fileprivate func update(rep: Bool, sees: Bool) {
        seesBody = sees
        if rep { reps += 1; UIImpactFeedbackGenerator(style: .heavy).impactOccurred() }
        hint = sees ? (mission == .squats ? "Squat down, all the way" : "Chest to the floor") : "Step back so the camera sees you"
    }
}

/// Pure rep logic (testable): follows the vertical position of the tracked joints, normalised 0…1.
struct Tracker {
    var useHips = false
    private var top: Double?          // highest (resting) position seen recently
    private var down = false
    private var lastSeen = Date.distantPast

    /// Returns true when a full rep (down then up) completes.
    mutating func feed(y: Double, now: Date = Date()) -> Bool {
        lastSeen = now
        // Vision's y grows upward. Track a slowly adapting "up" position.
        if top == nil || y > top! { top = y } else { top = top! * 0.995 + y * 0.005 }
        let depth = top! - y
        if !down && depth > 0.12 { down = true; return false }
        if down && depth < 0.05 { down = false; return true }
        return false
    }
}

extension RepCounter: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let req = VNDetectHumanBodyPoseRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .leftMirrored)
        try? handler.perform([req])
        guard let obs = req.results?.first, let pts = try? obs.recognizedPoints(.all) else {
            Task { @MainActor in self.update(rep: false, sees: false) }
            return
        }
        let names: [VNHumanBodyPoseObservation.JointName] = tracker.useHips ? [.leftHip, .rightHip] : [.leftShoulder, .rightShoulder]
        let ys = names.compactMap { pts[$0] }.filter { $0.confidence > 0.3 }.map { Double($0.location.y) }
        guard !ys.isEmpty else { Task { @MainActor in self.update(rep: false, sees: false) }; return }
        let rep = tracker.feed(y: ys.reduce(0, +) / Double(ys.count))
        Task { @MainActor in self.update(rep: rep, sees: true) }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.layer.session = session
        v.layer.videoGravity = .resizeAspectFill
        return v
    }
    func updateUIView(_ uiView: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        override var layer: AVCaptureVideoPreviewLayer { super.layer as! AVCaptureVideoPreviewLayer }
    }
}
