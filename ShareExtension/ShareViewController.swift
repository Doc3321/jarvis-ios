import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Share sheet → "Jarvis": send a link, text or the text of a page to Jarvis with an optional note
/// ("read this later", "add to my reading list", "is this a scam?"). Uses the app's sign-in (shared app group).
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
    var error: String?
    private var id: (text: String, value: String)?      // "Send" again after a failure is the same message

    init(context: NSExtensionContext?) { self.context = context }

    func load() async {
        let items = (context?.inputItems as? [NSExtensionItem]) ?? []
        var parts: [String] = []
        for item in items {
            for p in item.attachments ?? [] {
                if p.hasItemConformingToTypeIdentifier(UTType.url.identifier), let u = try? await p.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
                    parts.append(u.absoluteString)
                } else if p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier), let t = try? await p.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                    parts.append(t)
                }
            }
            if parts.isEmpty, let t = item.attributedContentText?.string, !t.isEmpty { parts.append(t) }
        }
        shared = parts.joined(separator: "\n")
    }

    func send() {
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
                Section("Sending") {
                    Text(model.shared.isEmpty ? "Nothing to share" : model.shared).font(.callout).lineLimit(6)
                }
                Section("Note (optional)") {
                    TextField("e.g. read this for me, is this legit?", text: $model.note, axis: .vertical).lineLimit(1...4)
                }
                if let e = model.error { Section { Text(e).foregroundStyle(.red) } }
            }
            .navigationTitle("Send to Jarvis")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.cancel() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.sending ? "Sending…" : "Send") { model.send() }.disabled(model.shared.isEmpty || model.sending)
                }
            }
        }
    }
}
