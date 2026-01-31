import Foundation

/// Utility for matching events between iCloud and Google calendars
public enum EventMatchingUtility {
    /// Time tolerance for matching events (in seconds)
    /// Events within this time window are considered the same
    public static let timeTolerance: TimeInterval = 60

    /// Checks if an event with the given title and start time matches another event
    /// - Parameters:
    ///   - title1: First event title
    ///   - start1: First event start time
    ///   - title2: Second event title
    ///   - start2: Second event start time
    /// - Returns: true if events are considered a match
    public static func eventsMatch(title1: String?, start1: Date?, title2: String?, start2: Date?) -> Bool {
        guard let t1 = title1, let t2 = title2,
              let s1 = start1, let s2 = start2 else {
            return false
        }

        return t1 == t2 && abs(s1.timeIntervalSince(s2)) < timeTolerance
    }
}
