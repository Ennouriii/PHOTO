// Generates synthetic demo JPEGs for the CI screenshot tour.
// These are program-generated gradients — not photographs — and exist
// only inside the runner's temp directory during the tour.
//
// Usage: swift scripts/make-demo-photos.swift <output-directory>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    fputs("usage: make-demo-photos.swift <output-directory>\n", stderr)
    exit(1)
}

let outDir = URL(fileURLWithPath: arguments[1], isDirectory: true)
do {
    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
} catch {
    fputs("make-demo-photos: cannot create \(outDir.path): \(error)\n", stderr)
    exit(1)
}

func rgb(hue: Double, saturation: Double, value: Double) -> (Double, Double, Double) {
    let h = hue.truncatingRemainder(dividingBy: 1.0) * 6.0
    let c = value * saturation
    let x = c * (1.0 - abs(h.truncatingRemainder(dividingBy: 2.0) - 1.0))
    let m = value - c
    switch Int(h) {
    case 0: return (c + m, x + m, m)
    case 1: return (x + m, c + m, m)
    case 2: return (m, c + m, x + m)
    case 3: return (m, x + m, c + m)
    case 4: return (x + m, m, c + m)
    default: return (c + m, m, x + m)
    }
}

func makeImage(index: Int, width: Int = 900, height: Int = 640) -> CGImage? {
    guard let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    let hue = Double(index) * 0.0833
    let (r1, g1, b1) = rgb(hue: hue, saturation: 0.75, value: 0.85)
    let (r2, g2, b2) = rgb(hue: hue + 0.35, saturation: 0.8, value: 0.35)
    let top = CGColor(red: r1, green: g1, blue: b1, alpha: 1)
    let bottom = CGColor(red: r2, green: g2, blue: b2, alpha: 1)
    let gradientLocations: [CGFloat] = [0, 1]
    gradientLocations.withUnsafeBufferPointer { buffer in
        if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [top, bottom] as CFArray, locations: buffer.baseAddress) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: CGFloat(height)), options: [])
        }
    }

    // Horizon bands
    for band in 0..<4 {
        let y = CGFloat(height) * (0.55 + 0.09 * CGFloat(band))
        let shade = 0.15 + 0.07 * CGFloat(band)
        context.setFillColor(CGColor(red: shade, green: shade, blue: shade + 0.05, alpha: 0.35))
        context.fill(CGRect(x: 0, y: y, width: CGFloat(width), height: CGFloat(height) * 0.09))
    }

    // Sun disc, position varies per frame
    let sunX = CGFloat(width) * (0.2 + 0.06 * CGFloat(index % 10))
    let sunY = CGFloat(height) * 0.72
    let sunR: CGFloat = 54
    context.setFillColor(CGColor(red: 1, green: 0.95, blue: 0.8, alpha: 0.95))
    context.fillEllipse(in: CGRect(x: sunX - sunR, y: sunY - sunR, width: sunR * 2, height: sunR * 2))

    // Soft foreground blobs
    for blob in 0..<5 {
        let bx = CGFloat(width) * (0.12 + 0.19 * CGFloat((index + blob) % 5))
        let by = CGFloat(height) * (0.16 + 0.05 * CGFloat(blob % 3))
        let br: CGFloat = 70 + CGFloat((index * 7 + blob * 13) % 50)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.10))
        context.fillEllipse(in: CGRect(x: bx - br, y: by - br, width: br * 2, height: br * 2))
    }

    return context.makeImage()
}

func writeJPEG(_ image: CGImage, to url: URL) -> Bool {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
    let props = [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary
    CGImageDestinationAddImage(dest, image, props)
    return CGImageDestinationFinalize(dest)
}

var written = 0
for index in 0..<12 {
    guard let image = makeImage(index: index) else { continue }
    let name = String(format: "DSC%04d.jpg", 1001 + index)
    if writeJPEG(image, to: outDir.appendingPathComponent(name)) { written += 1 }
}

// Two JPEG-bytes ".RAF" companions so Browse also shows RAW handling.
for index in [12, 13] {
    let src = outDir.appendingPathComponent(String(format: "DSC%04d.jpg", 1001 + index - 12))
    let dst = outDir.appendingPathComponent(String(format: "DSC%04d.RAF", 1013 + (index - 12)))
    if let data = try? Data(contentsOf: src) {
        try? data.write(to: dst)
        written += 1
    }
}

print("make-demo-photos: wrote \(written) files to \(outDir.path)")
exit(written >= 12 ? 0 : 1)
