import SwiftUI

@main
struct JarvisApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .tint(Theme.accent)
                .preferredColorScheme(ProcessInfo.processInfo.environment["JARVIS_DARK"] == "1" ? .dark : nil)
        }
    }
}

extension Notification.Name {
    /// CallKit answered a call: open the call screen (userInfo["id"]).
    static let jarvisOpenCall = Notification.Name("jarvis.openCall")
}

struct CallTarget: Identifiable, Hashable { let id: String }

struct RootView: View {
    @State private var signedIn = API.shared.hasSession
    @State private var tab = Config.demo ? (ProcessInfo.processInfo.environment["JARVIS_TAB"] ?? "inbox") : "inbox"
    @State private var showControl = Config.demo && ProcessInfo.processInfo.environment["JARVIS_CONTROL"] == "1"
    @State private var inbox = InboxModel()
    @State private var call: CallTarget?
    @State private var alarms = AlarmStore.shared
    @State private var router = AppRouter.shared
    @State private var quickVoice = VoiceSession()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if signedIn {
                tabs
            } else {
                LoginView { withAnimation { signedIn = true }; Task { await Notifications.requestAndRegister() } }
            }
        }
        .overlay { ToastOverlay() }
        // Every return to the app: an alarm that rang and isn't done reopens its mission; backups are re-booked.
        .onChange(of: scenePhase) { if scenePhase == .active && !Config.demo { Task { await alarms.refresh() } } }
        .onReceive(NotificationCenter.default.publisher(for: .jarvisSignedOut)) { _ in
            if !Config.demo { withAnimation { signedIn = false } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .jarvisOpenCall)) { n in
            if let id = n.userInfo?["id"] as? String { call = CallTarget(id: id) }
        }
        .fullScreenCover(isPresented: Binding(get: { signedIn && alarms.pending != nil && alarms.alarm(alarms.pending!.alarmId) != nil }, set: { _ in })) {
            if let p = alarms.pending, let a = alarms.alarm(p.alarmId) {
                WakeMissionView(alarm: a) { alarms.pending = nil }
            }
        }
        .fullScreenCover(isPresented: Binding(get: { signedIn && router.destination == .dock }, set: { if !$0 { router.destination = nil } })) {
            DockModeView()
        }
        .sheet(isPresented: Binding(get: { signedIn && router.destination == .voice }, set: { if !$0 { router.destination = nil; quickVoice.cancel() } })) {
            VoiceSheet(voice: quickVoice)
                .presentationDetents([.medium, .large])
                .presentationBackground(.clear)
                .task { await quickVoice.startConversation() }
        }
        // A tapped alert notification (cold launch or running): the exact item, fetched after sign-in.
        .sheet(isPresented: Binding(get: { signedIn && router.alertTarget != nil }, set: { if !$0 { router.destination = nil } })) {
            if let t = router.alertTarget {
                NavigationStack {
                    AlertDetailView(id: t.id, deliveryId: t.deliveryId)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { router.destination = nil } } }
                }
            }
        }
        .sheet(isPresented: Binding(get: { signedIn && router.destination == .browser }, set: { if !$0 { router.destination = nil } })) {
            NavigationStack { BrowserView().toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { router.destination = nil } } } }
        }
        .fullScreenCover(item: $call) { c in
            NavigationStack {
                WebScreen(path: "/call/\(c.id)?answer=1", title: "Call")
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { call = nil } } }
            }
        }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            Tab("Inbox", systemImage: "tray.full", value: "inbox") {
                InboxView(showControl: $showControl)
            }
            .badge(inbox.items.count)

            Tab("Talk", systemImage: "bubble.left.and.text.bubble.right", value: "talk") {
                TalkView(showControl: $showControl)
            }

            Tab("Activity", systemImage: "waveform.path.ecg", value: "activity") {
                ActivityView(showControl: $showControl)
            }

            Tab("Plan", systemImage: "calendar", value: "plan") {
                PlanView(showControl: $showControl)
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .environment(inbox)
        .sheet(isPresented: $showControl) {
            ControlView { API.shared.signOutLocally(); withAnimation { signedIn = false } }
        }
        .task {
            if !Config.demo { Places.shared.startMonitoring(); await HealthSync.shared.syncIfDue(); await AlarmStore.shared.refresh() }
        }
        .task {
            // Keeps the tab badge current even when Inbox isn't the visible tab.
            while !Task.isCancelled {
                await inbox.load()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }
}
