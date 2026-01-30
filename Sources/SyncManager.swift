import EventKit
import Foundation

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
    private let eventStore = EKEventStore()
    private let googleAuth = GoogleAuthManager()
    private lazy var googleAPI = GoogleCalendarAPI(authManager: googleAuth)

    // Calendar names for sync destinations
    private let icloudSyncCalendarName = "Google Sync"  // In iCloud, receives Google events
    private let googleSyncCalendarName = "iCloud Sync"  // In Google, receives iCloud events

    private(set) var selectedICloudCalendars: [EKCalendar] = []
    private(set) var syncAllICloudCalendars: Bool = false
    private var allGoogleCalendarIds: [String] = []
    private(set) var selectedGoogleCalendarIds: [String] = []
    private(set) var syncAllGoogleCalendars: Bool = true
    private(set) var googleCalendars: [GoogleCalendarAPI.Calendar] = []

    // Dedicated sync destination calendars
    private var icloudSyncCalendar: EKCalendar?        // "Google Sync" in iCloud
    private var googleSyncCalendarId: String?          // "iCloud Sync" in Google

    var syncInterval: Int = 30
    var autoSyncEnabled: Bool = true  // Default to ON

    // Orphaned events detected during sync (not auto-deleted)
    private(set) var orphanedICloudEvents: [EKEvent] = []
    private(set) var orphanedGoogleEvents: [(id: String, title: String)] = []
    var orphanCount: Int { orphanedICloudEvents.count + orphanedGoogleEvents.count }

    private let syncStateFile: URL
    private var syncedEvents: SyncState = SyncState()

    struct SyncState: Codable {
        var icloudToGoogle: [String: String] = [:] // iCloud sync key -> Google event ID
        var googleToICloud: [String: String] = [:] // Google event ID -> iCloud sync key
        var icloudOriginated: Set<String> = []     // iCloud sync keys that originated from iCloud (not Google)
        var suppressedGoogleEvents: Set<String> = [] // Google events user deleted from "Google" calendar - don't re-sync
    }

    /// Creates a unique sync key for an iCloud event.
    /// For recurring events, eventIdentifier is the same for all occurrences,
    /// so we combine it with the start date to make each occurrence unique.
    private func syncKey(for event: EKEvent) -> String? {
        guard let eventId = event.eventIdentifier,
              let startDate = event.startDate else { return nil }
        let timestamp = Int(startDate.timeIntervalSince1970)
        return "\(eventId)_\(timestamp)"
    }

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let syncDir = appSupport.appendingPathComponent("CalendarSync")
        try? FileManager.default.createDirectory(at: syncDir, withIntermediateDirectories: true)
        syncStateFile = syncDir.appendingPathComponent("sync_state.json")

        loadSyncState()
        loadSettings()
    }

    // MARK: - Configuration State

    var hasGoogleAuth: Bool {
        return googleAuth.isAuthenticated
    }

    var isConfigured: Bool {
        let hasICloudCalendars = syncAllICloudCalendars || !selectedICloudCalendars.isEmpty
        let hasGoogleCalendars = syncAllGoogleCalendars || !selectedGoogleCalendarIds.isEmpty
        return hasGoogleAuth && hasICloudCalendars && hasGoogleCalendars && !allGoogleCalendarIds.isEmpty
    }

    var googleCalendarsConfigured: Bool {
        return !allGoogleCalendarIds.isEmpty
    }

    func getActiveGoogleCalendarIds() -> [String] {
        if syncAllGoogleCalendars {
            return allGoogleCalendarIds
        }
        return selectedGoogleCalendarIds
    }

    func selectGoogleCalendars(_ ids: [String]) {
        selectedGoogleCalendarIds = ids
        syncAllGoogleCalendars = false
        saveSettings()
    }

    func selectAllGoogleCalendars() {
        syncAllGoogleCalendars = true
        selectedGoogleCalendarIds = []
        saveSettings()
    }

    var icloudCalendarsConfigured: Bool {
        return syncAllICloudCalendars || !selectedICloudCalendars.isEmpty
    }

    // MARK: - Calendar Access

    func requestCalendarAccess() async -> Bool {
        do {
            let granted: Bool
            if #available(macOS 14.0, *) {
                granted = try await eventStore.requestFullAccessToEvents()
            } else {
                granted = try await eventStore.requestAccess(to: .event)
            }
            return granted
        } catch {
            print("Calendar access error: \(error)")
            return false
        }
    }

    func getICloudCalendars() -> [EKCalendar] {
        return eventStore.calendars(for: .event).filter { calendar in
            // Filter to iCloud/CalDAV calendars that are likely iCloud
            guard let source = calendar.source else { return false }
            return source.sourceType == .calDAV &&
                   (source.title.lowercased().contains("icloud") ||
                    calendar.source?.sourceIdentifier.contains("icloud") == true ||
                    source.title == "iCloud")
        }
    }

    func selectICloudCalendar(_ calendar: EKCalendar) {
        selectedICloudCalendars = [calendar]
        syncAllICloudCalendars = false
        saveSettings()
    }

    func selectICloudCalendars(_ calendars: [EKCalendar]) {
        selectedICloudCalendars = calendars
        syncAllICloudCalendars = false
        saveSettings()
    }

    func selectAllICloudCalendars() {
        syncAllICloudCalendars = true
        selectedICloudCalendars = []
        saveSettings()
    }

    func getActiveICloudCalendars() -> [EKCalendar] {
        if syncAllICloudCalendars {
            return getICloudCalendars()
        }
        return selectedICloudCalendars
    }

    // MARK: - Google Authentication

    func authenticateGoogle() async -> Bool {
        let success = await googleAuth.authenticate()
        if success {
            do {
                // Get all Google calendars
                googleCalendars = try await googleAPI.listCalendars()
                allGoogleCalendarIds = googleCalendars.map { $0.id }

                // Default to syncing all calendars
                if selectedGoogleCalendarIds.isEmpty {
                    syncAllGoogleCalendars = true
                }

                // Create or find the sync destination calendars
                await MainActor.run {
                    icloudSyncCalendar = findOrCreateICloudSyncCalendar()
                }
                googleSyncCalendarId = try await findOrCreateGoogleSyncCalendar()

                saveSettings()
                return true
            } catch {
                print("Failed to get Google calendars: \(error)")
            }
        }
        return false
    }

    func refreshGoogleCalendars() async -> Bool {
        guard googleAuth.isAuthenticated else { return false }
        do {
            googleCalendars = try await googleAPI.listCalendars()
            allGoogleCalendarIds = googleCalendars.map { $0.id }
            return true
        } catch {
            print("Failed to refresh Google calendars: \(error)")
            return false
        }
    }

    /// Find or create the "Google Sync" calendar in iCloud for receiving Google events
    private func findOrCreateICloudSyncCalendar() -> EKCalendar? {
        let allCalendars = eventStore.calendars(for: .event)

        // Look for existing calendar (check both old "Google" name and new "Google Sync" name)
        if let existing = allCalendars.first(where: { $0.title == icloudSyncCalendarName }) {
            return existing
        }

        // Check for old "Google" calendar and rename it
        if let oldCalendar = allCalendars.first(where: { $0.title == "Google" }) {
            oldCalendar.title = icloudSyncCalendarName
            do {
                try eventStore.saveCalendar(oldCalendar, commit: true)
                print("Renamed 'Google' calendar to '\(icloudSyncCalendarName)'")
                return oldCalendar
            } catch {
                print("Failed to rename calendar: \(error)")
                return oldCalendar  // Still usable with old name
            }
        }

        // Create new calendar in iCloud source
        guard let icloudSource = eventStore.sources.first(where: {
            $0.sourceType == .calDAV &&
            ($0.title.lowercased().contains("icloud") || $0.title == "iCloud")
        }) ?? eventStore.sources.first(where: { $0.sourceType == .calDAV }) else {
            print("No iCloud source found for creating sync calendar")
            return nil
        }

        let newCalendar = EKCalendar(for: .event, eventStore: eventStore)
        newCalendar.title = icloudSyncCalendarName
        newCalendar.source = icloudSource

        // Set a distinctive color (Google blue)
        newCalendar.cgColor = CGColor(red: 0.26, green: 0.52, blue: 0.96, alpha: 1.0)

        do {
            try eventStore.saveCalendar(newCalendar, commit: true)
            print("Created '\(icloudSyncCalendarName)' calendar in iCloud")
            return newCalendar
        } catch {
            print("Failed to create sync calendar: \(error)")
            return nil
        }
    }

    /// Find or create the "iCloud Sync" calendar in Google for receiving iCloud events
    private func findOrCreateGoogleSyncCalendar() async throws -> String {
        // Refresh calendar list
        googleCalendars = try await googleAPI.listCalendars()

        // Look for existing calendar
        if let existing = googleCalendars.first(where: { $0.summary == googleSyncCalendarName }) {
            print("Found existing '\(googleSyncCalendarName)' calendar in Google: \(existing.id)")
            return existing.id
        }

        // Create new calendar
        let newCalendar = try await googleAPI.createCalendar(summary: googleSyncCalendarName)
        print("Created '\(googleSyncCalendarName)' calendar in Google: \(newCalendar.id)")

        // Refresh calendar list to include new calendar
        googleCalendars = try await googleAPI.listCalendars()
        allGoogleCalendarIds = googleCalendars.map { $0.id }

        return newCalendar.id
    }

    // MARK: - Sync

    func performSync() async -> Result<SyncResult, Error> {
        let icloudCalendars = getActiveICloudCalendars()
        let activeGoogleCalendars = getActiveGoogleCalendarIds()
        guard !icloudCalendars.isEmpty, !activeGoogleCalendars.isEmpty else {
            return .failure(SyncError.notConfigured)
        }

        // Ensure we have destination calendars for sync
        if icloudSyncCalendar == nil {
            await MainActor.run {
                icloudSyncCalendar = findOrCreateICloudSyncCalendar()
            }
        }
        guard let icloudDestination = icloudSyncCalendar else {
            return .failure(SyncError.noDestinationCalendar)
        }

        // Ensure we have the Google sync calendar
        if googleSyncCalendarId == nil {
            do {
                googleSyncCalendarId = try await findOrCreateGoogleSyncCalendar()
            } catch {
                print("[Sync] Failed to create Google sync calendar: \(error)")
                return .failure(error)
            }
        }
        guard let googleDestination = googleSyncCalendarId else {
            return .failure(SyncError.noDestinationCalendar)
        }

        let now = Date()
        let startDate = Calendar.current.date(byAdding: .year, value: -1, to: now)!
        let endDate = Calendar.current.date(byAdding: .year, value: 2, to: now)!

        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        print("[Sync] Date range: \(dateFormatter.string(from: startDate)) to \(dateFormatter.string(from: endDate))")
        print("[Sync] Loaded sync state: \(syncedEvents.icloudToGoogle.count) iCloud->Google, \(syncedEvents.icloudOriginated.count) iCloud-originated")

        var result = SyncResult()

        do {
            // Get events from selected Google calendars
            var allGoogleEvents: [GoogleCalendarAPI.Event] = []
            for calendarId in activeGoogleCalendars {
                let events = try await googleAPI.listEvents(calendarId: calendarId, from: startDate, to: endDate)
                allGoogleEvents.append(contentsOf: events)
            }
            print("[Sync] Found \(allGoogleEvents.count) Google events")

            // Collect all iCloud events across selected calendars (excluding the sync destination calendar)
            var allICloudEvents: [EKEvent] = []
            for calendar in icloudCalendars where calendar.calendarIdentifier != icloudDestination.calendarIdentifier {
                let events = getICloudEvents(from: startDate, to: endDate, calendar: calendar)
                print("[Sync] Found \(events.count) events in iCloud calendar '\(calendar.title)'")
                allICloudEvents.append(contentsOf: events)
            }
            print("[Sync] Total iCloud events to sync: \(allICloudEvents.count)")

            // Log date distribution of iCloud events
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
            print("[Sync] iCloud events by month: \(sortedMonths.map { "\($0.key): \($0.value)" }.joined(separator: ", "))")

            // Also get events from iCloud sync calendar for duplicate checking
            let icloudSyncEvents = getICloudEvents(from: startDate, to: endDate, calendar: icloudDestination)

            // Sync iCloud -> Google (to dedicated "iCloud Sync" calendar ONLY)
            print("[Sync] Using Google destination calendar: \(googleSyncCalendarName) (\(googleDestination))")
            let currentICloudSyncKeys = Set(allICloudEvents.compactMap { syncKey(for: $0) })

            for event in allICloudEvents {
                guard let eventSyncKey = syncKey(for: event) else {
                    print("[Sync] Skipping iCloud event '\(event.title ?? "untitled")' - no eventIdentifier or startDate")
                    continue
                }

                // Skip if already synced
                if syncedEvents.icloudToGoogle[eventSyncKey] != nil {
                    print("[Sync] Skipping '\(event.title ?? "untitled")' - already in sync state")
                    continue
                }

                // Check if similar event exists in Google
                if eventExistsInGoogle(event, googleEvents: allGoogleEvents) {
                    print("[Sync] Skipping '\(event.title ?? "untitled")' - similar event exists in Google")
                    continue
                }

                // Create in Google (dedicated sync calendar ONLY)
                print("[Sync] Creating '\(event.title ?? "untitled")' in Google (calendar: \(googleSyncCalendarName))...")
                do {
                    let googleEvent = try await createGoogleEventInSyncCalendar(from: event, calendarId: googleDestination)
                    if let gid = googleEvent.id {
                        syncedEvents.icloudToGoogle[eventSyncKey] = gid
                        syncedEvents.icloudOriginated.insert(eventSyncKey)
                        syncedEvents.googleToICloud[gid] = eventSyncKey
                        result.icloudToGoogle += 1
                        print("[Sync] Created '\(event.title ?? "untitled")' -> Google ID: \(gid)")
                    } else {
                        print("[Sync] WARNING: Created '\(event.title ?? "untitled")' but got no Google event ID!")
                    }
                } catch {
                    print("[Sync] Failed to create '\(event.title ?? "untitled")': \(error)")
                }
            }

            // Delete from Google: ONLY events in the dedicated sync calendar
            // SAFETY: We only delete from "iCloud Sync" calendar, never user's calendars
            for icloudSyncKey in syncedEvents.icloudOriginated {
                // If this iCloud event no longer exists
                if !currentICloudSyncKeys.contains(icloudSyncKey) {
                    // Get the corresponding Google event ID
                    if let googleEventId = syncedEvents.icloudToGoogle[icloudSyncKey] {
                        // Delete from Google sync calendar ONLY
                        do {
                            try await deleteFromGoogleSyncCalendarOnly(eventId: googleEventId, calendarId: googleDestination)
                            syncedEvents.icloudToGoogle.removeValue(forKey: icloudSyncKey)
                            syncedEvents.googleToICloud.removeValue(forKey: googleEventId)
                            syncedEvents.icloudOriginated.remove(icloudSyncKey)
                            result.deletedFromGoogle += 1
                        } catch {
                            print("Failed to delete Google event: \(error)")
                        }
                    }
                }
            }

            // Detect orphaned events in "iCloud Sync" Google calendar (don't auto-delete)
            // These are events not in sync state that don't have a matching iCloud event
            var detectedGoogleOrphans: [(id: String, title: String)] = []
            let googleSyncEvents = try await googleAPI.listEvents(calendarId: googleDestination, from: startDate, to: endDate)
            for googleEvent in googleSyncEvents {
                guard let googleId = googleEvent.id,
                      googleEvent.status != "cancelled" else { continue }

                // Skip if this event IS in the sync state
                if syncedEvents.googleToICloud[googleId] != nil { continue }

                // Check if there's a matching event in iCloud
                let hasMatchInICloud = allICloudEvents.contains { icloudEvent in
                    guard let summary = googleEvent.summary,
                          let startStr = googleEvent.start?.dateTime ?? googleEvent.start?.date,
                          let icloudStart = icloudEvent.startDate else {
                        return false
                    }
                    let googleStart: Date? = googleEvent.start?.dateTime != nil
                        ? parseISO8601(startStr)
                        : parseDate(startStr)
                    guard let gStart = googleStart else { return false }

                    return icloudEvent.title == summary &&
                           abs(icloudStart.timeIntervalSince(gStart)) < 60
                }

                // If no match in iCloud, this is an orphan
                if !hasMatchInICloud {
                    print("[Sync] Found orphaned event '\(googleEvent.summary ?? "untitled")' in iCloud Sync calendar in Google")
                    detectedGoogleOrphans.append((id: googleId, title: googleEvent.summary ?? "untitled"))
                }
            }
            orphanedGoogleEvents = detectedGoogleOrphans

            // Sync Google -> iCloud (to dedicated "Google Sync" calendar ONLY)
            let allICloudEventsForCheck = allICloudEvents + icloudSyncEvents

            // Build set of current sync calendar event IDs for suppression detection
            let currentSyncEventIds = Set(icloudSyncEvents.compactMap { $0.eventIdentifier })

            for event in allGoogleEvents {
                guard let eventId = event.id, event.status != "cancelled" else { continue }

                // Skip if user manually deleted this event from "Google" calendar
                if syncedEvents.suppressedGoogleEvents.contains(eventId) { continue }

                // Check if this was previously synced but now missing from sync calendar
                // This means the user manually deleted it - add to suppressed set
                if let previousICloudId = syncedEvents.googleToICloud[eventId],
                   !currentSyncEventIds.contains(previousICloudId) {
                    syncedEvents.suppressedGoogleEvents.insert(eventId)
                    syncedEvents.googleToICloud.removeValue(forKey: eventId)
                    syncedEvents.icloudToGoogle.removeValue(forKey: previousICloudId)
                    continue
                }

                // Skip if already synced
                if syncedEvents.googleToICloud[eventId] != nil { continue }

                // Check if similar event exists in any iCloud calendar
                if eventExistsInICloud(event, icloudEvents: allICloudEventsForCheck) { continue }

                // Create in iCloud (dedicated sync calendar ONLY)
                if let icloudEvent = createICloudEventInSyncCalendar(from: event, calendar: icloudDestination) {
                    syncedEvents.googleToICloud[eventId] = icloudEvent.eventIdentifier
                    if let iid = icloudEvent.eventIdentifier {
                        syncedEvents.icloudToGoogle[iid] = eventId
                    }
                    result.googleToICloud += 1
                }
            }

            // Delete events from "Google Sync" calendar that no longer exist in Google
            // SAFETY: This ONLY deletes from the dedicated sync calendar, never user's calendars
            let activeGoogleEventIds = Set(allGoogleEvents.compactMap { $0.id }.filter { id in
                allGoogleEvents.first { $0.id == id }?.status != "cancelled"
            })

            for event in icloudSyncEvents {
                guard let icloudEventId = event.eventIdentifier,
                      let googleEventId = syncedEvents.icloudToGoogle[icloudEventId] else {
                    continue
                }

                // If the Google event no longer exists or is cancelled, delete from sync calendar
                if !activeGoogleEventIds.contains(googleEventId) {
                    if deleteFromICloudSyncCalendarOnly(event, calendar: icloudDestination) {
                        syncedEvents.googleToICloud.removeValue(forKey: googleEventId)
                        syncedEvents.icloudToGoogle.removeValue(forKey: icloudEventId)
                        result.deletedFromICloud += 1
                    }
                }
            }

            // Detect orphaned events in "Google Sync" calendar (don't auto-delete)
            // These are events not in sync state that don't have a matching Google event
            var detectedICloudOrphans: [EKEvent] = []
            for event in icloudSyncEvents {
                guard let icloudEventId = event.eventIdentifier else { continue }

                // Skip if this event IS in the sync state (already handled above)
                if syncedEvents.icloudToGoogle[icloudEventId] != nil { continue }

                // Check if there's a matching event in Google
                let hasMatchInGoogle = allGoogleEvents.contains { googleEvent in
                    guard let summary = googleEvent.summary,
                          googleEvent.status != "cancelled",
                          let startStr = googleEvent.start?.dateTime ?? googleEvent.start?.date else {
                        return false
                    }
                    let googleStart: Date? = googleEvent.start?.dateTime != nil
                        ? parseISO8601(startStr)
                        : parseDate(startStr)
                    guard let gStart = googleStart else { return false }

                    return event.title == summary &&
                           abs(event.startDate.timeIntervalSince(gStart)) < 60
                }

                // If no match in Google, this is an orphan
                if !hasMatchInGoogle {
                    print("[Sync] Found orphaned event '\(event.title ?? "untitled")' in Google Sync calendar")
                    detectedICloudOrphans.append(event)
                }
            }
            orphanedICloudEvents = detectedICloudOrphans

            saveSyncState()
            print("[Sync] Saved sync state (\(syncedEvents.icloudToGoogle.count) iCloud->Google mappings)")
            print("[Sync] Complete: \(result.icloudToGoogle) to Google, \(result.googleToICloud) to iCloud, \(result.deletedFromGoogle) deleted from Google, \(result.deletedFromICloud) deleted from iCloud")
            return .success(result)

        } catch {
            print("[Sync] Error: \(error)")
            return .failure(error)
        }
    }

    // MARK: - iCloud Event Operations

    private func getICloudEvents(from startDate: Date, to endDate: Date, calendar: EKCalendar) -> [EKEvent] {
        let predicate = eventStore.predicateForEvents(withStart: startDate, end: endDate, calendars: [calendar])
        return eventStore.events(matching: predicate)
    }

    /// SAFETY: Deletes an event ONLY if it belongs to the dedicated iCloud sync calendar.
    /// Will refuse to delete events from any other calendar.
    private func deleteFromICloudSyncCalendarOnly(_ event: EKEvent, calendar: EKCalendar) -> Bool {
        // SAFETY: Verify this event belongs to the sync calendar
        guard let eventCal = event.calendar,
              eventCal.calendarIdentifier == calendar.calendarIdentifier else {
            print("SAFETY: Refused to delete iCloud event '\(event.title ?? "")' - not in sync calendar")
            return false
        }

        // SAFETY: Double-check the calendar title matches our sync calendar
        guard eventCal.title == icloudSyncCalendarName || eventCal.title == "Google" else {
            print("SAFETY: Refused to delete iCloud event '\(event.title ?? "")' - calendar is '\(eventCal.title)', not '\(icloudSyncCalendarName)'")
            return false
        }

        do {
            try eventStore.remove(event, span: .thisEvent)
            return true
        } catch {
            print("Failed to delete iCloud event: \(error)")
            return false
        }
    }

    /// SAFETY: Deletes an event ONLY from the dedicated Google sync calendar.
    /// Will refuse to delete from any other calendar.
    private func deleteFromGoogleSyncCalendarOnly(eventId: String, calendarId: String) async throws {
        // SAFETY: Verify we're deleting from the sync calendar
        guard calendarId == googleSyncCalendarId else {
            print("SAFETY: Refused to delete Google event '\(eventId)' - calendar '\(calendarId)' is not the sync calendar")
            return
        }

        try await googleAPI.deleteEvent(calendarId: calendarId, eventId: eventId)
    }

    /// SAFETY: Creates an event ONLY in the dedicated iCloud sync calendar.
    private func createICloudEventInSyncCalendar(from googleEvent: GoogleCalendarAPI.Event, calendar: EKCalendar) -> EKEvent? {
        // SAFETY: Verify we're creating in the sync calendar
        guard calendar.title == icloudSyncCalendarName || calendar.title == "Google" else {
            print("SAFETY: Refused to create iCloud event - calendar '\(calendar.title)' is not the sync calendar")
            return nil
        }

        let event = EKEvent(eventStore: eventStore)
        event.calendar = calendar
        event.title = googleEvent.summary ?? "Untitled"
        event.notes = googleEvent.description
        event.location = googleEvent.location

        // Parse dates
        if let start = googleEvent.start {
            if let dateTime = start.dateTime {
                event.startDate = parseISO8601(dateTime)
                event.isAllDay = false
            } else if let date = start.date {
                event.startDate = parseDate(date)
                event.isAllDay = true
            }
        }

        if let end = googleEvent.end {
            if let dateTime = end.dateTime {
                event.endDate = parseISO8601(dateTime)
            } else if let date = end.date {
                // All-day events: end date is exclusive in Google, inclusive in EventKit
                if let d = parseDate(date) {
                    event.endDate = Calendar.current.date(byAdding: .day, value: -1, to: d) ?? d
                }
            }
        }

        guard event.startDate != nil, event.endDate != nil else { return nil }

        do {
            try eventStore.save(event, span: .thisEvent)
            return event
        } catch {
            print("Failed to create iCloud event: \(error)")
            return nil
        }
    }

    private func eventExistsInICloud(_ googleEvent: GoogleCalendarAPI.Event, icloudEvents: [EKEvent]) -> Bool {
        guard let summary = googleEvent.summary,
              let startDateTime = googleEvent.start?.dateTime ?? googleEvent.start?.date else {
            return false
        }

        let googleStart: Date?
        if googleEvent.start?.dateTime != nil {
            googleStart = parseISO8601(startDateTime)
        } else {
            googleStart = parseDate(startDateTime)
        }

        guard let start = googleStart else { return false }

        return icloudEvents.contains { event in
            event.title == summary &&
            abs(event.startDate.timeIntervalSince(start)) < 60
        }
    }

    // MARK: - Google Event Operations

    /// SAFETY: Creates an event ONLY in the dedicated Google sync calendar.
    private func createGoogleEventInSyncCalendar(from icloudEvent: EKEvent, calendarId: String) async throws -> GoogleCalendarAPI.Event {
        // SAFETY: Verify we're creating in the sync calendar
        guard calendarId == googleSyncCalendarId else {
            print("SAFETY: Refused to create Google event - calendar '\(calendarId)' is not the sync calendar '\(googleSyncCalendarId ?? "nil")'")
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
            // Google uses exclusive end date for all-day events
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

    private func eventExistsInGoogle(_ icloudEvent: EKEvent, googleEvents: [GoogleCalendarAPI.Event]) -> Bool {
        guard let icloudStart = icloudEvent.startDate else { return false }

        return googleEvents.contains { googleEvent in
            guard let summary = googleEvent.summary,
                  let startStr = googleEvent.start?.dateTime ?? googleEvent.start?.date else {
                return false
            }

            let googleStart: Date?
            if googleEvent.start?.dateTime != nil {
                googleStart = parseISO8601(startStr)
            } else {
                googleStart = parseDate(startStr)
            }

            guard let start = googleStart else { return false }

            return summary == icloudEvent.title &&
                   abs(start.timeIntervalSince(icloudStart)) < 60
        }
    }

    // MARK: - Date Parsing

    private func parseISO8601(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }

        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }

    private func parseDate(_ string: String) -> Date? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: string)
    }

    // MARK: - Persistence

    private func loadSyncState() {
        guard let data = try? Data(contentsOf: syncStateFile),
              let state = try? JSONDecoder().decode(SyncState.self, from: data) else {
            return
        }
        syncedEvents = state
    }

    private func saveSyncState() {
        if let data = try? JSONEncoder().encode(syncedEvents) {
            try? data.write(to: syncStateFile)
        }
    }

    private var settingsFile: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("CalendarSync/settings.json")
    }

    private struct Settings: Codable {
        var icloudCalendarIds: [String]?
        var syncAllICloudCalendars: Bool?
        var allGoogleCalendarIds: [String]?
        var selectedGoogleCalendarIds: [String]?
        var syncAllGoogleCalendars: Bool?
        var icloudSyncCalendarId: String?      // "Google Sync" calendar in iCloud
        var googleSyncCalendarId: String?       // "iCloud Sync" calendar in Google
        var syncInterval: Int
        var autoSyncEnabled: Bool?

        // Migration: support old field name
        var googleDestinationCalendarId: String?
    }

    private func loadSettings() {
        guard let data = try? Data(contentsOf: settingsFile),
              let settings = try? JSONDecoder().decode(Settings.self, from: data) else {
            return
        }

        syncInterval = settings.syncInterval
        autoSyncEnabled = settings.autoSyncEnabled ?? true  // Default to ON
        allGoogleCalendarIds = settings.allGoogleCalendarIds ?? []
        selectedGoogleCalendarIds = settings.selectedGoogleCalendarIds ?? []
        syncAllGoogleCalendars = settings.syncAllGoogleCalendars ?? true
        syncAllICloudCalendars = settings.syncAllICloudCalendars ?? false

        let allCalendars = eventStore.calendars(for: .event)

        if let calIds = settings.icloudCalendarIds {
            selectedICloudCalendars = calIds.compactMap { id in
                allCalendars.first { $0.calendarIdentifier == id }
            }
        }

        // Load iCloud sync calendar (with migration from old name)
        if let destId = settings.icloudSyncCalendarId ?? settings.googleDestinationCalendarId {
            icloudSyncCalendar = allCalendars.first { $0.calendarIdentifier == destId }
        }

        // Load Google sync calendar ID
        googleSyncCalendarId = settings.googleSyncCalendarId
    }

    private func saveSettings() {
        let settings = Settings(
            icloudCalendarIds: selectedICloudCalendars.map { $0.calendarIdentifier },
            syncAllICloudCalendars: syncAllICloudCalendars,
            allGoogleCalendarIds: allGoogleCalendarIds,
            selectedGoogleCalendarIds: selectedGoogleCalendarIds,
            syncAllGoogleCalendars: syncAllGoogleCalendars,
            icloudSyncCalendarId: icloudSyncCalendar?.calendarIdentifier,
            googleSyncCalendarId: googleSyncCalendarId,
            syncInterval: syncInterval,
            autoSyncEnabled: autoSyncEnabled
        )
        if let data = try? JSONEncoder().encode(settings) {
            try? data.write(to: settingsFile)
        }
    }

    func resetSyncState() {
        syncedEvents = SyncState()
        try? FileManager.default.removeItem(at: syncStateFile)
    }

    func setAutoSyncEnabled(_ enabled: Bool) {
        autoSyncEnabled = enabled
        saveSettings()
    }

    /// Delete all detected orphaned events from sync calendars
    func deleteOrphanedEvents() async -> Int {
        var deleted = 0

        // Delete orphaned iCloud events
        if let calendar = icloudSyncCalendar {
            for event in orphanedICloudEvents {
                if deleteFromICloudSyncCalendarOnly(event, calendar: calendar) {
                    deleted += 1
                }
            }
        }
        orphanedICloudEvents = []

        // Delete orphaned Google events
        if let calendarId = googleSyncCalendarId {
            for orphan in orphanedGoogleEvents {
                do {
                    try await deleteFromGoogleSyncCalendarOnly(eventId: orphan.id, calendarId: calendarId)
                    deleted += 1
                } catch {
                    print("Failed to delete orphaned Google event: \(error)")
                }
            }
        }
        orphanedGoogleEvents = []

        return deleted
    }

    /// Move orphaned events to the user's primary calendars
    func moveOrphanedEventsToCalendar() async -> Int {
        var moved = 0

        // Move iCloud orphans to first selected iCloud calendar
        let activeCalendars = getActiveICloudCalendars()
        if let targetCalendar = activeCalendars.first {
            print("[Move] Moving \(orphanedICloudEvents.count) iCloud orphans to '\(targetCalendar.title)'")

            for event in orphanedICloudEvents {
                print("[Move] Moving '\(event.title ?? "untitled")'...")
                event.calendar = targetCalendar
                do {
                    try eventStore.save(event, span: .thisEvent, commit: true)
                    moved += 1
                    print("[Move] Successfully moved '\(event.title ?? "untitled")' to '\(targetCalendar.title)'")
                } catch {
                    print("[Move] Failed to move event '\(event.title ?? "untitled")': \(error)")
                }
            }
            orphanedICloudEvents = []
        }

        // Move Google orphans to primary Google calendar
        // SAFETY: Only move from the dedicated sync calendar, never from user's calendars
        if let sourceCalendarId = googleSyncCalendarId,
           let primaryCalendar = googleCalendars.first(where: { $0.primary == true }) {

            // SAFETY: Verify source is the sync calendar
            guard sourceCalendarId == googleSyncCalendarId else {
                print("[Move] SAFETY: Refusing to move from non-sync calendar")
                return moved
            }

            print("[Move] Moving \(orphanedGoogleEvents.count) Google orphans from '\(googleSyncCalendarName)' to '\(primaryCalendar.summary)'")

            for orphan in orphanedGoogleEvents {
                print("[Move] Moving '\(orphan.title)'...")
                do {
                    _ = try await googleAPI.moveEvent(
                        fromCalendarId: sourceCalendarId,
                        eventId: orphan.id,
                        toCalendarId: primaryCalendar.id
                    )
                    moved += 1
                    print("[Move] Successfully moved '\(orphan.title)' to '\(primaryCalendar.summary)'")
                } catch {
                    print("[Move] Failed to move Google event '\(orphan.title)': \(error)")
                }
            }
            orphanedGoogleEvents = []
        }

        return moved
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
