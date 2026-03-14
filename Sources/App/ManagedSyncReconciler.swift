import Foundation
import CalendarSyncCore

struct ManagedSyncReconciliationResult: Equatable {
    var mirrorEventIdsToDelete: [String]
}

enum ManagedSyncReconciler {
    static func reconcile(
        records: [ManagedSyncRecord],
        direction: ManagedSyncDirection,
        activeSourceCalendarIds: Set<String>
    ) -> ManagedSyncReconciliationResult {
        let mirrorEventIdsToDelete = records
            .filter { $0.direction == direction }
            .filter { !activeSourceCalendarIds.contains($0.sourceCalendarId) }
            .map(\.mirrorEventId)
            .sorted()

        return ManagedSyncReconciliationResult(mirrorEventIdsToDelete: mirrorEventIdsToDelete)
    }
}
