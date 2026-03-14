import EventKit
import Foundation

final class EventKitCalendarSource: CalendarSourceProtocol {
    let wrapped: EKSource

    init(_ wrapped: EKSource) {
        self.wrapped = wrapped
    }

    var sourceIdentifier: String { wrapped.sourceIdentifier }

    var title: String { wrapped.title }

    var sourceType: CalendarSourceType {
        wrapped.sourceType == .calDAV ? .calDAV : .other
    }
}

final class EventKitCalendar: CalendarProtocol {
    let wrapped: EKCalendar

    init(_ wrapped: EKCalendar) {
        self.wrapped = wrapped
    }

    var calendarIdentifier: String { wrapped.calendarIdentifier }

    var title: String {
        get { wrapped.title }
        set { wrapped.title = newValue }
    }

    var source: (any CalendarSourceProtocol)? {
        get { wrapped.source.map(EventKitCalendarSource.init) }
        set { wrapped.source = (newValue as? EventKitCalendarSource)?.wrapped }
    }

    var cgColor: CGColor? {
        get { wrapped.cgColor }
        set { wrapped.cgColor = newValue }
    }
}

final class EventKitCalendarEvent: CalendarEventProtocol {
    let wrapped: EKEvent

    init(_ wrapped: EKEvent) {
        self.wrapped = wrapped
    }

    var eventIdentifier: String? { wrapped.eventIdentifier }

    var calendar: (any CalendarProtocol)? {
        get { wrapped.calendar.map(EventKitCalendar.init) }
        set { wrapped.calendar = (newValue as? EventKitCalendar)?.wrapped }
    }

    var title: String? {
        get { wrapped.title }
        set { wrapped.title = newValue }
    }

    var notes: String? {
        get { wrapped.notes }
        set { wrapped.notes = newValue }
    }

    var location: String? {
        get { wrapped.location }
        set { wrapped.location = newValue }
    }

    var startDate: Date? {
        get { wrapped.startDate }
        set { wrapped.startDate = newValue }
    }

    var endDate: Date? {
        get { wrapped.endDate }
        set { wrapped.endDate = newValue }
    }

    var isAllDay: Bool {
        get { wrapped.isAllDay }
        set { wrapped.isAllDay = newValue }
    }
}

final class EventKitCalendarStore: CalendarStoreProtocol {
    private let eventStore: EKEventStore

    init(eventStore: EKEventStore = EKEventStore()) {
        self.eventStore = eventStore
    }

    var sources: [any CalendarSourceProtocol] {
        eventStore.sources.map(EventKitCalendarSource.init)
    }

    func requestCalendarAccess() async throws -> Bool {
        if #available(macOS 14.0, *) {
            return try await eventStore.requestFullAccessToEvents()
        }
        return try await eventStore.requestAccess(to: .event)
    }

    func calendars() -> [any CalendarProtocol] {
        eventStore.calendars(for: .event).map(EventKitCalendar.init)
    }

    func makeCalendar() -> any CalendarProtocol {
        EventKitCalendar(EKCalendar(for: .event, eventStore: eventStore))
    }

    func saveCalendar(_ calendar: any CalendarProtocol) throws {
        guard let calendar = calendar as? EventKitCalendar else { return }
        try eventStore.saveCalendar(calendar.wrapped, commit: true)
    }

    func events(from startDate: Date, to endDate: Date, calendar: any CalendarProtocol) -> [any CalendarEventProtocol] {
        guard let calendar = calendar as? EventKitCalendar else { return [] }
        let predicate = eventStore.predicateForEvents(withStart: startDate, end: endDate, calendars: [calendar.wrapped])
        return eventStore.events(matching: predicate).map(EventKitCalendarEvent.init)
    }

    func makeEvent() -> any CalendarEventProtocol {
        EventKitCalendarEvent(EKEvent(eventStore: eventStore))
    }

    func save(_ event: any CalendarEventProtocol) throws {
        try save(event, commit: true)
    }

    func save(_ event: any CalendarEventProtocol, commit: Bool) throws {
        guard let event = event as? EventKitCalendarEvent else { return }
        try eventStore.save(event.wrapped, span: .thisEvent, commit: commit)
    }

    func remove(_ event: any CalendarEventProtocol) throws {
        guard let event = event as? EventKitCalendarEvent else { return }
        try eventStore.remove(event.wrapped, span: .thisEvent)
    }
}
