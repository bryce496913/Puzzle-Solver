#if DEBUG
import UIKit
import XCTest
@testable import Puzzle_Solver

final class SudokuDigitRecognitionTests: XCTestCase {
    private struct Fixture: Decodable {
        let id: String
        let clean: Bool
        let digits: [String: Int]
    }

    private struct Metrics: Encodable {
        // Row = expected, column = OCR result. Zero represents no digit.
        var confusion = Array(repeating: Array(repeating: 0, count: 10), count: 10)
        var highConfidenceIncorrectDigits = 0
        var confirmedBlanks = 0
        var unresolvedBlanks = 0
        var lowConfidenceDigits = 0
        var conflicts = 0
        var uncertainContent = 0
        var retries = 0
        var initialRequests = 0
        var seconds: Double = 0

        var printed: Int { confusion.dropFirst().reduce(0) { $0 + $1.reduce(0, +) } }
        var correctDigits: Int { (1...9).reduce(0) { $0 + confusion[$1][$1] } }
        var missedDigits: Int { confusion.dropFirst().reduce(0) { $0 + $1[0] } }
        var incorrectAcceptedDigits: Int { printed - correctDigits - missedDigits }
        var blanks: Int { confusion[0].reduce(0, +) }
        var blankFalsePositives: Int { blanks - confusion[0][0] }
        var digitAccuracy: Double? { fraction(correctDigits, printed) }
        var blankAccuracy: Double? { fraction(confirmedBlanks, blanks) }
        var perDigit: [Double?] { (1...9).map { fraction(confusion[$0][$0], confusion[$0].reduce(0, +)) } }

        private func fraction(_ numerator: Int, _ denominator: Int) -> Double? {
            denominator == 0 ? nil : Double(numerator) / Double(denominator)
        }

        mutating func record(_ board: SudokuRecognitionResult, expected: [String: Int], seconds: Double) {
            self.seconds += seconds
            retries += board.retryRequests
            initialRequests += board.initialRequests
            for cell in board.cells {
                let truth = expected[String(cell.id)] ?? 0
                let predicted = cell.digit ?? 0
                confusion[truth][predicted] += 1
                if truth == 0 && predicted == 0 {
                    if cell.status == .confirmedBlank { confirmedBlanks += 1 }
                    else { unresolvedBlanks += 1 }
                }
                if cell.evidenceStatus == .highConfidenceDigit && truth != predicted {
                    highConfidenceIncorrectDigits += 1
                }
                if cell.evidenceStatus == .lowConfidenceDigit { lowConfidenceDigits += 1 }
                if cell.status == .conflictingDigit { conflicts += 1 }
                if cell.status == .unrecognizedPrintedContent { uncertainContent += 1 }
            }
        }
    }

    private struct Summary: Encodable {
        let group: String
        let policy: SudokuDigitRecognition.Policy
        let revision: Int
        let metrics: Metrics
        let printedDigitAccuracy: Double?
        let blankAccuracy: Double?
        let accuracyByDigit1Through9: [Double?]
        let incorrectAcceptedDigits: Int
        let missedPrintedDigits: Int
        let blankFalsePositives: Int

        init(group: String, policy: SudokuDigitRecognition.Policy, revision: Int, metrics: Metrics) {
            self.group = group
            self.policy = policy
            self.revision = revision
            self.metrics = metrics
            printedDigitAccuracy = metrics.digitAccuracy
            blankAccuracy = metrics.blankAccuracy
            accuracyByDigit1Through9 = metrics.perDigit
            incorrectAcceptedDigits = metrics.incorrectAcceptedDigits
            missedPrintedDigits = metrics.missedDigits
            blankFalsePositives = metrics.blankFalsePositives
        }
    }

    private struct FixtureReport: Encodable {
        let summary: Summary
        let cells: [SudokuCellRecognition]
        let expectedDigits: [String: Int]
    }

    private struct Benchmark: Encodable {
        let clean: [Summary]
        let fixtures: [FixtureReport]
    }

    func testVisionRecognitionBenchmark() async throws {
        let url = try resource("manifest", ext: "json")
        let fixtures = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: url))
        XCTAssertEqual(fixtures.count, 3)
        var cleanReports: [Summary] = []
        var individual: [FixtureReport] = []
        for policy in [SudokuDigitRecognition.Policy.grayscaleOnly, .selectiveRetries] {
            var clean = Metrics()
            var revision: Int?
            for fixture in fixtures {
                let segmentation = try await load(fixture.id)
                let start = ProcessInfo.processInfo.systemUptime
                let result = try await SudokuDigitRecognition().recognize(segmentation, policy: policy)
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                XCTAssertEqual(result.cells.map(\.id), Array(0..<81))
                XCTAssertLessThanOrEqual(result.retryRequests, 2 * result.initialRequests)
                revision = result.revision
                if fixture.clean { clean.record(result, expected: fixture.digits, seconds: elapsed) }

                var metrics = Metrics()
                metrics.record(result, expected: fixture.digits, seconds: elapsed)
                individual.append(FixtureReport(
                    summary: Summary(group: fixture.id, policy: policy, revision: result.revision, metrics: metrics),
                    cells: result.cells, expectedDigits: fixture.digits
                ))
            }
            XCTAssertEqual(clean.printed, 22)
            XCTAssertEqual(clean.blanks, 140)
            if policy == .grayscaleOnly { XCTAssertEqual(clean.retries, 0) }
            cleanReports.append(Summary(group: "clean synthetic", policy: policy,
                                        revision: try XCTUnwrap(revision), metrics: clean))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Benchmark(clean: cleanReports, fixtures: individual))
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "sudoku-vision-recognition.json"
        attachment.lifetime = .keepAlways
        add(attachment)
        for summary in cleanReports {
            let compact = try JSONEncoder().encode(summary)
            print("Sudoku OCR benchmark: \(String(decoding: compact, as: UTF8.self))")
        }
    }

    func testDigitTokenParsingRejectsAmbiguousOCR() {
        for digit in 1...9 { XCTAssertEqual(SudokuDigitRecognition.printedDigit(" \(digit)\n"), digit) }
        for text in ["0", "I", "l", "O", "S", "|", "7.", "1 7", "18", "7\n1", "①", "١", " "] {
            XCTAssertNil(SudokuDigitRecognition.printedDigit(text), text)
        }
    }

    func testUnresolvedEvidenceAndVariantDisagreementStayReviewable() async throws {
        let segmentation = try await load("low-contrast-noise")
        let first = segmentation.cells[0]
        let weak = segmentation.cells[39]
        let unrecognized = try SudokuDigitRecognition.score(weak, observations: [[]])
        XCTAssertEqual(unrecognized.status, .unrecognizedPrintedContent)
        XCTAssertNil(unrecognized.digit)
        XCTAssertTrue(unrecognized.requiresReview)

        let close = try SudokuDigitRecognition.score(first, observations: [[
            SudokuOCRCandidate(digit: 1, visionConfidence: 0.94),
            SudokuOCRCandidate(digit: 7, visionConfidence: 0.93)
        ]])
        XCTAssertEqual(close.digit, 1)
        XCTAssertEqual(close.status, .lowConfidenceDigit)
        XCTAssertEqual(close.alternatives.map(\.digit), [7])

        let consensus = try SudokuDigitRecognition.score(first, observations: [
            [.init(digit: 1, visionConfidence: 0.82)], [.init(digit: 1, visionConfidence: 0.78)]
        ])
        XCTAssertEqual(consensus.agreeingVariants, 2)
        XCTAssertEqual(consensus.status, .highConfidenceDigit)

        let disagreement = try SudokuDigitRecognition.score(first, observations: [
            [.init(digit: 1, visionConfidence: 0.97)], [.init(digit: 7, visionConfidence: 0.94)]
        ])
        XCTAssertEqual(disagreement.status, .lowConfidenceDigit)
        XCTAssertTrue(disagreement.requiresReview)
    }

    func testSerialRetriesAndConflictsNeverInventDigits() async throws {
        let segmentation = try await load("clean")
        let reader = SudokuDigitRecognition { _, _ in [.init(digit: 7, visionConfidence: 0.45)] }
        var result = try await reader.recognize(segmentation)
        XCTAssertEqual(result.initialRequests, 11)
        XCTAssertGreaterThan(result.retryRequests, 11)
        XCTAssertLessThanOrEqual(result.retryRequests, 22)
        XCTAssertTrue(result.cells.filter { $0.digit != nil }.allSatisfy { $0.digit == 7 })
        XCTAssertEqual(result.cells[0].status, .conflictingDigit)
        XCTAssertEqual(result.cells[9].status, .conflictingDigit)
        XCTAssertEqual(result.cells[1].status, .confirmedBlank)

        result.confirm(1, at: 0)
        XCTAssertEqual(result.cells[0].status, .manuallyCorrected)
        XCTAssertEqual(result.cells[0].ocrConfidence, 0.45)
        result.confirm(nil, at: 9)
        XCTAssertEqual(result.cells[9].status, .userConfirmedBlank)
        XCTAssertNil(result.cells[9].digit)
    }

    func testCancellationDuringRecognitionPhases() async throws {
        let segmentation = try await load("clean")
        for phase: SudokuRecognitionProgress.Phase in [.initial, .retry, .assembly] {
            let reader = SudokuDigitRecognition { _, _ in [] }
            do {
                _ = try await reader.recognize(segmentation) { progress in
                    if progress.phase == phase {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                }
                XCTFail("Recognition finished after cancellation during \(phase)")
            } catch is CancellationError {
                // The worker cooperatively observes cancellation from each phase.
            }
        }
    }

    private func resource(_ name: String, ext: String) throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: name, withExtension: ext, subdirectory: "Fixtures/CellSegmentation"
        ))
    }

    private func load(_ name: String) async throws -> SudokuCellSegmentationResult {
        let image = try XCTUnwrap(UIImage(contentsOfFile: resource(name, ext: "png").path)?.cgImage)
        return try await SudokuCellSegmentation().segment(image)
    }
}
#endif
