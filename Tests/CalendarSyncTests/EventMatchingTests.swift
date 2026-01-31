import Testing
import Foundation
@testable import CalendarSyncCore

@Suite("Event Matching Tests")
struct EventMatchingTests {

    // MARK: - Exact Match Tests

    @Test("Events match with exact same title and time")
    func eventsMatchWithExactSameTitleAndTime() {
        let title = "Team Meeting"
        let startTime = Date(timeIntervalSince1970: 1704110400)

        let result = EventMatchingUtility.eventsMatch(
            title1: title, start1: startTime,
            title2: title, start2: startTime
        )
        #expect(result == true)
    }

    // MARK: - Time Tolerance Tests

    @Test("Events match within 60 second tolerance")
    func eventsMatchWithin60SecondTolerance() {
        let title = "Team Meeting"
        let startTime1 = Date(timeIntervalSince1970: 1704110400)
        let startTime2 = Date(timeIntervalSince1970: 1704110430) // 30 seconds later

        let result = EventMatchingUtility.eventsMatch(
            title1: title, start1: startTime1,
            title2: title, start2: startTime2
        )
        #expect(result == true)
    }

    @Test("Events match at 59 seconds apart")
    func eventsMatchAt59SecondsApart() {
        let title = "Team Meeting"
        let startTime1 = Date(timeIntervalSince1970: 1704110400)
        let startTime2 = Date(timeIntervalSince1970: 1704110459) // 59 seconds later

        let result = EventMatchingUtility.eventsMatch(
            title1: title, start1: startTime1,
            title2: title, start2: startTime2
        )
        #expect(result == true)
    }

    @Test("Events don't match outside tolerance")
    func eventsDontMatchOutsideTolerance() {
        let title = "Team Meeting"
        let startTime1 = Date(timeIntervalSince1970: 1704110400)
        let startTime2 = Date(timeIntervalSince1970: 1704110461) // 61 seconds later

        let result = EventMatchingUtility.eventsMatch(
            title1: title, start1: startTime1,
            title2: title, start2: startTime2
        )
        #expect(result == false)
    }

    @Test("Tolerance works backwards in time")
    func toleranceWorksBackwardsInTime() {
        let title = "Team Meeting"
        let startTime1 = Date(timeIntervalSince1970: 1704110430)
        let startTime2 = Date(timeIntervalSince1970: 1704110400) // 30 seconds earlier

        let result = EventMatchingUtility.eventsMatch(
            title1: title, start1: startTime1,
            title2: title, start2: startTime2
        )
        #expect(result == true)
    }

    // MARK: - Different Title Tests

    @Test("Events don't match with different titles")
    func eventsDontMatchWithDifferentTitles() {
        let startTime = Date(timeIntervalSince1970: 1704110400)

        let result = EventMatchingUtility.eventsMatch(
            title1: "Team Meeting", start1: startTime,
            title2: "Different Meeting", start2: startTime
        )
        #expect(result == false)
    }

    @Test("Title matching is case sensitive")
    func titleMatchingIsCaseSensitive() {
        let startTime = Date(timeIntervalSince1970: 1704110400)

        let result = EventMatchingUtility.eventsMatch(
            title1: "Team Meeting", start1: startTime,
            title2: "team meeting", start2: startTime
        )
        #expect(result == false)
    }

    // MARK: - Nil Handling Tests

    @Test("Nil title1 doesn't match")
    func nilTitle1DoesntMatch() {
        let result = EventMatchingUtility.eventsMatch(
            title1: nil, start1: Date(),
            title2: "Meeting", start2: Date()
        )
        #expect(result == false)
    }

    @Test("Nil title2 doesn't match")
    func nilTitle2DoesntMatch() {
        let result = EventMatchingUtility.eventsMatch(
            title1: "Meeting", start1: Date(),
            title2: nil, start2: Date()
        )
        #expect(result == false)
    }

    @Test("Nil start1 doesn't match")
    func nilStart1DoesntMatch() {
        let result = EventMatchingUtility.eventsMatch(
            title1: "Meeting", start1: nil,
            title2: "Meeting", start2: Date()
        )
        #expect(result == false)
    }

    @Test("Nil start2 doesn't match")
    func nilStart2DoesntMatch() {
        let result = EventMatchingUtility.eventsMatch(
            title1: "Meeting", start1: Date(),
            title2: "Meeting", start2: nil
        )
        #expect(result == false)
    }

    @Test("All nil parameters don't match")
    func allNilParametersDontMatch() {
        let result = EventMatchingUtility.eventsMatch(
            title1: nil, start1: nil,
            title2: nil, start2: nil
        )
        #expect(result == false)
    }

    // MARK: - Edge Cases

    @Test("Empty titles match")
    func emptyTitlesMatch() {
        let startTime = Date(timeIntervalSince1970: 1704110400)

        let result = EventMatchingUtility.eventsMatch(
            title1: "", start1: startTime,
            title2: "", start2: startTime
        )
        #expect(result == true)
    }

    @Test("Long identical titles match")
    func longIdenticalTitlesMatch() {
        let longTitle = String(repeating: "A", count: 1000)
        let startTime = Date(timeIntervalSince1970: 1704110400)

        let result = EventMatchingUtility.eventsMatch(
            title1: longTitle, start1: startTime,
            title2: longTitle, start2: startTime
        )
        #expect(result == true)
    }

    @Test("Special characters in title match")
    func specialCharactersInTitleMatch() {
        let title = "Meeting: Project Review @Office #Important"
        let startTime = Date(timeIntervalSince1970: 1704110400)

        let result = EventMatchingUtility.eventsMatch(
            title1: title, start1: startTime,
            title2: title, start2: startTime
        )
        #expect(result == true)
    }
}
