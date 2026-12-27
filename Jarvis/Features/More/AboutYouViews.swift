import SwiftUI
import UniformTypeIdentifiers

// MARK: What Jarvis knows about you
// Facts by subject with their source; correct, delete, never learn this; flagged contradictions; how you talk; per-source
// switches; imports (ChatGPT, Claude, WhatsApp) with short export steps; delete a source with what was learned from it.
// Backend: LearningEndpoints (/api/knowledge/about-me, /api/knowledge/learning, /api/history/whatsapp).

struct AboutYou: Decodable, Sendable {
    struct Subject: Decodable, Sendable, Hashable { let key: String; let title: String; let count: Int }
    struct Source: Decodable, Sendable, Hashable { let source: String; let title: String; let chat: String?; let quote: String?; let saidAt: Date? }
    struct Conflict: Decodable, Sendable, Hashable { let id: String; let content: String; let observedAt: Date; let status: String }
    struct Fact: Decodable, Sendable, Hashable, Identifiable {
        let id: String; let subject: String; let content: String; let observedAt: Date; let status: String
        let sources: [Source]; let conflictsWith: Conflict?
    }
    let subjects: [Subject]
    let flagged: Int
    let facts: [Fact]
}

struct LearningState: Decodable, Sendable {
    struct Progress: Decodable, Sendable { let chats: Int; let learned: Int; let pending: Int; let messagesTotal: Int; let messagesRead: Int; let percent: Int; let factsFromImports: Int; let state: String }
    struct SourceInfo: Decodable, Sendable, Hashable, Identifiable { let source: String; let title: String; let learn: Bool; let conversations: Int; let facts: Int; let lastImport: Date?; var id: String { source } }
    struct Stats: Decodable, Sendable { let messages: Int; let medianWords: Int; let hebrewShare: Double; let mixedShare: Double }
    struct Style: Decodable, Sendable { let text: String; let stats: Stats?; let edited: Bool }
    struct Block: Decodable, Sendable, Hashable, Identifiable { let id: String; let text: String }
    let progress: Progress
    let sources: [SourceInfo]
    let blocks: [Block]
    let style: Style
    let selfNames: [String]
}

private struct WhatsAppImport: Decodable, Sendable {
    struct Participant: Decodable, Sendable, Hashable { let name: String; let messages: Int }
    struct Result: Decodable, Sendable { let file: String; let status: String; let participants: [Participant]? }
    let results: [Result]
}

private struct HistoryImport: Decodable, Sendable { let imported: Int; let updated: Int; let skipped: Int }

private enum ExportSteps {
    static func steps(_ source: String) -> [String] {
        switch source {
        case "chatgpt": ["In ChatGPT open Settings, then Data controls.", "Choose Export data and confirm.", "Download the zip from the email.", "Import the zip here as it is."]
        case "claude": ["In Claude open Settings, then Privacy.", "Choose Export data.", "Download the zip from the email.", "Import the zip here as it is."]
        case "whatsapp": ["Open a chat and tap its name.", "Choose Export chat, then Without media.", "Save to Files, then import it here. Several chats at once are fine.", "The first time, pick which name is you."]
        default: []
        }
    }
    static func types(_ source: String) -> [UTType] { source == "whatsapp" ? [.plainText, .zip] : [.zip, .json] }
}

struct AboutYouView: View {
    @State private var subject = "all"
    @State private var about = Resource<AboutYou>("/api/knowledge/about-me")
    @State private var learning = Resource<LearningState>("/api/knowledge/learning")
    @State private var editingStyle = false
    @State private var styleText = ""
    @State private var newBlock = ""

    private func select(_ s: String) {
        subject = s
        about.path = s == "all" ? "/api/knowledge/about-me" : s == "flagged" ? "/api/knowledge/about-me?view=flagged" : "/api/knowledge/about-me?subject=\(s)"
        Task { await about.load() }
    }

    private func reload() async { await about.load(); await learning.load() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Learned from your own words. You decide what stays.").font(.title3).foregroundStyle(Theme.subtle)
                }
                .padding(.bottom, 8)

                progressCard
                styleCard

                SectionHeader(title: "Facts", count: about.value?.subjects.reduce(0) { $0 + $1.count })
                    .padding(.top, 24)
                subjectChips
                if let facts = about.value?.facts {
                    if facts.isEmpty {
                        Text(subject == "flagged" ? "Nothing to look at." : "Nothing here yet. Import a conversation below and Jarvis starts learning.")
                            .foregroundStyle(Theme.subtle).padding(.vertical, 24)
                    }
                    ForEach(facts) { f in FactRow(fact: f, reload: reload) }
                } else if let e = about.error { Text(e).foregroundStyle(Theme.urgent) }

                SectionHeader(title: "Sources").padding(.top, 24)
                ForEach(learning.value?.sources ?? []) { s in SourceRow(source: s, selfNames: learning.value?.selfNames ?? [], reload: reload) }

                SectionHeader(title: "Never learn").padding(.top, 24)
                neverCard

                Text("Everything stays in Jarvis's own database. Only your own words are learned from; other people in your chats are context, never the subject, and nothing is sent to them. Codes, passwords, card and ID numbers are removed on import; health and other sensitive details are kept only when you add them yourself.")
                    .font(.footnote).foregroundStyle(Theme.subtle).padding(.top, 24)
            }
            .padding(.horizontal, 20).padding(.bottom, 40)
        }
        .background(Theme.ground)
        .navigationTitle("What Jarvis knows")
        .live(every: 15) { await reload() }
    }

    private var progressCard: some View {
        Card {
            Text("Learning").font(.title2.weight(.semibold))
            if let p = learning.value?.progress {
                Text("\(p.percent)%").font(.system(size: 56, weight: .semibold)).monospacedDigit()
                ProgressView(value: Double(p.percent), total: 100).tint(Theme.accent)
                Text(stateLine(p)).foregroundStyle(Theme.muted)
                if p.pending > 0 && p.state != "paused" {
                    Button("Learn now") { Task { await Toaster.shared.run("Queued") { try await API.shared.post("/api/knowledge/learning/run") } } }
                        .buttonStyle(PillButtonStyle(filled: false))
                }
            } else { ProgressView() }
        }
    }

    private func stateLine(_ p: LearningState.Progress) -> String {
        let s = switch p.state { case "up_to_date": "Up to date."; case "paused": "Paused while Jarvis is paused."; case "daily_limit": "Today's share is done. It continues tomorrow."; default: "Learning in the background." }
        return "\(s) \(p.messagesRead) of \(p.messagesTotal) messages read, \(p.factsFromImports) facts so far."
    }

    private var styleCard: some View {
        Card {
            Text("How you talk").font(.title2.weight(.semibold))
            if editingStyle {
                TextField("How Jarvis should talk to you", text: $styleText, axis: .vertical).lineLimit(3...8)
                    .padding(12).background(Theme.ground, in: .rect(cornerRadius: 12))
                HStack {
                    Button("Save") {
                        let t = styleText
                        Task { if await Toaster.shared.run("Saved", { try await API.shared.put("/api/knowledge/style", ["text": t]) }) { editingStyle = false; await learning.load() } }
                    }.buttonStyle(PillButtonStyle())
                    Button("Cancel") { editingStyle = false }.buttonStyle(PillButtonStyle(filled: false))
                }
            } else {
                let style = learning.value?.style
                Text(style.map { $0.text.isEmpty ? "Not enough of your own messages yet. Import a chat and Jarvis learns how you write." : $0.text } ?? "Loading.")
                    .foregroundStyle(Theme.muted)
                if let s = style?.stats, s.messages > 0 {
                    Text("Typically \(s.medianWords) words · \(Int(((s.hebrewShare + s.mixedShare) * 100).rounded()))% Hebrew · from \(s.messages) messages")
                        .font(.footnote).foregroundStyle(Theme.subtle)
                }
                HStack(spacing: 20) {
                    Button("Edit") { styleText = style?.text ?? ""; editingStyle = true }
                    Button("Refresh") { Task { await Toaster.shared.run("Updated") { try await API.shared.post("/api/knowledge/style/refresh") }; await learning.load() } }
                    if style?.edited == true { Button("Use the learned version") { Task { await Toaster.shared.run("Reset") { try await API.shared.post("/api/knowledge/style/reset") }; await learning.load() } } }
                }
                .foregroundStyle(Theme.accent)
            }
            Text("It shapes how Jarvis talks to you, never what Jarvis may do.").font(.footnote).foregroundStyle(Theme.subtle)
        }
    }

    private var subjectChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("all", "Everything", about.value?.subjects.reduce(0) { $0 + $1.count })
                ForEach(about.value?.subjects ?? [], id: \.self) { s in chip(s.key, s.title, s.count) }
                if let n = about.value?.flagged, n > 0 { chip("flagged", "Needs a look", n) }
            }
        }
    }

    private func chip(_ key: String, _ title: String, _ count: Int?) -> some View {
        Button { select(key) } label: {
            HStack(spacing: 6) {
                Text(title)
                if let count, count > 0 { Text("\(count)").foregroundStyle(subject == key ? Color.black.opacity(0.6) : Theme.subtle) }
            }
            .font(.subheadline.weight(subject == key ? .semibold : .regular))
            .padding(.horizontal, 16).frame(minHeight: 36)
            .foregroundStyle(subject == key ? Color.black : Theme.text)
            .background(subject == key ? Theme.text : Theme.raised, in: .capsule)
        }
        .accessibilityAddTraits(subject == key ? .isSelected : [])
    }

    private var neverCard: some View {
        Card {
            HStack {
                TextField("A word or phrase", text: $newBlock)
                Button("Add") {
                    let t = newBlock.trimmed
                    Task { if await Toaster.shared.run("Added", { try await API.shared.post("/api/knowledge/learning/blocks", ["text": t]) }) { newBlock = ""; await learning.load() } }
                }
                .buttonStyle(PillButtonStyle()).disabled(newBlock.trimmed.count < 2)
            }
            ForEach(learning.value?.blocks ?? []) { b in
                HStack {
                    Text(b.text).lineLimit(2)
                    Spacer()
                    Button { Task { await Toaster.shared.run(nil) { try await API.shared.delete("/api/knowledge/learning/blocks/\(b.id)") }; await learning.load() } } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }
                    .foregroundStyle(Theme.subtle).accessibilityLabel("Remove \(b.text)")
                }
            }
        }
    }
}

private struct FactRow: View {
    let fact: AboutYou.Fact
    let reload: () async -> Void
    @State private var editing = false
    @State private var text = ""
    @State private var confirmNever = false

    var body: some View {
        Card {
            if editing {
                TextField("Correct this fact", text: $text, axis: .vertical).lineLimit(2...6)
                HStack {
                    Button("Save") {
                        let t = text
                        Task { if await Toaster.shared.run("Corrected", { try await API.shared.post("/api/knowledge/memories/\(fact.id)/correct", ["content": t]) }) { editing = false; await reload() } }
                    }.buttonStyle(PillButtonStyle())
                    Button("Cancel") { editing = false }.buttonStyle(PillButtonStyle(filled: false))
                }
            } else {
                Text(fact.content).foregroundStyle(fact.status == "Superseded" ? Theme.subtle : Theme.text)
            }
            ForEach(fact.sources, id: \.self) { s in
                VStack(alignment: .leading, spacing: 2) {
                    Text([s.title, s.chat == s.title ? nil : s.chat, s.saidAt?.formatted(date: .abbreviated, time: .omitted)].compactMap { $0 }.joined(separator: " · "))
                        .font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
                    if let q = s.quote, !q.isEmpty { Text("\u{201C}\(q)\u{201D}").font(.footnote).foregroundStyle(Theme.subtle) }
                }
            }
            if let c = fact.conflictsWith {
                VStack(alignment: .leading, spacing: 8) {
                    Text(fact.status == "Superseded" ? "Older than what Jarvis knows now:" : "Contradicts what Jarvis knew:").font(.footnote).foregroundStyle(Theme.waiting)
                    Text(c.content)
                    HStack {
                        resolve("Keep this one", "this"); resolve("Keep the other", "other"); resolve("Both are true", "both")
                    }
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.raised, in: .rect(cornerRadius: 12))
            }
            if !editing && fact.status != "Superseded" {
                HStack(spacing: 20) {
                    Button("Correct") { text = fact.content; editing = true }.foregroundStyle(Theme.accent)
                    Button("Delete", role: .destructive) { Task { await Toaster.shared.run("Deleted") { try await API.shared.delete("/api/knowledge/memories/\(fact.id)") }; await reload() } }
                        .foregroundStyle(Theme.urgent)
                    Button("Never learn this") { confirmNever = true }.foregroundStyle(Theme.accent)
                }
                .font(.subheadline)
                .confirmationDialog("Forget it and never learn it again?", isPresented: $confirmNever, titleVisibility: .visible) {
                    Button("Never learn this", role: .destructive) { Task { await Toaster.shared.run("Forgotten") { try await API.shared.post("/api/knowledge/memories/\(fact.id)/never") }; await reload() } }
                }
            }
        }
    }

    private func resolve(_ title: String, _ keep: String) -> some View {
        Button(title) { Task { await Toaster.shared.run("Done") { try await API.shared.post("/api/knowledge/memories/\(fact.id)/resolve", ["keep": keep]) }; await reload() } }
            .buttonStyle(PillButtonStyle(filled: false)).controlSize(.small)
    }
}

private struct SourceRow: View {
    let source: LearningState.SourceInfo
    let selfNames: [String]
    let reload: () async -> Void
    @State private var picking = false
    @State private var showSteps = false
    @State private var confirmDelete = false
    @State private var pending: [URL] = []
    @State private var askSelf: [WhatsAppImport.Participant] = []

    var body: some View {
        Card {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(source.title).font(.title3.weight(.semibold))
                    Text(meta).font(.footnote).foregroundStyle(Theme.subtle)
                }
                Spacer()
                Toggle("Learn from \(source.title)", isOn: Binding(get: { source.learn }, set: { v in
                    Task { await Toaster.shared.run(nil) { try await API.shared.put("/api/knowledge/learning/sources/\(source.source)", ["learn": v]) }; await reload() }
                }))
                .labelsHidden().tint(Theme.ok)
            }
            if source.source != "conversation" {
                HStack(spacing: 16) {
                    Button { picking = true } label: { Label("Import \(source.title)", systemImage: "square.and.arrow.down") }.buttonStyle(PillButtonStyle())
                    Button(showSteps ? "Hide the steps" : "How to export") { showSteps.toggle() }.foregroundStyle(Theme.accent).font(.subheadline)
                }
                if showSteps {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(ExportSteps.steps(source.source).enumerated()), id: \.offset) { i, s in Text("\(i + 1). \(s)").font(.subheadline).foregroundStyle(Theme.muted) }
                    }
                }
                if !askSelf.isEmpty {
                    Text("Which one is you?").font(.subheadline.weight(.semibold))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack { ForEach(askSelf, id: \.self) { p in Button("\(p.name) · \(p.messages)") { Task { await upload(pending, me: [p.name]) } }.buttonStyle(PillButtonStyle(filled: false)) } }
                    }
                }
                if source.conversations > 0 {
                    Button("Delete this source and what was learned from it", role: .destructive) { confirmDelete = true }
                        .font(.subheadline).foregroundStyle(Theme.urgent)
                        .confirmationDialog("Delete all \(source.conversations) \(source.title) conversations and everything learned only from them?", isPresented: $confirmDelete, titleVisibility: .visible) {
                            Button("Delete", role: .destructive) { Task { await Toaster.shared.run("Deleted") { try await API.shared.delete("/api/history/\(source.source)") }; await reload() } }
                        }
                }
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: ExportSteps.types(source.source), allowsMultipleSelection: source.source == "whatsapp") { r in
            if case .success(let urls) = r { Task { await upload(urls, me: selfNames) } }
        }
    }

    private var meta: String {
        if source.source == "conversation" { return "\(source.facts) facts from your chats with Jarvis" }
        return "\(source.conversations) conversations · \(source.facts) facts" + (source.lastImport.map { " · last import \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "")
    }

    /// Multipart upload written to a temporary file first (exports can be large), then sent with the app's session.
    private func upload(_ urls: [URL], me names: [String]) async {
        let boundary = "jarvis-\(UUID().uuidString)"
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("\(boundary).body")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            var body = Data()
            for u in urls {
                let scoped = u.startAccessingSecurityScopedResource()
                defer { if scoped { u.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: u)
                body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(u.lastPathComponent.replacingOccurrences(of: "\"", with: ""))\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
                body.append(data)
                body.append(Data("\r\n".utf8))
            }
            for n in names { body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"self\"\r\n\r\n\(n)\r\n".utf8)) }
            body.append(Data("--\(boundary)--\r\n".utf8))
            try body.write(to: tmp)
            var req = API.shared.request("POST", source.source == "whatsapp" ? "/api/history/whatsapp" : "/api/history/import")
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.timeoutInterval = 300
            let data = try await API.shared.upload(req, file: tmp, progress: { _ in })
            if source.source == "whatsapp" {
                let r = try API.decoder.decode(WhatsAppImport.self, from: data)
                let needs = r.results.filter { $0.status == "needs_self" }
                let done = r.results.filter { $0.status == "imported" || $0.status == "updated" }.count
                pending = urls.filter { u in needs.contains { $0.file == u.lastPathComponent } }
                var seen = Set<String>()
                askSelf = needs.flatMap { $0.participants ?? [] }.filter { seen.insert($0.name).inserted }
                Toaster.shared.show(needs.isEmpty ? (done > 0 ? "\(done) imported" : "Nothing new") : "Which name is you?")
            } else {
                let r = try API.decoder.decode(HistoryImport.self, from: data)
                Toaster.shared.show("\(r.imported) new, \(r.updated) updated")
            }
            await reload()
        } catch {
            Toaster.shared.show((error as? APIError)?.message ?? error.localizedDescription, error: true)
        }
    }
}
