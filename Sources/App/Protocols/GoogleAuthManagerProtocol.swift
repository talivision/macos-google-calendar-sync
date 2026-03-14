import Foundation

/// Protocol for Google authentication operations
/// Enables dependency injection and mocking for tests
protocol GoogleAuthManagerProtocol {
    /// Whether the user is currently authenticated with valid or refreshable tokens
    var isAuthenticated: Bool { get }

    /// The current access token, if available
    var accessToken: String? { get }

    /// Perform full authentication flow (may open browser for OAuth)
    /// - Returns: true if authentication succeeded
    func authenticate() async -> Bool

    /// Ensure the current access token is valid, refreshing if needed
    /// - Returns: true if a valid token is available
    func ensureValidToken() async -> Bool
}
