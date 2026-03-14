import EventKit
import Foundation
import CalendarSyncCore

/// Manages bidirectional sync between iCloud (EventKit) and Google Calendar (API)
///
/// SAFETY ARCHITECTURE:
///   - User's iCloud calendars (Work, Home, etc.) are READ-ONLY - never modified or deleted
///   - User's Google calendars are READ-ONLY - never modified or deleted
///   - "Google Sync" calendar in iCloud: ONLY place we create/delete events in iCloud
///   - "iCloud Sync" calendar in Google: ONLY place we create/delete events in Google
///
/// This ensures we can never accidentally modify or delete user's original events.
class SyncManager {
    private struct GoogleSourceEvent {
        var sourceCalendarId: String
        var event: GoogleCalendarAPI.Event
    }

    // Sync window configuration
    private static let syncWindowPastYears = -1
    private static let syncWindowFutureYears = 2

    private let calendarStore: any CalendarStoreProtocol
    private let googleAuth: GoogleAuthManagerProtocol
    private let googleAPI: GoogleCalendarAPIProtocol

    // Calendar names for sync destinations
    private let icloudSyncCalendarName = "Google Sync"  // In iCloud, receives Google events
    private let googleSyncCalendarName = "iCloud Sync"  // In Google, receives iCloud events

    private var selectedICloudCalendarIds: [String] = []
    private(set) var syncAllICloudCalendars: Bool = false
    private var allGoogleCalendarIds: [String] = []
    private(set) var selectedGoogleCalendarIds: [String] = []
    private(set) var syncAllGoogleCalendars: Bool = true
    private(set) var googleCalendars: [GoogleCalendarAPI.Calendar] = []

    // Dedicated sync destination calendars
    private var icloudSyncCalendar: (any CalendarProtocol)?  // "Google Sync" in iCloud
    private var googleSyncCalendarId: String?                // "iCloud Sync" in Google

    var syncInterval: Int = 30
    var autoSyncEnabled: Bool = true  // Default to ON

    // Orphaned events detected during sync (not auto-deleted)
    private var orphanedICloudMirrorEvents: [any CalendarEventProtocol] = []
    var orphanedICloudEvents: [EKEvent] {
        orphanedICloudMirrorEvents.compactMap { ($0 as? EventKitCalendarEvent)?.wrapped }
    }
    var orphanedICloudEventIds: [String] {
        orphanedICloudMirrorEvents.compactMap(\.eventIdentifier)
    }
    private(set) var orphanedGoogleEvents: [(id: String, title: String)] = []
    var orphanCount: Int { orphanedICloudMirrorEvents.count + orphanedGoogleEvents.count }

    private let syncStateFile: URL
    private let settingsFile: URL
    private var syncedEvents: SyncState = SyncState()

    var selectedICloudCalendars: [EKCalendar] {
        activeICloudCalendars().compactMap { ($0 as? EventKitCalendar)?.wrapped }
    }

    /// Initialize SyncManager with optional dependency injection for testing
    init(
        eventStore: EKEventStore? = nil,
        calendarStore: (any CalendarStoreProtocol)? = nil,
        googleAuth: GoogleAuthManagerProtocol? = nil,
        googleAPI: GoogleCalendarAPIProtocol? = nil,
        syncStateFile: URL? = nil,
        settingsFile: URL? = nil
    ) {
        self.calendarStore = calendarStore ?? EventKitCalendarStore(eventStore: eventStore ?? EKEventStore())

        let auth = googleAuth ?? GoogleAuthManager()
        self.googleAuth = auth

        if let googleAPI {
            self.googleAPI = googleAPI
        } else if let realAuth = auth as? GoogleAuthManager {
            self.googleAPI = GoogleCalendarAPI(authManager: realAuth)
        } else {
            fatalError("googleAPI must be provided when using a custom GoogleAuthManagerProtocol")
        }

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let syncDir = appSupport.appendingPathComponent("CalendarSync")
        try? FileManager.default.createDirectory(at: syncDir, withIntermediateDirectories: true)
        self.syncStateFile = syncStateFile ?? syncDir.appendingPathComponent("sync_state.json")
        self.settingsFile = settingsFile ?? syncDir.appendingPathComponent("settings.json")

        loadSyncState()
        loadSettings()
    }

    // MARK: - Configuration State

    var hasGoogleAuth: Bool {
        googleAuth.isAuthenticated
    }

    var isConfigured: Bool {
        let hasICloudCalendars = syncAllICloudCalendars || !selectedICloudCalendarIds.isEmpty
        let hasGoogleCalendars = syncAllGoogleCalendars || !selectedGoogleCalendarIds.isEmpty
        return hasGoogleAuth && hasICloudCalendars && hasGoogleCalendars && !allGoogleCalendarIds.isEmpty
    }

    var googleCalendarsConfigured: Bool {
        !allGoogleCalendarIds.isEmpty
    }

    var selectableGoogleCalendars: [GoogleCalendarAPI.Calendar] {
        googleCalendars.filter { $0.id != googleSyncCalendarId && $0.summary != googleSyncCalendarName }
    }

    func getActiveGoogleCalendarIds() -> [String] {
        let ids = syncAllGoogleCalendars ? allGoogleCalendarIds : selectedGoogleCalendarIds
        return ids.filter { $0 != googleSyncCalendarId }
    }

    func selectGoogleCalendars(_ ids: [String]) {
        selectedGoogleCalendarIds = ids.filter { $0 != googleSyncCalendarId }
        syncAllGoogleCalendars = false
        saveSettings()
    }

    func selectAllGoogleCalendars() {
        syncAllGoogleCalendars = true
        selectedGoogleCalendarIds = []
        saveSettings()
    }

    var icloudCalendarsConfigured: Bool {
        syncAllICloudCalendars || !selectedICloudCalendarIds.isEmpty
    }

    // MARK: - Calendar Access

    func requestCalendarAccess() async -> Bool {
        do {
            return try await calendarStore.requestCalendarAccess()
        } catch {
            logError("Calendar access error: \(error)")
            return false
        }
    }

    func getICloudCalendars() -> [EKCalendar] {
        calendarStore.calendars()
            .filter(isSelectableICloudCalendar(_:))
            .compactMap { ($0 as? EventKitCalendar)?.wrapped }
    }

    func selectICloudCalendar(_ calendar: EKCalendar) {
        selectedICloudCalendarIds = [calendar.calendarIdentifier]
        syncAllICloudCalendars = false
        saveSettings()
    }

    func selectICloudCalendars(_ calendars: [EKCalendar]) {
        selectedICloudCalendarIds = calendars.map(\.calendarIdentifier)
        syncAllICloudCalendars = false
        saveSettings()
    }

    func selectICloudCalendarsById(_ ids: [String]) {
        selectedICloudCalendarIds = ids
        syncAllICloudCalendars = false
        saveSettings()
    }

    func selectAllICloudCalendars() {
        syncAllICloudCalendars = true
        selectedICloudCalendarIds = []
        saveSettings()
    }

    func getActiveICloudCalendars() -> [EKCalendar] {
        activeICloudCalendars().compactMap { ($0 as? EventKitCalendar)?.wrapped }
    }

    // MARK: - Google Authentication

    func authenticateGoogle() async -> Bool {
        let success = await googleAuth.authenticate()
        if success {
            do {
                googleCalendars = try await googleAPI.listCalendars()
                allGoogleCalendarIds = selectableGoogleCalendars.map(\.id)

                if selectedGoogleCalendarIds.isEmpty {
                    syncAllGoogleCalendars = true
                }

                await MainActor.run {
                    icloudSyncCalendar = findOrCreateICloudSyncCalendar()
                }
                googleSyncCalendarId = try await findOrCreateGoogleSyncCalendar()

                saveSettings()
                return true
            } catch {
                logError("Failed to get Google calendars: \(error)")
            }
        }
        return false
    }

    func refreshGoogleCalendars() async -> Bool {
        guard googleAuth.isAuthenticated else { return false }
        do {
            googleCalendars = try await googleAPI.listCalendars()
            allGoogleCalendarIds = selectableGoogleCalendars.map(\.id)
            return true
        } catch {
            logError("Failed to refresh Google calendars: \(error)")
            return false
        }
    }

    /// Find or create the "Google Sync" calendar in iCloud for receiving Google events
    private func findOrCreateICloudSyncCalendar() -> (any CalendarProtocol)? {
        let allCalendars = calendarStore.calendars()

        if let existing = allCalendars.first(where: { $0.title == icloudSyncCalendarName }) {
            return existing
        }

        guard let icloudSource = calendarStore.sources.first(where: isICloudSource(_:))
            ?? calendarStore.sources.first(where: { $0.sourceType == .calDAV }) else {
            logError("No iCloud source found for creating sync calendar")
            return nil
        }

        let newCalendar = calendarStore.makeCalendar()
        newCalendar.title = icloudSyncCalendarName
        newCalendar.source = icloudSource
        newCalendar.cgColor = CGColor(red: 0.26, green: 0.52, blue: 0.96, alpha: 1.0)

        do {
            try calendarStore.saveCalendar(newCalendar)
            logInfo("Created '\(icloudSyncCalendarName)' calendar in iCloud")
            return newCalendar
        } catch {
            logError("Failed to create sync calendar: \(error)")
            return nil
        }
    }

    /// Find or create the "iCloud Sync" calendar in Google for receiving iCloud events
    private func findOrCreateGoogleSyncCalendar() async throws -> String {
        googleCalendars = try await googleAPI.listCalendars()

        if let existing = googleCalendars.first(where: { $0.summary == googleSyncCalendarName }) {
            logDebug("Found existing '\(googleSyncCalendarName)' calendar in Google: \(existing.id)")
            return existing.id
        }

        let newCalendar = try await googleAPI.createCalendar(summary: googleSyncCalendarName)
        logInfo("Created '\(googleSyncCalendarName)' calendar in Google: \(newCalendar.id)")

        googleCalendars = try await googleAPI.listCalendars()
        allGoogleCalendarIds = selectableGoogleCalendars.map(\.id)
        return newCalendar.id
    }

    // MARK: - Sync

    func performSync() async -> Result<SyncResult, Error> {
        let icloudCalendars = activeICloudCalendars()
        let activeGoogleCalendars = getActiveGoogleCalendarIds()
        guard !icloudCalendars.isEmpty, !activeGoogleCalendars.isEmpty else {
            return .failure(SyncError.notConfigured)
        }

        if icloudSyncCalendar == nil {
            await MainActor.run {
                icloudSyncCalendar = findOrCreateICloudSyncCalendar()
            }
        }
        guard let icloudDestination = icloudSyncCalendar else {
            return .failure(SyncError.noDestinationCalendar)
        }

        if googleSyncCalendarId == nil {
            do {
                googleSyncCalendarId = try await findOrCreateGoogleSyncCalendar()
            } catch {
                logError("[Sync] Failed to create Google sync calendar: \(error)")
                return .failure(error)
            }
        }
        guard let googleDestination = googleSyncCalendarId else {
            return .failure(SyncError.noDestinationCalendar)
        }

        let now = Date()
        let startDate = Calendar.current.date(byAdding: .year, value: Self.syncWindowPastYears, to: now)!
        let endDate = Calendar.current.date(byAdding: .year, value: Self.syncWindowFutureYears, to: now)!

        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        logDebug("[Sync] Date range: \(dateFormatter.string(from: startDate)) to \(dateFormatter.string(from: endDate))")
        logDebug("[Sync] Loaded sync state: \(syncedEvents.icloudToGoogle.count) iCloud->Google, \(syncedEvents.icloudOriginated.count) iCloud-originated")

        var result = SyncResult()

        do {
            var allGoogleSourceEvents: [GoogleSourceEvent] = []
            for calendarId in activeGoogleCalendars {
                let events = try await googleAPI.listEvents(calendarId: calendarId, from: startDate, to: endDate)
                allGoogleSourceEvents.append(contentsOf: events.map { GoogleSourceEvent(sourceCalendarId: calendarId, event: $0) })
            }
            let allGoogleEvents = allGoogleSourceEvents.map(\.event)
            logInfo("[Sync] Found \(allGoogleEvents.count) Google events")

            var allICloudEvents: [any CalendarEventProtocol] = []
            for calendar in icloudCalendars where calendar.calendarIdentifier != icloudDestination.calendarIdentifier {
                let events = getICloudEvents(from: startDate, to: endDate, calendar: calendar)
                logDebug("[Sync] Found \(events.count) events in iCloud calendar '\(calendar.title)'")
                allICloudEvents.append(contentsOf: events)
            }
            logInfo("[Sync] Total iCloud events to sync: \(allICloudEvents.count)")

            var eventsByMonth: [String: Int] = [:]
            let monthFormatter = DateFormatter()
            monthFormatter.dateFormat = "MMM yyyy"
            for event in allICloudEvents {
                if let start = event.startDate {
                    let key = monthFormatter.string(from: start)
                    eventsByMonth[key, default: 0] += 1
                }
            }
            let sortedMonths = eventsByMonth.sorted { $0.key < $1.key }
            logDebug("[Sync] iCloud events by month: \(sortedMonths.map { "\($0.key): \($0.value)" }.joined(separator: ", "))")

            var icloudSyncEvents = getICloudEvents(from: startDate, to: endDate, calendar: icloudDestination)
            var googleSyncEvents = try await googleAPI.listEvents(calendarId: googleDestination, from: startDate, to: endDate)

            try await reconcileDeselectedManagedOutputs(
                activeICloudCalendarIds: Set(icloudCalendars.map(\.calendarIdentifier)),
                activeGoogleCalendarIds: Set(activeGoogleCalendars),
                icloudDestination: icloudDestination,
                googleDestination: googleDestination,
                icloudSyncEvents: &icloudSyncEvents,
                googleSyncEvents: &googleSyncEvents,
                result: &result
            )

            logDebug("[Sync] Using Google destination calendar: \(googleSyncCalendarName) (\(googleDestination))")
            let currentICloudSyncKeys = Set(allICloudEvents.compactMap { SyncKeyUtility.syncKey(eventId: $0.eventIdentifier, startDate: $0.startDate) })

            for event in allICloudEvents {
                guard let eventSyncKey = SyncKeyUtility.syncKey(eventId: event.eventIdentifier, startDate: event.startDate) else {
                    logDebug("[Sync] Skipping iCloud event '\(event.title ?? "untitled")' - no eventIdentifier or startDate")
                    continue
                }

                if let googleMirrorId = syncedEvents.icloudToGoogle[eventSyncKey] {
                    if let sourceCalendarId = event.calendar?.calendarIdentifier {
                        upsertManagedSyncRecord(
                            direction: .icloudToGoogle,
                            sourceCalendarId: sourceCalendarId,
                            sourceEventId: eventSyncKey,
                            mirrorEventId: googleMirrorId
                        )
                    }
                    logDebug("[Sync] Skipping '\(event.title ?? "untitled")' - already in sync state")
                    continue
                }

                if eventExistsInGoogle(event, googleEvents: allGoogleEvents) {
                    logDebug("[Sync] Skipping '\(event.title ?? "untitled")' - similar event exists in Google")
                    continue
                }

                logDebug("[Sync] Creating '\(event.title ?? "untitled")' in Google (calendar: \(googleSyncCalendarName))...")
                do {
                    let googleEvent = try await createGoogleEventInSyncCalendar(from: event, calendarId: googleDestination)
                    if let gid = googleEvent.id {
                        syncedEvents.icloudToGoogle[eventSyncKey] = gid
                        syncedEvents.icloudOriginated.insert(eventSyncKey)
                        syncedEvents.googleToICloud[gid] = eventSyncKey
                        if let sourceCalendarId = event.calendar?.calendarIdentifier {
                            upsertManagedSyncRecord(
                                direction: .icloudToGoogle,
                                sourceCalendarId: sourceCalendarId,
                                sourceEventId: eventSyncKey,
                                mirrorEventId: gid
                            )
                        }
                        result.icloudToGoogle += 1
                        logDebug("[Sync] Created '\(event.title ?? "untitled")' -> Google ID: \(gid)")
                    } else {
                        logWarning("[Sync] Created '\(event.title ?? "untitled")' but got no Google event ID!")
                    }
                } catch {
                    logError("[Sync] Failed to create '\(event.title ?? "untitled")': \(error)")
                }
            }

            for icloudSyncKey in Array(syncedEvents.icloudOriginated) {
                if !currentICloudSyncKeys.contains(icloudSyncKey),
                   let googleEventId = syncedEvents.icloudToGoogle[icloudSyncKey] {
                    do {
                        try await deleteFromGoogleSyncCalendarOnly(eventId: googleEventId, calendarId: googleDestination)
                        syncedEvents.icloudToGoogle.removeValue(forKey: icloudSyncKey)
                        syncedEvents.googleToICloud.removeValue(forKey: googleEventId)
                        syncedEvents.icloudOriginated.remove(icloudSyncKey)
                        syncedEvents.managedSyncRecords.removeAll {
                            $0.direction == .icloudToGoogle && ($0.sourceEventId == icloudSyncKey || $0.mirrorEventId == googleEventId)
                        }
                        googleSyncEvents.removeAll { $0.id == googleEventId }
                        result.deletedFromGoogle += 1
                    } catch {
                        logError("Failed to delete Google event: \(error)")
                    }
                }
            }

            let allICloudEventsForCheck = allICloudEvents + icloudSyncEvents
            let currentSyncEventIds = Set(icloudSyncEvents.compactMap(\.eventIdentifier))

            for sourceEvent in allGoogleSourceEvents {
                let event = sourceEvent.event
                guard let eventId = event.id, event.status != "cancelled" else { continue }

                if syncedEvents.suppressedGoogleEvents.contains(eventId) { continue }

                if let previousICloudId = syncedEvents.googleToICloud[eventId],
                   !currentSyncEventIds.contains(previousICloudId) {
                    syncedEvents.suppressedGoogleEvents.insert(eventId)
                    syncedEvents.googleToICloud.removeValue(forKey: eventId)
                    syncedEvents.icloudToGoogle.removeValue(forKey: previousICloudId)
                    syncedEvents.managedSyncRecords.removeAll {
                        $0.direction == .googleToICloud && ($0.sourceEventId == eventId || $0.mirrorEventId == previousICloudId)
                    }
                    continue
                }

                if let mirrorEventId = syncedEvents.googleToICloud[eventId] {
                    upsertManagedSyncRecord(
                        direction: .googleToICloud,
                        sourceCalendarId: sourceEvent.sourceCalendarId,
                        sourceEventId: eventId,
                        mirrorEventId: mirrorEventId
                    )
                    continue
                }

                if eventExistsInICloud(event, icloudEvents: allICloudEventsForCheck) { continue }

                if let icloudEvent = createICloudEventInSyncCalendar(from: event, calendar: icloudDestination),
                   let icloudEventId = icloudEvent.eventIdentifier {
                    syncedEvents.googleToICloud[eventId] = icloudEventId
                    syncedEvents.icloudToGoogle[icloudEventId] = eventId
                    upsertManagedSyncRecord(
                        direction: .googleToICloud,
                        sourceCalendarId: sourceEvent.sourceCalendarId,
                        sourceEventId: eventId,
                        mirrorEventId: icloudEventId
                    )
                    icloudSyncEvents.append(icloudEvent)
                    result.googleToICloud += 1
                }
            }

            let activeGoogleEventIds: Set<String> = Set(allGoogleEvents.compactMap { googleEvent in
                guard googleEvent.status != "cancelled" else { return nil }
                return googleEvent.id
            })

            for event in icloudSyncEvents {
                guard let icloudEventId = event.eventIdentifier,
                      let googleEventId = syncedEvents.icloudToGoogle[icloudEventId] else {
                    continue
                }

                if !activeGoogleEventIds.contains(googleEventId) {
                    if deleteFromICloudSyncCalendarOnly(event, calendar: icloudDestination) {
                        syncedEvents.googleToICloud.removeValue(forKey: googleEventId)
                        syncedEvents.icloudToGoogle.removeValue(forKey: icloudEventId)
                        syncedEvents.managedSyncRecords.removeAll {
                            $0.direction == .googleToICloud && ($0.sourceEventId == googleEventId || $0.mirrorEventId == icloudEventId)
                        }
                        result.deletedFromICloud += 1
                    }
                }
            }

            let managedGoogleMirrorIds = Set(syncedEvents.managedSyncRecords.filter { $0.direction == .icloudToGoogle }.map(\.mirrorEventId))
            var detectedGoogleOrphans: [(id: String, title: String)] = []
            googleSyncEvents = try await googleAPI.listEvents(calendarId: googleDestination, from: startDate, to: endDate)
            for googleEvent in googleSyncEvents {
                guard let googleId = googleEvent.id,
                      googleEvent.status != "cancelled" else { continue }

                if syncedEvents.googleToICloud[googleId] != nil { continue }
                if managedGoogleMirrorIds.contains(googleId) { continue }

                let hasMatchInICloud = allICloudEvents.contains { icloudEvent in
                    guard let summary = googleEvent.summary,
                          let startStr = googleEvent.start?.dateTime ?? googleEvent.start?.date,
                          let icloudStart = icloudEvent.startDate else {
                        return false
                    }
                    let googleStart: Date? = googleEvent.start?.dateTime != nil
                        ? DateUtilities.parseISO8601(startStr)
                        : DateUtilities.parseDate(startStr)
                    guard let gStart = googleStart else { return false }

                    return icloudEvent.title == summary &&
                        abs(icloudStart.timeIntervalSince(gStart)) < EventMatchingUtility.timeTolerance
                }

                if !hasMatchInICloud {
                    logDebug("[Sync] Found orphaned event '\(googleEvent.summary ?? "untitled")' in iCloud Sync calendar")
                    detectedGoogleOrphans.append((id: googleId, title: googleEvent.summary ?? "untitled"))
                }
            }
            orphanedGoogleEvents = detectedGoogleOrphans

            let managedICloudMirrorIds = Set(syncedEvents.managedSyncRecords.filter { $0.direction == .googleToICloud }.map(\.mirrorEventId))
            var detectedICloudOrphans: [any CalendarEventProtocol] = []
            icloudSyncEvents = getICloudEvents(from: startDate, to: endDate, calendar: icloudDestination)
            for event in icloudSyncEvents {
                guard let icloudEventId = event.eventIdentifier else { continue }

                if syncedEvents.icloudToGoogle[icloudEventId] != nil { continue }
                if managedICloudMirrorIds.contains(icloudEventId) { continue }

                let hasMatchInGoogle = allGoogleEvents.contains { googleEvent in
                    guard let summary = googleEvent.summary,
                          googleEvent.status != "cancelled",
                          let startStr = googleEvent.start?.dateTime ?? googleEvent.start?.date,
                          let icloudStart = event.startDate else {
                        return false
                    }
                    let googleStart: Date? = googleEvent.start?.dateTime != nil
                        ? DateUtilities.parseISO8601(startStr)
                        : DateUtilities.parseDate(startStr)
                    guard let gStart = googleStart else { return false }

                    return event.title == summary &&
                        abs(icloudStart.timeIntervalSince(gStart)) < EventMatchingUtility.timeTolerance
                }

                if !hasMatchInGoogle {
                    logDebug("[Sync] Found orphaned event '\(event.title ?? "untitled")' in Google Sync calendar")
                    detectedICloudOrphans.append(event)
                }
            }
            orphanedICloudMirrorEvents = detectedICloudOrphans

            saveSyncState()
            logDebug("[Sync] Saved sync state (\(syncedEvents.icloudToGoogle.count) iCloud->Google mappings)")
            logInfo("[Sync] Complete: \(result.icloudToGoogle) to Google, \(result.googleToICloud) to iCloud, \(result.deletedFromGoogle) deleted from Google, \(result.deletedFromICloud) deleted from iCloud")
            return .success(result)
        } catch {
            logError("[Sync] Error: \(error)")
            return .failure(error)
        }
    }

    private func reconcileDeselectedManagedOutputs(
        activeICloudCalendarIds: Set<String>,
        activeGoogleCalendarIds: Set<String>,
        icloudDestination: any CalendarProtocol,
        googleDestination: String,
        icloudSyncEvents: inout [any CalendarEventProtocol],
        googleSyncEvents: inout [GoogleCalendarAPI.Event],
        result: inout SyncResult
    ) async throws {
        let googleDeselections = ManagedSyncReconciler.reconcile(
            records: syncedEvents.managedSyncRecords,
            direction: .googleToICloud,
            activeSourceCalendarIds: activeGoogleCalendarIds
        )

        for mirrorEventId in googleDeselections.mirrorEventIdsToDelete {
            guard let event = icloudSyncEvents.first(where: { $0.eventIdentifier == mirrorEventId }) else {
                syncedEvents.managedSyncRecords.removeAll { $0.direction == .googleToICloud && $0.mirrorEventId == mirrorEventId }
                continue
            }

            if deleteFromICloudSyncCalendarOnly(event, calendar: icloudDestination) {
                if let record = syncedEvents.managedSyncRecords.first(where: { $0.direction == .googleToICloud && $0.mirrorEventId == mirrorEventId }) {
                    syncedEvents.googleToICloud.removeValue(forKey: record.sourceEventId)
                    syncedEvents.icloudToGoogle.removeValue(forKey: record.mirrorEventId)
                }
                syncedEvents.managedSyncRecords.removeAll { $0.direction == .googleToICloud && $0.mirrorEventId == mirrorEventId }
                icloudSyncEvents.removeAll { $0.eventIdentifier == mirrorEventId }
                result.deletedFromICloud += 1
            }
        }

        let icloudDeselections = ManagedSyncReconciler.reconcile(
            records: syncedEvents.managedSyncRecords,
            direction: .icloudToGoogle,
            activeSourceCalendarIds: activeICloudCalendarIds
        )

        for mirrorEventId in icloudDeselections.mirrorEventIdsToDelete {
            do {
                try await deleteFromGoogleSyncCalendarOnly(eventId: mirrorEventId, calendarId: googleDestination)
                if let record = syncedEvents.managedSyncRecords.first(where: { $0.direction == .icloudToGoogle && $0.mirrorEventId == mirrorEventId }) {
                    syncedEvents.icloudToGoogle.removeValue(forKey: record.sourceEventId)
                    syncedEvents.googleToICloud.removeValue(forKey: record.mirrorEventId)
                    syncedEvents.icloudOriginated.remove(record.sourceEventId)
                }
                syncedEvents.managedSyncRecords.removeAll { $0.direction == .icloudToGoogle && $0.mirrorEventId == mirrorEventId }
                googleSyncEvents.removeAll { $0.id == mirrorEventId }
                result.deletedFromGoogle += 1
            } catch {
                logError("Failed to delete deselected Google sync event: \(error)")
            }
        }
    }

    // MARK: - iCloud Event Operations

    private func getICloudEvents(from startDate: Date, to endDate: Date, calendar: any CalendarProtocol) -> [any CalendarEventProtocol] {
        calendarStore.events(from: startDate, to: endDate, calendar: calendar)
    }

    /// SAFETY: Deletes an event ONLY if it belongs to the dedicated iCloud sync calendar.
    private func deleteFromICloudSyncCalendarOnly(_ event: any CalendarEventProtocol, calendar: any CalendarProtocol) -> Bool {
        guard let eventCal = event.calendar,
              eventCal.calendarIdentifier == calendar.calendarIdentifier else {
            logWarning("SAFETY: Refused to delete iCloud event '\(event.title ?? "")' - not in sync calendar")
            return false
        }

        guard eventCal.title == icloudSyncCalendarName else {
            logWarning("SAFETY: Refused to delete iCloud event '\(event.title ?? "")' - calendar is '\(eventCal.title)', not '\(icloudSyncCalendarName)'")
            return false
        }

        do {
            try calendarStore.remove(event)
            return true
        } catch {
            logError("Failed to delete iCloud event: \(error)")
            return false
        }
    }

    /// SAFETY: Deletes an event ONLY from the dedicated Google sync calendar.
    private func deleteFromGoogleSyncCalendarOnly(eventId: String, calendarId: String) async throws {
        guard calendarId == googleSyncCalendarId else {
            logWarning("SAFETY: Refused to delete Google event '\(eventId)' - calendar '\(calendarId)' is not the sync calendar")
            return
        }

        try await googleAPI.deleteEvent(calendarId: calendarId, eventId: eventId)
    }

    /// SAFETY: Creates an event ONLY in the dedicated iCloud sync calendar.
    private func createICloudEventInSyncCalendar(from googleEvent: GoogleCalendarAPI.Event, calendar: any CalendarProtocol) -> (any CalendarEventProtocol)? {
        guard calendar.title == icloudSyncCalendarName else {
            logWarning("SAFETY: Refused to create iCloud event - calendar '\(calendar.title)' is not the sync calendar")
            return nil
        }

        let event = calendarStore.makeEvent()
        event.calendar = calendar
        event.title = googleEvent.summary ?? "Untitled"
        event.notes = googleEvent.description
        event.location = googleEvent.location

        if let start = googleEvent.start {
            if let dateTime = start.dateTime {
                event.startDate = DateUtilities.parseISO8601(dateTime)
                event.isAllDay = false
            } else if let date = start.date {
                event.startDate = DateUtilities.parseDate(date)
                event.isAllDay = true
            }
        }

        if let end = googleEvent.end {
            if let dateTime = end.dateTime {
                event.endDate = DateUtilities.parseISO8601(dateTime)
            } else if let date = end.date, let parsed = DateUtilities.parseDate(date) {
                event.endDate = Calendar.current.date(byAdding: .day, value: -1, to: parsed) ?? parsed
            }
        }

        guard event.startDate != nil, event.endDate != nil else { return nil }

        do {
            try calendarStore.save(event)
            return event
        } catch {
            logError("Failed to create iCloud event: \(error)")
            return nil
        }
    }

    private func eventExistsInICloud(_ googleEvent: GoogleCalendarAPI.Event, icloudEvents: [any CalendarEventProtocol]) -> Bool {
        guard let summary = googleEvent.summary,
              let startDateTime = googleEvent.start?.dateTime ?? googleEvent.start?.date else {
            return false
        }

        let googleStart = googleEvent.start?.dateTime != nil
            ? DateUtilities.parseISO8601(startDateTime)
            : DateUtilities.parseDate(startDateTime)

        guard let start = googleStart else { return false }

        return icloudEvents.contains { event in
            guard let eventStart = event.startDate else { return false }
            return event.title == summary &&
                abs(eventStart.timeIntervalSince(start)) < EventMatchingUtility.timeTolerance
        }
    }

    // MARK: - Google Event Operations

    /// SAFETY: Creates an event ONLY in the dedicated Google sync calendar.
    private func createGoogleEventInSyncCalendar(from icloudEvent: any CalendarEventProtocol, calendarId: String) async throws -> GoogleCalendarAPI.Event {
        guard calendarId == googleSyncCalendarId else {
            logWarning("SAFETY: Refused to create Google event - calendar '\(calendarId)' is not the sync calendar '\(googleSyncCalendarId ?? "nil")'")
            throw SyncError.invalidEvent
        }

        guard let startDate = icloudEvent.startDate else {
            throw SyncError.invalidEvent
        }
        let endDate = icloudEvent.endDate ?? startDate

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"

        let start: GoogleCalendarAPI.EventDateTime
        let end: GoogleCalendarAPI.EventDateTime

        if icloudEvent.isAllDay {
            start = GoogleCalendarAPI.EventDateTime(date: dateFormatter.string(from: startDate))
            let adjustedEndDate = Calendar.current.date(byAdding: .day, value: 1, to: endDate) ?? endDate
            end = GoogleCalendarAPI.EventDateTime(date: dateFormatter.string(from: adjustedEndDate))
        } else {
            start = GoogleCalendarAPI.EventDateTime(dateTime: formatter.string(from: startDate))
            end = GoogleCalendarAPI.EventDateTime(dateTime: formatter.string(from: endDate))
        }

        let event = GoogleCalendarAPI.Event(
            summary: icloudEvent.title,
            description: icloudEvent.notes,
            location: icloudEvent.location,
            start: start,
            end: end
        )

        return try await googleAPI.createEvent(calendarId: calendarId, event: event)
    }

    private func eventExistsInGoogle(_ icloudEvent: any CalendarEventProtocol, googleEvents: [GoogleCalendarAPI.Event]) -> Bool {
        guard let icloudStart = icloudEvent.startDate else { return false }

        return googleEvents.contains { googleEvent in
            guard let summary = googleEvent.summary,
                  let startStr = googleEvent.start?.dateTime ?? googleEvent.start?.date else {
                return false
            }

            let googleStart = googleEvent.start?.dateTime != nil
                ? DateUtilities.parseISO8601(startStr)
                : DateUtilities.parseDate(startStr)

            guard let start = googleStart else { return false }

            return summary == icloudEvent.title &&
                abs(start.timeIntervalSince(icloudStart)) < EventMatchingUtility.timeTolerance
        }
    }

    // MARK: - Persistence

    private func loadSyncState() {
        syncedEvents = SyncStatePersistence.load(from: syncStateFile)
    }

    private func saveSyncState() {
        _ = SyncStatePersistence.save(syncedEvents, to: syncStateFile)
    }

    private func loadSettings() {
        let settings = SettingsPersistence.load(from: settingsFile)

        syncInterval = settings.syncInterval
        autoSyncEnabled = settings.autoSyncEnabled
        allGoogleCalendarIds = settings.allGoogleCalendarIds
        selectedGoogleCalendarIds = settings.selectedGoogleCalendarIds
        syncAllGoogleCalendars = settings.syncAllGoogleCalendars
        syncAllICloudCalendars = settings.syncAllICloudCalendars
        selectedICloudCalendarIds = settings.selectedICloudCalendarIds

        let allCalendars = calendarStore.calendars()
        if let destId = settings.icloudSyncCalendarId ?? settings.googleDestinationCalendarId {
            icloudSyncCalendar = allCalendars.first { $0.calendarIdentifier == destId }
        }

        googleSyncCalendarId = settings.googleSyncCalendarId
    }

    private func saveSettings() {
        var settings = AppSettings()
        settings.selectedICloudCalendarIds = selectedICloudCalendarIds
        settings.syncAllICloudCalendars = syncAllICloudCalendars
        settings.allGoogleCalendarIds = allGoogleCalendarIds
        settings.selectedGoogleCalendarIds = selectedGoogleCalendarIds
        settings.syncAllGoogleCalendars = syncAllGoogleCalendars
        settings.icloudSyncCalendarId = icloudSyncCalendar?.calendarIdentifier
        settings.googleSyncCalendarId = googleSyncCalendarId
        settings.syncInterval = syncInterval
        settings.autoSyncEnabled = autoSyncEnabled
        SettingsPersistence.save(settings, to: settingsFile)
    }

    func resetSyncState() {
        syncedEvents = SyncState()
        SyncStatePersistence.delete(at: syncStateFile)
    }

    func setAutoSyncEnabled(_ enabled: Bool) {
        autoSyncEnabled = enabled
        saveSettings()
    }

    /// Delete all detected orphaned events from sync calendars
    func deleteOrphanedEvents() async -> Int {
        var deleted = 0

        if let calendar = icloudSyncCalendar {
            for event in orphanedICloudMirrorEvents {
                if deleteFromICloudSyncCalendarOnly(event, calendar: calendar) {
                    deleted += 1
                }
            }
        }
        orphanedICloudMirrorEvents = []

        if let calendarId = googleSyncCalendarId {
            for orphan in orphanedGoogleEvents {
                do {
                    try await deleteFromGoogleSyncCalendarOnly(eventId: orphan.id, calendarId: calendarId)
                    deleted += 1
                } catch {
                    logError("Failed to delete orphaned Google event: \(error)")
                }
            }
        }
        orphanedGoogleEvents = []

        return deleted
    }

    /// Move orphaned events to the user's primary calendars
    func moveOrphanedEventsToCalendar() async -> Int {
        var moved = 0

        let activeCalendars = activeICloudCalendars()
        if let targetCalendar = activeCalendars.first {
            logInfo("[Move] Moving \(orphanedICloudMirrorEvents.count) iCloud orphans to '\(targetCalendar.title)'")

            for event in orphanedICloudMirrorEvents {
                logDebug("[Move] Moving '\(event.title ?? "untitled")'...")
                event.calendar = targetCalendar
                do {
                    try calendarStore.save(event, commit: true)
                    moved += 1
                    logDebug("[Move] Successfully moved '\(event.title ?? "untitled")' to '\(targetCalendar.title)'")
                } catch {
                    logError("[Move] Failed to move event '\(event.title ?? "untitled")': \(error)")
                }
            }
            orphanedICloudMirrorEvents = []
        }

        if let sourceCalendarId = googleSyncCalendarId,
           let primaryCalendar = googleCalendars.first(where: { $0.primary == true }) {
            guard sourceCalendarId == googleSyncCalendarId else {
                logWarning("[Move] SAFETY: Refusing to move from non-sync calendar")
                return moved
            }

            logInfo("[Move] Moving \(orphanedGoogleEvents.count) Google orphans from '\(googleSyncCalendarName)' to '\(primaryCalendar.summary)'")

            for orphan in orphanedGoogleEvents {
                logDebug("[Move] Moving '\(orphan.title)'...")
                do {
                    _ = try await googleAPI.moveEvent(
                        fromCalendarId: sourceCalendarId,
                        eventId: orphan.id,
                        toCalendarId: primaryCalendar.id
                    )
                    moved += 1
                    logDebug("[Move] Successfully moved '\(orphan.title)' to '\(primaryCalendar.summary)'")
                } catch {
                    logError("[Move] Failed to move Google event '\(orphan.title)': \(error)")
                }
            }
            orphanedGoogleEvents = []
        }

        return moved
    }

    // MARK: - Helpers

    private func activeICloudCalendars() -> [any CalendarProtocol] {
        if syncAllICloudCalendars {
            return calendarStore.calendars().filter(isSelectableICloudCalendar(_:))
        }

        let selectedIds = Set(selectedICloudCalendarIds)
        return calendarStore.calendars().filter { selectedIds.contains($0.calendarIdentifier) }
    }

    private func isSelectableICloudCalendar(_ calendar: any CalendarProtocol) -> Bool {
        guard isICloudSource(calendar.source) else { return false }
        return calendar.title != icloudSyncCalendarName
    }

    private func isICloudSource(_ source: (any CalendarSourceProtocol)?) -> Bool {
        guard let source else { return false }
        return source.sourceType == .calDAV &&
            (source.title.lowercased().contains("icloud") ||
             source.sourceIdentifier.lowercased().contains("icloud") ||
             source.title == "iCloud")
    }

    private func upsertManagedSyncRecord(
        direction: ManagedSyncDirection,
        sourceCalendarId: String,
        sourceEventId: String,
        mirrorEventId: String
    ) {
        syncedEvents.managedSyncRecords.removeAll {
            $0.direction == direction &&
                ($0.sourceEventId == sourceEventId || $0.mirrorEventId == mirrorEventId)
        }
        syncedEvents.managedSyncRecords.append(
            ManagedSyncRecord(
                direction: direction,
                sourceCalendarId: sourceCalendarId,
                sourceEventId: sourceEventId,
                mirrorEventId: mirrorEventId
            )
        )
    }
}

struct SyncResult {
    var icloudToGoogle: Int = 0
    var googleToICloud: Int = 0
    var deletedFromICloud: Int = 0
    var deletedFromGoogle: Int = 0
}

enum SyncError: LocalizedError {
    case notConfigured
    case invalidEvent
    case noDestinationCalendar

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Please configure both iCloud and Google calendars"
        case .invalidEvent:
            return "Event has no start date"
        case .noDestinationCalendar:
            return "Could not create or find 'Google' calendar in iCloud"
        }
    }
}
