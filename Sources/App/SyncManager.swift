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
    struct OrphanDeletionProgress {
        let processed: Int
        let deleted: Int
        let total: Int
        let phase: String
        let currentTitle: String?
    }

    private struct GoogleSourceEvent {
        var sourceCalendarId: String
        var event: GoogleCalendarAPI.Event
    }

    private struct SyncContext {
        var icloudCalendars: [any CalendarProtocol]
        var activeGoogleCalendarIds: [String]
        var icloudDestination: any CalendarProtocol
        var googleDestinationId: String
        var startDate: Date
        var endDate: Date
    }

    // Sync window configuration
    private static let syncWindowPastYears = -1
    private static let syncWindowFutureYears = 2

    /// Extra padding applied when listing the app-managed SYNC calendars
    /// (never the source calendars — the unpadded window stays the single
    /// definition of which source events *should* have mirrors).
    ///
    /// Why this exists: all-day events are stored as bare dates, and each
    /// side resolves a bare date to an instant in a DIFFERENT timezone when
    /// filtering by the window — EventKit uses the Mac's local timezone,
    /// while the Google API uses the sync calendar's own timezone (UTC for
    /// calendars this app creates). Because the window edges move with
    /// "now", there is a daily stretch of up to ~26h (worst-case spread
    /// between UTC-12 and UTC+14, plus DST shifts) where an all-day source
    /// occurrence is inside the window but its mirror is NOT returned by the
    /// sync-calendar listing, or vice versa. Concretely observed failure
    /// modes without padding, both driven by recurring all-day events whose
    /// series straddles the future edge:
    ///   - future edge: the mirror created for a newly-in-window occurrence
    ///     wasn't returned by the next listing, so every sync concluded the
    ///     mirror was gone and created another copy — duplicating the
    ///     fortnightly all-day rent event once per 5-minute sync for the
    ///     first ~10 hours of the day its next occurrence entered the
    ///     window, with the copies surfacing later as orphans.
    ///   - past edge (timezones on the other side of the calendar's zone):
    ///     the mirror drops out of the listing while its source is still in
    ///     the window, causing the same duplicate-creation, and the stale
    ///     copies fall permanently outside every future listing.
    /// Padding only the mirror listings closes the gap: existence checks,
    /// stale-mirror cleanup, and orphan detection all see edge mirrors that
    /// the unpadded window might hide. Two days comfortably exceeds the
    /// worst-case disagreement.
    private static let syncCalendarListingPaddingDays = 2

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
    private(set) var googleAuthNeedsReconnect: Bool = false
    private(set) var lastSuccessfulSyncAt: Date?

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
    var onOrphanDeletionProgress: ((OrphanDeletionProgress) -> Void)?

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

        // GoogleAuthManager deletes stored tokens when Google reports
        // invalid_grant, and the reconnect flag itself is in-memory only. A
        // known Google sync calendar with no tokens therefore means a revoked
        // grant from a previous run, not a fresh install.
        if !self.googleAuth.isAuthenticated && googleSyncCalendarId != nil {
            markGoogleAuthNeedsReconnect()
        }
    }

    /// True once Google has been connected at least once.
    var wasGoogleEverConnected: Bool {
        googleSyncCalendarId != nil
    }

    // MARK: - Configuration State

    var hasGoogleAuth: Bool {
        googleAuth.isAuthenticated && !googleAuthNeedsReconnect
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

    enum GoogleAuthenticationResult: Equatable {
        case success
        /// Google couldn't be reached (e.g. offline). Stored credentials are
        /// intact — retry when the network is back.
        case networkUnavailable
        /// The stored grant was rejected; the user must redo the OAuth flow.
        case needsReconnect
        /// The OAuth flow didn't complete (cancelled or credentials missing).
        case failed
    }

    func authenticateGoogle() async -> GoogleAuthenticationResult {
        googleAuthNeedsReconnect = false
        switch await googleAuth.authenticate() {
        case .transientFailure:
            return .networkUnavailable
        case .failed:
            return .failed
        case .success:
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
                return .success
            } catch {
                logError("Failed to get Google calendars: \(error)")
                // A 401 here means a freshly refreshed token was rejected —
                // unlike mid-sync 401s, that is a genuine grant problem.
                if isGoogleAuthError(error) || (error as? HTTPError)?.statusCode == 401 {
                    markGoogleAuthNeedsReconnect()
                    return .needsReconnect
                }
                if isConnectivityFailure(error) {
                    return .networkUnavailable
                }
                return .failed
            }
        }
    }

    func refreshGoogleCalendars() async -> Bool {
        guard googleAuth.isAuthenticated else { return false }
        do {
            googleCalendars = try await googleAPI.listCalendars()
            allGoogleCalendarIds = selectableGoogleCalendars.map(\.id)
            googleAuthNeedsReconnect = false
            return true
        } catch {
            logError("Failed to refresh Google calendars: \(error)")
            handleGoogleAPIError(error)
            return false
        }
    }

    /// Explicitly discard stored Google credentials (user-initiated).
    func resetGoogleAuthentication() {
        googleAuth.resetAuthentication()
        markGoogleAuthNeedsReconnect()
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

        let context: SyncContext
        do {
            context = try await makeSyncContext(
                icloudCalendars: icloudCalendars,
                activeGoogleCalendarIds: activeGoogleCalendars
            )
        } catch {
            return .failure(error)
        }

        logDebug("[Sync] Loaded sync state: \(syncedEvents.managedMirrors.count) managed mirrors")

        var result = SyncResult()
        // Records established this run. Declared outside the do-block so a
        // mid-run failure can still persist them — see the catch below.
        var nextManagedMirrors: [ManagedMirrorRecord] = []

        do {
            let allGoogleSourceEvents = try await loadGoogleSourceEvents(
                calendarIds: context.activeGoogleCalendarIds,
                from: context.startDate,
                to: context.endDate
            )
            let allGoogleEvents = allGoogleSourceEvents.map(\.event)
            logInfo("[Sync] Found \(allGoogleEvents.count) Google events")

            let allICloudEvents = loadICloudSourceEvents(
                calendars: context.icloudCalendars,
                excluding: context.icloudDestination,
                from: context.startDate,
                to: context.endDate
            )
            logInfo("[Sync] Total iCloud events to sync: \(allICloudEvents.count)")
            logICloudEventsByMonth(allICloudEvents)

            let mirrorWindow = paddedSyncCalendarListingWindow(for: context)
            var icloudSyncEvents = getICloudEvents(from: mirrorWindow.start, to: mirrorWindow.end, calendar: context.icloudDestination)
            var googleSyncEvents = try await googleAPI.listEvents(
                calendarId: context.googleDestinationId,
                from: mirrorWindow.start,
                to: mirrorWindow.end
            )

            logDebug("[Sync] Using Google destination calendar: \(googleSyncCalendarName) (\(context.googleDestinationId))")
            // Edge case: keys here are not guaranteed unique, so never build
            // these with Dictionary(uniqueKeysWithValues:) — it traps.
            // EventKit expands a recurring event into occurrences that all
            // share one eventIdentifier, so a recurring event the USER
            // created inside the sync calendar would crash every sync.
            // Google instance ids are unique (singleEvents=true), but a
            // defensive merge is cheap insurance against a crash loop.
            var googleSyncEventsById: [String: GoogleCalendarAPI.Event] = Dictionary(
                googleSyncEvents.compactMap { event in
                    guard let id = event.id else { return nil }
                    return (id, event)
                },
                uniquingKeysWith: { first, _ in first }
            )
            var icloudSyncEventsById: [String: any CalendarEventProtocol] = Dictionary(
                icloudSyncEvents.compactMap { event in
                    guard let id = event.eventIdentifier else { return nil }
                    return (id, event)
                },
                uniquingKeysWith: { first, _ in first }
            )
            // Edge case: a state file written by an older build (or edited by
            // hand) may hold duplicate source keys; last-one-wins beats
            // crashing at launch. A loser's mirror event, if it still exists,
            // is surfaced by the orphan scan rather than silently leaked.
            let existingICloudToGoogle = Dictionary(
                syncedEvents.managedMirrors
                    .filter { $0.direction == .icloudToGoogle }
                    .map { ($0.sourceKey, $0) },
                uniquingKeysWith: { _, last in last }
            )
            let existingGoogleToICloud = Dictionary(
                syncedEvents.managedMirrors
                    .filter { $0.direction == .googleToICloud }
                    .map { ($0.sourceKey, $0) },
                uniquingKeysWith: { _, last in last }
            )
            var desiredICloudToGoogleSourceKeys: Set<String> = []
            var desiredGoogleToICloudSourceKeys: Set<String> = []
            var claimedGoogleMirrorIds: Set<String> = []
            var claimedICloudMirrorIds: Set<String> = []

            for event in allICloudEvents {
                guard let eventSyncKey = SyncKeyUtility.syncKey(eventId: event.eventIdentifier, startDate: event.startDate),
                      let sourceFingerprint = fingerprint(for: event) else {
                    logDebug("[Sync] Skipping iCloud event '\(event.title ?? "untitled")' - no eventIdentifier or startDate")
                    continue
                }
                desiredICloudToGoogleSourceKeys.insert(eventSyncKey)
                logDebug("[Sync] iCloud source key=\(eventSyncKey) fingerprint=\(sourceFingerprint)")

                if let existingRecord = existingICloudToGoogle[eventSyncKey] {
                    let existingMirror = googleSyncEventsById[existingRecord.mirrorEventId]
                    let mirrorFingerprint = existingMirror.flatMap { fingerprint(for: $0) }
                    if existingMirror != nil &&
                        mirrorFingerprint == sourceFingerprint &&
                        !claimedGoogleMirrorIds.contains(existingRecord.mirrorEventId) {
                        logDebug("[Sync] Keeping Google mirror \(existingRecord.mirrorEventId) for key=\(eventSyncKey) fingerprint=\(sourceFingerprint)")
                        nextManagedMirrors.append(existingRecord)
                        claimedGoogleMirrorIds.insert(existingRecord.mirrorEventId)
                        continue
                    }

                    logDebug("[Sync] Google mirror mismatch for key=\(eventSyncKey) recordFingerprint=\(existingRecord.fingerprint) mirrorFingerprint=\(mirrorFingerprint ?? "nil") sourceFingerprint=\(sourceFingerprint)")

                    if existingMirror != nil {
                        do {
                            try await deleteFromGoogleSyncCalendarOnly(eventId: existingRecord.mirrorEventId, calendarId: context.googleDestinationId)
                            googleSyncEvents.removeAll { $0.id == existingRecord.mirrorEventId }
                            googleSyncEventsById.removeValue(forKey: existingRecord.mirrorEventId)
                            result.deletedFromGoogle += 1
                        } catch {
                            logError("Failed to delete stale Google mirror: \(error)")
                            continue
                        }
                    }
                }

                if let adoptedMirrorId = matchingGoogleMirrorId(
                    forFingerprint: sourceFingerprint,
                    googleSyncEventsById: googleSyncEventsById,
                    claimedMirrorIds: claimedGoogleMirrorIds
                ) {
                    logDebug("[Sync] Adopting Google mirror \(adoptedMirrorId) for key=\(eventSyncKey) fingerprint=\(sourceFingerprint)")
                    nextManagedMirrors.append(
                        ManagedMirrorRecord(
                            direction: .icloudToGoogle,
                            sourceKey: eventSyncKey,
                            mirrorEventId: adoptedMirrorId,
                            fingerprint: sourceFingerprint
                        )
                    )
                    claimedGoogleMirrorIds.insert(adoptedMirrorId)
                    continue
                }

                if eventExistsInGoogle(event, googleEvents: allGoogleEvents) {
                    logDebug("[Sync] Skipping '\(event.title ?? "untitled")' - similar event exists in Google")
                    continue
                }

                logDebug("[Sync] Creating '\(event.title ?? "untitled")' in Google (calendar: \(googleSyncCalendarName))...")
                do {
                    let googleEvent = try await createGoogleEventInSyncCalendar(from: event, calendarId: context.googleDestinationId)
                    if let gid = googleEvent.id {
                        let record = ManagedMirrorRecord(
                            direction: .icloudToGoogle,
                            sourceKey: eventSyncKey,
                            mirrorEventId: gid,
                            fingerprint: sourceFingerprint
                        )
                        nextManagedMirrors.append(record)
                        claimedGoogleMirrorIds.insert(gid)
                        googleSyncEvents.append(googleEvent)
                        googleSyncEventsById[gid] = googleEvent
                        result.icloudToGoogle += 1
                        logDebug("[Sync] Created '\(event.title ?? "untitled")' -> Google ID: \(gid) fingerprint=\(sourceFingerprint)")
                    } else {
                        logWarning("[Sync] Created '\(event.title ?? "untitled")' but got no Google event ID!")
                    }
                } catch {
                    logError("[Sync] Failed to create '\(event.title ?? "untitled")': \(error)")
                }
            }

            for record in syncedEvents.managedMirrors where record.direction == .icloudToGoogle {
                guard !desiredICloudToGoogleSourceKeys.contains(record.sourceKey) else { continue }
                guard !claimedGoogleMirrorIds.contains(record.mirrorEventId) else { continue }
                if googleSyncEventsById[record.mirrorEventId] != nil {
                    do {
                        try await deleteFromGoogleSyncCalendarOnly(eventId: record.mirrorEventId, calendarId: context.googleDestinationId)
                        googleSyncEvents.removeAll { $0.id == record.mirrorEventId }
                        googleSyncEventsById.removeValue(forKey: record.mirrorEventId)
                        result.deletedFromGoogle += 1
                    } catch {
                        logError("Failed to delete Google event: \(error)")
                    }
                }
            }

            for sourceEvent in allGoogleSourceEvents {
                let event = sourceEvent.event
                guard let eventId = event.id, event.status != "cancelled" else { continue }
                let sourceKey = googleSourceKey(calendarId: sourceEvent.sourceCalendarId, eventId: eventId)
                guard let sourceFingerprint = fingerprint(for: event) else { continue }
                desiredGoogleToICloudSourceKeys.insert(sourceKey)
                logDebug("[Sync] Google source key=\(sourceKey) fingerprint=\(sourceFingerprint)")

                if let existingRecord = existingGoogleToICloud[sourceKey] {
                    let existingMirror = icloudSyncEventsById[existingRecord.mirrorEventId]
                    let mirrorFingerprint = existingMirror.flatMap { fingerprint(for: $0) }
                    if existingMirror != nil &&
                        mirrorFingerprint == sourceFingerprint &&
                        !claimedICloudMirrorIds.contains(existingRecord.mirrorEventId) {
                        logDebug("[Sync] Keeping iCloud mirror \(existingRecord.mirrorEventId) for key=\(sourceKey) fingerprint=\(sourceFingerprint)")
                        nextManagedMirrors.append(existingRecord)
                        claimedICloudMirrorIds.insert(existingRecord.mirrorEventId)
                        continue
                    }

                    logDebug("[Sync] iCloud mirror mismatch for key=\(sourceKey) recordFingerprint=\(existingRecord.fingerprint) mirrorFingerprint=\(mirrorFingerprint ?? "nil") sourceFingerprint=\(sourceFingerprint)")

                    if let existingMirror {
                        if deleteFromICloudSyncCalendarOnly(existingMirror, calendar: context.icloudDestination) {
                            icloudSyncEvents.removeAll { $0.eventIdentifier == existingRecord.mirrorEventId }
                            icloudSyncEventsById.removeValue(forKey: existingRecord.mirrorEventId)
                            result.deletedFromICloud += 1
                        } else {
                            logError("Failed to delete stale iCloud mirror '\(existingRecord.mirrorEventId)'")
                            continue
                        }
                    }
                }

                if let adoptedMirrorId = matchingICloudMirrorId(
                    forFingerprint: sourceFingerprint,
                    icloudSyncEventsById: icloudSyncEventsById,
                    claimedMirrorIds: claimedICloudMirrorIds
                ) {
                    logDebug("[Sync] Adopting iCloud mirror \(adoptedMirrorId) for key=\(sourceKey) fingerprint=\(sourceFingerprint)")
                    nextManagedMirrors.append(
                        ManagedMirrorRecord(
                            direction: .googleToICloud,
                            sourceKey: sourceKey,
                            mirrorEventId: adoptedMirrorId,
                            fingerprint: sourceFingerprint
                        )
                    )
                    claimedICloudMirrorIds.insert(adoptedMirrorId)
                    continue
                }

                if eventExistsInICloud(event, icloudEvents: allICloudEvents) {
                    continue
                }

                if let icloudEvent = createICloudEventInSyncCalendar(from: event, calendar: context.icloudDestination),
                   let icloudEventId = icloudEvent.eventIdentifier {
                    let record = ManagedMirrorRecord(
                        direction: .googleToICloud,
                        sourceKey: sourceKey,
                        mirrorEventId: icloudEventId,
                        fingerprint: sourceFingerprint
                    )
                    nextManagedMirrors.append(record)
                    claimedICloudMirrorIds.insert(icloudEventId)
                    icloudSyncEvents.append(icloudEvent)
                    icloudSyncEventsById[icloudEventId] = icloudEvent
                    result.googleToICloud += 1
                    logDebug("[Sync] Created iCloud mirror \(icloudEventId) for key=\(sourceKey) fingerprint=\(sourceFingerprint)")
                }
            }

            for record in syncedEvents.managedMirrors where record.direction == .googleToICloud {
                guard !desiredGoogleToICloudSourceKeys.contains(record.sourceKey) else { continue }
                guard !claimedICloudMirrorIds.contains(record.mirrorEventId) else { continue }
                if let existingMirror = icloudSyncEventsById[record.mirrorEventId] {
                    if deleteFromICloudSyncCalendarOnly(existingMirror, calendar: context.icloudDestination) {
                        icloudSyncEvents.removeAll { $0.eventIdentifier == record.mirrorEventId }
                        icloudSyncEventsById.removeValue(forKey: record.mirrorEventId)
                        result.deletedFromICloud += 1
                    }
                }
            }

            syncedEvents.managedMirrors = nextManagedMirrors

            googleSyncEvents = try await googleAPI.listEvents(
                calendarId: context.googleDestinationId,
                from: mirrorWindow.start,
                to: mirrorWindow.end
            )
            let managedGoogleMirrorIds = Set(
                syncedEvents.managedMirrors
                    .filter { $0.direction == .icloudToGoogle }
                    .map(\.mirrorEventId)
            )
            orphanedGoogleEvents = SyncEventAnalysis.findOrphanedGoogleEvents(
                googleSyncEvents: googleSyncEvents,
                managedMirrorIds: managedGoogleMirrorIds,
                syncState: syncedEvents
            )
            for orphan in orphanedGoogleEvents {
                logDebug("[Sync] Found orphaned event '\(orphan.title)' in iCloud Sync calendar")
            }

            icloudSyncEvents = getICloudEvents(
                from: mirrorWindow.start,
                to: mirrorWindow.end,
                calendar: context.icloudDestination
            )
            let managedICloudMirrorIds = Set(
                syncedEvents.managedMirrors
                    .filter { $0.direction == .googleToICloud }
                    .map(\.mirrorEventId)
            )
            orphanedICloudMirrorEvents = SyncEventAnalysis.findOrphanedICloudEvents(
                iCloudSyncEvents: icloudSyncEvents,
                managedMirrorIds: managedICloudMirrorIds,
                syncState: syncedEvents
            )
            for event in orphanedICloudMirrorEvents {
                logDebug("[Sync] Found orphaned event '\(event.title ?? "untitled")' in Google Sync calendar")
            }

            saveSyncState()
            logDebug("[Sync] Saved sync state (\(syncedEvents.managedMirrors.count) managed mirrors)")
            lastSuccessfulSyncAt = Date()
            saveSettings()
            logInfo("[Sync] Complete: \(result.icloudToGoogle) to Google, \(result.googleToICloud) to iCloud, \(result.deletedFromGoogle) deleted from Google, \(result.deletedFromICloud) deleted from iCloud")
            return .success(result)
        } catch {
            logError("[Sync] Error: \(error)")
            // Edge case: the run can die (network drop, expired token) AFTER
            // mirrors were already created server-side. Bailing without
            // recording them leaves those mirrors unowned — the next run
            // can't match them to a record, creates duplicates, and the
            // abandoned copies eventually surface as orphans. Fold whatever
            // ownership this run established into the saved state before
            // returning.
            mergePartialMirrorProgress(nextManagedMirrors)
            handleGoogleAPIError(error)
            return .failure(error)
        }
    }

    /// Merges mirror records established by an aborted sync run into the
    /// persisted state, without the pruning that only a completed run may do.
    private func mergePartialMirrorProgress(_ partialRecords: [ManagedMirrorRecord]) {
        guard !partialRecords.isEmpty else { return }

        // A record from this run supersedes the old record for the same
        // source occurrence (e.g. a mismatched mirror was deleted and
        // recreated before the failure) and any old record pointing at a
        // mirror this run re-claimed (adoption). All other old records are
        // kept: they cover source events the aborted run never reached, and
        // deciding they are stale is only safe after a full pass. Keying by
        // (direction, sourceKey) also keeps that pair unique, which the
        // reconciliation's record lookup relies on.
        func mirrorKey(_ record: ManagedMirrorRecord) -> String {
            "\(record.direction.rawValue)|\(record.mirrorEventId)"
        }
        func sourceKey(_ record: ManagedMirrorRecord) -> String {
            "\(record.direction.rawValue)|\(record.sourceKey)"
        }

        let claimedMirrors = Set(partialRecords.map(mirrorKey))
        var merged = syncedEvents.managedMirrors.filter { !claimedMirrors.contains(mirrorKey($0)) }
        let supersededSources = Set(partialRecords.map(sourceKey))
        merged.removeAll { supersededSources.contains(sourceKey($0)) }
        merged.append(contentsOf: partialRecords)

        syncedEvents.managedMirrors = merged
        saveSyncState()
        logInfo("[Sync] Saved partial sync state after failure (\(merged.count) managed mirrors)")
    }

    /// Flags that the user must re-run the OAuth flow. Deliberately does NOT
    /// touch stored tokens or the calendar configuration: GoogleAuthManager
    /// clears tokens itself when Google reports invalid_grant, and the
    /// selected/known calendar lists must survive a reconnect (they are
    /// persisted in settings, and clearing them here would be saved to disk by
    /// any later saveSettings, turning an auth problem into a bogus
    /// "not configured" state after restart).
    private func markGoogleAuthNeedsReconnect() {
        googleAuthNeedsReconnect = true
    }

    /// True when Google couldn't be reached at all, as opposed to Google
    /// answering with an error. Not being able to connect is expected (asleep,
    /// offline) and is retried silently; a response that rejects the request
    /// is a real failure.
    func isConnectivityFailure(_ error: Error) -> Bool {
        if let apiError = error as? GoogleCalendarAPI.APIError, case .tokenRefreshFailed = apiError {
            return true
        }
        return RetryUtility.isConnectivityError(error)
    }

    private func isGoogleAuthError(_ error: Error) -> Bool {
        // .tokenRefreshFailed is transient (e.g. offline) and intentionally
        // not matched here. A bare 401 is also not matched: it only proves the
        // access token is stale, and handleGoogleAPIError deals with it by
        // forcing a refresh on the next attempt. If the refresh token is truly
        // revoked, that refresh fails with invalid_grant and surfaces here as
        // .notAuthenticated.
        if let apiError = error as? GoogleCalendarAPI.APIError, case .notAuthenticated = apiError {
            return true
        }

        if let httpError = error as? HTTPError,
           httpError.statusCode == 400, httpError.message.contains("invalid_grant") {
            return true
        }

        return false
    }

    /// Classify a Google API failure: revoked auth flips the reconnect flag;
    /// a bare 401 just discards the cached access token so the next attempt
    /// refreshes it.
    private func handleGoogleAPIError(_ error: Error) {
        if isGoogleAuthError(error) {
            markGoogleAuthNeedsReconnect()
        } else if let httpError = error as? HTTPError, httpError.statusCode == 401 {
            googleAuth.invalidateAccessToken()
        }
    }

    private func makeSyncContext(
        icloudCalendars: [any CalendarProtocol],
        activeGoogleCalendarIds: [String]
    ) async throws -> SyncContext {
        if icloudSyncCalendar == nil {
            await MainActor.run {
                icloudSyncCalendar = findOrCreateICloudSyncCalendar()
            }
        }
        guard let icloudDestination = icloudSyncCalendar else {
            throw SyncError.noDestinationCalendar
        }

        if googleSyncCalendarId == nil {
            do {
                googleSyncCalendarId = try await findOrCreateGoogleSyncCalendar()
            } catch {
                logError("[Sync] Failed to create Google sync calendar: \(error)")
                throw error
            }
        }
        guard let googleDestinationId = googleSyncCalendarId else {
            throw SyncError.noDestinationCalendar
        }

        let now = Date()
        let startDate = Calendar.current.date(byAdding: .year, value: Self.syncWindowPastYears, to: now)!
        let endDate = Calendar.current.date(byAdding: .year, value: Self.syncWindowFutureYears, to: now)!

        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        logDebug("[Sync] Date range: \(dateFormatter.string(from: startDate)) to \(dateFormatter.string(from: endDate))")

        return SyncContext(
            icloudCalendars: icloudCalendars,
            activeGoogleCalendarIds: activeGoogleCalendarIds,
            icloudDestination: icloudDestination,
            googleDestinationId: googleDestinationId,
            startDate: startDate,
            endDate: endDate
        )
    }

    /// Window used when listing the app-managed SYNC calendars. Wider than
    /// the sync window itself — see syncCalendarListingPaddingDays for why.
    /// Note: EventKit predicates silently truncate spans over 4 years; the
    /// 3-year window plus 4 days of padding stays well under that.
    private func paddedSyncCalendarListingWindow(for context: SyncContext) -> (start: Date, end: Date) {
        let pad = Self.syncCalendarListingPaddingDays
        let start = Calendar.current.date(byAdding: .day, value: -pad, to: context.startDate) ?? context.startDate
        let end = Calendar.current.date(byAdding: .day, value: pad, to: context.endDate) ?? context.endDate
        return (start, end)
    }

    private func loadGoogleSourceEvents(
        calendarIds: [String],
        from startDate: Date,
        to endDate: Date
    ) async throws -> [GoogleSourceEvent] {
        var allGoogleSourceEvents: [GoogleSourceEvent] = []
        for calendarId in calendarIds {
            let events = try await googleAPI.listEvents(calendarId: calendarId, from: startDate, to: endDate)
            allGoogleSourceEvents.append(contentsOf: events.map {
                GoogleSourceEvent(sourceCalendarId: calendarId, event: $0)
            })
        }
        return allGoogleSourceEvents
    }

    private func loadICloudSourceEvents(
        calendars: [any CalendarProtocol],
        excluding destinationCalendar: any CalendarProtocol,
        from startDate: Date,
        to endDate: Date
    ) -> [any CalendarEventProtocol] {
        var allICloudEvents: [any CalendarEventProtocol] = []
        for calendar in calendars where calendar.calendarIdentifier != destinationCalendar.calendarIdentifier {
            let events = getICloudEvents(from: startDate, to: endDate, calendar: calendar)
            logDebug("[Sync] Found \(events.count) events in iCloud calendar '\(calendar.title)'")
            allICloudEvents.append(contentsOf: events)
        }
        return allICloudEvents
    }

    private func logICloudEventsByMonth(_ events: [any CalendarEventProtocol]) {
        var eventsByMonth: [String: Int] = [:]
        let monthFormatter = DateFormatter()
        monthFormatter.dateFormat = "MMM yyyy"

        for event in events {
            guard let start = event.startDate else { continue }
            let key = monthFormatter.string(from: start)
            eventsByMonth[key, default: 0] += 1
        }

        let sortedMonths = eventsByMonth.sorted { $0.key < $1.key }
        logDebug("[Sync] iCloud events by month: \(sortedMonths.map { "\($0.key): \($0.value)" }.joined(separator: ", "))")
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
        SyncEventAnalysis.containsMatch(for: googleEvent, in: icloudEvents)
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

        let start: GoogleCalendarAPI.EventDateTime
        let end: GoogleCalendarAPI.EventDateTime

        if icloudEvent.isAllDay {
            start = GoogleCalendarAPI.EventDateTime(date: normalizedDayString(for: startDate))
            let adjustedEndDate = Calendar.current.date(byAdding: .day, value: 1, to: endDate) ?? endDate
            end = GoogleCalendarAPI.EventDateTime(date: normalizedDayString(for: adjustedEndDate))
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
        SyncEventAnalysis.containsMatch(for: icloudEvent, in: googleEvents)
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
        lastSuccessfulSyncAt = settings.lastSuccessfulSyncAt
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
        settings.lastSuccessfulSyncAt = lastSuccessfulSyncAt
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
        let total = orphanedICloudMirrorEvents.count + orphanedGoogleEvents.count
        var deleted = 0
        logInfo("[Orphans] Delete requested: \(orphanedICloudMirrorEvents.count) iCloud, \(orphanedGoogleEvents.count) Google")
        onOrphanDeletionProgress?(OrphanDeletionProgress(
            processed: 0,
            deleted: 0,
            total: total,
            phase: "Starting orphan deletion",
            currentTitle: nil
        ))
        var processed = 0

        if let calendar = icloudSyncCalendar {
            logDebug("[Orphans] Deleting iCloud orphans from calendar '\(calendar.title)' (\(calendar.calendarIdentifier))")
            var remainingICloudOrphans: [any CalendarEventProtocol] = []
            for event in orphanedICloudMirrorEvents {
                let eventId = event.eventIdentifier ?? "unknown"
                let title = event.title ?? "untitled"
                onOrphanDeletionProgress?(OrphanDeletionProgress(
                    processed: processed,
                    deleted: deleted,
                    total: total,
                    phase: "Deleting from Google Sync",
                    currentTitle: title
                ))
                logDebug("[Orphans] Attempting iCloud orphan delete id=\(eventId) title='\(title)'")
                if deleteFromICloudSyncCalendarOnly(event, calendar: calendar) {
                    deleted += 1
                    logDebug("[Orphans] Deleted iCloud orphan id=\(eventId)")
                } else {
                    logWarning("[Orphans] Failed to delete iCloud orphan id=\(eventId); keeping it orphaned")
                    remainingICloudOrphans.append(event)
                }
                processed += 1
                onOrphanDeletionProgress?(OrphanDeletionProgress(
                    processed: processed,
                    deleted: deleted,
                    total: total,
                    phase: "Deleting from Google Sync",
                    currentTitle: title
                ))
            }
            orphanedICloudMirrorEvents = remainingICloudOrphans
        } else if !orphanedICloudMirrorEvents.isEmpty {
            logWarning("[Orphans] Cannot delete iCloud orphans because sync calendar is unavailable")
        }

        if let calendarId = googleSyncCalendarId {
            logDebug("[Orphans] Deleting Google orphans from sync calendar id=\(calendarId)")
            var remainingGoogleOrphans: [(id: String, title: String)] = []
            for orphan in orphanedGoogleEvents {
                onOrphanDeletionProgress?(OrphanDeletionProgress(
                    processed: processed,
                    deleted: deleted,
                    total: total,
                    phase: "Deleting from iCloud Sync",
                    currentTitle: orphan.title
                ))
                do {
                    logDebug("[Orphans] Attempting Google orphan delete id=\(orphan.id) title='\(orphan.title)'")
                    try await deleteFromGoogleSyncCalendarOnly(eventId: orphan.id, calendarId: calendarId)
                    deleted += 1
                    logDebug("[Orphans] Deleted Google orphan id=\(orphan.id)")
                } catch {
                    logError("Failed to delete orphaned Google event: \(error)")
                    remainingGoogleOrphans.append(orphan)
                }
                processed += 1
                onOrphanDeletionProgress?(OrphanDeletionProgress(
                    processed: processed,
                    deleted: deleted,
                    total: total,
                    phase: "Deleting from iCloud Sync",
                    currentTitle: orphan.title
                ))
            }
            orphanedGoogleEvents = remainingGoogleOrphans
        } else if !orphanedGoogleEvents.isEmpty {
            logWarning("[Orphans] Cannot delete Google orphans because Google sync calendar ID is unavailable")
        }

        logInfo("[Orphans] Delete complete: deleted=\(deleted), remaining iCloud=\(orphanedICloudMirrorEvents.count), remaining Google=\(orphanedGoogleEvents.count)")
        onOrphanDeletionProgress?(OrphanDeletionProgress(
            processed: total,
            deleted: deleted,
            total: total,
            phase: "Finished orphan deletion",
            currentTitle: nil
        ))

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

    private func googleSourceKey(calendarId: String, eventId: String) -> String {
        "\(calendarId)::\(eventId)"
    }

    private func matchingGoogleMirrorId(
        forFingerprint fingerprint: String,
        googleSyncEventsById: [String: GoogleCalendarAPI.Event],
        claimedMirrorIds: Set<String>
    ) -> String? {
        for (eventId, event) in googleSyncEventsById where !claimedMirrorIds.contains(eventId) {
            if self.fingerprint(for: event) == fingerprint {
                return eventId
            }
        }
        return nil
    }

    private func matchingICloudMirrorId(
        forFingerprint fingerprint: String,
        icloudSyncEventsById: [String: any CalendarEventProtocol],
        claimedMirrorIds: Set<String>
    ) -> String? {
        for (eventId, event) in icloudSyncEventsById where !claimedMirrorIds.contains(eventId) {
            if self.fingerprint(for: event) == fingerprint {
                return eventId
            }
        }
        return nil
    }

    private func fingerprint(for event: any CalendarEventProtocol) -> String? {
        guard let startDate = event.startDate, let endDate = event.endDate else { return nil }
        let title = event.title ?? ""
        if event.isAllDay {
            return "\(title)|\(normalizedDayString(for: startDate))|\(normalizedDayString(for: endDate))|1"
        }
        return "\(title)|\(Int(startDate.timeIntervalSince1970))|\(Int(endDate.timeIntervalSince1970))|0"
    }

    private func fingerprint(for event: GoogleCalendarAPI.Event) -> String? {
        guard let startDate = SyncEventAnalysis.googleEventStartDate(event),
              let endDate = googleEventEndDate(event) else {
            return nil
        }
        let title = event.summary ?? ""
        let isAllDay = event.start?.date != nil
        if isAllDay {
            return "\(title)|\(normalizedDayString(for: startDate))|\(normalizedDayString(for: endDate))|1"
        }
        return "\(title)|\(Int(startDate.timeIntervalSince1970))|\(Int(endDate.timeIntervalSince1970))|0"
    }

    private func googleEventEndDate(_ event: GoogleCalendarAPI.Event) -> Date? {
        if let dateTime = event.end?.dateTime {
            return DateUtilities.parseISO8601(dateTime)
        }
        if let date = event.end?.date, let parsed = DateUtilities.parseDate(date) {
            return Calendar.current.date(byAdding: .day, value: -1, to: parsed) ?? parsed
        }
        return nil
    }

    private func normalizedDayString(for date: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        guard
            let year = components.year,
            let month = components.month,
            let day = components.day
        else {
            return "invalid-day"
        }
        return String(format: "%04d-%02d-%02d", year, month, day)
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
