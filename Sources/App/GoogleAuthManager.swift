import Foundation
import AppKit
import CalendarSyncCore

/// Handles Google OAuth2 authentication for Calendar API
class GoogleAuthManager: GoogleAuthManagerProtocol {
    /// Port for OAuth callback server
    static let oauthCallbackPort: UInt16 = 8085

    private let clientId: String
    private let clientSecret: String
    private let redirectUri = "http://localhost:\(oauthCallbackPort)/callback"
    private let scope = "https://www.googleapis.com/auth/calendar"
    private let tokenFile: URL  // Legacy file location (for migration)
    private let keychainAccount = "google_tokens"

    private(set) var accessToken: String?
    private var refreshToken: String?
    private var tokenExpiry: Date?
    private var pendingOAuthState: String?

    struct TokenResponse: Codable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Int
        let token_type: String
    }

    struct StoredTokens: Codable {
        let accessToken: String
        let refreshToken: String
        let expiry: Date
    }

    init() {
        // Load credentials from config file or use defaults
        let configDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("CalendarSync")
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)

        tokenFile = configDir.appendingPathComponent("google_tokens.json")
        let credentialsFile = configDir.appendingPathComponent("google_credentials.json")

        // Try to load credentials from file
        if let data = try? Data(contentsOf: credentialsFile),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let installed = json["installed"] as? [String: Any] ?? json["web"] as? [String: Any],
           let id = installed["client_id"] as? String,
           let secret = installed["client_secret"] as? String {
            self.clientId = id
            self.clientSecret = secret
        } else {
            // Placeholder - user needs to provide credentials
            self.clientId = ""
            self.clientSecret = ""
        }

        loadTokens()
    }

    var isAuthenticated: Bool {
        if let expiry = tokenExpiry, let _ = accessToken {
            return Date() < expiry || refreshToken != nil
        }
        return refreshToken != nil
    }

    var needsCredentials: Bool {
        return clientId.isEmpty || clientSecret.isEmpty
    }

    func authenticate() async -> AuthenticationOutcome {
        if needsCredentials {
            await MainActor.run {
                showCredentialsDialog()
            }
            return .failed
        }

        // Check if we can refresh existing token
        if refreshToken != nil {
            switch await refreshAccessToken() {
            case .refreshed:
                return .success
            case .transientFailure:
                // Google is unreachable; a browser OAuth flow would fail too.
                // Keep the stored tokens and let the caller retry later.
                return .transientFailure
            case .revoked, .rejected:
                break  // Fall through to a fresh OAuth flow
            }
        }

        // Start OAuth flow
        return await performOAuthFlow() ? .success : .failed
    }

    private func performOAuthFlow() async -> Bool {
        let state = UUID().uuidString
        pendingOAuthState = state

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectUri),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "state", value: state)
        ]

        guard let authUrl = components.url else { return false }

        // Start local server to receive callback
        return await withCheckedContinuation { continuation in
            startLocalServer(expectedState: state) { [weak self] code in
                guard let self = self, let code = code else {
                    self?.pendingOAuthState = nil
                    continuation.resume(returning: false)
                    return
                }

                Task {
                    let success = await self.exchangeCodeForTokens(code)
                    self.pendingOAuthState = nil
                    continuation.resume(returning: success)
                }
            }

            // Open browser for authentication
            NSWorkspace.shared.open(authUrl)
        }
    }

    private func startLocalServer(expectedState: String, completion: @escaping (String?) -> Void) {
        DispatchQueue.global().async {
            let server = LocalAuthServer(port: Self.oauthCallbackPort)
            server.start(expectedState: expectedState) { code in
                completion(code)
            }
        }
    }

    private func exchangeCodeForTokens(_ code: String) async -> Bool {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let body = [
            "client_id": clientId,
            "client_secret": clientSecret,
            "code": code,
            "grant_type": "authorization_code",
            "redirect_uri": redirectUri
        ].map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!)" }
            .joined(separator: "&")

        request.httpBody = body.data(using: .utf8)

        do {
            let (data, _) = try await RetryUtility.withRetryHTTP {
                try await URLSession.shared.data(for: request)
            }
            let response = try JSONDecoder().decode(TokenResponse.self, from: data)

            accessToken = response.access_token
            refreshToken = response.refresh_token ?? refreshToken
            tokenExpiry = Date().addingTimeInterval(TimeInterval(response.expires_in - 60))

            saveTokens()
            return true
        } catch {
            logError("Token exchange failed: \(error)")
            return false
        }
    }

    private enum RefreshOutcome {
        case refreshed
        /// Google couldn't be reached. The stored refresh token is still
        /// assumed good.
        case transientFailure
        /// Google answered with an error other than invalid_grant (e.g. 5xx,
        /// invalid_client, unparseable body). The refresh token is kept.
        case rejected
        /// Google explicitly rejected the refresh token (invalid_grant), or
        /// there is no refresh token to use.
        case revoked
    }

    private func refreshAccessToken() async -> RefreshOutcome {
        guard let refreshToken = refreshToken else { return .revoked }

        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let body = [
            "client_id": clientId,
            "client_secret": clientSecret,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token"
        ].map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!)" }
            .joined(separator: "&")

        request.httpBody = body.data(using: .utf8)

        do {
            let (data, _) = try await RetryUtility.withRetryHTTP {
                try await URLSession.shared.data(for: request)
            }
            let response = try JSONDecoder().decode(TokenResponse.self, from: data)

            accessToken = response.access_token
            tokenExpiry = Date().addingTimeInterval(TimeInterval(response.expires_in - 60))

            saveTokens()
            return .refreshed
        } catch {
            logError("Token refresh failed: \(error)")
            if isRevokedRefreshTokenError(error) {
                logWarning("Stored Google refresh token is no longer valid; clearing saved auth")
                resetAuthentication()
                return .revoked
            }
            return RetryUtility.isConnectivityError(error) ? .transientFailure : .rejected
        }
    }

    func ensureValidToken() async -> TokenValidationResult {
        // Refresh proactively if within 5 minutes of expiry, not just when past expiry
        if let expiry = tokenExpiry, Date().addingTimeInterval(300) < expiry, accessToken != nil {
            return .valid
        }
        let outcome = await refreshAccessToken()
        switch outcome {
        case .refreshed:
            return .valid
        case .revoked:
            return .authRevoked
        case .transientFailure, .rejected:
            // The proactive refresh failed, but the current token may still
            // be usable — don't fail the request over it.
            if let expiry = tokenExpiry, Date() < expiry, accessToken != nil {
                return .valid
            }
            return outcome == .transientFailure ? .transientFailure : .refreshRejected
        }
    }

    private func loadTokens() {
        // Try to load from Keychain first
        if let data = KeychainManager.load(account: keychainAccount),
           let tokens = try? JSONDecoder().decode(StoredTokens.self, from: data) {
            accessToken = tokens.accessToken
            refreshToken = tokens.refreshToken
            tokenExpiry = tokens.expiry
            return
        }

        // Migration: try to load from old plaintext file
        if let data = try? Data(contentsOf: tokenFile),
           let tokens = try? JSONDecoder().decode(StoredTokens.self, from: data) {
            accessToken = tokens.accessToken
            refreshToken = tokens.refreshToken
            tokenExpiry = tokens.expiry

            // Migrate to Keychain
            if KeychainManager.save(data: data, account: keychainAccount) {
                // Successfully migrated - delete old plaintext file
                try? FileManager.default.removeItem(at: tokenFile)
                logInfo("Migrated OAuth tokens from file to Keychain")
            }
        }
    }

    private func saveTokens() {
        guard let accessToken = accessToken, let refreshToken = refreshToken, let expiry = tokenExpiry else { return }

        let tokens = StoredTokens(accessToken: accessToken, refreshToken: refreshToken, expiry: expiry)
        if let data = try? JSONEncoder().encode(tokens) {
            // Save to Keychain (secure storage)
            if !KeychainManager.save(data: data, account: keychainAccount) {
                logError("Failed to save tokens to Keychain")
            }
        }
    }

    func invalidateAccessToken() {
        tokenExpiry = nil
    }

    func resetAuthentication() {
        accessToken = nil
        refreshToken = nil
        tokenExpiry = nil
        pendingOAuthState = nil

        if !KeychainManager.delete(account: keychainAccount) {
            logWarning("Failed to delete Google OAuth tokens from Keychain")
        }
        try? FileManager.default.removeItem(at: tokenFile)
    }

    private func isRevokedRefreshTokenError(_ error: Error) -> Bool {
        guard let httpError = error as? HTTPError, httpError.statusCode == 400 else {
            return false
        }
        return httpError.message.contains("invalid_grant")
    }

    private func showCredentialsDialog() {
        let alert = NSAlert()
        alert.messageText = "Google API Credentials Required"
        alert.informativeText = """
        To use Google Calendar sync, you need to:

        1. Go to console.cloud.google.com
        2. Create a project and enable Calendar API
        3. Create OAuth 2.0 credentials (Desktop app)
        4. Download the JSON file
        5. Save it to:
           ~/Library/Application Support/CalendarSync/google_credentials.json

        Then try connecting again.
        """
        alert.addButton(withTitle: "Open Google Console")
        alert.addButton(withTitle: "OK")

        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "https://console.cloud.google.com/apis/credentials")!)
        }
    }

    func disconnect() {
        accessToken = nil
        refreshToken = nil
        tokenExpiry = nil
        // Delete from Keychain
        KeychainManager.delete(account: keychainAccount)
        // Also delete old file if it exists (migration cleanup)
        try? FileManager.default.removeItem(at: tokenFile)
    }
}

/// Simple local HTTP server to receive OAuth callback
class LocalAuthServer {
    private let port: UInt16
    private var serverSocket: Int32 = -1

    init(port: UInt16) {
        self.port = port
    }

    func start(expectedState: String, completion: @escaping (String?) -> Void) {
        serverSocket = socket(AF_INET, SOCK_STREAM, 0)
        guard serverSocket >= 0 else {
            completion(nil)
            return
        }

        var reuse: Int32 = 1
        setsockopt(serverSocket, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = INADDR_ANY

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(serverSocket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        guard bindResult >= 0 else {
            close(serverSocket)
            completion(nil)
            return
        }

        listen(serverSocket, 1)

        // Accept one connection
        var clientAddr = sockaddr_in()
        var clientAddrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let clientSocket = withUnsafeMutablePointer(to: &clientAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                accept(serverSocket, $0, &clientAddrLen)
            }
        }

        guard clientSocket >= 0 else {
            close(serverSocket)
            completion(nil)
            return
        }

        // Read request
        var buffer = [UInt8](repeating: 0, count: 4096)
        let bytesRead = read(clientSocket, &buffer, buffer.count)

        var code: String?
        var stateValid = false
        if bytesRead > 0 {
            let request = String(bytes: buffer[0..<bytesRead], encoding: .utf8) ?? ""
            // Parse code from: GET /callback?code=xxx&state=yyy HTTP/1.1
            if let codeRange = request.range(of: "code="),
               let codeEndRange = request[codeRange.upperBound...].range(of: "&") ?? request[codeRange.upperBound...].range(of: " ") {
                code = String(request[codeRange.upperBound..<codeEndRange.lowerBound])
            }
            // Parse and validate state parameter
            if let stateRange = request.range(of: "state="),
               let stateEndRange = request[stateRange.upperBound...].range(of: "&") ?? request[stateRange.upperBound...].range(of: " ") {
                let receivedState = String(request[stateRange.upperBound..<stateEndRange.lowerBound])
                stateValid = receivedState == expectedState
            }
        }

        // Send response based on state validation
        let response: String
        if stateValid && code != nil {
            response = """
            HTTP/1.1 200 OK\r
            Content-Type: text/html\r
            \r
            <html><body><h1>Authentication successful!</h1><p>You can close this window.</p><script>window.close()</script></body></html>
            """
        } else {
            response = """
            HTTP/1.1 400 Bad Request\r
            Content-Type: text/html\r
            \r
            <html><body><h1>Authentication failed</h1><p>Invalid state parameter. Please try again.</p></body></html>
            """
            code = nil  // Don't return the code if state is invalid
        }
        _ = response.withCString { write(clientSocket, $0, strlen($0)) }

        close(clientSocket)
        close(serverSocket)

        completion(code)
    }
}
