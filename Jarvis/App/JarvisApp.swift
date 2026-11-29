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

    var body: some View {
        Group {
            if signedIn {
                tabs
            } else {
                LoginView { withAnimation { signedIn = true } }
            }
        }
        .overlay { ToastOverlay() }
        .onReceive(NotificationCenter.default.publisher(for: .jarvisSignedOut)) { _ in
            if !Config.demo { withAnimation { signedIn = false } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .jarvisOpenCall)) { n in
            if let id = n.userInfo?["id"] as? String { call = CallTarget(id: id) }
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
            // Keeps the tab badge current even when Inbox isn't the visible tab.
            while !Task.isCancelled {
                await inbox.load()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }
}
