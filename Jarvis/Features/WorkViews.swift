import SwiftUI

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
            if await Toaster.shared.run("Saved", { try await API.shared.put("/api/sections/\(key)", ["brief": b]) }) { loadedBrief = b }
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
                if let title { Config.shared.set(title, forKey: "draft-thread-\(t.id)") }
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
    @State private var error: String?
    @State private var approving: String?
    @State private var box = AttachmentBox()
    @State private var outbox: Outbox

    init(threadId: String) {
        self.threadId = threadId
        _outbox = State(initialValue: Outbox("thread-\(threadId)"))
    }

    private var spec: SpecInfo? { detail?.specialist }
    private var dept: WorkDepartment? { depts.value?.first { $0.key == spec?.departmentKey } }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(detail?.messages ?? []) { m in
                        MessageBubble(text: m.text, mine: m.role == "owner", media: m.attachments.map { MediaRef(id: $0.id, name: $0.fileName) }, time: m.createdAt, failed: m.role == "error")
                        if let p = m.proposal { proposalCard(m, p) }
                    }
                    ForEach(outbox.items) { o in OutgoingBubble(o: o, retry: { send(o) }, discard: { outbox.remove(o.id) }) }
                    if outbox.isSending { HStack { TypingDots(); Spacer() } }
                    if let error { ErrorBanner(text: error) }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 14).padding(.top, 8)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: detail?.messages.count ?? 0) { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Composer(placeholder: "Message \(spec?.name ?? "")", draftKey: "thread-\(threadId)", box: box, disabled: outbox.isSending, onSend: { send($0) })
        }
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
        Card {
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
                    .buttonStyle(.pill)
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
            error = nil
            box.section = d.specialist.sectionKey
        } catch is CancellationError {
        } catch let e as URLError where e.code == .cancelled {
        } catch {
            if detail == nil { self.error = error.localizedDescription }
        }
    }

    private func send(_ o: Outgoing) {
        outbox.sending(o)
        Task {
            do {
                // An answer can take a few minutes.
                let _: JSONValue = try await API.shared.postSlow("/api/specialists/threads/\(threadId)/messages", ChatSendBody(o), as: JSONValue.self)
                await load()
                outbox.remove(o.id)
            } catch {
                await load()
                // The server may have it although the answer never reached this phone.
                let files = o.media.map(\.id)
                let arrived = (detail?.messages ?? []).contains { m in
                    m.role == "owner" && m.createdAt > o.at.addingTimeInterval(-60) && m.text == o.text && m.attachments.map(\.id) == files
                }
                if arrived { outbox.remove(o.id) } else { outbox.failed(o.id, error.localizedDescription) }
            }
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
    @State private var retryText = ""
    @State private var retryId = ""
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
                        MessageBubble(text: pending, mine: true)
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
                        .buttonStyle(.pill)
                        .disabled(listening || shown?.available != true || shown?.todayDone == true)
                        Text("They only know your sections, goals and conversation titles.").font(.caption2).foregroundStyle(.secondary)
                    }
                } else {
                    TextBar(placeholder: "Message everyone", text: $text, disabled: pending != nil, send: send)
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
        // The same words sent again after a failure are the same message to the server.
        let id = retryText == t ? retryId : clientId()
        text = ""; note = nil; pending = t; retryText = t; retryId = id
        Task {
            do {
                let r: GroupRound = try await API.shared.postSlow("/api/group/messages", ["clientMessageId": id, "text": t], as: GroupRound.self)
                note = r.problem
                retryText = ""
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
        VStack(alignment: .leading, spacing: 4) {
            if m.speaker != "owner" { Text(m.name).font(.caption.weight(.semibold)).foregroundStyle(Theme.subtle).padding(.leading, 16) }
            MessageBubble(text: m.text, mine: m.speaker == "owner", time: showTime ? m.createdAt : nil)
        }
    }
}

// MARK: - Uploads

struct UploadsView: View {
    @State private var list = Resource<MediaListing>("/api/media")
    @State private var box = AttachmentBox()
    @State private var source: AttachSource?

    var body: some View {
        List {
            if let e = list.error, list.value == nil { ErrorBanner(text: e) }
            if !box.isEmpty || box.error != nil { AttachmentChips(box: box) }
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
            ToolbarItem(placement: .topBarTrailing) { AttachMenu(source: $source) { Image(systemName: "plus") } }
        }
        .modifier(AttachPickers(box: box, source: $source))
        .onChange(of: box.items) {
            guard box.items.contains(where: { $0.progress == .done }) else { return }
            box.removeDone()
            Task { await list.load() }
        }
        .live(list, every: 6)
    }
}
