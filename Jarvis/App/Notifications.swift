import UIKit
import UserNotifications

/// Jarvis notifications with buttons. APPROVAL: Approve / Deny right from the lock screen (Approve needs the phone
/// unlocked; high-risk actions still need Face ID in the app, so those open Jarvis). HELP: "Done, continue" after
/// you've solved a CAPTCHA or signed in for the agent.
enum Notifications {
    static func register() {
        let approve = UNNotificationAction(identifier: "APPROVE", title: "Approve", options: [.authenticationRequired], icon: UNNotificationActionIcon(systemImageName: "checkmark"))
        let deny = UNNotificationAction(identifier: "DENY", title: "Deny", options: [.destructive], icon: UNNotificationActionIcon(systemImageName: "xmark"))
        let done = UNNotificationAction(identifier: "HELP_DONE", title: "Done, continue", options: [.authenticationRequired], icon: UNNotificationActionIcon(systemImageName: "checkmark.circle"))
        let openBrowser = UNNotificationAction(identifier: "OPEN_BROWSER", title: "Open", options: [.foreground], icon: UNNotificationActionIcon(systemImageName: "safari"))
        // Attention broker asks (askId in the payload). High-risk Claude Code approvals answer passkey_required here, and
        // the owner is told to open Jarvis for Face ID. Sign-in links open in Safari on this phone, never inside Jarvis.
        let askApprove = UNNotificationAction(identifier: "ASK_APPROVE", title: "Approve", options: [.authenticationRequired], icon: UNNotificationActionIcon(systemImageName: "checkmark"))
        let askDeny = UNNotificationAction(identifier: "ASK_DENY", title: "Deny", options: [.destructive], icon: UNNotificationActionIcon(systemImageName: "xmark"))
        let askLater = UNNotificationAction(identifier: "ASK_LATER", title: "Later", options: [], icon: UNNotificationActionIcon(systemImageName: "clock"))
        let askOpen = UNNotificationAction(identifier: "ASK_OPEN", title: "Open sign-in page", options: [.foreground, .authenticationRequired], icon: UNNotificationActionIcon(systemImageName: "safari"))
        let askDone = UNNotificationAction(identifier: "ASK_DONE", title: "Done", options: [.authenticationRequired], icon: UNNotificationActionIcon(systemImageName: "checkmark.circle"))
        // News that needs nothing from him: twice "I knew that" on one kind and it waits for the morning brief.
        let knew = UNNotificationAction(identifier: "KNEW", title: "I knew that", options: [], icon: UNNotificationActionIcon(systemImageName: "checkmark"))
        // Alert inbox (incidentId in the payload). Lock screen text is generic; details load in the app after sign-in.
        let alertRead = UNNotificationAction(identifier: "ALERT_READ", title: "Mark as read", options: [.authenticationRequired], icon: UNNotificationActionIcon(systemImageName: "envelope.open"))
        let alertSnooze = UNNotificationAction(identifier: "ALERT_SNOOZE", title: "Remind me in 1 hour", options: [.authenticationRequired], icon: UNNotificationActionIcon(systemImageName: "bell"))
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: "ALERT", actions: [alertRead, alertSnooze], intentIdentifiers: [], options: [.hiddenPreviewsShowTitle]),
            UNNotificationCategory(identifier: "NEWS", actions: [knew], intentIdentifiers: []),
            UNNotificationCategory(identifier: "APPROVAL", actions: [approve, deny], intentIdentifiers: []),
            UNNotificationCategory(identifier: "HELP", actions: [openBrowser, done], intentIdentifiers: []),
            UNNotificationCategory(identifier: "ASK_APPROVE", actions: [askApprove, askDeny, askLater], intentIdentifiers: []),
            UNNotificationCategory(identifier: "ASK_SIGNIN", actions: [askOpen, askDone, askLater], intentIdentifiers: []),
            UNNotificationCategory(identifier: "ASK_INFO", actions: [askDone, askLater], intentIdentifiers: []),
        ])
    }

    static func requestAndRegister() async {
        await postVoipToken()
        let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        if granted { await MainActor.run { UIApplication.shared.registerForRemoteNotifications() } }
    }

    /// The call (VoIP) token, posted with the signed-in session. iOS may hand it out before the first sign-in.
    static func postVoipToken() async {
        guard let token = UserDefaults.standard.string(forKey: "jarvis.voipToken") else { return }
        let label = await UIDevice.current.name
        try? await API.shared.post("/api/ios/voip-token", ["token": token, "label": label])
    }

    /// "Jarvis needs you" comes from two places with the same payload: his computer and the agent's browser.
    static func isComputerTask(_ id: String) async -> Bool {
        let tasks = (try? await API.shared.get("/api/computer/tasks?take=30", as: [ComputerTask].self)) ?? []
        return tasks.contains { $0.id.lowercased() == id.lowercased() }
    }

    /// Runs a notification button. Returns quickly; iOS gives a few seconds in the background.
    static func handle(action: String, userInfo: [AnyHashable: Any]) async {
        let actionId = userInfo["actionId"] as? String
        let taskId = userInfo["taskId"] as? String
        let askId = userInfo["askId"] as? String
        let incidentId = userInfo["incidentId"] as? String
        do {
            switch action {
            case "ALERT_READ":
                guard let incidentId else { return }
                try await API.shared.post("/api/alerts/\(incidentId)/read", ReadBody(read: true))
            case "ALERT_SNOOZE":
                guard let incidentId else { return }
                try await API.shared.post("/api/alerts/\(incidentId)/snooze", SnoozeBody(minutes: 60, remind: true))
                await confirm("I'll remind you in an hour, sir.")
            case "KNEW":
                guard let key = userInfo["key"] as? String else { return }
                let r: KnewResult = try await API.shared.post("/api/messages/knew", KnewBody(clientMessageId: key))
                await confirm(r.message)
            case "APPROVE":
                guard let actionId else { return }
                do {
                    try await API.shared.post("/api/actions/\(actionId)/approve")
                    await confirm("Approved")
                } catch let e as APIError where e.code == "passkey_required" {
                    await confirm("This one needs Face ID: open Jarvis to approve it.")
                }
            case "DENY":
                guard let actionId else { return }
                try await Approvals.deny(actionId, reason: "denied from a notification")
                await confirm("Denied")
            case "HELP_DONE":
                guard let taskId else { return }
                if await isComputerTask(taskId) {
                    try? await API.shared.post("/api/computer/handback", ["target": "jarvis"])      // only if he still holds the screen
                    try await API.shared.post("/api/computer/tasks/\(taskId)/done")
                } else {
                    try await API.shared.post("/api/agent-tasks/\(taskId)/help-done")
                }
                await confirm("Thanks. He carries on.")
            case "OPEN_BROWSER":
                var onComputer = false
                if let taskId { onComputer = await isComputerTask(taskId) }
                let target: AppRouter.Destination = onComputer ? .computer : .browser
                await MainActor.run { AppRouter.shared.open(target) }
            case "ASK_APPROVE", "ASK_DENY", "ASK_DONE":
                guard let askId else { return }
                let answer = action == "ASK_APPROVE" ? "approve" : action == "ASK_DENY" ? "deny" : "done"
                do {
                    try await API.shared.post("/api/asks/\(askId)/answer", ["answer": answer, "via": "push"])
                    await confirm(answer == "approve" ? "Approved" : answer == "deny" ? "Denied" : "Thanks")
                } catch let e as APIError where e.code == "passkey_required" {
                    await confirm("This one needs Face ID: open Jarvis to approve it.")
                }
            case "ASK_LATER":
                guard let askId else { return }
                try await API.shared.post("/api/asks/\(askId)/snooze", ["minutes": 30])
                await confirm("Snoozed for 30 minutes")
            case "ASK_OPEN":
                guard let askId else { return }
                let ask = try await API.shared.get("/api/asks/\(askId)", as: OwnerAsk.self)
                if let s = ask.url, let url = URL(string: s), url.scheme == "https" || url.scheme == "http" {
                    try? await API.shared.post("/api/asks/\(askId)/ack")
                    await MainActor.run { UIApplication.shared.open(url) }
                }
            default:
                break
            }
        } catch {
            await confirm("Couldn't do that: \(error.localizedDescription)")
        }
    }

    private static func confirm(_ text: String) async {
        let c = UNMutableNotificationContent()
        c.title = "Jarvis"
        c.body = text
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}
