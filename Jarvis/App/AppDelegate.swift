import PushKit
import UIKit

/// Real ringing (PushKit VoIP push → CallKit). Apple's rule: every VoIP push MUST report an incoming call to CallKit
/// before the handler returns, or iOS kills the app and eventually stops delivering VoIP pushes. The server only sends
/// VoIP pushes for real in-app calls.
final class AppDelegate: NSObject, UIApplicationDelegate, PKPushRegistryDelegate {
    private var voipRegistry: PKPushRegistry?
    let calls = CallManager()

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if !Config.demo {
            let registry = PKPushRegistry(queue: .main)
            registry.delegate = self
            registry.desiredPushTypes = [.voIP]
            voipRegistry = registry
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

    func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {}

    func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType, completion: @escaping () -> Void) {
        let p = payload.dictionaryPayload
        let callId = (p["callId"] as? String).flatMap(UUID.init(uuidString:)) ?? UUID()
        let purpose = p["purpose"] as? String ?? ""
        calls.reportIncoming(callId: callId, purpose: purpose) { completion() } // synchronous with the push, as required
    }
}
