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

/// How the loupe fits an image into its viewport. `fit` shows the whole
/// frame, `actual` renders image pixels 1:1 (100%), `fill` covers the
/// viewport (cropping the overflow). A manual multiplier rides on top of
/// the mode's base scale in AppState.
public enum LoupeZoomMode: String, Codable, Sendable, CaseIterable {
    case fit
    case actual
    case fill

    public var title: String {
        switch self {
        case .fit: return "Fit"
        case .actual: return "100%"
        case .fill: return "Fill"
        }
    }

    /// Scale from image pixels to viewport points for this mode.
    public func baseScale(imageWidth: Double, imageHeight: Double, containerWidth: Double, containerHeight: Double) -> Double {
        guard imageWidth > 0, imageHeight > 0, containerWidth > 0, containerHeight > 0 else { return 1 }
        switch self {
        case .fit:
            return min(containerWidth / imageWidth, containerHeight / imageHeight)
        case .actual:
            return 1
        case .fill:
            return max(containerWidth / imageWidth, containerHeight / imageHeight)
        }
    }

    public func displaySize(imageWidth: Double, imageHeight: Double, containerWidth: Double, containerHeight: Double, manualScale: Double) -> CGSize {
        let scale = baseScale(imageWidth: imageWidth, imageHeight: imageHeight, containerWidth: containerWidth, containerHeight: containerHeight) * max(0.05, manualScale)
        return CGSize(width: imageWidth * scale, height: imageHeight * scale)
    }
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

    // MARK: IPTC Photo Metadata (Core + Extension), PHOTO 1.3 (P3).
    // Optional/array fields appended after the v1 set so existing
    // initialisers and stored JSON keep decoding unchanged. The XMP
    // mapping for every field lives in MetadataService (docs/20).
    /// IPTC "Description Writer" (photoshop:CaptionWriter).
    public var descriptionWriter: String?
    /// IPTC "Editorial Instructions" (photoshop:Instructions).
    public var instructions: String?
    /// IPTC "Credit Line" (photoshop:Credit).
    public var creditLine: String?
    /// IPTC "Source" (photoshop:Source).
    public var source: String?
    /// IPTC "Date Created", ISO 8601 (photoshop:DateCreated).
    public var dateCreated: String?
    /// IPTC "Job Identifier" (Iptc4xmpCore:JobID).
    public var jobID: String?
    /// IPTC "Transmission Reference" (photoshop:TransmissionReference).
    public var transmissionReference: String?
    /// Creator's job title (photoshop:AuthorsPosition).
    public var creatorJobTitle: String?
    // CreatorContactInfo structure (Iptc4xmpCore:CreatorContactInfo).
    public var creatorEmail: String?
    public var creatorPhone: String?
    public var creatorWebsite: String?
    public var creatorAddress: String?
    public var creatorCity: String?
    public var creatorStateProvince: String?
    public var creatorCountry: String?
    public var creatorPostalCode: String?
    /// PLUS Copyright Owner names (plus:CopyrightOwner/CopyrightOwnerName).
    public var copyrightOwners: [String] = []
    /// Rights usage terms (xmpRights:UsageTerms, Lang Alt).
    public var usageTerms: String?
    /// Rights web statement URL (xmpRights:WebStatement).
    public var webStatement: String?
    // Location shown: legacy IPTC Core fields (photoshop:City/State/Country,
    // Iptc4xmpCore:CountryCode/Location), mirrored into the Extension
    // LocationShown structure on write and read back from either.
    public var city: String?
    public var stateProvince: String?
    public var country: String?
    public var countryCode: String?
    public var sublocation: String?
    /// Extension LocationShown WorldRegion.
    public var worldRegion: String?
    /// IPTC "Intellectual Genre" (Iptc4xmpCore:IntellectualGenre).
    public var intellectualGenre: String?
    /// IPTC Scene codes (Iptc4xmpCore:Scene bag).
    public var sceneCodes: [String] = []
    /// IPTC Subject codes (Iptc4xmpCore:SubjectCode bag).
    public var subjectCodes: [String] = []
    /// Extension "Person Shown" names (Iptc4xmpExt:PersonInImage bag).
    public var personsShown: [String] = []
    /// Extension featured organisation names (…:OrganisationInImageName bag).
    public var organisationsShown: [String] = []
    /// Extension closed-choice release statuses (…:ModelReleaseStatus /
    /// …:PropertyReleaseStatus).
    public var modelReleaseStatus: String?
    public var propertyReleaseStatus: String?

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
        gpsLongitude: Double? = nil,
        descriptionWriter: String? = nil,
        instructions: String? = nil,
        creditLine: String? = nil,
        source: String? = nil,
        dateCreated: String? = nil,
        jobID: String? = nil,
        transmissionReference: String? = nil,
        creatorJobTitle: String? = nil,
        creatorEmail: String? = nil,
        creatorPhone: String? = nil,
        creatorWebsite: String? = nil,
        creatorAddress: String? = nil,
        creatorCity: String? = nil,
        creatorStateProvince: String? = nil,
        creatorCountry: String? = nil,
        creatorPostalCode: String? = nil,
        copyrightOwners: [String] = [],
        usageTerms: String? = nil,
        webStatement: String? = nil,
        city: String? = nil,
        stateProvince: String? = nil,
        country: String? = nil,
        countryCode: String? = nil,
        sublocation: String? = nil,
        worldRegion: String? = nil,
        intellectualGenre: String? = nil,
        sceneCodes: [String] = [],
        subjectCodes: [String] = [],
        personsShown: [String] = [],
        organisationsShown: [String] = [],
        modelReleaseStatus: String? = nil,
        propertyReleaseStatus: String? = nil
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
        self.descriptionWriter = descriptionWriter
        self.instructions = instructions
        self.creditLine = creditLine
        self.source = source
        self.dateCreated = dateCreated
        self.jobID = jobID
        self.transmissionReference = transmissionReference
        self.creatorJobTitle = creatorJobTitle
        self.creatorEmail = creatorEmail
        self.creatorPhone = creatorPhone
        self.creatorWebsite = creatorWebsite
        self.creatorAddress = creatorAddress
        self.creatorCity = creatorCity
        self.creatorStateProvince = creatorStateProvince
        self.creatorCountry = creatorCountry
        self.creatorPostalCode = creatorPostalCode
        self.copyrightOwners = copyrightOwners
        self.usageTerms = usageTerms
        self.webStatement = webStatement
        self.city = city
        self.stateProvince = stateProvince
        self.country = country
        self.countryCode = countryCode
        self.sublocation = sublocation
        self.worldRegion = worldRegion
        self.intellectualGenre = intellectualGenre
        self.sceneCodes = sceneCodes
        self.subjectCodes = subjectCodes
        self.personsShown = personsShown
        self.organisationsShown = organisationsShown
        self.modelReleaseStatus = modelReleaseStatus
        self.propertyReleaseStatus = propertyReleaseStatus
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
            && descriptionWriter == nil && instructions == nil && creditLine == nil
            && source == nil && dateCreated == nil && jobID == nil
            && transmissionReference == nil && creatorJobTitle == nil
            && creatorEmail == nil && creatorPhone == nil && creatorWebsite == nil
            && creatorAddress == nil && creatorCity == nil && creatorStateProvince == nil
            && creatorCountry == nil && creatorPostalCode == nil
            && copyrightOwners.isEmpty && usageTerms == nil && webStatement == nil
            && city == nil && stateProvince == nil && country == nil
            && countryCode == nil && sublocation == nil && worldRegion == nil
            && intellectualGenre == nil && sceneCodes.isEmpty && subjectCodes.isEmpty
            && personsShown.isEmpty && organisationsShown.isEmpty
            && modelReleaseStatus == nil && propertyReleaseStatus == nil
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

/// Non-destructive Refine adjustments (schema v2, PHOTO 1.3).
///
/// Schema v1 (PHOTO ≤1.2) had a single Brightness slider and no
/// Highlights/Shadows/Whites/Blacks or geometry. The v2 layout follows
/// the Lightroom panel order — White Balance, Light, Colour, Detail,
/// Geometry — and decodes v1 JSON tolerantly: missing keys fall back
/// to the v2 defaults and the decoded value reports schemaVersion 2.
/// The legacy `brightness` value is *retained* (not folded into
/// exposure) so adjustments saved by v1.2.x keep rendering exactly as
/// before; it is no longer reachable from the UI, and new saves always
/// write 0. Dropping it outright is a schema-v3 decision.
public struct Adjustments: Codable, Equatable, Sendable {
    public var schemaVersion: Int = 2
    public var engine: String = "apple-ciraw"

    // White Balance
    public var temperature: Double = 6500
    public var tint: Double = 0

    // Light
    public var exposure: Double = 0
    public var contrast: Double = 1
    /// −1…1 (Lightroom ±100 scaled). Negative values compress highlights
    /// via CIHighlightShadowAdjust (whose highlight amount is
    /// one-directional, identity at 1); positive values lift the upper
    /// midtones via the whites/blacks tone curve.
    public var highlights: Double = 0
    /// −1…1. Applied with CIHighlightShadowAdjust.
    public var shadows: Double = 0
    /// −1…1. Applied via the top end of a computed CIToneCurve.
    public var whites: Double = 0
    /// −1…1. Applied via the bottom end of a computed CIToneCurve.
    public var blacks: Double = 0
    /// Legacy schema-v1 brightness (−0.5…0.5). Rendering-only; see above.
    public var brightness: Double = 0

    // Colour
    public var saturation: Double = 1

    // Detail
    public var sharpness: Double = 0
    public var luminanceNoiseReduction: Double = 0
    public var colorNoiseReduction: Double = 0

    // Geometry — normalized units. The crop rectangle is expressed in
    // the *straightened* frame, origin top-left, so it stays meaningful
    // regardless of pixel dimensions or EXIF orientation.
    /// −45…45 degrees; positive straightens clockwise (Lightroom convention).
    public var straightenDegrees: Double = 0
    /// Crop width as a fraction of the frame width (0.05…1).
    public var cropWidth: Double = 1
    /// Crop height as a fraction of the frame height (0.05…1).
    public var cropHeight: Double = 1
    /// Crop rectangle centre, as a fraction across (0…1, from left).
    public var cropCenterX: Double = 0.5
    /// Crop rectangle centre, as a fraction down (0…1, from top).
    public var cropCenterY: Double = 0.5
    /// When true (default), the crop keeps the camera (frame) aspect:
    /// editing the width derives the height, and rendering re-enforces
    /// the lock against the actual frame aspect. Unlock to crop freely.
    public var cropLockAspect: Bool = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = 2 // v1 payloads migrate on decode; re-saved as v2.
        engine = try container.decodeIfPresent(String.self, forKey: .engine) ?? "apple-ciraw"
        temperature = try container.decodeIfPresent(Double.self, forKey: .temperature) ?? 6500
        tint = try container.decodeIfPresent(Double.self, forKey: .tint) ?? 0
        exposure = try container.decodeIfPresent(Double.self, forKey: .exposure) ?? 0
        contrast = try container.decodeIfPresent(Double.self, forKey: .contrast) ?? 1
        highlights = try container.decodeIfPresent(Double.self, forKey: .highlights) ?? 0
        shadows = try container.decodeIfPresent(Double.self, forKey: .shadows) ?? 0
        whites = try container.decodeIfPresent(Double.self, forKey: .whites) ?? 0
        blacks = try container.decodeIfPresent(Double.self, forKey: .blacks) ?? 0
        brightness = try container.decodeIfPresent(Double.self, forKey: .brightness) ?? 0
        saturation = try container.decodeIfPresent(Double.self, forKey: .saturation) ?? 1
        sharpness = try container.decodeIfPresent(Double.self, forKey: .sharpness) ?? 0
        luminanceNoiseReduction = try container.decodeIfPresent(Double.self, forKey: .luminanceNoiseReduction) ?? 0
        colorNoiseReduction = try container.decodeIfPresent(Double.self, forKey: .colorNoiseReduction) ?? 0
        straightenDegrees = try container.decodeIfPresent(Double.self, forKey: .straightenDegrees) ?? 0
        cropWidth = try container.decodeIfPresent(Double.self, forKey: .cropWidth) ?? 1
        cropHeight = try container.decodeIfPresent(Double.self, forKey: .cropHeight) ?? 1
        cropCenterX = try container.decodeIfPresent(Double.self, forKey: .cropCenterX) ?? 0.5
        cropCenterY = try container.decodeIfPresent(Double.self, forKey: .cropCenterY) ?? 0.5
        cropLockAspect = try container.decodeIfPresent(Bool.self, forKey: .cropLockAspect) ?? true
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, engine, temperature, tint, exposure, contrast
        case highlights, shadows, whites, blacks, brightness, saturation
        case sharpness, luminanceNoiseReduction, colorNoiseReduction
        case straightenDegrees, cropWidth, cropHeight, cropCenterX, cropCenterY, cropLockAspect
    }

    public var isDefault: Bool {
        exposure == 0 && temperature == 6500 && tint == 0 && brightness == 0
            && contrast == 1 && highlights == 0 && shadows == 0
            && whites == 0 && blacks == 0
            && saturation == 1 && sharpness == 0
            && luminanceNoiseReduction == 0 && colorNoiseReduction == 0
            && !hasGeometry
    }

    public var hasGeometry: Bool {
        straightenDegrees != 0
            || cropWidth != 1 || cropHeight != 1
            || cropCenterX != 0.5 || cropCenterY != 0.5
    }

    /// True when no crop has been chosen (the whole frame). Straightening
    /// alone must never crop: with width/height both 1 the aspect lock
    /// has nothing to enforce, and the rotated frame's bounding box is
    /// the output.
    public var isFullCrop: Bool {
        cropWidth >= 1 && cropHeight >= 1
    }

    /// Clears straighten and crop (the Geometry panel's Reset).
    public mutating func resetGeometry() {
        straightenDegrees = 0
        cropWidth = 1
        cropHeight = 1
        cropCenterX = 0.5
        cropCenterY = 0.5
    }

    /// The effective crop rectangle in normalized frame coordinates
    /// (origin top-left), clamped inside the frame. `frameAspect` is
    /// width/height of the frame the fractions apply to; when
    /// `cropLockAspect` is true the rectangle's pixel aspect is forced
    /// to match that frame.
    public func normalizedCropRect(frameAspect: Double) -> (x: Double, y: Double, width: Double, height: Double) {
        normalizedCropRect(canvasAspect: frameAspect, targetAspect: frameAspect)
    }

    /// Crop rectangle as fractions of a *canvas* whose pixel aspect may
    /// differ from the desired output aspect — after straightening, the
    /// canvas is the rotated frame's bounding box while the lock still
    /// targets the camera frame's aspect. A full-frame crop (width and
    /// height both 1) stays full regardless of the lock: straightening
    /// alone never crops.
    public func normalizedCropRect(canvasAspect: Double, targetAspect: Double) -> (x: Double, y: Double, width: Double, height: Double) {
        func clamped(_ value: Double, _ range: ClosedRange<Double>) -> Double {
            min(range.upperBound, max(range.lowerBound, value))
        }
        var width = clamped(cropWidth, 0.05...1)
        var height = clamped(cropHeight, 0.05...1)
        if width >= 1, height >= 1 {
            return (0, 0, 1, 1)
        }
        if cropLockAspect, canvasAspect > 0, targetAspect > 0 {
            height = clamped(width * canvasAspect / targetAspect, 0.05...1)
            // Height hit a bound: re-derive width so the lock still holds.
            if height == 1 || height == 0.05 {
                width = clamped(height * targetAspect / canvasAspect, 0.05...1)
            }
        }
        let x = clamped(cropCenterX - width / 2, 0...(1 - width))
        let y = clamped(cropCenterY - height / 2, 0...(1 - height))
        return (x, y, width, height)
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

    /// True for the full-size, quality-100 JPEG delivery preset: native
    /// dimensions, no byte cap, a single encode at quality 1.0.
    public var isFullSizeJPEG100: Bool {
        format.lowercased() == "jpeg" && maxBytes == nil && maxDimension == nil && qualityFloor >= 1.0
    }

    public static let seedPresets: [ExportPreset] = [
        ExportPreset(id: "full-size-jpeg-100", name: "Full size — JPEG 100%", maxBytes: nil, qualityFloor: 1.0, maxDimension: nil),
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
