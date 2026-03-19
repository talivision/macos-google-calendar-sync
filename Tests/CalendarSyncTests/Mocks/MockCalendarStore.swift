import CoreGraphics
import Foundation
@testable import CalendarSync

final class MockCalendarSource: CalendarSourceProtocol {
    let sourceIdentifier: String
    var title: String
    let sourceType: CalendarSourceType

    init(sourceIdentifier: String, title: String, sourceType: CalendarSourceType) {
        self.sourceIdentifier = sourceIdentifier
        self.title = title
        self.sourceType = sourceType
    }
}

final class MockCalendar: CalendarProtocol {
    let calendarIdentifier: String
    var title: String
    var source: (any CalendarSourceProtocol)?
    var cgColor: CGColor?

    init(calendarIdentifier: String, title: String, source: (any CalendarSourceProtocol)? = nil) {
        self.calendarIdentifier = calendarIdentifier
        self.title = title
        self.source = source
    }
}

final class MockCalendarEvent: CalendarEventProtocol {
    var eventIdentifier: String?
    var calendar: (any CalendarProtocol)?
    var title: String?
    var notes: String?
    var location: String?
    var startDate: Date?
    var endDate: Date?
    var isAllDay: Bool = false

    init(
        eventIdentifier: String? = nil,
        calendar: (any CalendarProtocol)? = nil,
        title: String? = nil,
        startDate: Date? = nil,
        endDate: Date? = nil
    ) {
        self.eventIdentifier = eventIdentifier
        self.calendar = calendar
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
    }
}

final class MockCalendarStore: CalendarStoreProtocol {
    var sources: [any CalendarSourceProtocol] = []
    private(set) var calendarsById: [String: MockCalendar] = [:]
    private(set) var eventsByCalendarId: [String: [MockCalendarEvent]] = [:]

    var requestCalendarAccessResult = true
    var removeError: Error?
    var removedEventIds: [String] = []
    var savedCalendarIds: [String] = []

    private var nextCalendarId = 1
    private var nextEventId = 1

    func requestCalendarAccess() async throws -> Bool {
        requestCalendarAccessResult
    }

    func calendars() -> [any CalendarProtocol] {
        calendarsById.values.sorted { $0.title < $1.title }
    }

    func makeCalendar() -> any CalendarProtocol {
        let calendar = MockCalendar(calendarIdentifier: "mock-calendar-\(nextCalendarId)", title: "")
        nextCalendarId += 1
        return calendar
    }

    func saveCalendar(_ calendar: any CalendarProtocol) throws {
        guard let calendar = calendar as? MockCalendar else { return }
        calendarsById[calendar.calendarIdentifier] = calendar
        eventsByCalendarId[calendar.calendarIdentifier, default: []] = eventsByCalendarId[calendar.calendarIdentifier, default: []]
        savedCalendarIds.append(calendar.calendarIdentifier)
    }

    func events(from startDate: Date, to endDate: Date, calendar: any CalendarProtocol) -> [any CalendarEventProtocol] {
        guard let calendar = calendar as? MockCalendar else { return [] }
        return eventsByCalendarId[calendar.calendarIdentifier, default: []].filter { event in
            guard let eventStart = event.startDate else { return false }
            let eventEnd = event.endDate ?? eventStart
            return eventEnd >= startDate && eventStart <= endDate
        }
    }

    func makeEvent() -> any CalendarEventProtocol {
        MockCalendarEvent()
    }

    func save(_ event: any CalendarEventProtocol) throws {
        try save(event, commit: true)
    }

    func save(_ event: any CalendarEventProtocol, commit: Bool) throws {
        guard let event = event as? MockCalendarEvent,
              let calendarId = event.calendar?.calendarIdentifier else { return }

        if event.eventIdentifier == nil {
            event.eventIdentifier = "mock-event-\(nextEventId)"
            nextEventId += 1
        }

        var events = eventsByCalendarId[calendarId, default: []]
        if let existingIndex = events.firstIndex(where: { $0.eventIdentifier == event.eventIdentifier }) {
            events[existingIndex] = event
        } else {
            events.append(event)
        }
        eventsByCalendarId[calendarId] = events
    }

    func remove(_ event: any CalendarEventProtocol) throws {
        if let removeError {
            throw removeError
        }
        guard let eventId = event.eventIdentifier,
              let calendarId = event.calendar?.calendarIdentifier else { return }
        eventsByCalendarId[calendarId]?.removeAll { $0.eventIdentifier == eventId }
        removedEventIds.append(eventId)
    }

    @discardableResult
    func addCalendar(id: String, title: String, source: (any CalendarSourceProtocol)? = nil) -> MockCalendar {
        let calendar = MockCalendar(calendarIdentifier: id, title: title, source: source)
        calendarsById[id] = calendar
        eventsByCalendarId[id] = eventsByCalendarId[id, default: []]
        return calendar
    }

    @discardableResult
    func addEvent(
        id: String,
        title: String,
        startDate: Date,
        endDate: Date,
        calendar: MockCalendar
    ) -> MockCalendarEvent {
        let event = MockCalendarEvent(
            eventIdentifier: id,
            calendar: calendar,
            title: title,
            startDate: startDate,
            endDate: endDate
        )
        eventsByCalendarId[calendar.calendarIdentifier, default: []].append(event)
        return event
    }

    func events(in calendarId: String) -> [MockCalendarEvent] {
        eventsByCalendarId[calendarId, default: []]
    }
}
