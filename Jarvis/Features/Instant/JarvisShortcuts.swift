import AppIntents

/// Siri phrases (app only; the widget extension shares the intents but not this list).
struct JarvisShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TalkToJarvisIntent(), phrases: ["Talk to \(.applicationName)", "Hey \(.applicationName)"], shortTitle: "Talk", systemImageName: "waveform")
        AppShortcut(intent: AskJarvisIntent(), phrases: ["Ask \(.applicationName)", "Tell \(.applicationName)"], shortTitle: "Ask", systemImageName: "bubble.left")
        AppShortcut(intent: InboxCountIntent(), phrases: ["What needs me in \(.applicationName)", "Check \(.applicationName)"], shortTitle: "What needs me", systemImageName: "tray.full")
        AppShortcut(intent: StartFocusIntent(), phrases: ["Start focus with \(.applicationName)", "\(.applicationName) focus"], shortTitle: "Focus", systemImageName: "iphone.slash")
        AppShortcut(intent: DockModeIntent(), phrases: ["\(.applicationName) dock mode"], shortTitle: "Dock mode", systemImageName: "clock")
    }
}
