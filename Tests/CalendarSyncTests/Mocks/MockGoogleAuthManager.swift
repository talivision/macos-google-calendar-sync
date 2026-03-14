import Foundation
@testable import CalendarSync

/// Mock implementation of GoogleAuthManagerProtocol for testing
class MockGoogleAuthManager: GoogleAuthManagerProtocol {
    // MARK: - Configurable State

    var mockIsAuthenticated: Bool = true
    var mockAccessToken: String? = "mock-access-token"
    var mockAuthenticateResult: Bool = true
    var mockEnsureValidTokenResult: Bool = true

    // MARK: - Call Tracking

    var authenticateCalled = false
    var ensureValidTokenCalled = false
    var authenticateCallCount = 0
    var ensureValidTokenCallCount = 0

    // MARK: - Protocol Implementation

    var isAuthenticated: Bool {
        return mockIsAuthenticated
    }

    var accessToken: String? {
        return mockAccessToken
    }

    func authenticate() async -> Bool {
        authenticateCalled = true
        authenticateCallCount += 1
        return mockAuthenticateResult
    }

    func ensureValidToken() async -> Bool {
        ensureValidTokenCalled = true
        ensureValidTokenCallCount += 1
        return mockEnsureValidTokenResult
    }

    // MARK: - Test Helpers

    func reset() {
        mockIsAuthenticated = true
        mockAccessToken = "mock-access-token"
        mockAuthenticateResult = true
        mockEnsureValidTokenResult = true
        authenticateCalled = false
        ensureValidTokenCalled = false
        authenticateCallCount = 0
        ensureValidTokenCallCount = 0
    }
}
