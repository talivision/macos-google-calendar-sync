import Foundation

/// Application settings for CalendarSync
public struct AppSettings: Codable, Equatable {
    public var syncInterval: Int = 30
    public var autoSyncEnabled: Bool = true
    public var syncAllICloudCalendars: Bool = false
    public var syncAllGoogleCalendars: Bool = true
    public var selectedICloudCalendarIds: [String] = []
    public var selectedGoogleCalendarIds: [String] = []
    public var allGoogleCalendarIds: [String] = []
    public var icloudSyncCalendarId: String?
    public var googleSyncCalendarId: String?
    public var lastSuccessfulSyncAt: Date?

    // Migration support for old field name
    public var googleDestinationCalendarId: String?

    public init() {}

    // Custom decoding to handle missing fields with defaults
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        syncInterval = try container.decodeIfPresent(Int.self, forKey: .syncInterval) ?? 30
        autoSyncEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoSyncEnabled) ?? true
        syncAllICloudCalendars = try container.decodeIfPresent(Bool.self, forKey: .syncAllICloudCalendars) ?? false
        syncAllGoogleCalendars = try container.decodeIfPresent(Bool.self, forKey: .syncAllGoogleCalendars) ?? true
        selectedICloudCalendarIds = try container.decodeIfPresent([String].self, forKey: .selectedICloudCalendarIds) ?? []
        selectedGoogleCalendarIds = try container.decodeIfPresent([String].self, forKey: .selectedGoogleCalendarIds) ?? []
        allGoogleCalendarIds = try container.decodeIfPresent([String].self, forKey: .allGoogleCalendarIds) ?? []
        icloudSyncCalendarId = try container.decodeIfPresent(String.self, forKey: .icloudSyncCalendarId)
        googleSyncCalendarId = try container.decodeIfPresent(String.self, forKey: .googleSyncCalendarId)
        lastSuccessfulSyncAt = try container.decodeIfPresent(Date.self, forKey: .lastSuccessfulSyncAt)
        googleDestinationCalendarId = try container.decodeIfPresent(String.self, forKey: .googleDestinationCalendarId)
    }

    private enum CodingKeys: String, CodingKey {
        case syncInterval, autoSyncEnabled, syncAllICloudCalendars, syncAllGoogleCalendars
        case selectedICloudCalendarIds, selectedGoogleCalendarIds, allGoogleCalendarIds
        case icloudSyncCalendarId, googleSyncCalendarId, googleDestinationCalendarId
        case lastSuccessfulSyncAt
    }

    /// Migrates old settings format to new format
    public mutating func migrate() {
        // Migrate old googleDestinationCalendarId to icloudSyncCalendarId
        if icloudSyncCalendarId == nil, let oldId = googleDestinationCalendarId {
            icloudSyncCalendarId = oldId
            googleDestinationCalendarId = nil
        }
    }
}

/// Manages persistence of AppSettings to disk
public enum SettingsPersistence {
    /// Default directory for settings storage
    public static var defaultDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("CalendarSync")
    }

    /// Default file path for settings
    public static var defaultFilePath: URL {
        return defaultDirectory.appendingPathComponent("settings.json")
    }

    /// Loads settings from the specified file
    /// - Parameter file: URL to the settings file
    /// - Returns: Loaded AppSettings or default settings if file doesn't exist/is invalid
    public static func load(from file: URL = defaultFilePath) -> AppSettings {
        guard let data = try? Data(contentsOf: file),
              var settings = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        settings.migrate()
        return settings
    }

    /// Saves settings to the specified file
    /// - Parameters:
    ///   - settings: The AppSettings to save
    ///   - file: URL to save to
    /// - Returns: true if save succeeded
    @discardableResult
    public static func save(_ settings: AppSettings, to file: URL = defaultFilePath) -> Bool {
        // Ensure directory exists
        let directory = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        guard let data = try? JSONEncoder().encode(settings) else {
            return false
        }

        do {
            try data.write(to: file)
            return true
        } catch {
            return false
        }
    }
}
