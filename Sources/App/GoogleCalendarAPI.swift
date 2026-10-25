import Foundation
import CalendarSyncCore

/// Google Calendar API client
class GoogleCalendarAPI: GoogleCalendarAPIProtocol {
    /// Maximum results per page for event listing
    static let maxResultsPerPage = 2500
    private static let writeRetryConfiguration = RetryConfiguration(
        maxAttempts: 6,
        initialDelay: 2.0,
        multiplier: 2.0,
        maxDelay: 120.0
    )

    private let authManager: GoogleAuthManager
    private let baseUrl = "https://www.googleapis.com/calendar/v3"

    init(authManager: GoogleAuthManager) {
        self.authManager = authManager
    }

    // MARK: - Data Models

    struct CalendarList: Codable {
        let items: [Calendar]?
    }

    struct Calendar: Codable {
        let id: String
        let summary: String
        let primary: Bool?
    }

    struct EventList: Codable {
        let items: [Event]?
        let nextPageToken: String?
        let nextSyncToken: String?
    }

    struct Event: Codable {
        let id: String?
        let summary: String?
        let description: String?
        let location: String?
        let start: EventDateTime?
        let end: EventDateTime?
        let status: String?
        let created: String?
        let updated: String?
        let iCalUID: String?

        init(id: String? = nil, summary: String?, description: String? = nil, location: String? = nil,
             start: EventDateTime?, end: EventDateTime?, status: String? = nil) {
            self.id = id
            self.summary = summary
            self.description = description
            self.location = location
            self.start = start
            self.end = end
            self.status = status
            self.created = nil
            self.updated = nil
            self.iCalUID = nil
        }
    }

    struct EventDateTime: Codable {
        let dateTime: String?
        let date: String?
        let timeZone: String?

        init(dateTime: String? = nil, date: String? = nil, timeZone: String? = nil) {
            self.dateTime = dateTime
            self.date = date
            self.timeZone = timeZone
        }
    }

    // MARK: - API Methods

    /// Returns a usable access token, refreshing if needed.
    /// - Throws: `APIError.tokenRefreshFailed` when Google couldn't be reached
    ///   to refresh the token (e.g. offline) — credentials are still intact.
    ///   `APIError.tokenRefreshRejected` when Google answered the refresh with
    ///   an error other than a revoked grant. `APIError.notAuthenticated` only when the stored grant
    ///   is revoked or missing, i.e. the user must reconnect.
    private func validAccessToken() async throws -> String {
        switch await authManager.ensureValidToken() {
        case .valid:
            guard let token = authManager.accessToken else {
                throw APIError.notAuthenticated
            }
            return token
        case .transientFailure:
            throw APIError.tokenRefreshFailed
        case .refreshRejected:
            throw APIError.tokenRefreshRejected
        case .authRevoked:
            throw APIError.notAuthenticated
        }
    }

    func listCalendars() async throws -> [Calendar] {
        let token = try await validAccessToken()

        var request = URLRequest(url: URL(string: "\(baseUrl)/users/me/calendarList")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, _) = try await RetryUtility.withRetryHTTP {
            try await URLSession.shared.data(for: request)
        }

        let result = try JSONDecoder().decode(CalendarList.self, from: data)
        return result.items ?? []
    }

    func getPrimaryCalendarId() async throws -> String {
        let calendars = try await listCalendars()
        if let primary = calendars.first(where: { $0.primary == true }) {
            return primary.id
        }
        throw APIError.noPrimaryCalendar
    }

    func listEvents(calendarId: String, from: Date, to: Date) async throws -> [Event] {
        let token = try await validAccessToken()

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        var allEvents: [Event] = []
        var pageToken: String? = nil

        repeat {
            var components = URLComponents(string: "\(baseUrl)/calendars/\(calendarId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!)/events")!
            components.queryItems = [
                URLQueryItem(name: "timeMin", value: formatter.string(from: from)),
                URLQueryItem(name: "timeMax", value: formatter.string(from: to)),
                URLQueryItem(name: "singleEvents", value: "true"),
                URLQueryItem(name: "maxResults", value: "\(Self.maxResultsPerPage)")
            ]
            if let token = pageToken {
                components.queryItems?.append(URLQueryItem(name: "pageToken", value: token))
            }

            var request = URLRequest(url: components.url!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

            let (data, _) = try await RetryUtility.withRetryHTTP {
                try await URLSession.shared.data(for: request)
            }

            let result = try JSONDecoder().decode(EventList.self, from: data)
            allEvents.append(contentsOf: result.items ?? [])
            pageToken = result.nextPageToken
        } while pageToken != nil

        return allEvents
    }

    /// Create a new calendar in Google Calendar
    func createCalendar(summary: String) async throws -> Calendar {
        let token = try await validAccessToken()

        let url = URL(string: "\(baseUrl)/calendars")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let body = ["summary": summary]
        request.httpBody = try JSONEncoder().encode(body)

        let (data, _) = try await RetryUtility.withRetryHTTP {
            try await URLSession.shared.data(for: request)
        }

        return try JSONDecoder().decode(Calendar.self, from: data)
    }

    func createEvent(calendarId: String, event: Event) async throws -> Event {
        let token = try await validAccessToken()

        let url = URL(string: "\(baseUrl)/calendars/\(calendarId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!)/events")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let encoder = JSONEncoder()
        request.httpBody = try encoder.encode(event)

        let (data, _) = try await RetryUtility.withRetryHTTP(configuration: Self.writeRetryConfiguration) {
            try await URLSession.shared.data(for: request)
        }

        return try JSONDecoder().decode(Event.self, from: data)
    }

    /// Move an event from one calendar to another
    func moveEvent(fromCalendarId: String, eventId: String, toCalendarId: String) async throws -> Event {
        let token = try await validAccessToken()

        var components = URLComponents(string: "\(baseUrl)/calendars/\(fromCalendarId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!)/events/\(eventId)/move")!
        components.queryItems = [
            URLQueryItem(name: "destination", value: toCalendarId)
        ]

        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, _) = try await RetryUtility.withRetryHTTP(configuration: Self.writeRetryConfiguration) {
            try await URLSession.shared.data(for: request)
        }

        return try JSONDecoder().decode(Event.self, from: data)
    }

    /// Delete an event from Google Calendar.
    /// Used only for events that originated from iCloud and were synced to Google.
    func deleteEvent(calendarId: String, eventId: String) async throws {
        let token = try await validAccessToken()

        let url = URL(string: "\(baseUrl)/calendars/\(calendarId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!)/events/\(eventId)")!
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        // Delete with retry, but accept 204 (success) and 410 (already deleted) as valid responses
        try await RetryUtility.withRetry(configuration: Self.writeRetryConfiguration) {
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                let statusCode = httpResponse.statusCode
                // 204 No Content = success, 410 Gone = already deleted (both are acceptable)
                if statusCode == 204 || statusCode == 410 {
                    return
                }
                // For other non-success codes, throw an error for potential retry
                if !(200...299).contains(statusCode) {
                    let message = String(data: data, encoding: .utf8) ?? "Unknown error"
                    throw HTTPError(statusCode: statusCode, message: message)
                }
            }
        }
    }

    // MARK: - Errors

    enum APIError: LocalizedError {
        case notAuthenticated
        case tokenRefreshFailed
        case tokenRefreshRejected
        case noPrimaryCalendar
        case invalidResponse
        case httpError(statusCode: Int, message: String)

        var errorDescription: String? {
            switch self {
            case .notAuthenticated:
                return "Not authenticated with Google"
            case .tokenRefreshFailed:
                return "Could not refresh Google access token — check your network connection"
            case .tokenRefreshRejected:
                return "Google rejected the access token refresh — check the logs for details"
            case .noPrimaryCalendar:
                return "No primary calendar found"
            case .invalidResponse:
                return "Invalid response from server"
            case .httpError(let code, let message):
                return "HTTP \(code): \(message)"
            }
        }
    }
}
