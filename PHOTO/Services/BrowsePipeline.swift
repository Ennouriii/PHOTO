import Foundation
import ImageIO

public struct ImageFileMetadata: Equatable, Sendable {
    public var make: String?
    public var model: String?
    public var captureTime: String?
    public var width: Int?
    public var height: Int?
    public var orientation: Int?
    public var gpsLatitude: Double?
    public var gpsLongitude: Double?
    public var caption: String?
    public var headline: String?
    public var creator: String?
    public var copyright: String?
    public var keywords: [String] = []

    public var photoMetadata: PhotoMetadata {
        PhotoMetadata(
            caption: caption,
            headline: headline,
            creator: creator,
            copyright: copyright,
            keywords: keywords,
            gpsLatitude: gpsLatitude,
            gpsLongitude: gpsLongitude
        )
    }
}

/// Counts full RAW decodes. BrowsePipeline never increments it; only the
/// Refine pipeline may. Tests use this to enforce the Browse/Refine boundary.
public final class DecodeCounter: @unchecked Sendable {
    public static let shared = DecodeCounter()
    private let lock = NSLock()
    private var count = 0

    public func increment() {
        lock.lock()
        defer { lock.unlock() }
        count += 1
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        count = 0
    }

    public var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

public enum BrowsePipeline {
    public static func readImageMetadata(url: URL) -> ImageFileMetadata {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return ImageFileMetadata() }

        func dictionary(_ key: CFString) -> [CFString: Any] {
            properties[key] as? [CFString: Any] ?? [:]
        }
        func string(_ dict: [CFString: Any], _ key: CFString) -> String? {
            (dict[key] as? NSString).map(String.init) ?? (dict[key] as? String)
        }
        func int(_ dict: [CFString: Any], _ key: CFString) -> Int? {
            if let number = dict[key] as? NSNumber { return number.intValue }
            if let value = dict[key] as? Int { return value }
            return nil
        }
        func double(_ dict: [CFString: Any], _ key: CFString) -> Double? {
            if let number = dict[key] as? NSNumber { return number.doubleValue }
            if let value = dict[key] as? Double { return value }
            return nil
        }

        let tiff = dictionary(kCGImagePropertyTIFFDictionary)
        let exif = dictionary(kCGImagePropertyEXIFDictionary)
        let iptc = dictionary(kCGImagePropertyIPTCDictionary)
        let gps = dictionary(kCGImagePropertyGPSDictionary)

        let rawCapture = string(exif, kCGImagePropertyEXIFDateTimeOriginal)
            ?? string(tiff, kCGImagePropertyTIFFDateTime)
        var latitude = double(gps, kCGImagePropertyGPSLatitude)
        var longitude = double(gps, kCGImagePropertyGPSLongitude)
        if let latitude, string(gps, kCGImagePropertyGPSLatitudeRef)?.uppercased() == "S" {
            latitude = -abs(latitude)
        }
        if let longitude, string(gps, kCGImagePropertyGPSLongitudeRef)?.uppercased() == "W" {
            longitude = -abs(longitude)
        }

        var keywords: [String] = []
        if let values = iptc[CFString("Keywords")] as? [String] {
            keywords = values
        } else if let values = iptc[CFString("Keywords")] as? [NSString] {
            keywords = values.map(String.init)
        } else if let value = string(iptc, CFString("Keywords")) {
            keywords = [value]
        }

        return ImageFileMetadata(
            make: string(tiff, kCGImagePropertyTIFFMake),
            model: string(tiff, kCGImagePropertyTIFFModel),
            captureTime: rawCapture.flatMap(convertEXIFDate),
            width: int(properties, kCGImagePropertyPixelWidth),
            height: int(properties, kCGImagePropertyPixelHeight),
            orientation: int(tiff, kCGImagePropertyTIFFOrientation),
            gpsLatitude: latitude,
            gpsLongitude: longitude,
            caption: string(iptc, CFString("Description")) ?? string(tiff, kCGImagePropertyTIFFImageDescription),
            headline: string(iptc, CFString("Headline")),
            creator: string(iptc, CFString("Byline")) ?? string(iptc, CFString("Creator")),
            copyright: string(iptc, CFString("CopyrightNotice")),
            keywords: keywords
        )
    }

    /// Embedded-preview thumbnail extraction. This intentionally uses
    /// `CreateThumbnail...Always`, never a full sensor decode.
    public static func thumbnail(url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    public static func cgImage(url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldAllowFloat: true,
        ]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }

    public static func convertEXIFDate(_ value: String) -> String? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        guard let date = formatter.date(from: value) else { return nil }
        let output = ISO8601DateFormatter()
        output.formatOptions = [.withInternetDateTime]
        output.timeZone = TimeZone.current
        return output.string(from: date)
    }
}
