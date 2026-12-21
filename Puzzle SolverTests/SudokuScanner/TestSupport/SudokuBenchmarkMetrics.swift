import Foundation

struct SudokuBenchmarkMetrics: Encodable {
    var imageCount = 0
    var detectedGrids = 0
    var failedGridDetections = 0
    var imagesNotReachingDetection = 0
    var detectionExpectationMismatches = 0
    var returnedBoards = 0
    var expectedPrintedDigits = 0
    var correctlyRecognizedDigits = 0
    var incorrectlyRecognizedDigits = 0
    var missedPrintedDigits = 0
    var blankCellsRecognizedAsDigits = 0
    var correctlyRecognizedBlankCells = 0
    var unevaluatedBlankCells = 0
    var reviewRequiredCells = 0
    var exactFullBoardMatches = 0
    var correctDigitsInReturnedBoards = 0
    var processingSeconds: Double = 0

    var digitAccuracy: Double? { accuracy(correctlyRecognizedDigits) }
    var endToEndDigitAccuracy: Double? { accuracy(correctDigitsInReturnedBoards) }

    private func accuracy(_ numerator: Int) -> Double? {
        guard expectedPrintedDigits > 0 else { return nil }
        return Double(numerator) / Double(expectedPrintedDigits)
    }

    mutating func record(
        expected: [Int],
        detected: Bool?,
        expectedDetection: Bool,
        predictions: [Int?],
        reviewCount: Int,
        returned: Bool,
        seconds: Double
    ) {
        precondition(expected.count == 81 && predictions.count == 81)
        imageCount += 1
        processingSeconds += seconds
        switch detected {
        case true?: detectedGrids += 1
        case false?: failedGridDetections += 1
        case nil: imagesNotReachingDetection += 1
        }
        if let detected, detected != expectedDetection { detectionExpectationMismatches += 1 }
        if returned { returnedBoards += 1 }
        reviewRequiredCells += reviewCount
        var exact = returned
        for (truth, prediction) in zip(expected, predictions) {
            if prediction != Optional(truth) { exact = false }
            if truth == 0 {
                switch prediction {
                case 0?: correctlyRecognizedBlankCells += 1
                case nil: unevaluatedBlankCells += 1
                default: blankCellsRecognizedAsDigits += 1
                }
            } else {
                expectedPrintedDigits += 1
                switch prediction {
                case let value? where value == truth:
                    correctlyRecognizedDigits += 1
                    if returned { correctDigitsInReturnedBoards += 1 }
                case 0?, nil: missedPrintedDigits += 1
                default: incorrectlyRecognizedDigits += 1
                }
            }
        }
        if exact { exactFullBoardMatches += 1 }
    }
}
