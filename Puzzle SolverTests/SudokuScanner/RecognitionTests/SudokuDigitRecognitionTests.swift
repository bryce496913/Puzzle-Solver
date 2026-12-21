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

    func testReviewGatesImportAndUndoRestoresEvidenceAndConflictState() throws {
        var result = reviewResult()
        let before = result.cells[1]
        XCTAssertNil(result.reviewedBoard())
        XCTAssertEqual(result.nextIssue(after: 0), 1)
        result.confirm(1, at: 1)
        XCTAssertEqual(result.cells[0].status, .highConfidenceDigit)
        XCTAssertEqual(result.cells[1].originalDigit, 8)
        XCTAssertEqual(result.cells[1].originalStatus, .highConfidenceDigit)
        XCTAssertEqual(result.cells[1].ocrConfidence, 0.90)
        XCTAssertEqual(result.nextIssue(after: 1), 11)

        result.restore(before)
        XCTAssertEqual(result.cells[0].status, .conflictingDigit)
        XCTAssertEqual(result.cells[1].status, .conflictingDigit)

        result.confirm(1, at: 1)
        result.clear(at: 1)
        XCTAssertNil(result.cells[1].digit)
        XCTAssertEqual(result.cells[1].status, .clearedNeedsConfirmation)
        XCTAssertNil(result.reviewedBoard())
        result.confirm(nil, at: 1)
        XCTAssertEqual(result.cells[1].status, .userConfirmedBlank)
        XCTAssertEqual(result.nextIssue(after: 1), 11)
        result.confirm(6, at: 11)
        XCTAssertEqual(result.nextIssue(after: 11), 2)
        XCTAssertNil(result.reviewedBoard())

        result.confirm(3, at: 2)
        let board = try XCTUnwrap(result.reviewedBoard())
        XCTAssertEqual(board.cells[0][0].value, 8)
        XCTAssertNil(board.cells[0][1].value)
        XCTAssertEqual(board.cells[0][2].value, 3)
        XCTAssertEqual(board.cells[1][2].value, 6)
    }

    func testReviewRejectsInvalidValueAndIncompleteLayout() {
        let valid = reviewResult()
        let invalid = reviewResult(first: 10)
        XCTAssertNil(invalid.reviewedBoard())
        XCTAssertTrue(invalid.importExplanation?.contains("valid digits") == true)
        let incomplete = SudokuRecognitionResult(cells: Array(valid.cells.dropLast()),
                                                 initialRequests: 0, retryRequests: 0, revision: 3)
        XCTAssertNil(incomplete.reviewedBoard())
    }

    private func reviewResult(first: Int = 8) -> SudokuRecognitionResult {
        let digits = [0: first, 1: 8, 2: 3]
        let cells = (0..<81).map { index -> SudokuCellRecognition in
            let status: SudokuRecognitionStatus
            switch index {
            case 0, 1: status = .highConfidenceDigit
            case 2: status = .lowConfidenceDigit
            case 11: status = .unrecognizedPrintedContent
            default: status = .confirmedBlank
            }
            return SudokuCellRecognition(row: index / 9, column: index % 9, digit: digits[index],
                                         ocrConfidence: 0.90, alternatives: [], agreeingVariants: 1,
                                         attemptedVariants: 1, foregroundConfidence: 0.9, evidenceStatus: status)
        }
        return SudokuRecognitionResult(cells: cells, initialRequests: 4, retryRequests: 0, revision: 3)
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
final class SudokuScanSolverIntegrationTests: XCTestCase {
    private let expected: [[Int?]] = [
        [5, 3, 4, 6, 7, 8, 9, 1, 2], [6, 7, 2, 1, 9, 5, 3, 4, 8], [1, 9, 8, 3, 4, 2, 5, 6, 7],
        [8, 5, 9, 7, 6, 1, 4, 2, 3], [4, 2, 6, 8, 5, 3, 7, 9, 1], [7, 1, 3, 9, 2, 4, 8, 5, 6],
        [9, 6, 1, 5, 3, 7, 2, 8, 4], [2, 8, 7, 4, 1, 9, 6, 3, 5], [3, 4, 5, 2, 8, 6, 1, 7, 9]
    ]

    func testRecognizedUniquePuzzleTransfersExactGivensAndSolves() throws {
        let review = recognition(of: .example)
        let imported = try XCTUnwrap(review.reviewedBoard())
        XCTAssertEqual(imported, .example)
        XCTAssertEqual(imported.cells.flatMap { $0 }.count, 81)
        XCTAssertEqual(review.confirmedClueCount, 30)
        XCTAssertTrue(imported.cells.allSatisfy { $0.count == 9 })
        let solved = SudokuSolver().solve(imported)
        XCTAssertEqual(solved.state, .solved)
        XCTAssertEqual(solved.solvedBoard?.values(), expected)
        XCTAssertEqual(solved.initialBoard, imported)
    }

    func testManualCorrectionAndConfirmedBlankReachSameUniqueSolution() throws {
        var values = SudokuBoard.example.values()
        values[0][0] = 4
        values[0][2] = 1
        var review = recognition(of: SudokuBoard(values: values), uncertain: [0, 2])
        XCTAssertNil(review.reviewedBoard())
        review.confirm(5, at: 0)
        review.clear(at: 2)
        XCTAssertNil(review.reviewedBoard())
        review.confirm(nil, at: 2)
        let imported = try XCTUnwrap(review.reviewedBoard())
        XCTAssertEqual(imported, .example)
        XCTAssertEqual(review.cells[0].originalDigit, 4)
        XCTAssertTrue(imported.cells[0][0].isGiven)
        XCTAssertFalse(imported.cells[0][2].isGiven)
        XCTAssertEqual(SudokuSolver().solve(imported).solvedBoard?.values(), expected)
    }

    func testRowColumnAndBoxDuplicatesUseProductionValidation() {
        let cases: [(LogicGridCoordinate, SudokuValidationIssue.Scope)] = [
            (.init(row: 0, column: 4), .row),
            (.init(row: 4, column: 0), .column),
            (.init(row: 1, column: 1), .box)
        ]
        let start = SudokuBoard.empty.settingValue(8, at: .init(row: 0, column: 0))
        for (coordinate, scope) in cases {
            let duplicate = start.settingValue(8, at: coordinate)
            XCTAssertEqual(SudokuValidator.validate(duplicate).issues.map(\.scope), [scope])
            let review = recognition(of: duplicate)
            XCTAssertEqual(review.cells.filter(\.hasConflict).count, 2)
            XCTAssertNil(review.reviewedBoard())
            XCTAssertEqual(SudokuSolver().solve(duplicate).state, .invalid)
        }
    }

    func testUnderSeventeenCluesWarnsAndRemainsEditable() throws {
        var puzzle = SudokuBoard.empty
        for index in 0..<16 {
            let coordinate = LogicGridCoordinate(row: index / 9, column: index % 9)
            puzzle = puzzle.settingValue(expected[coordinate.row][coordinate.column], at: coordinate, markGiven: true)
        }
        let review = recognition(of: puzzle)
        XCTAssertEqual(review.confirmedClueCount, 16)
        XCTAssertNotNil(SudokuImportedDraft.clueAdvisory(for: 16))
        XCTAssertNil(SudokuImportedDraft.clueAdvisory(for: 17))
        XCTAssertEqual(try XCTUnwrap(review.reviewedBoard()), puzzle)
    }

    func testUnsolvableAndAmbiguousImportsNeverReturnArbitrarySolution() throws {
        let unsolvable = SudokuBoard.example.settingValue(1, at: .init(row: 0, column: 2), markGiven: true)
        let unsolvableImport = try XCTUnwrap(recognition(of: unsolvable).reviewedBoard())
        XCTAssertTrue(SudokuValidator.validate(unsolvableImport).canSolve)
        let failure = SudokuSolver().solve(unsolvableImport)
        XCTAssertEqual(failure.state, .unsolvable)
        XCTAssertNil(failure.solvedBoard)

        var values = expected
        for coordinate in [(0, 3), (0, 4), (3, 3), (3, 4)] { values[coordinate.0][coordinate.1] = nil }
        let ambiguous = try XCTUnwrap(recognition(of: SudokuBoard(values: values)).reviewedBoard())
        XCTAssertGreaterThanOrEqual(ambiguous.filledCount, 17)
        XCTAssertNil(SudokuImportedDraft.clueAdvisory(for: ambiguous.filledCount))
        let result = SudokuSolver().solve(ambiguous)
        XCTAssertEqual(result.state, .multipleSolutions)
        XCTAssertNil(result.solvedBoard)
        XCTAssertTrue(result.steps.isEmpty)
    }

    func testCompletedBoardAndInterruptedSolverOutcomes() async throws {
        let imported = try XCTUnwrap(recognition(of: SudokuBoard(values: expected)).reviewedBoard())
        let complete = SudokuSolver().solve(imported)
        XCTAssertTrue(complete.isSolved)
        XCTAssertTrue(complete.steps.isEmpty)
        XCTAssertEqual(complete.solvedBoard?.values(), expected)

        let limited = SudokuSolver().solve(.example, options: .init(maxNodes: 0))
        XCTAssertEqual(limited.state, .timedOut)
        XCTAssertNil(limited.solvedBoard)
        let cancelled = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return SudokuSolver().solve(.example).solvedBoard
        }.value
        XCTAssertNil(cancelled)
    }

    func testRepeatedImportPreservesEditsAndResetUntilDifferentReviewIsAccepted() throws {
        let reviewed = try XCTUnwrap(recognition(of: .example).reviewedBoard())
        var draft = SudokuImportedDraft(reviewedBoard: reviewed)
        let firstID = draft.id
        draft.board = draft.board.settingValue(4, at: .init(row: 0, column: 2), markGiven: true)
        draft.accept(reviewed)
        XCTAssertEqual(draft.id, firstID)
        XCTAssertEqual(draft.board.cells[0][2].value, 4)
        draft.board = .empty
        draft.accept(reviewed)
        XCTAssertEqual(draft.id, firstID)
        XCTAssertEqual(draft.board, .empty)
        let replacement = try XCTUnwrap(recognition(of: SudokuBoard(values: expected)).reviewedBoard())
        draft.accept(replacement)
        XCTAssertNotEqual(draft.id, firstID)
        XCTAssertEqual(draft.board, replacement)
    }

    private func recognition(of board: SudokuBoard, uncertain: Set<Int> = []) -> SudokuRecognitionResult {
        let cells = board.cells.flatMap { $0 }.enumerated().map { index, cell in
            let status: SudokuRecognitionStatus
            if uncertain.contains(index) { status = .lowConfidenceDigit }
            else { status = cell.value == nil ? .confirmedBlank : .highConfidenceDigit }
            return SudokuCellRecognition(row: index / 9, column: index % 9, digit: cell.value,
                                         ocrConfidence: cell.value == nil ? nil : 0.96, alternatives: [],
                                         agreeingVariants: 1, attemptedVariants: 1, foregroundConfidence: 0.90,
                                         evidenceStatus: status)
        }
        return SudokuRecognitionResult(cells: cells, initialRequests: board.filledCount, retryRequests: 0, revision: 3)
    }
}
#endif
