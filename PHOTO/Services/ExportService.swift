import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct ExportJobItem: Sendable {
    public var asset: AssetRecord
    public var sourceURL: URL
    public var available: Bool
    public var metadata: PhotoMetadata
    public var adjustments: Adjustments
    public var existingXMPPacket: Data?

    public init(
        asset: AssetRecord,
        sourceURL: URL,
        available: Bool,
        metadata: PhotoMetadata,
        adjustments: Adjustments,
        existingXMPPacket: Data?
    ) {
        self.asset = asset
        self.sourceURL = sourceURL
        self.available = available
        self.metadata = metadata
        self.adjustments = adjustments
        self.existingXMPPacket = existingXMPPacket
    }
}

public struct ExportFilenameContext: Sendable {
    public var originalFilename: String
    public var sequence: Int
    public var captureDate: Date?
    public var assetID: String

    public init(originalFilename: String, sequence: Int, captureDate: Date?, assetID: String) {
        self.originalFilename = originalFilename
        self.sequence = sequence
        self.captureDate = captureDate
        self.assetID = assetID
    }
}

/// Thread-safe progress/cancellation hand-off between the UI and a
/// detached export task.
public final class ExportProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var completedCount = 0
    private var cancelledFlag = false
    private var finishedFlag = false

    public init() {}

    public func reset() {
        lock.withLock {
            completedCount = 0
            cancelledFlag = false
            finishedFlag = false
        }
    }

    public func update(completed: Int) {
        lock.withLock { completedCount = completed }
    }

    public var completed: Int { lock.withLock { completedCount } }
    public var isCancelled: Bool { lock.withLock { cancelledFlag } }
    public func cancel() { lock.withLock { cancelledFlag = true } }
    public var isFinished: Bool { lock.withLock { finishedFlag } }
    public func finish() { lock.withLock { finishedFlag = true } }
}

public struct ExportItemResult: Identifiable, Codable, Equatable, Sendable {
    public var id: String = UUID().uuidString
    public var assetID: String
    public var filename: String
    public var status: String // exported | blocked | failed
    public var outputPath: String?
    public var byteSize: Int64?
    public var quality: Double?
    public var width: Int?
    public var height: Int?
    public var compliantWithSizeLimit: Bool?
    public var message: String

    public init(
        assetID: String,
        filename: String,
        status: String,
        outputPath: String? = nil,
        byteSize: Int64? = nil,
        quality: Double? = nil,
        width: Int? = nil,
        height: Int? = nil,
        compliantWithSizeLimit: Bool? = nil,
        message: String
    ) {
        self.assetID = assetID
        self.filename = filename
        self.status = status
        self.outputPath = outputPath
        self.byteSize = byteSize
        self.quality = quality
        self.width = width
        self.height = height
        self.compliantWithSizeLimit = compliantWithSizeLimit
        self.message = message
    }
}

public struct ExportReport: Equatable, Sendable {
    public var results: [ExportItemResult]
    public var exportedCount: Int { results.filter { $0.status == "exported" }.count }
    public var blockedCount: Int { results.filter { $0.status == "blocked" }.count }
    public var failedCount: Int { results.filter { $0.status == "failed" }.count }
}

public struct JPEGSearchOutcome: Equatable, Sendable {
    public var data: Data
    public var quality: Double
    public var scale: Double
    public var compliant: Bool
    public var smallestAchievableBytes: Int?
}

public enum ExportService {
    /// Bounded quality search with a quality floor and dimension fallback.
    /// `encode` returns the *final* bytes (metadata already embedded), so a
    /// reported compliant outcome is measured on exactly what is written.
    public static func findJPEG(
        maxBytes: Int64?,
        qualityFloor: Double,
        startQuality: Double = 0.90,
        encode: (Double, Double) -> Data?
    ) -> JPEGSearchOutcome? {
        // A floor of (essentially) 100% is an exact request, not a search:
        // encode once at quality 1.0 and full size. Compliant when there
        // is no byte cap or the result fits it; the caller reports
        // honestly otherwise. This backs the "Full size — JPEG 100%"
        // delivery preset.
        if qualityFloor >= 0.999 {
            guard let data = encode(1.0, 1.0) else { return nil }
            let compliant = maxBytes.map { Int64(data.count) <= $0 } ?? true
            return JPEGSearchOutcome(data: data, quality: 1.0, scale: 1.0, compliant: compliant, smallestAchievableBytes: data.count)
        }
        let floor = min(0.95, max(0.50, qualityFloor))
        let start = min(0.98, max(floor, startQuality))
        let floorPercent = Int((floor * 100).rounded())
        let startPercent = Int((start * 100).rounded())
        let scales: [Double] = [1.0, 0.9, 0.8, 0.7, 0.6, 0.5, 0.4, 0.3]

        var smallest: Int?

        for scale in scales {
            guard let floorData = encode(floor, scale) else { continue }
            smallest = min(smallest ?? Int.max, floorData.count)

            guard let maxBytes else {
                if let startData = encode(start, scale) {
                    return JPEGSearchOutcome(data: startData, quality: start, scale: scale, compliant: true, smallestAchievableBytes: startData.count)
                }
                return JPEGSearchOutcome(data: floorData, quality: floor, scale: scale, compliant: true, smallestAchievableBytes: floorData.count)
            }

            if floorData.count > maxBytes {
                continue
            }

            var low = floorPercent
            var high = startPercent
            var bestData = floorData
            var bestQuality = floor
            while low <= high {
                let mid = (low + high) / 2
                guard let candidate = encode(Double(mid) / 100.0, scale) else { break }
                if candidate.count <= maxBytes {
                    bestData = candidate
                    bestQuality = Double(mid) / 100.0
                    low = mid + 1
                } else {
                    high = mid - 1
                }
            }
            return JPEGSearchOutcome(data: bestData, quality: bestQuality, scale: scale, compliant: true, smallestAchievableBytes: smallest)
        }

        // No compliant encode: return the floor encode at the smallest scale
        // so callers can either report honestly or export knowingly oversize.
        if let data = encode(floor, scales.last ?? 1.0) {
            return JPEGSearchOutcome(data: data, quality: floor, scale: scales.last ?? 1.0, compliant: false, smallestAchievableBytes: data.count)
        }
        return nil
    }

    public static func export(
        items: [ExportJobItem],
        destination: URL,
        preset: ExportPreset,
        allowOversizeAtFloor: Bool = false,
        filenameTemplate: String? = nil,
        progress: (@Sendable (Int, Int) -> Void)? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) -> ExportReport {
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            return ExportReport(results: items.map {
                ExportItemResult(assetID: $0.asset.id, filename: $0.asset.filename, status: "failed", message: "Destination unavailable: \(error.localizedDescription)")
            })
        }

        var results: [ExportItemResult] = []
        for (index, item) in items.enumerated() {
            if isCancelled?() == true {
                for remaining in items[index...] {
                    results.append(ExportItemResult(assetID: remaining.asset.id, filename: remaining.asset.filename, status: "cancelled", message: "Export cancelled by user."))
                }
                break
            }
            let filenameOverride: String? = filenameTemplate.flatMap { template in
                let name = expandFilenameTemplate(template, context: filenameContext(for: item, sequence: index + 1))
                return name.isEmpty ? nil : ensuringJPEGSuffix(name)
            }
            results.append(exportItem(item, destination: destination, preset: preset, allowOversizeAtFloor: allowOversizeAtFloor, filenameOverride: filenameOverride))
            progress?(results.count, items.count)
        }
        return ExportReport(results: results)
    }

    private static func exportItem(
        _ item: ExportJobItem,
        destination: URL,
        preset: ExportPreset,
        allowOversizeAtFloor: Bool,
        filenameOverride: String? = nil
    ) -> ExportItemResult {
        guard item.available, FileManager.default.fileExists(atPath: item.sourceURL.path) else {
            return ExportItemResult(
                assetID: item.asset.id,
                filename: item.asset.filename,
                status: "blocked",
                message: "Original is offline or missing; export blocked."
            )
        }

        let packet: Data
        do {
            packet = try MetadataService.updatedXMPPacket(existing: preset.stripUnsharedMetadata ? nil : item.existingXMPPacket, metadata: item.metadata)
        } catch {
            return ExportItemResult(assetID: item.asset.id, filename: item.asset.filename, status: "failed", message: "Could not build metadata: \(error.localizedDescription)")
        }

        // Carry the source JPEG's EXIF APP1 segment into the export so
        // camera data (make/model/datetime/GPS) survives delivery; the
        // encoder closure patches pixel dimensions to the delivered size.
        var exifSegment: Data?
        if item.asset.kind == .jpeg,
           let sourceData = try? Data(contentsOf: item.sourceURL),
           let segment = try? MetadataService.exifSegment(inJPEGData: sourceData) {
            exifSegment = segment
        }

        let sourceMetadata = BrowsePipeline.readImageMetadata(url: item.sourceURL)
        let baseLongest = max(sourceMetadata.width ?? 0, sourceMetadata.height ?? 0)
        let targetLongest = preset.maxDimension ?? (baseLongest > 0 ? baseLongest : 6000)
        let needsRender = !item.adjustments.isDefault || item.asset.kind.isRaw

        var renderedWidth = sourceMetadata.width
        var renderedHeight = sourceMetadata.height

        let encode: (Double, Double) -> Data? = { quality, scale in
            let effectiveMax = max(64, Int(Double(targetLongest) * scale))
            let image: CGImage?
            if needsRender {
                image = RefineService.render(url: item.sourceURL, adjustments: item.adjustments, maxDimension: effectiveMax)
            } else if let cgImage = BrowsePipeline.cgImage(url: item.sourceURL) {
                image = resized(cgImage, maxDimension: effectiveMax)
            } else {
                image = nil
            }
            guard let image else { return nil }
            renderedWidth = image.width
            renderedHeight = image.height
            guard let encoded = jpegData(image: image, quality: quality) else { return nil }
            var withEXIF = encoded
            if let exifSegment {
                let patched = MetadataService.patchedEXIFSegment(exifSegment, width: image.width, height: image.height)
                withEXIF = (try? MetadataService.insertingEXIF(segment: patched, intoJPEGData: withEXIF)) ?? withEXIF
            }
            return try? MetadataService.replacingXMP(inJPEGData: withEXIF, packet: packet)
        }

        guard let outcome = findJPEG(maxBytes: preset.maxBytes, qualityFloor: preset.qualityFloor, encode: encode) else {
            return ExportItemResult(assetID: item.asset.id, filename: item.asset.filename, status: "failed", message: "Could not render/encode the image.")
        }

        if !outcome.compliant && !allowOversizeAtFloor {
            let limitDescription = preset.maxBytes.map { "\($0) bytes" } ?? "the requested limit"
            let smallestDescription = outcome.smallestAchievableBytes.map { "\($0) bytes" } ?? "unknown"
            return ExportItemResult(
                assetID: item.asset.id,
                filename: item.asset.filename,
                status: "failed",
                byteSize: Int64(outcome.data.count),
                quality: outcome.quality,
                width: renderedWidth,
                height: renderedHeight,
                compliantWithSizeLimit: false,
                message: "Smallest achievable size at the quality floor is \(smallestDescription), above \(limitDescription). Reduce dimensions or relax the limit; the image was not exported below the quality floor."
            )
        }

        let outputURL = uniqueDestination(in: destination, filename: filenameOverride ?? item.asset.filename)
        do {
            try outcome.data.write(to: outputURL, options: [.atomic])
        } catch {
            return ExportItemResult(assetID: item.asset.id, filename: item.asset.filename, status: "failed", message: "Write failed: \(error.localizedDescription)")
        }

        // Final verification on the bytes actually delivered.
        let writtenData = (try? Data(contentsOf: outputURL)) ?? Data()
        let decodes = writtenData.count == outcome.data.count
            && (try? MetadataService.xmpPacket(inJPEGData: writtenData)) != nil
        let withinLimit = preset.maxBytes.map { writtenData.count <= $0 } ?? true
        guard decodes else {
            try? FileManager.default.removeItem(at: outputURL)
            return ExportItemResult(assetID: item.asset.id, filename: item.asset.filename, status: "failed", message: "Written file failed verification and was removed.")
        }

        return ExportItemResult(
            assetID: item.asset.id,
            filename: outputURL.lastPathComponent,
            status: "exported",
            outputPath: outputURL.path,
            byteSize: Int64(writtenData.count),
            quality: outcome.quality,
            width: renderedWidth,
            height: renderedHeight,
            compliantWithSizeLimit: withinLimit,
            message: outcome.compliant
                ? "Exported and verified at \(writtenData.count) bytes."
                : "Exported at the quality floor but still oversize (\(writtenData.count) bytes); exported only because oversize export was allowed."
        )
    }

    // MARK: - Filename templates

    /// Expands {name}, {seq}, {date} and {ext} tokens. Unknown tokens
    /// are left visible so a typo is obvious in the result; every other
    /// unsafe character becomes a single dash.
    public static func expandFilenameTemplate(_ template: String, context: ExportFilenameContext) -> String {
        var result = template
        result = result.replacingOccurrences(of: "{name}", with: sanitizedBaseName(context.originalFilename))
        result = result.replacingOccurrences(of: "{seq}", with: String(format: "%04d", context.sequence))
        result = result.replacingOccurrences(of: "{date}", with: templateDateString(context.captureDate))
        result = result.replacingOccurrences(of: "{ext}", with: "jpg")
        return sanitizeTemplateResult(result)
    }

    private static func filenameContext(for item: ExportJobItem, sequence: Int) -> ExportFilenameContext {
        var date: Date?
        if let capture = item.asset.captureTime {
            let formatter = ISO8601DateFormatter()
            date = formatter.date(from: capture)
            if date == nil {
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                date = formatter.date(from: capture)
            }
        }
        if date == nil, item.asset.mtimeNS > 0 {
            date = Date(timeIntervalSince1970: Double(item.asset.mtimeNS) / 1_000_000_000)
        }
        return ExportFilenameContext(originalFilename: item.asset.filename, sequence: sequence, captureDate: date, assetID: item.asset.id)
    }

    private static func sanitizedBaseName(_ filename: String) -> String {
        let base = (filename as NSString).deletingPathExtension
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        var out = ""
        var lastWasDash = false
        for character in base {
            if character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first, allowed.contains(scalar) {
                out.append(character)
                lastWasDash = character == "-"
            } else if !out.isEmpty, !lastWasDash {
                out.append("-")
                lastWasDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "photo" : out
    }

    private static func templateDateString(_ date: Date?) -> String {
        guard let date else { return "" }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func sanitizeTemplateResult(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-{}"))
        var out = ""
        var lastWasSeparator = false
        for character in value {
            if character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first, allowed.contains(scalar) {
                out.append(character)
                lastWasSeparator = character == "-" || character == "."
            } else if !out.isEmpty, !lastWasSeparator {
                out.append("-")
                lastWasSeparator = true
            }
        }
        while out.hasPrefix("-") || out.hasPrefix(".") { out.removeFirst() }
        while out.hasSuffix("-") || out.hasSuffix(".") { out.removeLast() }
        return out
    }

    private static func ensuringJPEGSuffix(_ filename: String) -> String {
        let lower = filename.lowercased()
        if lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") { return filename }
        return filename + ".jpg"
    }

    public static func jpegData(image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        let properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return Data(data)
    }

    public static func resized(_ image: CGImage, maxDimension: Int) -> CGImage {
        let longest = max(image.width, image.height)
        guard maxDimension > 0, longest > maxDimension else { return image }
        let scale = CGFloat(maxDimension) / CGFloat(longest)
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    private static func uniqueDestination(in destination: URL, filename: String) -> URL {
        let base = (filename as NSString).deletingPathExtension
            .components(separatedBy: CharacterSet(charactersIn: "/\\:"))
            .joined()
        let safeBase = base.isEmpty ? "photo" : base
        var candidate = destination.appendingPathComponent("\(safeBase).jpg")
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = destination.appendingPathComponent("\(safeBase)-\(counter).jpg")
            counter += 1
        }
        return candidate
    }
}
