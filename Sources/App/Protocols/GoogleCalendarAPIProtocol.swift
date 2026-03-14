import Foundation

/// Protocol for Google Calendar API operations
/// Enables dependency injection and mocking for tests
protocol GoogleCalendarAPIProtocol {
    /// List all calendars accessible to the authenticated user
    func listCalendars() async throws -> [GoogleCalendarAPI.Calendar]

    /// List events from a specific calendar within a date range
    /// - Parameters:
    ///   - calendarId: The calendar ID to list events from
    ///   - from: Start of the date range
    ///   - to: End of the date range
    /// - Returns: Array of events in the date range
    func listEvents(calendarId: String, from: Date, to: Date) async throws -> [GoogleCalendarAPI.Event]

    /// Create a new calendar
    /// - Parameter summary: The name/summary for the new calendar
    /// - Returns: The created calendar
    func createCalendar(summary: String) async throws -> GoogleCalendarAPI.Calendar

    /// Create a new event in a calendar
    /// - Parameters:
    ///   - calendarId: The calendar to add the event to
    ///   - event: The event data
    /// - Returns: The created event with server-assigned ID
    func createEvent(calendarId: String, event: GoogleCalendarAPI.Event) async throws -> GoogleCalendarAPI.Event

    /// Move an event from one calendar to another
    /// - Parameters:
    ///   - fromCalendarId: Source calendar ID
    ///   - eventId: ID of the event to move
    ///   - toCalendarId: Destination calendar ID
    /// - Returns: The moved event
    func moveEvent(fromCalendarId: String, eventId: String, toCalendarId: String) async throws -> GoogleCalendarAPI.Event

    /// Delete an event from a calendar
    /// - Parameters:
    ///   - calendarId: The calendar containing the event
    ///   - eventId: ID of the event to delete
    func deleteEvent(calendarId: String, eventId: String) async throws
}
