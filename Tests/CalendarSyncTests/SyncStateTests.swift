import Testing
import Foundation
@testable import CalendarSyncCore

@Suite("Sync State Tests")
struct SyncStateTests {

    private func makeTestFile() -> URL {
        let testDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CalendarSyncTests")
            .appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
        return testDir.appendingPathComponent("test_sync_state.json")
    }

    private func cleanup(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    // MARK: - Save/Load Roundtrip Tests

    @Test("Save and load empty state")
    func saveAndLoadEmptyState() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        let state = SyncState()
        let saveResult = SyncStatePersistence.save(state, to: testFile)
        #expect(saveResult == true)

        let loaded = SyncStatePersistence.load(from: testFile)
        #expect(loaded == state)
    }

    @Test("Save and load state with mappings")
    func saveAndLoadStateWithMappings() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        var state = SyncState()
        state.icloudToGoogle["icloud_key_1"] = "google_id_1"
        state.icloudToGoogle["icloud_key_2"] = "google_id_2"
        state.googleToICloud["google_id_1"] = "icloud_key_1"
        state.googleToICloud["google_id_2"] = "icloud_key_2"
        state.icloudOriginated.insert("icloud_key_1")
        state.suppressedGoogleEvents.insert("suppressed_google_event")

        let saveResult = SyncStatePersistence.save(state, to: testFile)
        #expect(saveResult == true)

        let loaded = SyncStatePersistence.load(from: testFile)
        #expect(loaded.icloudToGoogle.count == 2)
        #expect(loaded.googleToICloud.count == 2)
        #expect(loaded.icloudOriginated.count == 1)
        #expect(loaded.suppressedGoogleEvents.count == 1)
        #expect(loaded == state)
    }

    @Test("Save and load large state")
    func saveAndLoadLargeState() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        var state = SyncState()
        for i in 0..<100 {
            let icloudKey = "icloud_\(i)"
            let googleId = "google_\(i)"
            state.icloudToGoogle[icloudKey] = googleId
            state.googleToICloud[googleId] = icloudKey
            if i % 2 == 0 {
                state.icloudOriginated.insert(icloudKey)
            }
        }

        let saveResult = SyncStatePersistence.save(state, to: testFile)
        #expect(saveResult == true)

        let loaded = SyncStatePersistence.load(from: testFile)
        #expect(loaded.icloudToGoogle.count == 100)
        #expect(loaded.googleToICloud.count == 100)
        #expect(loaded.icloudOriginated.count == 50)
    }

    // MARK: - Load Nonexistent File Tests

    @Test("Load nonexistent file returns empty state")
    func loadNonexistentFileReturnsEmptyState() {
        let testFile = makeTestFile()
        let nonexistentFile = testFile.deletingLastPathComponent().appendingPathComponent("nonexistent.json")
        defer { cleanup(testFile) }

        let loaded = SyncStatePersistence.load(from: nonexistentFile)
        #expect(loaded.icloudToGoogle.isEmpty)
        #expect(loaded.googleToICloud.isEmpty)
        #expect(loaded.icloudOriginated.isEmpty)
        #expect(loaded.suppressedGoogleEvents.isEmpty)
    }

    // MARK: - Load Invalid File Tests

    @Test("Load invalid JSON returns empty state")
    func loadInvalidJSONReturnsEmptyState() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        try? "{ invalid json }".write(to: testFile, atomically: true, encoding: .utf8)
        let loaded = SyncStatePersistence.load(from: testFile)
        #expect(loaded.icloudToGoogle.isEmpty)
    }

    @Test("Load empty file returns empty state")
    func loadEmptyFileReturnsEmptyState() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        try? "".write(to: testFile, atomically: true, encoding: .utf8)
        let loaded = SyncStatePersistence.load(from: testFile)
        #expect(loaded.icloudToGoogle.isEmpty)
    }

    // MARK: - Migration Tests

    @Test("Handles old format with missing fields")
    func handlesOldFormatWithMissingFields() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        let oldFormatJSON = """
        {
            "icloudToGoogle": {"key1": "val1"},
            "googleToICloud": {"val1": "key1"}
        }
        """
        try? oldFormatJSON.write(to: testFile, atomically: true, encoding: .utf8)

        let loaded = SyncStatePersistence.load(from: testFile)
        #expect(loaded.icloudToGoogle["key1"] == "val1")
        #expect(loaded.googleToICloud["val1"] == "key1")
        #expect(loaded.icloudOriginated.isEmpty)
        #expect(loaded.suppressedGoogleEvents.isEmpty)
    }

    // MARK: - Reset Tests

    @Test("Delete clears file")
    func deleteClearsFile() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        var state = SyncState()
        state.icloudToGoogle["key"] = "value"
        _ = SyncStatePersistence.save(state, to: testFile)

        #expect(FileManager.default.fileExists(atPath: testFile.path))

        SyncStatePersistence.delete(at: testFile)

        #expect(!FileManager.default.fileExists(atPath: testFile.path))

        let loaded = SyncStatePersistence.load(from: testFile)
        #expect(loaded.icloudToGoogle.isEmpty)
    }

    // MARK: - Directory Creation Tests

    @Test("Save creates directory if needed")
    func saveCreatesDirectoryIfNeeded() {
        let testFile = makeTestFile()
        let nestedFile = testFile.deletingLastPathComponent()
            .appendingPathComponent("nested")
            .appendingPathComponent("deeply")
            .appendingPathComponent("state.json")
        defer { cleanup(testFile) }

        let state = SyncState()
        let result = SyncStatePersistence.save(state, to: nestedFile)

        #expect(result == true)
        #expect(FileManager.default.fileExists(atPath: nestedFile.path))
    }

    // MARK: - Special Characters Tests

    @Test("Handles special characters in keys")
    func handlesSpecialCharactersInKeys() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        var state = SyncState()
        let specialKey = "event/with:special@chars#123_"
        let specialValue = "google-id-with-dashes_and_underscores"

        state.icloudToGoogle[specialKey] = specialValue
        state.icloudOriginated.insert(specialKey)

        let saveResult = SyncStatePersistence.save(state, to: testFile)
        #expect(saveResult == true)

        let loaded = SyncStatePersistence.load(from: testFile)
        #expect(loaded.icloudToGoogle[specialKey] == specialValue)
        #expect(loaded.icloudOriginated.contains(specialKey))
    }
}
