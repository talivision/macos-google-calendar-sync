import Foundation
@testable import CalendarSync

/// Mock implementation of GoogleCalendarAPIProtocol for testing
class MockGoogleCalendarAPI: GoogleCalendarAPIProtocol {
    // MARK: - Configurable Responses

    var mockCalendars: [GoogleCalendarAPI.Calendar] = []
    var mockEvents: [String: [GoogleCalendarAPI.Event]] = [:] // calendarId -> events
    var mockCreatedCalendar: GoogleCalendarAPI.Calendar?
    var mockCreatedEvent: GoogleCalendarAPI.Event?
    var mockMovedEvent: GoogleCalendarAPI.Event?

    // MARK: - Error Simulation

    var listCalendarsError: Error?
    var listEventsError: Error?
    /// Throws listEventsError (or a temporaryFailure) only on the Nth
    /// listEvents call (1-based). Lets tests fail a sync part-way through,
    /// e.g. after mirrors were already created.
    var listEventsErrorOnCall: Int?
    var createCalendarError: Error?
    var createEventError: Error?
    var moveEventError: Error?
    var deleteEventError: Error?

    /// Simulate network failures for retry testing
    var failureCountBeforeSuccess: Int = 0
    private var currentFailureCount: Int = 0

    // MARK: - Call Tracking

    var listCalendarsCalled = false
    var listEventsCalled = false
    var createCalendarCalled = false
    var createEventCalled = false
    var moveEventCalled = false
    var deleteEventCalled = false

    var listEventsCalendarIds: [String] = []
    var listEventsWindows: [(calendarId: String, from: Date, to: Date)] = []
    var createEventCalendarIds: [String] = []
    var createdEvents: [GoogleCalendarAPI.Event] = []
    var deletedEventIds: [(calendarId: String, eventId: String)] = []
    var movedEvents: [(fromCalendarId: String, eventId: String, toCalendarId: String)] = []

    // MARK: - Protocol Implementation

    func listCalendars() async throws -> [GoogleCalendarAPI.Calendar] {
        listCalendarsCalled = true

        if let error = listCalendarsError {
            throw error
        }

        return mockCalendars
    }

    func listEvents(calendarId: String, from: Date, to: Date) async throws -> [GoogleCalendarAPI.Event] {
        listEventsCalled = true
        listEventsCalendarIds.append(calendarId)
        listEventsWindows.append((calendarId: calendarId, from: from, to: to))

        if let failOnCall = listEventsErrorOnCall, listEventsCalendarIds.count == failOnCall {
            throw listEventsError ?? MockNetworkError.temporaryFailure
        }
        if listEventsErrorOnCall == nil, let error = listEventsError {
            throw error
        }

        return mockEvents[calendarId] ?? []
    }

    func createCalendar(summary: String) async throws -> GoogleCalendarAPI.Calendar {
        createCalendarCalled = true

        if let error = createCalendarError {
            throw error
        }

        if let calendar = mockCreatedCalendar {
            return calendar
        }

        return GoogleCalendarAPI.Calendar(id: "new-calendar-\(UUID().uuidString)", summary: summary, primary: false)
    }

    func createEvent(calendarId: String, event: GoogleCalendarAPI.Event) async throws -> GoogleCalendarAPI.Event {
        createEventCalled = true
        createEventCalendarIds.append(calendarId)
        createdEvents.append(event)

        // Simulate failures for retry testing
        if currentFailureCount < failureCountBeforeSuccess {
            currentFailureCount += 1
            throw MockNetworkError.temporaryFailure
        }

        if let error = createEventError {
            throw error
        }

        if let mockEvent = mockCreatedEvent {
            addMockEvent(mockEvent, toCalendar: calendarId)
            return mockEvent
        }

        // Return event with generated ID
        let createdEvent = GoogleCalendarAPI.Event(
            id: "created-\(UUID().uuidString)",
            summary: event.summary,
            description: event.description,
            location: event.location,
            start: event.start,
            end: event.end,
            status: "confirmed"
        )
        addMockEvent(createdEvent, toCalendar: calendarId)
        return createdEvent
    }

    func moveEvent(fromCalendarId: String, eventId: String, toCalendarId: String) async throws -> GoogleCalendarAPI.Event {
        moveEventCalled = true
        movedEvents.append((fromCalendarId: fromCalendarId, eventId: eventId, toCalendarId: toCalendarId))

        if let error = moveEventError {
            throw error
        }

        if let mockEvent = mockMovedEvent {
            return mockEvent
        }

        return GoogleCalendarAPI.Event(
            id: eventId,
            summary: "Moved Event",
            start: GoogleCalendarAPI.EventDateTime(dateTime: ISO8601DateFormatter().string(from: Date())),
            end: GoogleCalendarAPI.EventDateTime(dateTime: ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600)))
        )
    }

    func deleteEvent(calendarId: String, eventId: String) async throws {
        deleteEventCalled = true
        deletedEventIds.append((calendarId: calendarId, eventId: eventId))

        if let error = deleteEventError {
            throw error
        }

        mockEvents[calendarId]?.removeAll { $0.id == eventId }
    }

    // MARK: - Test Helpers

    func reset() {
        mockCalendars = []
        mockEvents = [:]
        mockCreatedCalendar = nil
        mockCreatedEvent = nil
        mockMovedEvent = nil

        listCalendarsError = nil
        listEventsError = nil
        listEventsErrorOnCall = nil
        createCalendarError = nil
        createEventError = nil
        moveEventError = nil
        deleteEventError = nil

        failureCountBeforeSuccess = 0
        currentFailureCount = 0

        listCalendarsCalled = false
        listEventsCalled = false
        createCalendarCalled = false
        createEventCalled = false
        moveEventCalled = false
        deleteEventCalled = false

        listEventsCalendarIds = []
        listEventsWindows = []
        createEventCalendarIds = []
        createdEvents = []
        deletedEventIds = []
        movedEvents = []
    }

    /// Add a mock event to a calendar
    func addMockEvent(_ event: GoogleCalendarAPI.Event, toCalendar calendarId: String) {
        if mockEvents[calendarId] == nil {
            mockEvents[calendarId] = []
        }
        mockEvents[calendarId]?.append(event)
    }
}

/// Mock network errors for testing retry behavior
enum MockNetworkError: Error {
    case temporaryFailure
    case permanentFailure
}
