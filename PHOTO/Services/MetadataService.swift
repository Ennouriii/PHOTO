import Foundation
import ImageIO

public enum MetadataError: Error, CustomStringConvertible {
    case message(String)
    public var description: String {
        switch self {
        case .message(let text): return text
        }
    }
}

/// Metadata read/write centred on XMP.
///
/// Sidecars are edited as an XML document: only the fields PHOTO owns are
/// changed, while unknown elements and attributes are carried through the
/// DOM. Embedded JPEG writes replace only the XMP APP1 segment and copy the
/// compressed scan bytes unchanged. Every write is backed up, written to a
/// temporary file, verified, and only then moved over the destination.
public enum MetadataService {
    private enum NS {
        static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
        static let xmp = "http://ns.adobe.com/xap/1.0/"
        static let dc = "http://purl.org/dc/elements/1.1/"
        static let photoshop = "http://ns.adobe.com/photoshop/1.0/"
        static let lightroom = "http://ns.adobe.com/lightroom/1.0/"
        static let xml = "http://www.w3.org/XML/1998/namespace"
        // IPTC Photo Metadata Standard (Core + Extension), PLUS for
        // Copyright Owner, XMP Rights for usage terms — see docs/20.
        static let iptcCore = "http://iptc.org/std/Iptc4xmpCore/1.0/xmlns/"
        static let iptcExt = "http://iptc.org/std/Iptc4xmpExt/2008-02-29/"
        static let xmpRights = "http://ns.adobe.com/xap/1.0/rights/"
        static let plus = "http://ns.useplus.org/ldf/xmp/1.0/"
    }

    private static let xmpIdentifier = Array("http://ns.adobe.com/xap/1.0/\0".utf8)
    private static let exifIdentifier: [UInt8] = [0x45, 0x78, 0x69, 0x66, 0x00, 0x00] // "Exif\0\0"
    private static let xmpExtensionIdentifier = Array("http://ns.adobe.com/xmp/extension/\0".utf8)

    // MARK: - Public file/metadata APIs

    public static func sidecarURL(for fileURL: URL) -> URL {
        let primary = fileURL.deletingPathExtension().appendingPathExtension("xmp")
        if FileManager.default.fileExists(atPath: primary.path) { return primary }
        let legacy = URL(fileURLWithPath: fileURL.path + ".xmp")
        return FileManager.default.fileExists(atPath: legacy.path) ? legacy : primary
    }

    public static func loadMetadata(for fileURL: URL) -> PhotoMetadata {
        var result = BrowsePipeline.readImageMetadata(url: fileURL).photoMetadata

        let sidecar = sidecarURL(for: fileURL)
        if let data = try? Data(contentsOf: sidecar),
           let parsed = try? parseXMP(data: data) {
            overlay(parsed, onto: &result)
        }

        if fileURL.pathExtension.lowercased() == "jpg" || fileURL.pathExtension.lowercased() == "jpeg",
           let embedded = try? readEmbeddedMetadata(jpegURL: fileURL) {
            overlay(embedded, onto: &result)
        }

        return result
    }

    public static func sourceMetadataHash(for fileURL: URL) -> String? {
        let sidecar = sidecarURL(for: fileURL)
        if let data = try? Data(contentsOf: sidecar) {
            return FileFingerprint.sha256Hex(data: data)
        }
        if let data = try? Data(contentsOf: fileURL),
           let packet = try? xmpPacket(inJPEGData: data) {
            return FileFingerprint.sha256Hex(data: packet)
        }
        return nil
    }

    public static func parseXMP(data: Data) throws -> PhotoMetadata {
        let document = try XMLDocument(data: data, options: [.documentIncludeContentTypeDeclaration])
        var metadata = PhotoMetadata()

        for description in descriptions(in: document) {
            if let ratingText = scalar(in: description, uri: NS.xmp, localName: "Rating"),
               let rating = Int(ratingText.trimmingCharacters(in: .whitespacesAndNewlines)) {
                if rating == -1 {
                    metadata.flag = .reject
                    metadata.rating = 0
                } else if (0...5).contains(rating) {
                    metadata.rating = rating
                }
            }
            if let label = scalar(in: description, uri: NS.xmp, localName: "Label") {
                let mapped = ColourLabel.fromXMP(label)
                metadata.colourLabel = mapped.label
                metadata.externalLabelRaw = mapped.unknown
            }
            if let headline = scalar(in: description, uri: NS.photoshop, localName: "Headline") {
                metadata.headline = headline
            }
            if let caption = scalar(in: description, uri: NS.dc, localName: "description") {
                metadata.caption = caption
            }
            if let creator = scalar(in: description, uri: NS.dc, localName: "creator") {
                metadata.creator = creator
            }
            let creators = bagItems(in: description, uri: NS.dc, localName: "creator")
            if !creators.isEmpty { metadata.creator = creators.joined(separator: ", ") }
            if let copyright = scalar(in: description, uri: NS.dc, localName: "rights") {
                metadata.copyright = copyright
            }
            let subjects = bagItems(in: description, uri: NS.dc, localName: "subject")
            if !subjects.isEmpty { metadata.keywords = subjects }
            let hierarchical = bagItems(in: description, uri: NS.lightroom, localName: "hierarchicalSubject")
            if !hierarchical.isEmpty { metadata.hierarchicalKeywords = hierarchical }

            // IPTC Photo Metadata (Core + Extension, P3 — docs/20).
            // Legacy flat fields are read first; the Extension
            // LocationShown structure fills any location still missing.
            // Guarded assignments throughout: nested structure
            // descriptions (CreatorContactInfo) also match
            // descriptions(in:) and must not clobber outer fields
            // with nil when they lack the property.
            if let value = scalar(in: description, uri: NS.photoshop, localName: "CaptionWriter") { metadata.descriptionWriter = value }
            if let value = scalar(in: description, uri: NS.photoshop, localName: "Instructions") { metadata.instructions = value }
            if let value = scalar(in: description, uri: NS.photoshop, localName: "Credit") { metadata.creditLine = value }
            if let value = scalar(in: description, uri: NS.photoshop, localName: "Source") { metadata.source = value }
            if let value = scalar(in: description, uri: NS.photoshop, localName: "DateCreated")
                ?? scalar(in: description, uri: NS.xmp, localName: "CreateDate") { metadata.dateCreated = value }
            if let value = scalar(in: description, uri: NS.iptcCore, localName: "JobID")
                ?? scalar(in: description, uri: NS.iptcCore, localName: "JobId") { metadata.jobID = value }
            if let value = scalar(in: description, uri: NS.photoshop, localName: "TransmissionReference") { metadata.transmissionReference = value }
            if let value = scalar(in: description, uri: NS.photoshop, localName: "AuthorsPosition") { metadata.creatorJobTitle = value }
            if let value = scalar(in: description, uri: NS.iptcCore, localName: "IntellectualGenre") { metadata.intellectualGenre = value }
            if let value = scalar(in: description, uri: NS.photoshop, localName: "City") { metadata.city = value }
            if let value = scalar(in: description, uri: NS.photoshop, localName: "State") { metadata.stateProvince = value }
            if let value = scalar(in: description, uri: NS.photoshop, localName: "Country") { metadata.country = value }
            if let value = scalar(in: description, uri: NS.iptcCore, localName: "CountryCode") { metadata.countryCode = value }
            if let value = scalar(in: description, uri: NS.iptcCore, localName: "Location") { metadata.sublocation = value }
            let scenes = bagItems(in: description, uri: NS.iptcCore, localName: "Scene")
            if !scenes.isEmpty { metadata.sceneCodes = scenes }
            let subjectCodesFound = bagItems(in: description, uri: NS.iptcCore, localName: "SubjectCode")
            if !subjectCodesFound.isEmpty { metadata.subjectCodes = subjectCodesFound }
            if let value = scalar(in: description, uri: NS.xmpRights, localName: "UsageTerms") { metadata.usageTerms = value }
            if let value = scalar(in: description, uri: NS.xmpRights, localName: "WebStatement") { metadata.webStatement = value }
            let persons = bagItems(in: description, uri: NS.iptcExt, localName: "PersonInImage")
            if !persons.isEmpty { metadata.personsShown = persons }
            let organisations = bagItems(in: description, uri: NS.iptcExt, localName: "OrganisationInImageName")
            if !organisations.isEmpty { metadata.organisationsShown = organisations }
            if let value = scalar(in: description, uri: NS.iptcExt, localName: "ModelReleaseStatus") { metadata.modelReleaseStatus = value }
            if let value = scalar(in: description, uri: NS.iptcExt, localName: "PropertyReleaseStatus") { metadata.propertyReleaseStatus = value }
            let owners = structNames(in: description, uri: NS.plus, localName: "CopyrightOwner", fieldLocalName: "CopyrightOwnerName")
            if !owners.isEmpty { metadata.copyrightOwners = owners }

            let contact = structFields(in: description, uri: NS.iptcCore, localName: "CreatorContactInfo")
            if let value = contact["CiEmailWork"] { metadata.creatorEmail = value }
            if let value = contact["CiTelWork"] { metadata.creatorPhone = value }
            if let value = contact["CiUrlWork"] { metadata.creatorWebsite = value }
            if let value = contact["CiAdrExtadr"] { metadata.creatorAddress = value }
            if let value = contact["CiAdrCity"] { metadata.creatorCity = value }
            if let value = contact["CiAdrRegion"] { metadata.creatorStateProvince = value }
            if let value = contact["CiAdrCtry"] { metadata.creatorCountry = value }
            if let value = contact["CiAdrPcode"] { metadata.creatorPostalCode = value }

            let shown = structFields(in: description, uri: NS.iptcExt, localName: "LocationShown")
            if metadata.city == nil { metadata.city = shown["City"] }
            if metadata.stateProvince == nil { metadata.stateProvince = shown["ProvinceState"] }
            if metadata.country == nil { metadata.country = shown["CountryName"] }
            if metadata.countryCode == nil { metadata.countryCode = shown["CountryCode"] }
            if metadata.sublocation == nil { metadata.sublocation = shown["Sublocation"] }
            if metadata.worldRegion == nil { metadata.worldRegion = shown["WorldRegion"] }
        }
        return metadata
    }

    public static func updatedXMPPacket(existing: Data?, metadata: PhotoMetadata) throws -> Data {
        let document = try updatedDocument(existing: existing, metadata: metadata)
        return document.xmlData(options: [])
    }

    @discardableResult
    public static func writeSidecar(metadata: PhotoMetadata, for fileURL: URL, backupDirectory: URL) throws -> String {
        let sidecarURL = sidecarURL(for: fileURL)
        let existing = try? Data(contentsOf: sidecarURL)
        let packet = try updatedXMPPacket(existing: existing, metadata: metadata)
        try atomicWrite(data: packet, to: sidecarURL, backupDirectory: backupDirectory) { candidate in
            let reparsed = try parseXMP(data: Data(contentsOf: candidate))
            try verify(reparsed, matches: metadata)
        }
        return FileFingerprint.sha256Hex(data: packet)
    }

    public static func readEmbeddedMetadata(jpegURL: URL) throws -> PhotoMetadata {
        let data = try Data(contentsOf: jpegURL)
        guard let packet = try xmpPacket(inJPEGData: data) else { return PhotoMetadata() }
        return try parseXMP(data: packet)
    }

    @discardableResult
    public static func embed(metadata: PhotoMetadata, intoJPEGAt jpegURL: URL, backupDirectory: URL) throws -> String {
        let original = try Data(contentsOf: jpegURL)
        let existingPacket = try xmpPacket(inJPEGData: original)
        let packet = try updatedXMPPacket(existing: existingPacket, metadata: metadata)
        let updated = try replacingXMP(inJPEGData: original, packet: packet)
        try atomicWrite(data: updated, to: jpegURL, backupDirectory: backupDirectory) { candidate in
            let candidateData = try Data(contentsOf: candidate)
            guard let candidatePacket = try xmpPacket(inJPEGData: candidateData) else {
                throw MetadataError.message("Embedded XMP verification failed: packet missing after write")
            }
            let reparsed = try parseXMP(data: candidatePacket)
            try verify(reparsed, matches: metadata)
            guard let source = CGImageSourceCreateWithURL(candidate as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  properties[kCGImagePropertyPixelWidth] != nil
            else {
                throw MetadataError.message("Embedded JPEG verification failed: image no longer decodes")
            }
        }
        return FileFingerprint.sha256Hex(data: packet)
    }

    /// Applies metadata to an original in the approved location for its type:
    /// XMP sidecar for RAW/non-JPEG files, embedded XMP for JPEG originals.
    /// Returns the hash of the metadata as written.
    @discardableResult
    public static func applyToOriginal(metadata: PhotoMetadata, fileURL: URL, backupDirectory: URL) throws -> String {
        let ext = fileURL.pathExtension.lowercased()
        if ext == "jpg" || ext == "jpeg" {
            return try embed(metadata: metadata, intoJPEGAt: fileURL, backupDirectory: backupDirectory)
        }
        return try writeSidecar(metadata: metadata, for: fileURL, backupDirectory: backupDirectory)
    }

    // MARK: - JPEG APP1 segment surgery

    public static func xmpPacket(inJPEGData data: Data) throws -> Data? {
        let layout = try jpegLayout(data: data)
        guard let range = layout.xmpRange else { return nil }
        let bytes = [UInt8](data)
        let payloadStart = range.lowerBound + 4 + xmpIdentifier.count
        guard payloadStart <= range.upperBound else { return nil }
        return Data(bytes[payloadStart..<range.upperBound])
    }

    public static func replacingXMP(inJPEGData data: Data, packet: Data) throws -> Data {
        let layout = try jpegLayout(data: data)
        let bytes = [UInt8](data)
        let payloadCount = xmpIdentifier.count + packet.count
        guard payloadCount + 2 <= UInt16.max else {
            throw MetadataError.message("XMP packet is too large for a single JPEG APP1 segment")
        }
        var segment: [UInt8] = [0xFF, 0xE1]
        let length = UInt16(payloadCount + 2)
        segment.append(UInt8(length >> 8))
        segment.append(UInt8(length & 0xFF))
        segment.append(contentsOf: xmpIdentifier)
        segment.append(contentsOf: packet)

        var result: [UInt8] = []
        result.reserveCapacity(bytes.count + segment.count)
        result.append(contentsOf: bytes[0..<2]) // SOI
        result.append(contentsOf: segment)
        if let xmpRange = layout.xmpRange {
            result.append(contentsOf: bytes[2..<xmpRange.lowerBound])
            result.append(contentsOf: bytes[xmpRange.upperBound..<layout.scanStart])
        } else {
            result.append(contentsOf: bytes[2..<layout.scanStart])
        }
        result.append(contentsOf: bytes[layout.scanStart...])
        return Data(result)
    }

    private struct JPEGLayout {
        var xmpRange: Range<Int>?
        var exifRange: Range<Int>?
        var insertionIndex: Int
        var scanStart: Int
    }

    /// The complete EXIF APP1 segment (marker included) from a JPEG, if any.
    public static func exifSegment(inJPEGData data: Data) throws -> Data? {
        let layout = try jpegLayout(data: data)
        guard let range = layout.exifRange else { return nil }
        return Data([UInt8](data)[range])
    }

    /// Inserts an EXIF APP1 segment after the JFIF APP0 segment when present
    /// (otherwise right after SOI). No-op if the JPEG already carries EXIF.
    public static func insertingEXIF(segment exifSegment: Data, intoJPEGData data: Data) throws -> Data {
        let segmentBytes = [UInt8](exifSegment)
        guard segmentBytes.count >= 4, segmentBytes[0] == 0xFF, segmentBytes[1] == 0xE1 else {
            throw MetadataError.message("Not an EXIF APP1 segment")
        }
        let layout = try jpegLayout(data: data)
        var bytes = [UInt8](data)
        if let existingEXIF = layout.exifRange {
            // The encoder may have written a placeholder EXIF segment; the
            // carried source segment replaces it wholesale.
            bytes.replaceSubrange(existingEXIF, with: segmentBytes)
        } else {
            bytes.insert(contentsOf: segmentBytes, at: layout.insertionIndex)
        }
        return Data(bytes)
    }

    /// Rewrites EXIF PixelXDimension/PixelYDimension (tags 40962/40963) inside
    /// a copied EXIF segment so they describe the delivered pixels after a
    /// resize. Malformed segments are returned unchanged.
    public static func patchedEXIFSegment(_ segment: Data, width: Int, height: Int) -> Data {
        var bytes = [UInt8](segment)
        let header = 10 // marker(2) + length(2) + "Exif\0\0"(6)
        guard bytes.count >= header + 8, width > 0, height > 0 else { return segment }
        let littleEndian: Bool
        if bytes[header] == 0x49, bytes[header + 1] == 0x49 {
            littleEndian = true
        } else if bytes[header] == 0x42, bytes[header + 1] == 0x42 {
            littleEndian = false
        } else {
            return segment
        }
        func u16(at offset: Int) -> Int? {
            guard offset >= 0, offset + 2 <= bytes.count else { return nil }
            return littleEndian
                ? Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
                : Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
        }
        func u32(at offset: Int) -> UInt32? {
            guard offset >= 0, offset + 4 <= bytes.count else { return nil }
            var value: UInt32 = 0
            for i in 0..<4 {
                let shift: UInt32 = littleEndian ? UInt32(8 * i) : UInt32(8 * (3 - i))
                value |= UInt32(bytes[offset + i]) << shift
            }
            return value
        }
        func setU32(at offset: Int, value: UInt32) {
            for i in 0..<4 {
                let shift: UInt32 = littleEndian ? UInt32(8 * i) : UInt32(8 * (3 - i))
                bytes[offset + i] = UInt8((value >> shift) & 0xFF)
            }
        }
        guard u16(at: header + 2) == 42, let ifd0Relative = u32(at: header + 4) else { return segment }

        func patchPixelDimensions(ifdOffsetRelative: Int) -> UInt32? {
            let base = header + ifdOffsetRelative
            guard let count = u16(at: base) else { return nil }
            var exifPointer: UInt32?
            for i in 0..<count {
                let entry = base + 2 + i * 12
                guard let tag = u16(at: entry), let type = u16(at: entry + 2),
                      let valueCount = u32(at: entry + 4), u32(at: entry + 8) != nil
                else { return exifPointer }
                if tag == 34665 { exifPointer = u32(at: entry + 8) }
                if (tag == 40962 || tag == 40963), type == 4, valueCount == 1 {
                    setU32(at: entry + 8, value: UInt32(tag == 40962 ? width : height))
                }
            }
            return exifPointer
        }

        if let exifRelative = patchPixelDimensions(ifdOffsetRelative: Int(ifd0Relative)) {
            _ = patchPixelDimensions(ifdOffsetRelative: Int(exifRelative))
        }
        return Data(bytes)
    }

    private static func jpegLayout(data: Data) throws -> JPEGLayout {
        let bytes = [UInt8](data)
        guard bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xD8 else {
            throw MetadataError.message("Not a JPEG file (missing SOI marker)")
        }
        var index = 2
        var xmpRange: Range<Int>?
        var exifRange: Range<Int>?
        var insertionIndex = 2
        var seenFirstSegment = false
        while index < bytes.count {
            guard bytes[index] == 0xFF else {
                throw MetadataError.message("Malformed JPEG segment at byte \(index)")
            }
            var markerIndex = index + 1
            while markerIndex < bytes.count && bytes[markerIndex] == 0xFF {
                markerIndex += 1
            }
            guard markerIndex < bytes.count else { break }
            let marker = bytes[markerIndex]
            if marker == 0xDA { // SOS: entropy-coded data follows; copy verbatim.
                return JPEGLayout(xmpRange: xmpRange, exifRange: exifRange, insertionIndex: insertionIndex, scanStart: index)
            }
            if marker == 0xD9 { // EOI
                return JPEGLayout(xmpRange: xmpRange, exifRange: exifRange, insertionIndex: insertionIndex, scanStart: index)
            }
            if marker == 0x01 || (0xD0...0xD7).contains(marker) {
                if !seenFirstSegment {
                    seenFirstSegment = true
                    insertionIndex = markerIndex + 1
                }
                index = markerIndex + 1
                continue
            }
            guard markerIndex + 2 < bytes.count else {
                throw MetadataError.message("Truncated JPEG segment header")
            }
            let length = (Int(bytes[markerIndex + 1]) << 8) | Int(bytes[markerIndex + 2])
            guard length >= 2 else {
                throw MetadataError.message("Invalid JPEG segment length \(length)")
            }
            let segmentEnd = markerIndex + 1 + length
            guard segmentEnd <= bytes.count else {
                throw MetadataError.message("JPEG segment extends beyond end of file")
            }
            if !seenFirstSegment {
                seenFirstSegment = true
                if marker == 0xE0 {
                    insertionIndex = segmentEnd
                }
            }
            if marker == 0xE1 {
                let payload = Array(bytes[(markerIndex + 3)..<segmentEnd])
                if payload.starts(with: xmpExtensionIdentifier) {
                    throw MetadataError.message("Extended XMP is present; refusing to rewrite it in v1")
                }
                if payload.starts(with: xmpIdentifier) {
                    xmpRange = index..<segmentEnd
                }
                if payload.starts(with: exifIdentifier), exifRange == nil {
                    exifRange = index..<segmentEnd
                }
            }
            index = segmentEnd
        }
        return JPEGLayout(xmpRange: xmpRange, exifRange: exifRange, insertionIndex: insertionIndex, scanStart: bytes.count)
    }

    // MARK: - XML document surgery

    private static func templateDocument() throws -> XMLDocument {
        let template = """
        <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
          <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" xmlns:lr="http://ns.adobe.com/lightroom/1.0/"/>
          </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """
        return try XMLDocument(data: Data(template.utf8), options: [.documentIncludeContentTypeDeclaration])
    }

    private static func updatedDocument(existing: Data?, metadata: PhotoMetadata) throws -> XMLDocument {
        let document: XMLDocument
        if let existing, !existing.isEmpty {
            document = try XMLDocument(data: existing, options: [.documentIncludeContentTypeDeclaration])
        } else {
            document = try templateDocument()
        }

        let description = try description(in: document)

        // Rating: reject flag maps to -1 only when there is no positive rating.
        let ratingValue: String?
        if metadata.flag == .reject {
            ratingValue = "-1"
        } else if let rating = metadata.rating, rating > 0 {
            ratingValue = String(rating)
        } else {
            ratingValue = nil
        }
        try setAttribute(on: description, qualifiedName: "xmp:Rating", uri: NS.xmp, localName: "Rating", value: ratingValue)
        try setAttribute(on: description, qualifiedName: "xmp:Label", uri: NS.xmp, localName: "Label", value: metadata.effectiveLabelRaw)
        try setAttribute(on: description, qualifiedName: "photoshop:Headline", uri: NS.photoshop, localName: "Headline", value: nonEmpty(metadata.headline))

        try setBag(on: description, qualifiedName: "dc:description", uri: NS.dc, localName: "description", values: metadata.caption.map { [$0] } ?? [], useAlt: true)
        try setBag(on: description, qualifiedName: "dc:creator", uri: NS.dc, localName: "creator", values: metadata.creator.map { [$0] } ?? [], useAlt: false)
        try setBag(on: description, qualifiedName: "dc:rights", uri: NS.dc, localName: "rights", values: metadata.copyright.map { [$0] } ?? [], useAlt: true)

        let flatKeywords = flattenedKeywords(metadata)
        try setBag(on: description, qualifiedName: "dc:subject", uri: NS.dc, localName: "subject", values: flatKeywords, useAlt: false)
        try setBag(on: description, qualifiedName: "lr:hierarchicalSubject", uri: NS.lightroom, localName: "hierarchicalSubject", values: metadata.hierarchicalKeywords, useAlt: false)

        // IPTC Photo Metadata (Core + Extension, P3 — docs/20). Flat
        // fields first, then the structured properties whose writers
        // own their whole element (contact info, location, PLUS owners).
        try setAttribute(on: description, qualifiedName: "photoshop:CaptionWriter", uri: NS.photoshop, localName: "CaptionWriter", value: nonEmpty(metadata.descriptionWriter))
        try setAttribute(on: description, qualifiedName: "photoshop:Instructions", uri: NS.photoshop, localName: "Instructions", value: nonEmpty(metadata.instructions))
        try setAttribute(on: description, qualifiedName: "photoshop:Credit", uri: NS.photoshop, localName: "Credit", value: nonEmpty(metadata.creditLine))
        try setAttribute(on: description, qualifiedName: "photoshop:Source", uri: NS.photoshop, localName: "Source", value: nonEmpty(metadata.source))
        try setAttribute(on: description, qualifiedName: "photoshop:DateCreated", uri: NS.photoshop, localName: "DateCreated", value: nonEmpty(metadata.dateCreated))
        try setAttribute(on: description, qualifiedName: "Iptc4xmpCore:JobID", uri: NS.iptcCore, localName: "JobID", value: nonEmpty(metadata.jobID))
        try setAttribute(on: description, qualifiedName: "photoshop:TransmissionReference", uri: NS.photoshop, localName: "TransmissionReference", value: nonEmpty(metadata.transmissionReference))
        try setAttribute(on: description, qualifiedName: "photoshop:AuthorsPosition", uri: NS.photoshop, localName: "AuthorsPosition", value: nonEmpty(metadata.creatorJobTitle))
        try setAttribute(on: description, qualifiedName: "Iptc4xmpCore:IntellectualGenre", uri: NS.iptcCore, localName: "IntellectualGenre", value: nonEmpty(metadata.intellectualGenre))
        try setAttribute(on: description, qualifiedName: "photoshop:City", uri: NS.photoshop, localName: "City", value: nonEmpty(metadata.city))
        try setAttribute(on: description, qualifiedName: "photoshop:State", uri: NS.photoshop, localName: "State", value: nonEmpty(metadata.stateProvince))
        try setAttribute(on: description, qualifiedName: "photoshop:Country", uri: NS.photoshop, localName: "Country", value: nonEmpty(metadata.country))
        try setAttribute(on: description, qualifiedName: "Iptc4xmpCore:CountryCode", uri: NS.iptcCore, localName: "CountryCode", value: nonEmpty(metadata.countryCode))
        try setAttribute(on: description, qualifiedName: "Iptc4xmpCore:Location", uri: NS.iptcCore, localName: "Location", value: nonEmpty(metadata.sublocation))
        try setAttribute(on: description, qualifiedName: "xmpRights:WebStatement", uri: NS.xmpRights, localName: "WebStatement", value: nonEmpty(metadata.webStatement))
        try setAttribute(on: description, qualifiedName: "Iptc4xmpExt:ModelReleaseStatus", uri: NS.iptcExt, localName: "ModelReleaseStatus", value: nonEmpty(metadata.modelReleaseStatus))
        try setAttribute(on: description, qualifiedName: "Iptc4xmpExt:PropertyReleaseStatus", uri: NS.iptcExt, localName: "PropertyReleaseStatus", value: nonEmpty(metadata.propertyReleaseStatus))

        try setBag(on: description, qualifiedName: "Iptc4xmpCore:Scene", uri: NS.iptcCore, localName: "Scene", values: metadata.sceneCodes, useAlt: false)
        try setBag(on: description, qualifiedName: "Iptc4xmpCore:SubjectCode", uri: NS.iptcCore, localName: "SubjectCode", values: metadata.subjectCodes, useAlt: false)
        try setBag(on: description, qualifiedName: "xmpRights:UsageTerms", uri: NS.xmpRights, localName: "UsageTerms", values: metadata.usageTerms.map { [$0] } ?? [], useAlt: true)
        try setBag(on: description, qualifiedName: "Iptc4xmpExt:PersonInImage", uri: NS.iptcExt, localName: "PersonInImage", values: metadata.personsShown, useAlt: false)
        try setBag(on: description, qualifiedName: "Iptc4xmpExt:OrganisationInImageName", uri: NS.iptcExt, localName: "OrganisationInImageName", values: metadata.organisationsShown, useAlt: false)

        try setCreatorContactInfo(on: description, metadata: metadata)
        try setLocationShown(on: description, metadata: metadata)
        try setCopyrightOwners(on: description, values: metadata.copyrightOwners)

        return document
    }

    private static func flattenedKeywords(_ metadata: PhotoMetadata) -> [String] {
        var result: [String] = []
        func appendUnique(_ value: String) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !result.contains(trimmed) { result.append(trimmed) }
        }
        metadata.keywords.forEach(appendUnique)
        for path in metadata.hierarchicalKeywords {
            appendUnique(path)
            path.split(separator: "|").map(String.init).forEach(appendUnique)
        }
        return result
    }

    private static func descriptions(in document: XMLDocument) -> [XMLElement] {
        allElements(in: document).filter { $0.localName == "Description" && $0.uri == NS.rdf }
    }

    private static func description(in document: XMLDocument) throws -> XMLElement {
        if let existing = descriptions(in: document).first {
            ensureStandardNamespaces(on: existing)
            return existing
        }
        guard let root = document.rootElement() else {
            throw MetadataError.message("XMP document has no root element")
        }
        let rdfElement: XMLElement
        if root.localName == "RDF", root.uri == NS.rdf {
            rdfElement = root
        } else if let found = allElements(in: root).first(where: { $0.localName == "RDF" && $0.uri == NS.rdf }) {
            rdfElement = found
        } else {
            throw MetadataError.message("XMP document has no rdf:RDF element")
        }
        let description = XMLElement(name: "rdf:Description", uri: NS.rdf)
        let about = XMLNode.attribute(withName: "rdf:about", uri: NS.rdf, stringValue: "") as! XMLNode
        description.addAttribute(about)
        rdfElement.addChild(description)
        ensureStandardNamespaces(on: description)
        return description
    }

    /// Foundation's serializer emits qualified names for nodes we create but
    /// does not invent `xmlns:` declarations for them, which would produce
    /// XML that no namespace-aware parser accepts. Declare every prefix we
    /// write on the Description we modify (skipping any already declared on
    /// the element itself).
    private static func ensureStandardNamespaces(on element: XMLElement) {
        ensureNamespace(on: element, prefix: "rdf", uri: NS.rdf)
        ensureNamespace(on: element, prefix: "xmp", uri: NS.xmp)
        ensureNamespace(on: element, prefix: "dc", uri: NS.dc)
        ensureNamespace(on: element, prefix: "photoshop", uri: NS.photoshop)
        ensureNamespace(on: element, prefix: "lr", uri: NS.lightroom)
        ensureNamespace(on: element, prefix: "Iptc4xmpCore", uri: NS.iptcCore)
        ensureNamespace(on: element, prefix: "Iptc4xmpExt", uri: NS.iptcExt)
        ensureNamespace(on: element, prefix: "xmpRights", uri: NS.xmpRights)
        ensureNamespace(on: element, prefix: "plus", uri: NS.plus)
    }

    private static func ensureNamespace(on element: XMLElement, prefix: String, uri: String) {
        if element.namespace(forPrefix: prefix) != nil { return }
        let node = XMLNode.namespace(withName: prefix, stringValue: uri) as! XMLNode
        element.addNamespace(node)
    }

    private static func prefix(of qualifiedName: String) -> String? {
        guard let colon = qualifiedName.firstIndex(of: ":") else { return nil }
        return String(qualifiedName[..<colon])
    }

    private static func allElements(in node: XMLNode) -> [XMLElement] {
        var result: [XMLElement] = []
        if let element = node as? XMLElement { result.append(element) }
        for child in node.children ?? [] {
            result.append(contentsOf: allElements(in: child))
        }
        return result
    }

    private static func attribute(in element: XMLElement, uri: String, localName: String) -> String? {
        for attribute in element.attributes ?? [] where attribute.localName == localName && attribute.uri == uri {
            return attribute.stringValue
        }
        return nil
    }

    private static func child(in element: XMLElement, uri: String, localName: String) -> XMLElement? {
        (element.children ?? []).compactMap { $0 as? XMLElement }.first {
            $0.localName == localName && $0.uri == uri
        }
    }

    private static func scalar(in element: XMLElement, uri: String, localName: String) -> String? {
        if let value = attribute(in: element, uri: uri, localName: localName) {
            return value
        }
        guard let child = child(in: element, uri: uri, localName: localName) else { return nil }
        if let alt = bagItems(valuesIn: child).first { return alt }
        let text = child.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    private static func bagItems(in element: XMLElement, uri: String, localName: String) -> [String] {
        guard let child = child(in: element, uri: uri, localName: localName) else { return [] }
        return bagItems(valuesIn: child)
    }

    private static func bagItems(valuesIn containerElement: XMLElement) -> [String] {
        let containers = (containerElement.children ?? []).compactMap { $0 as? XMLElement }
        if containers.isEmpty {
            let text = containerElement.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? [] : [text]
        }
        for container in containers where ["Bag", "Alt", "Seq"].contains(container.localName ?? "") {
            let items = (container.children ?? []).compactMap { $0 as? XMLElement }
                .filter { $0.localName == "li" }
            if container.localName == "Alt" {
                if let preferred = items.first(where: { attribute(in: $0, uri: NS.xml, localName: "lang") == "x-default" }) {
                    return [preferred.stringValue ?? ""].filter { !$0.isEmpty }
                }
            }
            return items.map { ($0.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        return []
    }

    /// Collects `uri`-namespaced fields from the given source nodes:
    /// attributes on the nodes themselves plus child-element text.
    /// Writers disagree on structure shape, so readers scan all shapes.
    private static func fieldValues(of sources: [XMLElement], uri: String) -> [String: String] {
        var result: [String: String] = [:]
        for source in sources {
            for attribute in source.attributes ?? [] where attribute.uri == uri {
                guard let name = attribute.localName else { continue }
                let value = (attribute.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty, result[name] == nil { result[name] = value }
            }
            for field in (source.children ?? []).compactMap({ $0 as? XMLElement }) where field.uri == uri {
                guard let name = field.localName else { continue }
                let value = (field.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty, result[name] == nil { result[name] = value }
            }
        }
        return result
    }

    /// Reads an XMP structure property (CreatorContactInfo,
    /// LocationShown, …) however the writer shaped it: attributes on
    /// the property element, attributes on a nested rdf:Description,
    /// child elements, or a Bag/Seq of rdf:li items carrying any of
    /// those. First non-empty value per field wins.
    private static func structFields(in element: XMLElement, uri: String, localName: String) -> [String: String] {
        guard let structElement = child(in: element, uri: uri, localName: localName) else { return [:] }
        var sources: [XMLElement] = [structElement]
        for node in structElement.children ?? [] {
            guard let childElement = node as? XMLElement else { continue }
            sources.append(childElement)
            if ["Bag", "Seq", "Alt"].contains(childElement.localName ?? "") {
                for item in (childElement.children ?? []).compactMap({ $0 as? XMLElement }) where item.localName == "li" {
                    sources.append(item)
                    sources.append(contentsOf: (item.children ?? []).compactMap { $0 as? XMLElement })
                }
            }
        }
        return fieldValues(of: sources, uri: uri)
    }

    /// Names out of a Seq/Bag-of-structures property (PLUS
    /// CopyrightOwner): each rdf:li contributes its matching field.
    private static func structNames(in element: XMLElement, uri: String, localName: String, fieldLocalName: String) -> [String] {
        guard let structElement = child(in: element, uri: uri, localName: localName) else { return [] }
        var containers: [XMLElement] = [structElement]
        containers.append(contentsOf: (structElement.children ?? []).compactMap { $0 as? XMLElement })
        var names: [String] = []
        for container in containers {
            for item in (container.children ?? []).compactMap({ $0 as? XMLElement }) where item.localName == "li" {
                var sources: [XMLElement] = [item]
                sources.append(contentsOf: (item.children ?? []).compactMap { $0 as? XMLElement })
                if let value = fieldValues(of: sources, uri: uri)[fieldLocalName], !value.isEmpty {
                    names.append(value)
                }
            }
        }
        return names
    }

    private static func setAttribute(on element: XMLElement, qualifiedName: String, uri: String, localName: String, value: String?) throws {
        if let prefix = prefix(of: qualifiedName) {
            ensureNamespace(on: element, prefix: prefix, uri: uri)
        }
        for attribute in element.attributes ?? [] where attribute.localName == localName && attribute.uri == uri {
            if let name = attribute.name {
                element.removeAttribute(forName: name)
            }
        }
        // Also remove the plain qualified-name form if a writer stored it oddly.
        element.removeAttribute(forName: qualifiedName)
        guard let value, !value.isEmpty else { return }
        let attribute = XMLNode.attribute(withName: qualifiedName, uri: uri, stringValue: value) as! XMLNode
        element.addAttribute(attribute)
    }

    private static func setBag(on element: XMLElement, qualifiedName: String, uri: String, localName: String, values: [String], useAlt: Bool) throws {
        if let prefix = prefix(of: qualifiedName) {
            ensureNamespace(on: element, prefix: prefix, uri: uri)
        }
        ensureNamespace(on: element, prefix: "rdf", uri: NS.rdf)
        for (index, childNode) in (element.children ?? []).enumerated().reversed() {
            if let old = childNode as? XMLElement, old.localName == localName, old.uri == uri {
                element.removeChild(at: index)
            }
        }
        let cleaned = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }

        let property = XMLElement(name: qualifiedName, uri: uri)
        let container = XMLElement(name: useAlt ? "rdf:Alt" : "rdf:Bag", uri: NS.rdf)
        for value in cleaned {
            let item = XMLElement(name: "rdf:li", uri: NS.rdf)
            if useAlt {
                let language = XMLNode.attribute(withName: "xml:lang", uri: NS.xml, stringValue: "x-default") as! XMLNode
                item.addAttribute(language)
            }
            item.stringValue = value
            container.addChild(item)
        }
        property.addChild(container)
        element.addChild(property)
    }

    private static func removeProperty(on element: XMLElement, uri: String, localName: String) {
        for (index, childNode) in (element.children ?? []).enumerated().reversed() {
            if let old = childNode as? XMLElement, old.localName == localName, old.uri == uri {
                element.removeChild(at: index)
            }
        }
    }

    /// CreatorContactInfo as a nested rdf:Description carrying the
    /// Ci* attributes (the Adobe/Lightroom shape). Replaces the whole
    /// structure property; absent when no contact field is set.
    private static func setCreatorContactInfo(on element: XMLElement, metadata: PhotoMetadata) throws {
        removeProperty(on: element, uri: NS.iptcCore, localName: "CreatorContactInfo")
        let fields: [(String, String?)] = [
            ("CiAdrExtadr", metadata.creatorAddress),
            ("CiAdrCity", metadata.creatorCity),
            ("CiAdrRegion", metadata.creatorStateProvince),
            ("CiAdrCtry", metadata.creatorCountry),
            ("CiAdrPcode", metadata.creatorPostalCode),
            ("CiEmailWork", metadata.creatorEmail),
            ("CiTelWork", metadata.creatorPhone),
            ("CiUrlWork", metadata.creatorWebsite),
        ]
        let present = fields.compactMap { name, value -> (String, String)? in
            guard let value = nonEmpty(value) else { return nil }
            return (name, value)
        }
        guard !present.isEmpty else { return }
        ensureNamespace(on: element, prefix: "Iptc4xmpCore", uri: NS.iptcCore)
        let property = XMLElement(name: "Iptc4xmpCore:CreatorContactInfo", uri: NS.iptcCore)
        let body = XMLElement(name: "rdf:Description", uri: NS.rdf)
        for (name, value) in present {
            let attribute = XMLNode.attribute(withName: "Iptc4xmpCore:\(name)", uri: NS.iptcCore, stringValue: value) as! XMLNode
            body.addAttribute(attribute)
        }
        property.addChild(body)
        element.addChild(property)
    }

    /// LocationShown as a Bag holding one LocationDetails structure
    /// (rdf:li rdf:parseType="Resource" with child elements), written
    /// alongside — and consistent with — the legacy flat location
    /// fields, so either reader shape sees the same values.
    private static func setLocationShown(on element: XMLElement, metadata: PhotoMetadata) throws {
        removeProperty(on: element, uri: NS.iptcExt, localName: "LocationShown")
        let fields: [(String, String?)] = [
            ("City", metadata.city),
            ("ProvinceState", metadata.stateProvince),
            ("CountryName", metadata.country),
            ("CountryCode", metadata.countryCode),
            ("Sublocation", metadata.sublocation),
            ("WorldRegion", metadata.worldRegion),
        ]
        let present = fields.compactMap { name, value -> (String, String)? in
            guard let value = nonEmpty(value) else { return nil }
            return (name, value)
        }
        guard !present.isEmpty else { return }
        ensureNamespace(on: element, prefix: "Iptc4xmpExt", uri: NS.iptcExt)
        let property = XMLElement(name: "Iptc4xmpExt:LocationShown", uri: NS.iptcExt)
        let bag = XMLElement(name: "rdf:Bag", uri: NS.rdf)
        let item = XMLElement(name: "rdf:li", uri: NS.rdf)
        let parseType = XMLNode.attribute(withName: "rdf:parseType", uri: NS.rdf, stringValue: "Resource") as! XMLNode
        item.addAttribute(parseType)
        for (name, value) in present {
            let field = XMLElement(name: "Iptc4xmpExt:\(name)", uri: NS.iptcExt)
            field.stringValue = value
            item.addChild(field)
        }
        bag.addChild(item)
        property.addChild(bag)
        element.addChild(property)
    }

    /// PLUS CopyrightOwner: a Seq of structures, each carrying its
    /// CopyrightOwnerName (the shape ExifTool/Lightroom write).
    private static func setCopyrightOwners(on element: XMLElement, values: [String]) throws {
        removeProperty(on: element, uri: NS.plus, localName: "CopyrightOwner")
        let cleaned = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }
        ensureNamespace(on: element, prefix: "plus", uri: NS.plus)
        let property = XMLElement(name: "plus:CopyrightOwner", uri: NS.plus)
        let seq = XMLElement(name: "rdf:Seq", uri: NS.rdf)
        for value in cleaned {
            let item = XMLElement(name: "rdf:li", uri: NS.rdf)
            let parseType = XMLNode.attribute(withName: "rdf:parseType", uri: NS.rdf, stringValue: "Resource") as! XMLNode
            item.addAttribute(parseType)
            let name = XMLElement(name: "plus:CopyrightOwnerName", uri: NS.plus)
            name.stringValue = value
            item.addChild(name)
            seq.addChild(item)
        }
        property.addChild(seq)
        element.addChild(property)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func overlay(_ source: PhotoMetadata, onto target: inout PhotoMetadata) {
        if let value = nonEmpty(source.caption) { target.caption = value }
        if let value = nonEmpty(source.headline) { target.headline = value }
        if let value = nonEmpty(source.creator) { target.creator = value }
        if let value = nonEmpty(source.copyright) { target.copyright = value }
        if !source.keywords.isEmpty { target.keywords = source.keywords }
        if !source.hierarchicalKeywords.isEmpty { target.hierarchicalKeywords = source.hierarchicalKeywords }
        if let rating = source.rating { target.rating = rating }
        if let flag = source.flag { target.flag = flag }
        if let label = source.colourLabel {
            target.colourLabel = label
            target.externalLabelRaw = nil
        } else if let raw = nonEmpty(source.externalLabelRaw) {
            target.colourLabel = nil
            target.externalLabelRaw = raw
        }
        if let latitude = source.gpsLatitude { target.gpsLatitude = latitude }
        if let longitude = source.gpsLongitude { target.gpsLongitude = longitude }
        // IPTC (P3): non-empty source fields win, mirroring the above.
        if let value = nonEmpty(source.descriptionWriter) { target.descriptionWriter = value }
        if let value = nonEmpty(source.instructions) { target.instructions = value }
        if let value = nonEmpty(source.creditLine) { target.creditLine = value }
        if let value = nonEmpty(source.source) { target.source = value }
        if let value = nonEmpty(source.dateCreated) { target.dateCreated = value }
        if let value = nonEmpty(source.jobID) { target.jobID = value }
        if let value = nonEmpty(source.transmissionReference) { target.transmissionReference = value }
        if let value = nonEmpty(source.creatorJobTitle) { target.creatorJobTitle = value }
        if let value = nonEmpty(source.creatorEmail) { target.creatorEmail = value }
        if let value = nonEmpty(source.creatorPhone) { target.creatorPhone = value }
        if let value = nonEmpty(source.creatorWebsite) { target.creatorWebsite = value }
        if let value = nonEmpty(source.creatorAddress) { target.creatorAddress = value }
        if let value = nonEmpty(source.creatorCity) { target.creatorCity = value }
        if let value = nonEmpty(source.creatorStateProvince) { target.creatorStateProvince = value }
        if let value = nonEmpty(source.creatorCountry) { target.creatorCountry = value }
        if let value = nonEmpty(source.creatorPostalCode) { target.creatorPostalCode = value }
        if !source.copyrightOwners.isEmpty { target.copyrightOwners = source.copyrightOwners }
        if let value = nonEmpty(source.usageTerms) { target.usageTerms = value }
        if let value = nonEmpty(source.webStatement) { target.webStatement = value }
        if let value = nonEmpty(source.city) { target.city = value }
        if let value = nonEmpty(source.stateProvince) { target.stateProvince = value }
        if let value = nonEmpty(source.country) { target.country = value }
        if let value = nonEmpty(source.countryCode) { target.countryCode = value }
        if let value = nonEmpty(source.sublocation) { target.sublocation = value }
        if let value = nonEmpty(source.worldRegion) { target.worldRegion = value }
        if let value = nonEmpty(source.intellectualGenre) { target.intellectualGenre = value }
        if !source.sceneCodes.isEmpty { target.sceneCodes = source.sceneCodes }
        if !source.subjectCodes.isEmpty { target.subjectCodes = source.subjectCodes }
        if !source.personsShown.isEmpty { target.personsShown = source.personsShown }
        if !source.organisationsShown.isEmpty { target.organisationsShown = source.organisationsShown }
        if let value = nonEmpty(source.modelReleaseStatus) { target.modelReleaseStatus = value }
        if let value = nonEmpty(source.propertyReleaseStatus) { target.propertyReleaseStatus = value }
    }

    private static func verify(_ parsed: PhotoMetadata, matches expected: PhotoMetadata) throws {
        func check(_ condition: Bool, _ field: String) throws {
            if !condition { throw MetadataError.message("Metadata verification failed for \(field)") }
        }
        try check(nonEmpty(parsed.caption) == nonEmpty(expected.caption), "caption")
        try check(nonEmpty(parsed.headline) == nonEmpty(expected.headline), "headline")
        try check(nonEmpty(parsed.creator) == nonEmpty(expected.creator), "creator")
        try check(nonEmpty(parsed.copyright) == nonEmpty(expected.copyright), "copyright")
        try check(parsed.effectiveLabelRaw == expected.effectiveLabelRaw, "colour label")
        // XMP has no pick flag (Lightroom keeps pick in the catalog only), so
        // a pick expectation cannot round-trip through the packet; the
        // catalog remains its source of truth. Reject and unrated must match.
        try check(expected.flag == .pick || parsed.flag == expected.flag, "flag")
        if expected.flag != .reject {
            let normalizeRating: (Int?) -> Int? = { $0 == 0 ? nil : $0 }
            try check(normalizeRating(parsed.rating) == normalizeRating(expected.rating), "rating")
        }
        let expectedKeywords = Set(flattenedKeywords(expected))
        let parsedKeywords = Set(flattenedKeywords(parsed))
        try check(parsedKeywords == expectedKeywords, "keywords")
        try check(Set(parsed.hierarchicalKeywords) == Set(expected.hierarchicalKeywords), "hierarchical keywords")
        // IPTC (P3): every field the writer emits must read back equal.
        try check(nonEmpty(parsed.descriptionWriter) == nonEmpty(expected.descriptionWriter), "description writer")
        try check(nonEmpty(parsed.instructions) == nonEmpty(expected.instructions), "instructions")
        try check(nonEmpty(parsed.creditLine) == nonEmpty(expected.creditLine), "credit line")
        try check(nonEmpty(parsed.source) == nonEmpty(expected.source), "source")
        try check(nonEmpty(parsed.dateCreated) == nonEmpty(expected.dateCreated), "date created")
        try check(nonEmpty(parsed.jobID) == nonEmpty(expected.jobID), "job ID")
        try check(nonEmpty(parsed.transmissionReference) == nonEmpty(expected.transmissionReference), "transmission reference")
        try check(nonEmpty(parsed.creatorJobTitle) == nonEmpty(expected.creatorJobTitle), "creator job title")
        try check(nonEmpty(parsed.creatorEmail) == nonEmpty(expected.creatorEmail), "creator email")
        try check(nonEmpty(parsed.creatorPhone) == nonEmpty(expected.creatorPhone), "creator phone")
        try check(nonEmpty(parsed.creatorWebsite) == nonEmpty(expected.creatorWebsite), "creator website")
        try check(nonEmpty(parsed.creatorAddress) == nonEmpty(expected.creatorAddress), "creator address")
        try check(nonEmpty(parsed.creatorCity) == nonEmpty(expected.creatorCity), "creator city")
        try check(nonEmpty(parsed.creatorStateProvince) == nonEmpty(expected.creatorStateProvince), "creator state/province")
        try check(nonEmpty(parsed.creatorCountry) == nonEmpty(expected.creatorCountry), "creator country")
        try check(nonEmpty(parsed.creatorPostalCode) == nonEmpty(expected.creatorPostalCode), "creator postal code")
        try check(nonEmpty(parsed.usageTerms) == nonEmpty(expected.usageTerms), "usage terms")
        try check(nonEmpty(parsed.webStatement) == nonEmpty(expected.webStatement), "web statement")
        try check(nonEmpty(parsed.city) == nonEmpty(expected.city), "city")
        try check(nonEmpty(parsed.stateProvince) == nonEmpty(expected.stateProvince), "state/province")
        try check(nonEmpty(parsed.country) == nonEmpty(expected.country), "country")
        try check(nonEmpty(parsed.countryCode) == nonEmpty(expected.countryCode), "country code")
        try check(nonEmpty(parsed.sublocation) == nonEmpty(expected.sublocation), "sublocation")
        try check(nonEmpty(parsed.worldRegion) == nonEmpty(expected.worldRegion), "world region")
        try check(nonEmpty(parsed.intellectualGenre) == nonEmpty(expected.intellectualGenre), "intellectual genre")
        try check(nonEmpty(parsed.modelReleaseStatus) == nonEmpty(expected.modelReleaseStatus), "model release status")
        try check(nonEmpty(parsed.propertyReleaseStatus) == nonEmpty(expected.propertyReleaseStatus), "property release status")
        func cleaned(_ values: [String]) -> [String] {
            values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        try check(cleaned(parsed.copyrightOwners) == cleaned(expected.copyrightOwners), "copyright owners")
        try check(cleaned(parsed.sceneCodes) == cleaned(expected.sceneCodes), "scene codes")
        try check(cleaned(parsed.subjectCodes) == cleaned(expected.subjectCodes), "subject codes")
        try check(cleaned(parsed.personsShown) == cleaned(expected.personsShown), "persons shown")
        try check(cleaned(parsed.organisationsShown) == cleaned(expected.organisationsShown), "organisations shown")
    }

    // MARK: - Atomic writes with backup

    private static func atomicWrite(
        data: Data,
        to destination: URL,
        backupDirectory: URL,
        verifycandidate: (URL) throws -> Void
    ) throws {
        let fileManager = FileManager.default
        let directory = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: backupDirectory, withIntermediateDirectories: true)

        if fileManager.fileExists(atPath: destination.path) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "yyyyMMdd'T'HHmmssSSS'Z'"
            let stamp = formatter.string(from: Date())
            let digest = FileFingerprint.sha256Hex(data: (try? Data(contentsOf: destination)) ?? Data()).prefix(12)
            let backupName = "\(destination.deletingPathExtension().lastPathComponent)-\(stamp)-\(digest)\(destination.pathExtension.isEmpty ? "" : "." + destination.pathExtension)"
            let backupURL = backupDirectory.appendingPathComponent(backupName)
            try fileManager.copyItem(at: destination, to: backupURL)
        }

        let temporaryURL = directory.appendingPathComponent(".photo-write-\(UUID().uuidString).tmp")
        try data.write(to: temporaryURL, options: [])
        let handle = try FileHandle(forWritingTo: temporaryURL)
        try handle.synchronize()
        try handle.close()

        do {
            try verifycandidate(temporaryURL)
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            throw error
        }

        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItem(at: destination, withItemAt: temporaryURL, backupItemName: nil, options: [], resultingItemURL: nil)
        } else {
            try fileManager.moveItem(at: temporaryURL, to: destination)
        }
        try verifycandidate(destination)
    }
}
