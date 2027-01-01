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
