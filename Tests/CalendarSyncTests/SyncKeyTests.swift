import Testing
import Foundation
@testable import CalendarSyncCore

@Suite("Sync Key Tests")
struct SyncKeyTests {

    // MARK: - Format Tests

    @Test("Sync key has correct format")
    func syncKeyHasCorrectFormat() {
        let eventId = "ABC123"
        let startDate = Date(timeIntervalSince1970: 1704067200)

        let result = SyncKeyUtility.syncKey(eventId: eventId, startDate: startDate)

        #expect(result == "ABC123_1704067200")
    }

    @Test("Sync key contains single underscore separator")
    func syncKeyContainsSingleUnderscoreSeparator() {
        let eventId = "event-id-with-dashes"
        let startDate = Date(timeIntervalSince1970: 1000000)

        let result = SyncKeyUtility.syncKey(eventId: eventId, startDate: startDate)

        #expect(result != nil)
        guard let result else { return }

        let underscoreCount = result.filter { $0 == "_" }.count
        #expect(underscoreCount == 1)
    }

    // MARK: - Uniqueness Tests

    @Test("Sync keys are unique for recurring event occurrences")
    func syncKeysUniqueForRecurringEvents() {
        let eventId = "recurring-event-123"

        let occurrence1 = Date(timeIntervalSince1970: 1704067200)
        let occurrence2 = Date(timeIntervalSince1970: 1704153600)
        let occurrence3 = Date(timeIntervalSince1970: 1704240000)

        let key1 = SyncKeyUtility.syncKey(eventId: eventId, startDate: occurrence1)
        let key2 = SyncKeyUtility.syncKey(eventId: eventId, startDate: occurrence2)
        let key3 = SyncKeyUtility.syncKey(eventId: eventId, startDate: occurrence3)

        #expect(key1 != nil)
        #expect(key2 != nil)
        #expect(key3 != nil)
        #expect(key1 != key2)
        #expect(key2 != key3)
        #expect(key1 != key3)
    }

    @Test("Sync keys are unique for different events")
    func syncKeysUniqueForDifferentEvents() {
        let sameTime = Date(timeIntervalSince1970: 1704067200)

        let key1 = SyncKeyUtility.syncKey(eventId: "event-A", startDate: sameTime)
        let key2 = SyncKeyUtility.syncKey(eventId: "event-B", startDate: sameTime)

        #expect(key1 != nil)
        #expect(key2 != nil)
        #expect(key1 != key2)
    }

    @Test("Same event and time produces same sync key")
    func sameEventAndTimeProducesSameSyncKey() {
        let eventId = "same-event"
        let sameTime = Date(timeIntervalSince1970: 1704067200)

        let key1 = SyncKeyUtility.syncKey(eventId: eventId, startDate: sameTime)
        let key2 = SyncKeyUtility.syncKey(eventId: eventId, startDate: sameTime)

        #expect(key1 == key2)
    }

    // MARK: - Nil Handling Tests

    @Test("Sync key is nil when eventId is missing")
    func syncKeyNilWhenEventIdMissing() {
        let result = SyncKeyUtility.syncKey(eventId: nil, startDate: Date())
        #expect(result == nil)
    }

    @Test("Sync key is nil when startDate is missing")
    func syncKeyNilWhenStartDateMissing() {
        let result = SyncKeyUtility.syncKey(eventId: "some-event-id", startDate: nil)
        #expect(result == nil)
    }

    @Test("Sync key is nil when both parameters are missing")
    func syncKeyNilWhenBothMissing() {
        let result = SyncKeyUtility.syncKey(eventId: nil, startDate: nil)
        #expect(result == nil)
    }

    // MARK: - Edge Cases

    @Test("Sync key with empty eventId")
    func syncKeyWithEmptyEventId() {
        let result = SyncKeyUtility.syncKey(eventId: "", startDate: Date())

        #expect(result != nil)
        guard let result else { return }
        #expect(result.hasPrefix("_"))
    }

    @Test("Sync key with epoch date")
    func syncKeyWithEpochDate() {
        let epochDate = Date(timeIntervalSince1970: 0)
        let result = SyncKeyUtility.syncKey(eventId: "epoch-event", startDate: epochDate)

        #expect(result == "epoch-event_0")
    }

    @Test("Sync key with negative timestamp")
    func syncKeyWithNegativeTimestamp() {
        let oldDate = Date(timeIntervalSince1970: -86400)
        let result = SyncKeyUtility.syncKey(eventId: "old-event", startDate: oldDate)

        #expect(result == "old-event_-86400")
    }

    @Test("Sync key with far future date")
    func syncKeyWithFarFutureDate() {
        let futureDate = Date(timeIntervalSince1970: 4102444800)
        let result = SyncKeyUtility.syncKey(eventId: "future-event", startDate: futureDate)

        #expect(result == "future-event_4102444800")
    }

    @Test("Sync key with special characters in eventId")
    func syncKeyWithSpecialCharacters() {
        let eventId = "event/with:special@characters#123"
        let startDate = Date(timeIntervalSince1970: 1704067200)

        let result = SyncKeyUtility.syncKey(eventId: eventId, startDate: startDate)

        #expect(result != nil)
        guard let result else { return }
        #expect(result.contains("event/with:special@characters#123"))
    }
}
