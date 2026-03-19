import Foundation
import CalendarSyncCore

enum SyncEventAnalysis {
    static func googleEventStartDate(_ event: GoogleCalendarAPI.Event) -> Date? {
        if let dateTime = event.start?.dateTime {
            return DateUtilities.parseISO8601(dateTime)
        }
        if let date = event.start?.date {
            return DateUtilities.parseDate(date)
        }
        return nil
    }

    static func matches(googleEvent: GoogleCalendarAPI.Event, icloudEvent: any CalendarEventProtocol) -> Bool {
        EventMatchingUtility.eventsMatch(
            title1: googleEvent.summary,
            start1: googleEventStartDate(googleEvent),
            title2: icloudEvent.title,
            start2: icloudEvent.startDate
        )
    }

    static func containsMatch(for googleEvent: GoogleCalendarAPI.Event, in icloudEvents: [any CalendarEventProtocol]) -> Bool {
        icloudEvents.contains { matches(googleEvent: googleEvent, icloudEvent: $0) }
    }

    static func containsMatch(for icloudEvent: any CalendarEventProtocol, in googleEvents: [GoogleCalendarAPI.Event]) -> Bool {
        googleEvents.contains { matches(googleEvent: $0, icloudEvent: icloudEvent) }
    }

    static func findOrphanedGoogleEvents(
        googleSyncEvents: [GoogleCalendarAPI.Event],
        managedMirrorIds: Set<String>,
        syncState: SyncState
    ) -> [(id: String, title: String)] {
        googleSyncEvents.compactMap { googleEvent in
            guard let googleId = googleEvent.id,
                  googleEvent.status != "cancelled" else {
                return nil
            }

            if syncState.managedMirrors.contains(where: { $0.direction == .icloudToGoogle && $0.mirrorEventId == googleId }) { return nil }
            if managedMirrorIds.contains(googleId) { return nil }

            return (id: googleId, title: googleEvent.summary ?? "untitled")
        }
    }

    static func findOrphanedICloudEvents(
        iCloudSyncEvents: [any CalendarEventProtocol],
        managedMirrorIds: Set<String>,
        syncState: SyncState
    ) -> [any CalendarEventProtocol] {
        iCloudSyncEvents.filter { event in
            guard let icloudEventId = event.eventIdentifier else { return false }

            if syncState.managedMirrors.contains(where: { $0.direction == .googleToICloud && $0.mirrorEventId == icloudEventId }) { return false }
            return !managedMirrorIds.contains(icloudEventId)
        }
    }
}
