import Testing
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
}
