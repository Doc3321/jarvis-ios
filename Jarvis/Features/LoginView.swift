import SwiftUI

/// Sign in once with the Jarvis password; the session cookie keeps the app signed in (30 days, renewed on use).
/// The password field is marked as a password so iOS Passwords / Face ID can fill it.
struct LoginView: View {
    var onSignedIn: () -> Void

    init(onSignedIn: @escaping () -> Void) { self.onSignedIn = onSignedIn }
    @State private var password = ""
    @State private var server = ""
    @State private var askServer = !Config.hasServer
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            LinearGradient(colors: [Theme.accent.opacity(0.35), .purple.opacity(0.25), Color(.systemBackground)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
            VStack(spacing: 26) {
                Spacer()
                Image(systemName: "sparkles")
                    .font(.system(size: 54, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 110, height: 110)
                    .glassEffect(.regular.tint(Theme.accent.opacity(0.5)), in: .circle)
                VStack(spacing: 6) {
                    Text("Jarvis").font(.largeTitle.weight(.bold))
                    Text("Your assistant, on your server.").foregroundStyle(.secondary)
                }
                VStack(spacing: 12) {
                    if askServer {
                        TextField("Server (e.g. jarvis.example.com)", text: $server)
                            .textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .padding(.horizontal, 18).padding(.vertical, 15)
                            .glassEffect(.regular.interactive(), in: .capsule)
                            .accessibilityIdentifier("login.server")
                    }
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .focused($focused)
                        .submitLabel(.go)
                        .onSubmit(signIn)
                        .padding(.horizontal, 18).padding(.vertical, 15)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .accessibilityIdentifier("login.password")
                    if let error { Text(error).font(.footnote).foregroundStyle(Theme.urgent) }
                    Button(action: signIn) {
                        Group { if busy { ProgressView() } else { Text("Sign in").font(.headline) } }
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(password.isEmpty || busy)
                }
                .padding(.horizontal, 28)
                Spacer()
                Spacer()
            }
        }
        .onAppear { focused = true }
    }

    private func signIn() {
        guard !password.isEmpty, !busy else { return }
        if askServer, !Config.setServer(server) { error = "Enter your Jarvis address (https)"; return }
        busy = true
        error = nil
        Task {
            do {
                try await API.shared.post("/api/auth/login", ["password": password])
                password = ""
                onSignedIn()
            } catch let e as APIError {
                error = e.status == 401 || e.status == 400 ? "Wrong password" : e.status == 429 ? "Too many tries. Wait a minute." : e.message
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
