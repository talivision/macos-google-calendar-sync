import AppKit
import EventKit
import ObjectiveC
import ServiceManagement
import CalendarSyncCore

class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var syncManager: SyncManager!
    private var syncTimer: Timer?
    private var lastSyncItem: NSMenuItem!
    private var statusMenuItem: NSMenuItem!
    private var autoSyncMenuItem: NSMenuItem!
    private var orphanMenuItem: NSMenuItem!
    private var errorMenuItem: NSMenuItem!
    private var hasErrorState: Bool = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hide dock icon (menu bar only)
        NSApp.setActivationPolicy(.accessory)

        // Create status bar item
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "calendar.badge.clock", accessibilityDescription: "Calendar Sync")
        }

        syncManager = SyncManager()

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
        let googleItem = NSMenuItem(title: "Connect Google Calendar...", action: #selector(connectGoogle), keyEquivalent: "g")
        googleItem.target = self
        menu.addItem(googleItem)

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
        if syncManager.isConfigured {
            statusMenuItem.title = "Status: Ready"
            if let button = statusItem.button {
                button.image = NSImage(systemSymbolName: "calendar.badge.checkmark", accessibilityDescription: "Calendar Sync - Ready")
            }
        } else {
            var missing: [String] = []
            if !syncManager.hasGoogleAuth { missing.append("Google") }
            if !syncManager.icloudCalendarsConfigured { missing.append("iCloud calendar") }
            statusMenuItem.title = "Status: Need \(missing.joined(separator: " & "))"
        }
    }

    private func updateLastSync() {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        lastSyncItem.title = "Last sync: \(formatter.string(from: Date()))"
        updateOrphanMenuItem()
    }

    private func updateOrphanMenuItem() {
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
            let success = await syncManager.authenticateGoogle()
            await MainActor.run {
                if success {
                    showAlert(title: "Google Connected", message: "Successfully connected to Google Calendar.\n\nYou can now select which Google calendars to sync.")
                }
                updateStatus()
            }
        }
    }

    @objc private func selectGoogleCalendars() {
        guard syncManager.hasGoogleAuth else {
            showAlert(title: "Not Connected", message: "Please connect to Google Calendar first.")
            return
        }

        // Refresh calendar list
        Task {
            _ = await syncManager.refreshGoogleCalendars()
            await MainActor.run {
                showGoogleCalendarPicker()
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
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let contentView = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: CGFloat(30 + calendars.count * 24)))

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
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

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
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let contentView = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: CGFloat(30 + calendars.count * 24)))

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
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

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

    @objc private func syncNow() {
        guard syncManager.isConfigured else {
            showAlert(title: "Not Configured", message: "Please connect Google Calendar and select an iCloud calendar first.")
            return
        }

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "Syncing...")
        }
        lastSyncItem.title = "Syncing..."

        Task {
            let result = await syncManager.performSync()
            await MainActor.run {
                updateLastSync()
                switch result {
                case .success:
                    clearErrorState()
                case .failure(let error):
                    showAlert(title: "Sync Failed", message: error.localizedDescription)
                }
            }
        }
    }

    @objc private func toggleAutoSync(_ sender: NSMenuItem) {
        if syncTimer != nil {
            stopAutoSync()
        } else {
            startAutoSync()
        }
    }

    private func startAutoSync() {
        guard syncTimer == nil else { return }
        syncManager.setAutoSyncEnabled(true)
        autoSyncMenuItem.state = .on
        syncTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(syncManager.syncInterval), repeats: true) { [weak self] _ in
            self?.syncNow()
        }
        syncNow() // Initial sync
    }

    private func stopAutoSync() {
        syncTimer?.invalidate()
        syncTimer = nil
        syncManager.setAutoSyncEnabled(false)
        autoSyncMenuItem.state = .off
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

        // Restart timer if running
        if syncTimer != nil {
            syncTimer?.invalidate()
            syncTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(sender.tag), repeats: true) { [weak self] _ in
                self?.syncNow()
            }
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

    @objc private func deleteOrphans() {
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
            Task {
                let deleted = await syncManager.deleteOrphanedEvents()
                await MainActor.run {
                    showAlert(title: "Orphans Deleted", message: "Deleted \(deleted) orphaned event\(deleted == 1 ? "" : "s").")
                    updateOrphanMenuItem()
                }
            }
        }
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

    // MARK: - Error State & Logging

    private func showErrorState(message: String) {
        hasErrorState = true

        // Update icon to show error
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "calendar.badge.exclamationmark", accessibilityDescription: "Calendar Sync - Error")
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
