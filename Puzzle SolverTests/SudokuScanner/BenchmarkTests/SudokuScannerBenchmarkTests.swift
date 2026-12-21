import UIKit
import XCTest
@testable import Puzzle_Solver

final class SudokuScannerBenchmarkTests: XCTestCase {
    private struct Fixture: Decodable {
        let id: String
        let image: String
        let width: Int
        let height: Int
        let source: String
        let orientation: String
        let scale: CGFloat
        let expectedBoard: [Int]
        let printedDigits: Int
        let difficulty: String
        let expectedDetection: Bool
    }

    // The scanner emits observations serially from its worker. XCTest reads them
    // only after process has awaited that worker, including on the error path.
    private final class Trace {
        var detection: (image: UIImage, corners: [CGPoint], confidence: Float)?
        #if DEBUG
        var quality: SudokuImageQuality?
        #endif
        var board: UIImage?
        var crops: [SudokuSegmentedCell] = []
        var cells: [SudokuDetectedCell] = []

        func observe(_ event: SudokuScanObservation) {
            switch event {
            #if DEBUG
            case let .quality(quality): self.quality = quality
            #endif
            case let .detection(image, corners, confidence): detection = (image, corners, confidence)
            case let .correctedBoard(image): board = image
            case let .segmentedCells(cells): crops = cells
            case let .reviewedCells(cells): self.cells = cells
            }
        }
    }

    private struct CellReport: Encodable {
        let row: Int
        let column: Int
        let expectedDigit: Int
        let recognizedDigit: Int?
        let confidence: Float?
        let reviewState: String?
        let inkDensity: CGFloat?
    }

    private struct FixtureReport: Encodable {
        let id: String
        let expectedDetection: Bool
        let detectorConfidence: Float?
        let corners: [CGPoint]?
        let outcome: String
        #if DEBUG
        var quality: SudokuImageQuality? = nil
        #endif
        let metrics: SudokuBenchmarkMetrics
        let cells: [CellReport]
    }

    private struct Report: Encodable {
        let preprocessing: String
        let runtime: String
        let deviceModel: String
        let metrics: SudokuBenchmarkMetrics
        let digitAccuracy: Double?
        let endToEndDigitAccuracy: Double?
        let fixtures: [FixtureReport]
    }

    func testHistoricalVisionBaseline() async throws {
        try await benchmark(.legacy)
    }

    #if DEBUG
    func testNormalizedVisionBenchmark() async throws {
        try await benchmark(.normalized)
    }
    #endif

    private func benchmark(_ preprocessing: SudokuScanCoordinator.Preprocessing) async throws {
        let bundle = Bundle(for: Self.self)
        let manifest = try XCTUnwrap(bundle.url(
            forResource: "manifest", withExtension: "json",
            subdirectory: "ExpectedBoards"
        ))
        let fixtures = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: manifest))
        XCTAssertFalse(fixtures.isEmpty)
        XCTAssertEqual(Set(fixtures.map(\.id)).count, fixtures.count)
        var totals = SudokuBenchmarkMetrics()
        var reports: [FixtureReport] = []

        for fixture in fixtures {
            XCTAssertEqual(fixture.expectedBoard.count, 81, fixture.id)
            XCTAssertTrue(fixture.expectedBoard.allSatisfy { (0...9).contains($0) }, fixture.id)
            XCTAssertEqual(fixture.expectedBoard.filter { $0 != 0 }.count, fixture.printedDigits, fixture.id)
            XCTAssertFalse(fixture.source.isEmpty)
            XCTAssertFalse(fixture.difficulty.isEmpty)
            let image = try load(fixture, bundle: bundle)
            let trace = Trace()
            let scanner = SudokuScanCoordinator()
            var result: SudokuScanResult?
            var detectionFailure = false
            var outcome = "returnedBoard"
            let start = ProcessInfo.processInfo.systemUptime
            do {
                result = try await scanner.process(image: image, preprocessing: preprocessing, observe: trace.observe)
            } catch SudokuImageImportError.boardCouldNotBeDetected {
                detectionFailure = true
                outcome = "boardCouldNotBeDetected"
            } catch SudokuImageImportError.incorrectCrop {
                outcome = trace.board == nil ? "perspectiveCorrection: incorrectCrop" : "segmentation: incorrectCrop"
            } catch SudokuImageImportError.ocrCouldNotReadEnoughNumbers {
                outcome = "ocrCouldNotReadEnoughNumbers"
            } catch {
                let stage = trace.detection == nil ? "preprocessingOrDetection" :
                    trace.board == nil ? "perspectiveCorrection" :
                    trace.crops.isEmpty ? "segmentation" : "recognition"
                outcome = "\(stage): \(String(reflecting: error))"
                XCTFail("\(fixture.id): \(outcome)")
            }
            let seconds = ProcessInfo.processInfo.systemUptime - start
            let detected: Bool? = trace.detection != nil ? true : detectionFailure ? false : nil
            var cellsByIndex: [Int: SudokuDetectedCell] = [:]
            for cell in trace.cells {
                guard (0..<9).contains(cell.row), (0..<9).contains(cell.column) else {
                    XCTFail("\(fixture.id): out-of-bounds scanner coordinate")
                    continue
                }
                let index = cell.row * 9 + cell.column
                XCTAssertNil(cellsByIndex.updateValue(cell, forKey: index), fixture.id)
            }
            if result != nil || outcome == "ocrCouldNotReadEnoughNumbers" {
                XCTAssertEqual(cellsByIndex.count, 81, fixture.id)
            }
            let predictions: [Int?] = (0..<81).map { index in
                cellsByIndex[index].map { $0.recognizedValue ?? 0 }
            }
            if let result {
                XCTAssertEqual(result.board.cells.flatMap { $0.map { $0.value ?? 0 } },
                               predictions.compactMap { $0 }, fixture.id)
            }
            func record(into metrics: inout SudokuBenchmarkMetrics) {
                metrics.record(
                    expected: fixture.expectedBoard, detected: detected,
                    expectedDetection: fixture.expectedDetection, predictions: predictions,
                    reviewCount: trace.cells.filter(\.needsReview).count,
                    returned: result != nil, seconds: seconds
                )
            }
            var metrics = SudokuBenchmarkMetrics()
            record(into: &metrics)
            record(into: &totals)
            let ink = Dictionary(uniqueKeysWithValues: trace.crops.map { ($0.row * 9 + $0.column, $0.inkDensity) })
            let cellReports = fixture.expectedBoard.enumerated().map { index, expected in
                CellReport(row: index / 9, column: index % 9, expectedDigit: expected,
                           recognizedDigit: predictions[index], confidence: cellsByIndex[index]?.confidence,
                           reviewState: cellsByIndex[index]?.reviewState.rawValue, inkDensity: ink[index])
            }
            var report = FixtureReport(
                id: fixture.id, expectedDetection: fixture.expectedDetection,
                detectorConfidence: trace.detection?.confidence, corners: trace.detection?.corners,
                outcome: outcome, metrics: metrics, cells: cellReports
            )
            #if DEBUG
            report.quality = trace.quality
            #endif
            reports.append(report)
            attachDiagnostics(fixture: fixture.id, original: image, trace: trace)
        }

        let report = Report(
            preprocessing: preprocessing.rawValue,
            runtime: ProcessInfo.processInfo.operatingSystemVersionString,
            deviceModel: await MainActor.run { UIDevice.current.model },
            metrics: totals, digitAccuracy: totals.digitAccuracy,
            endToEndDigitAccuracy: totals.endToEndDigitAccuracy, fixtures: reports
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let json = try encoder.encode(report)
        let attachment = XCTAttachment(data: json, uniformTypeIdentifier: "public.json")
        attachment.name = preprocessing == .legacy
            ? "sudoku-scanner-baseline.json" : "sudoku-scanner-\(preprocessing.rawValue).json"
        attachment.lifetime = .keepAlways
        add(attachment)
        print("Sudoku scanner benchmark: \(String(decoding: json, as: UTF8.self))")
        XCTAssertEqual(totals.imageCount, fixtures.count)
        XCTAssertEqual(totals.expectedPrintedDigits, fixtures.reduce(0) { $0 + $1.printedDigits })
    }

    func testMetricsCountRejectionAndDetectionFailureAgainstPrintedDigits() {
        let expected = [1, 2, 3] + Array(repeating: 0, count: 78)
        let exact = expected.map(Optional.some)
        let partial: [Int?] = [1, 8, 0, 7] + Array(repeating: 0, count: 77)
        var metrics = SudokuBenchmarkMetrics()
        metrics.record(expected: expected, detected: true, expectedDetection: true,
                       predictions: exact, reviewCount: 0, returned: true, seconds: 1)
        metrics.record(expected: expected, detected: true, expectedDetection: true,
                       predictions: partial, reviewCount: 2, returned: false, seconds: 2)
        metrics.record(expected: expected, detected: false, expectedDetection: true,
                       predictions: Array(repeating: nil, count: 81),
                       reviewCount: 0, returned: false, seconds: 3)
        XCTAssertEqual(metrics.imageCount, 3)
        XCTAssertEqual(metrics.detectedGrids, 2)
        XCTAssertEqual(metrics.failedGridDetections, 1)
        XCTAssertEqual(metrics.detectionExpectationMismatches, 1)
        XCTAssertEqual(metrics.expectedPrintedDigits, 9)
        XCTAssertEqual(metrics.correctlyRecognizedDigits, 4)
        XCTAssertEqual(metrics.incorrectlyRecognizedDigits, 1)
        XCTAssertEqual(metrics.missedPrintedDigits, 4)
        XCTAssertEqual(metrics.blankCellsRecognizedAsDigits, 1)
        XCTAssertEqual(metrics.correctlyRecognizedBlankCells, 155)
        XCTAssertEqual(metrics.unevaluatedBlankCells, 78)
        XCTAssertEqual(metrics.reviewRequiredCells, 2)
        XCTAssertEqual(metrics.exactFullBoardMatches, 1)
        XCTAssertEqual(metrics.digitAccuracy, 4.0 / 9)
        XCTAssertEqual(metrics.endToEndDigitAccuracy, 3.0 / 9)
        XCTAssertEqual(metrics.processingSeconds, 6)
        XCTAssertNil(SudokuBenchmarkMetrics().digitAccuracy)
    }

    private func load(_ fixture: Fixture, bundle: Bundle) throws -> UIImage {
        let url = try XCTUnwrap(bundle.url(
            forResource: fixture.image, withExtension: nil, subdirectory: "Fixtures"
        ))
        let decoded = try XCTUnwrap(UIImage(data: Data(contentsOf: url)))
        let pixels = try XCTUnwrap(decoded.cgImage)
        XCTAssertEqual(pixels.width, fixture.width)
        XCTAssertEqual(pixels.height, fixture.height)
        XCTAssertTrue(["up", "right"].contains(fixture.orientation))
        return UIImage(cgImage: pixels, scale: fixture.scale, orientation: fixture.orientation == "right" ? .right : .up)
    }

    private func attachDiagnostics(fixture: String, original: UIImage, trace: Trace) {
        attach(original, named: "\(fixture)-original")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        if let detection = trace.detection {
            let overlay = UIGraphicsImageRenderer(size: detection.image.size, format: format).image { context in
                detection.image.draw(at: .zero)
                context.cgContext.setStrokeColor(UIColor.red.cgColor)
                context.cgContext.setLineWidth(4)
                context.cgContext.addLines(between: detection.corners)
                context.cgContext.closePath()
                context.cgContext.strokePath()
            }
            attach(overlay, named: "\(fixture)-detected-boundaries")
        }
        if let board = trace.board { attach(board, named: "\(fixture)-rectified") }
        guard !trace.crops.isEmpty else { return }
        let slot: CGFloat = 72
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: slot * 9, height: slot * 9), format: format)
        for enhanced in [false, true] {
            let sheet = renderer.image { context in
                context.cgContext.setFillColor(UIColor.lightGray.cgColor)
                context.fill(CGRect(x: 0, y: 0, width: slot * 9, height: slot * 9))
                for crop in trace.crops {
                    let image = enhanced ? crop.enhanced : crop.original
                    image.draw(at: CGPoint(x: CGFloat(crop.column) * slot + 2, y: CGFloat(crop.row) * slot + 2))
                }
            }
            attach(sheet, named: "\(fixture)-\(enhanced ? "enhanced" : "original")-crops")
        }
    }

    private func attach(_ image: UIImage, named name: String) {
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
