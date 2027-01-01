import CoreImage
import Foundation
import ImageIO

/// Refine-only rendering. Opening a photo here is the one place where a full
/// RAW decode is permitted; BrowsePipeline thumbnails never come through here.
public enum RefineService {
    public static func render(url: URL, adjustments: Adjustments, maxDimension: Int? = nil) -> CGImage? {
        DecodeCounter.shared.increment()

        var image: CIImage?
        let isRAW = AssetKind.fromExtension(url.pathExtension).isRaw
        if isRAW, let rawImage = rawImage(url: url, adjustments: adjustments) {
            image = rawImage
        } else if let ciImage = CIImage(contentsOf: url, options: nil) {
            image = oriented(ciImage, url: url)
            if !isRAW {
                image = applyExposureAndWhiteBalance(to: image!, adjustments: adjustments)
            }
        } else if let cgImage = BrowsePipeline.cgImage(url: url) {
            image = CIImage(cgImage: cgImage)
            if !isRAW, var current = image {
                current = applyExposureAndWhiteBalance(to: current, adjustments: adjustments)
                image = current
            }
        }

        guard var result = image else { return nil }
        result = applyCommonControls(to: result, adjustments: adjustments)
        if !isRAW, adjustments.sharpness != 0 {
            result = applyingFilter(name: "CISharpenLuminance", to: result, parameters: [
                "inputSharpness": adjustments.sharpness,
            ])
        }

        if let maxDimension, maxDimension > 0 {
            let width = result.extent.width
            let height = result.extent.height
            let longest = max(width, height)
            if longest > CGFloat(maxDimension) {
                let scale = CGFloat(maxDimension) / longest
                result = result.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
        }

        let context = CIContext(options: nil)
        return context.createCGImage(result, from: result.extent)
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

    private static func applyingFilter(name: String, to image: CIImage, parameters: [String: Any]) -> CIImage {
        guard let filter = CIFilter(name: name) else { return image }
        filter.setValue(image, forKey: kCIInputImageKey)
        for (key, value) in parameters {
            filter.setValue(value, forKey: key)
        }
        return filter.outputImage ?? image
    }
}
