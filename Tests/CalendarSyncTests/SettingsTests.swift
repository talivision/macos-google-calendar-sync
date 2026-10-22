import Testing
import Foundation
@testable import CalendarSyncCore

@Suite("Settings Tests")
struct SettingsTests {

    private func makeTestFile() -> URL {
        let testDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CalendarSyncTests")
            .appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
        return testDir.appendingPathComponent("test_settings.json")
    }

    private func cleanup(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    // MARK: - Default Values Tests

    @Test("Default sync interval is 30 seconds")
    func defaultSyncIntervalIs30Seconds() {
        let settings = AppSettings()
        #expect(settings.syncInterval == 30)
    }

    @Test("Auto sync is enabled by default")
    func autoSyncIsEnabledByDefault() {
        let settings = AppSettings()
        #expect(settings.autoSyncEnabled == true)
    }

    @Test("Sync all iCloud calendars is false by default")
    func syncAllICloudCalendarsIsFalseByDefault() {
        let settings = AppSettings()
        #expect(settings.syncAllICloudCalendars == false)
    }

    @Test("Sync all Google calendars is true by default")
    func syncAllGoogleCalendarsIsTrueByDefault() {
        let settings = AppSettings()
        #expect(settings.syncAllGoogleCalendars == true)
    }

    @Test("Calendar lists are empty by default")
    func calendarListsAreEmptyByDefault() {
        let settings = AppSettings()
        #expect(settings.selectedICloudCalendarIds.isEmpty)
        #expect(settings.selectedGoogleCalendarIds.isEmpty)
        #expect(settings.allGoogleCalendarIds.isEmpty)
    }

    @Test("Sync calendar IDs are nil by default")
    func syncCalendarIDsAreNilByDefault() {
        let settings = AppSettings()
        #expect(settings.icloudSyncCalendarId == nil)
        #expect(settings.googleSyncCalendarId == nil)
    }

    // MARK: - Save/Load Roundtrip Tests

    @Test("Save and load default settings")
    func saveAndLoadDefaultSettings() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        let settings = AppSettings()
        let saveResult = SettingsPersistence.save(settings, to: testFile)
        #expect(saveResult == true)

        let loaded = SettingsPersistence.load(from: testFile)
        #expect(loaded.syncInterval == settings.syncInterval)
        #expect(loaded.autoSyncEnabled == settings.autoSyncEnabled)
        #expect(loaded.syncAllICloudCalendars == settings.syncAllICloudCalendars)
        #expect(loaded.syncAllGoogleCalendars == settings.syncAllGoogleCalendars)
    }

    @Test("Last successful sync time survives save and load")
    func lastSuccessfulSyncAtRoundtrips() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        var settings = AppSettings()
        #expect(settings.lastSuccessfulSyncAt == nil)
        settings.lastSuccessfulSyncAt = Date(timeIntervalSince1970: 1_786_000_000)
        SettingsPersistence.save(settings, to: testFile)

        let loaded = SettingsPersistence.load(from: testFile)
        #expect(loaded.lastSuccessfulSyncAt == settings.lastSuccessfulSyncAt)
    }

    @Test("Save and load custom settings")
    func saveAndLoadCustomSettings() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        var settings = AppSettings()
        settings.syncInterval = 120
        settings.autoSyncEnabled = false
        settings.syncAllICloudCalendars = true
        settings.syncAllGoogleCalendars = false
        settings.selectedICloudCalendarIds = ["cal1", "cal2"]
        settings.selectedGoogleCalendarIds = ["gcal1", "gcal2", "gcal3"]
        settings.allGoogleCalendarIds = ["gcal1", "gcal2", "gcal3", "gcal4"]
        settings.icloudSyncCalendarId = "sync-icloud-123"
        settings.googleSyncCalendarId = "sync-google-456"

        let saveResult = SettingsPersistence.save(settings, to: testFile)
        #expect(saveResult == true)

        let loaded = SettingsPersistence.load(from: testFile)
        #expect(loaded.syncInterval == 120)
        #expect(loaded.autoSyncEnabled == false)
        #expect(loaded.syncAllICloudCalendars == true)
        #expect(loaded.syncAllGoogleCalendars == false)
        #expect(loaded.selectedICloudCalendarIds == ["cal1", "cal2"])
        #expect(loaded.selectedGoogleCalendarIds == ["gcal1", "gcal2", "gcal3"])
        #expect(loaded.allGoogleCalendarIds.count == 4)
        #expect(loaded.icloudSyncCalendarId == "sync-icloud-123")
        #expect(loaded.googleSyncCalendarId == "sync-google-456")
    }

    // MARK: - Load Nonexistent File Tests

    @Test("Load nonexistent file returns defaults")
    func loadNonexistentFileReturnsDefaults() {
        let testFile = makeTestFile()
        let nonexistentFile = testFile.deletingLastPathComponent().appendingPathComponent("nonexistent.json")
        defer { cleanup(testFile) }

        let loaded = SettingsPersistence.load(from: nonexistentFile)
        #expect(loaded.syncInterval == 30)
        #expect(loaded.autoSyncEnabled == true)
    }

    // MARK: - Invalid File Tests

    @Test("Load invalid JSON returns defaults")
    func loadInvalidJSONReturnsDefaults() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        try? "{ invalid json".write(to: testFile, atomically: true, encoding: .utf8)
        let loaded = SettingsPersistence.load(from: testFile)
        #expect(loaded.syncInterval == 30)
    }

    // MARK: - Migration Tests

    @Test("Migration: old googleDestinationCalendarId")
    func migrationOldGoogleDestinationCalendarId() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        let oldFormatJSON = """
        {
            "syncInterval": 60,
            "autoSyncEnabled": true,
            "syncAllICloudCalendars": false,
            "syncAllGoogleCalendars": true,
            "selectedICloudCalendarIds": [],
            "selectedGoogleCalendarIds": [],
            "allGoogleCalendarIds": [],
            "googleDestinationCalendarId": "old-destination-id"
        }
        """
        try? oldFormatJSON.write(to: testFile, atomically: true, encoding: .utf8)

        let loaded = SettingsPersistence.load(from: testFile)
        #expect(loaded.icloudSyncCalendarId == "old-destination-id")
    }

    @Test("Migration: new field takes precedence")
    func migrationNewFieldTakesPrecedence() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        let mixedFormatJSON = """
        {
            "syncInterval": 60,
            "autoSyncEnabled": true,
            "syncAllICloudCalendars": false,
            "syncAllGoogleCalendars": true,
            "selectedICloudCalendarIds": [],
            "selectedGoogleCalendarIds": [],
            "allGoogleCalendarIds": [],
            "icloudSyncCalendarId": "new-sync-id",
            "googleDestinationCalendarId": "old-destination-id"
        }
        """
        try? mixedFormatJSON.write(to: testFile, atomically: true, encoding: .utf8)

        let loaded = SettingsPersistence.load(from: testFile)
        #expect(loaded.icloudSyncCalendarId == "new-sync-id")
    }

    @Test("Migration: handles partial data")
    func migrationHandlesPartialData() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        let partialJSON = """
        {
            "syncInterval": 120
        }
        """
        try? partialJSON.write(to: testFile, atomically: true, encoding: .utf8)

        let loaded = SettingsPersistence.load(from: testFile)
        #expect(loaded.syncInterval == 120)
        #expect(loaded.autoSyncEnabled == true)
        #expect(loaded.selectedICloudCalendarIds.isEmpty)
    }

    // MARK: - Edge Cases Tests

    @Test("Very large sync interval")
    func veryLargeSyncInterval() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        var settings = AppSettings()
        settings.syncInterval = 86400

        _ = SettingsPersistence.save(settings, to: testFile)
        let loaded = SettingsPersistence.load(from: testFile)
        #expect(loaded.syncInterval == 86400)
    }

    @Test("Many calendars")
    func manyCalendars() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        var settings = AppSettings()
        settings.selectedICloudCalendarIds = (0..<100).map { "icloud-cal-\($0)" }
        settings.selectedGoogleCalendarIds = (0..<100).map { "google-cal-\($0)" }
        settings.allGoogleCalendarIds = (0..<200).map { "all-google-\($0)" }

        _ = SettingsPersistence.save(settings, to: testFile)
        let loaded = SettingsPersistence.load(from: testFile)

        #expect(loaded.selectedICloudCalendarIds.count == 100)
        #expect(loaded.selectedGoogleCalendarIds.count == 100)
        #expect(loaded.allGoogleCalendarIds.count == 200)
    }

    @Test("Special characters in calendar IDs")
    func specialCharactersInCalendarIDs() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        var settings = AppSettings()
        settings.selectedICloudCalendarIds = ["cal/with:special@chars#123"]
        settings.icloudSyncCalendarId = "sync-id-test"

        _ = SettingsPersistence.save(settings, to: testFile)
        let loaded = SettingsPersistence.load(from: testFile)

        #expect(loaded.selectedICloudCalendarIds == ["cal/with:special@chars#123"])
        #expect(loaded.icloudSyncCalendarId == "sync-id-test")
    }

    // MARK: - Directory Creation Tests

    @Test("Save creates directory if needed")
    func saveCreatesDirectoryIfNeeded() {
        let testFile = makeTestFile()
        let nestedFile = testFile.deletingLastPathComponent()
            .appendingPathComponent("deep")
            .appendingPathComponent("nested")
            .appendingPathComponent("settings.json")
        defer { cleanup(testFile) }

        let settings = AppSettings()
        let result = SettingsPersistence.save(settings, to: nestedFile)

        #expect(result == true)
        #expect(FileManager.default.fileExists(atPath: nestedFile.path))
    }
}
