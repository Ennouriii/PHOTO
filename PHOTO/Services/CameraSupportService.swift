import Foundation

public struct CameraCapabilityReport: Equatable, Sendable {
    public var make: String
    public var model: String
    public var appleModelListAvailable: Bool
    public var appleSupported: Bool?
    public var embeddedPreviewExpected: Bool
    public var notes: String
}

public enum CameraSupportService {
    public static let maxPackBytes: Int64 = 50_000_000
    public static let allowedPackExtensions: Set<String> = ["icc", "icm", "dcp", "json", "xmp", "txt"]

    /// Model list published by the operating system's RAW pipeline, when it
    /// exposes one. `nil` means the OS did not vend a list to this process;
    /// per-file `CIRAWFilter` creation remains the source of truth then.
    public static func appleSupportedModels() -> [String]? {
        guard let filterClass = NSClassFromString("CIRAWFilter") as? NSObject.Type else { return nil }
        let selector = Selector("supportedCameraModels")
        guard filterClass.responds(to: selector) else { return nil }
        guard let result = filterClass.perform(selector)?.takeUnretainedValue() else { return nil }
        if let strings = result as? [String] { return strings }
        if let array = result as? NSArray {
            return array.compactMap { ($0 as? NSString).map(String.init) }
        }
        return nil
    }

    public static func capability(make: String, model: String) -> CameraCapabilityReport {
        let models = appleSupportedModels()
        let needle = "\(make) \(model)".lowercased()
        let supported = models.map { list in
            list.contains { needle.contains($0.lowercased()) || $0.lowercased().contains(model.lowercased()) }
        }
        return CameraCapabilityReport(
            make: make,
            model: model,
            appleModelListAvailable: models != nil,
            appleSupported: supported,
            embeddedPreviewExpected: true,
            notes: models == nil
                ? "The OS did not publish a model list; support is probed per file with CIRAWFilter when a photo is opened in Refine. Embedded previews are read through ImageIO either way."
                : "Full-decode support follows the operating system's published RAW model list."
        )
    }

    @discardableResult
    public static func importPack(
        sourceURL: URL,
        kind: String,
        subject: String,
        licenceRef: String,
        sourceURLString: String? = nil,
        destinationDirectory: URL
    ) throws -> ResourcePackRecord {
        let subjectText = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let licenceText = licenceRef.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !subjectText.isEmpty else { throw MetadataError.message("A resource subject (camera/lens) is required") }
        guard !licenceText.isEmpty else { throw MetadataError.message("A licence/source reference is required") }
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw MetadataError.message("Selected resource file does not exist")
        }
        let ext = sourceURL.pathExtension.lowercased()
        guard allowedPackExtensions.contains(ext) else {
            throw MetadataError.message("Unsupported resource type '.\(ext)'. Import an ICC/DCP profile or a small JSON/XMP/TXT resource.")
        }
        let size = Int64((try FileFingerprint.stat(url: sourceURL)).size)
        guard size > 0 else { throw MetadataError.message("Resource file is empty") }
        guard size <= maxPackBytes else { throw MetadataError.message("Resource exceeds the 50 MB safety limit") }

        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let installedURL = destinationDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
        try FileManager.default.copyItem(at: sourceURL, to: installedURL)

        return ResourcePackRecord(
            kind: kind,
            subject: subjectText,
            sourceURL: sourceURLString ?? sourceURL.path,
            licenceRef: licenceText,
            byteSize: size,
            sha256: try FileFingerprint.sha256Hex(url: sourceURL),
            installPath: installedURL.path,
            status: "installed",
            installedAt: ISO8601Clock.nowString()
        )
    }

    public static func removePackFile(_ pack: ResourcePackRecord) {
        guard let path = pack.installPath else { return }
        try? FileManager.default.removeItem(atPath: path)
    }
}
