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

    func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
        let token = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
        let label = UIDevice.current.name
        Task {
            // Rides on the signed-in session; if not signed in yet, the next launch registers it.
            try? await API.shared.post("/api/ios/voip-token", ["token": token, "label": label])
        }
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

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await MainActor.run { Refresh.shared.bump() }
        return [.banner, .sound, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            if info["taskId"] != nil { await MainActor.run { AppRouter.shared.open(.browser) } }
            if let incident = info["incidentId"] as? String {
                let delivery = info["deliveryId"] as? String
                await MainActor.run { AppRouter.shared.open(.alert(id: incident, deliveryId: delivery)) }
            }
            return
        }
        await Notifications.handle(action: response.actionIdentifier, userInfo: info)
        await MainActor.run { Refresh.shared.bump() }
    }

    func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {}

    func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType, completion: @escaping () -> Void) {
        let p = payload.dictionaryPayload
        let callId = (p["callId"] as? String).flatMap(UUID.init(uuidString:)) ?? UUID()
        let purpose = p["purpose"] as? String ?? ""
        calls.reportIncoming(callId: callId, purpose: purpose) { completion() } // synchronous with the push, as required
    }
}
