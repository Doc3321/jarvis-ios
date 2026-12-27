import SwiftUI
import Vision
import VisionKit

/// "Look": point the camera at a contract, receipt, menu, label or screen and ask Jarvis about it. The text is read on
/// the phone (Apple's on-device text recognition); only the text and your question go to Jarvis.
struct LookView: View {
    @State private var scanning = false
    @State private var text = ""
    @State private var question = ""
    @State private var reply: String?
    @State private var busy = false
    @State private var error: String?
    @State private var asked: (text: String, id: String)?     // asking the same again after a failure is the same message
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { scanning = true } label: {
                        Label(text.isEmpty ? "Scan with the camera" : "Scan again", systemImage: "doc.viewfinder")
                    }
                    if !text.isEmpty {
                        Text(text.prefix(1200)).font(.caption).foregroundStyle(.secondary).lineLimit(8)
                    }
                } footer: { Text("Text is read on your iPhone. Works for contracts, receipts, menus, labels, whiteboards.") }

                Section("Ask") {
                    TextField("e.g. Anything I should worry about in this?", text: $question, axis: .vertical).lineLimit(1...4)
                    Button {
                        ask()
                    } label: {
                        HStack { Text("Ask Jarvis"); if busy { Spacer(); ProgressView() } }
                    }
                    .disabled(text.isEmpty || busy)
                }

                if let error { Section { ErrorBanner(text: error) } }
                if let reply {
                    Section("Jarvis") { RichText(text: reply, fill: true).copyable(reply) }
                }
            }
            .navigationTitle("Look")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .fullScreenCover(isPresented: $scanning) {
                DocumentScanner { pages in
                    scanning = false
                    Task { text = await Self.recognize(pages) }
                }
                .ignoresSafeArea()
            }
        }
    }

    private func ask() {
        busy = true; error = nil
        let q = question.trimmed.isEmpty ? "What is this, and is there anything I should do about it?" : question.trimmed
        let msg = "I'm looking at something (text read from a photo on my phone):\n\"\"\"\n\(text.prefix(6000))\n\"\"\"\n\(q)"
        let id = asked?.text == msg ? asked!.id : clientId()
        asked = (msg, id)
        Task {
            do {
                let r: ChatResult = try await API.shared.postSlow("/api/messages", ["clientMessageId": id, "text": msg], as: ChatResult.self, timeout: 300)
                reply = r.jarvis.text
                asked = nil
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }

    static func recognize(_ images: [UIImage]) async -> String {
        await Task.detached {
            var out: [String] = []
            for img in images {
                guard let cg = img.cgImage else { continue }
                let req = VNRecognizeTextRequest()
                req.recognitionLevel = .accurate
                req.usesLanguageCorrection = true
                req.recognitionLanguages = ["en-US", "he-IL"]
                try? VNImageRequestHandler(cgImage: cg).perform([req])
                out.append((req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n"))
            }
            return out.joined(separator: "\n\n")
        }.value
    }
}

/// Apple's document camera (auto edge detection, multi-page).
struct DocumentScanner: UIViewControllerRepresentable {
    var onDone: ([UIImage]) -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let vc = VNDocumentCameraViewController()
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onDone: ([UIImage]) -> Void
        init(onDone: @escaping ([UIImage]) -> Void) { self.onDone = onDone }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            onDone((0..<scan.pageCount).map { scan.imageOfPage(at: $0) })
        }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { onDone([]) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { onDone([]) }
    }
}
