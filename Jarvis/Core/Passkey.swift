import AuthenticationServices
import Foundation
import UIKit

/// Approve / deny for actions. Normal actions approve with a tap; high-risk ones ask for the passkey (Face ID) when the
/// server answers `passkey_required`. The native passkey needs the app's associated domain
/// (webcredentials:<host>, served from /.well-known/apple-app-site-association); without it, the approval opens the web
/// page instead, where Safari's passkey works.
enum Approvals {
    static func approve(_ actionId: String) async throws {
        do {
            try await API.shared.post("/api/actions/\(actionId)/approve")
        } catch let e as APIError where e.code == "passkey_required" {
            try await PasskeyApprover().approve(actionId)
        }
    }

    static func deny(_ actionId: String, reason: String) async throws {
        try await API.shared.post("/api/actions/\(actionId)/deny", ["reason": reason])
    }
}

private struct Options: Decodable, Sendable {
    struct Cred: Decodable, Sendable { let id: String }
    struct Inner: Decodable, Sendable { let challenge: String; let rpId: String?; let allowCredentials: [Cred]? }
    let handle: String
    let options: Inner
}

@MainActor
final class PasskeyApprover: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<ASAuthorizationPlatformPublicKeyCredentialAssertion, Error>?

    func approve(_ actionId: String) async throws {
        let o: Options = try await API.shared.post("/api/actions/\(actionId)/approve/options", as: Options.self)
        guard let challenge = Data(base64URL: o.options.challenge) else { throw APIError(status: 0, code: "bad_challenge", message: "Bad passkey challenge") }
        let rp = o.options.rpId ?? Config.baseURL.host!
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: rp)
        let req = provider.createCredentialAssertionRequest(challenge: challenge)
        req.allowedCredentials = (o.options.allowCredentials ?? []).compactMap { Data(base64URL: $0.id) }.map { ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: $0) }
        let assertion = try await withCheckedThrowingContinuation { (c: CheckedContinuation<ASAuthorizationPlatformPublicKeyCredentialAssertion, Error>) in
            continuation = c
            let controller = ASAuthorizationController(authorizationRequests: [req])
            controller.delegate = self
            controller.presentationContextProvider = self
            controller.performRequests()
        }
        var response: [String: Any] = [
            "authenticatorData": assertion.rawAuthenticatorData.base64URL,
            "clientDataJSON": assertion.rawClientDataJSON.base64URL,
            "signature": assertion.signature.base64URL,
        ]
        response["userHandle"] = assertion.userID.isEmpty ? NSNull() : assertion.userID.base64URL
        let credential: [String: Any] = [
            "id": assertion.credentialID.base64URL, "rawId": assertion.credentialID.base64URL, "type": "public-key",
            "response": response, "clientExtensionResults": [String: String](),
        ]
        let body = try JSONSerialization.data(withJSONObject: ["handle": o.handle, "credential": credential])
        var r = API.shared.request("POST", "/api/actions/\(actionId)/approve/passkey")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = body
        try await API.shared.send(r)
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        MainActor.assumeIsolated {
            if let a = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion { continuation?.resume(returning: a) }
            else { continuation?.resume(throwing: APIError(status: 0, code: "cancelled", message: "Approval was cancelled")) }
            continuation = nil
        }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        MainActor.assumeIsolated {
            continuation?.resume(throwing: APIError(status: 0, code: "cancelled", message: "Passkey: \(error.localizedDescription)"))
            continuation = nil
        }
    }

    nonisolated func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }
}

extension Data {
    init?(base64URL s: String) {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        b += String(repeating: "=", count: (4 - b.count % 4) % 4)
        self.init(base64Encoded: b)
    }

    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
