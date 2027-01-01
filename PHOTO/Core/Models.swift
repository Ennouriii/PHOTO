import Foundation

public enum ISO8601Clock {
    public static func nowString() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: Date())
    }
}

public enum AssetKind: String, Codable, Sendable, CaseIterable {
    case jpeg
    case raw
    case tiff
    case heic
    case dng
    case other

    public static func fromExtension(_ rawExtension: String) -> AssetKind {
        switch rawExtension.lowercased() {
        case "jpg", "jpeg":
            return .jpeg
        case "raf", "nef", "cr2", "cr3", "arw", "rw2", "orf", "pef", "srw", "x3f":
            return .raw
        case "tif", "tiff":
            return .tiff
        case "heic", "heif":
            return .heic
        case "dng":
            return .dng
        default:
            return .other
        }
    }

    public var isRaw: Bool { self == .raw || self == .dng }
}

public enum ImageFlag: String, Codable, Sendable, CaseIterable {
    case pick
    case reject
}

/// Stable internal colour-label identifiers. Display names are configurable in
/// Settings and deliberately do not change these IDs or the canonical XMP
/// strings written for interoperability.
public enum ColourLabel: Int, Codable, Sendable, CaseIterable {
    case blue = 1
    case green
    case yellow
    case red
    case purple
    case magenta

    public var canonicalXMPName: String {
        switch self {
        case .blue: return "Blue"
        case .green: return "Green"
        case .yellow: return "Yellow"
        case .red: return "Red"
        case .purple: return "Purple"
        case .magenta: return "Magenta"
        }
    }

    public var defaultDisplayName: String { canonicalXMPName }

    public static func fromXMP(_ rawValue: String) -> (label: ColourLabel?, unknown: String?) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return (nil, nil) }
        if let match = allCases.first(where: {
            $0.canonicalXMPName.caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            return (match, nil)
        }
        return (nil, trimmed)
    }
}

public struct PhotoMetadata: Codable, Equatable, Sendable {
    public var caption: String?
    public var headline: String?
    public var creator: String?
    public var copyright: String?
    public var keywords: [String] = []
    public var hierarchicalKeywords: [String] = []
    public var rating: Int?
    public var flag: ImageFlag?
    /// Canonical internal label when the XMP value is one of ours.
    public var colourLabel: ColourLabel?
    /// Verbatim unknown external `xmp:Label`; preserved unless the user
    /// explicitly replaces or clears it.
    public var externalLabelRaw: String?
    public var gpsLatitude: Double?
    public var gpsLongitude: Double?

    public init(
        caption: String? = nil,
        headline: String? = nil,
        creator: String? = nil,
        copyright: String? = nil,
        keywords: [String] = [],
        hierarchicalKeywords: [String] = [],
        rating: Int? = nil,
        flag: ImageFlag? = nil,
        colourLabel: ColourLabel? = nil,
        externalLabelRaw: String? = nil,
        gpsLatitude: Double? = nil,
        gpsLongitude: Double? = nil
    ) {
        self.caption = caption
        self.headline = headline
        self.creator = creator
        self.copyright = copyright
        self.keywords = keywords
        self.hierarchicalKeywords = hierarchicalKeywords
        self.rating = rating
        self.flag = flag
        self.colourLabel = colourLabel
        self.externalLabelRaw = externalLabelRaw
        self.gpsLatitude = gpsLatitude
        self.gpsLongitude = gpsLongitude
    }

    public var effectiveLabelRaw: String? {
        if let colourLabel { return colourLabel.canonicalXMPName }
        return externalLabelRaw
    }

    public var isEmpty: Bool {
        caption == nil && headline == nil && creator == nil && copyright == nil
            && keywords.isEmpty && hierarchicalKeywords.isEmpty && rating == nil
            && flag == nil && colourLabel == nil && externalLabelRaw == nil
            && gpsLatitude == nil && gpsLongitude == nil
    }
}

public struct VolumeRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var volumeUUID: String?
    public var name: String
    public var rootPath: String?
    public var filesystemType: String?
    public var totalBytes: Int64?
    public var freeBytes: Int64?
    public var firstSeenAt: String
    public var lastSeenAt: String?
    public var isOnlineCached: Bool
    public var userLabel: String?

    public init(
        id: String,
        volumeUUID: String?,
        name: String,
        rootPath: String?,
        filesystemType: String?,
        totalBytes: Int64?,
        freeBytes: Int64?,
        firstSeenAt: String,
        lastSeenAt: String?,
        isOnlineCached: Bool,
        userLabel: String?
    ) {
        self.id = id
        self.volumeUUID = volumeUUID
        self.name = name
        self.rootPath = rootPath
        self.filesystemType = filesystemType
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
        self.isOnlineCached = isOnlineCached
        self.userLabel = userLabel
    }
}

public struct CameraBodyRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var make: String
    public var model: String
    public var nickname: String?
    public var role: String?
    public var notes: String?

    public init(
        id: String = UUID().uuidString,
        make: String,
        model: String,
        nickname: String? = nil,
        role: String? = nil,
        notes: String? = nil
    ) {
        self.id = id
        self.make = make
        self.model = model
        self.nickname = nickname
        self.role = role
        self.notes = notes
    }

    public var displayName: String {
        if let nickname, !nickname.isEmpty { return nickname }
        return "\(make) \(model)"
    }
}

public struct AssetRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var volumeID: String
    public var folderID: String
    public var relativePath: String
    public var filename: String
    public var fileExtension: String
    public var kind: AssetKind
    public var fileSize: Int64
    public var mtimeNS: Int64
    public var captureTime: String?
    public var cameraBodyID: String?
    public var cameraMake: String?
    public var cameraModel: String?
    public var rating: Int?
    public var colourLabelID: Int?
    public var externalLabelRaw: String?
    public var flag: ImageFlag?
    public var fingerprintFast: String?
    public var fingerprintSHA256: String?
    public var ingestJobID: String?
    public var firstIndexedAt: String
    public var lastSeenAt: String?

    public init(
        id: String = UUID().uuidString,
        volumeID: String,
        folderID: String,
        relativePath: String,
        filename: String,
        fileExtension: String,
        kind: AssetKind,
        fileSize: Int64,
        mtimeNS: Int64,
        captureTime: String? = nil,
        cameraBodyID: String? = nil,
        cameraMake: String? = nil,
        cameraModel: String? = nil,
        rating: Int? = nil,
        colourLabelID: Int? = nil,
        externalLabelRaw: String? = nil,
        flag: ImageFlag? = nil,
        fingerprintFast: String? = nil,
        fingerprintSHA256: String? = nil,
        ingestJobID: String? = nil,
        firstIndexedAt: String = ISO8601Clock.nowString(),
        lastSeenAt: String? = nil
    ) {
        self.id = id
        self.volumeID = volumeID
        self.folderID = folderID
        self.relativePath = relativePath
        self.filename = filename
        self.fileExtension = fileExtension
        self.kind = kind
        self.fileSize = fileSize
        self.mtimeNS = mtimeNS
        self.captureTime = captureTime
        self.cameraBodyID = cameraBodyID
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.rating = rating
        self.colourLabelID = colourLabelID
        self.externalLabelRaw = externalLabelRaw
        self.flag = flag
        self.fingerprintFast = fingerprintFast
        self.fingerprintSHA256 = fingerprintSHA256
        self.ingestJobID = ingestJobID
        self.firstIndexedAt = firstIndexedAt
        self.lastSeenAt = lastSeenAt
    }

    public var colourLabel: ColourLabel? {
        get { colourLabelID.flatMap(ColourLabel.init(rawValue:)) }
        set { colourLabelID = newValue?.rawValue }
    }

    public func url(volumeRoot: URL) -> URL {
        volumeRoot.appendingPathComponent(relativePath, isDirectory: false)
    }
}

public struct Adjustments: Codable, Equatable, Sendable {
    public var schemaVersion: Int = 1
    public var engine: String = "apple-ciraw"
    public var exposure: Double = 0
    public var temperature: Double = 6500
    public var tint: Double = 0
    public var brightness: Double = 0
    public var contrast: Double = 1
    public var saturation: Double = 1
    public var sharpness: Double = 0
    public var luminanceNoiseReduction: Double = 0
    public var colorNoiseReduction: Double = 0

    public init() {}

    public var isDefault: Bool {
        exposure == 0 && temperature == 6500 && tint == 0 && brightness == 0
            && contrast == 1 && saturation == 1 && sharpness == 0
            && luminanceNoiseReduction == 0 && colorNoiseReduction == 0
    }
}

public struct ExportPreset: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var format: String
    public var maxBytes: Int64?
    public var qualityFloor: Double
    public var maxDimension: Int?
    public var stripUnsharedMetadata: Bool

    public init(
        id: String,
        name: String,
        format: String = "jpeg",
        maxBytes: Int64?,
        qualityFloor: Double = 0.70,
        maxDimension: Int?,
        stripUnsharedMetadata: Bool = false
    ) {
        self.id = id
        self.name = name
        self.format = format
        self.maxBytes = maxBytes
        self.qualityFloor = qualityFloor
        self.maxDimension = maxDimension
        self.stripUnsharedMetadata = stripUnsharedMetadata
    }

    public static let seedPresets: [ExportPreset] = [
        ExportPreset(id: "agency-500kb", name: "Agency — max 500 KB", maxBytes: 500_000, maxDimension: 2560),
        ExportPreset(id: "web-1mb", name: "Web — max 1 MB", maxBytes: 1_000_000, maxDimension: 2560),
        ExportPreset(id: "archive-jpeg", name: "Archive JPEG — no size cap", maxBytes: nil, qualityFloor: 0.85, maxDimension: nil),
        ExportPreset(id: "delivery-5mb", name: "Delivery — max 5 MB", maxBytes: 5 * 1024 * 1024, maxDimension: 3840),
        ExportPreset(id: "delivery-10mb", name: "Delivery — max 10 MB", maxBytes: 10 * 1024 * 1024, maxDimension: 3840),
        ExportPreset(id: "delivery-20mb", name: "Delivery — max 20 MB", maxBytes: 20 * 1024 * 1024, maxDimension: 3840),
    ]
}

public struct ResourcePackRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var kind: String
    public var subject: String
    public var sourceURL: String?
    public var licenceRef: String
    public var byteSize: Int64?
    public var sha256: String?
    public var installPath: String?
    public var status: String
    public var installedAt: String?

    public init(
        id: String = UUID().uuidString,
        kind: String,
        subject: String,
        sourceURL: String?,
        licenceRef: String,
        byteSize: Int64?,
        sha256: String?,
        installPath: String?,
        status: String,
        installedAt: String?
    ) {
        self.id = id
        self.kind = kind
        self.subject = subject
        self.sourceURL = sourceURL
        self.licenceRef = licenceRef
        self.byteSize = byteSize
        self.sha256 = sha256
        self.installPath = installPath
        self.status = status
        self.installedAt = installedAt
    }
}

public struct RelinkCandidateRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var assetID: String
    public var candidateVolumeID: String?
    public var candidatePath: String
    public var score: Int
    public var breakdown: [String: Int]
    public var status: String
    public var createdAt: String

    public init(
        id: String = UUID().uuidString,
        assetID: String,
        candidateVolumeID: String?,
        candidatePath: String,
        score: Int,
        breakdown: [String: Int],
        status: String = "pending",
        createdAt: String = ISO8601Clock.nowString()
    ) {
        self.id = id
        self.assetID = assetID
        self.candidateVolumeID = candidateVolumeID
        self.candidatePath = candidatePath
        self.score = score
        self.breakdown = breakdown
        self.status = status
        self.createdAt = createdAt
    }
}

public enum WorkflowSection: String, CaseIterable, Identifiable, Sendable {
    case ingest = "01 Import"
    case browse = "02 Browse"
    case cull = "03 Cull"
    case refine = "03.1 Refine"
    case metadata = "04 Metadata"
    case export = "05 Export & Delivery"
    case settings = "Settings"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .ingest: return "tray.and.arrow.down"
        case .browse: return "photo.on.rectangle.angled"
        case .cull: return "star"
        case .refine: return "slider.horizontal.3"
        case .metadata: return "text.book.closed"
        case .export: return "square.and.arrow.up"
        case .settings: return "camera"
        }
    }
}

/// Screenshot-tour / automation support: maps a plain name ("browse",
/// "refine", ...) from the PHOTO_INITIAL_SECTION environment variable to
/// a section. Returns nil for unknown names so callers keep their default.
extension WorkflowSection {
    public static func fromCommandLineName(_ name: String?) -> WorkflowSection? {
        switch name?.lowercased() {
        case "ingest", "import": return .ingest
        case "browse": return .browse
        case "cull": return .cull
        case "refine": return .refine
        case "metadata": return .metadata
        case "export": return .export
        case "settings": return .settings
        default: return nil
        }
    }
}
