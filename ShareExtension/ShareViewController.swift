import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Share sheet → "Jarvis": send a link, text or the text of a page to Jarvis with an optional note
/// ("read this later", "add to my reading list", "is this a scam?"). A recording (Voice Memos, a voice message) comes back
/// in the chat as notes: what was decided, who does what. Uses the app's sign-in (shared app group).
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let model = ShareModel(context: extensionContext)
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await model.load() }
    }
}

@MainActor @Observable
final class ShareModel {
    weak var context: NSExtensionContext?
    var shared = ""
    var note = ""
    var sending = false
    private(set) var recording: (file: URL, name: String, mime: String)?
    private(set) var unsupported = false
    private(set) var progress = 0.0
    private let uploadId = UUID().uuidString.lowercased()      // the same recording again is the same upload
    var canSend: Bool { !sending && (recording != nil || !shared.isEmpty) }
    var error: String?
    private var id: (text: String, value: String)?      // "Send" again after a failure is the same message

    init(context: NSExtensionContext?) { self.context = context }

    func load() async {
        let items = (context?.inputItems as? [NSExtensionItem]) ?? []
        var parts: [String] = []
        for item in items {
            for p in item.attachments ?? [] {
                if p.hasItemConformingToTypeIdentifier(UTType.audio.identifier) {
                    do { recording = try await Self.copy(p) } catch { self.error = error.localizedDescription }
                    return
                }
                if p.hasItemConformingToTypeIdentifier(UTType.url.identifier), let u = try? await p.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
                    parts.append(u.absoluteString)
                } else if p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier), let t = try? await p.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                    parts.append(t)
                }
            }
            if parts.isEmpty, let t = item.attributedContentText?.string, !t.isEmpty { parts.append(t) }
        }
        shared = parts.joined(separator: "\n")
        unsupported = shared.isEmpty || shared.hasPrefix("file:")
        if unsupported { shared = "" }
    }

    /// The system deletes its file as soon as the handler returns, so it is copied inside it.
    private static func copy(_ p: NSItemProvider) async throws -> (file: URL, name: String, mime: String) {
        try await withCheckedThrowingContinuation { done in
            _ = p.loadFileRepresentation(forTypeIdentifier: UTType.audio.identifier) { url, error in
                guard let url else { return done.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
                do {
                    let ext = url.pathExtension.lowercased()
                    let to = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(ext)")
                    try FileManager.default.copyItem(at: url, to: to)
                    let type = UTType(filenameExtension: ext) ?? .mpeg4Audio
                    let mp4 = type.conforms(to: .mpeg4Audio) || type.preferredMIMEType == "audio/x-m4a"
                    done.resume(returning: (to, url.lastPathComponent, mp4 ? "audio/mp4" : type.preferredMIMEType ?? "audio/mp4"))
                } catch { done.resume(throwing: error) }
            }
        }
    }

    private func sendRecording(_ r: (file: URL, name: String, mime: String)) {
        sending = true
        error = nil
        progress = 0
        Task {
            do {
                var c = URLComponents(url: API.shared.url("/api/media"), resolvingAgainstBaseURL: true)!
                c.queryItems = [URLQueryItem(name: "clientUploadId", value: uploadId), URLQueryItem(name: "name", value: r.name), URLQueryItem(name: "notes", value: "true")]
                var q = URLRequest(url: c.url!)
                q.httpMethod = "POST"
                q.setValue("application/json", forHTTPHeaderField: "Accept")
                q.setValue("JarvisiOS/1", forHTTPHeaderField: "X-Jarvis-Client")
                q.setValue(r.mime, forHTTPHeaderField: "Content-Type")
                q.timeoutInterval = 300
                _ = try await API.shared.upload(q, file: r.file) { p in Task { @MainActor [weak self] in self?.progress = p } }
                try? FileManager.default.removeItem(at: r.file)
                context?.completeRequest(returningItems: nil)
            } catch let e as APIError where e.isUnauthorized {
                error = "Open Jarvis and sign in first."
            } catch {
                self.error = error.localizedDescription
            }
            sending = false
        }
    }

    func send() {
        if let recording { return sendRecording(recording) }
        guard !shared.isEmpty else { return }
        sending = true
        error = nil
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = "Shared from my phone:\n\(shared.prefix(6000))" + (n.isEmpty ? "" : "\n\n\(n)")
        if id?.text != text { id = (text, UUID().uuidString.lowercased()) }
        let clientMessageId = id!.value
        Task {
            do {
                let _: JSONValue = try await API.shared.postSlow("/api/messages", ["clientMessageId": clientMessageId, "text": text], as: JSONValue.self, timeout: 180)
                context?.completeRequest(returningItems: nil)
            } catch let e as APIError where e.isUnauthorized {
                error = "Open Jarvis and sign in first."
            } catch {
                self.error = error.localizedDescription
            }
            sending = false
        }
    }

    func cancel() { context?.cancelRequest(withError: NSError(domain: "jarvis.share", code: 0)) }
}

struct ShareView: View {
    @Bindable var model: ShareModel

    var body: some View {
        NavigationStack {
            Form {
                if let r = model.recording {
                    Section {
                        Label(r.name, systemImage: "waveform").lineLimit(2)
                        if model.sending { ProgressView(value: model.progress) }
                    } footer: { Text("Jarvis writes it down and sends you the notes in the chat: what was decided, and who does what.") }
                } else {
                    Section("Sending") {
                        Text(model.unsupported ? "Jarvis takes links, text and recordings from here. Attach other files in the app." : model.shared).font(.callout).lineLimit(6)
                    }
                    Section("Note (optional)") {
                        TextField("e.g. read this for me, is this legit?", text: $model.note, axis: .vertical).lineLimit(1...4)
                    }
                }
                if let e = model.error { Section { Text(e).foregroundStyle(.red) } }
            }
            .navigationTitle("Send to Jarvis")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.cancel() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.sending ? "Sending…" : "Send") { model.send() }.disabled(!model.canSend)
                }
            }
        }
    }
}
