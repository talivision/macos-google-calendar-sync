import Foundation

public enum ManagedSyncDirection: String, Codable, Equatable {
    case googleToICloud
    case icloudToGoogle
}

public struct ManagedSyncRecord: Codable, Equatable {
    public var direction: ManagedSyncDirection
    public var sourceCalendarId: String
    public var sourceEventId: String
    public var mirrorEventId: String

    public init(
        direction: ManagedSyncDirection,
        sourceCalendarId: String,
        sourceEventId: String,
        mirrorEventId: String
    ) {
        self.direction = direction
        self.sourceCalendarId = sourceCalendarId
        self.sourceEventId = sourceEventId
        self.mirrorEventId = mirrorEventId
    }
}
