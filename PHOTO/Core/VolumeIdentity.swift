import Foundation

public struct VolumeCandidate: Equatable, Sendable {
    public var volumeUUID: String?
    public var name: String
    public var rootPath: String
    public var filesystemType: String?
    public var totalBytes: Int64?
    public var freeBytes: Int64?
    public var isRemovable: Bool

    public init(
        volumeUUID: String?,
        name: String,
        rootPath: String,
        filesystemType: String? = nil,
        totalBytes: Int64? = nil,
        freeBytes: Int64? = nil,
        isRemovable: Bool = false
    ) {
        self.volumeUUID = volumeUUID
        self.name = name
        self.rootPath = rootPath
        self.filesystemType = filesystemType
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
        self.isRemovable = isRemovable
    }
}

public enum VolumeIdentity {
    /// Returns the filesystem volume root containing `url`.
    ///
    /// External volumes mounted under `/Volumes/<name>` map to that mount.
    /// The internal/data volumes map to `/`. Tests may override the root when
    /// simulating a removable volume inside a temporary directory.
    public static func root(for url: URL) -> URL {
        let path = url.standardizedFileURL.path
        let components = path.split(separator: "/").map(String.init)
        if components.count >= 2, components[0] == "Volumes" {
            return URL(fileURLWithPath: "/Volumes/\(components[1])", isDirectory: true)
        }
        if components.count >= 3, components[0] == "System", components[1] == "Volumes", components[2] == "Data" {
            return URL(fileURLWithPath: "/", isDirectory: true)
        }
        return URL(fileURLWithPath: "/", isDirectory: true)
    }

    public static func candidate(forRoot root: URL) -> VolumeCandidate {
        let root = root.standardizedFileURL
        let values = try? root.resourceValues(forKeys: [
            .volumeIdentifierKey,
            .volumeLocalizedNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeIsInternalKey,
            .volumeIsRemovableKey,
        ])

        let uuid: String? = {
            guard let identifier = values?.volumeIdentifier else { return nil }
            if let data = identifier as? Data {
                return data.map { String(format: "%02x", $0) }.joined()
            }
            if let number = identifier as? NSNumber {
                return number.stringValue
            }
            if let string = identifier as? String {
                return string
            }
            return "\(identifier)"
        }()
        let fallbackName = root.lastPathComponent.isEmpty ? "Macintosh HD" : root.lastPathComponent
        let name = values?.volumeLocalizedName ?? fallbackName
        let isInternal = values?.volumeIsInternal ?? (root.path == "/")

        return VolumeCandidate(
            volumeUUID: uuid,
            name: name,
            rootPath: root.path,
            filesystemType: isInternal ? "internal" : nil,
            totalBytes: values?.volumeTotalCapacity.map(Int64.init),
            freeBytes: values?.volumeAvailableCapacity.map(Int64.init),
            isRemovable: values?.volumeIsRemovable ?? false
        )
    }

    public static func mountedCandidates() -> [VolumeCandidate] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        return urls.map { candidate(forRoot: $0) }
    }

    public static func markerUUID(at root: URL) -> String? {
        let marker = root.appendingPathComponent(".photo-volume.json")
        guard let data = try? Data(contentsOf: marker),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let uuid = object["volume_uuid"] as? String,
              !uuid.isEmpty
        else { return nil }
        return uuid
    }

    /// Stamps the volume with PHOTO's marker file (containing its
    /// filesystem UUID) the first time the volume is registered, so the
    /// volume can be recognised by marker alone later — even from a
    /// different mount point or machine. Existing markers are never
    /// overwritten. Failure (e.g. read-only volume) is silently ignored.
    public static func writeMarkerIfAbsent(uuid: String, at root: URL) {
        let marker = root.appendingPathComponent(".photo-volume.json")
        guard !uuid.isEmpty, !FileManager.default.fileExists(atPath: marker.path) else { return }
        let object: [String: Any] = ["volume_uuid": uuid, "tool": "PHOTO", "version": 1]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: marker, options: [.atomic])
    }

    public static func relativePath(from root: URL, to file: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let filePath = file.standardizedFileURL.path
        if filePath == rootPath { return "" }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        if filePath.hasPrefix(prefix) {
            return String(filePath.dropFirst(prefix.count))
        }
        return file.lastPathComponent
    }
}
