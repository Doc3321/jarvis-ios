import SwiftUI

/// Plan: today's commitments, goals, and the routines Jarvis runs on a schedule.
struct PlanView: View {
    @State private var today = Resource<Today>("/api/today")
    @State private var goals = Resource<[Goal]>("/api/goals")
    @State private var routines = Resource<[Routine]>("/api/routines")
    @State private var todos = Resource<[OwnerTodo]>("/api/tasks")
    @Binding var showControl: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    NavigationLink(value: Route.alarms) {
                        Card {
                            HStack {
                                Image(systemName: "alarm.fill").font(.title2).foregroundStyle(Theme.accent)
                                VStack(alignment: .leading) {
                                    Text("Mission alarms").font(.headline).foregroundStyle(.primary)
                                    Text(AlarmStore.shared.alarms.first(where: \.enabled).map { "\($0.timeText) · \($0.mission.title)" } ?? "Wake up only after push-ups or a scan").font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("plan.alarms")
                    NavigationLink(value: Route.finance) {
                        Card {
                            HStack {
                                Image(systemName: "chart.bar.doc.horizontal").font(.title2).foregroundStyle(Theme.accent)
                                VStack(alignment: .leading) {
                                    Text("Finance").font(.headline).foregroundStyle(.primary)
                                    Text("Company and private cash flow, anomalies").font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("plan.finance")
                    let ts = Array((todos.value ?? []).prefix(30))
                    if !ts.isEmpty {
                        SectionHeader(title: "To do", count: ts.count)
                        Card {
                            ForEach(ts) { t in
                                TodoRow(t: t) { await todos.load() }
                                if t.id != ts.last?.id { Divider() }
                            }
                        }
                    }
                    SectionHeader(title: "Today")
                    let cs = (today.value?.commitments ?? []).sorted { $0.startUtc < $1.startUtc }
                    if cs.isEmpty {
                        Card { Text("Nothing on the calendar.").foregroundStyle(.secondary) }
                    } else {
                        Card {
                            ForEach(cs) { c in
                                HStack(spacing: 12) {
                                    VStack(alignment: .trailing) {
                                        Text(c.startUtc.clock).font(.subheadline.weight(.semibold).monospacedDigit())
                                        Text(c.endUtc.clock).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                    .frame(width: 64, alignment: .trailing)
                                    RoundedRectangle(cornerRadius: 2).fill(c.protected ? Theme.ok : Theme.accent).frame(width: 4, height: 34)
                                    VStack(alignment: .leading) {
                                        Text(c.title).font(.headline)
                                        if c.protected { Text("Protected time").font(.caption).foregroundStyle(Theme.ok) }
                                    }
                                    Spacer()
                                }
                                if c.id != cs.last?.id { Divider() }
                            }
                        }
                    }

                    let gs = goals.value ?? []
                    if !gs.isEmpty {
                        SectionHeader(title: "Goals", count: gs.count)
                        ForEach(gs) { g in
                            NavigationLink(value: Route.goal(g.id)) {
                                Card {
                                    HStack {
                                        Text(g.title).font(.headline).foregroundStyle(.primary).multilineTextAlignment(.leading)
                                        Spacer()
                                        if g.importance == "High" { StatusPill(text: "High", color: Theme.urgent) }
                                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack {
                        SectionHeader(title: "Routines", count: routines.value?.count)
                        NavigationLink(value: Route.routines) { Text("Manage") }.font(.subheadline.weight(.semibold))
                    }
                    ForEach(routines.value ?? []) { r in RoutineRow(r: r) }
                    if routines.value?.isEmpty == true {
                        Card { Text("No routines yet. Say \"every morning at 8, triage my inbox\" in Talk, or add one under Manage.").foregroundStyle(.secondary) }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 30)
            }
            .navigationTitle("Plan")
            .toolbar { ControlButton(show: $showControl) }
            .navigationDestination(for: Route.self) { $0.view }
            .live(every: 30) {
                async let a: Void = today.load(); async let b: Void = goals.load(); async let c: Void = routines.load(); async let d: Void = todos.load()
                _ = await (a, b, c, d)
            }
        }
    }
}

/// One of the owner's own to-dos (GET /api/tasks): open the right page, then mark it done.
struct OwnerTodo: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let title: String
    let estimatedMinutes: Int?
    let openUrl: String?
}

struct TodoRow: View {
    let t: OwnerTodo
    let reload: () async -> Void
    @State private var busy = false
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(t.title).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                if let m = t.estimatedMinutes { Text("~\(m) min").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            if let s = t.openUrl, let u = URL(string: s) {
                Link("Open", destination: u).font(.subheadline.weight(.semibold))
            }
            Button {
                busy = true
                Task {
                    await Toaster.shared.run("Done") { try await API.shared.post("/api/tasks/\(t.id)/done") }
                    await reload()
                    busy = false
                }
            } label: { Text(busy ? "…" : "Done").font(.subheadline.weight(.semibold)) }
            .buttonStyle(.bordered).disabled(busy)
        }
        .padding(.vertical, 4)
    }
}

struct RoutineRow: View {
    let r: Routine
    var body: some View {
        Card(tint: r.isActive ? Theme.ok : .gray) {
            HStack {
                Text(r.name).font(.headline)
                Spacer()
                StatusPill(text: r.isActive ? r.schedule : "Paused", color: r.isActive ? Theme.ok : .secondary)
            }
            Text(r.instruction).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            HStack {
                if r.isActive { Text("Next \(r.nextRunAt.inTime)").font(.caption).foregroundStyle(.tertiary) }
                if let l = r.lastResult { Text("· \(l)").font(.caption).foregroundStyle(.tertiary).lineLimit(1) }
            }
        }
        .contextMenu {
            Button { Task { await Toaster.shared.run("Running now") { try await API.shared.post("/api/routines/\(r.id)/run") } } } label: { Label("Run now", systemImage: "play.fill") }
            if r.isActive {
                Button { Task { await Toaster.shared.run("Paused") { try await API.shared.post("/api/routines/\(r.id)/pause") } } } label: { Label("Pause", systemImage: "pause.fill") }
            } else {
                Button { Task { await Toaster.shared.run("Resumed") { try await API.shared.post("/api/routines/\(r.id)/resume") } } } label: { Label("Resume", systemImage: "play.circle") }
            }
        }
    }
}

/// Routines: create, run now, pause/resume.
struct RoutinesView: View {
    @State private var routines = Resource<[Routine]>("/api/routines")
    @State private var adding = false

    var body: some View {
        List {
            ForEach(routines.value ?? []) { r in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(r.name).font(.headline)
                        Spacer()
                        Text(r.kind).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(r.instruction).font(.subheadline).foregroundStyle(.secondary)
                    Text(r.isActive ? "\(r.schedule) · next \(r.nextRunAt.inTime)" : "Paused").font(.caption).foregroundStyle(r.isActive ? Theme.ok : .secondary)
                }
                .swipeActions(edge: .trailing) {
                    if r.isActive {
                        Button("Pause") { Task { await Toaster.shared.run("Paused") { try await API.shared.post("/api/routines/\(r.id)/pause") } } }.tint(.orange)
                    } else {
                        Button("Resume") { Task { await Toaster.shared.run("Resumed") { try await API.shared.post("/api/routines/\(r.id)/resume") } } }.tint(Theme.ok)
                    }
                }
                .swipeActions(edge: .leading) {
                    Button("Run now") { Task { await Toaster.shared.run("Running now") { try await API.shared.post("/api/routines/\(r.id)/run") } } }.tint(Theme.accent)
                }
            }
        }
        .navigationTitle("Routines")
        .toolbar { Button { adding = true } label: { Image(systemName: "plus") } }
        .live(routines, every: 30)
        .sheet(isPresented: $adding) { NewRoutineSheet() }
    }
}

struct NewRoutineSheet: View {
    @State private var name = ""
    @State private var instruction = ""
    @State private var kind = "compose"
    @State private var cadence = "daily"
    @State private var time = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: Date())!
    @State private var hours = 6
    @State private var weekday = "sun"
    @Environment(\.dismiss) private var dismiss

    private var schedule: String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: time)
        let hm = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        switch cadence {
        case "weekdays": return "weekdays \(hm)"
        case "weekly": return "weekly \(weekday) \(hm)"
        case "hours": return "every \(hours)h"
        default: return "daily \(hm)"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("What") {
                    TextField("Name", text: $name)
                    TextField("What should he do?", text: $instruction, axis: .vertical).lineLimit(2...6)
                    Picker("Kind", selection: $kind) {
                        Text("Write me a note").tag("compose")
                        Text("Research the web").tag("research")
                        Text("Agent task (browser, email)").tag("agent")
                    }
                }
                Section("When") {
                    Picker("Repeat", selection: $cadence) {
                        Text("Every day").tag("daily")
                        Text("Sun–Thu").tag("weekdays")
                        Text("Weekly").tag("weekly")
                        Text("Every few hours").tag("hours")
                    }
                    if cadence == "hours" {
                        Stepper("Every \(hours) hours", value: $hours, in: 1...24)
                    } else {
                        DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                    }
                    if cadence == "weekly" {
                        Picker("Day", selection: $weekday) {
                            ForEach(["sun", "mon", "tue", "wed", "thu", "fri", "sat"], id: \.self) { Text($0.capitalized).tag($0) }
                        }
                    }
                    Text(schedule).font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("New routine")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        let body = ["name": name.trimmed, "instruction": instruction.trimmed, "schedule": schedule, "kind": kind]
                        Task { await Toaster.shared.run("Routine added") { try await API.shared.post("/api/routines", body) } }
                        dismiss()
                    }
                    .disabled(name.trimmed.isEmpty || instruction.trimmed.isEmpty)
                }
            }
        }
    }
}
