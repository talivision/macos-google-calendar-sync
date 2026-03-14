import Foundation
import CoreGraphics

enum CalendarSourceType: Equatable {
    case calDAV
    case other
}

protocol CalendarSourceProtocol: AnyObject {
    var sourceIdentifier: String { get }
    var title: String { get }
    var sourceType: CalendarSourceType { get }
}

protocol CalendarProtocol: AnyObject {
    var calendarIdentifier: String { get }
    var title: String { get set }
    var source: (any CalendarSourceProtocol)? { get set }
    var cgColor: CGColor? { get set }
}

protocol CalendarEventProtocol: AnyObject {
    var eventIdentifier: String? { get }
    var calendar: (any CalendarProtocol)? { get set }
    var title: String? { get set }
    var notes: String? { get set }
    var location: String? { get set }
    var startDate: Date? { get set }
    var endDate: Date? { get set }
    var isAllDay: Bool { get set }
}

protocol CalendarStoreProtocol {
    var sources: [any CalendarSourceProtocol] { get }

    func requestCalendarAccess() async throws -> Bool
    func calendars() -> [any CalendarProtocol]
    func makeCalendar() -> any CalendarProtocol
    func saveCalendar(_ calendar: any CalendarProtocol) throws
    func events(from startDate: Date, to endDate: Date, calendar: any CalendarProtocol) -> [any CalendarEventProtocol]
    func makeEvent() -> any CalendarEventProtocol
    func save(_ event: any CalendarEventProtocol) throws
    func save(_ event: any CalendarEventProtocol, commit: Bool) throws
    func remove(_ event: any CalendarEventProtocol) throws
}
