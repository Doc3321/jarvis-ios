import FamilyControls
import ManagedSettings
import SwiftUI

/// Minimal phone: pick distracting apps once; Jarvis locks them (Screen Time shield) now, for a while, or until you've
/// done something ("Instagram stays locked until you log the gym"). Uses Apple's Screen Time API: the app never sees
/// which apps you picked (opaque tokens), and iOS shows its own lock screen on them.
///
/// Note: TestFlight builds need Apple to approve the Family Controls capability for this app. Until then the screen
/// explains that and nothing breaks.
@MainActor @Observable
final class MinimalMode {
    static let shared = MinimalMode()

    var selection = FamilyActivitySelection() { didSet { save() } }
    private(set) var lockedUntil: Date?
    private(set) var lockReason: String?
    var status: String?
    private let store = ManagedSettingsStore(named: .init("jarvis.minimal"))
    private let key = "minimal.selection"

    init() {
        if let d = UserDefaults.standard.data(forKey: key), let s = try? JSONDecoder().decode(FamilyActivitySelection.self, from: d) { selection = s }
        if let t = UserDefaults.standard.object(forKey: "minimal.until") as? Date, t > Date() { lockedUntil = t; lockReason = UserDefaults.standard.string(forKey: "minimal.reason") }
    }

    var authorized: Bool { AuthorizationCenter.shared.authorizationStatus == .approved }
    var isLocked: Bool { if let u = lockedUntil { return u > Date() }; return false }
    var pickedCount: Int { selection.applicationTokens.count + selection.categoryTokens.count }

    func authorize() async {
        do { try await AuthorizationCenter.shared.requestAuthorization(for: .individual); status = nil }
        catch { status = "Screen Time access isn't available yet (\(error.localizedDescription)). TestFlight builds need Apple's approval for this feature." }
    }

    /// Locks the picked apps until `until` (a far date = until unlocked by finishing the condition).
    func lock(until: Date, reason: String) {
        store.shield.applications = selection.applicationTokens.isEmpty ? nil : selection.applicationTokens
        store.shield.applicationCategories = selection.categoryTokens.isEmpty ? nil : .specific(selection.categoryTokens)
        lockedUntil = until
        lockReason = reason
        UserDefaults.standard.set(until, forKey: "minimal.until")
        UserDefaults.standard.set(reason, forKey: "minimal.reason")
    }

    func unlock() {
        store.clearAllSettings()
        lockedUntil = nil
        lockReason = nil
        UserDefaults.standard.removeObject(forKey: "minimal.until")
        UserDefaults.standard.removeObject(forKey: "minimal.reason")
    }

    /// Called on launch/foreground: timed locks end on their own.
    func refresh() { if let u = lockedUntil, u <= Date() { unlock() } }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(selection), forKey: key) }
}

struct MinimalModeView: View {
    @State private var mode = MinimalMode.shared
    @State private var picking = false
    @State private var minutes = 60

    var body: some View {
        Form {
            if let s = mode.status { Section { ErrorBanner(text: s) } }
            Section {
                if mode.isLocked, let u = mode.lockedUntil {
                    Label(u > Date().addingTimeInterval(86400 * 300) ? "Locked: \(mode.lockReason ?? "")" : "Locked until \(u.clock)", systemImage: "lock.fill")
                        .foregroundStyle(Theme.accent)
                    Button("Unlock now", role: .destructive) { mode.unlock() }
                } else {
                    Text("Your picked apps are open.").foregroundStyle(.secondary)
                }
            } header: { Text("Now") }

            Section {
                Button(mode.pickedCount == 0 ? "Pick distracting apps" : "\(mode.pickedCount) apps / categories picked — change") {
                    Task { if !mode.authorized { await mode.authorize() }; if mode.authorized { picking = true } }
                }
            } header: { Text("Apps to lock") } footer: { Text("Jarvis never sees which apps you pick; iOS keeps them as private tokens.") }

            Section("Lock") {
                Stepper("For \(minutes) minutes", value: $minutes, in: 15...480, step: 15)
                Button("Lock for \(minutes) min") { mode.lock(until: Date().addingTimeInterval(Double(minutes) * 60), reason: "Focus") }
                    .disabled(mode.pickedCount == 0)
                Button("Lock until I finish my morning mission") { mode.lock(until: .distantFuture, reason: "until the morning mission is done") }
                    .disabled(mode.pickedCount == 0)
            }
        }
        .navigationTitle("Minimal phone")
        .familyActivityPicker(isPresented: $picking, selection: $mode.selection)
        .onAppear { mode.refresh() }
    }
}
