import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// Work: sections (each with its own brief and agents), the specialists and department leads, the group rooms and
// uploads. Mirrors the web pages /work, /specialist, /group and /media.

// MARK: - Models

struct WorkAgent: Codable, Sendable, Hashable, Identifiable {
    let key: String
    let name: String
    let kind: String
    let charter: String
    var id: String { key }
    var kindLabel: String {
        switch kind {
        case "jarvis": "Assistant"
        case "team": "Team"
        case "lead": "Department lead"
        default: "Specialist"
        }
    }
    var symbol: String {
        switch kind {
        case "jarvis": "sparkles"
        case "team": "person.3"
        case "lead": "person.crop.rectangle.stack"
        default: "megaphone"
        }
    }
}

struct WorkSection: Codable, Sendable, Hashable, Identifiable {
    let key: String
    let name: String
    let tagline: String
    let activeGoals: Int
    let agents: [WorkAgent]
    var id: String { key }
}

struct WorkGoal: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let title: String
    let status: String
}

struct WorkSectionDetail: Codable, Sendable {
    let section: WorkSection
    let brief: String
    let goals: [WorkGoal]
    let contextChars: Int
    let contextBudget: Int
}

struct SpecInfo: Codable, Sendable, Hashable {
    let key: String
    let name: String
    let title: String
    let sectionKey: String
    let charter: String
    let starters: [String]
    let available: Bool
    let kind: String
    let departmentKey: String?
}

struct SpecThread: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let specialistKey: String
    let title: String
    let status: String
    let messageCount: Int
    let updatedAt: Date
}

struct SpecAttachment: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let fileName: String
}

struct SpecProposal: Codable, Sendable, Hashable {
    let goal: String
    let runId: String?
    let runStatus: String?
}

struct SpecMessage: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let role: String
    let text: String
    let attachments: [SpecAttachment]
    let createdAt: Date
    let proposal: SpecProposal?
}

struct SpecThreadDetail: Codable, Sendable {
    let thread: SpecThread
    let specialist: SpecInfo
    let messages: [SpecMessage]
}

struct SpecSendBody: Encodable, Sendable {
    let clientMessageId: String
    let text: String
    let mediaIds: [String]
}

struct WorkDepartment: Codable, Sendable, Hashable {
    let key: String
    let maxWorkers: Int
    let perRunUsd: Double
}

struct MediaItem: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let kind: String
    let fileName: String
    let sizeBytes: Int
    let status: String
    let digest: String?
    let error: String?
    let createdAt: Date

    var symbol: String {
        switch kind {
        case "audio": "waveform"
        case "video": "film"
        default: "photo"
        }
    }
    var statusLabel: String {
        switch status {
        case "Stored": "Waiting"
        case "Processing": "Reading…"
        case "Ready": "Ready"
        case "Failed": "Couldn't read"
        default: status
        }
    }
    var statusColor: Color {
        switch status {
        case "Ready": Theme.ok
        case "Failed": Theme.urgent
        default: Theme.waiting
        }
    }
    var size: String {
        sizeBytes < 1_048_576 ? "\(max(1, sizeBytes / 1024)) KB" : String(format: "%.1f MB", Double(sizeBytes) / 1_048_576)
    }
}

struct MediaListing: Codable, Sendable { let uploads: [MediaItem] }

struct MediaUploaded: Codable, Sendable {
    let id: String
    let fileName: String
}

struct GroupMsg: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let speaker: String
    let name: String
    let text: String
    let roundId: String
    let createdAt: Date
}

struct GroupMember: Codable, Sendable, Hashable {
    let key: String
    let name: String
}

struct GroupRoom: Codable, Sendable {
    let room: String
    let available: Bool
    let members: [GroupMember]
    let messages: [GroupMsg]
    let todayDone: Bool
}

struct GroupRound: Codable, Sendable {
    let problem: String?
}

// MARK: - Uploading

enum MediaUpload {
    /// One file as the raw request body. The id makes a retry safe (the server keeps one copy).
    static func send(_ data: Data, name: String, mime: String, section: String?) async throws -> MediaUploaded {
        var c = URLComponents(url: API.shared.url("/api/media"), resolvingAgainstBaseURL: true)!
        var q = [URLQueryItem(name: "clientUploadId", value: clientId()), URLQueryItem(name: "name", value: name)]
        if let section { q.append(URLQueryItem(name: "section", value: section)) }
        c.queryItems = q
        var r = URLRequest(url: c.url!)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("JarvisiOS/1", forHTTPHeaderField: "X-Jarvis-Client")
        r.setValue(mime, forHTTPHeaderField: "Content-Type")
        r.timeoutInterval = 300
        r.httpBody = data
        let out = try await API.shared.send(r)
        return try API.decoder.decode(MediaUploaded.self, from: out)
    }
}

/// Files picked for the next message (or for the uploads library): each is uploaded as soon as it is picked.
@MainActor @Observable
final class AttachmentBox {
    struct Item: Identifiable, Hashable {
        let id: String
        let name: String
    }

    var items: [Item] = []
    var uploading = 0
    var error: String?
    var section: String?
    static let limit = 6

    func add(photo: PhotosPickerItem) async {
        guard let data = try? await photo.loadTransferable(type: Data.self) else { error = "Couldn't read that item."; return }
        let type = photo.supportedContentTypes.first
        let ext = type?.preferredFilenameExtension ?? "bin"
        await upload(data, name: "phone-\(Int(Date().timeIntervalSince1970)).\(ext)", mime: type?.preferredMIMEType ?? "application/octet-stream")
    }

    func add(file url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        let data = try? Data(contentsOf: url)
        if scoped { url.stopAccessingSecurityScopedResource() }
        guard let data else { error = "Couldn't read that file."; return }
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        await upload(data, name: url.lastPathComponent, mime: mime)
    }

    private func upload(_ data: Data, name: String, mime: String) async {
        guard items.count + uploading < Self.limit else { error = "At most \(Self.limit) files per message."; return }
        uploading += 1
        error = nil
        do {
            let u = try await MediaUpload.send(data, name: name, mime: mime, section: section)
            items.append(Item(id: u.id, name: u.fileName))
        } catch {
            self.error = error.localizedDescription
        }
        uploading -= 1
    }
}

/// Adds the photo picker and the file picker to a screen; `photos` and `files` open them.
struct AttachPickers: ViewModifier {
    let box: AttachmentBox
    @Binding var photos: Bool
    @Binding var files: Bool
    @State private var picked: [PhotosPickerItem] = []

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $photos, selection: $picked, maxSelectionCount: 4, matching: .any(of: [.images, .videos]))
            .onChange(of: picked) { _, items in
                guard !items.isEmpty else { return }
                picked = []
                Task { for i in items { await box.add(photo: i) } }
            }
            .fileImporter(isPresented: $files, allowedContentTypes: [.audio, .movie, .image], allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let url = urls.first { Task { await box.add(file: url) } }
            }
    }
}

struct AttachMenu: View {
    @Binding var photos: Bool
    @Binding var files: Bool

    var body: some View {
        Menu {
            Button { photos = true } label: { Label("Photo or video", systemImage: "photo.on.rectangle") }
            Button { files = true } label: { Label("Recording or file", systemImage: "waveform") }
        } label: {
            Image(systemName: "paperclip").font(.title3).frame(width: 46, height: 46)
        }
        .accessibilityLabel("Attach")
    }
}

struct AttachmentChips: View {
    let box: AttachmentBox

    var body: some View {
        if !box.items.isEmpty || box.uploading > 0 || box.error != nil {
            VStack(alignment: .leading, spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(box.items) { item in
                            Button { box.items.removeAll { $0.id == item.id } } label: {
                                Label(item.name, systemImage: "xmark").font(.caption).lineLimit(1)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(.background.secondary, in: .capsule)
                            }
                            .buttonStyle(.plain)
                        }
                        if box.uploading > 0 { ProgressView().controlSize(.small) }
                    }
                }
                if let e = box.error { Text(e).font(.caption).foregroundStyle(Theme.urgent) }
            }
        }
    }
}

// MARK: - Work (sections)

struct WorkView: View {
    @State private var sections = Resource<[WorkSection]>("/api/sections")

    var body: some View {
        List {
            if let e = sections.error, sections.value == nil { ErrorBanner(text: e) }
            Section {
                ForEach(sections.value ?? []) { s in
                    NavigationLink(value: Route.section(s.key)) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(s.name).font(.headline)
                            if !s.tagline.isEmpty { Text(s.tagline).font(.subheadline).foregroundStyle(.secondary) }
                            Text("\(s.agents.count) agents · \(s.activeGoals) open goals").font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }
            } header: { Text("Sections") } footer: { Text("Each section has its own brief and its own agents.") }

            Section("Together") {
                NavigationLink(value: Route.group) { Label("The group", systemImage: "bubble.left.and.bubble.right") }
                NavigationLink(value: Route.uploads) { Label("Uploads", systemImage: "paperclip") }
                NavigationLink(value: Route.team) { Label("Team runs", systemImage: "person.3") }
            }
        }
        .navigationTitle("Work")
        .live(sections, every: 30)
    }
}

struct WorkSectionView: View {
    let key: String
    @State private var res: Resource<WorkSectionDetail>
    @State private var brief = ""
    @State private var loadedBrief: String?

    init(key: String) {
        self.key = key
        _res = State(initialValue: Resource("/api/sections/\(key)"))
    }

    var body: some View {
        List {
            if let e = res.error, res.value == nil { ErrorBanner(text: e) }
            if let d = res.value {
                Section {
                    TextField("What this section is about, who it is for, what good looks like", text: $brief, axis: .vertical)
                        .lineLimit(3...12)
                    if brief.trimmed != (loadedBrief ?? "").trimmed {
                        Button("Save brief") { save() }
                    }
                } header: { Text("Brief") } footer: {
                    Text("Every agent in this section reads this. Context: \(d.contextChars) of \(d.contextBudget) characters.")
                }

                Section("Agents") {
                    ForEach(d.section.agents) { a in
                        if let r = route(a) {
                            NavigationLink(value: r) { AgentRow(a: a, note: a.kindLabel) }
                        } else {
                            AgentRow(a: a, note: "Assistant · talk to him in the Talk tab")
                        }
                    }
                }

                if !d.goals.isEmpty {
                    Section("Goals") {
                        ForEach(d.goals) { g in
                            NavigationLink(value: Route.goal(g.id)) {
                                HStack {
                                    Text(g.title).lineLimit(2)
                                    Spacer()
                                    StatusPill(text: g.status, color: Theme.statusColor(g.status))
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(res.value?.section.name ?? "Section")
        .navigationBarTitleDisplayMode(.inline)
        .live(every: 30) {
            await res.load()
            if loadedBrief == nil, let b = res.value?.brief { loadedBrief = b; brief = b }
        }
    }

    private func route(_ a: WorkAgent) -> Route? {
        switch a.kind {
        case "team": return .team
        case "jarvis": return nil
        default: return .specialist(a.key)
        }
    }

    private func save() {
        let b = brief.trimmed
        Task {
            await Toaster.shared.run("Saved") { try await API.shared.put("/api/sections/\(key)", ["brief": b]) }
            loadedBrief = b
        }
    }
}

struct AgentRow: View {
    let a: WorkAgent
    let note: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(a.name).font(.body)
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: a.symbol) }
    }
}

// MARK: - Specialists and department leads

struct SpecialistView: View {
    let key: String
    @State private var all = Resource<[SpecInfo]>("/api/specialists")
    @State private var threads: Resource<[SpecThread]>
    @State private var open: String?

    init(key: String) {
        self.key = key
        _threads = State(initialValue: Resource("/api/specialists/\(key)/threads"))
    }

    private var spec: SpecInfo? { all.value?.first { $0.key == key } }

    var body: some View {
        List {
            if let e = threads.error, threads.value == nil { ErrorBanner(text: e) }
            if let s = spec {
                Section {
                    Text(s.charter).font(.subheadline).foregroundStyle(.secondary)
                    if !s.available { Label("The Claude/ChatGPT bridge isn't connected, so it can't answer right now.", systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Theme.waiting) }
                    Button { start(nil) } label: { Label("New conversation", systemImage: "square.and.pencil") }
                } header: { Text(s.title) } footer: {
                    Text(s.kind == "lead" ? "It answers alone. When a question needs real research it proposes its team, which runs only if you approve." : "It advises and drafts; it never posts or sends anything.")
                }
                if !s.starters.isEmpty {
                    Section("Start with") {
                        ForEach(s.starters, id: \.self) { st in
                            Button { start(st) } label: { Text(st).foregroundStyle(.primary).multilineTextAlignment(.leading) }
                        }
                    }
                }
            }
            Section("Conversations") {
                if threads.value?.isEmpty == true { Text("None yet.").foregroundStyle(.secondary) }
                ForEach(threads.value ?? []) { t in
                    NavigationLink(value: Route.specialistThread(t.id)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title.isEmpty ? "New conversation" : t.title).lineLimit(1)
                            Text("\(t.messageCount) messages · \(t.updatedAt.ago)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        Button("Archive", role: .destructive) {
                            Task {
                                await Toaster.shared.run("Archived") { try await API.shared.post("/api/specialists/threads/\(t.id)/archive") }
                                await threads.load()
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(spec?.name ?? "Specialist")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $open) { id in SpecialistThreadView(threadId: id) }
        .live(every: 20) {
            async let a: Void = all.load(); async let b: Void = threads.load()
            _ = await (a, b)
        }
    }

    private func start(_ title: String?) {
        Task {
            do {
                let t: SpecThread = try await API.shared.post("/api/specialists/\(key)/threads", EmptyBody(), as: SpecThread.self)
                if let title { Config.shared.set(title, forKey: "specialistDraft-\(t.id)") }
                open = t.id
            } catch {
                Toaster.shared.show(error.localizedDescription, error: true)
            }
        }
    }
}

struct SpecialistThreadView: View {
    let threadId: String
    @State private var detail: SpecThreadDetail?
    @State private var depts = Resource<[WorkDepartment]>("/api/specialists/departments")
    @State private var text = ""
    @State private var pending: String?
    @State private var error: String?
    @State private var approving: String?
    @State private var box = AttachmentBox()
    @State private var photos = false
    @State private var files = false

    private var spec: SpecInfo? { detail?.specialist }
    private var dept: WorkDepartment? { depts.value?.first { $0.key == spec?.departmentKey } }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(detail?.messages ?? []) { m in
                        ChatBubble(text: m.text.isEmpty ? "(attached files)" : m.text, mine: m.role == "owner", time: m.createdAt, failed: m.role == "error")
                        if !m.attachments.isEmpty {
                            Text(m.attachments.map(\.fileName).joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: m.role == "owner" ? .trailing : .leading)
                        }
                        if let p = m.proposal { proposalCard(m, p) }
                    }
                    if let pending {
                        ChatBubble(text: pending, mine: true)
                        HStack { TypingDots(); Spacer() }
                    }
                    if let error { ErrorBanner(text: error) }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 14).padding(.top, 8)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: detail?.messages.count ?? 0) { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                AttachmentChips(box: box)
                GlassEffectContainer(spacing: 10) {
                    HStack(alignment: .bottom, spacing: 8) {
                        AttachMenu(photos: $photos, files: $files)
                        TextField("Message \(spec?.name ?? "")…", text: $text, axis: .vertical)
                            .lineLimit(1...6)
                            .padding(.horizontal, 16).padding(.vertical, 12)
                            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22, style: .continuous))
                        Button(action: send) { Image(systemName: "arrow.up").font(.title3.weight(.bold)).frame(width: 46, height: 46) }
                            .buttonStyle(.glassProminent).buttonBorderShape(.circle)
                            .disabled((text.trimmed.isEmpty && box.items.isEmpty) || pending != nil || box.uploading > 0)
                    }
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 6)
        }
        .modifier(AttachPickers(box: box, photos: $photos, files: $files))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .live(every: 6) {
            await load()
            if depts.value == nil { await depts.load() }
        }
    }

    private var title: String {
        guard let d = detail else { return "" }
        return d.thread.title.isEmpty ? d.specialist.name : d.thread.title
    }

    @ViewBuilder
    private func proposalCard(_ m: SpecMessage, _ p: SpecProposal) -> some View {
        Card(tint: Theme.accent) {
            Text(p.runId == nil ? "Proposes putting the team on this" : "Team run").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(p.goal).font(.subheadline)
            if let run = p.runId {
                NavigationLink(value: Route.teamRun(run)) {
                    HStack {
                        StatusPill(text: runLabel(p.runStatus), color: Theme.statusColor(p.runStatus ?? ""))
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                }
            } else {
                Text(costNote).font(.caption).foregroundStyle(.secondary)
                Button { approve(m.id) } label: { Text(approving == m.id ? "Starting…" : "Run the team").frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent)
                    .disabled(approving != nil)
            }
        }
    }

    private var costNote: String {
        guard let d = dept else { return "Uses paid AI. Nothing runs until you say so." }
        return "Uses paid AI: at most $" + String(format: "%.2f", d.perRunUsd) + " for this run, up to \(d.maxWorkers) workers. Nothing runs until you say so."
    }

    private func runLabel(_ s: String?) -> String {
        switch s {
        case "Completed": "Read the brief"
        case "Failed": "Ended (failed)"
        case "Cancelled": "Ended (cancelled)"
        case "WaitingOwner": "Waiting for you"
        default: "Working…"
        }
    }

    private func load() async {
        do {
            let d: SpecThreadDetail = try await API.shared.get("/api/specialists/threads/\(threadId)")
            detail = d
            box.section = d.specialist.sectionKey
            let draftKey = "specialistDraft-\(threadId)"
            if let draft = Config.shared.string(forKey: draftKey) {
                Config.shared.removeObject(forKey: draftKey)
                if d.messages.isEmpty && text.isEmpty { text = draft }
            }
        } catch is CancellationError {
        } catch let e as URLError where e.code == .cancelled {
        } catch {
            if detail == nil { self.error = error.localizedDescription }
        }
    }

    private func send() {
        let t = text.trimmed
        let ids = box.items.map(\.id)
        guard !t.isEmpty || !ids.isEmpty else { return }
        text = ""; error = nil; pending = t.isEmpty ? "(attached files)" : t
        box.items = []
        Task {
            do {
                // An answer can take a few minutes.
                let _: JSONValue = try await API.shared.postSlow("/api/specialists/threads/\(threadId)/messages",
                                                                 SpecSendBody(clientMessageId: clientId(), text: t, mediaIds: ids), as: JSONValue.self)
            } catch {
                self.error = error.localizedDescription
                if text.isEmpty { text = t }
            }
            await load()
            pending = nil
        }
    }

    private func approve(_ messageId: String) {
        approving = messageId
        Task {
            await Toaster.shared.run("The team is on it") { try await API.shared.post("/api/specialists/messages/\(messageId)/delegate") }
            await load()
            approving = nil
        }
    }
}

// MARK: - The group

struct GroupView: View {
    @State private var room = "group"
    @State private var data: GroupRoom?
    @State private var text = ""
    @State private var pending: String?
    @State private var listening = false
    @State private var note: String?

    private var backroom: Bool { room == "backroom" }
    private var shown: GroupRoom? { data?.room == room ? data : nil }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    Picker("Room", selection: $room) {
                        Text("With you").tag("group")
                        Text("Without you").tag("backroom")
                    }
                    .pickerStyle(.segmented)

                    Text(backroom ? "What your agents say to each other when you're not in the room. Once a day." : "All your agents in one room. The ones with something to add answer.")
                        .font(.footnote).foregroundStyle(.secondary)

                    if let note { ErrorBanner(text: note) }
                    if let s = shown, !s.available {
                        ErrorBanner(text: "The Claude/ChatGPT bridge isn't connected, so the agents can't talk right now.")
                    }
                    if let s = shown, s.messages.isEmpty, pending == nil {
                        Card {
                            Text(backroom ? "Nothing yet. Tap below to hear what they said today." : "Say something to everyone. Use @ to pick who answers first:")
                            if !backroom {
                                Text(s.members.map { "@" + $0.key.replacingOccurrences(of: "_lead", with: "") }.joined(separator: "  "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    ForEach(shown?.messages ?? []) { m in GroupBubble(m: m, showTime: !backroom) }
                    if let pending {
                        ChatBubble(text: pending, mine: true)
                        HStack { TypingDots(); Spacer() }
                    }
                    if listening { Text("Listening at the door…").font(.footnote).foregroundStyle(.secondary) }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 14).padding(.top, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: shown?.messages.count ?? 0) { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
        }
        .safeAreaInset(edge: .bottom) {
            Group {
                if backroom {
                    VStack(spacing: 6) {
                        Button(action: listen) {
                            Text(shown?.todayDone == true ? "That's today's. Come back tomorrow." : "Hear what they said today").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(listening || shown?.available != true || shown?.todayDone == true)
                        Text("They only know your sections, goals and conversation titles.").font(.caption2).foregroundStyle(.secondary)
                    }
                } else {
                    GlassEffectContainer(spacing: 10) {
                        HStack(alignment: .bottom, spacing: 10) {
                            TextField("Message everyone…", text: $text, axis: .vertical)
                                .lineLimit(1...5)
                                .padding(.horizontal, 16).padding(.vertical, 12)
                                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22, style: .continuous))
                            Button(action: send) { Image(systemName: "arrow.up").font(.title3.weight(.bold)).frame(width: 46, height: 46) }
                                .buttonStyle(.glassProminent).buttonBorderShape(.circle)
                                .disabled(text.trimmed.isEmpty || pending != nil)
                        }
                    }
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 6)
        }
        .navigationTitle("The group")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: room) {
            note = nil
            Task { await load() }
        }
        .live(every: 20) { await load() }
    }

    private func load() async {
        let wanted = room
        if let r: GroupRoom = try? await API.shared.get("/api/group?room=\(wanted)"), wanted == room { data = r }
    }

    private func send() {
        let t = text.trimmed
        guard !t.isEmpty else { return }
        text = ""; note = nil; pending = t
        Task {
            do {
                let r: GroupRound = try await API.shared.postSlow("/api/group/messages", ["clientMessageId": clientId(), "text": t], as: GroupRound.self)
                note = r.problem
            } catch {
                note = error.localizedDescription
                if text.isEmpty { text = t }
            }
            await load()
            pending = nil
        }
    }

    private func listen() {
        note = nil; listening = true
        Task {
            do {
                let r: GroupRound = try await API.shared.postSlow("/api/group/backroom", EmptyBody(), as: GroupRound.self)
                note = r.problem
            } catch {
                note = error.localizedDescription
            }
            await load()
            listening = false
        }
    }
}

struct GroupBubble: View {
    let m: GroupMsg
    let showTime: Bool

    var body: some View {
        let mine = m.speaker == "owner"
        HStack {
            if mine { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 3) {
                if !mine { Text(m.name).font(.caption2.weight(.semibold)).foregroundStyle(.secondary) }
                Text(m.text).textSelection(.enabled)
                if showTime { Text(m.createdAt.clock).font(.caption2).foregroundStyle(mine ? Color.white.opacity(0.7) : Color.secondary) }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .foregroundStyle(mine ? Color.white : Color.primary)
            .background(mine ? AnyShapeStyle(Theme.accent.gradient) : AnyShapeStyle(.background.secondary), in: .rect(cornerRadius: 20, style: .continuous))
            if !mine { Spacer(minLength: 40) }
        }
    }
}

// MARK: - Uploads

struct UploadsView: View {
    @State private var list = Resource<MediaListing>("/api/media")
    @State private var box = AttachmentBox()
    @State private var photos = false
    @State private var files = false

    var body: some View {
        List {
            if let e = list.error, list.value == nil { ErrorBanner(text: e) }
            if let e = box.error { ErrorBanner(text: e) }
            if box.uploading > 0 { HStack { ProgressView(); Text("Uploading…").foregroundStyle(.secondary) } }
            if list.value?.uploads.isEmpty == true {
                EmptyState(symbol: "paperclip", title: "No uploads yet", detail: "Add a photo, a recording or a video. Jarvis reads each one once and his agents use the summary.")
            }
            ForEach(list.value?.uploads ?? []) { m in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Image(systemName: m.symbol).foregroundStyle(Theme.accent)
                        Text(m.fileName).font(.headline).lineLimit(1)
                        Spacer()
                        StatusPill(text: m.statusLabel, color: m.statusColor)
                    }
                    if let d = m.digest, !d.isEmpty { Text(d).font(.subheadline).foregroundStyle(.secondary).lineLimit(5) }
                    if let e = m.error, !e.isEmpty { Text(e).font(.footnote).foregroundStyle(Theme.urgent) }
                    Text("\(m.size) · \(m.createdAt.ago)").font(.caption).foregroundStyle(.tertiary)
                    if m.status == "Failed" {
                        Button("Try again") {
                            Task { await Toaster.shared.run("Reading it again") { try await API.shared.post("/api/media/\(m.id)/retry") } }
                        }
                        .font(.footnote.weight(.semibold))
                    }
                }
                .swipeActions {
                    Button("Delete", role: .destructive) {
                        Task {
                            await Toaster.shared.run("Deleted") { try await API.shared.delete("/api/media/\(m.id)") }
                            await list.load()
                        }
                    }
                }
            }
        }
        .navigationTitle("Uploads")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { AttachMenu(photos: $photos, files: $files) }
        }
        .modifier(AttachPickers(box: box, photos: $photos, files: $files))
        .onChange(of: box.items.count) {
            box.items = []
            Task { await list.load() }
        }
        .live(list, every: 6)
    }
}
