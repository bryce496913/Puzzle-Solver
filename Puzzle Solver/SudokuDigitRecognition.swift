#if DEBUG
import CoreGraphics
import CoreImage
import Foundation
@preconcurrency import Vision

enum SudokuRecognitionStatus: String, Encodable {
    case confirmedBlank, highConfidenceDigit, lowConfidenceDigit, unrecognizedPrintedContent
    case conflictingDigit, manuallyCorrected, userConfirmedBlank, clearedNeedsConfirmation
}

struct SudokuOCRCandidate: Equatable, Encodable {
    let digit: Int
    let visionConfidence: Float
}

struct SudokuRankedDigit: Equatable, Encodable {
    let digit: Int
    let visionConfidence: Float
    let score: Float
    let agreeingVariants: Int
}

struct SudokuCellRecognition: Identifiable, Encodable {
    let row: Int
    let column: Int
    var id: Int { row * 9 + column }
    private(set) var digit: Int?
    let originalDigit: Int?
    let originalStatus: SudokuRecognitionStatus
    let ocrConfidence: Float?
    let alternatives: [SudokuRankedDigit]
    let agreeingVariants: Int
    let attemptedVariants: Int
    let foregroundConfidence: Float
    private(set) var evidenceStatus: SudokuRecognitionStatus
    fileprivate(set) var hasConflict = false

    init(row: Int, column: Int, digit: Int?, ocrConfidence: Float?, alternatives: [SudokuRankedDigit],
         agreeingVariants: Int, attemptedVariants: Int, foregroundConfidence: Float,
         evidenceStatus: SudokuRecognitionStatus) {
        self.row = row
        self.column = column
        self.digit = digit
        self.originalDigit = digit
        self.originalStatus = evidenceStatus
        self.ocrConfidence = ocrConfidence
        self.alternatives = alternatives
        self.agreeingVariants = agreeingVariants
        self.attemptedVariants = attemptedVariants
        self.foregroundConfidence = foregroundConfidence
        self.evidenceStatus = evidenceStatus
    }

    var status: SudokuRecognitionStatus { hasConflict ? .conflictingDigit : evidenceStatus }

    var requiresReview: Bool {
        hasConflict || evidenceStatus == .lowConfidenceDigit || evidenceStatus == .unrecognizedPrintedContent
            || evidenceStatus == .clearedNeedsConfirmation
    }

    mutating func confirm(_ value: Int?) {
        guard value.map(SudokuBoard.validDigits.contains) ?? true else { return }
        digit = value
        evidenceStatus = value == nil ? .userConfirmedBlank : .manuallyCorrected
    }

    fileprivate mutating func clear() {
        guard digit != nil else { return }
        digit = nil
        evidenceStatus = .clearedNeedsConfirmation
    }
}

struct SudokuRecognitionResult {
    private(set) var cells: [SudokuCellRecognition]
    let initialRequests: Int
    let retryRequests: Int
    let revision: Int

    init(cells: [SudokuCellRecognition], initialRequests: Int, retryRequests: Int, revision: Int) {
        self.cells = cells
        self.initialRequests = initialRequests
        self.retryRequests = retryRequests
        self.revision = revision
        refreshConflicts()
    }

    mutating func confirm(_ digit: Int?, at index: Int) {
        guard cells.indices.contains(index) else { return }
        cells[index].confirm(digit)
        refreshConflicts()
    }

    mutating func clear(at index: Int) {
        guard cells.indices.contains(index) else { return }
        cells[index].clear()
        refreshConflicts()
    }

    mutating func restore(_ cell: SudokuCellRecognition) {
        guard cells.indices.contains(cell.id) else { return }
        cells[cell.id] = cell
        refreshConflicts()
    }

    private var hasCompleteLayout: Bool {
        cells.count == 81 && cells.enumerated().allSatisfy { index, cell in
            cell.row == index / 9 && cell.column == index % 9
        }
    }

    var confirmedClueCount: Int {
        cells.filter { $0.digit != nil && !$0.requiresReview }.count
    }

    var importExplanation: String? {
        switch validateImport() {
        case .success: return nil
        case let .failure(blocker): return blocker.message
        }
    }

    func reviewedBoard() -> SudokuBoard? {
        try? validateImport().get()
    }

    private func validateImport() -> Result<SudokuBoard, SudokuImportBlocker> {
        // Check coordinates before constructing SudokuBoard, whose regular
        // initializer pads missing rows or cells for manual entry.
        guard hasCompleteLayout else { return .failure(.invalidValues) }
        let board = makeBoard()
        let validation = SudokuValidator.validate(board)
        if validation.issues.contains(where: { $0.scope == .cell }) { return .failure(.invalidValues) }
        if !validation.isValid { return .failure(.duplicates) }
        if cells.contains(where: { $0.status == .unrecognizedPrintedContent || $0.status == .clearedNeedsConfirmation }) {
            return .failure(.unresolved)
        }
        if cells.contains(where: \.requiresReview) { return .failure(.lowConfidence) }
        return .success(board)
    }

    private enum SudokuImportBlocker: Error {
        case invalidValues, duplicates, unresolved, lowConfidence

        var message: String {
            switch self {
            case .invalidValues: return "Import requires 81 cells with valid digits or blanks."
            case .duplicates: return "Resolve duplicate digits before importing."
            case .unresolved: return "Enter a digit or confirm blank for unresolved cells before importing."
            case .lowConfidence: return "Confirm or correct each low-confidence digit before importing."
            }
        }
    }

    func nextIssue(after index: Int) -> Int? {
        for priority in [[SudokuRecognitionStatus.conflictingDigit],
                         [.unrecognizedPrintedContent, .clearedNeedsConfirmation],
                         [.lowConfidenceDigit]] {
            let issues = cells.filter { priority.contains($0.status) }
            let next = issues.first { $0.id > index } ?? issues.first
            if let next { return next.id }
        }
        return nil
    }

    private func makeBoard() -> SudokuBoard {
        let values: [[Int?]] = (0..<9).map { row in
            cells[(row * 9)..<(row * 9 + 9)].map(\.digit)
        }
        return SudokuBoard(values: values)
    }

    private mutating func refreshConflicts() {
        guard hasCompleteLayout else { return }
        let conflicts = SudokuValidator.conflictingCoordinates(in: makeBoard())
        for index in cells.indices {
            let coordinate = LogicGridCoordinate(row: cells[index].row, column: cells[index].column)
            cells[index].hasConflict = conflicts.contains(coordinate)
        }
    }
}

struct SudokuImportedDraft: Identifiable {
    let id = UUID()
    let reviewedBoard: SudokuBoard
    var board: SudokuBoard

    init(reviewedBoard: SudokuBoard) {
        self.reviewedBoard = reviewedBoard
        board = reviewedBoard
    }

    mutating func accept(_ reviewed: SudokuBoard) {
        guard reviewed != reviewedBoard else { return }
        self = Self(reviewedBoard: reviewed)
    }

    static func clueAdvisory(for count: Int) -> String? {
        guard count < 17 else { return nil }
        return "\(count) clues. A standard Sudoku needs at least 17 clues to have a unique solution. Add missing digits or choose another image."
    }
}

struct SudokuRecognitionProgress: Sendable {
    enum Phase: String, Sendable {
        case initial = "Reading digits"
        case retry = "Checking uncertain digits"
        case assembly = "Checking for duplicate digits"
    }

    let phase: Phase
    let completed: Int
    let total: Int
}

final class SudokuDigitRecognition {
    enum Policy: String, Encodable {
        case grayscaleOnly, selectiveRetries
    }

    enum Variant: Equatable {
        case grayscale, contrast, tighterPadding
    }

    enum Failure: LocalizedError {
        case invalidCells, variantUnavailable

        var errorDescription: String? {
            switch self {
            case .invalidCells: return "Extract all 81 cells in order before reading the digits."
            case .variantUnavailable: return "An alternate cell image couldn’t be prepared."
            }
        }
    }

    typealias Reader = (CGImage, Int) throws -> [SudokuOCRCandidate]
    private let read: Reader
    private static let context = CIContext(options: [.cacheIntermediates: false])

    init() { read = Self.readWithVision }
    init(read: @escaping Reader) { self.read = read }

    func recognize(
        _ segmentation: SudokuCellSegmentationResult,
        policy: Policy = .selectiveRetries,
        progress: @escaping (SudokuRecognitionProgress) async -> Void = { _ in }
    ) async throws -> SudokuRecognitionResult {
        let worker = Task.detached(priority: .userInitiated) {
            try await self.recognizeCells(segmentation.cells, policy: policy, progress: progress)
        }
        return try await withTaskCancellationHandler {
            let result = try await worker.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            worker.cancel()
        }
    }

    private func recognizeCells(
        _ source: [SudokuSegmentedCellRecord],
        policy: Policy,
        progress: (SudokuRecognitionProgress) async -> Void
    ) async throws -> SudokuRecognitionResult {
        try Task.checkCancellation()
        guard source.count == 81, source.enumerated().allSatisfy({ index, cell in
            cell.row == index / 9 && cell.column == index % 9
        }) else { throw Failure.invalidCells }
        let revision = Self.visionRevision
        var observations = [[[SudokuOCRCandidate]]](repeating: [], count: source.count)
        var results: [SudokuCellRecognition] = []
        var initial = 0
        var retries = 0

        // Vision requests are serial. Only crops with foreground evidence are submitted.
        await progress(.init(phase: .initial, completed: 0, total: source.count))
        for (index, cell) in source.enumerated() {
            try Task.checkCancellation()
            if cell.content != .likelyBlank && !Self.isResidualEdgeLine(cell) {
                observations[index].append(try request(cell, variant: .grayscale, revision: revision))
                initial += 1
            }
            results.append(try Self.score(cell, observations: observations[index]))
            await progress(.init(phase: .initial, completed: index + 1, total: source.count))
        }

        if policy == .selectiveRetries {
            let unresolved = results.indices.filter {
                !observations[$0].isEmpty && results[$0].evidenceStatus != .highConfidenceDigit
            }
            if !unresolved.isEmpty {
                await progress(.init(phase: .retry, completed: 0, total: unresolved.count))
            }
            for (number, index) in unresolved.enumerated() {
                try Task.checkCancellation()
                observations[index].append(try request(source[index], variant: .contrast, revision: revision))
                retries += 1
                results[index] = try Self.score(source[index], observations: observations[index])
                await progress(.init(phase: .retry, completed: number + 1, total: unresolved.count))
            }

            try Task.checkCancellation()
            let crossCheck = SudokuRecognitionResult(
                cells: results, initialRequests: initial, retryRequests: retries, revision: revision
            )
            let conflicting = crossCheck.cells.filter {
                $0.hasConflict && $0.evidenceStatus == .lowConfidenceDigit
            }.map(\.id)
            if !conflicting.isEmpty {
                await progress(.init(phase: .retry, completed: 0, total: conflicting.count))
            }
            for (number, index) in conflicting.enumerated() {
                try Task.checkCancellation()
                observations[index].append(try request(source[index], variant: .tighterPadding, revision: revision))
                retries += 1
                results[index] = try Self.score(source[index], observations: observations[index])
                await progress(.init(phase: .retry, completed: number + 1, total: conflicting.count))
            }
        }

        await progress(.init(phase: .assembly, completed: 0, total: 1))
        try Task.checkCancellation()
        let board = SudokuRecognitionResult(cells: results, initialRequests: initial, retryRequests: retries,
                                            revision: revision)
        try Task.checkCancellation()
        await progress(.init(phase: .assembly, completed: 1, total: 1))
        return board
    }

    private func request(_ cell: SudokuSegmentedCellRecord, variant: Variant, revision: Int) throws -> [SudokuOCRCandidate] {
        try Task.checkCancellation()
        let input = try Self.image(cell.processedImage, variant: variant)
        let candidates = try read(input, revision)
        try Task.checkCancellation()
        return candidates.filter {
            (1...9).contains($0.digit) && $0.visionConfidence.isFinite && (0...1).contains($0.visionConfidence)
        }
    }

    private static var visionRevision: Int {
        let supported = VNRecognizeTextRequest.supportedRevisions
        return supported.contains(VNRecognizeTextRequestRevision3)
            ? VNRecognizeTextRequestRevision3 : VNRecognizeTextRequest.defaultRevision
    }

    static func printedDigit(_ text: String) -> Int? {
        let bytes = text.trimmingCharacters(in: .whitespacesAndNewlines).utf8
        guard bytes.count == 1, let byte = bytes.first, (49...57).contains(byte) else { return nil }
        return Int(byte) - 48
    }

    private static func readWithVision(_ image: CGImage, revision: Int) throws -> [SudokuOCRCandidate] {
        let request = VNRecognizeTextRequest()
        request.revision = revision
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        request.minimumTextHeight = 0.15
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        // A cell should contain one printed glyph. Multiple observations or a
        // non-digit top result are ambiguous, even if a lower candidate is a digit.
        guard let observations = request.results, observations.count == 1,
              let observation = observations.first else { return [] }
        let candidates = observation.topCandidates(4)
        guard let first = candidates.first, printedDigit(first.string) != nil else { return [] }
        return candidates.compactMap { candidate in
            guard let digit = printedDigit(candidate.string) else { return nil }
            return SudokuOCRCandidate(digit: digit, visionConfidence: candidate.confidence)
        }
    }

    private static func image(_ image: CGImage, variant: Variant) throws -> CGImage {
        guard variant != .grayscale else { return image }
        let source = CIImage(cgImage: image)
        let input: CIImage
        if variant == .contrast {
            input = source.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: 2, kCIInputIntensityKey: 0.42
            ]).applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.22])
                .cropped(to: source.extent)
        } else {
            input = source.cropped(to: source.extent.insetBy(dx: 5, dy: 5))
        }
        let size: CGFloat = 96
        let extent = input.extent
        let zero = input.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let scaled = zero.applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: size / extent.width
        ])
        let bounds = CGRect(x: 0, y: 0, width: size, height: size)
        guard let output = context.createCGImage(scaled, from: bounds) else { throw Failure.variantUnavailable }
        return output
    }

    private static func isResidualEdgeLine(_ cell: SudokuSegmentedCellRecord) -> Bool {
        let evidence = cell.measurements
        return evidence.retainedComponents == 1 && (evidence.distanceFromCellBoundary ?? 99) <= 3
            && (evidence.foregroundAspectRatio ?? 1) < 0.055 && evidence.foregroundHeightRatio > 0.77
    }

    static func score(
        _ cell: SudokuSegmentedCellRecord, observations: [[SudokuOCRCandidate]]
    ) throws -> SudokuCellRecognition {
        try Task.checkCancellation()
        let ink = cell.measurements
        let foreground: Float
        switch cell.content {
        case .likelyBlank: foreground = 0
        case .uncertain: foreground = min(0.50, Float(ink.largestComponentPixels) / 100)
        case .likelyDigit: foreground = min(1, 0.55 + Float(ink.largestComponentPixels) / 450)
        }

        var ranked: [SudokuRankedDigit] = []
        for digit in 1...9 {
            try Task.checkCancellation()
            let confidences = observations.compactMap { candidates in
                candidates.filter { $0.digit == digit }.map(\.visionConfidence).max()
            }
            guard let maximum = confidences.max() else { continue }
            let agreement = observations.filter { $0.first?.digit == digit }.count
            guard agreement > 0 else {
                ranked.append(SudokuRankedDigit(digit: digit, visionConfidence: maximum,
                                               score: 0.73 * maximum, agreeingVariants: 0))
                continue
            }
            let consensus = agreement > 1 ? min(0.12, Float(agreement - 1) * 0.09) : 0
            let mean = confidences.reduce(0, +) / Float(confidences.count)
            let score = 0.73 * maximum + 0.08 * mean + 0.07 * foreground + consensus
            ranked.append(SudokuRankedDigit(digit: digit, visionConfidence: maximum,
                                           score: min(1, score), agreeingVariants: agreement))
        }
        ranked.sort { $0.score == $1.score ? $0.digit < $1.digit : $0.score > $1.score }
        let winner = ranked.first { $0.agreeingVariants > 0 }
        let alternative = ranked.first { $0.digit != winner?.digit }
        let digit: Int?
        let status: SudokuRecognitionStatus
        if cell.content == .likelyBlank {
            digit = nil
            status = .confirmedBlank
        } else if let winner, winner.visionConfidence >= 0.28 && winner.score >= 0.27 {
            digit = winner.digit
            let margin = winner.score - (alternative?.score ?? 0)
            let topVotes = observations.compactMap { $0.first?.digit }
            let noDisagreement = topVotes.allSatisfy { $0 == winner.digit }
            let decisive = noDisagreement && cell.content == .likelyDigit && foreground >= 0.65 && margin >= 0.12
            let strongVision = winner.visionConfidence >= 0.88 && winner.score >= 0.77
            let supported = winner.agreeingVariants >= 2 && winner.visionConfidence >= 0.74
            status = decisive && (strongVision || supported) ? .highConfidenceDigit : .lowConfidenceDigit
        } else {
            digit = nil
            status = .unrecognizedPrintedContent
        }
        return SudokuCellRecognition(
            row: cell.row, column: cell.column, digit: digit, ocrConfidence: winner?.visionConfidence,
            alternatives: ranked.filter { $0.digit != digit }, agreeingVariants: winner?.agreeingVariants ?? 0,
            attemptedVariants: observations.count, foregroundConfidence: foreground, evidenceStatus: status
        )
    }
}
#endif
