import CoreImage
import Foundation
import ImageIO
import UIKit

struct SudokuPixelGeometry {
    let originalSize: CGSize
    let detectionSize: CGSize

    func originalPoint(fromDetection point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * originalSize.width / detectionSize.width,
                y: point.y * originalSize.height / detectionSize.height)
    }

    func detectionPoint(fromVision point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * detectionSize.width, y: (1 - point.y) * detectionSize.height)
    }

    static func coreImagePoint(fromUpright point: CGPoint, extent: CGRect) -> CGPoint {
        CGPoint(x: extent.minX + point.x, y: extent.maxY - point.y)
    }
}

enum SudokuImageQualityIssue: String, Encodable {
    case blurry, underexposed, overexposed, lowResolution, possibleGlare, lowContrast

    var guidance: String {
        switch self {
        case .blurry: return "Hold the phone steady and tap the grid to focus."
        case .underexposed: return "Try taking another photo in brighter, even lighting."
        case .overexposed: return "Reduce direct light or lower the exposure so the digits stay visible."
        case .lowResolution: return "Move closer and keep all four corners of the grid in frame."
        case .possibleGlare: return "Change the camera angle or move the light to avoid reflections."
        case .lowContrast: return "Use even lighting and choose a photo with clear, dark digits."
        }
    }
}

struct SudokuImageQuality: Encodable {
    let meanLuminance: Double
    let luminanceRange: Double
    let edgeEnergy: Double
    let clippedHighlightFraction: Double
    let brightPatchFraction: Double
    let issues: [SudokuImageQualityIssue]
}

final class SudokuImagePreprocessing {
    struct Profile {
        var grayscale = true
        var contrast: Double = 1
        var exposureEV: Double = 0
        var normalizeExposure = false
        var localContrast: Double = 0
        var noiseReduction: Double = 0
        var adaptiveThreshold = false
        var sharpen: Double = 0
    }

    struct Configuration {
        var maximumDetectionEdge = 1200
        var detection = Profile(contrast: 1.12, normalizeExposure: true, localContrast: 0.15, sharpen: 0.15)
        var digits = Profile(contrast: 1.04, normalizeExposure: true)
    }

    struct Output {
        /// These two graphs are lazy and retain the oriented source raster.
        let original: CIImage
        let digits: CIImage
        let detection: CGImage
        let geometry: SudokuPixelGeometry
        let quality: SudokuImageQuality
    }

    enum Failure: LocalizedError {
        case invalidImage, renderingFailed

        var errorDescription: String? {
            switch self {
            case .invalidImage: return "This image couldn’t be opened. Choose another photo."
            case .renderingFailed: return "This image couldn’t be prepared. Try another photo with clear, even lighting."
            }
        }
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static let thresholdKernel = CIColorKernel(source: """
        kernel vec4 sudokuThreshold(__sample pixel, __sample localMean) {
            float mask = smoothstep(-0.11, -0.02, pixel.r - localMean.r);
            return vec4(vec3(mix(pixel.r, mask, 0.55)), 1.0);
        }
        """)

    func prepare(
        _ image: UIImage,
        configuration: Configuration = Configuration(),
        didAssessQuality: @escaping () async -> Void = {}
    ) async throws -> Output {
        guard let raster = image.cgImage else { throw Failure.invalidImage }
        // UIImage(data:) already reads encoded orientation into imageOrientation.
        // Construct CIImage from the raw raster so it is applied exactly once.
        return try await prepare(
            CIImage(cgImage: raster), orientation: Self.exifOrientation(image.imageOrientation),
            configuration: configuration, didAssessQuality: didAssessQuality
        )
    }

    func prepare(
        _ raster: CIImage,
        orientation: CGImagePropertyOrientation,
        configuration: Configuration = Configuration(),
        didAssessQuality: @escaping () async -> Void = {}
    ) async throws -> Output {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let original = try Self.upright(raster, orientation: orientation)
            let quality = try Self.assess(original)
            await didAssessQuality()
            try Task.checkCancellation()
            let reduced = Self.resized(original, longestEdge: max(1, configuration.maximumDetectionEdge))
            // Black separators in dark screenshots can clip when the contrast
            // profile pushes an already dark background closer to black.
            let dark = quality.meanLuminance < 0.22
            let grid = try (dark ? reduced : Self.filtered(reduced, profile: configuration.detection, quality: quality))
            let detection = try Self.render(grid)
            try Task.checkCancellation()
            let digits = try (dark ? original : Self.filtered(original, profile: configuration.digits, quality: quality))
            try Task.checkCancellation()
            return Output(
                original: original, digits: digits, detection: detection,
                geometry: SudokuPixelGeometry(
                    originalSize: original.extent.size,
                    detectionSize: CGSize(width: detection.width, height: detection.height)
                ), quality: quality
            )
        }
        return try await withTaskCancellationHandler {
            let output = try await worker.value
            try Task.checkCancellation()
            return output
        } onCancel: {
            worker.cancel()
        }
    }

    static func exifOrientation(_ orientation: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch orientation {
        case .up: return .up
        case .upMirrored: return .upMirrored
        case .down: return .down
        case .downMirrored: return .downMirrored
        case .left: return .left
        case .leftMirrored: return .leftMirrored
        case .right: return .right
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }

    private static func upright(_ input: CIImage, orientation: CGImagePropertyOrientation) throws -> CIImage {
        guard !input.extent.isInfinite, !input.extent.isEmpty else { throw Failure.invalidImage }
        let zero = input.transformed(by: CGAffineTransform(translationX: -input.extent.minX, y: -input.extent.minY))
        let oriented = zero.oriented(orientation)
        return oriented.transformed(by: CGAffineTransform(translationX: -oriented.extent.minX, y: -oriented.extent.minY))
    }

    private static func resized(_ image: CIImage, longestEdge: Int) -> CIImage {
        let size = image.extent.size
        let scale = min(1, CGFloat(longestEdge) / max(size.width, size.height))
        guard scale < 1 else { return image }
        let bounds = CGRect(x: 0, y: 0, width: max(1, (size.width * scale).rounded()),
                            height: max(1, (size.height * scale).rounded()))
        // Correct subpixel rounding so the raster's actual pixel edges and the
        // inverse transform agree even when the short side rounds up.
        return image.applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: bounds.height / size.height,
            "inputAspectRatio": (bounds.width / size.width) / (bounds.height / size.height)
        ]).cropped(to: bounds)
    }

    private static func filtered(_ input: CIImage, profile: Profile, quality: SudokuImageQuality) throws -> CIImage {
        var image = input
        if profile.noiseReduction > 0 {
            image = image.applyingFilter("CINoiseReduction", parameters: [
                "inputNoiseLevel": min(profile.noiseReduction, 0.03), "inputSharpness": 0.15
            ])
        }
        let adjustment = profile.normalizeExposure && quality.issues.contains(.underexposed) ? 0.45 : 0
        let exposure = min(1, max(-1, profile.exposureEV + adjustment))
        if exposure != 0 {
            image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: exposure])
        }
        if profile.grayscale || profile.adaptiveThreshold || profile.contrast != 1 {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: (profile.grayscale || profile.adaptiveThreshold) ? 0 : 1,
                kCIInputContrastKey: min(1.3, max(0.8, profile.contrast))
            ])
        }
        try Task.checkCancellation()
        if profile.localContrast > 0 {
            image = image.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: 12, kCIInputIntensityKey: min(profile.localContrast, 0.35)
            ]).cropped(to: input.extent)
        }
        if profile.adaptiveThreshold {
            let mean = image.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [
                kCIInputRadiusKey: 12
            ]).cropped(to: input.extent)
            guard let threshold = thresholdKernel?.apply(extent: input.extent, arguments: [image, mean]) else {
                throw Failure.renderingFailed
            }
            image = threshold
        }
        if profile.sharpen > 0 {
            image = image.clampedToExtent().applyingFilter("CISharpenLuminance", parameters: [
                kCIInputSharpnessKey: min(profile.sharpen, 0.35)
            ]).cropped(to: input.extent)
        }
        return image.cropped(to: input.extent)
    }

    private static func render(_ image: CIImage) throws -> CGImage {
        guard let raster = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: colorSpace)
        else { throw Failure.renderingFailed }
        return raster
    }

    private static func assess(_ original: CIImage) throws -> SudokuImageQuality {
        let sample = resized(original, longestEdge: 128)
        let width = Int(sample.extent.width)
        let height = Int(sample.extent.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            guard let address = buffer.baseAddress else { return }
            context.render(sample, toBitmap: address, rowBytes: width * 4,
                           bounds: sample.extent, format: .RGBA8, colorSpace: colorSpace)
        }
        try Task.checkCancellation()
        let luma = stride(from: 0, to: bytes.count, by: 4).map { index in
            let red = 0.2126 * Double(bytes[index])
            let green = 0.7152 * Double(bytes[index + 1])
            let blue = 0.0722 * Double(bytes[index + 2])
            return (red + green + blue) / 255
        }
        let sorted = luma.sorted()
        let mean = luma.reduce(0, +) / Double(luma.count)
        let range = sorted[Int(Double(luma.count - 1) * 0.98)] - sorted[Int(Double(luma.count - 1) * 0.02)]
        let clipped = Double(luma.filter { $0 >= 0.985 }.count) / Double(luma.count)
        var energy = 0.0
        var brightPatchPixels = 0
        if width > 4 && height > 4 {
            for y in 2..<(height - 2) {
                for x in 2..<(width - 2) {
                    let i = y * width + x
                    let laplacian = 4 * luma[i] - luma[i - 1] - luma[i + 1] - luma[i - width] - luma[i + width]
                    energy += laplacian * laplacian
                    let nearby = (luma[i - 2] + luma[i + 2] + luma[i - 2 * width] + luma[i + 2 * width]) / 4
                    if luma[i] >= 0.985 && nearby + 0.14 < luma[i] { brightPatchPixels += 1 }
                }
            }
            energy /= Double((width - 4) * (height - 4))
        }
        let brightPatchFraction = Double(brightPatchPixels) / Double(luma.count)
        var issues: [SudokuImageQualityIssue] = []
        if min(original.extent.width, original.extent.height) < 450 { issues.append(.lowResolution) }
        if mean < 0.22 { issues.append(.underexposed) }
        if clipped > 0.88 && range < 0.16 { issues.append(.overexposed) }
        if clipped > 0.04 && brightPatchFraction > 0.012 && mean < 0.78 { issues.append(.possibleGlare) }
        if range < 0.19 { issues.append(.lowContrast) }
        if range >= 0.19 && energy < 0.0015 { issues.append(.blurry) }
        return SudokuImageQuality(meanLuminance: mean, luminanceRange: range, edgeEnergy: energy,
                                  clippedHighlightFraction: clipped, brightPatchFraction: brightPatchFraction,
                                  issues: issues)
    }
}
