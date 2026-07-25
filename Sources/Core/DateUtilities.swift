import Foundation

/// Utility functions for parsing and formatting dates in various formats
public enum DateUtilities {
    /// Parses an ISO8601 date-time string, supporting both with and without fractional seconds
    /// Example inputs: "2024-01-15T10:30:00Z", "2024-01-15T10:30:00.123Z"
    public static func parseISO8601(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }

        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }

    /// Parses a date-only string in yyyy-MM-dd format
    /// Example input: "2024-01-15"
    ///
    /// Date-only strings represent all-day events, which have no timezone of
    /// their own, so the result must be midnight in the LOCAL timezone: that
    /// is how EventKit represents an all-day event's startDate, and every
    /// day-level comparison in the app (fingerprints, matching) converts
    /// Dates back to day strings using the local calendar. Parsing in UTC
    /// instead shifts the instant by the UTC offset — which still lands on
    /// the same local day east of UTC, but lands on the PREVIOUS local day
    /// anywhere west of UTC, making every all-day event permanently compare
    /// as "different" from its own mirror.
    public static func parseDate(_ string: String) -> Date? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone.current
        // Edge case: in timezones that spring forward at midnight (e.g. parts
        // of Chile/Brazil), local midnight can be a nonexistent wall-clock
        // time on DST-transition days; DateFormatter resolves it to the first
        // valid instant of the day, which is still the correct local day.
        return formatter.date(from: string)
    }

    /// Formats a date as ISO8601 with timezone
    /// Example output: "2024-01-15T10:30:00Z"
    public static func formatISO8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    /// Formats a date as date-only yyyy-MM-dd
    /// Example output: "2024-01-15"
    ///
    /// Uses the local timezone so it round-trips with parseDate — see the
    /// comment there for why day-level values must be local.
    public static func formatDateOnly(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone.current
        return formatter.string(from: date)
    }
}
