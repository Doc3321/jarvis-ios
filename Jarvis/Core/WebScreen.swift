import SwiftUI
import WebKit

/// A Jarvis web page inside the app, signed in with the same session (the native cookie is copied into WebKit first).
/// Used where the web already does the job best: the live remote browser (noVNC), calls, and rarely used admin pages.
struct WebScreen: View {
    let path: String
    var title: String = ""

    var body: some View {
        WebContainer(path: path)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

struct WebContainer: UIViewRepresentable {
    let path: String
    /// Set for a page that fills the screen and handles touches itself (the live browser): the page's own X calls it.
    var onClose: (() -> Void)?
    /// False again when the page can't be reached, so the screen around it can offer a way out.
    var onReady: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "jarvis")
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .default()
        let web = WKWebView(frame: .zero, configuration: config)
        web.uiDelegate = context.coordinator
        web.navigationDelegate = context.coordinator
        context.coordinator.onClose = onClose
        context.coordinator.onReady = onReady
        if onClose == nil {
            web.allowsBackForwardNavigationGestures = true
        } else {
            web.configuration.userContentController.add(context.coordinator, name: "jarvis")
            web.scrollView.isScrollEnabled = false
            web.scrollView.contentInsetAdjustmentBehavior = .never
        }
        web.isOpaque = false
        web.backgroundColor = onClose == nil ? .systemBackground : .black
        web.customUserAgent = nil
        let url = API.shared.url(path)
        Task { @MainActor in
            await WebCookies.sync(into: config.websiteDataStore.httpCookieStore)
            if Config.demo {
                web.loadHTMLString("<html><body style='font:17px -apple-system;padding:40px;color:#888'>Web view: \(path)</body></html>", baseURL: nil)
            } else {
                web.load(URLRequest(url: url))
            }
        }
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    @MainActor final class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
        var onClose: (() -> Void)?
        var onReady: ((Bool) -> Void)?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.host == Config.baseURL.host else { return }
            if (message.body as? [String: Any])?["type"] as? String == "close-browser" { onClose?() }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { onReady?(false) }

        // iOS ended the page to free memory: a white screen until it is loaded again.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onReady?(false); webView.reload() }

        // Microphone for our own origin only (calls, talk).
        func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
            origin.host == Config.baseURL.host ? .grant : .deny
        }

        // Links to other sites open in Safari, never inside the signed-in view.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if let url = action.request.url, let host = url.host, host != Config.baseURL.host, action.navigationType == .linkActivated {
                await UIApplication.shared.open(url)
                return .cancel
            }
            return .allow
        }

        // A sign-in page means the session expired: let the native app show its sign-in screen.
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onReady?(!Config.demo)
            if webView.url?.path.hasPrefix("/login") == true { NotificationCenter.default.post(name: .jarvisSignedOut, object: nil) }
        }
    }
}

enum WebCookies {
    @MainActor
    static func sync(into store: WKHTTPCookieStore) async {
        for c in Config.cookies.cookies(for: Config.baseURL) ?? [] { await store.setCookie(c) }
    }
}
