import AVFoundation
import CallKit

/// CallKit: the lock-screen "Jarvis is calling" screen. Answer → the call screen opens in the app and is auto-answered;
/// the CallKit call is then ended so the web call page owns the audio (WebKit and CallKit audio sessions don't mix well).
/// Decline → POST /api/calls/{id}/decline.
final class CallManager: NSObject, CXProviderDelegate {
    private let provider: CXProvider
    private var active: UUID?

    override init() {
        let config = CXProviderConfiguration()
        config.supportsVideo = false
        config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.generic]
        config.includesCallsInRecents = false
        provider = CXProvider(configuration: config)
        super.init()
        provider.setDelegate(self, queue: .main)
    }

    func reportIncoming(callId: UUID, purpose: String, completion: @escaping () -> Void) {
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: "Jarvis")
        update.localizedCallerName = purpose.isEmpty ? "Jarvis" : "Jarvis: \(purpose)"
        update.hasVideo = false
        update.supportsHolding = false
        update.supportsDTMF = false
        active = callId
        provider.reportNewIncomingCall(with: callId, update: update) { _ in completion() }
    }

    func providerDidReset(_ provider: CXProvider) { active = nil }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        let id = action.callUUID
        action.fulfill()
        NotificationCenter.default.post(name: .jarvisOpenCall, object: nil, userInfo: ["id": id.uuidString.lowercased()])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.provider.reportCall(with: id, endedAt: Date(), reason: .answeredElsewhere)
            if self?.active == id { self?.active = nil }
        }
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        if active == action.callUUID {
            let id = action.callUUID.uuidString.lowercased()
            Task { try? await API.shared.post("/api/calls/\(id)/decline") }
        }
        active = nil
        action.fulfill()
    }
}
