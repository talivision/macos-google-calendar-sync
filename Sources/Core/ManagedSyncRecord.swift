import Foundation

public enum ManagedMirrorDirection: String, Codable, Equatable {
    case googleToICloud
    case icloudToGoogle
}

public struct ManagedMirrorRecord: Codable, Equatable {
    public var direction: ManagedMirrorDirection
    public var sourceKey: String
    public var mirrorEventId: String
    public var fingerprint: String

    public init(
        direction: ManagedMirrorDirection,
        sourceKey: String,
        mirrorEventId: String,
        fingerprint: String
    ) {
        self.direction = direction
        self.sourceKey = sourceKey
        self.mirrorEventId = mirrorEventId
        self.fingerprint = fingerprint
    }
}
