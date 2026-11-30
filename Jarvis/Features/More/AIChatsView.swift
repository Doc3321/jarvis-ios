import SwiftUI

/// Direct chats with Claude and ChatGPT on Ilay's own accounts: the server runs Claude Code and the ChatGPT (Codex)
/// CLI signed in as him, and these screens talk to them through Jarvis.
struct AIAgentStatus: Codable, Sendable, Hashable, Identifiable {
    let key: String
    let signedIn: Bool
    let detail: String
    let busy: Bool
    var id: String { key }
    var name: String { key == "claude" ? "Claude" : "ChatGPT" }
    var symbol: String { key == "claude" ? "sparkle" : "circle.hexagongrid" }
}

struct AIThread: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let agent: String
    let title: String
    let status: String
    let updatedAt: Date
    let costUsd: Double
}

struct AIMsg: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let role: String
    let text: String
    let createdAt: Date
    let durationMs: Double?
}

private struct AIThreadDetail: Codable, Sendable { let thread: AIThread; let messages: [AIMsg] }
private struct AIReply: Codable, Sendable { let threadId: String; let owner: AIMsg; let reply: AIMsg }

struct AIChatsView: View {
    @State private var agents = Resource<[AIAgentStatus]>("/api/ai/agents")
    @State private var threads = Resource<[AIThread]>("/api/ai/threads")
    @State private var agent = "claude"
    @State private var open: AIThreadRoute?

    var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    ForEach(agents.value ?? []) { a in
                        Button { agent = a.key } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(a.name, systemImage: a.symbol).font(.headline)
                                HStack(spacing: 5) {
                                    Circle().fill(a.signedIn ? Theme.ok : Theme.urgent).frame(width: 7, height: 7)
                                    Text(a.signedIn ? (a.busy ? "Busy" : "Your account") : "Signed out").font(.caption)
                                }
                                Text(a.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .foregroundStyle(agent == a.key ? .white : .primary)
                            .background(agent == a.key ? AnyShapeStyle(Theme.accent.gradient) : AnyShapeStyle(.background.tertiary), in: .rect(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                    if agents.value == nil { ProgressView().frame(maxWidth: .infinity) }
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                Button { open = AIThreadRoute(id: nil, agent: agent) } label: { Label("New chat with \(agent == "claude" ? "Claude" : "ChatGPT")", systemImage: "square.and.pencil") }
            } footer: {
                Text("These run on your server, signed in to your own Claude and ChatGPT accounts.")
            }

            Section("Chats") {
                if threads.value?.isEmpty == true { Text("No chats yet.").foregroundStyle(.secondary) }
                ForEach(threads.value ?? []) { t in
                    Button { open = AIThreadRoute(id: t.id, agent: t.agent) } label: {
                        HStack {
                            Image(systemName: t.agent == "claude" ? "sparkle" : "circle.hexagongrid").foregroundStyle(Theme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.title).font(.body).foregroundStyle(.primary).lineLimit(1)
                                Text("\(t.agent == "claude" ? "Claude" : "ChatGPT") · \(t.updatedAt.ago)").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if t.status == "Running" { ProgressView().controlSize(.small) }
                        }
                    }
                    .swipeActions {
                        Button("Archive", role: .destructive) {
                            Task { await Toaster.shared.run("Archived") { try await API.shared.delete("/api/ai/threads/\(t.id)") }; await threads.load() }
                        }
                    }
                }
            }
        }
        .navigationTitle("AI chats")
        .navigationDestination(item: $open) { r in AIThreadView(threadId: r.id, agent: r.agent) }
        .live(every: 30) {
            async let a: Void = agents.load(); async let b: Void = threads.load()
            _ = await (a, b)
        }
    }
}

struct AIThreadRoute: Hashable { let id: String?; let agent: String }

struct AIThreadView: View {
    @State var threadId: String?
    let agent: String
    @State private var messages: [AIMsg] = []
    @State private var title = ""
    @State private var text = ""
    @State private var waiting = false
    @State private var error: String?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    if threadId == nil && messages.isEmpty {
                        EmptyState(symbol: agent == "claude" ? "sparkle" : "circle.hexagongrid", title: agent == "claude" ? "Claude" : "ChatGPT",
                                   detail: "Your own account, running on your server.")
                    }
                    ForEach(messages) { m in ChatBubble(text: m.text, mine: m.role == "owner", time: m.createdAt, failed: m.role == "error") }
                    if waiting {
                        HStack { TypingDots(); Spacer() }
                    }
                    if let error { ErrorBanner(text: error) }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 14).padding(.top, 8)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.count) { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
        }
        .safeAreaInset(edge: .bottom) {
            GlassEffectContainer(spacing: 10) {
                HStack(alignment: .bottom, spacing: 10) {
                    TextField("Message \(agent == "claude" ? "Claude" : "ChatGPT")…", text: $text, axis: .vertical)
                        .lineLimit(1...6)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22, style: .continuous))
                    Button(action: send) { Image(systemName: "arrow.up").font(.title3.weight(.bold)).frame(width: 46, height: 46) }
                        .buttonStyle(.glassProminent).buttonBorderShape(.circle)
                        .disabled(text.trimmed.isEmpty || waiting)
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 6)
        }
        .navigationTitle(title.isEmpty ? (agent == "claude" ? "Claude" : "ChatGPT") : title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        guard let id = threadId else { return }
        do {
            let d: AIThreadDetail = try await API.shared.get("/api/ai/threads/\(id)")
            messages = d.messages; title = d.thread.title
        } catch { self.error = error.localizedDescription }
    }

    private func send() {
        let t = text.trimmed
        guard !t.isEmpty else { return }
        text = ""; error = nil; waiting = true
        messages.append(AIMsg(id: "local-\(UUID())", role: "owner", text: t, createdAt: Date(), durationMs: nil))
        Task {
            do {
                // A full answer can take minutes (the agent may read files, browse, run tools).
                let r: AIReply = threadId == nil
                    ? try await API.shared.postSlow("/api/ai/threads", ["agent": agent, "text": t], as: AIReply.self)
                    : try await API.shared.postSlow("/api/ai/threads/\(threadId!)/messages", ["text": t], as: AIReply.self)
                threadId = r.threadId
                messages.removeAll { $0.id.hasPrefix("local-") }
                messages.append(r.owner); messages.append(r.reply)
                if title.isEmpty { title = String(t.prefix(40)) }
            } catch {
                self.error = error.localizedDescription
            }
            waiting = false
        }
    }
}
