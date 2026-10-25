import AppKit
import EventKit
import ObjectiveC
import ServiceManagement
import UserNotifications
import CalendarSyncCore

class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private static let reconnectNotificationId = "google-reconnect"
    private static let staleSyncReminderId = "stale-sync-reminder"
    private var pendingReconnectNotification: Bool = false

    private var statusItem: NSStatusItem!
    private var syncManager: SyncManager!
    private var syncTimer: Timer?
    private var isSyncing: Bool = false
    private var isDeletingOrphans: Bool = false
    private var lastSyncItem: NSMenuItem!
    private var statusMenuItem: NSMenuItem!
    private var autoSyncMenuItem: NSMenuItem!
    private var orphanMenuItem: NSMenuItem!
    private var errorMenuItem: NSMenuItem!
    private var googleConnectMenuItem: NSMenuItem!
    private var hasErrorState: Bool = false
    private var orphanDeletionWindow: NSWindow?
    private var orphanDeletionStatusLabel: NSTextField?
    private var orphanDeletionProgressLabel: NSTextField?
    private var orphanDeletionProgressIndicator: NSProgressIndicator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        Logger.shared.minLevel = .debug
        logDebug("Debug logging enabled")
        #endif

        // Hide dock icon (menu bar only)
        NSApp.setActivationPolicy(.accessory)

        // Notification banner for background auth desyncs
        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.delegate = self
        notificationCenter.requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error = error {
                DispatchQueue.main.async {
                    logDebug("Notification authorization error: \(error)")
                }
            }
        }

        // Create status bar item
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "calendar.badge.clock", accessibilityDescription: "Calendar Sync")
        }

        syncManager = SyncManager()
        syncManager.onOrphanDeletionProgress = { [weak self] progress in
            Task { @MainActor in
                self?.updateOrphanDeletionProgress(progress)
            }
        }

        // Set up error logging callback
        Logger.shared.onError = { [weak self] message in
            DispatchQueue.main.async {
                self?.showErrorState(message: message)
            }
        }

        setupMenu()

        // Request calendar access on launch
        Task {
            _ = await syncManager.requestCalendarAccess()
            await MainActor.run {
                updateStatus()
                armStaleSyncReminder()
                // Start auto-sync timer if enabled and configured
                if syncManager.autoSyncEnabled && syncManager.isConfigured {
                    startAutoSync()
                }
            }
        }
    }

    private func setupMenu() {
        let menu = NSMenu()

        // Status
        statusMenuItem = NSMenuItem(title: "Status: Not configured", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        lastSyncItem = NSMenuItem(title: "Last sync: Never", action: nil, keyEquivalent: "")
        lastSyncItem.isEnabled = false
        menu.addItem(lastSyncItem)

        orphanMenuItem = NSMenuItem(title: "", action: #selector(deleteOrphans), keyEquivalent: "")
        orphanMenuItem.target = self
        orphanMenuItem.isHidden = true
        menu.addItem(orphanMenuItem)

        errorMenuItem = NSMenuItem(title: "", action: #selector(showErrorDetails), keyEquivalent: "")
        errorMenuItem.target = self
        errorMenuItem.isHidden = true
        menu.addItem(errorMenuItem)

        menu.addItem(NSMenuItem.separator())

        // Google Account
        googleConnectMenuItem = NSMenuItem(title: "Connect Google Calendar...", action: #selector(connectGoogle), keyEquivalent: "g")
        googleConnectMenuItem.target = self
        menu.addItem(googleConnectMenuItem)

        // Google Calendar Selection
        let googleSelectItem = NSMenuItem(title: "Select Google Calendars...", action: #selector(selectGoogleCalendars), keyEquivalent: "")
        googleSelectItem.target = self
        menu.addItem(googleSelectItem)

        // iCloud Calendar Selection
        let icloudItem = NSMenuItem(title: "Select iCloud Calendars...", action: #selector(selectICloudCalendar), keyEquivalent: "i")
        icloudItem.target = self
        menu.addItem(icloudItem)

        menu.addItem(NSMenuItem.separator())

        // Sync controls
        let syncNowItem = NSMenuItem(title: "Sync Now", action: #selector(syncNow), keyEquivalent: "s")
        syncNowItem.target = self
        menu.addItem(syncNowItem)

        autoSyncMenuItem = NSMenuItem(title: autoSyncMenuTitle(), action: #selector(toggleAutoSync), keyEquivalent: "a")
        autoSyncMenuItem.target = self
        autoSyncMenuItem.state = syncManager.autoSyncEnabled ? .on : .off
        menu.addItem(autoSyncMenuItem)

        menu.addItem(NSMenuItem.separator())

        // Settings
        let intervalMenu = NSMenu()
        for interval in [30, 60, 120, 300, 600] {
            let title = interval < 60 ? "\(interval) seconds" : "\(interval / 60) minute\(interval > 60 ? "s" : "")"
            let item = NSMenuItem(title: title, action: #selector(setSyncInterval(_:)), keyEquivalent: "")
            item.target = self
            item.tag = interval
            item.state = syncManager.syncInterval == interval ? .on : .off
            intervalMenu.addItem(item)
        }
        let intervalItem = NSMenuItem(title: "Sync Interval", action: nil, keyEquivalent: "")
        intervalItem.submenu = intervalMenu
        menu.addItem(intervalItem)

        let resetItem = NSMenuItem(title: "Reset Sync State...", action: #selector(resetSyncState), keyEquivalent: "")
        resetItem.target = self
        menu.addItem(resetItem)

        let viewLogsItem = NSMenuItem(title: "View Logs...", action: #selector(viewLogs), keyEquivalent: "l")
        viewLogsItem.target = self
        menu.addItem(viewLogsItem)

        menu.addItem(NSMenuItem.separator())

        // Launch at Login
        let launchAtLoginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin(_:)), keyEquivalent: "")
        launchAtLoginItem.target = self
        launchAtLoginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(launchAtLoginItem)

        // Quit
        let quitItem = NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
                sender.state = .off
            } else {
                try SMAppService.mainApp.register()
                sender.state = .on
            }
        } catch {
            showAlert(title: "Failed to Update Login Item", message: error.localizedDescription)
        }
    }

    private func updateStatus() {
        if syncManager.googleAuthNeedsReconnect {
            googleConnectMenuItem.title = "Reconnect Google Calendar..."
        } else {
            googleConnectMenuItem.title = syncManager.hasGoogleAuth
                ? "Google Connected ✓"
                : "Connect Google Calendar..."
        }

        if syncManager.isConfigured {
            statusMenuItem.title = "Status: Ready"
            if let button = statusItem.button {
                button.image = NSImage(systemSymbolName: "calendar.badge.checkmark", accessibilityDescription: "Calendar Sync - Ready")
            }
        } else if syncManager.googleAuthNeedsReconnect {
            statusMenuItem.title = "Status: Reconnect Google"
            if let button = statusItem.button {
                button.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Calendar Sync - Google Reconnect Required")
            }
        } else {
            var missing: [String] = []
            if !syncManager.hasGoogleAuth { missing.append("Google") }
            if !syncManager.icloudCalendarsConfigured { missing.append("iCloud calendar") }
            statusMenuItem.title = "Status: Need \(missing.joined(separator: " & "))"
            if let button = statusItem.button {
                button.image = NSImage(systemSymbolName: "calendar.badge.exclamationmark", accessibilityDescription: "Calendar Sync - Setup Needed")
            }
        }

        syncReconnectNotificationWithState()
    }

    /// Posts a Notification Center banner on the *transition* into the
    /// reconnect-required state, and removes it once the state clears. The
    /// fixed identifier means a re-post during the same state would replace in
    /// place, but the flag guards against re-posting at all on every sync.
    private func syncReconnectNotificationWithState() {
        if syncManager.googleAuthNeedsReconnect {
            if !pendingReconnectNotification {
                postReconnectNotification()
                pendingReconnectNotification = true
            }
        } else if pendingReconnectNotification {
            removeReconnectNotification()
            pendingReconnectNotification = false
        }
    }

    private func postReconnectNotification() {
        let content = UNMutableNotificationContent()
        content.title = "Reconnect Google Calendar"
        content.body = "Calendar Sync can't reach Google. Click to reconnect."
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: Self.reconnectNotificationId,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { error in
            if let error = error {
                DispatchQueue.main.async {
                    logDebug("Failed to post reconnect notification: \(error)")
                }
            }
        }
    }

    private func removeReconnectNotification() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.reconnectNotificationId])
        center.removeDeliveredNotifications(withIdentifiers: [Self.reconnectNotificationId])
    }

    /// Dead man's switch: schedules a system notification that repeats daily,
    /// starting 24h after the last successful sync. Every successful sync
    /// re-arms it, so it only fires once syncing has stopped for a day, for
    /// whatever reason (revoked auth, network, app quit or crashed). macOS
    /// delivers it even when the app isn't running.
    private func armStaleSyncReminder() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.staleSyncReminderId])
        center.removeDeliveredNotifications(withIdentifiers: [Self.staleSyncReminderId])
        guard syncManager.wasGoogleEverConnected, syncManager.autoSyncEnabled else { return }

        let content = UNMutableNotificationContent()
        content.title = "Calendar Sync Disconnected"
        if let lastSync = syncManager.lastSuccessfulSyncAt {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            content.body = "No successful sync since \(formatter.string(from: lastSync)). Click to fix."
        } else {
            content.body = "No successful sync in over a day. Click to fix."
        }
        content.sound = .default

        let anchor = syncManager.lastSuccessfulSyncAt ?? Date()
        let fireTime = Calendar.current.dateComponents([.hour, .minute, .second], from: anchor)
        let request = UNNotificationRequest(
            identifier: Self.staleSyncReminderId,
            content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: fireTime, repeats: true)
        )
        center.add(request) { error in
            if let error = error {
                DispatchQueue.main.async {
                    logDebug("Failed to schedule stale sync reminder: \(error)")
                }
            }
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Show the banner even if the app happens to be active.
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        switch response.notification.request.identifier {
        case Self.reconnectNotificationId:
            DispatchQueue.main.async { [weak self] in
                NSApp.activate(ignoringOtherApps: true)
                self?.connectGoogle()
            }
        case Self.staleSyncReminderId:
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                NSApp.activate(ignoringOtherApps: true)
                if self.syncManager.hasGoogleAuth {
                    self.syncNow()
                } else {
                    self.connectGoogle()
                }
            }
        default:
            break
        }
        completionHandler()
    }

    private func updateLastSync() {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        lastSyncItem.title = "Last sync: \(formatter.string(from: Date()))"
        updateOrphanMenuItem()
    }

    private func updateOrphanMenuItem() {
        if isDeletingOrphans {
            orphanMenuItem.isHidden = false
            orphanMenuItem.isEnabled = false
            return
        }

        orphanMenuItem.isEnabled = true
        let count = syncManager.orphanCount
        if count > 0 {
            orphanMenuItem.title = "⚠️ \(count) orphaned event\(count == 1 ? "" : "s") - Delete..."
            orphanMenuItem.isHidden = false
        } else {
            orphanMenuItem.isHidden = true
        }
    }

    @objc private func connectGoogle() {
        Task {
            let result = await syncManager.authenticateGoogle()
            await MainActor.run {
                let shouldResumeAutoSync = result == .success && syncManager.autoSyncEnabled && syncManager.isConfigured
                switch result {
                case .success:
                    showAlert(title: "Google Connected", message: "Successfully connected to Google Calendar.\n\nYou can now select which Google calendars to sync.")
                case .needsReconnect:
                    showAlert(title: "Google Reconnect Required", message: googleReconnectMessage)
                case .networkUnavailable:
                    showAlert(title: "Google Unreachable", message: "Calendar Sync couldn't reach Google. Check your network connection and try again.\n\nYour saved sign-in is still intact — no need to re-authorize.")
                case .failed:
                    // The credentials dialog or browser OAuth flow already
                    // surfaced whatever went wrong.
                    break
                }
                updateStatus()
                if shouldResumeAutoSync {
                    startAutoSync()
                }
            }
        }
    }

    @objc private func selectGoogleCalendars() {
        guard syncManager.hasGoogleAuth else {
            MainActor.assumeIsolated {
                if syncManager.googleAuthNeedsReconnect {
                    showGoogleReconnectPrompt()
                } else {
                    showGoogleConnectPrompt(message: "Connect your Google account to choose which calendars to sync.")
                }
            }
            return
        }

        // Refresh calendar list
        Task {
            let refreshed = await syncManager.refreshGoogleCalendars()
            await MainActor.run {
                if refreshed {
                    showGoogleCalendarPicker()
                } else if syncManager.googleAuthNeedsReconnect {
                    showGoogleReconnectPrompt()
                } else {
                    showAlert(title: "Could Not Load Google Calendars", message: "Calendar Sync could not refresh your Google calendar list. Check the logs for details.")
                }
                updateStatus()
            }
        }
    }

    private func showGoogleCalendarPicker() {
        let calendars = syncManager.selectableGoogleCalendars

        if calendars.isEmpty {
            showAlert(title: "No Calendars", message: "No Google calendars found.")
            return
        }

        let alert = NSAlert()
        alert.messageText = "Select Google Calendars"
        alert.informativeText = "Choose which Google calendars to sync.\nEvents will be synced to the 'Google Sync' calendar in iCloud."

        // Create scrollable view with checkboxes
        let scrollView = configuredPickerScrollView()
        let contentView = pickerContentView(itemCount: calendars.count)

        // "All Calendars" checkbox
        let allCheckbox = NSButton(checkboxWithTitle: "All Google Calendars", target: nil, action: nil)
        allCheckbox.frame = NSRect(x: 10, y: contentView.frame.height - 26, width: 260, height: 20)
        allCheckbox.state = syncManager.syncAllGoogleCalendars ? .on : .off
        allCheckbox.tag = -1
        contentView.addSubview(allCheckbox)

        // Separator
        let separator = NSBox(frame: NSRect(x: 10, y: contentView.frame.height - 32, width: 260, height: 1))
        separator.boxType = .separator
        contentView.addSubview(separator)

        // Individual calendar checkboxes
        var checkboxes: [NSButton] = [allCheckbox]
        let currentSelection = Set(syncManager.selectedGoogleCalendarIds)

        for (index, cal) in calendars.enumerated() {
            let checkbox = NSButton(checkboxWithTitle: cal.summary, target: nil, action: nil)
            checkbox.frame = NSRect(x: 20, y: contentView.frame.height - CGFloat(58 + index * 24), width: 250, height: 20)
            checkbox.state = currentSelection.contains(cal.id) ? .on : .off
            checkbox.tag = index
            checkbox.isEnabled = !syncManager.syncAllGoogleCalendars
            contentView.addSubview(checkbox)
            checkboxes.append(checkbox)
        }

        // Handle "All" checkbox toggling individual checkboxes
        allCheckbox.target = self
        allCheckbox.action = #selector(allGoogleCalendarsToggled(_:))
        objc_setAssociatedObject(allCheckbox, "checkboxes", checkboxes, .OBJC_ASSOCIATION_RETAIN)

        scrollView.documentView = contentView

        alert.accessoryView = scrollView
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        if alert.runModal() == .alertFirstButtonReturn {
            if allCheckbox.state == .on {
                syncManager.selectAllGoogleCalendars()
            } else {
                var selectedIds: [String] = []
                for (index, checkbox) in checkboxes.dropFirst().enumerated() {
                    if checkbox.state == .on {
                        selectedIds.append(calendars[index].id)
                    }
                }
                if selectedIds.isEmpty {
                    showAlert(title: "No Selection", message: "Please select at least one calendar.")
                    return
                }
                syncManager.selectGoogleCalendars(selectedIds)
            }
            updateStatus()
        }
    }

    @objc private func allGoogleCalendarsToggled(_ sender: NSButton) {
        guard let checkboxes = objc_getAssociatedObject(sender, "checkboxes") as? [NSButton] else { return }
        let enabled = sender.state == .off
        for checkbox in checkboxes.dropFirst() {
            checkbox.isEnabled = enabled
        }
    }

    @objc private func selectICloudCalendar() {
        let calendars = syncManager.getICloudCalendars()

        if calendars.isEmpty {
            showAlert(title: "No Calendars", message: "No iCloud calendars found. Make sure you have iCloud Calendar enabled.")
            return
        }

        let alert = NSAlert()
        alert.messageText = "Select iCloud Calendars"
        alert.informativeText = "Choose which calendars to sync with Google.\nEvents from Google will be added to the first selected calendar."

        // Create scrollable view with checkboxes
        let scrollView = configuredPickerScrollView()
        let contentView = pickerContentView(itemCount: calendars.count)

        // "All Calendars" checkbox
        let allCheckbox = NSButton(checkboxWithTitle: "All iCloud Calendars", target: nil, action: nil)
        allCheckbox.frame = NSRect(x: 10, y: contentView.frame.height - 26, width: 260, height: 20)
        allCheckbox.state = syncManager.syncAllICloudCalendars ? .on : .off
        allCheckbox.tag = -1
        contentView.addSubview(allCheckbox)

        // Separator
        let separator = NSBox(frame: NSRect(x: 10, y: contentView.frame.height - 32, width: 260, height: 1))
        separator.boxType = .separator
        contentView.addSubview(separator)

        // Individual calendar checkboxes
        var checkboxes: [NSButton] = [allCheckbox]
        let currentSelection = Set(syncManager.selectedICloudCalendars.map { $0.calendarIdentifier })

        for (index, cal) in calendars.enumerated() {
            let checkbox = NSButton(checkboxWithTitle: cal.title, target: nil, action: nil)
            checkbox.frame = NSRect(x: 20, y: contentView.frame.height - CGFloat(58 + index * 24), width: 250, height: 20)
            checkbox.state = currentSelection.contains(cal.calendarIdentifier) ? .on : .off
            checkbox.tag = index
            checkbox.isEnabled = !syncManager.syncAllICloudCalendars
            contentView.addSubview(checkbox)
            checkboxes.append(checkbox)
        }

        // Handle "All" checkbox toggling individual checkboxes
        allCheckbox.target = self
        allCheckbox.action = #selector(allCalendarsToggled(_:))
        objc_setAssociatedObject(allCheckbox, "checkboxes", checkboxes, .OBJC_ASSOCIATION_RETAIN)

        scrollView.documentView = contentView

        alert.accessoryView = scrollView
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        if alert.runModal() == .alertFirstButtonReturn {
            if allCheckbox.state == .on {
                syncManager.selectAllICloudCalendars()
            } else {
                var selectedCalendars: [EKCalendar] = []
                for (index, checkbox) in checkboxes.dropFirst().enumerated() {
                    if checkbox.state == .on {
                        selectedCalendars.append(calendars[index])
                    }
                }
                if selectedCalendars.isEmpty {
                    showAlert(title: "No Selection", message: "Please select at least one calendar.")
                    return
                }
                syncManager.selectICloudCalendars(selectedCalendars)
            }
            updateStatus()
        }
    }

    @objc private func allCalendarsToggled(_ sender: NSButton) {
        guard let checkboxes = objc_getAssociatedObject(sender, "checkboxes") as? [NSButton] else { return }
        let enabled = sender.state == .off
        for checkbox in checkboxes.dropFirst() {
            checkbox.isEnabled = enabled
        }
    }

    private func configuredPickerScrollView() -> NSScrollView {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        scrollView.borderType = .bezelBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = false
        scrollView.drawsBackground = false
        scrollView.verticalScrollElasticity = .allowed
        scrollView.scrollerStyle = .overlay
        return scrollView
    }

    private func pickerContentView(itemCount: Int) -> NSView {
        let height = max(200, CGFloat(30 + itemCount * 24))
        return NSView(frame: NSRect(x: 0, y: 0, width: 280, height: height))
    }

    @objc private func syncNow() {
        guard !isDeletingOrphans else {
            showAlert(title: "Delete In Progress", message: "Wait for orphan deletion to finish before starting another sync.")
            return
        }
        guard syncManager.isConfigured else {
            MainActor.assumeIsolated {
                if syncManager.googleAuthNeedsReconnect {
                    showGoogleReconnectPrompt()
                } else if !syncManager.hasGoogleAuth {
                    showGoogleConnectPrompt(message: "Connect your Google account before syncing.")
                } else if !syncManager.icloudCalendarsConfigured {
                    showAlert(title: "Not Configured", message: "Select which iCloud calendars to sync first.")
                } else {
                    showAlert(title: "Not Configured", message: "Your Google calendar list hasn't loaded yet. Open \"Select Google Calendars\" to load it.")
                }
            }
            return
        }
        runSync(triggeredByAutoSync: false)
    }

    @objc private func toggleAutoSync(_ sender: NSMenuItem) {
        if syncManager.autoSyncEnabled {
            stopAutoSync()
        } else {
            startAutoSync()
        }
    }

    private func startAutoSync() {
        syncManager.setAutoSyncEnabled(true)
        autoSyncMenuItem.state = .on
        syncTimer?.invalidate()
        syncTimer = nil
        armStaleSyncReminder()
        runSync(triggeredByAutoSync: true)
    }

    private func stopAutoSync() {
        syncTimer?.invalidate()
        syncTimer = nil
        syncManager.setAutoSyncEnabled(false)
        autoSyncMenuItem.state = .off
        armStaleSyncReminder()
    }

    private func scheduleNextAutoSync() {
        guard syncManager.autoSyncEnabled, !isSyncing, !syncManager.googleAuthNeedsReconnect else { return }
        syncTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(syncManager.syncInterval), repeats: false) { [weak self] _ in
            self?.syncTimer = nil
            self?.runSync(triggeredByAutoSync: true)
        }
    }

    private func runSync(triggeredByAutoSync: Bool) {
        guard syncManager.isConfigured else { return }
        guard !isDeletingOrphans else {
            logDebug("[AutoSync] Skipping \(triggeredByAutoSync ? "automatic" : "manual") sync because orphan deletion is running")
            if syncManager.autoSyncEnabled && triggeredByAutoSync {
                scheduleNextAutoSync()
            }
            return
        }
        guard !isSyncing else {
            logDebug("[AutoSync] Skipping \(triggeredByAutoSync ? "automatic" : "manual") sync because another sync is already running")
            return
        }

        isSyncing = true
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "Syncing...")
        }
        lastSyncItem.title = "Syncing..."

        Task {
            let result = await syncManager.performSync()
            await MainActor.run {
                isSyncing = false
                updateLastSync()
                switch result {
                case .success:
                    clearErrorState()
                    armStaleSyncReminder()
                case .failure(let error):
                    if syncManager.googleAuthNeedsReconnect {
                        showGoogleReconnectPrompt()
                    } else if syncManager.isConnectivityFailure(error) {
                        // Offline or waking from sleep: not an error. The next
                        // auto-sync retries, and the stale-sync reminder covers
                        // a prolonged outage.
                        logInfo("[Sync] Google unreachable, will retry: \(error.localizedDescription)")
                        lastSyncItem.title = "Couldn't reach Google"
                    } else {
                        showAlert(title: "Sync Failed", message: error.localizedDescription)
                    }
                }
                updateStatus()
                if syncManager.autoSyncEnabled && !syncManager.googleAuthNeedsReconnect {
                    scheduleNextAutoSync()
                }
            }
        }
    }

    private func autoSyncMenuTitle() -> String {
        let interval = syncManager.syncInterval
        let intervalStr: String
        if interval < 60 {
            intervalStr = "\(interval)s"
        } else {
            intervalStr = "\(interval / 60)m"
        }
        return "Auto-Sync (\(intervalStr))"
    }

    @objc private func setSyncInterval(_ sender: NSMenuItem) {
        syncManager.syncInterval = sender.tag

        // Update menu checkmarks
        if let menu = sender.menu {
            for item in menu.items {
                item.state = item.tag == sender.tag ? .on : .off
            }
        }

        // Update auto-sync menu item title with new interval
        autoSyncMenuItem.title = autoSyncMenuTitle()

        // Restart timer if running (reschedule with new interval from now)
        if syncManager.autoSyncEnabled {
            syncTimer?.invalidate()
            syncTimer = nil
            scheduleNextAutoSync()
        }
    }

    @objc private func resetSyncState() {
        let alert = NSAlert()
        alert.messageText = "Reset Sync State?"
        alert.informativeText = "This will clear all sync tracking data and force a complete re-sync on the next sync. Events won't be duplicated, but the app will re-check everything.\n\nUse this if events aren't syncing properly."
        alert.addButton(withTitle: "Reset")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning

        if alert.runModal() == .alertFirstButtonReturn {
            syncManager.resetSyncState()
            showAlert(title: "Sync State Reset", message: "Sync state has been cleared. Click 'Sync Now' to perform a fresh sync.")
        }
    }

    @MainActor @objc private func deleteOrphans() {
        guard !isDeletingOrphans else { return }

        let icloudOrphans = syncManager.orphanedICloudEvents
        let googleOrphans = syncManager.orphanedGoogleEvents

        // Build list of orphan names
        var orphanList = ""
        if !icloudOrphans.isEmpty {
            orphanList += "In 'Google Sync' calendar:\n"
            for event in icloudOrphans.prefix(5) {
                orphanList += "  • \(event.title ?? "Untitled")\n"
            }
            if icloudOrphans.count > 5 {
                orphanList += "  ... and \(icloudOrphans.count - 5) more\n"
            }
            orphanList += "\n"
        }
        if !googleOrphans.isEmpty {
            orphanList += "In 'iCloud Sync' calendar:\n"
            for orphan in googleOrphans.prefix(5) {
                orphanList += "  • \(orphan.title)\n"
            }
            if googleOrphans.count > 5 {
                orphanList += "  ... and \(googleOrphans.count - 5) more\n"
            }
        }

        let totalCount = icloudOrphans.count + googleOrphans.count

        let alert = NSAlert()
        alert.messageText = "\(totalCount) Orphaned Event\(totalCount == 1 ? "" : "s") Found"
        alert.informativeText = "\(orphanList)\n'Move' will move these to your primary calendars.\n'Delete' will permanently delete them."

        alert.addButton(withTitle: "Move to Primary Calendars")
        alert.addButton(withTitle: "Delete All")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning

        let response = alert.runModal()

        if response == .alertFirstButtonReturn {
            // Move to calendars
            Task {
                let moved = await syncManager.moveOrphanedEventsToCalendar()
                await MainActor.run {
                    showAlert(title: "Events Moved", message: "Moved \(moved) event\(moved == 1 ? "" : "s") to your primary calendar\(moved == 1 ? "" : "s").")
                    updateOrphanMenuItem()
                }
            }
        } else if response == .alertSecondButtonReturn {
            // Delete all
            isDeletingOrphans = true
            syncTimer?.invalidate()
            syncTimer = nil
            orphanMenuItem.title = "Deleting orphaned events..."
            updateOrphanMenuItem()
            showOrphanDeletionProgress(total: totalCount)
            Task {
                let deleted = await syncManager.deleteOrphanedEvents()
                await MainActor.run {
                    isDeletingOrphans = false
                    closeOrphanDeletionProgress()
                    showAlert(title: "Orphans Deleted", message: "Deleted \(deleted) orphaned event\(deleted == 1 ? "" : "s").")
                    updateOrphanMenuItem()
                    if syncManager.autoSyncEnabled {
                        scheduleNextAutoSync()
                    }
                }
            }
        }
    }

    @MainActor
    private func showOrphanDeletionProgress(total: Int) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 140),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Deleting Orphaned Events"
        window.isReleasedWhenClosed = false
        window.center()

        let contentView = NSView(frame: window.contentRect(forFrameRect: window.frame))

        let statusLabel = NSTextField(labelWithString: "Preparing to delete orphaned events...")
        statusLabel.frame = NSRect(x: 20, y: 90, width: 380, height: 22)
        statusLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(statusLabel)

        let progressLabel = NSTextField(labelWithString: "Processed 0 / \(total)")
        progressLabel.frame = NSRect(x: 20, y: 65, width: 380, height: 18)
        progressLabel.textColor = .secondaryLabelColor
        contentView.addSubview(progressLabel)

        let progressIndicator = NSProgressIndicator(frame: NSRect(x: 20, y: 30, width: 380, height: 20))
        progressIndicator.isIndeterminate = false
        progressIndicator.minValue = 0
        progressIndicator.maxValue = Double(max(total, 1))
        progressIndicator.doubleValue = 0
        contentView.addSubview(progressIndicator)

        window.contentView = contentView
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        orphanDeletionWindow = window
        orphanDeletionStatusLabel = statusLabel
        orphanDeletionProgressLabel = progressLabel
        orphanDeletionProgressIndicator = progressIndicator
    }

    @MainActor
    private func updateOrphanDeletionProgress(_ progress: SyncManager.OrphanDeletionProgress) {
        guard isDeletingOrphans else { return }

        let currentTitle = progress.currentTitle.map { " '\($0)'" } ?? ""
        orphanDeletionStatusLabel?.stringValue = "\(progress.phase)\(currentTitle)"
        orphanDeletionProgressLabel?.stringValue = "Processed \(progress.processed) / \(progress.total), deleted \(progress.deleted)"
        orphanDeletionProgressIndicator?.maxValue = Double(max(progress.total, 1))
        orphanDeletionProgressIndicator?.doubleValue = Double(progress.processed)
        orphanMenuItem.title = "Deleting orphaned events... \(progress.processed)/\(progress.total)"
        updateOrphanMenuItem()
    }

    @MainActor
    private func closeOrphanDeletionProgress() {
        orphanDeletionWindow?.orderOut(nil)
        orphanDeletionWindow = nil
        orphanDeletionStatusLabel = nil
        orphanDeletionProgressLabel = nil
        orphanDeletionProgressIndicator = nil
    }


    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }

    private var googleReconnectMessage: String {
        """
        Google rejected the saved authorization for Calendar Sync.

        This commonly happens with OAuth apps in Google testing/dev mode, where refresh tokens can expire or be revoked. Reconnect Google Calendar to create a fresh token.
        """
    }

    @MainActor
    private func showGoogleConnectPrompt(message: String) {
        let alert = NSAlert()
        alert.messageText = "Connect Google Calendar"
        alert.informativeText = message
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Later")

        if alert.runModal() == .alertFirstButtonReturn {
            connectGoogle()
        }
    }

    @MainActor
    private func showGoogleReconnectPrompt() {
        let alert = NSAlert()
        alert.messageText = "Reconnect Google Calendar"
        alert.informativeText = googleReconnectMessage
        alert.addButton(withTitle: "Reconnect")
        alert.addButton(withTitle: "Later")
        alert.alertStyle = .warning

        if alert.runModal() == .alertFirstButtonReturn {
            connectGoogle()
        }
    }

    // MARK: - Error State & Logging

    private func showErrorState(message: String) {
        hasErrorState = true

        // Update icon to show error
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Calendar Sync - Error")
        }

        // Show error in menu
        errorMenuItem.title = "⚠️ Error: \(String(message.prefix(40)))\(message.count > 40 ? "..." : "")"
        errorMenuItem.isHidden = false
    }

    private func clearErrorState() {
        hasErrorState = false
        Logger.shared.clearErrorState()
        errorMenuItem.isHidden = true

        // Restore normal icon (only if not syncing)
        if let button = statusItem.button {
            if syncManager.isConfigured {
                button.image = NSImage(systemSymbolName: "calendar.badge.checkmark", accessibilityDescription: "Calendar Sync - Ready")
            } else {
                button.image = NSImage(systemSymbolName: "calendar.badge.clock", accessibilityDescription: "Calendar Sync")
            }
        }
    }

    @objc private func showErrorDetails() {
        let alert = NSAlert()
        alert.messageText = "Sync Error"
        alert.informativeText = Logger.shared.lastErrorMessage ?? "An error occurred during sync."

        if let errorTime = Logger.shared.lastErrorTime {
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            formatter.dateStyle = .short
            alert.informativeText += "\n\nOccurred: \(formatter.string(from: errorTime))"
        }

        alert.informativeText += "\n\nLogs are stored at:\n\(Logger.shared.logDirectoryPath)"

        alert.addButton(withTitle: "View Logs")
        alert.addButton(withTitle: "Dismiss")
        alert.alertStyle = .warning

        if alert.runModal() == .alertFirstButtonReturn {
            viewLogs()
        }

        clearErrorState()
    }

    @objc private func viewLogs() {
        let logPath = Logger.shared.logDirectoryPath
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: logPath)
    }
}
