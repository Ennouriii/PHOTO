import Foundation

public enum RelinkService {
    /// Generates scored candidates for `assets` among image files under
    /// `replacementFolder`. Nothing is relinked by generation; applying a
    /// candidate is a separate, explicit step.
    public static func generateCandidates(
        assets: [AssetRecord],
        volumesByID: [String: VolumeRecord],
        replacementFolder: URL,
        volumeRoot: URL,
        store: CatalogStore
    ) async throws -> [RelinkCandidateRecord] {
        let candidateVolume = VolumeIdentity.candidate(forRoot: volumeRoot)
        let candidateVolumeID = try await store.registerVolume(candidateVolume)
        let markerUUID = VolumeIdentity.markerUUID(at: volumeRoot)
        let files = IngestService.enumerateImages(in: replacementFolder)
        let filesByName = Dictionary(grouping: files) { $0.lastPathComponent.lowercased() }

        var allCandidates: [RelinkCandidateRecord] = []

        for asset in assets {
            guard let sameName = filesByName[asset.filename.lowercased()] else { continue }
            let oldVolume = volumesByID[asset.volumeID]

            for fileURL in sameName {
                let relativePath = VolumeIdentity.relativePath(from: volumeRoot, to: fileURL)
                let stat = try? FileFingerprint.stat(url: fileURL)
                let sizeMatch = stat.map { $0.size == asset.fileSize } ?? false
                let mtimeMatch = stat.map { $0.mtimeNS == asset.mtimeNS } ?? false

                var evidence = RelinkEvidence()
                evidence.volumeUUIDMatch = oldVolume?.volumeUUID != nil && oldVolume?.volumeUUID == candidateVolume.volumeUUID
                evidence.markerUUIDMatch = oldVolume?.volumeUUID != nil && markerUUID == oldVolume?.volumeUUID
                evidence.volumeNameMatch = oldVolume?.name == candidateVolume.name
                evidence.relativePathExact = relativePath == asset.relativePath
                evidence.filenameMatch = true
                evidence.sizeMatch = sizeMatch
                evidence.mtimeMatch = mtimeMatch
                evidence.filenameAndSizeInRenamedFolder = !evidence.relativePathExact && sizeMatch

                if sizeMatch, let fast = asset.fingerprintFast,
                   let candidateFast = try? FileFingerprint.fastFingerprint(url: fileURL) {
                    evidence.fastFingerprintMatch = fast == candidateFast
                }

                // Full SHA-256 is tier-3: compute it for the candidate only
                // when cheaper tiers already point at this file.
                if sizeMatch && (evidence.fastFingerprintMatch || evidence.relativePathExact),
                   let candidateSHA = try? FileFingerprint.sha256Hex(url: fileURL) {
                    if let storedSHA = asset.fingerprintSHA256 {
                        evidence.sha256Match = storedSHA == candidateSHA
                    } else if let oldRoot = oldVolume?.rootPath {
                        let oldURL = URL(fileURLWithPath: oldRoot).appendingPathComponent(asset.relativePath)
                        if let oldSHA = try? FileFingerprint.sha256Hex(url: oldURL) {
                            evidence.sha256Match = oldSHA == candidateSHA
                        }
                    }
                }

                let scored = RelinkScorer.score(evidence: evidence)
                let candidate = RelinkCandidateRecord(
                    assetID: asset.id,
                    candidateVolumeID: candidateVolumeID,
                    candidatePath: relativePath,
                    score: scored.score,
                    breakdown: scored.breakdown
                )
                try await store.insertRelinkCandidate(candidate)
                allCandidates.append(candidate)
            }
        }

        return allCandidates.sorted { ($0.assetID, -$0.score, $0.candidatePath) < ($1.assetID, -$1.score, $1.candidatePath) }
    }

    public static func decision(for candidates: [RelinkCandidateRecord]) -> RelinkDecision {
        let scores = candidates.map(\.score).sorted(by: >)
        guard let top = scores.first else { return .insufficient }
        return RelinkScorer.decision(topScore: top, secondScore: scores.dropFirst().first)
    }

    @discardableResult
    public static func apply(
        candidate: RelinkCandidateRecord,
        to asset: AssetRecord,
        store: CatalogStore
    ) async throws -> AssetRecord {
        guard let volumeID = candidate.candidateVolumeID else {
            throw MetadataError.message("Relink candidate has no volume")
        }
        let folderPath = IngestService.parentPath(of: candidate.candidatePath)
        let folderID = try await store.folderID(volumeID: volumeID, relativePath: folderPath)
        try await store.relinkAsset(id: asset.id, volumeID: volumeID, folderID: folderID, relativePath: candidate.candidatePath)
        try await store.setRelinkCandidateStatus(id: candidate.id, status: "confirmed")
        guard let updated = try await store.asset(id: asset.id) else {
            throw MetadataError.message("Relinked asset disappeared from catalog")
        }
        return updated
    }
}
