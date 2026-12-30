import SwiftUI

@main
struct JarvisApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() { Theme.applySystemBars() }

    var body: some Scene {
        WindowGroup {
            RootView()
                .tint(Theme.accent)
                .preferredColorScheme(.dark)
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
    @State private var router = AppRouter.shared
    @State private var quickVoice = VoiceSession()

    var body: some View {
        Group {
            if signedIn {
                tabs
            } else {
                LoginView { withAnimation { signedIn = true }; Task { await Notifications.requestAndRegister() } }
            }
        }
        .background(Theme.ground.ignoresSafeArea())
        .overlay { ToastOverlay() }
        .task { if Config.demo, let key = ProcessInfo.processInfo.environment["JARVIS_NOTICE"], let d = AppRouter.update(forKey: key, title: "Warning. The disk is 90% full") { router.open(d) } }
        .task { if !Config.demo { LegacyCleanup.run(); JarvisShortcuts.updateAppShortcutParameters() } }
        // The session ran out while the app was in use: sign in over the top, so nothing typed underneath is lost.
        .onReceive(NotificationCenter.default.publisher(for: .jarvisSignedOut)) { _ in
            if signedIn && !Config.demo { SignInAgain.show() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .jarvisOpenCall)) { n in
            if let id = n.userInfo?["id"] as? String { call = CallTarget(id: id) }
        }
        .onChange(of: router.destination, initial: true) {
            // Approvals and questions live in the Inbox: a tapped notification goes there.
            if router.destination == .inbox { showControl = false; tab = "inbox"; router.destination = nil }
            if router.destination == .talk { showControl = false; tab = "talk"; router.destination = nil }
            if router.destination == .servers { showControl = false; tab = "servers"; router.destination = nil }
            if router.notice != nil { showControl = false }
        }
        .sheet(isPresented: Binding(get: { signedIn && router.destination == .voice }, set: { if !$0 { router.destination = nil; quickVoice.cancel() } })) {
            VoiceSheet(voice: quickVoice)
                .presentationDetents([.medium, .large])
                .presentationBackground(Theme.surface)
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
        // Any other tapped notification: that one message, whole.
        .sheet(isPresented: Binding(get: { signedIn && router.notice != nil }, set: { if !$0, router.notice != nil { router.destination = nil } })) {
            if let n = router.notice { NoticeView(notice: n) }
        }
        // A tapped agent update: that agent's full report.
        .sheet(isPresented: Binding(get: { signedIn && router.reportTask != nil }, set: { if !$0 { router.destination = nil } })) {
            if let id = router.reportTask {
                NavigationStack {
                    AgentThreadView(threadId: id)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { router.destination = nil } } }
                }
            }
        }
        .fullScreenCover(isPresented: Binding(get: { signedIn && router.destination == .browser }, set: { if !$0 { router.destination = nil } })) {
            BrowserView()
        }
        .sheet(isPresented: Binding(get: { signedIn && router.destination == .computer }, set: { if !$0 { router.destination = nil } })) {
            NavigationStack { ComputerView().toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { router.destination = nil } } } }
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

            Tab("Servers", systemImage: "server.rack", value: "servers") {
                ServersView(showControl: $showControl)
            }

            Tab("Agents", systemImage: "person.2", value: "agents") {
                AgentsView(showControl: $showControl)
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
            if !Config.demo { Places.shared.startMonitoring(); await HealthSync.shared.syncIfDue() }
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

/// Sign-in in its own window above everything (sheets included). The screens below stay alive with their drafts.
@MainActor
enum SignInAgain {
    private static var window: UIWindow?

    static func show() {
        guard window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }) else { return }
        let w = UIWindow(windowScene: scene)
        w.windowLevel = .normal + 1
        w.overrideUserInterfaceStyle = .dark
        w.rootViewController = UIHostingController(rootView: LoginView(expired: true) {
            hide()
            Refresh.shared.bump()
            Task { await Notifications.requestAndRegister() }
        }.tint(Theme.accent).preferredColorScheme(.dark))
        window = w
        w.makeKeyAndVisible()
    }

    private static func hide() {
        let scene = window?.windowScene
        window?.isHidden = true
        window = nil
        scene?.windows.first?.makeKey()
    }
}
