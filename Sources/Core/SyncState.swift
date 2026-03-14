import Foundation

/// Represents the persistent state of sync mappings between iCloud and Google events
public struct SyncState: Codable, Equatable {
    /// Maps iCloud sync keys to Google event IDs
    public var icloudToGoogle: [String: String] = [:]

    /// Maps Google event IDs to iCloud sync keys
    public var googleToICloud: [String: String] = [:]

    /// iCloud sync keys that originated from iCloud (not Google)
    public var icloudOriginated: Set<String> = []

    /// Google events user deleted from "Google" calendar - don't re-sync
    public var suppressedGoogleEvents: Set<String> = []

    /// Provenance for managed sync-calendar outputs so deselection can reconcile, not orphan.
    public var managedSyncRecords: [ManagedSyncRecord] = []

    public init() {}

    // Custom decoding to handle missing fields with defaults
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        icloudToGoogle = try container.decodeIfPresent([String: String].self, forKey: .icloudToGoogle) ?? [:]
        googleToICloud = try container.decodeIfPresent([String: String].self, forKey: .googleToICloud) ?? [:]
        icloudOriginated = try container.decodeIfPresent(Set<String>.self, forKey: .icloudOriginated) ?? []
        suppressedGoogleEvents = try container.decodeIfPresent(Set<String>.self, forKey: .suppressedGoogleEvents) ?? []
        managedSyncRecords = try container.decodeIfPresent([ManagedSyncRecord].self, forKey: .managedSyncRecords) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case icloudToGoogle, googleToICloud, icloudOriginated, suppressedGoogleEvents, managedSyncRecords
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
