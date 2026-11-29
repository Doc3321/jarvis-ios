import CoreLocation
import Foundation
import HealthKit
import Observation
import SwiftUI

/// Sends what the phone knows to Jarvis as short-lived context (POST /api/ios/context): arriving at / leaving your
/// places, last night's sleep and your steps. Jarvis uses it in answers and briefs ("you slept 5h, keep today light").
enum PhoneContext {
    static func send(_ kind: String, _ text: String, validHours: Int? = nil) async {
        guard !Config.demo else { return }
        try? await API.shared.send(API.shared.request("POST", "/api/ios/context", body: ContextBody(kind: kind, text: text, validHours: validHours)))
    }
}

private struct ContextBody: Encodable, Sendable { let kind: String; let text: String; let validHours: Int? }

// MARK: Places (geofences)

struct Place: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var latitude: Double
    var longitude: Double
    var radius: Double = 150
}

/// Your places (Home, Gym, Office…). iOS wakes Jarvis when you arrive or leave, even if the app is closed
/// (needs "Always" location access; uses the low-power region monitoring, not GPS tracking).
@MainActor @Observable
final class Places: NSObject, CLLocationManagerDelegate {
    static let shared = Places()
    private(set) var places: [Place] = []
    private(set) var status: CLAuthorizationStatus = .notDetermined
    var message: String?
    private let manager = CLLocationManager()
    private var pendingName: String?
    private let key = "places.v1"

    override init() {
        super.init()
        manager.delegate = self
        if let d = UserDefaults.standard.data(forKey: key), let p = try? JSONDecoder().decode([Place].self, from: d) { places = p }
        status = manager.authorizationStatus
    }

    func requestAlways() { manager.requestAlwaysAuthorization() }

    /// Saves where you are right now as a named place.
    func addHere(_ name: String) {
        pendingName = name
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.requestLocation()
    }

    func remove(_ p: Place) {
        places.removeAll { $0.id == p.id }
        for r in manager.monitoredRegions where r.identifier == p.id.uuidString { manager.stopMonitoring(for: r) }
        save()
    }

    func startMonitoring() {
        for p in places {
            let r = CLCircularRegion(center: CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude), radius: p.radius, identifier: p.id.uuidString)
            r.notifyOnEntry = true
            r.notifyOnExit = true
            manager.startMonitoring(for: r)
        }
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(places), forKey: key) }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        Task { @MainActor in self.status = s; if s == .authorizedAlways { self.startMonitoring() } }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in
            guard let name = self.pendingName else { return }
            self.pendingName = nil
            self.places.append(Place(name: name, latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude))
            self.save()
            self.message = "Saved \(name)"
            if self.status == .authorizedAlways { self.startMonitoring() } else { self.requestAlways() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.message = "Location: \(error.localizedDescription)"; self.pendingName = nil }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) { report(region, arrived: true) }
    nonisolated func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) { report(region, arrived: false) }

    nonisolated private func report(_ region: CLRegion, arrived: Bool) {
        Task { @MainActor in
            guard let p = self.places.first(where: { $0.id.uuidString == region.identifier }) else { return }
            let time = Date().formatted(date: .omitted, time: .shortened)
            await PhoneContext.send("location", arrived ? "Arrived at \(p.name) at \(time)" : "Left \(p.name) at \(time)", validHours: arrived ? 8 : 3)
        }
    }
}

// MARK: Health (sleep + steps + workouts)

@MainActor @Observable
final class HealthSync {
    static let shared = HealthSync()
    private let store = HKHealthStore()
    private(set) var lastSummary: String?
    var enabled: Bool { didSet { UserDefaults.standard.set(enabled, forKey: "health.enabled") } }

    init() { enabled = UserDefaults.standard.bool(forKey: "health.enabled") }

    var available: Bool { HKHealthStore.isHealthDataAvailable() }

    func authorize() async -> Bool {
        guard available else { return false }
        let types: Set<HKObjectType> = [HKCategoryType(.sleepAnalysis), HKQuantityType(.stepCount), HKQuantityType(.activeEnergyBurned), HKObjectType.workoutType()]
        do { try await store.requestAuthorization(toShare: [], read: types); enabled = true; return true } catch { return false }
    }

    /// Once a day (on app open): last night's sleep, yesterday's steps, today's steps so far, recent workouts.
    func syncIfDue() async {
        guard enabled, available, !Config.demo else { return }
        let day = Calendar.current.startOfDay(for: Date())
        if let last = UserDefaults.standard.object(forKey: "health.lastSync") as? Date, last >= day, lastSummary != nil { return }
        let summary = await summary()
        guard !summary.isEmpty else { return }
        lastSummary = summary
        await PhoneContext.send("health", summary, validHours: 24)
        UserDefaults.standard.set(Date(), forKey: "health.lastSync")
    }

    func summary() async -> String {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let yesterday = cal.date(byAdding: .day, value: -1, to: today)!
        var parts: [String] = []
        if let sleep = await sleepLastNight() { parts.append(sleep) }
        if let y = await steps(from: yesterday, to: today) { parts.append("Steps yesterday: \(y.formatted())") }
        if let t = await steps(from: today, to: Date()) { parts.append("Steps today so far: \(t.formatted())") }
        if let w = await workouts(since: yesterday) { parts.append(w) }
        return parts.joined(separator: ". ")
    }

    private func sleepLastNight() async -> String? {
        let end = Date()
        let start = end.addingTimeInterval(-18 * 3600)
        let samples: [HKCategorySample] = await withCheckedContinuation { c in
            let q = HKSampleQuery(sampleType: HKCategoryType(.sleepAnalysis), predicate: HKQuery.predicateForSamples(withStart: start, end: end),
                                  limit: HKObjectQueryNoLimit, sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { _, s, _ in
                c.resume(returning: (s as? [HKCategorySample]) ?? [])
            }
            store.execute(q)
        }
        let asleepValues: Set<Int> = [HKCategoryValueSleepAnalysis.asleepCore.rawValue, HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
                                      HKCategoryValueSleepAnalysis.asleepREM.rawValue, HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue]
        let asleep = samples.filter { asleepValues.contains($0.value) }
        guard let first = asleep.first, let last = asleep.last else { return nil }
        let total = asleep.reduce(0.0) { $0 + $1.endDate.timeIntervalSince($1.startDate) }
        let h = Int(total / 3600), m = Int(total.truncatingRemainder(dividingBy: 3600) / 60)
        return "Slept \(h)h \(m)m last night (\(first.startDate.formatted(date: .omitted, time: .shortened))–\(last.endDate.formatted(date: .omitted, time: .shortened)))"
    }

    private func steps(from: Date, to: Date) async -> Int? {
        await withCheckedContinuation { c in
            let q = HKStatisticsQuery(quantityType: HKQuantityType(.stepCount), quantitySamplePredicate: HKQuery.predicateForSamples(withStart: from, end: to), options: .cumulativeSum) { _, r, _ in
                c.resume(returning: r?.sumQuantity().map { Int($0.doubleValue(for: .count())) })
            }
            store.execute(q)
        }
    }

    private func workouts(since: Date) async -> String? {
        let ws: [HKWorkout] = await withCheckedContinuation { c in
            let q = HKSampleQuery(sampleType: .workoutType(), predicate: HKQuery.predicateForSamples(withStart: since, end: Date()), limit: 5,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)]) { _, s, _ in
                c.resume(returning: (s as? [HKWorkout]) ?? [])
            }
            store.execute(q)
        }
        guard !ws.isEmpty else { return nil }
        return "Workouts: " + ws.map { "\($0.workoutActivityType.name) \(Int($0.duration / 60)) min" }.joined(separator: ", ")
    }
}

extension HKWorkoutActivityType {
    var name: String {
        switch self {
        case .basketball: "basketball"
        case .running: "run"
        case .cycling: "ride"
        case .traditionalStrengthTraining, .functionalStrengthTraining: "strength"
        case .walking: "walk"
        case .swimming: "swim"
        case .highIntensityIntervalTraining: "HIIT"
        default: "workout"
        }
    }
}

// MARK: Screen

struct PhoneContextView: View {
    @State private var places = Places.shared
    @State private var health = HealthSync.shared
    @State private var newPlace = ""

    var body: some View {
        Form {
            Section {
                Toggle("Share sleep, steps and workouts", isOn: Binding(get: { health.enabled }, set: { on in
                    if on { Task { if await health.authorize() { await health.syncIfDue() } } } else { health.enabled = false }
                }))
                if let s = health.lastSummary { Text(s).font(.caption).foregroundStyle(.secondary) }
            } header: { Text("Health") } footer: { Text("Once a day Jarvis gets a one-line summary (sleep, steps, workouts) so he can plan around how you slept. Nothing else is read.") }

            Section {
                ForEach(places.places) { p in
                    Label(p.name, systemImage: "mappin.circle.fill")
                        .swipeActions { Button("Delete", role: .destructive) { places.remove(p) } }
                }
                HStack {
                    TextField("Name this place (e.g. Gym)", text: $newPlace)
                    Button("Save here") { places.addHere(newPlace.trimmed); newPlace = "" }
                        .disabled(newPlace.trimmed.isEmpty)
                }
                if let m = places.message { Text(m).font(.caption).foregroundStyle(.secondary) }
                if places.status != .authorizedAlways && !places.places.isEmpty {
                    Button("Allow \"Always\" location so arrivals work") { places.requestAlways() }
                }
            } header: { Text("Places") } footer: { Text("When you arrive or leave, Jarvis knows (\"arrived at Gym 18:05\"). Uses iOS's low-power place alerts, not continuous tracking.") }
        }
        .navigationTitle("Phone context")
    }
}
