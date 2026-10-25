import Testing
import Foundation
@testable import CalendarSync
@testable import CalendarSyncCore

@Suite("SyncManager Integration Tests")
struct SyncManagerTests {

    private func makeMockGoogleEvent(
        id: String? = nil,
        summary: String,
        start: Date = Date(),
        durationHours: Double = 1.0,
        status: String = "confirmed"
    ) -> GoogleCalendarAPI.Event {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        return GoogleCalendarAPI.Event(
            id: id,
            summary: summary,
            start: GoogleCalendarAPI.EventDateTime(dateTime: formatter.string(from: start)),
            end: GoogleCalendarAPI.EventDateTime(dateTime: formatter.string(from: start.addingTimeInterval(durationHours * 3600))),
            status: status
        )
    }

    private func makeMockCalendar(id: String, summary: String, primary: Bool = false) -> GoogleCalendarAPI.Calendar {
        GoogleCalendarAPI.Calendar(id: id, summary: summary, primary: primary)
    }

    private func makeTempFileURL(_ name: String) -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("calendar-sync-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(name)
    }

    @Test("Google sync calendar is excluded from selectable Google calendars")
    func googleSyncCalendarIsExcludedFromSelectableGoogleCalendars() async {
        let store = MockCalendarStore()
        let icloudSource = MockCalendarSource(sourceIdentifier: "icloud-source", title: "iCloud", sourceType: .calDAV)
        store.sources = [icloudSource]
        _ = store.addCalendar(id: "icloud-sync", title: "Google Sync", source: icloudSource)

        let mockAPI = MockGoogleCalendarAPI()
        mockAPI.mockCalendars = [
            makeMockCalendar(id: "g-primary", summary: "Primary", primary: true),
            makeMockCalendar(id: "g-sync", summary: "iCloud Sync")
        ]

        let syncStateFile = makeTempFileURL("sync_state.json")
        let settingsFile = syncStateFile.deletingLastPathComponent().appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: syncStateFile.deletingLastPathComponent()) }

        let manager = SyncManager(
            calendarStore: store,
            googleAuth: MockGoogleAuthManager(),
            googleAPI: mockAPI,
            syncStateFile: syncStateFile,
            settingsFile: settingsFile
        )

        let refreshed = await manager.refreshGoogleCalendars()

        #expect(refreshed)
        #expect(manager.selectableGoogleCalendars.map(\.id) == ["g-primary"])
        #expect(manager.getActiveGoogleCalendarIds() == ["g-primary"])
    }

    @Test("401 while refreshing calendars invalidates access token but does not mark reconnect")
    func status401WhileRefreshingCalendarsInvalidatesAccessTokenButDoesNotMarkReconnect() async {
        let store = MockCalendarStore()
        let mockAuth = MockGoogleAuthManager()
        let mockAPI = MockGoogleCalendarAPI()
        mockAPI.listCalendarsError = HTTPError(statusCode: 401, message: "Invalid Credentials")

        let syncStateFile = makeTempFileURL("sync_state.json")
        let settingsFile = syncStateFile.deletingLastPathComponent().appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: syncStateFile.deletingLastPathComponent()) }

        let manager = SyncManager(
            calendarStore: store,
            googleAuth: mockAuth,
            googleAPI: mockAPI,
            syncStateFile: syncStateFile,
            settingsFile: settingsFile
        )

        let refreshed = await manager.refreshGoogleCalendars()

        #expect(!refreshed)
        // A 401 only proves the access token is stale — the next attempt
        // should refresh it rather than demanding a full reconnect.
        #expect(!manager.googleAuthNeedsReconnect)
        #expect(manager.hasGoogleAuth)
        #expect(mockAuth.invalidateAccessTokenCalled)
        #expect(!mockAuth.resetAuthenticationCalled)
    }

    @Test("Revoked auth while refreshing calendars marks reconnect and keeps calendar config")
    func revokedAuthWhileRefreshingCalendarsMarksReconnectAndKeepsCalendarConfig() async {
        let store = MockCalendarStore()
        let mockAuth = MockGoogleAuthManager()
        let mockAPI = MockGoogleCalendarAPI()
        mockAPI.mockCalendars = [makeMockCalendar(id: "g-primary", summary: "Primary", primary: true)]

        let syncStateFile = makeTempFileURL("sync_state.json")
        let settingsFile = syncStateFile.deletingLastPathComponent().appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: syncStateFile.deletingLastPathComponent()) }

        let manager = SyncManager(
            calendarStore: store,
            googleAuth: mockAuth,
            googleAPI: mockAPI,
            syncStateFile: syncStateFile,
            settingsFile: settingsFile
        )

        // Populate the calendar config, then hit a revoked-auth error.
        #expect(await manager.refreshGoogleCalendars())
        mockAPI.listCalendarsError = GoogleCalendarAPI.APIError.notAuthenticated

        let refreshed = await manager.refreshGoogleCalendars()

        #expect(!refreshed)
        #expect(manager.googleAuthNeedsReconnect)
        #expect(!manager.hasGoogleAuth)
        // The calendar selection must survive the reconnect so the user
        // doesn't have to re-pick calendars after re-authenticating.
        #expect(manager.googleCalendarsConfigured)
        #expect(!manager.getActiveGoogleCalendarIds().isEmpty)
        #expect(!mockAuth.resetAuthenticationCalled)
    }

    @Test("Transient token refresh failure does not mark reconnect or clear tokens")
    func transientTokenRefreshFailureDoesNotMarkReconnectOrClearTokens() async {
        let store = MockCalendarStore()
        let mockAuth = MockGoogleAuthManager()
        let mockAPI = MockGoogleCalendarAPI()
        mockAPI.listCalendarsError = GoogleCalendarAPI.APIError.tokenRefreshFailed

        let syncStateFile = makeTempFileURL("sync_state.json")
        let settingsFile = syncStateFile.deletingLastPathComponent().appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: syncStateFile.deletingLastPathComponent()) }

        let manager = SyncManager(
            calendarStore: store,
            googleAuth: mockAuth,
            googleAPI: mockAPI,
            syncStateFile: syncStateFile,
            settingsFile: settingsFile
        )

        let refreshed = await manager.refreshGoogleCalendars()

        #expect(!refreshed)
        #expect(!manager.googleAuthNeedsReconnect)
        #expect(manager.hasGoogleAuth)
        #expect(!mockAuth.resetAuthenticationCalled)
    }

    @Test("Connecting while offline reports network unavailable and keeps tokens")
    func connectingWhileOfflineReportsNetworkUnavailableAndKeepsTokens() async {
        let store = MockCalendarStore()
        let mockAuth = MockGoogleAuthManager()
        mockAuth.mockAuthenticateResult = .transientFailure

        let syncStateFile = makeTempFileURL("sync_state.json")
        let settingsFile = syncStateFile.deletingLastPathComponent().appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: syncStateFile.deletingLastPathComponent()) }

        let manager = SyncManager(
            calendarStore: store,
            googleAuth: mockAuth,
            googleAPI: MockGoogleCalendarAPI(),
            syncStateFile: syncStateFile,
            settingsFile: settingsFile
        )

        let result = await manager.authenticateGoogle()

        #expect(result == .networkUnavailable)
        #expect(!manager.googleAuthNeedsReconnect)
        #expect(!mockAuth.resetAuthenticationCalled)
    }

    @Test("Network errors during sync do not mark reconnect or clear tokens")
    func networkErrorsDuringSyncDoNotMarkReconnectOrClearTokens() async {
        let store = MockCalendarStore()
        let mockAuth = MockGoogleAuthManager()
        let mockAPI = MockGoogleCalendarAPI()
        mockAPI.listCalendarsError = URLError(.notConnectedToInternet)

        let syncStateFile = makeTempFileURL("sync_state.json")
        let settingsFile = syncStateFile.deletingLastPathComponent().appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: syncStateFile.deletingLastPathComponent()) }

        let manager = SyncManager(
            calendarStore: store,
            googleAuth: mockAuth,
            googleAPI: mockAPI,
            syncStateFile: syncStateFile,
            settingsFile: settingsFile
        )

        let refreshed = await manager.refreshGoogleCalendars()

        #expect(!refreshed)
        #expect(!manager.googleAuthNeedsReconnect)
        #expect(manager.hasGoogleAuth)
        #expect(!mockAuth.resetAuthenticationCalled)
    }

    @Test("New iCloud events are mirrored to Google sync calendar and tracked")
    func newICloudEventsAreMirroredToGoogleSyncCalendarAndTracked() async throws {
        let store = MockCalendarStore()
        let icloudSource = MockCalendarSource(sourceIdentifier: "icloud-source", title: "iCloud", sourceType: .calDAV)
        store.sources = [icloudSource]

        let userCalendar = store.addCalendar(id: "icloud-user", title: "Personal", source: icloudSource)
        _ = store.addCalendar(id: "icloud-sync", title: "Google Sync", source: icloudSource)

        let base = Date()
        let sourceEvent = store.addEvent(
            id: "icloud-source-event",
            title: "New Mirror",
            startDate: base,
            endDate: base.addingTimeInterval(3600),
            calendar: userCalendar
        )
        let sourceEventKey = try #require(
            SyncKeyUtility.syncKey(eventId: sourceEvent.eventIdentifier, startDate: sourceEvent.startDate)
        )

        let mockAPI = MockGoogleCalendarAPI()
        mockAPI.mockCalendars = [
            makeMockCalendar(id: "g-user", summary: "Primary"),
            makeMockCalendar(id: "g-sync", summary: "iCloud Sync")
        ]
        mockAPI.mockCreatedEvent = makeMockGoogleEvent(
            id: "g-created",
            summary: "New Mirror",
            start: base,
            durationHours: 1
        )

        let syncStateFile = makeTempFileURL("sync_state.json")
        let settingsFile = syncStateFile.deletingLastPathComponent().appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: syncStateFile.deletingLastPathComponent()) }

        let manager = SyncManager(
            calendarStore: store,
            googleAuth: MockGoogleAuthManager(),
            googleAPI: mockAPI,
            syncStateFile: syncStateFile,
            settingsFile: settingsFile
        )

        _ = await manager.refreshGoogleCalendars()
        manager.selectICloudCalendarsById([userCalendar.calendarIdentifier])
        manager.selectGoogleCalendars(["g-user"])

        let result = await manager.performSync()

        switch result {
        case .failure(let error):
            Issue.record("Expected sync success, got error: \(error)")
        case .success(let syncResult):
            #expect(syncResult.icloudToGoogle == 1)
            #expect(syncResult.googleToICloud == 0)
        }

        let savedState = SyncStatePersistence.load(from: syncStateFile)
        #expect(savedState.managedMirrors == [
            ManagedMirrorRecord(
                direction: .icloudToGoogle,
                sourceKey: sourceEventKey,
                mirrorEventId: "g-created",
                fingerprint: "New Mirror|\(Int(base.timeIntervalSince1970))|\(Int(base.addingTimeInterval(3600).timeIntervalSince1970))|0"
            )
        ])
    }

    @Test("Sync calendar listings use a window padded beyond the source window")
    func syncCalendarListingsUseAPaddedWindow() async {
        let store = MockCalendarStore()
        let icloudSource = MockCalendarSource(sourceIdentifier: "icloud-source", title: "iCloud", sourceType: .calDAV)
        store.sources = [icloudSource]

        let userCalendar = store.addCalendar(id: "icloud-user", title: "Personal", source: icloudSource)
        _ = store.addCalendar(id: "icloud-sync", title: "Google Sync", source: icloudSource)

        let mockAPI = MockGoogleCalendarAPI()
        mockAPI.mockCalendars = [
            makeMockCalendar(id: "g-user", summary: "Primary"),
            makeMockCalendar(id: "g-sync", summary: "iCloud Sync")
        ]

        let syncStateFile = makeTempFileURL("sync_state.json")
        let settingsFile = syncStateFile.deletingLastPathComponent().appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: syncStateFile.deletingLastPathComponent()) }

        let manager = SyncManager(
            calendarStore: store,
            googleAuth: MockGoogleAuthManager(),
            googleAPI: mockAPI,
            syncStateFile: syncStateFile,
            settingsFile: settingsFile
        )

        _ = await manager.refreshGoogleCalendars()
        manager.selectICloudCalendarsById([userCalendar.calendarIdentifier])
        manager.selectGoogleCalendars(["g-user"])

        _ = await manager.performSync()

        let sourceWindows = mockAPI.listEventsWindows.filter { $0.calendarId == "g-user" }
        let mirrorWindows = mockAPI.listEventsWindows.filter { $0.calendarId == "g-sync" }
        #expect(!sourceWindows.isEmpty)
        #expect(!mirrorWindows.isEmpty)

        // The sync-calendar (mirror) listings must extend at least a full day
        // past the source window on each side. All-day events are bare dates
        // that EventKit resolves in the local timezone but Google resolves in
        // the sync calendar's timezone (up to ~26h apart), so near the moving
        // window edges a mirror can be filtered out of an unpadded listing
        // while its source event is still in the window. When that happened,
        // every sync concluded the mirror was gone and created a duplicate —
        // the recurring all-day "rent" events that kept surfacing as orphans.
        let day: TimeInterval = 24 * 3600
        for source in sourceWindows {
            for mirror in mirrorWindows {
                #expect(mirror.from <= source.from - day)
                #expect(mirror.to >= source.to + day)
            }
        }
    }

    @Test("Mirror records created before a mid-run failure are persisted")
    func mirrorRecordsCreatedBeforeMidRunFailureArePersisted() async throws {
        let store = MockCalendarStore()
        let icloudSource = MockCalendarSource(sourceIdentifier: "icloud-source", title: "iCloud", sourceType: .calDAV)
        store.sources = [icloudSource]

        let userCalendar = store.addCalendar(id: "icloud-user", title: "Personal", source: icloudSource)
        _ = store.addCalendar(id: "icloud-sync", title: "Google Sync", source: icloudSource)

        let base = Date()
        let sourceEvent = store.addEvent(
            id: "icloud-source-event",
            title: "New Mirror",
            startDate: base,
            endDate: base.addingTimeInterval(3600),
            calendar: userCalendar
        )
        let sourceEventKey = try #require(
            SyncKeyUtility.syncKey(eventId: sourceEvent.eventIdentifier, startDate: sourceEvent.startDate)
        )

        let mockAPI = MockGoogleCalendarAPI()
        mockAPI.mockCalendars = [
            makeMockCalendar(id: "g-user", summary: "Primary"),
            makeMockCalendar(id: "g-sync", summary: "iCloud Sync")
        ]
        mockAPI.mockCreatedEvent = makeMockGoogleEvent(
            id: "g-created",
            summary: "New Mirror",
            start: base,
            durationHours: 1
        )
        // Fail the third listEvents call: (1) source calendar, (2) sync
        // calendar, (3) the post-reconciliation re-list used for orphan
        // detection. By call 3 the mirror already exists server-side, which
        // is exactly the state a network drop or expired token used to leave
        // behind with no record of the mirror.
        mockAPI.listEventsErrorOnCall = 3

        let syncStateFile = makeTempFileURL("sync_state.json")
        let settingsFile = syncStateFile.deletingLastPathComponent().appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: syncStateFile.deletingLastPathComponent()) }

        let manager = SyncManager(
            calendarStore: store,
            googleAuth: MockGoogleAuthManager(),
            googleAPI: mockAPI,
            syncStateFile: syncStateFile,
            settingsFile: settingsFile
        )

        _ = await manager.refreshGoogleCalendars()
        manager.selectICloudCalendarsById([userCalendar.calendarIdentifier])
        manager.selectGoogleCalendars(["g-user"])

        let result = await manager.performSync()

        guard case .failure = result else {
            Issue.record("Expected the sync to fail on the injected listEvents error")
            return
        }
        #expect(mockAPI.createdEvents.count == 1)

        // The created mirror must be recorded even though the run failed.
        // Without this, the next sync can't match the server-side event to
        // any record, creates a duplicate, and the abandoned copy later
        // shows up in the orphan list.
        let savedState = SyncStatePersistence.load(from: syncStateFile)
        #expect(savedState.managedMirrors.contains(
            ManagedMirrorRecord(
                direction: .icloudToGoogle,
                sourceKey: sourceEventKey,
                mirrorEventId: "g-created",
                fingerprint: "New Mirror|\(Int(base.timeIntervalSince1970))|\(Int(base.addingTimeInterval(3600).timeIntervalSince1970))|0"
            )
        ))
    }

    @Test("Changed iCloud source event deletes and recreates Google mirror")
    func changedICloudSourceEventDeletesAndRecreatesGoogleMirror() async throws {
        let store = MockCalendarStore()
        let icloudSource = MockCalendarSource(sourceIdentifier: "icloud-source", title: "iCloud", sourceType: .calDAV)
        store.sources = [icloudSource]

        let userCalendar = store.addCalendar(id: "icloud-user", title: "Personal", source: icloudSource)
        _ = store.addCalendar(id: "icloud-sync", title: "Google Sync", source: icloudSource)

        let base = Date()
        let sourceEvent = store.addEvent(
            id: "icloud-source-event",
            title: "Original Title",
            startDate: base,
            endDate: base.addingTimeInterval(3600),
            calendar: userCalendar
        )
        let sourceEventKey = try #require(
            SyncKeyUtility.syncKey(eventId: sourceEvent.eventIdentifier, startDate: sourceEvent.startDate)
        )

        let mockAPI = MockGoogleCalendarAPI()
        mockAPI.mockCalendars = [
            makeMockCalendar(id: "g-user", summary: "Primary"),
            makeMockCalendar(id: "g-sync", summary: "iCloud Sync")
        ]
        mockAPI.addMockEvent(
            makeMockGoogleEvent(id: "g-existing", summary: "Original Title", start: base, durationHours: 1),
            toCalendar: "g-sync"
        )
        mockAPI.mockCreatedEvent = makeMockGoogleEvent(
            id: "g-recreated",
            summary: "Updated Title",
            start: base,
            durationHours: 1
        )

        let syncStateFile = makeTempFileURL("sync_state.json")
        let settingsFile = syncStateFile.deletingLastPathComponent().appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: syncStateFile.deletingLastPathComponent()) }

        var syncState = SyncState()
        syncState.managedMirrors = [
            ManagedMirrorRecord(
                direction: .icloudToGoogle,
                sourceKey: sourceEventKey,
                mirrorEventId: "g-existing",
                fingerprint: "Original Title|\(Int(base.timeIntervalSince1970))|\(Int(base.addingTimeInterval(3600).timeIntervalSince1970))|0"
            )
        ]
        _ = SyncStatePersistence.save(syncState, to: syncStateFile)

        let manager = SyncManager(
            calendarStore: store,
            googleAuth: MockGoogleAuthManager(),
            googleAPI: mockAPI,
            syncStateFile: syncStateFile,
            settingsFile: settingsFile
        )

        sourceEvent.title = "Updated Title"

        _ = await manager.refreshGoogleCalendars()
        manager.selectICloudCalendarsById([userCalendar.calendarIdentifier])
        manager.selectGoogleCalendars(["g-user"])

        let result = await manager.performSync()

        switch result {
        case .failure(let error):
            Issue.record("Expected sync success, got error: \(error)")
        case .success(let syncResult):
            #expect(syncResult.deletedFromGoogle == 1)
            #expect(syncResult.icloudToGoogle == 1)
        }

        #expect(mockAPI.deletedEventIds.map(\.eventId) == ["g-existing"])
        #expect(mockAPI.mockEvents["g-sync", default: []].compactMap(\.id).sorted() == ["g-recreated"])
    }

    @Test("Deselected Google source calendars delete tracked iCloud mirrors")
    func deselectedGoogleSourceCalendarsDeleteTrackedICloudMirrors() async throws {
        let store = MockCalendarStore()
        let icloudSource = MockCalendarSource(sourceIdentifier: "icloud-source", title: "iCloud", sourceType: .calDAV)
        store.sources = [icloudSource]

        let userCalendar = store.addCalendar(id: "icloud-user", title: "Personal", source: icloudSource)
        let syncCalendar = store.addCalendar(id: "icloud-sync", title: "Google Sync", source: icloudSource)

        let base = Date()
        _ = store.addEvent(
            id: "icloud-mirror-home",
            title: "Home Mirror",
            startDate: base,
            endDate: base.addingTimeInterval(3600),
            calendar: syncCalendar
        )

        let mockAPI = MockGoogleCalendarAPI()
        mockAPI.mockCalendars = [
            makeMockCalendar(id: "g-home", summary: "Home"),
            makeMockCalendar(id: "g-work", summary: "Work"),
            makeMockCalendar(id: "g-sync", summary: "iCloud Sync")
        ]
        mockAPI.addMockEvent(
            makeMockGoogleEvent(id: "g-work-event", summary: "Work Mirror", start: base.addingTimeInterval(7200), durationHours: 1),
            toCalendar: "g-work"
        )

        let syncStateFile = makeTempFileURL("sync_state.json")
        let settingsFile = syncStateFile.deletingLastPathComponent().appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: syncStateFile.deletingLastPathComponent()) }

        var syncState = SyncState()
        syncState.managedMirrors = [
            ManagedMirrorRecord(
                direction: .googleToICloud,
                sourceKey: "g-home::g-home-event",
                mirrorEventId: "icloud-mirror-home",
                fingerprint: "Home Mirror|\(Int(base.timeIntervalSince1970))|\(Int(base.addingTimeInterval(3600).timeIntervalSince1970))|0"
            )
        ]
        _ = SyncStatePersistence.save(syncState, to: syncStateFile)

        let manager = SyncManager(
            calendarStore: store,
            googleAuth: MockGoogleAuthManager(),
            googleAPI: mockAPI,
            syncStateFile: syncStateFile,
            settingsFile: settingsFile
        )

        _ = await manager.refreshGoogleCalendars()
        manager.selectICloudCalendarsById([userCalendar.calendarIdentifier])
        manager.selectGoogleCalendars(["g-work"])

        let result = await manager.performSync()

        switch result {
        case .failure(let error):
            Issue.record("Expected sync success, got error: \(error)")
        case .success(let syncResult):
            #expect(syncResult.deletedFromICloud == 1)
            #expect(syncResult.googleToICloud == 1)
        }

        #expect(store.removedEventIds == ["icloud-mirror-home"])
    }

    @Test("Untracked sync calendar events are surfaced as unmanaged")
    func untrackedSyncCalendarEventsAreSurfacedAsUnmanaged() async throws {
        let store = MockCalendarStore()
        let icloudSource = MockCalendarSource(sourceIdentifier: "icloud-source", title: "iCloud", sourceType: .calDAV)
        store.sources = [icloudSource]

        let userCalendar = store.addCalendar(id: "icloud-user", title: "Personal", source: icloudSource)
        let syncCalendar = store.addCalendar(id: "icloud-sync", title: "Google Sync", source: icloudSource)

        let base = Date()
        _ = store.addEvent(
            id: "icloud-unmanaged",
            title: "iCloud Unmanaged",
            startDate: base,
            endDate: base.addingTimeInterval(3600),
            calendar: syncCalendar
        )

        let mockAPI = MockGoogleCalendarAPI()
        mockAPI.mockCalendars = [
            makeMockCalendar(id: "g-user", summary: "Primary", primary: true),
            makeMockCalendar(id: "g-sync", summary: "iCloud Sync")
        ]
        mockAPI.addMockEvent(
            makeMockGoogleEvent(id: "g-unmanaged", summary: "Google Unmanaged", start: base.addingTimeInterval(7200), durationHours: 1),
            toCalendar: "g-sync"
        )

        let syncStateFile = makeTempFileURL("sync_state.json")
        let settingsFile = syncStateFile.deletingLastPathComponent().appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: syncStateFile.deletingLastPathComponent()) }

        let manager = SyncManager(
            calendarStore: store,
            googleAuth: MockGoogleAuthManager(),
            googleAPI: mockAPI,
            syncStateFile: syncStateFile,
            settingsFile: settingsFile
        )

        _ = await manager.refreshGoogleCalendars()
        manager.selectICloudCalendarsById([userCalendar.calendarIdentifier])
        manager.selectGoogleCalendars(["g-user"])

        let result = await manager.performSync()

        switch result {
        case .failure(let error):
            Issue.record("Expected sync success, got error: \(error)")
        case .success:
            break
        }

        #expect(manager.orphanedICloudEventIds == ["icloud-unmanaged"])
        #expect(manager.orphanedGoogleEvents.map(\.id) == ["g-unmanaged"])
    }

    @Test("Matching unmanaged Google sync event is adopted instead of duplicated")
    func matchingUnmanagedGoogleSyncEventIsAdoptedInsteadOfDuplicated() async throws {
        let store = MockCalendarStore()
        let icloudSource = MockCalendarSource(sourceIdentifier: "icloud-source", title: "iCloud", sourceType: .calDAV)
        store.sources = [icloudSource]

        let userCalendar = store.addCalendar(id: "icloud-user", title: "Personal", source: icloudSource)
        _ = store.addCalendar(id: "icloud-sync", title: "Google Sync", source: icloudSource)

        let base = Date()
        _ = store.addEvent(
            id: "icloud-source",
            title: "Bike Trip",
            startDate: base,
            endDate: base.addingTimeInterval(3600),
            calendar: userCalendar
        )
        let sourceKey = try #require(
            SyncKeyUtility.syncKey(eventId: "icloud-source", startDate: base)
        )

        let mockAPI = MockGoogleCalendarAPI()
        mockAPI.mockCalendars = [
            makeMockCalendar(id: "g-user", summary: "Primary"),
            makeMockCalendar(id: "g-sync", summary: "iCloud Sync")
        ]
        mockAPI.addMockEvent(
            makeMockGoogleEvent(id: "g-unmanaged-existing", summary: "Bike Trip", start: base, durationHours: 1),
            toCalendar: "g-sync"
        )

        let syncStateFile = makeTempFileURL("sync_state.json")
        let settingsFile = syncStateFile.deletingLastPathComponent().appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: syncStateFile.deletingLastPathComponent()) }

        let manager = SyncManager(
            calendarStore: store,
            googleAuth: MockGoogleAuthManager(),
            googleAPI: mockAPI,
            syncStateFile: syncStateFile,
            settingsFile: settingsFile
        )

        _ = await manager.refreshGoogleCalendars()
        manager.selectICloudCalendarsById([userCalendar.calendarIdentifier])
        manager.selectGoogleCalendars(["g-user"])

        let result = await manager.performSync()

        switch result {
        case .failure(let error):
            Issue.record("Expected sync success, got error: \(error)")
        case .success(let syncResult):
            #expect(syncResult.icloudToGoogle == 0)
        }

        #expect(mockAPI.createEventCalled == false)
        #expect(manager.orphanedGoogleEvents.isEmpty)

        let savedState = SyncStatePersistence.load(from: syncStateFile)
        #expect(savedState.managedMirrors == [
            ManagedMirrorRecord(
                direction: .icloudToGoogle,
                sourceKey: sourceKey,
                mirrorEventId: "g-unmanaged-existing",
                fingerprint: "Bike Trip|\(Int(base.timeIntervalSince1970))|\(Int(base.addingTimeInterval(3600).timeIntervalSince1970))|0"
            )
        ])
    }

    @Test("All-day Google mirror with shifted timestamps is treated as the same event")
    func allDayGoogleMirrorWithShiftedTimestampsIsTreatedAsSameEvent() async throws {
        let store = MockCalendarStore()
        let icloudSource = MockCalendarSource(sourceIdentifier: "icloud-source", title: "iCloud", sourceType: .calDAV)
        store.sources = [icloudSource]

        let userCalendar = store.addCalendar(id: "icloud-user", title: "Personal", source: icloudSource)
        _ = store.addCalendar(id: "icloud-sync", title: "Google Sync", source: icloudSource)

        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        let endExclusive = try #require(calendar.date(byAdding: .day, value: 3, to: start))
        let end = try #require(calendar.date(byAdding: .second, value: -1, to: endExclusive))
        let localDayFormatter = DateFormatter()
        localDayFormatter.dateFormat = "yyyy-MM-dd"
        let googleStartDate = localDayFormatter.string(from: start)
        let googleEndDate = localDayFormatter.string(from: endExclusive)
        let expectedFingerprint = "actra rogaine champs|\(googleStartDate)|\(localDayFormatter.string(from: end))|1"

        let sourceEvent = store.addEvent(
            id: "icloud-allday",
            title: "actra rogaine champs",
            startDate: start,
            endDate: end,
            calendar: userCalendar
        )
        sourceEvent.isAllDay = true

        let sourceKey = try #require(
            SyncKeyUtility.syncKey(eventId: sourceEvent.eventIdentifier, startDate: sourceEvent.startDate)
        )

        let mockAPI = MockGoogleCalendarAPI()
        mockAPI.mockCalendars = [
            makeMockCalendar(id: "g-user", summary: "Primary"),
            makeMockCalendar(id: "g-sync", summary: "iCloud Sync")
        ]
        mockAPI.addMockEvent(
            GoogleCalendarAPI.Event(
                id: "g-existing-allday",
                summary: "actra rogaine champs",
                start: GoogleCalendarAPI.EventDateTime(date: googleStartDate),
                end: GoogleCalendarAPI.EventDateTime(date: googleEndDate),
                status: "confirmed"
            ),
            toCalendar: "g-sync"
        )

        let syncStateFile = makeTempFileURL("sync_state.json")
        let settingsFile = syncStateFile.deletingLastPathComponent().appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: syncStateFile.deletingLastPathComponent()) }

        let manager = SyncManager(
            calendarStore: store,
            googleAuth: MockGoogleAuthManager(),
            googleAPI: mockAPI,
            syncStateFile: syncStateFile,
            settingsFile: settingsFile
        )

        _ = await manager.refreshGoogleCalendars()
        manager.selectICloudCalendarsById([userCalendar.calendarIdentifier])
        manager.selectGoogleCalendars(["g-user"])

        let result = await manager.performSync()

        switch result {
        case .failure(let error):
            Issue.record("Expected sync success, got error: \(error)")
        case .success(let syncResult):
            #expect(syncResult.icloudToGoogle == 0)
            #expect(syncResult.deletedFromGoogle == 0)
        }

        #expect(mockAPI.createEventCalled == false)

        let savedState = SyncStatePersistence.load(from: syncStateFile)
        #expect(savedState.managedMirrors == [
            ManagedMirrorRecord(
                direction: .icloudToGoogle,
                sourceKey: sourceKey,
                mirrorEventId: "g-existing-allday",
                fingerprint: expectedFingerprint
            )
        ])
    }

    @Test("Failed Google orphan deletion keeps orphan tracked")
    func failedGoogleOrphanDeletionKeepsOrphanTracked() async throws {
        let store = MockCalendarStore()
        let icloudSource = MockCalendarSource(sourceIdentifier: "icloud-source", title: "iCloud", sourceType: .calDAV)
        store.sources = [icloudSource]

        let userCalendar = store.addCalendar(id: "icloud-user", title: "Personal", source: icloudSource)
        _ = store.addCalendar(id: "icloud-sync", title: "Google Sync", source: icloudSource)

        let base = Date()
        let mockAPI = MockGoogleCalendarAPI()
        mockAPI.mockCalendars = [
            makeMockCalendar(id: "g-user", summary: "Primary", primary: true),
            makeMockCalendar(id: "g-sync", summary: "iCloud Sync")
        ]
        mockAPI.addMockEvent(
            makeMockGoogleEvent(id: "g-unmanaged", summary: "Google Unmanaged", start: base, durationHours: 1),
            toCalendar: "g-sync"
        )
        mockAPI.deleteEventError = MockNetworkError.permanentFailure

        let manager = SyncManager(
            calendarStore: store,
            googleAuth: MockGoogleAuthManager(),
            googleAPI: mockAPI,
            syncStateFile: makeTempFileURL("sync_state.json"),
            settingsFile: makeTempFileURL("settings.json")
        )

        _ = await manager.refreshGoogleCalendars()
        manager.selectICloudCalendarsById([userCalendar.calendarIdentifier])
        manager.selectGoogleCalendars(["g-user"])
        _ = await manager.performSync()

        let deleted = await manager.deleteOrphanedEvents()

        #expect(deleted == 0)
        #expect(manager.orphanedGoogleEvents.map(\.id) == ["g-unmanaged"])
    }

    @Test("Launch with known sync calendar but no tokens restores reconnect state")
    func launchWithKnownSyncCalendarButNoTokensRestoresReconnectState() {
        let syncStateFile = makeTempFileURL("sync_state.json")
        let settingsFile = syncStateFile.deletingLastPathComponent().appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: syncStateFile.deletingLastPathComponent()) }

        var settings = AppSettings()
        settings.googleSyncCalendarId = "g-sync"
        settings.allGoogleCalendarIds = ["g-primary"]
        SettingsPersistence.save(settings, to: settingsFile)

        // Tokens were wiped by an invalid_grant in a previous run.
        let mockAuth = MockGoogleAuthManager()
        mockAuth.mockIsAuthenticated = false

        let manager = SyncManager(
            calendarStore: MockCalendarStore(),
            googleAuth: mockAuth,
            googleAPI: MockGoogleCalendarAPI(),
            syncStateFile: syncStateFile,
            settingsFile: settingsFile
        )

        #expect(manager.googleAuthNeedsReconnect)
        #expect(manager.wasGoogleEverConnected)
    }

    @Test("Fresh install without tokens is not treated as a reconnect")
    func freshInstallWithoutTokensIsNotTreatedAsReconnect() {
        let syncStateFile = makeTempFileURL("sync_state.json")
        let settingsFile = syncStateFile.deletingLastPathComponent().appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: syncStateFile.deletingLastPathComponent()) }

        let mockAuth = MockGoogleAuthManager()
        mockAuth.mockIsAuthenticated = false

        let manager = SyncManager(
            calendarStore: MockCalendarStore(),
            googleAuth: mockAuth,
            googleAPI: MockGoogleCalendarAPI(),
            syncStateFile: syncStateFile,
            settingsFile: settingsFile
        )

        #expect(!manager.googleAuthNeedsReconnect)
        #expect(!manager.wasGoogleEverConnected)
    }

    @Test("Only failing to reach Google counts as a connectivity failure")
    func onlyUnreachableGoogleIsConnectivityFailure() {
        let syncStateFile = makeTempFileURL("sync_state.json")
        let settingsFile = syncStateFile.deletingLastPathComponent().appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: syncStateFile.deletingLastPathComponent()) }

        let manager = SyncManager(
            calendarStore: MockCalendarStore(),
            googleAuth: MockGoogleAuthManager(),
            googleAPI: MockGoogleCalendarAPI(),
            syncStateFile: syncStateFile,
            settingsFile: settingsFile
        )

        // Laptop woke from sleep before the network came back.
        #expect(manager.isConnectivityFailure(GoogleCalendarAPI.APIError.tokenRefreshFailed))
        #expect(manager.isConnectivityFailure(URLError(.networkConnectionLost)))

        // Google answered and said no.
        #expect(!manager.isConnectivityFailure(GoogleCalendarAPI.APIError.tokenRefreshRejected))
        #expect(!manager.isConnectivityFailure(GoogleCalendarAPI.APIError.notAuthenticated))
        #expect(!manager.isConnectivityFailure(HTTPError(statusCode: 403, message: "Forbidden")))
        #expect(!manager.isConnectivityFailure(HTTPError(statusCode: 500, message: "Backend Error")))
    }
}
