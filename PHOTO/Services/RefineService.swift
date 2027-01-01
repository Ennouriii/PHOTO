import CoreImage
import Foundation
import ImageIO

/// Refine-only rendering. Opening a photo here is the one place where a full
/// RAW decode is permitted; BrowsePipeline thumbnails never come through here.
///
/// Pipeline order (PHOTO 1.3, Lightroom-style panels):
///   01 White Balance → 02 Light (exposure/contrast/highlights/shadows/
///   whites/blacks) → 03 Colour (saturation) → 04 Detail (sharpness,
///   noise reduction) → 05 Geometry (straighten, then crop).
/// RAW files take white balance / exposure / detail into CIRAWFilter;
/// everything else is a Core Image chain evaluated at the requested
/// extent. Preview and export share this one path (`renderCIImage`), so
/// what the Refine preview shows is what export renders — there is no
/// JPEG round-trip anywhere in the live-preview path.
public enum RefineService {
    /// One shared GPU context. Creating a CIContext per render (the
    /// pre-1.3 behaviour) recompiled kernels on every slider tick and
    /// made live preview impractical. CIContext is documented
    /// thread-safe; the box gives it a Sendable home under Swift 6
    /// strict concurrency.
    private static let ciContextBox = CIContextBox()
    private static var ciContext: CIContext { ciContextBox.context }

    private final class CIContextBox: @unchecked Sendable {
        let context = CIContext(options: nil)
    }

    /// Renders and materialises a CGImage. With `maxDimension` the whole
    /// pipeline runs at preview size (scaled decode, filters at the
    /// target extent — never a full-res render shrunk afterwards), which
    /// is what keeps live slider drags responsive. Without it, export
    /// renders at native resolution. `includeCrop: false` renders the
    /// straightened-but-uncropped frame the crop overlay sits on.
    public static func render(url: URL, adjustments: Adjustments, maxDimension: Int? = nil, includeCrop: Bool = true) -> CGImage? {
        guard let image = renderCIImage(url: url, adjustments: adjustments, maxDimension: maxDimension, includeCrop: includeCrop) else { return nil }
        let output = downscaled(image, maxDimension: maxDimension)
        return ciContext.createCGImage(output, from: output.extent)
    }

    /// The full adjustment pipeline as a (lazy) CIImage. At native
    /// resolution when `maxDimension` is nil (export); at preview size
    /// otherwise (live Refine), with the source scaled down *before*
    /// any filter runs so a slider tick costs a preview-sized render,
    /// not a sensor-sized one.
    public static func renderCIImage(url: URL, adjustments: Adjustments, maxDimension: Int? = nil, includeCrop: Bool = true) -> CIImage? {
        DecodeCounter.shared.increment()

        guard var result = sourceImage(url: url, adjustments: adjustments, previewMaxDimension: maxDimension) else { return nil }
        result = downscaled(result, maxDimension: maxDimension)

        // 02 Light (post-decode part): shadows/highlight-compression via
        // CIHighlightShadowAdjust, then whites/blacks tone-curve endpoints.
        // The filter's highlight amount is one-directional (identity at
        // 1, compressing highlights toward 0; shadow amount is bipolar
        // with identity 0), so negative UI highlights map onto it and
        // positive highlights lift the tone curve's upper-midtone point.
        if adjustments.highlights < 0 || adjustments.shadows != 0 {
            result = applyingFilter(name: "CIHighlightShadowAdjust", to: result, parameters: [
                "inputHighlightAmount": 1 + min(0, adjustments.highlights),
                "inputShadowAmount": adjustments.shadows,
            ])
        }
        if adjustments.whites != 0 || adjustments.blacks != 0 || adjustments.highlights > 0 {
            result = applyingToneCurve(forWhites: adjustments.whites, blacks: adjustments.blacks, highlights: adjustments.highlights, to: result)
        }

        // 02 Light (contrast) + 03 Colour (saturation) share CIColorControls;
        // legacy schema-v1 brightness rides along for old adjustments.
        result = applyCommonControls(to: result, adjustments: adjustments)

        // 04 Detail (post-decode part). RAW sharpness/NR go through
        // CIRAWFilter in `sourceImage`; non-RAW sharpens here.
        let isRAW = AssetKind.fromExtension(url.pathExtension).isRaw
        if !isRAW, adjustments.sharpness != 0 {
            result = applyingFilter(name: "CISharpenLuminance", to: result, parameters: [
                "inputSharpness": adjustments.sharpness,
            ])
        }

        // 05 Geometry: straighten about the centre, then crop.
        result = applyGeometry(to: result, adjustments: adjustments, includeCrop: includeCrop)
        return result
    }

    /// Effective (EXIF-oriented) aspect of the source frame, for the
    /// crop aspect lock. Falls back to 3:2 when dimensions are unknown.
    public static func sourceFrameAspect(url: URL) -> Double {
        let metadata = BrowsePipeline.readImageMetadata(url: url)
        guard let width = metadata.width, let height = metadata.height, width > 0, height > 0 else {
            return 3.0 / 2.0
        }
        let orientation = metadata.orientation ?? 1
        return (5...8).contains(orientation) ? Double(height) / Double(width) : Double(width) / Double(height)
    }

    /// Downscales by transform (GPU), never by materialising a full-size
    /// CGImage first — the requested extent is all that gets rendered.
    public static func downscaled(_ image: CIImage, maxDimension: Int?) -> CIImage {
        guard let maxDimension, maxDimension > 0 else { return image }
        let longest = max(image.extent.width, image.extent.height)
        guard longest > CGFloat(maxDimension), longest > 0 else { return image }
        let scale = CGFloat(maxDimension) / longest
        return image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    }

    // MARK: - Source decode (the D-RAW-1 boundary)

    /// Decodes the source to a CIImage and applies the decode-time
    /// controls: CIRAWFilter exposure/white-balance/sharpness/NR for
    /// RAW, CIExposureAdjust + CITemperatureAndTint otherwise. New RAW
    /// engines (e.g. LibRaw) slot in here without touching callers.
    private static func sourceImage(url: URL, adjustments: Adjustments, previewMaxDimension: Int?) -> CIImage? {
        let isRAW = AssetKind.fromExtension(url.pathExtension).isRaw

        // Interactive preview: decode at preview size only. RAW goes
        // through a scaled, cached CIRAWFilter decode (white balance /
        // exposure / detail are decode-time there); everything else
        // takes an ImageIO thumbnail at the target size and applies
        // exposure/white-balance as post filters. Either way the
        // expensive stages run at preview resolution, and repeated
        // ticks reuse the cached decode.
        if let previewMaxDimension, previewMaxDimension > 0 {
            if isRAW {
                if let cgImage = previewRAWImage(url: url, adjustments: adjustments, maxDimension: previewMaxDimension) {
                    return CIImage(cgImage: cgImage)
                }
            } else if let cgImage = BrowsePipeline.thumbnail(url: url, maxPixelSize: previewMaxDimension) {
                let longest = max(cgImage.width, cgImage.height)
                // A tiny embedded EXIF thumbnail is not a usable preview
                // source at this size; fall through to the full decode
                // (early-downscaled before the filter chain).
                if longest >= Int(Double(previewMaxDimension) * 0.5) {
                    return applyExposureAndWhiteBalance(to: CIImage(cgImage: cgImage), adjustments: adjustments)
                }
            }
        }

        if isRAW, let rawImage = rawImage(url: url, adjustments: adjustments) {
            return rawImage
        }
        guard let ciImage = CIImage(contentsOf: url, options: nil) else {
            guard let cgImage = BrowsePipeline.cgImage(url: url) else { return nil }
            let image = CIImage(cgImage: cgImage)
            return isRAW ? image : applyExposureAndWhiteBalance(to: image, adjustments: adjustments)
        }
        let orientedImage = oriented(ciImage, url: url)
        return isRAW ? orientedImage : applyExposureAndWhiteBalance(to: orientedImage, adjustments: adjustments)
    }

    private static func oriented(_ image: CIImage, url: URL) -> CIImage {
        let orientation = BrowsePipeline.readImageMetadata(url: url).orientation ?? 1
        guard (1...8).contains(orientation) else { return image }
        return image.oriented(forExifOrientation: Int32(orientation))
    }

    private static func rawImage(url: URL, adjustments: Adjustments) -> CIImage? {
        guard let filter = configuredRAWFilter(url: url, adjustments: adjustments) else { return nil }
        if let output = filter.value(forKey: "outputImage") as? CIImage {
            return output
        }
        return nil
    }

    private static func configuredRAWFilter(url: URL, adjustments: Adjustments) -> CIRAWFilter? {
        guard let filter = CIRAWFilter(imageURL: url, options: nil) else { return nil }

        func setValue(_ value: Double, selector: String, key: String) {
            if filter.responds(to: Selector(selector)) {
                filter.setValue(NSNumber(value: value), forKey: key)
            }
        }

        setValue(adjustments.exposure, selector: "setExposure:", key: "exposure")
        if adjustments.temperature != 6500 {
            setValue(adjustments.temperature, selector: "setWhiteBalanceTemperature:", key: "whiteBalanceTemperature")
        }
        if adjustments.tint != 0 {
            setValue(adjustments.tint, selector: "setWhiteBalanceTint:", key: "whiteBalanceTint")
        }
        if adjustments.sharpness != 0 {
            setValue(adjustments.sharpness, selector: "setSharpnessAmount:", key: "sharpnessAmount")
        }
        if adjustments.luminanceNoiseReduction != 0 {
            setValue(adjustments.luminanceNoiseReduction, selector: "setLuminanceNoiseReductionAmount:", key: "luminanceNoiseReductionAmount")
        }
        if adjustments.colorNoiseReduction != 0 {
            setValue(adjustments.colorNoiseReduction, selector: "setColorNoiseReductionAmount:", key: "colorNoiseReductionAmount")
        }

        return filter
    }

    // MARK: - Preview RAW decode cache

    /// Thread-safe home for decoded preview sources (the cache box is
    /// the Sendable carrier, mirroring CIContextBox).
    private final class PreviewSourceCacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cache: [String: CGImage] = [:]
        private var order: [String] = []

        func image(forKey key: String) -> CGImage? {
            lock.lock()
            defer { lock.unlock() }
            return cache[key]
        }

        func store(_ image: CGImage, forKey key: String) {
            lock.lock()
            defer { lock.unlock() }
            if cache[key] == nil { order.append(key) }
            cache[key] = image
            while order.count > 6 {
                cache[order.removeFirst()] = nil
            }
        }
    }

    private static let previewSourceCache = PreviewSourceCacheBox()

    /// Scaled CIRAW decode for live preview, materialised once to a
    /// CGImage and cached by (file identity, size, decode-time
    /// adjustments). Light/Colour/Geometry ticks then reuse the decode;
    /// only white-balance/exposure/detail ticks re-decode — at preview
    /// scale, via the filter's `scaleFactor` when supported.
    private static func previewRAWImage(url: URL, adjustments: Adjustments, maxDimension: Int) -> CGImage? {
        let key = previewCacheKey(url: url, adjustments: adjustments, maxDimension: maxDimension)
        if let cached = previewSourceCache.image(forKey: key) {
            return cached
        }
        guard let filter = configuredRAWFilter(url: url, adjustments: adjustments) else { return nil }

        if filter.responds(to: Selector("setScaleFactor:")),
           let initial = filter.value(forKey: "outputImage") as? CIImage {
            let longest = max(initial.extent.width, initial.extent.height)
            if longest > CGFloat(maxDimension), longest > 0 {
                let scale = CGFloat(maxDimension) / longest
                filter.setValue(NSNumber(value: Double(scale)), forKey: "scaleFactor")
            }
        }

        guard let output = filter.value(forKey: "outputImage") as? CIImage else { return nil }
        let scaled = downscaled(output, maxDimension: maxDimension)
        guard scaled.extent.width > 0, scaled.extent.height > 0,
              let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        previewSourceCache.store(cgImage, forKey: key)
        return cgImage
    }

    private static func previewCacheKey(url: URL, adjustments: Adjustments, maxDimension: Int) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attributes?[.modificationDate] as? Date).map {
            Int64(($0.timeIntervalSince1970 * 1_000_000_000).rounded())
        } ?? 0
        // Decode-time adjustments, bucketed to the slider steps so the
        // cache survives Light/Colour ticks untouched.
        let temp = Int((adjustments.temperature / 10).rounded())
        let tint = Int(adjustments.tint.rounded())
        let exposure = Int((adjustments.exposure * 20).rounded())
        let sharpness = Int((adjustments.sharpness * 20).rounded())
        let luminanceNR = Int((adjustments.luminanceNoiseReduction * 20).rounded())
        let colorNR = Int((adjustments.colorNoiseReduction * 20).rounded())
        return "\(url.path)|\(size)|\(mtime)|\(maxDimension)|\(temp)|\(tint)|\(exposure)|\(sharpness)|\(luminanceNR)|\(colorNR)"
    }

    // MARK: - Pipeline stages

    private static func applyExposureAndWhiteBalance(to image: CIImage, adjustments: Adjustments) -> CIImage {
        var result = image
        if adjustments.exposure != 0 {
            result = applyingFilter(name: "CIExposureAdjust", to: result, parameters: [
                "inputEV": adjustments.exposure,
            ])
        }
        if adjustments.temperature != 6500 || adjustments.tint != 0 {
            result = applyingFilter(name: "CITemperatureAndTint", to: result, parameters: [
                "inputNeutral": CIVector(x: adjustments.temperature, y: adjustments.tint),
                "inputTargetNeutral": CIVector(x: 6500, y: 0),
            ])
        }
        return result
    }

    /// Whites/Blacks have no dedicated Core Image filter; they are the
    /// tone-curve endpoints. Blacks lift/crush the shadow floor (and
    /// the quarter point), whites compress/expand the top end (and the
    /// three-quarter point); midtones stay anchored at 0.5. All outputs
    /// are clamped to the display range CIToneCurve requires.
    private static func applyingToneCurve(forWhites whites: Double, blacks: Double, highlights: Double, to image: CIImage) -> CIImage {
        func clamp01(_ value: Double) -> Double { min(1, max(0, value)) }
        let points = [
            CIVector(x: 0, y: clamp01(blacks * 0.20)),
            CIVector(x: 0.25, y: clamp01(0.25 + blacks * 0.10)),
            CIVector(x: 0.50, y: 0.50),
            CIVector(x: 0.75, y: clamp01(0.75 + whites * 0.10 + max(0, highlights) * 0.08)),
            CIVector(x: 1, y: clamp01(1 + whites * 0.20)),
        ]
        var parameters: [String: Any] = [:]
        for (index, point) in points.enumerated() {
            parameters["inputPoint\(index)"] = point
        }
        return applyingFilter(name: "CIToneCurve", to: image, parameters: parameters)
    }

    private static func applyCommonControls(to image: CIImage, adjustments: Adjustments) -> CIImage {
        if adjustments.brightness == 0 && adjustments.contrast == 1 && adjustments.saturation == 1 {
            return image
        }
        return applyingFilter(name: "CIColorControls", to: image, parameters: [
            "inputBrightness": adjustments.brightness,
            "inputContrast": adjustments.contrast,
            "inputSaturation": adjustments.saturation,
        ])
    }

    /// Straighten (rotate about the centre; positive degrees rotate
    /// clockwise on screen, the Lightroom convention) then crop to the
    /// normalized rectangle. Two rules keep straightening from
    /// surprising the user:
    ///  - with no crop chosen (full frame), straightening alone returns
    ///    the rotated frame's bounding box — it never crops content;
    ///  - when a crop is chosen, the aspect lock targets the *camera*
    ///    frame's aspect, even though the fractions apply to the
    ///    rotated bounding box.
    /// `includeCrop: false` (crop-tool preview) straightens but never
    /// crops, so the overlay rectangle has the full frame to sit on.
    private static func applyGeometry(to image: CIImage, adjustments: Adjustments, includeCrop: Bool = true) -> CIImage {
        guard adjustments.hasGeometry else { return image }
        var result = image
        let originalExtent = result.extent
        guard originalExtent.width > 0, originalExtent.height > 0 else { return result }
        let originalAspect = Double(originalExtent.width / originalExtent.height)

        if adjustments.straightenDegrees != 0 {
            let centerX = originalExtent.midX
            let centerY = originalExtent.midY
            let radians = -adjustments.straightenDegrees * .pi / 180
            let transform = CGAffineTransform(translationX: centerX, y: centerY)
                .rotated(by: CGFloat(radians))
                .translatedBy(x: -centerX, y: -centerY)
            result = result.transformed(by: transform)
        }

        guard includeCrop, !adjustments.isFullCrop else { return result }

        let extent = result.extent
        guard extent.width > 0, extent.height > 0 else { return result }
        let canvasAspect = Double(extent.width / extent.height)
        let rect = adjustments.normalizedCropRect(canvasAspect: canvasAspect, targetAspect: originalAspect)
        if rect.width >= 1, rect.height >= 1, rect.x == 0, rect.y == 0 {
            return result
        }
        // Normalized origin is top-left; CIImage space is bottom-up.
        let cropRect = CGRect(
            x: extent.minX + rect.x * extent.width,
            y: extent.minY + (1 - rect.y - rect.height) * extent.height,
            width: rect.width * extent.width,
            height: rect.height * extent.height
        )
        let cropped = result.cropped(to: cropRect)
        return cropped.extent.isEmpty ? result : cropped
    }

    private static func applyingFilter(name: String, to image: CIImage, parameters: [String: Any]) -> CIImage {
        guard let filter = CIFilter(name: name) else { return image }
        filter.setValue(image, forKey: kCIInputImageKey)
        for (key, value) in parameters {
            filter.setValue(value, forKey: key)
        }
        return filter.outputImage ?? image
    }
}
