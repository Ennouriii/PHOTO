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

    /// Renders (and downscales to `maxDimension` when given) and
    /// materialises a CGImage. This is the export/test entry point.
    public static func render(url: URL, adjustments: Adjustments, maxDimension: Int? = nil) -> CGImage? {
        guard let image = renderCIImage(url: url, adjustments: adjustments) else { return nil }
        let output = downscaled(image, maxDimension: maxDimension)
        return ciContext.createCGImage(output, from: output.extent)
    }

    /// The full adjustment pipeline as a (lazy) CIImage at native
    /// resolution. The live Refine preview renders this through the
    /// shared context at preview size; export renders it at full size.
    public static func renderCIImage(url: URL, adjustments: Adjustments) -> CIImage? {
        DecodeCounter.shared.increment()

        guard var result = sourceImage(url: url, adjustments: adjustments) else { return nil }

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
        result = applyGeometry(to: result, adjustments: adjustments)
        return result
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
    private static func sourceImage(url: URL, adjustments: Adjustments) -> CIImage? {
        let isRAW = AssetKind.fromExtension(url.pathExtension).isRaw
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

        if let output = filter.value(forKey: "outputImage") as? CIImage {
            return output
        }
        return nil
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
    /// normalized rectangle in the straightened frame. The crop is
    /// clamped to the frame, so stored values can never produce an
    /// out-of-bounds or empty render.
    private static func applyGeometry(to image: CIImage, adjustments: Adjustments) -> CIImage {
        guard adjustments.hasGeometry else { return image }
        var result = image

        if adjustments.straightenDegrees != 0 {
            let extent = result.extent
            let centerX = extent.midX
            let centerY = extent.midY
            let radians = -adjustments.straightenDegrees * .pi / 180
            let transform = CGAffineTransform(translationX: centerX, y: centerY)
                .rotated(by: CGFloat(radians))
                .translatedBy(x: -centerX, y: -centerY)
            result = result.transformed(by: transform)
        }

        let extent = result.extent
        guard extent.width > 0, extent.height > 0 else { return result }
        let frameAspect = extent.width / extent.height
        let rect = adjustments.normalizedCropRect(frameAspect: Double(frameAspect))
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
