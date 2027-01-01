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
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        else { return ImageFileMetadata() }

        func dictionary(_ key: String) -> [String: Any] {
            guard let value = properties[key] else { return [:] }
            if let swiftDictionary = value as? [String: Any] { return swiftDictionary }
            guard let nsDictionary = value as? NSDictionary else { return [:] }
            var result: [String: Any] = [:]
            for (entryKey, entryValue) in nsDictionary {
                if let stringKey = entryKey as? String { result[stringKey] = entryValue }
            }
            return result
        }
        func string(_ dict: [String: Any], _ key: String) -> String? {
            (dict[key] as? NSString).map(String.init) ?? (dict[key] as? String)
        }
        func int(_ dict: [String: Any], _ key: String) -> Int? {
            if let number = dict[key] as? NSNumber { return number.intValue }
            if let value = dict[key] as? Int { return value }
            return nil
        }
        func double(_ dict: [String: Any], _ key: String) -> Double? {
            if let number = dict[key] as? NSNumber { return number.doubleValue }
            if let value = dict[key] as? Double { return value }
            return nil
        }

        // ImageIO names nested metadata dictionaries with braces
        // (kCGImagePropertyTIFFDictionary == "{TIFF}"), unlike the plain
        // top-level scalar keys such as "PixelWidth".
        let tiff = dictionary("{TIFF}")
        let exif = dictionary("{Exif}")
        let iptc = dictionary("{IPTC}")
        let gps = dictionary("{GPS}")

        let rawCapture = string(exif, "DateTimeOriginal")
            ?? string(tiff, "DateTime")
        var latitude = double(gps, "Latitude")
        var longitude = double(gps, "Longitude")
        if let value = latitude, string(gps, "LatitudeRef")?.uppercased() == "S" {
            latitude = -abs(value)
        }
        if let value = longitude, string(gps, "LongitudeRef")?.uppercased() == "W" {
            longitude = -abs(value)
        }

        var keywords: [String] = []
        if let values = iptc["Keywords"] as? [String] {
            keywords = values
        } else if let values = iptc["Keywords"] as? [NSString] {
            keywords = values.map(String.init)
        } else if let value = string(iptc, "Keywords") {
            keywords = [value]
        }

        return ImageFileMetadata(
            make: string(tiff, "Make") ?? string(exif, "Make"),
            model: string(tiff, "Model") ?? string(exif, "Model"),
            captureTime: rawCapture.flatMap(convertEXIFDate),
            width: int(properties, "PixelWidth"),
            height: int(properties, "PixelHeight"),
            orientation: int(tiff, "Orientation"),
            gpsLatitude: latitude,
            gpsLongitude: longitude,
            caption: string(iptc, "Description") ?? string(tiff, "ImageDescription"),
            headline: string(iptc, "Headline"),
            creator: string(iptc, "Byline") ?? string(iptc, "Creator"),
            copyright: string(iptc, "CopyrightNotice"),
            keywords: keywords
        )
    }

    /// Embedded-preview thumbnail extraction. This intentionally uses
    /// `CreateThumbnail...Always`, never a full sensor decode.
    /// Embedded-preview extraction only: returns the preview stored in the
    /// file, or nil when the file carries none. Never triggers a full decode
    /// (no Photo Mechanic contact sheet may decode every RAW on open).
    public static func embeddedPreview(url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: false,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    public static func thumbnail(url: URL, maxPixelSize: Int) -> CGImage? {
        if let preview = embeddedPreview(url: url, maxPixelSize: maxPixelSize) {
            return preview
        }
        // RAW files without an embedded preview return nil here rather than
        // full-decoding during browsing; Refine is the only place that may
        // decode them. Other formats have no separate development step, so
        // a bounded thumbnail render is the fast path.
        guard !AssetKind.fromExtension(url.pathExtension).isRaw else { return nil }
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
