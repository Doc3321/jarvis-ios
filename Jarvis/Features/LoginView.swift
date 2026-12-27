import SwiftUI

/// Sign in once with the Jarvis password; the session cookie keeps the app signed in (30 days, renewed on use).
/// The password field is marked as a password so iOS Passwords / Face ID can fill it.
struct LoginView: View {
    var expired = false
    var onSignedIn: () -> Void

    init(expired: Bool = false, onSignedIn: @escaping () -> Void) { self.expired = expired; self.onSignedIn = onSignedIn }
    @State private var password = ""
    @State private var server = Config.hasServer ? (Config.baseURL.host ?? "") : ""
    @State private var askServer = !Config.hasServer
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            Theme.ground.ignoresSafeArea()
            VStack(spacing: 32) {
                Spacer()
                VStack(spacing: 4) {
                    Text("Jarvis.").font(.system(size: 48, weight: .semibold)).tracking(-1.4).foregroundStyle(Theme.text)
                    Text(expired ? "Sign in to carry on." : "On your own server.").font(.title2.weight(.semibold)).foregroundStyle(Theme.subtle)
                }
                VStack(spacing: 12) {
                    if askServer {
                        TextField("Server, like jarvis.example.com", text: $server)
                            .textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .field()
                            .accessibilityIdentifier("login.server")
                    }
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .focused($focused)
                        .submitLabel(.go)
                        .onSubmit(signIn)
                        .field()
                        .accessibilityIdentifier("login.password")
                    if let error { Text(error).font(.footnote).foregroundStyle(Theme.urgent) }
                    Button(action: signIn) {
                        Group { if busy { ProgressView().tint(.black) } else { Text("Sign in") } }.frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.pill)
                    .controlSize(.large)
                    .disabled(password.isEmpty || busy)
                    if !askServer {
                        Button("\(Config.baseURL.host ?? "") · Change server") { withAnimation { askServer = true } }
                            .font(.footnote).foregroundStyle(Theme.muted).padding(.top, 8)
                            .accessibilityIdentifier("login.changeServer")
                    }
                }
                .padding(.horizontal, 24)
                Spacer()
                Spacer()
            }
        }
        .onAppear { focused = true }
    }

    private func signIn() {
        guard !password.isEmpty, !busy else { return }
        if askServer, !Config.setServer(server) { error = "Enter your Jarvis address, like jarvis.example.com."; return }
        busy = true
        error = nil
        Task {
            do {
                try await API.shared.post("/api/auth/login", ["password": password])
                password = ""
                API.shared.signedInNow()
                onSignedIn()
            } catch let e as APIError where e.status == 0 {
                error = "Can't reach \(Config.baseURL.host ?? "the server"). \(e.message)"
                withAnimation { askServer = true }
            } catch let e as APIError {
                error = e.status == 401 || e.status == 400 ? "Wrong password." : e.status == 429 ? "Too many tries. Wait a minute." : e.message
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
