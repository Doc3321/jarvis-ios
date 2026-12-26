import SwiftUI

/// One decision: what happened, what Jarvis prepared, and the owner's options (or a custom instruction).
struct DecisionView: View {
    let id: String
    @State private var res: Resource<DecisionDetail>
    @State private var custom = ""
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss

    init(id: String) {
        self.id = id
        _res = State(initialValue: Resource("/api/decisions/\(id)"))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let e = res.error, res.value == nil { ErrorBanner(text: e) }
                if let d = res.value {
                    let open = d.decision.status == "Pending" || d.decision.status == "Deferred"
                    VStack(alignment: .leading, spacing: 8) {
                        if let dl = d.decision.deadlineUtc { StatusPill(text: "due \(dl.inTime)", color: Theme.urgent) }
                        Text(d.decision.question).font(.title2.weight(.semibold))
                        if !d.decision.context.isEmpty { Text(d.decision.context).foregroundStyle(.secondary) }
                    }

                    if open {
                        VStack(spacing: 10) {
                            ForEach(d.options) { o in
                                Button { act("Chose: \(o.label)") { try await API.shared.post("/api/decisions/\(id)/answer", ["option": o.key, "clientRequestId": clientId()]) } } label: {
                                    Text(o.label).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 4)
                                }
                                .buttonStyle(.pill)
                                .controlSize(.large)
                            }
                        }
                        Card {
                            Text("Or tell him what to do").font(.subheadline.weight(.semibold))
                            TextField("e.g. ask for Thursday instead", text: $custom, axis: .vertical)
                                .lineLimit(1...4)
                                .padding(.horizontal, 16).padding(.vertical, 11).background(Theme.raised, in: .rect(cornerRadius: 22, style: .continuous))
                            Button("Update the action") { act("Instruction saved; continuing from there") { try await API.shared.post("/api/decisions/\(id)/answer", ["text": custom, "clientRequestId": clientId()]) } }
                                .buttonStyle(.quiet)
                                .disabled(custom.trimmed.isEmpty)
                        }
                        HStack(spacing: 10) {
                            Button("Remind me in 1h") {
                                let until = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
                                act("Deferred one hour") { try await API.shared.post("/api/decisions/\(id)/defer", ["untilUtc": until]) }
                            }
                            .buttonStyle(.quiet).frame(maxWidth: .infinity)
                            Button("Could have waited") { act("Next time something like this won't interrupt you") { try await API.shared.post("/api/decisions/\(id)/could-have-waited") } }
                                .buttonStyle(.quiet).frame(maxWidth: .infinity)
                        }
                        .disabled(busy)
                    } else {
                        Card {
                            Label("Answered", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(Theme.ok)
                            if let a = d.decision.answerText ?? d.decision.answerOption { Text(a) }
                            if let at = d.decision.answeredAt { Text(at.ago).font(.caption).foregroundStyle(.secondary) }
                        }
                    }

                    if !d.artifacts.isEmpty {
                        SectionHeader(title: "What he prepared")
                        ForEach(d.artifacts) { a in
                            Card {
                                Text(a.title).font(.headline)
                                Text(a.content).font(.callout).textSelection(.enabled)
                            }
                        }
                    }
                    if let w = d.why {
                        SectionHeader(title: "Why you're seeing this")
                        Card {
                            WhyRow(label: "What happened", text: w.whatHappened)
                            WhyRow(label: "Why it matters", text: w.whyConnected)
                            WhyRow(label: "What he did", text: w.whatItDid)
                            if let s = w.stillOpen { WhyRow(label: "Still open", text: s) }
                        }
                    }
                }
            }
            .padding(16)
        }
        .navigationTitle("Decision")
        .navigationBarTitleDisplayMode(.inline)
        .live(res, every: 10)
    }

    private func act(_ success: String, _ work: @escaping () async throws -> Void) {
        busy = true
        Task {
            await Toaster.shared.run(success, work)
            busy = false
            await res.load()
        }
    }
}

struct WhyRow: View {
    let label: String
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).font(.callout)
        }
    }
}
