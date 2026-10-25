import Foundation

/// Outcome of validating/refreshing the Google access token.
enum TokenValidationResult: Equatable {
    /// A usable access token is available.
    case valid
    /// Google couldn't be reached to refresh the token (e.g. no network).
    /// Stored credentials are still intact — retry later.
    case transientFailure
    /// Google answered the refresh with an error other than a revoked grant
    /// (e.g. server error, invalid client). Stored credentials are kept.
    case refreshRejected
    /// Google rejected the stored grant (or none exists). The user must
    /// reconnect via the OAuth flow.
    case authRevoked
}

/// Outcome of a full authentication attempt.
enum AuthenticationOutcome: Equatable {
    case success
    /// Google was unreachable (e.g. offline). Stored credentials remain
    /// intact — retry when the network is back.
    case transientFailure
    /// The OAuth flow did not complete (cancelled, failed, or credentials
    /// missing). The user has already been shown the relevant UI.
    case failed
}

/// Protocol for Google authentication operations
/// Enables dependency injection and mocking for tests
protocol GoogleAuthManagerProtocol {
    /// Whether the user is currently authenticated with valid or refreshable tokens
    var isAuthenticated: Bool { get }

    /// The current access token, if available
    var accessToken: String? { get }

    /// Perform full authentication flow (may open browser for OAuth)
    func authenticate() async -> AuthenticationOutcome

    /// Ensure the current access token is valid, refreshing if needed
    func ensureValidToken() async -> TokenValidationResult

    /// Discard the cached access token (e.g. after a 401) so the next request
    /// refreshes it. Leaves the refresh token untouched.
    func invalidateAccessToken()

    /// Clear any stored Google OAuth tokens.
    func resetAuthentication()
}
