import PushKit
import UIKit
import UserNotifications

/// Real ringing (PushKit VoIP push → CallKit). Apple's rule: every VoIP push MUST report an incoming call to CallKit
/// before the handler returns, or iOS kills the app and eventually stops delivering VoIP pushes. The server only sends
/// VoIP pushes for real in-app calls.
final class AppDelegate: NSObject, UIApplicationDelegate, PKPushRegistryDelegate, UNUserNotificationCenterDelegate {
    private var voipRegistry: PKPushRegistry?
    let calls = CallManager()

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if !Config.demo {
            let registry = PKPushRegistry(queue: .main)
            registry.delegate = self
            registry.desiredPushTypes = [.voIP]
            voipRegistry = registry
            Notifications.register()
            UNUserNotificationCenter.current().delegate = self
            if API.shared.hasSession { Task { await Notifications.requestAndRegister() } }
        }
        return true
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Orientation.allowed
    }

    func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
        let token = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
        // Kept on the phone and posted now if signed in, and again right after every sign-in.
        UserDefaults.standard.set(token, forKey: "jarvis.voipToken")
        if API.shared.hasSession { Task { await Notifications.postVoipToken() } }
    }

    // MARK: regular notifications

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        let label = UIDevice.current.name
        #if DEBUG
        let env = "sandbox"
        #else
        let env = "production"
        #endif
        UserDefaults.standard.set(token, forKey: "jarvis.pushToken")
        Task { try? await API.shared.post("/api/ios/push-token", ["token": token, "label": label, "environment": env]) }
    }

    /// Every message from Jarvis also wakes the app for a moment, so a finished task stops showing as "Working".
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        await AgentActivities.refresh()
        return .newData
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await MainActor.run { Refresh.shared.bump() }
        return [.banner, .sound, .list]
    }

    /// With the completion handler on the main thread, not the async form: that one may finish on another thread, and iOS
    /// closes the app for it just as it opens.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        Task { @MainActor in
            await opened(response)
            done()
        }
    }

    @MainActor private func opened(_ response: UNNotificationResponse) async {
        let content = response.notification.request.content
        let info = content.userInfo
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            let target: AppRouter.Destination
            if let incident = info["incidentId"] as? String {
                target = .alert(id: incident, deliveryId: info["deliveryId"] as? String)
            } else if info["askId"] == nil, info["actionId"] == nil, let task = info["taskId"] as? String {
                target = await Notifications.isComputerTask(task) ? .computer : .browser
            } else if info["askId"] == nil, info["actionId"] == nil, let update = AppRouter.update(forKey: info["key"] as? String, title: content.title, body: content.body) {
                target = update           // a report or a message from Jarvis: it is not in the Inbox
            } else {
                target = .inbox           // approvals and questions: the card is in the Inbox
            }
            AppRouter.shared.open(target)
            Refresh.shared.bump()
            return
        }
        await Notifications.handle(action: response.actionIdentifier, userInfo: info)
        Refresh.shared.bump()
    }

    func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {}

    func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType, completion: @escaping () -> Void) {
        let p = payload.dictionaryPayload
        let callId = (p["callId"] as? String).flatMap(UUID.init(uuidString:)) ?? UUID()
        let purpose = p["purpose"] as? String ?? ""
        calls.reportIncoming(callId: callId, purpose: purpose) { completion() } // synchronous with the push, as required
    }
}
