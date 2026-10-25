import Testing
import Foundation
@testable import CalendarSyncCore

@Suite("Retry Utility Tests")
struct RetryUtilityTests {

    @Test("Google rate limit 403 is retryable")
    func googleRateLimit403IsRetryable() {
        let error = HTTPError(
            statusCode: 403,
            message: #"{"error":{"errors":[{"domain":"usageLimits","reason":"rateLimitExceeded","message":"Rate Limit Exceeded"}],"code":403,"message":"Rate Limit Exceeded"}}"#
        )

        #expect(RetryUtility.isRetryable(error))
    }

    @Test("Generic 403 is not retryable")
    func generic403IsNotRetryable() {
        let error = HTTPError(statusCode: 403, message: "Forbidden")
        #expect(!RetryUtility.isRetryable(error))
    }

    @Test("Failing to reach the server is a connectivity error")
    func unreachableIsConnectivityError() {
        #expect(RetryUtility.isConnectivityError(URLError(.networkConnectionLost)))
        #expect(RetryUtility.isConnectivityError(URLError(.notConnectedToInternet)))
        #expect(RetryUtility.isConnectivityError(URLError(.secureConnectionFailed)))
    }

    @Test("A server response is never a connectivity error")
    func serverResponseIsNotConnectivityError() {
        #expect(!RetryUtility.isConnectivityError(HTTPError(statusCode: 400, message: "invalid_client")))
        #expect(!RetryUtility.isConnectivityError(HTTPError(statusCode: 503, message: "Unavailable")))
        #expect(!RetryUtility.isConnectivityError(URLError(.badServerResponse)))
    }
}
