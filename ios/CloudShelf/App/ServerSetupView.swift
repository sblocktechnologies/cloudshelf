import SwiftUI

/// The rules of the setup screen, apart from the view so they can be tested. They match Android's
/// `ServerSetupActivity`: the same address rule, the same check and the same messages.
nonisolated enum ServerSetup {
    static let addressHint = "https://example.ts.net:8765"

    /// Accepts an address with or without a scheme and returns it without a trailing slash, or nil if it isn't one.
    static func normalizedURL(_ input: String) -> URL? {
        var trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: withScheme), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// Asks the server for its libraries with the token. Returns nil when it answers, else what to tell the person.
    static func checkError(server: URL, token: String, session: URLSession = checkSession) async -> String? {
        var request = URLRequest(url: server.appendingPathComponent("api/v1/libraries"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return unreachable(server) }
            switch http.statusCode {
            case 200..<300: return nil
            case 401, 403: return "The server didn't accept this access token. Check the token in the server's config."
            default: return "The server at \(server.absoluteString) answered with HTTP \(http.statusCode). Check the address."
            }
        } catch {
            return unreachable(server)
        }
    }

    private static func unreachable(_ server: URL) -> String {
        "Couldn't reach \(server.absoluteString). Check the address and that the server is running."
    }

    /// Short timeouts and no cache, so a wrong address fails soon and an old answer is never reused.
    /// Android waits 10 seconds to connect and 15 for an answer. A session has one limit for both,
    /// and a dead address is the common case.
    static let checkSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()
}

/// Saves a checked server profile and starts the app over with it. The app entry sets it.
struct SaveServerAction {
    var save: (ServerConfig) throws -> Void = { _ in }
    func callAsFunction(_ config: ServerConfig) throws { try save(config) }
}

extension EnvironmentValues {
    @Entry var saveServer = SaveServerAction()
}

/// Asks for the server address and access token, checks them against the server, and saves them
/// (`ServerSetupScreen` in `ServerSetupActivity.kt`). Shown on first run, and from the More panel's
/// Server row with a Back button, since iOS has no system Back.
struct ServerSetupView: View {
    /// Set when the screen was opened from More: shows Back, and is called after a save.
    var onClose: (() -> Void)?

    @Environment(AppModel.self) private var app
    @Environment(\.appColors) private var colors
    @Environment(\.saveServer) private var saveServer
    // The text lasts as long as the screen, as on Android: a later launch starts empty.
    @State private var address = ""
    @State private var token = ""
    @State private var error: String?
    @State private var checking = false
    @State private var prefilled = false
    @FocusState private var focus: Field?

    private enum Field { case address, token }

    var body: some View {
        VStack(spacing: 0) {
            if let onClose {
                // Back only: Android's setup screen has no title.
                ShellTopBar(onBack: onClose) { EmptyView() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Connect to your server").shelfText(.headlineSmall)
                        .accessibilityAddTraits(.isHeader)
                    Text("Enter your CloudShelf server's address and its access token. Use an HTTPS address for cloud sync.")
                        .shelfText(.bodyMedium)
                        .foregroundStyle(colors.onSurfaceVariant)
                        .fixedSize(horizontal: false, vertical: true)
                    field("Server address", focused: focus == .address) {
                        TextField("", text: $address, prompt: Text(ServerSetup.addressHint).foregroundStyle(colors.onSurfaceVariant.opacity(0.7)))
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.next)
                            .focused($focus, equals: .address)
                            .onSubmit { focus = .token }
                            .accessibilityLabel("Server address")
                            .accessibilityIdentifier("server-address")
                    }
                    field("Access token", focused: focus == .token) {
                        SecureField("", text: $token)
                            .textContentType(.password)
                            .submitLabel(.done)
                            .focused($focus, equals: .token)
                            .onSubmit { submit() }
                            .accessibilityLabel("Access token")
                            .accessibilityIdentifier("server-token")
                    }
                    if let error {
                        Text(error).shelfText(.bodySmall).foregroundStyle(colors.error).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("server-error")
                    }
                    Button { submit() } label: {
                        Text(checking ? "Connecting…" : "Save").shelfText(.labelLarge)
                            .frame(maxWidth: .infinity).frame(height: 40)
                            .foregroundStyle(checking ? colors.onSurface.opacity(0.38) : colors.onPrimary)
                            .background(checking ? colors.onSurface.opacity(0.12) : colors.primary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(checking)
                    .accessibilityIdentifier("server-save")
                }
                .frame(maxWidth: 520)
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .foregroundStyle(colors.onSurface)
        .background(colors.background.ignoresSafeArea())
        .onChange(of: address) { error = nil }
        .onChange(of: token) { error = nil }
        .onAppear {
            guard !prefilled else { return }
            prefilled = true
            if let config = app.config {
                address = config.baseURL.absoluteString
                token = config.token
            }
        }
    }

    /// An outlined field with its label on the outline, as Material's `OutlinedTextField` draws it.
    private func field(_ label: String, focused: Bool, @ViewBuilder content: () -> some View) -> some View {
        content()
            .font(ShelfTextStyle.bodyLarge.font)
            .padding(.horizontal, 16)
            .frame(height: 56)
            .overlay {
                RoundedRectangle(cornerRadius: 4).strokeBorder(focused ? colors.primary : colors.outline, lineWidth: focused ? 2 : 1)
            }
            .overlay(alignment: .topLeading) {
                Text(label).shelfText(.bodySmall)
                    .foregroundStyle(focused ? colors.primary : colors.onSurfaceVariant)
                    .padding(.horizontal, 4)
                    .background(colors.background)
                    .offset(x: 12, y: -8)
                    .accessibilityHidden(true)
            }
            .padding(.top, 8)
    }

    private func submit() {
        guard !checking else { return }
        let key = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let server = ServerSetup.normalizedURL(address) else {
            error = "Enter a server address, such as \(ServerSetup.addressHint)."
            return
        }
        guard !key.isEmpty else {
            error = "Enter the server's access token."
            return
        }
        checking = true
        Task {
            defer { checking = false }
            if let problem = await ServerSetup.checkError(server: server, token: key) {
                error = problem
                return
            }
            // A secure field that leaves the screen with text in it makes the system offer to save a
            // password, over the shelf's first appearance. Android has no such offer, and the token
            // is kept by the app: the field is emptied before it goes.
            focus = nil
            token = ""
            try? await Task.sleep(for: .milliseconds(120))
            do {
                try saveServer(ServerConfig(baseURL: server, token: key))
                onClose?()
            } catch {
                token = key
                self.error = error.localizedDescription
            }
        }
    }
}
