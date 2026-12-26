import AlarmKit
import Foundation
import ManagedSettings

/// Mission alarms and Minimal phone were removed from the app. Anything an older version already booked with iOS keeps
/// ringing (or keeps apps locked) on its own, so the first launch after the update cancels all of it, once.
enum LegacyCleanup {
    private static let doneKey = "legacy.alarmsAndLocksRemoved"

    @MainActor
    static func run() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: doneKey) else { return }
        var clean = true
        if d.object(forKey: "missionAlarms.v1") != nil {
            // Every alarm the old version booked: the alarms themselves and their backups.
            var ids = Set<UUID>()
            if let saved = d.data(forKey: "missionAlarms.v1"), let list = try? JSONDecoder().decode([SavedAlarm].self, from: saved) { ids.formUnion(list.map(\.id)) }
            for (_, backups) in (d.dictionary(forKey: "missionAlarms.backups") as? [String: [String]]) ?? [:] { ids.formUnion(backups.compactMap(UUID.init(uuidString:))) }
            for id in ids { try? AlarmManager.shared.stop(id: id); try? AlarmManager.shared.cancel(id: id) }
            do {
                for a in try AlarmManager.shared.alarms { try? AlarmManager.shared.stop(id: a.id); try AlarmManager.shared.cancel(id: a.id) }
            } catch { clean = false }     // try again on the next launch
        }
        if d.object(forKey: "minimal.selection") != nil || d.object(forKey: "minimal.until") != nil {
            ManagedSettingsStore(named: .init("jarvis.minimal")).clearAllSettings()
        }
        guard clean else { return }
        for k in ["missionAlarms.v1", "missionAlarms.pending", "missionAlarms.completedAt", "missionAlarms.backups", "missionAlarms.armedFor",
                  "minimal.selection", "minimal.until", "minimal.reason"] { d.removeObject(forKey: k) }
        d.set(true, forKey: doneKey)
    }

    private struct SavedAlarm: Decodable { let id: UUID }
}
