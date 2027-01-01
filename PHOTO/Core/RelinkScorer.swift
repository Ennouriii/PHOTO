import Foundation

public struct RelinkEvidence: Equatable, Sendable {
    public var volumeUUIDMatch = false
    public var markerUUIDMatch = false
    public var volumeNameMatch = false
    public var relativePathExact = false
    public var filenameAndSizeInRenamedFolder = false
    public var sizeMatch = false
    public var mtimeMatch = false
    public var fastFingerprintMatch = false
    public var sha256Match = false
    public var filenameMatch = false

    public init() {}
}

public struct RelinkScore: Equatable, Sendable {
    public var score: Int
    public var breakdown: [String: Int]
}

public enum RelinkDecision: String, Codable, Sendable {
    case autoLinkable
    case needsConfirmation
    case ambiguous
    case insufficient
}

public enum RelinkScorer {
    /// Implements the approved scoring table from docs/06. A filename alone
    /// is worth only five points and can therefore never link a file.
    public static func score(evidence: RelinkEvidence) -> RelinkScore {
        var breakdown: [String: Int] = [:]
        let volumeIdentityPoints = min(40, (evidence.volumeUUIDMatch ? 40 : 0) + (evidence.markerUUIDMatch ? 40 : 0))
        if volumeIdentityPoints > 0 { breakdown["volumeIdentity"] = volumeIdentityPoints }
        if evidence.volumeNameMatch { breakdown["volumeName"] = 10 }
        if evidence.relativePathExact { breakdown["relativePath"] = 30 }
        if evidence.filenameAndSizeInRenamedFolder { breakdown["renamedFolder"] = 15 }
        if evidence.sizeMatch { breakdown["size"] = 15 }
        if evidence.mtimeMatch { breakdown["mtime"] = 5 }
        if evidence.fastFingerprintMatch { breakdown["fastFingerprint"] = 20 }
        if evidence.sha256Match { breakdown["sha256"] = 50 }
        if evidence.filenameMatch { breakdown["filename"] = 5 }

        let total = breakdown.values.reduce(0, +)
        return RelinkScore(score: min(100, total), breakdown: breakdown)
    }

    public static func decision(topScore: Int, secondScore: Int?) -> RelinkDecision {
        guard topScore >= 60 else { return .insufficient }
        if let secondScore, topScore - secondScore <= 10 {
            return .ambiguous
        }
        return topScore >= 90 ? .autoLinkable : .needsConfirmation
    }
}
