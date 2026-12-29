import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct JarvisWidgetBundle: WidgetBundle {
    var body: some Widget {
        InboxWidget()
        TalkControl()
        AgentLiveActivity()
    }
}

// MARK: Control Center / Action button / lock screen controls

struct TalkControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "jarvis.talk") {
            ControlWidgetButton(action: TalkToJarvisIntent()) {
                Label("Talk to Jarvis", systemImage: "waveform")
            }
        }
        .displayName("Talk to Jarvis")
        .description("Open Jarvis listening.")
    }
}

// MARK: What needs me (home + lock screen)

struct InboxEntry: TimelineEntry {
    let date: Date
    let count: Int?
    let top: String?
    var next: [String] = []         // what waits, most urgent first (medium)
    var working = 0                 // agents busy right now (medium)
}

struct InboxProvider: TimelineProvider {
    func placeholder(in context: Context) -> InboxEntry { InboxEntry(date: Date(), count: 2, top: "Sign the contract by 17:00", next: ["Sign the contract by 17:00", "Approve the reply to Sam"], working: 1) }
    func getSnapshot(in context: Context, completion: @escaping (InboxEntry) -> Void) { completion(placeholder(in: context)) }

    func getTimeline(in context: Context, completion: @escaping (Timeline<InboxEntry>) -> Void) {
        Task {
            var entry = InboxEntry(date: Date(), count: nil, top: nil)
            if let today = try? await API.shared.get("/api/today", as: Today.self) {
                let tasks = (try? await API.shared.get("/api/agent-tasks", as: [AgentTask].self)) ?? []
                let waiting = tasks.filter { $0.status == "WaitingApproval" || $0.status == "WaitingOwner" }
                entry = InboxEntry(date: Date(), count: today.decisions.count + waiting.count,
                                   top: today.decisions.first?.question ?? waiting.first.map { $0.help ?? $0.title },
                                   next: Array((today.decisions.map(\.question) + waiting.map { $0.approval?.summary ?? $0.help ?? $0.title }).prefix(3)),
                                   working: tasks.filter { $0.status == "Running" }.count)
            }
            completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(15 * 60))))
        }
    }
}

struct InboxWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "jarvis.inbox", provider: InboxProvider()) { e in
            InboxWidgetView(entry: e).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("What needs me")
        .description("Things waiting for your call.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct InboxWidgetView: View {
    let entry: InboxEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: "sparkles").font(.caption)
                    Text(entry.count.map(String.init) ?? "–").font(.title3.weight(.semibold))
                }
            }
        case .accessoryInline:
            Label(entry.count.map { $0 == 0 ? "Nothing needs you" : "\($0) need you" } ?? "Jarvis", systemImage: "sparkles")
        case .accessoryRectangular:
            VStack(alignment: .leading) {
                Text(entry.count.map { $0 == 0 ? "All clear" : "\($0) need you" } ?? "Jarvis").font(.headline)
                if let t = entry.top { Text(t).font(.caption).lineLimit(2) }
            }
        case .systemMedium:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Jarvis", systemImage: "sparkles").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    if entry.working > 0 { Text("\(entry.working) working").font(.caption).foregroundStyle(.secondary) }
                    Button(intent: TalkToJarvisIntent()) { Image(systemName: "waveform") }
                        .buttonStyle(.bordered).buttonBorderShape(.circle).controlSize(.small)
                        .accessibilityLabel("Talk to Jarvis")
                }
                if entry.count == nil {
                    Text("Couldn't reach Jarvis.").font(.subheadline).foregroundStyle(.secondary)
                } else if entry.next.isEmpty {
                    Text("Nothing needs you").font(.headline)
                } else {
                    ForEach(Array(entry.next.enumerated()), id: \.offset) { _, t in Text(t).font(.subheadline).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        default:
            VStack(alignment: .leading, spacing: 6) {
                Label("Jarvis", systemImage: "sparkles").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(entry.count.map(String.init) ?? "–").font(.system(size: 44, weight: .semibold, design: .rounded))
                Text(entry.count == 0 ? "Nothing needs you" : (entry.top ?? "need you")).font(.caption).lineLimit(3)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

// MARK: Agent task Live Activity (lock screen + Dynamic Island)

struct AgentLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { ctx in
            HStack(spacing: 12) {
                Image(systemName: ctx.state.symbol).font(.title2).foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ctx.attributes.title).font(.headline).lineLimit(1)
                    Text(ctx.state.detail.isEmpty ? ctx.state.label : ctx.state.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Text(ctx.state.label).font(.caption.weight(.semibold))
            }
            .padding()
            .activityBackgroundTint(.black)
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: ctx.state.symbol).font(.title2).foregroundStyle(.white) }
                DynamicIslandExpandedRegion(.trailing) { Text(ctx.state.label).font(.caption.weight(.semibold)) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading) {
                        Text(ctx.attributes.title).font(.headline).lineLimit(1)
                        if !ctx.state.detail.isEmpty { Text(ctx.state.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                    }
                }
            } compactLeading: {
                Image(systemName: ctx.state.symbol).foregroundStyle(.white)
            } compactTrailing: {
                Text(ctx.state.label).font(.caption2).lineLimit(1).frame(maxWidth: 70)
            } minimal: {
                Image(systemName: ctx.state.symbol).foregroundStyle(.white)
            }
        }
    }
}
