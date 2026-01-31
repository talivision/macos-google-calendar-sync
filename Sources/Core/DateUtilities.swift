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
    public static func parseDate(_ string: String) -> Date? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: "UTC")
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
    public static func formatDateOnly(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }
}
