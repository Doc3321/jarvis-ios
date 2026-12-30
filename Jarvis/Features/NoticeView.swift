import SwiftUI

/// What a tapped notification opens: that one message, whole. The words from the lock screen show at once and stay if there
/// is no connection; the full text replaces them when it arrives.
struct NoticeView: View {
    let notice: Notice
    @State private var full: Message?
    @State private var loading = true
    @State private var failed = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(full?.text ?? notice.text)
                        .font(.body).foregroundStyle(Theme.text).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("notice.text")
                    if let at = full?.createdAt { Text(at, format: .dateTime.weekday().day().month().hour().minute()).font(.footnote).foregroundStyle(Theme.muted) }
                    if loading { ProgressView().accessibilityLabel("Loading the full message") }
                    if failed { Text("This is what the notification said. The full message couldn't be loaded.").font(.footnote).foregroundStyle(Theme.muted) }
                    if let full {
                        ForEach(ChatRules.links(full.linksJson).filter { $0.ref.hasPrefix("agent:") }, id: \.ref) { l in
                            NavigationLink(l.label) { AgentThreadView(threadId: String(l.ref.dropFirst(6))) }.buttonStyle(.quiet)
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.ground)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 12) {
                    if notice.aboutServers { Button("Open servers") { AppRouter.shared.open(.servers) }.buttonStyle(.quiet).accessibilityIdentifier("notice.servers") }
                    Button("Answer Jarvis") { AppRouter.shared.open(.talk) }.buttonStyle(.quiet).accessibilityIdentifier("notice.talk")
                }
                .frame(maxWidth: .infinity).padding(16).background(Theme.ground)
            }
            .navigationTitle("From Jarvis").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { AppRouter.shared.destination = nil } } }
        }
        .task(id: notice.key) { await load() }
    }

    private func load() async {
        full = nil; failed = false; loading = !notice.key.isEmpty
        guard loading else { return }
        var c = URLComponents(); c.queryItems = [URLQueryItem(name: "key", value: notice.key)]
        do { full = try await API.shared.get("/api/messages/one?" + (c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")) }
        catch is CancellationError { return }
        catch { failed = true }
        loading = false
    }
}
