import Foundation

public struct IngestSummary: Equatable, Sendable {
    public var jobID: String
    public var volumeID: String
    public var filesSeen: Int
    public var filesIndexed: Int
    public var filesCopied: Int
    public var filesVerified: Int
    public var errors: [String]
}

public enum IngestService {
    public static let supportedExtensions: Set<String> = [
        "jpg", "jpeg", "raf", "nef", "cr2", "cr3", "arw", "dng", "tif", "tiff",
        "heic", "heif", "rw2", "orf", "pef", "srw", "x3f",
    ]

    public static func enumerateImages(in folder: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isHiddenKey]
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            return []
        }
        var result: [URL] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isHiddenKey])
            guard values?.isRegularFile == true, values?.isHidden != true else { continue }
            if supportedExtensions.contains(url.pathExtension.lowercased()) {
                result.append(url)
            }
        }
        return result.sorted { $0.path < $1.path }
    }

    /// Scans files in place, or copies them to `copyDestinationRoot` with
    /// SHA-256 verification before indexing the destination copies.
    /// Originals are never moved or deleted.
    public static func scan(
        folderURL: URL,
        volumeRootOverride: URL? = nil,
        copyDestinationRoot: URL? = nil,
        store: CatalogStore
    ) async throws -> IngestSummary {
        let jobID = UUID().uuidString
        let sourceVolumeRoot = volumeRootOverride ?? VolumeIdentity.root(for: folderURL)
        let sourceCandidate = VolumeIdentity.candidate(forRoot: sourceVolumeRoot)
        let sourceVolumeID = try await store.registerVolume(sourceCandidate)
        let kind = copyDestinationRoot == nil ? "scan" : "copy-ingest"
        try await store.beginIngestJob(id: jobID, kind: kind, volumeID: sourceVolumeID)

        let files = enumerateImages(in: folderURL)
        var indexed = 0
        var copied = 0
        var verified = 0
        var errors: [String] = []
        var primaryVolumeID = sourceVolumeID

        for sourceURL in files {
            do {
                var indexURL = sourceURL
                var sha256: String?
                var didCopy = false
                var didVerify = false

                if let copyDestinationRoot {
                    let relative = VolumeIdentity.relativePath(from: folderURL, to: sourceURL)
                    let destinationURL = copyDestinationRoot.appendingPathComponent(relative)
                    try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if FileManager.default.fileExists(atPath: destinationURL.path) {
                        let sourceSHA = try FileFingerprint.sha256Hex(url: sourceURL)
                        let destinationSHA = try FileFingerprint.sha256Hex(url: destinationURL)
                        guard sourceSHA == destinationSHA else {
                            errors.append("\(sourceURL.lastPathComponent): destination exists with different contents; skipped")
                            continue
                        }
                        sha256 = sourceSHA
                        didVerify = true
                    } else {
                        try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
                        let sourceSHA = try FileFingerprint.sha256Hex(url: sourceURL)
                        let destinationSHA = try FileFingerprint.sha256Hex(url: destinationURL)
                        guard sourceSHA == destinationSHA else {
                            try? FileManager.default.removeItem(at: destinationURL)
                            errors.append("\(sourceURL.lastPathComponent): copied file failed SHA-256 verification and was removed")
                            continue
                        }
                        sha256 = sourceSHA
                        didCopy = true
                        didVerify = true
                    }
                    indexURL = destinationURL
                }

                let indexedVolumeRoot = copyDestinationRoot == nil ? sourceVolumeRoot : VolumeIdentity.root(for: indexURL)
                let candidate = VolumeIdentity.candidate(forRoot: indexedVolumeRoot)
                let volumeID = try await store.registerVolume(candidate)
                if indexed == 0 { primaryVolumeID = volumeID }

                let relativePath = VolumeIdentity.relativePath(from: indexedVolumeRoot, to: indexURL)
                let folderRelativePath = parentPath(of: relativePath)
                let folderID = try await store.folderID(volumeID: volumeID, relativePath: folderRelativePath)
                let stat = try FileFingerprint.stat(url: indexURL)
                let imageMetadata = BrowsePipeline.readImageMetadata(url: indexURL)
                let metadata = MetadataService.loadMetadata(for: indexURL)
                let cameraBodyID = try await store.matchingCameraBodyID(make: imageMetadata.make, model: imageMetadata.model)
                let fastFingerprint = try? FileFingerprint.fastFingerprint(url: indexURL, fileSize: stat.size, mtimeNS: stat.mtimeNS)

                let record = AssetRecord(
                    volumeID: volumeID,
                    folderID: folderID,
                    relativePath: relativePath,
                    filename: indexURL.lastPathComponent,
                    fileExtension: indexURL.pathExtension.lowercased(),
                    kind: AssetKind.fromExtension(indexURL.pathExtension),
                    fileSize: stat.size,
                    mtimeNS: stat.mtimeNS,
                    captureTime: imageMetadata.captureTime,
                    cameraBodyID: cameraBodyID,
                    cameraMake: imageMetadata.make,
                    cameraModel: imageMetadata.model,
                    rating: metadata.rating,
                    colourLabelID: metadata.colourLabel?.rawValue,
                    externalLabelRaw: metadata.externalLabelRaw,
                    flag: metadata.flag,
                    fingerprintFast: fastFingerprint,
                    fingerprintSHA256: sha256,
                    ingestJobID: jobID,
                    firstIndexedAt: ISO8601Clock.nowString(),
                    lastSeenAt: ISO8601Clock.nowString()
                )
                let stored = try await store.upsertAsset(record)
                try await store.replaceMetadata(
                    assetID: stored.id,
                    metadata: metadata,
                    sourceHash: MetadataService.sourceMetadataHash(for: indexURL)
                )
                indexed += 1
                if didCopy { copied += 1 }
                if didVerify { verified += 1 }
            } catch {
                errors.append("\(sourceURL.lastPathComponent): \(error.localizedDescription)")
            }
        }

        try await store.finishIngestJob(id: jobID, seen: files.count, copied: copied, verified: verified, errors: errors)
        return IngestSummary(jobID: jobID, volumeID: primaryVolumeID, filesSeen: files.count, filesIndexed: indexed, filesCopied: copied, filesVerified: verified, errors: errors)
    }

    static func parentPath(of relativePath: String) -> String {
        let components = relativePath.split(separator: "/")
        guard components.count > 1 else { return "" }
        return components.dropLast().joined(separator: "/")
    }
}
