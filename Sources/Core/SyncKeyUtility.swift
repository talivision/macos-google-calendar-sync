import Foundation
import EventKit

/// Utility for generating sync keys for events
public enum SyncKeyUtility {
    /// Creates a unique sync key for an iCloud event.
    /// For recurring events, eventIdentifier is the same for all occurrences,
    /// so we combine it with the start date to make each occurrence unique.
    ///
    /// Format: "eventId_timestamp" where timestamp is Unix epoch seconds
    public static func syncKey(eventId: String?, startDate: Date?) -> String? {
        guard let eventId = eventId, let startDate = startDate else { return nil }
        let timestamp = Int(startDate.timeIntervalSince1970)
        return "\(eventId)_\(timestamp)"
    }

    /// Creates a sync key from an EKEvent
    public static func syncKey(for event: EKEvent) -> String? {
        return syncKey(eventId: event.eventIdentifier, startDate: event.startDate)
    }
}
