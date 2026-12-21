#if DEBUG
import CoreImage
import ImageIO
import UIKit
import XCTest
@testable import Puzzle_Solver

final class SudokuImagePreprocessingTests: XCTestCase {
    func testAllUIImageOrientationsWithAsymmetricRaster() async throws {
        let source = try markerRaster()
        let cases: [(UIImage.Orientation, [Int], Int)] = [
            (.up, [1, 2, 3, 4, 5, 6], 3),
            (.upMirrored, [3, 2, 1, 6, 5, 4], 3),
            (.down, [6, 5, 4, 3, 2, 1], 3),
            (.downMirrored, [4, 5, 6, 1, 2, 3], 3),
            (.leftMirrored, [1, 4, 2, 5, 3, 6], 2),
            (.right, [4, 1, 5, 2, 6, 3], 2),
            (.rightMirrored, [6, 3, 5, 2, 4, 1], 2),
            (.left, [3, 6, 2, 5, 1, 4], 2)
        ]
        for (orientation, expected, columns) in cases {
            let image = UIImage(cgImage: source, scale: 1, orientation: orientation)
            let output = try await SudokuImagePreprocessing().prepare(image, configuration: unfiltered())
            XCTAssertEqual(output.detection.width, columns * 8)
            XCTAssertEqual(output.detection.height, 48 / columns)
            XCTAssertEqual(try markers(in: output.detection, columns: columns), expected, "\(orientation)")
        }
    }

    func testScaleOneTwoAndThreeProduceSamePixelGeometry() async throws {
        let source = try markerRaster()
        var config = unfiltered()
        config.maximumDetectionEdge = 12
        for scale: CGFloat in [1, 2, 3] {
            let image = UIImage(cgImage: source, scale: scale, orientation: .up)
            let output = try await SudokuImagePreprocessing().prepare(image, configuration: config)
            XCTAssertEqual(output.original.extent, CGRect(x: 0, y: 0, width: 24, height: 16))
            XCTAssertEqual(output.geometry.detectionSize, CGSize(width: 12, height: 8))
            let point = output.geometry.detectionPoint(fromVision: CGPoint(x: 0.25, y: 0.75))
            XCTAssertEqual(point, CGPoint(x: 3, y: 2))
            XCTAssertEqual(output.geometry.originalPoint(fromDetection: point), CGPoint(x: 6, y: 4))
            XCTAssertEqual(try pixelRed(output.detection, x: 2, y: 2), 30, accuracy: 5)
        }
    }

    func testEXIFOrientationAndShiftedExtentUseExactRoundedRasterMapping() async throws {
        let shifted = CIImage(cgImage: try markerRaster()).transformed(by: .init(translationX: -19, y: 31))
        var config = unfiltered()
        config.maximumDetectionEdge = 11
        let output = try await SudokuImagePreprocessing().prepare(
            shifted, orientation: .right, configuration: config
        )
        XCTAssertEqual(output.original.extent, CGRect(x: 0, y: 0, width: 16, height: 24))
        XCTAssertEqual(output.geometry.detectionSize, CGSize(width: 7, height: 11))
        XCTAssertEqual(output.geometry.originalPoint(fromDetection: CGPoint(x: 7, y: 11)), CGPoint(x: 16, y: 24))
        XCTAssertEqual(SudokuPixelGeometry.coreImagePoint(
            fromUpright: CGPoint(x: 2, y: 3), extent: shifted.extent
        ), CGPoint(x: -17, y: 44))
    }

    func testHighContrastAndDerivedLowLightFixture() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "clean-printed", withExtension: "png", subdirectory: "Fixtures"
        ))
        let image = try XCTUnwrap(UIImage(contentsOfFile: url.path))
        let clean = try await SudokuImagePreprocessing().prepare(image)
        XCTAssertFalse(clean.quality.issues.contains(.underexposed))
        XCTAssertFalse(clean.quality.issues.contains(.lowContrast))
        XCTAssertGreaterThan(clean.quality.luminanceRange, 0.19)

        let lowLight = clean.original.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -6])
        let dark = try await SudokuImagePreprocessing().prepare(lowLight, orientation: .up)
        XCTAssertTrue(dark.quality.issues.contains(.underexposed))
        XCTAssertFalse(SudokuImageQualityIssue.underexposed.guidance.isEmpty)
        XCTAssertLessThan(dark.quality.meanLuminance, clean.quality.meanLuminance)
    }

    func testOptionalAdaptiveEnhancementRetainsRasterExtent() async throws {
        let source = try markerRaster()
        var config = unfiltered()
        config.detection = .init(noiseReduction: 0.015, adaptiveThreshold: true, sharpen: 0.1)
        let output = try await SudokuImagePreprocessing().prepare(
            UIImage(cgImage: source), configuration: config
        )
        XCTAssertEqual(output.detection.width, source.width)
        XCTAssertEqual(output.detection.height, source.height)
        XCTAssertLessThan(try pixelRed(output.detection, x: 4, y: 4),
                          try pixelRed(output.detection, x: 20, y: 12))
    }

    func testCancellationAfterQualityStage() async throws {
        let source = UIImage(cgImage: try markerRaster())
        let entered = expectation(description: "Quality assessment completed")
        var gate: AsyncStream<Void>.Continuation?
        let pause = AsyncStream<Void> { gate = $0 }
        let work = Task {
            try await SudokuImagePreprocessing().prepare(source) {
                entered.fulfill()
                for await _ in pause { break }
            }
        }
        await fulfillment(of: [entered], timeout: 5)
        work.cancel()
        gate?.finish()
        do {
            _ = try await work.value
            XCTFail("Cancelled preprocessing returned an image")
        } catch is CancellationError {
            // The worker observed cancellation before building the grid image.
        }
    }

    private func unfiltered() -> SudokuImagePreprocessing.Configuration {
        let profile = SudokuImagePreprocessing.Profile(grayscale: false)
        return .init(detection: profile, digits: profile)
    }

    private func markerRaster() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 24, height: 16, bitsPerComponent: 8,
                                             bytesPerRow: 96, space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for index in 0..<6 {
            let level = CGFloat((index + 1) * 30) / 255
            context.setFillColor(red: level, green: level, blue: level, alpha: 1)
            context.fill(CGRect(x: (index % 3) * 8, y: (1 - index / 3) * 8, width: 8, height: 8))
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func markers(in image: CGImage, columns: Int) throws -> [Int] {
        try (0..<6).map { index in
            let red = try pixelRed(image, x: (index % columns) * 8 + 4, y: (index / columns) * 8 + 4)
            return Int((red / 30).rounded())
        }
    }

    private func pixelRed(_ image: CGImage, x: Int, y: Int) throws -> Double {
        let pixel = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                             bytesPerRow: 4, space: colorSpace,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let data = try XCTUnwrap(context.data)
        return Double(data.load(as: UInt8.self))
    }
}
#endif
