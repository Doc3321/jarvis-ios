import Observation
import SwiftUI
import UIKit

/// The saved conversation: the newest page kept fresh, earlier pages on request.
@MainActor @Observable
final class ChatLog {
    private(set) var messages: [Message]?
    private(set) var error: String?
    private(set) var hasMore = false
    private(set) var loadingEarlier = false
    private var again: Task<Void, Never>?

    func load() async {
        again?.cancel()
        do {
            let page: [Message] = try await API.shared.get("/api/messages")
            let first = messages == nil
            let r = ChatRules.mergeLatest(messages ?? [], page)
            messages = r.messages
            if first || r.reset { hasMore = page.count >= ChatRules.page }
            error = nil
        } catch is CancellationError {
        } catch let e as URLError where e.code == .cancelled {
        } catch {
            self.error = error.localizedDescription
            // A restart or a lost connection passes: look again soon, without being asked.
            again = Task { try? await Task.sleep(for: .seconds(3)); if !Task.isCancelled { await load() } }
        }
    }

    func earlier() async {
        guard let oldest = messages?.first, !loadingEarlier else { return }
        loadingEarlier = true
        defer { loadingEarlier = false }
        // The phone keeps milliseconds, the server microseconds: ask from just after and let the merge drop the repeat.
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        do {
            let page: [Message] = try await API.shared.get("/api/messages?before=\(f.string(from: oldest.createdAt.addingTimeInterval(0.001)))")
            messages = ChatRules.merge(messages ?? [], page)
            hasMore = page.count >= ChatRules.page
        } catch is CancellationError {
        } catch { Toaster.shared.show(error.localizedDescription, error: true) }
    }

    func add(_ rows: [Message]) { messages = ChatRules.merge(messages ?? [], rows) }
}

/// Every conversation scrolls the same way. At the bottom it stays there while things arrive; scrolled up to read,
/// nothing moves under his finger, and a button leads back.
struct ChatScroll<Content: View>: View {
    let last: String?               // the newest row
    var own = 0                     // how many of his messages are on their way: a new one always goes to the bottom
    var keepPlace = false           // earlier messages are being added above
    @ViewBuilder let content: Content

    @State private var position = ScrollPosition(edge: .bottom)
    @State private var stick = true
    @State private var byHand = false
    @State private var fresh = false
    @State private var led: Date?       // when it last went to the bottom by itself

    var body: some View {
        ScrollView {
            content.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.top, for: .alignment)
        .defaultScrollAnchor(stick || keepPlace ? .bottom : .top, for: .sizeChanges)
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Bool.self) { Self.near($0) } action: { _, near in
            if near { stick = true; fresh = false } else if byHand { stick = false }
        }
        .onScrollPhaseChange { _, phase, context in
            byHand = phase == .interacting || phase == .decelerating
            if byHand || phase == .tracking { led = nil }
            guard phase == .idle else { return }
            let near = Self.near(context.geometry)
            if near { stick = true; fresh = false } else if let led, Date.now.timeIntervalSince(led) < 3 {
                // It went down by itself while rows were still being laid out: finish the way, he didn't scroll up.
                self.led = nil
                position.scrollTo(edge: .bottom)
            } else { stick = false }
        }
        .onChange(of: last) { if stick { toBottom() } else if !keepPlace { fresh = true } }
        .onChange(of: own) { old, new in if new > old { stick = true; toBottom() } }
        .overlay(alignment: .bottom) {
            if !stick {
                Button { stick = true; toBottom() } label: {
                    HStack(spacing: 6) { Image(systemName: "arrow.down"); if fresh { Text("New") } }
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                        .padding(.horizontal, 14).frame(minWidth: 44, minHeight: 44)
                        .background(Theme.raised, in: .capsule)
                        .overlay(Capsule().strokeBorder(Theme.hairline))
                }
                .buttonStyle(.plain)
                .padding(.bottom, 10)
                .accessibilityLabel(fresh ? "New messages below" : "Go to the newest message")
                .accessibilityIdentifier("chat.latest")
            }
        }
    }

    private func toBottom() {
        led = .now
        withAnimation(.snappy) { position.scrollTo(edge: .bottom) }
    }

    private static func near(_ g: ScrollGeometry) -> Bool {
        g.contentSize.height + g.contentInsets.bottom - g.contentOffset.y - g.containerSize.height < 120
    }
}

struct DayTitle: View {
    let date: Date
    var body: some View {
        Text(ChatRules.dayLabel(date)).font(.caption.weight(.semibold)).foregroundStyle(Theme.subtle)
            .frame(maxWidth: .infinity).padding(.vertical, 6).accessibilityAddTraits(.isHeader)
    }
}

// MARK: Text

/// Words as they should look: Jarvis's markdown drawn (never shown raw), his own exactly as typed. Every paragraph goes
/// in its own direction, so Hebrew and English can follow each other.
struct RichText: View {
    let text: String
    var markdown = true
    var fill = false                // reports use the full width; a bubble hugs its words

    var body: some View {
        let blocks = markdown ? ChatRules.markdown(text) : text.components(separatedBy: "\n").map { $0.trimmed.isEmpty ? ChatRules.Block.gap : .paragraph($0) }
        let first = ChatRules.isRTL(text)
        let wide = fill || blocks.contains { Self.words($0).map { !$0.trimmed.isEmpty && ChatRules.isRTL($0) != first } ?? false }
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                if let w = Self.words(b) {
                    block(b).frame(maxWidth: wide ? .infinity : nil, alignment: .leading)
                        .environment(\.layoutDirection, ChatRules.isRTL(w) ? .rightToLeft : .leftToRight)
                } else { block(b) }
            }
        }
        .multilineTextAlignment(.leading)
        .environment(\.layoutDirection, first ? .rightToLeft : .leftToRight)
        .tint(Theme.accent)
    }

    private static func words(_ b: ChatRules.Block) -> String? {
        switch b {
        case .heading(_, let t), .paragraph(let t), .quote(let t), .item(_, _, let t): t
        default: nil
        }
    }

    @ViewBuilder private func block(_ b: ChatRules.Block) -> some View {
        switch b {
        case .heading(let level, let t): Text(inline(t)).font(level == 1 ? .title3.weight(.semibold) : .headline).padding(.top, 6)
        case .paragraph(let t): Text(markdown ? inline(t) : Self.linked(AttributedString(t)))
        case .quote(let t): Text(inline(t)).foregroundStyle(Theme.muted)
        case .item(let marker, let depth, let t):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).foregroundStyle(Theme.muted).monospacedDigit()
                Text(inline(t))
            }
            .padding(.leading, CGFloat(depth) * 16)
        case .code(let t):
            ScrollView(.horizontal, showsIndicators: false) { Text(t).font(.footnote.monospaced()).padding(12) }
                .background(Theme.raised, in: .rect(cornerRadius: 12, style: .continuous))
                .environment(\.layoutDirection, .leftToRight)
        case .table(let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .topLeading, horizontalSpacing: 20, verticalSpacing: 8) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { y, r in
                        GridRow {
                            ForEach(Array(r.enumerated()), id: \.offset) { _, c in
                                Text(inline(c)).font(.subheadline.weight(y == 0 && rows.count > 1 ? .semibold : .regular)).frame(maxWidth: 220, alignment: .leading)
                            }
                        }
                        if y < rows.count - 1 { Divider().overlay(Theme.hairline) }
                    }
                }
            }
        case .rule: Divider().overlay(Theme.hairline).padding(.vertical, 6)
        case .gap: Color.clear.frame(height: 4)
        }
    }

    private func inline(_ s: String) -> AttributedString {
        // 2*3*4 is a sum, not emphasis.
        let src = s.contains("`") ? s : s.replacingOccurrences(of: #"(?<=[\p{L}\p{N}])\*(?=[\p{L}\p{N}])"#, with: #"\\*"#, options: .regularExpression)
        let a = (try? AttributedString(markdown: src, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        return Self.linked(a)
    }

    /// Plain web addresses can be tapped; anything that isn't a web address can't.
    private static func linked(_ a: AttributedString) -> AttributedString {
        var a = a
        for run in a.runs where run.link != nil && !["http", "https"].contains(run.link?.scheme?.lowercased() ?? "") { a[run.range].link = nil }
        let s = String(a.characters)
        guard s.contains("://") || s.contains("www."), let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return a }
        for m in d.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let u = m.url, ["http", "https"].contains(u.scheme?.lowercased() ?? ""), let r = Range(m.range, in: s) else { continue }
            let from = a.index(a.startIndex, offsetByCharacters: s.distance(from: s.startIndex, to: r.lowerBound))
            let to = a.index(from, offsetByCharacters: s.distance(from: r.lowerBound, to: r.upperBound))
            if a[from..<to].link == nil { a[from..<to].link = u }
        }
        return a
    }
}

extension View {
    /// Hold a message: copy exactly its words, or open them to select a part.
    func copyable(_ text: String) -> some View { modifier(CopyMenu(text: text)) }
}

private struct CopyMenu: ViewModifier {
    let text: String
    @State private var selecting = false
    func body(content: Content) -> some View {
        content
            .contextMenu {
                Button { UIPasteboard.general.string = text; Toaster.shared.show("Copied") } label: { Label("Copy", systemImage: "doc.on.doc") }
                Button { selecting = true } label: { Label("Select text", systemImage: "character.cursor.ibeam") }
                ShareLink(item: text)
            }
            .sheet(isPresented: $selecting) {
                NavigationStack {
                    SelectableText(text: text).padding(.horizontal, 16).background(Theme.surface)
                        .navigationTitle("Select text").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { selecting = false } } }
                }
                .presentationDetents([.medium, .large])
            }
    }
}

private struct SelectableText: UIViewRepresentable {
    let text: String
    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.isEditable = false
        v.backgroundColor = .clear
        v.textColor = UIColor(Theme.text)
        v.font = .preferredFont(forTextStyle: .body)
        v.adjustsFontForContentSizeCategory = true
        return v
    }
    func updateUIView(_ v: UITextView, context: Context) {
        if v.text != text { v.text = text; v.textAlignment = ChatRules.isRTL(text) ? .right : .left }
    }
}

// MARK: Reports

/// Under news that needed nothing from him. Twice on one kind and it waits for the morning brief instead of his phone.
struct KnewThat: View {
    let id: String
    @State private var said: String?
    @State private var busy = false

    var body: some View {
        if let said {
            Text(said).font(.caption).foregroundStyle(Theme.muted).accessibilityIdentifier("chat.knew.said")
        } else {
            Button("I knew that") {
                busy = true
                Task {
                    defer { busy = false }
                    do { said = try await API.shared.post("/api/messages/knew", KnewBody(clientMessageId: id), as: KnewResult.self).message }
                    catch { Toaster.shared.show(error.localizedDescription, error: true) }
                }
            }
            .buttonStyle(.plain).font(.caption).foregroundStyle(Theme.muted)
            .frame(minHeight: 44).contentShape(.rect).disabled(busy)
            .accessibilityIdentifier("chat.knew")
        }
    }
}

/// What an agent brought back, as one line. The full report opens on tap.
struct ReportRow: View {
    let report: ChatReport
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(tone).frame(width: 20)
                Text(report.title).font(.subheadline).foregroundStyle(Theme.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Text(report.at.clock).font(.caption2).foregroundStyle(Theme.subtle)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.subtle)
            }
            .padding(.horizontal, 16).frame(minHeight: 48)
            .background(Theme.surface, in: .rect(cornerRadius: Theme.bubble, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(word.isEmpty ? "Report" : word): \(report.title)")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("chat.report")
        .sheet(isPresented: $open) { ReportSheet(report: report, word: word) }
    }

    private var word: String {
        switch report.state { case .done: "Done"; case .failed: "Couldn't finish"; case .stopped: "Stopped"; case .note: "" }
    }
    private var icon: String {
        switch report.state { case .done: "checkmark"; case .failed: "exclamationmark.circle"; case .stopped: "minus"; case .note: "doc.text" }
    }
    private var tone: Color {
        switch report.state { case .done: Theme.ok; case .failed: Theme.waiting; default: Theme.muted }
    }
}

private struct ReportSheet: View {
    let report: ChatReport
    let word: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(report.title).font(.title2.weight(.semibold))
                        Text([word, report.at.formatted(date: .abbreviated, time: .shortened)].filter { !$0.isEmpty }.joined(separator: " · ")).font(.footnote).foregroundStyle(Theme.subtle)
                    }
                    if report.body.isEmpty { Text("There is no written report.").foregroundStyle(Theme.muted) } else { RichText(text: report.body, fill: true).textSelection(.enabled) }
                    if let id = report.agentId {
                        NavigationLink { AgentThreadView(threadId: id) } label: { Text("Open the conversation with the agent").frame(maxWidth: .infinity) }
                            .buttonStyle(.quiet).controlSize(.large)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.surface)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { UIPasteboard.general.string = report.body.isEmpty ? report.title : report.body; Toaster.shared.show("Copied") } label: { Image(systemName: "doc.on.doc") }
                        .accessibilityLabel("Copy the report")
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
