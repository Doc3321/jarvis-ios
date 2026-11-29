import AppIntents
import Foundation

/// Building blocks for Shortcuts automations: tap an NFC tag on your desk → "Start focus"; arrive at the gym →
/// "Tell Jarvis"; Work Focus turns on → Jarvis knows (Focus filter). All run without opening the app.

struct StartFocusIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Jarvis focus"
    static let description = IntentDescription("Lock your distracting apps for a while (Minimal phone).")
    @Parameter(title: "Minutes", default: 60) var minutes: Int

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = MinimalMode.shared
        guard m.pickedCount > 0 else { return .result(dialog: "Pick the apps to lock first: Jarvis → Control → Minimal phone.") }
        m.lock(until: Date().addingTimeInterval(Double(max(5, min(minutes, 600))) * 60), reason: "Focus")
        await PhoneContext.send("focus", "Started a \(minutes)-minute focus block (distracting apps locked)", validHours: max(1, minutes / 60 + 1))
        return .result(dialog: IntentDialog(stringLiteral: "Focus on for \(minutes) minutes."))
    }
}

struct EndFocusIntent: AppIntent {
    static let title: LocalizedStringResource = "End Jarvis focus"
    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        MinimalMode.shared.unlock()
        return .result(dialog: "Apps unlocked.")
    }
}

struct TellJarvisContextIntent: AppIntent {
    static let title: LocalizedStringResource = "Let Jarvis know"
    static let description = IntentDescription("Tell Jarvis something about right now (\"at the gym\", \"in a meeting\") without starting a chat.")
    @Parameter(title: "What's happening") var text: String

    func perform() async throws -> some IntentResult {
        await PhoneContext.send("note", text, validHours: 6)
        return .result()
    }
}

/// Focus filter: when a Focus (Work, Sleep, Gym…) turns on, Jarvis is told, so he holds non-urgent pings.
struct JarvisFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Jarvis"
    static let description: IntentDescription? = IntentDescription("Let Jarvis know this Focus is on.")
    @Parameter(title: "Hold non-urgent messages", default: true) var hold: Bool

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: hold ? "Jarvis holds non-urgent messages" : "Jarvis knows this Focus is on") }

    func perform() async throws -> some IntentResult {
        await PhoneContext.send("focus", hold ? "A Focus mode is on: hold non-urgent messages until it ends" : "A Focus mode is on", validHours: 4)
        return .result()
    }
}
