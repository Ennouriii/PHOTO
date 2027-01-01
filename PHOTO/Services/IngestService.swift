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

public enum ImportMode: String, Sendable, CaseIterable {
    case copyToLibrary = "Copy to Library"
    case addInPlace = "Add in Place"
}

public enum ImportOrganize: Sendable, Equatable {
    case none
    case byDate
    case subfolder(String)
}

public enum ImportOrganizeKind: String, Sendable, CaseIterable {
    case none = "Destination Folder Only"
    case byDate = "Date Folders (YYYY/MM/Date)"
    case subfolder = "Into Subfolder"
}

public enum ImportFileTypeFilter: String, Sendable, CaseIterable {
    case all = "All Photos"
    case rawOnly = "RAW Only"
    case jpegOnly = "JPEG Only"
}

/// One photo found on a source card/folder during import review.
/// Not persisted — becomes a catalog asset only after a verified copy
/// (or an explicit Add in Place).
public struct ImportCandidate: Identifiable, Sendable {
    public var id: String { url.path }
    public var url: URL
    public var filename: String
    public var fileExtension: String
    public var kind: AssetKind
    public var fileSize: Int64
    public var mtimeNS: Int64
    public var captureTime: String?
    public var alreadyImported: Bool

    public init(url: URL, filename: String, fileExtension: String, kind: AssetKind, fileSize: Int64, mtimeNS: Int64, captureTime: String?, alreadyImported: Bool = false) {
        self.url = url
        self.filename = filename
        self.fileExtension = fileExtension
        self.kind = kind
        self.fileSize = fileSize
        self.mtimeNS = mtimeNS
        self.captureTime = captureTime
        self.alreadyImported = alreadyImported
    }
}

public struct ImportReport: Sendable {
    public var copied = 0
    public var indexedInPlace = 0
    public var skippedExistingVerified = 0
    public var skippedDifferentAtDestination = 0
    public var failed = 0
    public var cancelled = false
    public var errors: [String] = []
    public var newAssetIDs: [String] = []
    public init() {}
}

public struct ImportSourceVolume: Identifiable, Sendable {
    public var id: String { candidate.rootPath }
    public var candidate: VolumeCandidate
    public var isRemovable: Bool
    public var isCardLike: Bool
    public var photoCount: Int?

    public init(candidate: VolumeCandidate, isRemovable: Bool, isCardLike: Bool, photoCount: Int?) {
        self.candidate = candidate
        self.isRemovable = isRemovable
        self.isCardLike = isCardLike
        self.photoCount = photoCount
    }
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
                let stored = try await indexFile(at: indexURL, volumeRoot: indexedVolumeRoot, jobID: jobID, sha256: sha256, store: store)
                if indexed == 0 { primaryVolumeID = stored.volumeID }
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

    /// Registers volume/folder and stores one asset + its metadata.
    /// Shared by scan-in-place, copy-ingest and the import review flow.
    private static func indexFile(at indexURL: URL, volumeRoot: URL, jobID: String, sha256: String?, store: CatalogStore) async throws -> AssetRecord {
        let candidate = VolumeIdentity.candidate(forRoot: volumeRoot)
        let volumeID = try await store.registerVolume(candidate)
        let relativePath = VolumeIdentity.relativePath(from: volumeRoot, to: indexURL)
        let folderID = try await store.folderID(volumeID: volumeID, relativePath: parentPath(of: relativePath))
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
        return stored
    }

    /// Enumerates review candidates on a card/folder without indexing
    /// anything. Metadata reads are ImageIO property reads only — no
    /// full decode happens here.
    public static func scanCandidates(sourceURL: URL) -> [ImportCandidate] {
        enumerateImages(in: sourceURL).map { url in
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            let modified = attrs?[.modificationDate] as? Date
            let mtimeNS = modified.map { Int64(($0.timeIntervalSince1970 * 1_000_000_000).rounded()) } ?? 0
            return ImportCandidate(
                url: url,
                filename: url.lastPathComponent,
                fileExtension: url.pathExtension.lowercased(),
                kind: AssetKind.fromExtension(url.pathExtension),
                fileSize: size,
                mtimeNS: mtimeNS,
                captureTime: BrowsePipeline.readImageMetadata(url: url).captureTime
            )
        }
    }

    private static func organizeDate(captureDate: String?, modificationDate: Date) -> Date {
        if let captureDate {
            let formatter = ISO8601DateFormatter()
            if let date = formatter.date(from: captureDate) { return date }
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: captureDate) { return date }
        }
        return modificationDate
    }

    /// Destination-relative path for one imported file under an organize rule.
    public static func organizeRelativePath(filename: String, captureDate: String?, modificationDate: Date, organize: ImportOrganize) -> String {
        switch organize {
        case .none:
            return filename
        case .subfolder(let name):
            let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
            return clean.isEmpty ? filename : "\(clean)/\(filename)"
        case .byDate:
            let date = organizeDate(captureDate: captureDate, modificationDate: modificationDate)
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "yyyy/MM/yyyy-MM-dd"
            return "\(formatter.string(from: date))/\(filename)"
        }
    }

    /// Copies (verified) or indexes the selected candidates. Existing
    /// destination files are never overwritten: identical contents are
    /// re-verified and indexed, different contents are skipped+reported.
    public static func importCopy(
        candidates: [ImportCandidate],
        selectedIDs: Set<String>,
        destinationRoot: URL?,
        organize: ImportOrganize,
        mode: ImportMode,
        store: CatalogStore,
        progress: (@Sendable (Int, Int) -> Void)? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) async throws -> ImportReport {
        let selected = candidates.filter { selectedIDs.contains($0.id) }
        var report = ImportReport()
        guard !selected.isEmpty else { return report }

        let jobID = UUID().uuidString
        let sourceRoot = VolumeIdentity.root(for: selected[0].url)
        let sourceVolumeID = try await store.registerVolume(VolumeIdentity.candidate(forRoot: sourceRoot))
        try await store.beginIngestJob(id: jobID, kind: mode == .copyToLibrary ? "import-copy" : "import-add", volumeID: sourceVolumeID)

        var verified = 0
        for (index, candidate) in selected.enumerated() {
            if isCancelled?() == true {
                report.cancelled = true
                break
            }
            do {
                var indexURL = candidate.url
                var sha256: String?
                if mode == .copyToLibrary {
                    guard let destinationRoot else {
                        report.failed += 1
                        report.errors.append("\(candidate.filename): no destination folder chosen")
                        progress?(index + 1, selected.count)
                        continue
                    }
                    let modified = Date(timeIntervalSince1970: Double(candidate.mtimeNS) / 1_000_000_000)
                    let relative = organizeRelativePath(filename: candidate.filename, captureDate: candidate.captureTime, modificationDate: modified, organize: organize)
                    let destURL = destinationRoot.appendingPathComponent(relative)
                    try FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if FileManager.default.fileExists(atPath: destURL.path) {
                        let sourceSHA = try FileFingerprint.sha256Hex(url: candidate.url)
                        let destSHA = try FileFingerprint.sha256Hex(url: destURL)
                        guard sourceSHA == destSHA else {
                            report.skippedDifferentAtDestination += 1
                            report.errors.append("\(candidate.filename): different file already at destination; skipped, nothing overwritten")
                            progress?(index + 1, selected.count)
                            continue
                        }
                        sha256 = sourceSHA
                        verified += 1
                        report.skippedExistingVerified += 1
                    } else {
                        try FileManager.default.copyItem(at: candidate.url, to: destURL)
                        let sourceSHA = try FileFingerprint.sha256Hex(url: candidate.url)
                        let destSHA = try FileFingerprint.sha256Hex(url: destURL)
                        guard sourceSHA == destSHA else {
                            try? FileManager.default.removeItem(at: destURL)
                            report.failed += 1
                            report.errors.append("\(candidate.filename): copy failed SHA-256 verification and was removed")
                            progress?(index + 1, selected.count)
                            continue
                        }
                        sha256 = sourceSHA
                        verified += 1
                        report.copied += 1
                    }
                    indexURL = destURL
                }
                let stored = try await indexFile(at: indexURL, volumeRoot: VolumeIdentity.root(for: indexURL), jobID: jobID, sha256: sha256, store: store)
                report.newAssetIDs.append(stored.id)
                if mode == .addInPlace { report.indexedInPlace += 1 }
            } catch {
                report.failed += 1
                report.errors.append("\(candidate.filename): \(error.localizedDescription)")
            }
            progress?(index + 1, selected.count)
        }

        try await store.finishIngestJob(id: jobID, seen: selected.count, copied: report.copied, verified: verified, errors: report.errors)
        return report
    }

    static func parentPath(of relativePath: String) -> String {
        let components = relativePath.split(separator: "/")
        guard components.count > 1 else { return "" }
        return components.dropLast().joined(separator: "/")
    }
}
