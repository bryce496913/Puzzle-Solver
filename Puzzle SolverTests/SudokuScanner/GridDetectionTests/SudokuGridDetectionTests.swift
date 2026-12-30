#if DEBUG
import UIKit
import XCTest
@testable import Puzzle_Solver

final class SudokuGridDetectionTests: XCTestCase {
    private struct Fixture: Decodable {
        let id: String
        let corners: [[[CGFloat]]]
        let expected: String

        func authoredCorners() -> [SudokuGridCorners] {
            corners.map { vertices in
                let points = vertices.map { CGPoint(x: $0[0], y: $0[1]) }
                return SudokuGridCorners(topLeft: points[0], topRight: points[1],
                                         bottomRight: points[2], bottomLeft: points[3])
            }
        }
    }

    private struct Count: Encodable {
        var automaticEligible = 0
        var automaticCorrect = 0
        var manualAttempts = 0
        var manualSuccesses = 0
        var falseAcceptances = 0
        var automaticRate: Double? {
            guard automaticEligible > 0 else { return nil }
            return Double(automaticCorrect) / Double(automaticEligible)
        }
    }

    private struct Result: Encodable {
        let fixture: String
        let expected: String
        let outcome: String
        let automaticCorrect: Bool
        let manualAttempts: Int
        let manualSuccesses: Int
    }

    private struct Report: Encodable {
        let counts: Count
        let automaticRate: Double?
        let cases: [Result]
    }

    func testGridDetectionFixturesReportAutomaticAndManualOutcomes() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "manifest", withExtension: "json", subdirectory: "Fixtures/GridDetection"
        ))
        let fixtures = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: url))
        XCTAssertEqual(fixtures.count, 11)
        var counts = Count()
        var results: [Result] = []
        let service = SudokuGridDetection()

        for fixture in fixtures {
            let prepared = try await prep(fixture.id)
            let search = try await service.search(prepared)
            let authored = fixture.authoredCorners()
            let match = search.automatic.map { candidate in
                authored.contains { $0.relativeDistance(to: candidate.corners) <= 0.085 }
            } ?? false
            var automatic = false
            if fixture.expected == "automatic" {
                counts.automaticEligible += 1
                if match, let candidate = search.automatic {
                    do {
                        let board = try await service.rectify(prepared, corners: candidate.corners)
                        automatic = board.width == 900 && board.height == 900
                    } catch {
                        XCTFail("\(fixture.id) was accepted automatically but couldn't be rectified: \(error)")
                    }
                }
                if automatic { counts.automaticCorrect += 1 }
                if search.automatic != nil && !automatic {
                    counts.falseAcceptances += 1
                    XCTFail("\(fixture.id): accepted incorrect corners")
                }
            } else if fixture.expected == "ambiguous" {
                if search.automatic != nil { counts.falseAcceptances += 1 }
                XCTAssertEqual(search.issue, .ambiguous)
                for board in authored {
                    XCTAssertTrue(search.candidates.contains { board.relativeDistance(to: $0.corners) <= 0.085 })
                }
            } else {
                XCTAssertNil(search.automatic, "\(fixture.id): unexpected automatic acceptance")
                if search.automatic != nil { counts.falseAcceptances += 1 }
            }

            var manualAttempts = 0
            var manualSuccesses = 0
            if !automatic && fixture.expected != "rejected" {
                for corners in authored {
                    manualAttempts += 1
                    do {
                        let board = try await service.rectify(prepared, corners: corners)
                        if board.width == 900 && board.height == 900 { manualSuccesses += 1 }
                    } catch {
                        XCTFail("\(fixture.id): authored manual crop failed: \(error)")
                    }
                }
                XCTAssertEqual(manualSuccesses, manualAttempts, fixture.id)
            }
            counts.manualAttempts += manualAttempts
            counts.manualSuccesses += manualSuccesses
            results.append(Result(fixture: fixture.id, expected: fixture.expected,
                                  outcome: search.issue?.rawValue ?? "automatic",
                                  automaticCorrect: automatic, manualAttempts: manualAttempts,
                                  manualSuccesses: manualSuccesses))
        }

        XCTAssertEqual(counts.automaticEligible, 8)
        XCTAssertEqual(counts.falseAcceptances, 0)
        XCTAssertTrue(results.first { $0.fixture == "straight" }?.automaticCorrect == true)
        let report = Report(counts: counts, automaticRate: counts.automaticRate, cases: results)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(report)
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "sudoku-grid-detection.json"
        attachment.lifetime = .keepAlways
        add(attachment)
        print(String(decoding: data, as: UTF8.self))
    }

    func testPerspectiveAndClockwiseRotationMapAuthoredMarker() async throws {
        let prepared = try await prep("perspective-above")
        let corners = SudokuGridCorners(topLeft: CGPoint(x: 213, y: 107), topRight: CGPoint(x: 589, y: 107),
                                        bottomRight: CGPoint(x: 668, y: 613), bottomLeft: CGPoint(x: 130, y: 613))
        let service = SudokuGridDetection()
        let board = try await service.rectify(prepared, corners: corners)
        XCTAssertEqual(board.width, 900)
        XCTAssertEqual(board.height, 900)
        try assertRed(board, x: 250, y: 150)

        let rotated = try await service.rectify(prepared, corners: corners, clockwiseTurns: 1)
        XCTAssertEqual(rotated.width, 900)
        XCTAssertEqual(rotated.height, 900)
        try assertRed(rotated, x: 749, y: 250)
    }

    func testAspectFitPaddingAndInvalidQuadrilaterals() throws {
        let size = CGSize(width: 800, height: 400)
        let mapping = SudokuGridPreviewMapping(pixels: size, viewport: CGSize(width: 400, height: 400))
        XCTAssertEqual(mapping.fitted, CGRect(x: 0, y: 100, width: 400, height: 200))
        XCTAssertEqual(mapping.previewPoint(CGPoint(x: 300, y: 250)), CGPoint(x: 150, y: 225))
        XCTAssertEqual(mapping.pixelPoint(CGPoint(x: 150, y: 225)), CGPoint(x: 300, y: 250))
        let corners = SudokuGridCorners.inset(in: size)
        XCTAssertTrue(corners.isValid(in: size))
        XCTAssertNil(corners.moving(0, to: CGPoint(x: 790, y: 385), within: size))
        XCTAssertNil(corners.moving(0, to: corners.topRight, within: size))
        let moved = try XCTUnwrap(corners.moving(0, to: CGPoint(x: -2, y: -2), within: size))
        XCTAssertEqual(moved.topLeft, .zero)
    }

    func testManualCropOfDecorativeRectangleCannotProceed() async throws {
        let prepared = try await prep("no-sudoku")
        let corners = SudokuGridCorners.inset(in: prepared.geometry.originalSize)
        do {
            _ = try await SudokuGridDetection().rectify(prepared, corners: corners)
            XCTFail("A decorative rectangle must not reach segmentation")
        } catch let issue as SudokuGridIssue {
            XCTAssertTrue(issue == .incompleteGrid || issue == .blurry)
        }
    }

    @MainActor
    func testBorderlessDarkScreenshotCanBeDetectedAndSegmented() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: 630, height: 630)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            context.setFillColor(UIColor(white: 0.14, alpha: 1).cgColor)
            context.fill(CGRect(origin: .zero, size: size))
            for line in 1..<9 {
                let position = CGFloat(45 + line * 60)
                let major = line.isMultiple(of: 3)
                context.setFillColor(UIColor(white: major ? 0.025 : 0.07, alpha: 1).cgColor)
                let thickness: CGFloat = major ? 4 : 2
                context.fill(CGRect(x: position - thickness / 2, y: 45, width: thickness, height: 540))
                context.fill(CGRect(x: 45, y: position - thickness / 2, width: 540, height: thickness))
            }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 38, weight: .medium),
                .foregroundColor: UIColor(white: 0.64, alpha: 1)
            ]
            ("8" as NSString).draw(at: CGPoint(x: 63, y: 53), withAttributes: attributes)
        }
        let prepared = try await SudokuImagePreprocessing().prepare(image)
        let detector = SudokuGridDetection()
        let search = try await detector.search(prepared)
        let candidate = try XCTUnwrap(search.candidates.first)
        XCTAssertEqual(candidate.corners.topLeft.x, 45, accuracy: 8)
        XCTAssertEqual(candidate.corners.topLeft.y, 45, accuracy: 8)
        let rectified = try await detector.rectify(prepared, corners: candidate.corners)
        let cells = try await SudokuCellSegmentation().segment(rectified).cells
        XCTAssertEqual(cells.count, 81)
        XCTAssertEqual(cells[0].content, .likelyDigit)
        XCTAssertEqual(cells[1].content, .likelyBlank)
    }

    private func prep(_ name: String) async throws -> SudokuImagePreprocessing.Output {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: name, withExtension: "png", subdirectory: "Fixtures/GridDetection"
        ))
        let image = try XCTUnwrap(UIImage(contentsOfFile: url.path))
        var config = SudokuImagePreprocessing.Configuration()
        config.digits = .init(grayscale: false)
        return try await SudokuImagePreprocessing().prepare(image, configuration: config)
    }

    private func assertRed(_ board: CGImage, x: Int, y: Int) throws {
        let pixel = try XCTUnwrap(board.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                             bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        XCTAssertGreaterThan(Int(bytes[0]), Int(bytes[1]) + 70)
        XCTAssertGreaterThan(Int(bytes[0]), Int(bytes[2]) + 70)
    }
}
#endif
