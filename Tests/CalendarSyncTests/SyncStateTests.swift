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

    @Test("Save and load empty state")
    func saveAndLoadEmptyState() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        let state = SyncState()
        #expect(SyncStatePersistence.save(state, to: testFile) == true)
        #expect(SyncStatePersistence.load(from: testFile) == state)
    }

    @Test("Save and load managed mirrors")
    func saveAndLoadManagedMirrors() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        var state = SyncState()
        state.managedMirrors = [
            ManagedMirrorRecord(
                direction: .icloudToGoogle,
                sourceKey: "icloud-source-1",
                mirrorEventId: "google-mirror-1",
                fingerprint: "title|1|2|0"
            ),
            ManagedMirrorRecord(
                direction: .googleToICloud,
                sourceKey: "google-calendar::google-source-2",
                mirrorEventId: "icloud-mirror-2",
                fingerprint: "other|3|4|1"
            )
        ]

        #expect(SyncStatePersistence.save(state, to: testFile) == true)

        let loaded = SyncStatePersistence.load(from: testFile)
        #expect(loaded == state)
        #expect(loaded.managedMirrors.count == 2)
    }

    @Test("Legacy state loads as empty managed-mirror registry")
    func legacyStateLoadsAsEmptyManagedMirrorRegistry() {
        let testFile = makeTestFile()
        defer { cleanup(testFile) }

        let oldFormatJSON = """
        {
            "icloudToGoogle": {"key1": "val1"},
            "googleToICloud": {"val1": "key1"},
            "icloudOriginated": ["key1"],
            "suppressedGoogleEvents": ["old"]
        }
        """
        try? oldFormatJSON.write(to: testFile, atomically: true, encoding: .utf8)

        let loaded = SyncStatePersistence.load(from: testFile)
        #expect(loaded.managedMirrors.isEmpty)
    }

    @Test("Load nonexistent file returns empty state")
    func loadNonexistentFileReturnsEmptyState() {
        let testFile = makeTestFile()
        let nonexistentFile = testFile.deletingLastPathComponent().appendingPathComponent("nonexistent.json")
        defer { cleanup(testFile) }

        let loaded = SyncStatePersistence.load(from: nonexistentFile)
        #expect(loaded.managedMirrors.isEmpty)
    }
}
