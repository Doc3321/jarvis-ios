import AppIntents
import Foundation

/// Building blocks for Shortcuts automations: arrive at the gym →
/// "Let Jarvis know"; Work Focus turns on → Jarvis knows (Focus filter). All run without opening the app.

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
