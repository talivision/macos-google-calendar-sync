import Testing
import Foundation
@testable import CalendarSyncCore

@Suite("Date Parsing Tests")
struct DateParsingTests {

    // MARK: - ISO8601 Parsing Tests

    @Test("Parse ISO8601 with fractional seconds")
    func parseISO8601WithFractionalSeconds() {
        let dateString = "2024-01-15T10:30:00.123Z"
        let result = DateUtilities.parseISO8601(dateString)

        #expect(result != nil)
        guard let result else { return }

        let calendar = Calendar(identifier: .gregorian)
        let components = calendar.dateComponents(in: TimeZone(identifier: "UTC")!, from: result)

        #expect(components.year == 2024)
        #expect(components.month == 1)
        #expect(components.day == 15)
        #expect(components.hour == 10)
        #expect(components.minute == 30)
    }

    @Test("Parse ISO8601 without fractional seconds")
    func parseISO8601WithoutFractionalSeconds() {
        let dateString = "2024-06-20T15:45:30Z"
        let result = DateUtilities.parseISO8601(dateString)

        #expect(result != nil)
        guard let result else { return }

        let calendar = Calendar(identifier: .gregorian)
        let components = calendar.dateComponents(in: TimeZone(identifier: "UTC")!, from: result)

        #expect(components.year == 2024)
        #expect(components.month == 6)
        #expect(components.day == 20)
        #expect(components.hour == 15)
        #expect(components.minute == 45)
        #expect(components.second == 30)
    }

    @Test("Parse ISO8601 with timezone offset")
    func parseISO8601WithTimezoneOffset() {
        let dateString = "2024-03-10T08:00:00-08:00"
        let result = DateUtilities.parseISO8601(dateString)

        #expect(result != nil)
        guard let result else { return }

        let calendar = Calendar(identifier: .gregorian)
        let components = calendar.dateComponents(in: TimeZone(identifier: "UTC")!, from: result)

        // 08:00 PST = 16:00 UTC
        #expect(components.year == 2024)
        #expect(components.month == 3)
        #expect(components.day == 10)
        #expect(components.hour == 16)
    }

    @Test("Parse ISO8601 invalid dates return nil")
    func parseISO8601InvalidDates() {
        let invalidStrings = ["not a date", "2024-13-45", "2024/01/15", "", "2024-01-15"]
        for str in invalidStrings {
            #expect(DateUtilities.parseISO8601(str) == nil, "Expected nil for '\(str)'")
        }
    }

    // MARK: - Date-only Parsing Tests

    @Test("Parse date-only string")
    func parseDateOnlyString() {
        let dateString = "2024-01-15"
        let result = DateUtilities.parseDate(dateString)

        #expect(result != nil)
        guard let result else { return }

        let calendar = Calendar(identifier: .gregorian)
        let components = calendar.dateComponents(in: TimeZone(identifier: "UTC")!, from: result)

        #expect(components.year == 2024)
        #expect(components.month == 1)
        #expect(components.day == 15)
    }

    @Test("Parse date-only invalid formats return nil")
    func parseDateOnlyInvalidFormats() {
        let invalidStrings = ["01-15-2024", "not a date", ""]
        for str in invalidStrings {
            #expect(DateUtilities.parseDate(str) == nil, "Expected nil for '\(str)'")
        }
    }

    // MARK: - Formatting Tests

    @Test("Format date as ISO8601")
    func formatDateAsISO8601() {
        var components = DateComponents()
        components.year = 2024
        components.month = 7
        components.day = 4
        components.hour = 12
        components.minute = 30
        components.second = 45
        components.timeZone = TimeZone(identifier: "UTC")

        let calendar = Calendar(identifier: .gregorian)
        let date = calendar.date(from: components)!

        let result = DateUtilities.formatISO8601(date)
        #expect(result == "2024-07-04T12:30:45Z")
    }

    @Test("Format date as date-only")
    func formatDateAsDateOnly() {
        var components = DateComponents()
        components.year = 2024
        components.month = 12
        components.day = 25
        components.timeZone = TimeZone(identifier: "UTC")

        let calendar = Calendar(identifier: .gregorian)
        let date = calendar.date(from: components)!

        let result = DateUtilities.formatDateOnly(date)
        #expect(result == "2024-12-25")
    }

    // MARK: - Roundtrip Tests

    @Test("ISO8601 roundtrip")
    func iso8601Roundtrip() {
        let originalString = "2024-09-15T09:30:00Z"
        let date = DateUtilities.parseISO8601(originalString)

        #expect(date != nil)
        guard let date else { return }

        let formatted = DateUtilities.formatISO8601(date)
        #expect(formatted == originalString)
    }

    @Test("Date-only roundtrip")
    func dateOnlyRoundtrip() {
        let originalString = "2024-11-28"
        let date = DateUtilities.parseDate(originalString)

        #expect(date != nil)
        guard let date else { return }

        let formatted = DateUtilities.formatDateOnly(date)
        #expect(formatted == originalString)
    }
}
