import ActivityKit
import AlarmKit
import AppIntents
import Foundation
import Observation
import SwiftUI

/// Mission alarms (iOS 26 AlarmKit): real alarms that ring through silent mode and Focus, full screen on the lock screen.
/// iOS always offers Stop on the system alarm screen, so "can't turn it off" is done the way mission-alarm apps do it:
/// each wake-up also schedules backup alarms one minute apart, and Stop only reschedules the next one. Only finishing the
/// mission in the app (push-ups counted by the camera, scanning the registered barcode, or a math fallback) cancels them.
///
/// State machine per wake-up: scheduled → ringing → (mission in progress) → done | (stopped → backup ringing …).
enum WakeMission: String, Codable, CaseIterable, Identifiable, Sendable {
    case pushups, squats, barcode, math
    var id: String { rawValue }
    var title: String {
        switch self {
        case .pushups: "Push-ups"
        case .squats: "Squats"
        case .barcode: "Scan a barcode"
        case .math: "Math"
        }
    }
    var symbol: String {
        switch self {
        case .pushups: "figure.strengthtraining.functional"
        case .squats: "figure.cross.training"
        case .barcode: "barcode.viewfinder"
        case .math: "function"
        }
    }
}

struct MissionAlarm: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var hour = 7
    var minute = 0
    var weekdays: Set<Int> = [1, 2, 3, 4, 5]          // Calendar weekday numbers: 1 = Sunday … 7 = Saturday
    var mission: WakeMission = .pushups
    var reps = 20
    var barcode: String?                               // the code to scan, registered at setup
    var label = "Wake up"
    var morningBrief = true                            // Jarvis talks you through the day after the mission
    var enabled = true

    var timeText: String { String(format: "%02d:%02d", hour, minute) }
    var daysText: String {
        if weekdays.count == 7 { return "Every day" }
        if weekdays == [1, 2, 3, 4, 5] { return "Sun–Thu" }
        if weekdays.isEmpty { return "Once" }
        let names = Calendar.current.shortWeekdaySymbols
        return weekdays.sorted().map { names[$0 - 1] }.joined(separator: " ")
    }
}

struct JarvisAlarmMetadata: AlarmMetadata {
    var alarmId: String
    var isBackup: Bool
}

/// The open mission (set when an alarm fires and its button opens the app). Persisted so a relaunch still shows it.
struct PendingMission: Codable, Equatable, Sendable {
    var alarmId: String
    var since: Date
}

@MainActor @Observable
final class AlarmStore {
    static let shared = AlarmStore()

    private(set) var alarms: [MissionAlarm] = []
    private(set) var authorized = false
    var pending: PendingMission? { didSet { savePending() } }
    var lastError: String?

    private let key = "missionAlarms.v1"
    private let pendingKey = "missionAlarms.pending"
    private let completedKey = "missionAlarms.completedAt"
    private let backupKey = "missionAlarms.backups"     // [alarmId: [system alarm ids]]
    private let backupCount = 10                       // ten backups two minutes apart (plus one more on each Stop)
    private let backupGap: TimeInterval = 120
    private let armedKey = "missionAlarms.armedFor"     // [alarmId: fire time the booked backups belong to]

    init() {
        if let d = UserDefaults.standard.data(forKey: key), let a = try? JSONDecoder().decode([MissionAlarm].self, from: d) { alarms = a }
        if let d = UserDefaults.standard.data(forKey: pendingKey), let p = try? JSONDecoder().decode(PendingMission.self, from: d) { pending = p }
    }

    func alarm(_ id: String) -> MissionAlarm? { alarms.first { $0.id.uuidString == id } }

    func authorize() async -> Bool {
        do {
            let state = try await AlarmManager.shared.requestAuthorization()
            authorized = state == .authorized
        } catch {
            lastError = error.localizedDescription
            authorized = false
        }
        return authorized
    }

    func save(_ a: MissionAlarm) async {
        if let i = alarms.firstIndex(where: { $0.id == a.id }) { alarms[i] = a } else { alarms.append(a) }
        persist()
        await reschedule(a)
    }

    /// On every launch / return to the app: re-book backups for the next wake-up if the booked ones are used up, and open
    /// the mission if an alarm rang recently and its mission isn't done (even if the alarm's buttons never reached the app).
    func refresh() async {
        let now = Date()
        for a in alarms where a.enabled {
            let id = a.id.uuidString
            if let last = Self.lastFire(a, before: now), now.timeIntervalSince(last) < 60 * 60,
               (completedAt(id) ?? .distantPast) < last, pending == nil {
                pending = PendingMission(alarmId: id, since: last)
            }
            let armed = armedFor(id)
            if pending?.alarmId != id, armed == nil || armed! < now.addingTimeInterval(-Double(backupCount + 1) * backupGap) { await prearm(a) }
        }
    }

    func delete(_ a: MissionAlarm) async {
        alarms.removeAll { $0.id == a.id }
        persist()
        cancelSystem(a.id)
        cancelBackups(a.id.uuidString)
    }

    // MARK: scheduling

    private func reschedule(_ a: MissionAlarm) async {
        cancelSystem(a.id)
        guard a.enabled else { cancelBackups(a.id.uuidString); return }
        let ok = authorized ? true : await authorize()
        guard ok else { lastError = "Allow Alarms for Jarvis in Settings."; return }
        let time = Alarm.Schedule.Relative.Time(hour: a.hour, minute: a.minute)
        let recurrence: Alarm.Schedule.Relative.Recurrence = a.weekdays.isEmpty ? .never : .weekly(a.weekdays.sorted().compactMap(Self.weekday))
        do {
            try await schedule(id: a.id, alarm: a, schedule: .relative(.init(time: time, repeats: recurrence)), backup: false)
            lastError = nil
            await prearm(a)
        } catch {
            lastError = "Couldn't set the alarm: \(error.localizedDescription)"
        }
    }

    private func schedule(id: UUID, alarm a: MissionAlarm, schedule: Alarm.Schedule, backup: Bool) async throws {
        let stop = AlarmButton(text: backup ? "Snooze 1 min" : "Stop", textColor: .white, systemImageName: "moon.zzz")
        let open = AlarmButton(text: "Start mission", textColor: .white, systemImageName: a.mission.symbol)
        let alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: backup ? "Still in bed? \(a.label)" : a.label),
                                            stopButton: stop, secondaryButton: open, secondaryButtonBehavior: .custom)
        let attributes = AlarmAttributes<JarvisAlarmMetadata>(presentation: AlarmPresentation(alert: alert),
                                                              metadata: JarvisAlarmMetadata(alarmId: a.id.uuidString, isBackup: backup),
                                                              tintColor: Theme.accent)
        let config = AlarmManager.AlarmConfiguration<JarvisAlarmMetadata>(
            schedule: schedule,
            attributes: attributes,
            stopIntent: AlarmStoppedIntent(alarmId: a.id.uuidString),
            secondaryIntent: StartMissionIntent(alarmId: a.id.uuidString))
        _ = try await AlarmManager.shared.schedule(id: id, configuration: config)
    }

    /// Books the backups for the NEXT wake-up right away (every 2 minutes for 20 minutes after it), so the alarm keeps
    /// coming back even if Stop is pressed or the app never runs. Only finishing the mission cancels them.
    func prearm(_ a: MissionAlarm) async {
        let id = a.id.uuidString
        cancelBackups(id)
        guard a.enabled, let fire = Self.nextFire(a, after: Date()) else { return }
        var ids: [String] = []
        for k in 1...backupCount {
            let bid = UUID()
            do {
                try await schedule(id: bid, alarm: a, schedule: .fixed(fire.addingTimeInterval(Double(k) * backupGap)), backup: true)
                ids.append(bid.uuidString)
            } catch { lastError = "Couldn't book the backup alarms: \(error.localizedDescription)"; break }
        }
        var all = backups(); all[id] = ids; setBackups(all)
        var armed = (UserDefaults.standard.dictionary(forKey: armedKey) as? [String: Double]) ?? [:]
        armed[id] = fire.timeIntervalSince1970
        UserDefaults.standard.set(armed, forKey: armedKey)
    }

    private func armedFor(_ id: String) -> Date? {
        ((UserDefaults.standard.dictionary(forKey: armedKey) as? [String: Double])?[id]).map(Date.init(timeIntervalSince1970:))
    }

    /// Next ring time strictly after `date` (the alarm's own time on one of its weekdays; any day if it has none).
    static func nextFire(_ a: MissionAlarm, after date: Date) -> Date? {
        let cal = Calendar.current
        for dayOffset in 0...7 {
            guard let day = cal.date(byAdding: .day, value: dayOffset, to: cal.startOfDay(for: date)),
                  let t = cal.date(bySettingHour: a.hour, minute: a.minute, second: 0, of: day) else { continue }
            if t > date && (a.weekdays.isEmpty || a.weekdays.contains(cal.component(.weekday, from: t))) { return t }
        }
        return nil
    }

    /// Most recent ring time at or before `date`.
    static func lastFire(_ a: MissionAlarm, before date: Date) -> Date? {
        let cal = Calendar.current
        for dayOffset in 0...7 {
            guard let day = cal.date(byAdding: .day, value: -dayOffset, to: cal.startOfDay(for: date)),
                  let t = cal.date(bySettingHour: a.hour, minute: a.minute, second: 0, of: day) else { continue }
            if t <= date && (a.weekdays.isEmpty || a.weekdays.contains(cal.component(.weekday, from: t))) { return t }
        }
        return nil
    }

    /// Called when the alarm rings (via either button): opens the mission; the backups are already booked.
    func armBackups(for alarmId: String) async {
        guard let a = alarm(alarmId) else { return }
        if let done = completedAt(alarmId), Date().timeIntervalSince(done) < 30 * 60 { return }
        if pending == nil || pending?.alarmId != alarmId { pending = PendingMission(alarmId: alarmId, since: Date()) }
        var ids = backups()[alarmId] ?? []
        guard ids.count < backupCount else { return }
        for k in (ids.count + 1)...backupCount {
            let id = UUID()
            do {
                try await schedule(id: id, alarm: a, schedule: .fixed(Date().addingTimeInterval(Double(k) * 60)), backup: true)
                ids.append(id.uuidString)
            } catch { lastError = error.localizedDescription; break }
        }
        var all = backups(); all[alarmId] = ids; setBackups(all)
    }

    /// Stop was pressed: if the mission isn't done, push one more backup to the end so it never runs out.
    func stopped(_ alarmId: String) async {
        // Ignore the Stop of a backup that was already in flight when the mission finished.
        if let done = completedAt(alarmId), Date().timeIntervalSince(done) < 30 * 60 { return }
        guard let a = alarm(alarmId) else { return }
        await armBackups(for: alarmId)
        let id = UUID()
        let last = (backups()[alarmId]?.count ?? 0)
        try? await schedule(id: id, alarm: a, schedule: .fixed(Date().addingTimeInterval(Double(last + 1) * 60)), backup: true)
        var all = backups(); all[alarmId, default: []].append(id.uuidString); setBackups(all)
    }

    /// Mission finished: cancel every backup and close the wake-up.
    func completed(_ alarmId: String) {
        cancelBackups(alarmId)
        var c = (UserDefaults.standard.dictionary(forKey: completedKey) as? [String: Double]) ?? [:]
        c[alarmId] = Date().timeIntervalSince1970
        UserDefaults.standard.set(c, forKey: completedKey)
        if let a = alarm(alarmId), a.weekdays.isEmpty, let i = alarms.firstIndex(of: a) { alarms[i].enabled = false; persist() }
        pending = nil
        // Book the backups for the next wake-up (repeating alarms).
        if let a = alarm(alarmId), a.enabled { Task { await self.prearm(a) } }
        if MinimalMode.shared.lockReason?.contains("morning mission") == true { MinimalMode.shared.unlock() }
    }

    private func completedAt(_ alarmId: String) -> Date? {
        ((UserDefaults.standard.dictionary(forKey: completedKey) as? [String: Double])?[alarmId]).map(Date.init(timeIntervalSince1970:))
    }

    private func cancelBackups(_ alarmId: String) {
        for s in backups()[alarmId] ?? [] { if let u = UUID(uuidString: s) { try? AlarmManager.shared.cancel(id: u) } }
        var all = backups(); all[alarmId] = nil; setBackups(all)
    }

    private func cancelSystem(_ id: UUID) { try? AlarmManager.shared.cancel(id: id) }

    private func backups() -> [String: [String]] { (UserDefaults.standard.dictionary(forKey: backupKey) as? [String: [String]]) ?? [:] }
    private func setBackups(_ b: [String: [String]]) { UserDefaults.standard.set(b, forKey: backupKey) }
    private func persist() { UserDefaults.standard.set(try? JSONEncoder().encode(alarms), forKey: key) }
    private func savePending() {
        if let p = pending { UserDefaults.standard.set(try? JSONEncoder().encode(p), forKey: pendingKey) } else { UserDefaults.standard.removeObject(forKey: pendingKey) }
    }

    static func weekday(_ n: Int) -> Locale.Weekday? {
        [1: .sunday, 2: .monday, 3: .tuesday, 4: .wednesday, 5: .thursday, 6: .friday, 7: .saturday][n]
    }
}

/// "Start mission" on the alarm: opens Jarvis on the mission screen.
struct StartMissionIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Start mission"
    static let openAppWhenRun = true
    @Parameter(title: "Alarm") var alarmId: String

    init() {}
    init(alarmId: String) { self.alarmId = alarmId }

    @MainActor
    func perform() async throws -> some IntentResult {
        await AlarmStore.shared.armBackups(for: alarmId)
        return .result()
    }
}

/// Stop on the alarm: unless the mission is done, the next backup is already waiting.
struct AlarmStoppedIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop alarm"
    static let openAppWhenRun = false
    @Parameter(title: "Alarm") var alarmId: String

    init() {}
    init(alarmId: String) { self.alarmId = alarmId }

    @MainActor
    func perform() async throws -> some IntentResult {
        await AlarmStore.shared.stopped(alarmId)
        return .result()
    }
}
