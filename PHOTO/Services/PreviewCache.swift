import Foundation
import ImageIO

/// Persistent on-disk preview cache (v1.1, Directive §2).
///
/// Previews are JPEG files keyed by source identity
/// (path + size + modification time + requested pixel size). A hit never
/// touches the source file, so cached previews remain browsable while the
/// original's volume is disconnected; a changed source produces a new key
/// (stale entries are left for LRU eviction, never served). The cache is
/// strictly disposable — originals and the catalog remain authoritative.
public final class PreviewCache: @unchecked Sendable {
    public struct RecordedEntry: Sendable {
        public var assetID: String
        public var kind: String
        public var relativePath: String
        public var byteSize: Int64
        public var width: Int
        public var height: Int
        public var sourceFingerprint: String
    }

    /// cache_files.kind values constrained by the schema CHECK list.
    public static func kind(forMaxPixelSize maxPixelSize: Int) -> String {
        if maxPixelSize <= 256 { return "thumb256" }
        if maxPixelSize <= 512 { return "thumb512" }
        if maxPixelSize <= 1600 { return "preview1600" }
        return "preview2560"
    }

    public let directory: URL
    /// Maximum total cache size in bytes; 0 means unlimited.
    public var maxBytes: Int64

    private let lock = NSLock()
    private let onRecord: ((RecordedEntry) -> Void)?
    private let onEvict: ((String) -> Void)?

    public init(
        directory: URL,
        maxBytes: Int64,
        onRecord: ((RecordedEntry) -> Void)? = nil,
        onEvict: ((String) -> Void)? = nil
    ) {
        self.directory = directory
        self.maxBytes = maxBytes
        self.onRecord = onRecord
        self.onEvict = onEvict
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Returns the cached preview for an asset, generating and storing it
    /// on a miss. When the source file is reachable its live stat drives
    /// the key (so replacements invalidate); when it is not (volume
    /// offline), the catalogued size/mtime from the asset record is used,
    /// which is what makes offline hits possible.
    public func image(for asset: AssetRecord, sourceURL: URL, maxPixelSize: Int) -> CGImage? {
        lock.lock()
        defer { lock.unlock() }

        let live = liveStat(path: sourceURL.path)
        let size = live?.size ?? asset.fileSize
        let mtimeNS = live?.mtimeNS ?? asset.mtimeNS
        let key = cacheKey(sourcePath: sourceURL.path, size: size, mtimeNS: mtimeNS, maxPixelSize: maxPixelSize)
        let fileName = "\(key).jpg"
        let fileURL = directory.appendingPathComponent(fileName)

        if let cached = loadImage(url: fileURL) {
            touch(url: fileURL)
            return cached
        }

        guard let generated = generate(sourceURL: sourceURL, maxPixelSize: maxPixelSize) else {
            return nil
        }
        if let data = ExportService.jpegData(image: generated, quality: 0.85) {
            store(data: data, at: fileURL)
            onRecord?(RecordedEntry(
                assetID: asset.id,
                kind: Self.kind(forMaxPixelSize: maxPixelSize),
                relativePath: fileName,
                byteSize: Int64(data.count),
                width: generated.width,
                height: generated.height,
                sourceFingerprint: key
            ))
            evictIfNeededLocked()
        }
        return generated
    }

    public func currentSizeBytes() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return cacheFilesLocked().reduce(Int64(0)) { $0 + $1.bytes }
    }

    /// Deletes every cached preview file. Catalog record cleanup is the
    /// caller's responsibility (the evict handler fires per file).
    public func clearAll() {
        lock.lock()
        defer { lock.unlock() }
        for file in cacheFilesLocked() {
            try? FileManager.default.removeItem(at: file.url)
            onEvict?(file.name)
        }
    }

    // MARK: - Internals (lock held)

    /// Fresh stat via FileManager attributes. (URL resource values can be
    /// cached per URL instance and would hide a just-replaced source file.)
    private func liveStat(path: String) -> (size: Int64, mtimeNS: Int64)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attributes[.size] as? NSNumber)?.int64Value,
              let date = attributes[.modificationDate] as? Date
        else { return nil }
        return (size, Int64((date.timeIntervalSince1970 * 1_000_000_000).rounded()))
    }

    private func cacheKey(sourcePath: String, size: Int64, mtimeNS: Int64, maxPixelSize: Int) -> String {
        let material = "v1|\(sourcePath)|\(size)|\(mtimeNS)|\(maxPixelSize)"
        return FileFingerprint.sha256Hex(data: Data(material.utf8))
    }

    private func generate(sourceURL: URL, maxPixelSize: Int) -> CGImage? {
        if AssetKind.fromExtension(sourceURL.pathExtension).isRaw {
            // RAW: embedded preview only — browsing must never full-decode.
            return BrowsePipeline.embeddedPreview(url: sourceURL, maxPixelSize: maxPixelSize)
        }
        return BrowsePipeline.thumbnail(url: sourceURL, maxPixelSize: maxPixelSize)
    }

    private func loadImage(url: URL) -> CGImage? {
        guard FileManager.default.fileExists(atPath: url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private func store(data: Data, at url: URL) {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: url, options: [.atomic])
    }

    private func touch(url: URL) {
        try? FileManager.default.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: url.path
        )
    }

    private func cacheFilesLocked() -> [(url: URL, name: String, bytes: Int64, mtime: Date)] {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.filter { $0.hasSuffix(".jpg") }.compactMap { name in
            let url = directory.appendingPathComponent(name)
            guard let attributes = try? manager.attributesOfItem(atPath: url.path) else { return nil }
            let bytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            let mtime = (attributes[.modificationDate] as? Date) ?? .distantPast
            return (url: url, name: name, bytes: bytes, mtime: mtime)
        }
    }

    private func evictIfNeededLocked() {
        guard maxBytes > 0 else { return }
        var files = cacheFilesLocked().sorted { $0.mtime < $1.mtime }
        var total = files.reduce(Int64(0)) { $0 + $1.bytes }
        while total > maxBytes, files.count > 1 {
            let victim = files.removeFirst()
            try? FileManager.default.removeItem(at: victim.url)
            total -= victim.bytes
            onEvict?(victim.name)
        }
    }
}
