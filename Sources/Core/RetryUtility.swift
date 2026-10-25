import Foundation

/// Configuration for retry behavior
public struct RetryConfiguration {
    /// Maximum number of retry attempts (including the initial attempt)
    public let maxAttempts: Int

    /// Initial delay before first retry (in seconds)
    public let initialDelay: TimeInterval

    /// Multiplier applied to delay after each retry
    public let multiplier: Double

    /// Maximum delay between retries (in seconds)
    public let maxDelay: TimeInterval

    /// Default configuration: 3 attempts, 1s initial delay, 2x multiplier, 60s max
    public static let `default` = RetryConfiguration(
        maxAttempts: 3,
        initialDelay: 1.0,
        multiplier: 2.0,
        maxDelay: 60.0
    )

    public init(maxAttempts: Int, initialDelay: TimeInterval, multiplier: Double, maxDelay: TimeInterval) {
        self.maxAttempts = maxAttempts
        self.initialDelay = initialDelay
        self.multiplier = multiplier
        self.maxDelay = maxDelay
    }
}

/// Error wrapper that includes HTTP status code for retry decisions
public struct HTTPError: Error {
    public let statusCode: Int
    public let message: String

    public init(statusCode: Int, message: String) {
        self.statusCode = statusCode
        self.message = message
    }
}

/// Utility for retrying async operations with exponential backoff
public enum RetryUtility {
    /// HTTP status codes that should trigger a retry
    private static let retryableStatusCodes: Set<Int> = [500, 502, 503, 504, 408, 429]

    /// HTTP status codes that should NOT be retried (client errors)
    private static let nonRetryableStatusCodes: Set<Int> = [400, 403, 404, 410]

    private static let googleRateLimitMarkers = [
        "\"reason\": \"rateLimitExceeded\"",
        "\"reason\":\"rateLimitExceeded\"",
        "\"reason\": \"userRateLimitExceeded\"",
        "\"reason\":\"userRateLimitExceeded\"",
        "Rate Limit Exceeded",
        "User Rate Limit Exceeded"
    ]

    private static func isGoogleRateLimitError(_ httpError: HTTPError) -> Bool {
        guard httpError.statusCode == 403 else { return false }
        return googleRateLimitMarkers.contains { httpError.message.contains($0) }
    }

    /// Determines if an error is retryable based on HTTP status code
    public static func isRetryable(_ error: Error) -> Bool {
        if let httpError = error as? HTTPError {
            return retryableStatusCodes.contains(httpError.statusCode) || isGoogleRateLimitError(httpError)
        }

        return isConnectivityError(error)
    }

    /// True when the request never got an answer from the server (offline,
    /// connection dropped, DNS/host unreachable, timeout). Any response from
    /// the server, including a rejection, is not a connectivity error.
    public static func isConnectivityError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .networkConnectionLost, .notConnectedToInternet,
             .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .dataNotAllowed, .internationalRoamingOff:
            return true
        // A captive portal intercepts TLS, so Google itself was never reached.
        case .secureConnectionFailed, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid:
            return true
        default:
            return false
        }
    }

    /// Execute an async operation with retry logic
    /// - Parameters:
    ///   - configuration: Retry configuration (defaults to standard config)
    ///   - operation: The async throwing operation to execute
    /// - Returns: The result of the operation if successful
    /// - Throws: The last error if all retries are exhausted
    public static func withRetry<T>(
        configuration: RetryConfiguration = .default,
        operation: () async throws -> T
    ) async throws -> T {
        var lastError: Error?
        var currentDelay = configuration.initialDelay

        for attempt in 1...configuration.maxAttempts {
            do {
                return try await operation()
            } catch {
                lastError = error

                // Don't retry non-retryable errors
                if let httpError = error as? HTTPError,
                   nonRetryableStatusCodes.contains(httpError.statusCode),
                   !isGoogleRateLimitError(httpError) {
                    throw error
                }

                // Check if error is retryable
                guard isRetryable(error) else {
                    throw error
                }

                // Don't wait after the last attempt
                if attempt < configuration.maxAttempts {
                    logDebug("[Retry] Attempt \(attempt) failed: \(error.localizedDescription). Retrying in \(currentDelay)s...")

                    try await Task.sleep(nanoseconds: UInt64(currentDelay * 1_000_000_000))

                    // Apply exponential backoff with max cap
                    currentDelay = min(currentDelay * configuration.multiplier, configuration.maxDelay)
                } else {
                    logWarning("[Retry] All \(configuration.maxAttempts) attempts failed")
                }
            }
        }

        throw lastError ?? NSError(domain: "RetryUtility", code: -1, userInfo: [NSLocalizedDescriptionKey: "Unknown error"])
    }

    /// Execute an async operation with retry logic, extracting HTTP status from URLResponse
    /// - Parameters:
    ///   - configuration: Retry configuration
    ///   - operation: Operation returning (Data, URLResponse)
    /// - Returns: Tuple of (Data, URLResponse)
    public static func withRetryHTTP(
        configuration: RetryConfiguration = .default,
        operation: () async throws -> (Data, URLResponse)
    ) async throws -> (Data, URLResponse) {
        return try await withRetry(configuration: configuration) {
            let (data, response) = try await operation()

            // Check for HTTP errors that might need retry
            if let httpResponse = response as? HTTPURLResponse {
                let statusCode = httpResponse.statusCode

                if !(200...299).contains(statusCode) {
                    let message = String(data: data, encoding: .utf8) ?? "Unknown error"
                    throw HTTPError(statusCode: statusCode, message: message)
                }
            }

            return (data, response)
        }
    }
}
