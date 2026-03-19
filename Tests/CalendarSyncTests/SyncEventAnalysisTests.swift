import Testing
import Foundation
@testable import CalendarSync
@testable import CalendarSyncCore

@Suite("Sync Event Analysis Tests")
struct SyncEventAnalysisTests {
    private func makeGoogleEvent(
        id: String,
        summary: String,
        startDateTime: String? = nil,
        startDate: String? = nil,
        status: String = "confirmed"
    ) -> GoogleCalendarAPI.Event {
        GoogleCalendarAPI.Event(
            id: id,
            summary: summary,
            start: GoogleCalendarAPI.EventDateTime(dateTime: startDateTime, date: startDate),
            end: GoogleCalendarAPI.EventDateTime(dateTime: startDateTime, date: startDate),
            status: status
        )
    }

    private func makeICloudEvent(
        id: String,
        title: String,
        startDate: Date,
        calendarId: String = "icloud-sync"
    ) -> MockCalendarEvent {
        let calendar = MockCalendar(calendarIdentifier: calendarId, title: "Google Sync")
        return MockCalendarEvent(
            eventIdentifier: id,
            calendar: calendar,
            title: title,
            startDate: startDate,
            endDate: startDate.addingTimeInterval(3600)
        )
    }

    @Test("Google event matches iCloud event within tolerance")
    func googleEventMatchesICloudEventWithinTolerance() {
        let base = Date(timeIntervalSince1970: 1_773_948_000)
        let googleEvent = makeGoogleEvent(
            id: "g-1",
            summary: "Team Meeting",
            startDateTime: ISO8601DateFormatter().string(from: base)
        )
        let icloudEvent = makeICloudEvent(
            id: "i-1",
            title: "Team Meeting",
            startDate: base.addingTimeInterval(30)
        )

        #expect(SyncEventAnalysis.matches(googleEvent: googleEvent, icloudEvent: icloudEvent))
    }

    @Test("Google unmanaged detection ignores tracked mirrors and cancelled events")
    func googleUnmanagedDetectionFiltersTrackedEvents() {
        let googleEvents = [
            makeGoogleEvent(id: "tracked", summary: "Tracked", startDateTime: "2026-03-14T09:00:00Z"),
            makeGoogleEvent(id: "cancelled", summary: "Cancelled", startDateTime: "2026-03-14T11:00:00Z", status: "cancelled"),
            makeGoogleEvent(id: "unmanaged", summary: "Unmanaged", startDateTime: "2026-03-14T12:00:00Z")
        ]

        var syncState = SyncState()
        syncState.managedMirrors = [
            ManagedMirrorRecord(
                direction: .icloudToGoogle,
                sourceKey: "icloud-source-1",
                mirrorEventId: "tracked",
                fingerprint: "Tracked|1|2|0"
            )
        ]

        let unmanaged = SyncEventAnalysis.findOrphanedGoogleEvents(
            googleSyncEvents: googleEvents,
            managedMirrorIds: ["tracked"],
            syncState: syncState
        )

        #expect(unmanaged.count == 1)
        #expect(unmanaged.first?.id == "unmanaged")
    }

    @Test("iCloud unmanaged detection ignores tracked mirrors")
    func iCloudUnmanagedDetectionFiltersTrackedEvents() {
        let trackedEvent = makeICloudEvent(
            id: "tracked-icloud",
            title: "Tracked",
            startDate: Date(timeIntervalSince1970: 1_710_420_000)
        )
        let unmanagedEvent = makeICloudEvent(
            id: "unmanaged-icloud",
            title: "Unmanaged",
            startDate: Date(timeIntervalSince1970: 1_710_440_000)
        )

        var syncState = SyncState()
        syncState.managedMirrors = [
            ManagedMirrorRecord(
                direction: .googleToICloud,
                sourceKey: "google-home::tracked",
                mirrorEventId: "tracked-icloud",
                fingerprint: "Tracked|1|2|0"
            )
        ]

        let unmanaged = SyncEventAnalysis.findOrphanedICloudEvents(
            iCloudSyncEvents: [trackedEvent, unmanagedEvent],
            managedMirrorIds: ["tracked-icloud"],
            syncState: syncState
        )

        #expect(unmanaged.compactMap(\.eventIdentifier) == ["unmanaged-icloud"])
    }
}
