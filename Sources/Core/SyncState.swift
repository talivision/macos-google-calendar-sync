import Foundation

/// Represents the persistent mirror ownership state for app-managed sync calendars.
public struct SyncState: Codable, Equatable {
    /// Mirrors the app currently owns in the dedicated sync calendars.
    public var managedMirrors: [ManagedMirrorRecord] = []

    public init() {}

    // Custom decoding to handle missing or legacy fields with defaults.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        managedMirrors = try container.decodeIfPresent([ManagedMirrorRecord].self, forKey: .managedMirrors) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case managedMirrors
    }
}

/// Manages persistence of SyncState to disk
public enum SyncStatePersistence {
    /// Default directory for sync state storage
    public static var defaultDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("CalendarSync")
    }

    /// Default file path for sync state
    public static var defaultFilePath: URL {
        return defaultDirectory.appendingPathComponent("sync_state.json")
    }

    /// Loads sync state from the specified file
    /// - Parameter file: URL to the sync state file
    /// - Returns: Loaded SyncState or a new empty state if file doesn't exist/is invalid
    public static func load(from file: URL = defaultFilePath) -> SyncState {
        guard let data = try? Data(contentsOf: file),
              let state = try? JSONDecoder().decode(SyncState.self, from: data) else {
            return SyncState()
        }
        return state
    }

    /// Saves sync state to the specified file
    /// - Parameters:
    ///   - state: The SyncState to save
    ///   - file: URL to save to
    /// - Returns: true if save succeeded
    @discardableResult
    public static func save(_ state: SyncState, to file: URL = defaultFilePath) -> Bool {
        // Ensure directory exists
        let directory = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        guard let data = try? JSONEncoder().encode(state) else {
            return false
        }

        do {
            try data.write(to: file)
            return true
        } catch {
            return false
        }
    }

    /// Deletes the sync state file
    /// - Parameter file: URL to the sync state file
    public static func delete(at file: URL = defaultFilePath) {
        try? FileManager.default.removeItem(at: file)
    }
}
