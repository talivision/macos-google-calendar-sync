import Testing
@testable import CalendarSync
@testable import CalendarSyncCore

@Suite("Managed Sync Reconciler Tests")
struct ManagedSyncReconcilerTests {

    @Test("Google deselection deletes mirrored iCloud sync events")
    func googleDeselectionDeletesMirroredICloudSyncEvents() {
        let records = [
            ManagedSyncRecord(
                direction: .googleToICloud,
                sourceCalendarId: "google-home",
                sourceEventId: "g-1",
                mirrorEventId: "icloud-sync-1"
            ),
            ManagedSyncRecord(
                direction: .googleToICloud,
                sourceCalendarId: "google-trips",
                sourceEventId: "g-2",
                mirrorEventId: "icloud-sync-2"
            ),
            ManagedSyncRecord(
                direction: .googleToICloud,
                sourceCalendarId: "google-work",
                sourceEventId: "g-3",
                mirrorEventId: "icloud-sync-3"
            )
        ]

        let result = ManagedSyncReconciler.reconcile(
            records: records,
            direction: .googleToICloud,
            activeSourceCalendarIds: ["google-home", "google-work"]
        )

        #expect(result.mirrorEventIdsToDelete == ["icloud-sync-2"])
    }

    @Test("iCloud deselection deletes mirrored Google sync events")
    func icloudDeselectionDeletesMirroredGoogleSyncEvents() {
        let records = [
            ManagedSyncRecord(
                direction: .icloudToGoogle,
                sourceCalendarId: "icloud-home",
                sourceEventId: "i-1",
                mirrorEventId: "google-sync-1"
            ),
            ManagedSyncRecord(
                direction: .icloudToGoogle,
                sourceCalendarId: "icloud-work",
                sourceEventId: "i-2",
                mirrorEventId: "google-sync-2"
            ),
            ManagedSyncRecord(
                direction: .googleToICloud,
                sourceCalendarId: "google-side",
                sourceEventId: "g-1",
                mirrorEventId: "icloud-sync-side"
            )
        ]

        let result = ManagedSyncReconciler.reconcile(
            records: records,
            direction: .icloudToGoogle,
            activeSourceCalendarIds: ["icloud-home"]
        )

        #expect(result.mirrorEventIdsToDelete == ["google-sync-2"])
    }

    @Test("Managed sync records from selected calendars are retained")
    func selectedCalendarsAreRetained() {
        let records = [
            ManagedSyncRecord(
                direction: .googleToICloud,
                sourceCalendarId: "google-primary",
                sourceEventId: "g-1",
                mirrorEventId: "icloud-sync-1"
            ),
            ManagedSyncRecord(
                direction: .googleToICloud,
                sourceCalendarId: "google-primary",
                sourceEventId: "g-2",
                mirrorEventId: "icloud-sync-2"
            )
        ]

        let result = ManagedSyncReconciler.reconcile(
            records: records,
            direction: .googleToICloud,
            activeSourceCalendarIds: ["google-primary"]
        )

        #expect(result.mirrorEventIdsToDelete.isEmpty)
    }
}
