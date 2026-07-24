import Foundation
@testable import CalendarSync

/// Mock implementation of GoogleAuthManagerProtocol for testing
class MockGoogleAuthManager: GoogleAuthManagerProtocol {
    // MARK: - Configurable State

    var mockIsAuthenticated: Bool = true
    var mockAccessToken: String? = "mock-access-token"
    var mockAuthenticateResult: AuthenticationOutcome = .success
    var mockEnsureValidTokenResult: TokenValidationResult = .valid

    // MARK: - Call Tracking

    var authenticateCalled = false
    var ensureValidTokenCalled = false
    var resetAuthenticationCalled = false
    var invalidateAccessTokenCalled = false
    var authenticateCallCount = 0
    var ensureValidTokenCallCount = 0
    var resetAuthenticationCallCount = 0

    // MARK: - Protocol Implementation

    var isAuthenticated: Bool {
        return mockIsAuthenticated
    }

    var accessToken: String? {
        return mockAccessToken
    }

    func authenticate() async -> AuthenticationOutcome {
        authenticateCalled = true
        authenticateCallCount += 1
        return mockAuthenticateResult
    }

    func ensureValidToken() async -> TokenValidationResult {
        ensureValidTokenCalled = true
        ensureValidTokenCallCount += 1
        return mockEnsureValidTokenResult
    }

    func invalidateAccessToken() {
        invalidateAccessTokenCalled = true
    }

    func resetAuthentication() {
        resetAuthenticationCalled = true
        resetAuthenticationCallCount += 1
        mockIsAuthenticated = false
        mockAccessToken = nil
    }

    // MARK: - Test Helpers

    func reset() {
        mockIsAuthenticated = true
        mockAccessToken = "mock-access-token"
        mockAuthenticateResult = .success
        mockEnsureValidTokenResult = .valid
        authenticateCalled = false
        ensureValidTokenCalled = false
        resetAuthenticationCalled = false
        invalidateAccessTokenCalled = false
        authenticateCallCount = 0
        ensureValidTokenCallCount = 0
        resetAuthenticationCallCount = 0
    }
}
