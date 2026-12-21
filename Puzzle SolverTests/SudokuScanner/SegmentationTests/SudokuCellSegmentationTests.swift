#if DEBUG
import UIKit
import XCTest
@testable import Puzzle_Solver

final class SudokuCellSegmentationTests: XCTestCase {
    private struct Fixture: Decodable {
        let id: String
        let clean: Bool
        let horizontal: [Int]
        let vertical: [Int]
        let digits: [String: Int]
        let uncertain: [Int]
    }

    private struct Metrics: Encodable {
        var indexedCells = 0
        var expectedBlanks = 0
        var correctBlanks = 0
        var blanksFlaggedAsDigit = 0
        var uncertainBlanks = 0
        var expectedDigits = 0
        var likelyDigits = 0
        var missedDigits = 0
        var uncertainDigits = 0

        var blankAccuracy: Double? {
            expectedBlanks == 0 ? nil : Double(correctBlanks) / Double(expectedBlanks)
        }

        mutating func record(expectedDigit: Bool, content: SudokuCellContent) {
            indexedCells += 1
            if expectedDigit {
                expectedDigits += 1
                switch content {
                case .likelyDigit: likelyDigits += 1
                case .likelyBlank: missedDigits += 1
                case .uncertain: uncertainDigits += 1
                }
            } else {
                expectedBlanks += 1
                switch content {
                case .likelyBlank: correctBlanks += 1
                case .likelyDigit: blanksFlaggedAsDigit += 1
                case .uncertain: uncertainBlanks += 1
                }
            }
        }
    }

    private struct CellReport: Encodable {
        let index: Int
        let expectedDigit: Int?
        let content: SudokuCellContent
        let bounds: CGRect
        let foregroundBounds: CGRect?
        let measurements: SudokuCellMeasurements
    }

    private struct FixtureReport: Encodable {
        let fixture: String
        let metrics: Metrics
        let blankAccuracy: Double?
        let equalSubdivision: Bool
        let milliseconds: Double
        let cells: [CellReport]
    }

    private struct Report: Encodable {
        let clean: Metrics
        let cleanBlankAccuracy: Double?
        let fixtures: [FixtureReport]
    }

    @MainActor
    func testSegmentationFixturesAndBlankClassificationBenchmark() async throws {
        let url = try resource("manifest", withExtension: "json")
        let fixtures = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: url))
        XCTAssertEqual(fixtures.count, 3)
        var clean = Metrics()
        var reports: [FixtureReport] = []

        for fixture in fixtures {
            let board = try load(fixture.id)
            let start = ProcessInfo.processInfo.systemUptime
            let result = try await SudokuCellSegmentation().segment(board, diagnostics: true)
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
            XCTAssertEqual(result.cells.count, 81, fixture.id)
            XCTAssertEqual(result.horizontalBoundaries.count, 10)
            XCTAssertEqual(result.verticalBoundaries.count, 10)
            for (found, authored) in zip(result.horizontalBoundaries, fixture.horizontal) {
                XCTAssertLessThanOrEqual(abs(found - authored), 3, fixture.id)
            }
            for (found, authored) in zip(result.verticalBoundaries, fixture.vertical) {
                XCTAssertLessThanOrEqual(abs(found - authored), 3, fixture.id)
            }
            XCTAssertFalse(result.usedEqualSubdivision, fixture.id)

            var metrics = Metrics()
            var cells: [CellReport] = []
            for (index, cell) in result.cells.enumerated() {
                XCTAssertEqual(cell.index, index)
                XCTAssertEqual(cell.row, index / 9)
                XCTAssertEqual(cell.column, index % 9)
                let authoredCenter = CGPoint(
                    x: (fixture.vertical[cell.column] + fixture.vertical[cell.column + 1]) / 2,
                    y: (fixture.horizontal[cell.row] + fixture.horizontal[cell.row + 1]) / 2
                )
                XCTAssertTrue(cell.originalBounds.contains(authoredCenter), "\(fixture.id) cell \(index)")
                XCTAssertEqual(cell.processedImage.width, 64)
                XCTAssertEqual(cell.processedImage.height, 64)
                let digit = fixture.digits[String(index)]
                metrics.record(expectedDigit: digit != nil, content: cell.content)
                if fixture.clean {
                    clean.record(expectedDigit: digit != nil, content: cell.content)
                    if digit != nil {
                        XCTAssertEqual(cell.content, .likelyDigit, "\(fixture.id) cell \(index)")
                    }
                }
                if fixture.uncertain.contains(index) {
                    XCTAssertEqual(cell.content, .uncertain)
                    XCTAssertNotNil(cell.diagnostics?.foregroundBounds)
                }
                cells.append(CellReport(index: index, expectedDigit: digit, content: cell.content,
                                        bounds: cell.originalBounds, foregroundBounds: cell.diagnostics?.foregroundBounds,
                                        measurements: cell.measurements))
            }
            let first = try XCTUnwrap(result.cells.first)
            let last = try XCTUnwrap(result.cells.last)
            XCTAssertEqual(first.content, .likelyDigit)
            XCTAssertEqual(last.content, .likelyDigit)
            XCTAssertEqual(first.originalBounds.origin, .zero)
            XCTAssertEqual(last.originalBounds.maxX, 900)
            XCTAssertEqual(last.originalBounds.maxY, 900)
            let narrow = try XCTUnwrap(first.diagnostics?.foregroundBounds)
            XCTAssertLessThan(narrow.width / narrow.height, 0.20)
            let offCenter = try XCTUnwrap(last.diagnostics?.foregroundBounds)
            XCTAssertGreaterThan(offCenter.midX, last.originalBounds.midX)
            XCTAssertGreaterThan(offCenter.midY, last.originalBounds.midY)

            if fixture.id == "low-contrast-noise" {
                XCTAssertNotEqual(result.cells[42].content, .likelyBlank)
                XCTAssertEqual(result.cells[11].content, .likelyBlank)
                XCTAssertGreaterThanOrEqual(result.cells[13].measurements.retainedComponents, 2)
            }
            reports.append(FixtureReport(fixture: fixture.id, metrics: metrics,
                                         blankAccuracy: metrics.blankAccuracy,
                                         equalSubdivision: result.usedEqualSubdivision,
                                         milliseconds: elapsed, cells: cells))
            try attachDiagnostics(board: board, result: result, name: fixture.id)
        }
        let report = Report(clean: clean, cleanBlankAccuracy: clean.blankAccuracy, fixtures: reports)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(report)
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "sudoku-cell-segmentation.json"
        attachment.lifetime = .keepAlways
        add(attachment)
        print(String(decoding: data, as: UTF8.self))
        XCTAssertEqual(clean.indexedCells, 162)
        XCTAssertEqual(clean.expectedBlanks, 140)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(clean.blankAccuracy), 0.995)
    }

    @MainActor
    func testEqualFallbackRequiresRegularEvidence() async throws {
        let board = try load("clean")
        let modified = render(CGSize(width: 900, height: 900)) { context in
            UIImage(cgImage: board).draw(at: .zero)
            context.cgContext.setFillColor(UIColor(white: 246.0 / 255, alpha: 1).cgColor)
            for y in [100, 400, 700] {
                context.cgContext.fill(CGRect(x: 0, y: y - 4, width: 900, height: 9))
            }
        }
        let result = try await SudokuCellSegmentation().segment(try XCTUnwrap(modified.cgImage))
        XCTAssertTrue(result.usedEqualSubdivision)
        XCTAssertEqual(result.horizontalBoundaries[4], 400)

        let empty = render(CGSize(width: 900, height: 900)) { context in
            context.cgContext.setFillColor(UIColor.white.cgColor)
            context.cgContext.fill(CGRect(x: 0, y: 0, width: 900, height: 900))
        }
        do {
            _ = try await SudokuCellSegmentation().segment(try XCTUnwrap(empty.cgImage))
            XCTFail("An image without grid evidence must not produce cells")
        } catch SudokuCellSegmentation.Failure.unreliableBoundaries {
            // The fallback is only available when the grid is sufficiently regular.
        }
    }

    private func resource(_ name: String, withExtension ext: String) throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: name, withExtension: ext, subdirectory: "Fixtures/CellSegmentation"
        ))
    }

    private func load(_ name: String) throws -> CGImage {
        let url = try resource(name, withExtension: "png")
        return try XCTUnwrap(UIImage(contentsOfFile: url.path)?.cgImage)
    }

    @MainActor
    private func attachDiagnostics(board: CGImage, result: SudokuCellSegmentationResult, name: String) throws {
        let original = UIImage(cgImage: board)
        attach(original, named: "\(name)-normalized-board")
        let overlay = render(CGSize(width: 900, height: 900)) { renderer in
            original.draw(at: .zero)
            let context = renderer.cgContext
            context.setStrokeColor(UIColor.systemBlue.cgColor)
            context.setLineWidth(2)
            for x in result.verticalBoundaries {
                context.move(to: CGPoint(x: x, y: 0))
                context.addLine(to: CGPoint(x: x, y: 900))
            }
            for y in result.horizontalBoundaries {
                context.move(to: CGPoint(x: 0, y: y))
                context.addLine(to: CGPoint(x: 900, y: y))
            }
            context.strokePath()
            for cell in result.cells {
                let tint = color(cell.content)
                context.setFillColor(tint.withAlphaComponent(0.12).cgColor)
                context.fill(cell.originalBounds)
                if let bounds = cell.diagnostics?.foregroundBounds {
                    context.setStrokeColor(tint.cgColor)
                    context.stroke(bounds)
                }
            }
        }
        attach(overlay, named: "\(name)-boundaries-classifications-and-foreground")

        let raw = try result.cells.map { cell in
            try XCTUnwrap(board.cropping(to: cell.originalBounds))
        }
        let processed = result.cells.map(\.processedImage)
        attach(sheet(raw, cells: result.cells), named: "\(name)-original-crops")
        attach(sheet(processed, cells: result.cells), named: "\(name)-processed-crops")
    }

    @MainActor
    private func sheet(_ images: [CGImage], cells: [SudokuSegmentedCellRecord]) -> UIImage {
        render(CGSize(width: 684, height: 684)) { renderer in
            for (image, cell) in zip(images, cells) {
                let rect = CGRect(x: cell.column * 76 + 4, y: cell.row * 76 + 4, width: 68, height: 68)
                let scale = min(rect.width / CGFloat(image.width), rect.height / CGFloat(image.height))
                let width = CGFloat(image.width) * scale
                let height = CGFloat(image.height) * scale
                let fit = CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
                UIImage(cgImage: image).draw(in: fit)
                renderer.cgContext.setStrokeColor(color(cell.content).cgColor)
                renderer.cgContext.stroke(rect, width: 2)
            }
        }
    }

    @MainActor
    private func render(_ size: CGSize, _ draw: (UIGraphicsImageRendererContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image(actions: draw)
    }

    @MainActor
    private func color(_ content: SudokuCellContent) -> UIColor {
        switch content {
        case .likelyBlank: return .systemGray
        case .likelyDigit: return .systemGreen
        case .uncertain: return .systemOrange
        }
    }

    private func attach(_ image: UIImage, named name: String) {
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
