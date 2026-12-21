#if DEBUG
import Darwin
import UIKit
import XCTest
@testable import Puzzle_Solver

final class SudokuEndToEndBenchmarkTests: XCTestCase {
    private struct Corpus: Decodable {
        let version: String
        let fixtures: [Fixture]
    }

    private struct Fixture: Decodable {
        let id: String
        let image: String
        let source: String
        let scale: CGFloat?
        let orientation: String?
        let expectedBoard: [Int]
        let expectedDetection: Bool
        let category: String?
        let media: String?
        let puzzleGroup: String?
        let verification: String?
        let corners: [[Double]]?
    }

    private struct Counts: Encodable {
        var images = 0, expectedGrids = 0, automatic = 0, rejectedImagesAccepted = 0
        var corrected = 0, segmentedCells = 0, indexed = 0, mappingChecked = 0, mapped = 0
        var printed = 0, correct = 0, wrong = 0, missed = 0
        var blanks = 0, correctBlanks = 0, falseForeground = 0, exact = 0
        var highConfidenceWrong = 0, reviewedCells = 0, reviewBoards = 0
        var silentImports = 0, importEligibleBoards = 0, initialOCR = 0, retries = 0
        var confusion = Array(repeating: Array(repeating: 0, count: 10), count: 10)
    }

    private struct Report: Encodable {
        let dataset: String
        let acceptance: Bool
        let counts: Counts
        let digitAccuracy: Double?
        let blankAccuracy: Double?
        let automaticDetectionRate: Double?
        let perspectiveSuccessRate: Double?
        let indexingRate: Double?
        let geometricMappingRate: Double?
        let exactBoardRate: Double?
        let averageReviewCells: Double?
        let medianSeconds: Double?
        let p95Seconds: Double?
        let processPeakResidentBytes: UInt64?
        let cases: [CaseReport]
    }

    private struct CaseReport: Encodable {
        let id: String
        let stage: String
        let failures: [String]
        let timings: [String: Double]
        let totalSeconds: Double
        let visionRevision: Int?
        let quality: [String]
    }

    func testDevelopmentEndToEndBenchmark() async throws {
        let manifest = try resource("manifest.json", folder: "ExpectedBoards")
        let fixtures = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: manifest))
        XCTAssertFalse(fixtures.isEmpty)
        try await benchmark(fixtures, version: "synthetic-v1", folder: "Fixtures", acceptance: false)
        let mapped = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: resource(
            "pipeline-manifest.json", folder: "Fixtures/GridDetection"
        )))
        try await benchmark(mapped, version: "synthetic-geometry-v1", folder: "Fixtures/GridDetection", acceptance: false)
    }

    func testCleanPhotoAcceptanceBenchmark() async throws {
        let manifest = try resource("manifest.json", folder: "Fixtures/Acceptance")
        let corpus = try JSONDecoder().decode(Corpus.self, from: Data(contentsOf: manifest))
        let quotas = [
            "cleanPrintedPhoto": 100, "screenshot": 20, "rotatedPhoto": 20, "perspectivePhoto": 20,
            "lowContrast": 15, "unevenLighting": 15, "surroundingText": 10, "invalidOrIncomplete": 15
        ]
        let counts = Dictionary(grouping: corpus.fixtures, by: { $0.category ?? "" }).mapValues(\.count)
        let missing = quotas.keys.sorted().filter { counts[$0, default: 0] < quotas[$0, default: 0] }
        guard missing.isEmpty else {
            throw XCTSkip("Acceptance corpus \(corpus.version) is incomplete: \(missing.joined(separator: ", "))")
        }
        XCTAssertEqual(Set(corpus.fixtures.map(\.id)).count, corpus.fixtures.count)
        guard corpus.fixtures.allSatisfy({
            !($0.puzzleGroup ?? "").isEmpty && !($0.verification ?? "").isEmpty &&
            !$0.source.isEmpty && ($0.category == "invalidOrIncomplete"
                ? !$0.expectedDetection
                : ($0.expectedDetection && $0.expectedBoard.contains(where: { $0 != 0 }) &&
                   $0.corners.flatMap { Projection($0) } != nil))
        }) else { return XCTFail("Acceptance fixtures need provenance, independent verification and annotated geometry") }
        let development = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: resource(
            "manifest.json", folder: "ExpectedBoards"
        )))
        let developmentBoards = Set(development.filter(\.expectedDetection).map(\.expectedBoard))
        guard corpus.fixtures.allSatisfy({ fixture in
            let category = fixture.category ?? ""
            return (category != "cleanPrintedPhoto" || fixture.media == "photograph")
                && fixture.puzzleGroup != "classic-530070000"
                && (!fixture.expectedDetection || !developmentBoards.contains(fixture.expectedBoard))
        }) else { return XCTFail("Acceptance clean fixtures must be photographs and must not share development puzzles") }
        let clean = corpus.fixtures.filter { $0.category == "cleanPrintedPhoto" }
        let challenge = corpus.fixtures.filter { $0.category != "cleanPrintedPhoto" }
        try await benchmark(clean, version: corpus.version + "-clean", folder: "Fixtures/Acceptance", acceptance: true)
        try await benchmark(challenge, version: corpus.version + "-challenge", folder: "Fixtures/Acceptance", acceptance: false)
    }

    private func benchmark(_ fixtures: [Fixture], version: String, folder: String, acceptance: Bool) async throws {
        var counts = Counts()
        var reports: [CaseReport] = []
        for fixture in fixtures {
            guard fixture.expectedBoard.count == 81, fixture.expectedBoard.allSatisfy({ (0...9).contains($0) }) else {
                XCTFail("Malformed ground truth: \(fixture.id)")
                continue
            }
            counts.images += 1
            if fixture.expectedDetection { counts.expectedGrids += 1 }
            let start = ProcessInfo.processInfo.systemUptime
            var stageStart = start
            var stage = "acquisition"
            var timings: [String: Double] = [:]
            func advance(_ next: String) {
                let now = ProcessInfo.processInfo.systemUptime
                timings[stage] = now - stageStart
                stageStart = now
                stage = next
            }
            var result: SudokuRecognitionResult?
            var failures: Set<String> = []
            var quality: [String] = []
            do {
                let decoded = try SudokuScanImage(data: Data(contentsOf: resource(fixture.image, folder: folder)))
                let input: UIImage
                if let scale = fixture.scale, let raster = decoded.image.cgImage {
                    let orientation: UIImage.Orientation = fixture.orientation == "right" ? .right : decoded.image.imageOrientation
                    input = UIImage(cgImage: raster, scale: scale, orientation: orientation)
                } else {
                    input = decoded.image
                }
                advance("preprocessing")
                let prepared = try await SudokuImagePreprocessing().prepare(input)
                quality = prepared.quality.issues.map(\.rawValue)
                if !quality.isEmpty { failures.insert("poorImageQuality") }
                if quality.contains("lowContrast") { failures.insert("lowContrast") }
                advance("gridDetection")
                let detector = SudokuGridDetection()
                let search = try await detector.search(prepared)
                guard let grid = search.automatic else { throw search.issue ?? SudokuGridIssue.noGrid }
                if fixture.expectedDetection { counts.automatic += 1 }
                else { counts.rejectedImagesAccepted += 1; failures.insert("falseGrid") }

                advance("perspectiveCorrection")
                let board = try await detector.rectify(prepared, corners: grid.corners)
                counts.corrected += 1
                advance("segmentation")
                let cells = try await SudokuCellSegmentation().segment(board, diagnostics: true)
                counts.segmentedCells += cells.cells.count
                for (index, cell) in cells.cells.enumerated() where cell.index == index && cell.row == index / 9 && cell.column == index % 9 { counts.indexed += 1 }
                if let reference = fixture.corners,
                   let expected = Projection(reference),
                   let actual = Projection(grid.corners.points.map { [Double($0.x), Double($0.y)] }) {
                    if zip(expected.points, actual.points).contains(where: { pair in
                        hypot(pair.0[0] - pair.1[0], pair.0[1] - pair.1[1]) > expected.diagonal * 0.08
                    }) { failures.insert("incorrectPerspectiveCorrection") }
                    for cell in cells.cells {
                        counts.mappingChecked += 1
                        let anchor = expected.project((Double(cell.column) + 0.5) / 9, (Double(cell.row) + 0.5) / 9)
                        if let point = actual.inverse(anchor), cell.originalBounds.contains(point) { counts.mapped += 1 }
                        else { failures.insert("cellBoundaryDrift") }
                    }
                }
                if cells.cells.contains(where: { $0.measurements.suppressedLinePixels > 0 }) {
                    failures.insert("gridLineInterferenceObserved")
                }
                advance("visionAndReview")
                result = try await SudokuDigitRecognition().recognize(cells)
                advance("complete")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures.insert(stage + ": " + error.localizedDescription)
                advance(stage)
            }

            if fixture.expectedDetection {
                score(fixture.expectedBoard, result: result, counts: &counts, failures: &failures)
            }
            if let result {
                counts.initialOCR += result.initialRequests
                counts.retries += result.retryRequests
                if result.reviewedBoard() != nil {
                    counts.importEligibleBoards += 1
                    if result.cells.contains(where: \.requiresReview) { counts.silentImports += 1 }
                }
            }
            reports.append(CaseReport(id: fixture.id, stage: stage, failures: failures.sorted(), timings: timings,
                                      totalSeconds: ProcessInfo.processInfo.systemUptime - start,
                                      visionRevision: result?.revision, quality: quality))
        }

        let durations = reports.map(\.totalSeconds).sorted()
        let fractions = (
            digit: ratio(counts.correct, counts.printed), blank: ratio(counts.correctBlanks, counts.blanks),
            grid: ratio(counts.automatic, counts.expectedGrids), index: ratio(counts.indexed, counts.segmentedCells)
        )
        let median: Double? = durations.isEmpty ? nil
            : (durations[(durations.count - 1) / 2] + durations[durations.count / 2]) / 2
        let p95 = durations.isEmpty ? nil : durations[Int(ceil(Double(durations.count) * 0.95)) - 1]
        let summary = Report(
            dataset: version, acceptance: acceptance, counts: counts, digitAccuracy: fractions.digit,
            blankAccuracy: fractions.blank, automaticDetectionRate: fractions.grid,
            perspectiveSuccessRate: ratio(counts.corrected, counts.expectedGrids + counts.rejectedImagesAccepted),
            indexingRate: fractions.index, geometricMappingRate: ratio(counts.mapped, counts.mappingChecked),
            exactBoardRate: ratio(counts.exact, counts.expectedGrids),
            averageReviewCells: ratio(counts.reviewedCells, counts.reviewBoards), medianSeconds: median,
            p95Seconds: p95, processPeakResidentBytes: processPeakRSS(), cases: reports
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let attachment = XCTAttachment(data: try encoder.encode(summary), uniformTypeIdentifier: "public.json")
        attachment.name = "sudoku-end-to-end-" + version + ".json"
        attachment.lifetime = .keepAlways
        add(attachment)
        print("Sudoku end-to-end \(version): digits \(counts.correct)/\(counts.printed), blanks \(counts.correctBlanks)/\(counts.blanks), detection \(counts.automatic)/\(counts.expectedGrids), exact \(counts.exact)/\(counts.expectedGrids)")
        XCTAssertEqual(counts.indexed, counts.segmentedCells)
        XCTAssertEqual(counts.silentImports, 0)
        if acceptance {
            XCTAssertGreaterThanOrEqual(fractions.digit ?? 0, 0.98)
            XCTAssertGreaterThanOrEqual(fractions.blank ?? 0, 0.995)
            XCTAssertGreaterThanOrEqual(fractions.grid ?? 0, 0.99)
            XCTAssertGreaterThan(counts.mappingChecked, 0)
            XCTAssertEqual(counts.mappingChecked, counts.segmentedCells)
            XCTAssertEqual(counts.mapped, counts.mappingChecked)
        }
    }

    private func score(_ expected: [Int], result: SudokuRecognitionResult?, counts: inout Counts,
                       failures: inout Set<String>) {
        var exact = result != nil
        if let result {
            counts.reviewBoards += 1
            counts.reviewedCells += result.cells.filter(\.requiresReview).count
        }
        for (index, truth) in expected.enumerated() {
            let cell = result?.cells[index]
            let predicted = cell?.digit ?? 0
            counts.confusion[truth][predicted] += 1
            if predicted != truth || (truth == 0 && cell?.status != .confirmedBlank) { exact = false }
            if truth > 0 {
                counts.printed += 1
                if predicted == truth { counts.correct += 1 }
                else if predicted == 0 {
                    counts.missed += 1
                    failures.insert(cell?.status == .confirmedBlank ? "falseBlank" : "missedDigit")
                } else {
                    counts.wrong += 1
                    failures.insert("incorrectDigit")
                    let pair = [min(truth, predicted), max(truth, predicted)]
                    if [[1, 7], [3, 8], [5, 6], [6, 8], [8, 9]].contains(pair) { failures.insert("similarDigitConfusion") }
                }
            } else {
                counts.blanks += 1
                if cell?.status == .confirmedBlank { counts.correctBlanks += 1 }
                else if predicted > 0 { counts.falseForeground += 1; failures.insert("falseForeground") }
            }
            if predicted != truth && cell?.evidenceStatus == .highConfidenceDigit {
                counts.highConfidenceWrong += 1
                failures.insert("confidenceClassification")
            }
        }
        if exact { counts.exact += 1 }
    }

    private func resource(_ file: String, folder: String) throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: file, withExtension: nil, subdirectory: folder))
    }

    private func ratio(_ numerator: Int, _ denominator: Int) -> Double? {
        denominator == 0 ? nil : Double(numerator) / Double(denominator)
    }

    private func processPeakRSS() -> UInt64? {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let capacity = Int(count)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? UInt64(info.resident_size_max) : nil
    }

    // Independent square-to-photo projective mapping of four annotated corners.
    // Expected centers are projected into the photo, then inverted through the
    // detected quadrilateral to check actual extracted cell bounds.
    private struct Projection {
        let points: [[Double]]
        let a: Double, b: Double, c: Double, d: Double, e: Double, f: Double, g: Double, h: Double

        init?(_ points: [[Double]]) {
            guard points.count == 4, points.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isFinite) }) else { return nil }
            self.points = points
            let p = points[0], q = points[1], r = points[2], s = points[3]
            let dx = q[0] - r[0], dy = q[1] - r[1]
            let ex = s[0] - r[0], ey = s[1] - r[1]
            let rx = p[0] - q[0] + r[0] - s[0], ry = p[1] - q[1] + r[1] - s[1]
            let determinant = dx * ey - ex * dy
            guard abs(determinant) > 1e-9 else { return nil }
            let xFactor = (rx * ey - ex * ry) / determinant
            let yFactor = (dx * ry - rx * dy) / determinant
            g = xFactor
            h = yFactor
            a = q[0] * (1 + xFactor) - p[0]
            b = s[0] * (1 + yFactor) - p[0]
            c = p[0]
            d = q[1] * (1 + xFactor) - p[1]
            e = s[1] * (1 + yFactor) - p[1]
            f = p[1]
        }

        var diagonal: Double { hypot(points[0][0] - points[2][0], points[0][1] - points[2][1]) }

        func project(_ u: Double, _ v: Double) -> (Double, Double) {
            let denominator = g * u + h * v + 1
            return ((a * u + b * v + c) / denominator, (d * u + e * v + f) / denominator)
        }

        func inverse(_ point: (Double, Double)) -> CGPoint? {
            let (x, y) = point
            let aa = a - x * g, bb = b - x * h, dd = d - y * g, ee = e - y * h
            let determinant = aa * ee - bb * dd
            guard abs(determinant) > 1e-9 else { return nil }
            let u = ((x - c) * ee - bb * (y - f)) / determinant
            let v = (aa * (y - f) - dd * (x - c)) / determinant
            return CGPoint(x: u * 900, y: v * 900)
        }
    }
}

#endif
