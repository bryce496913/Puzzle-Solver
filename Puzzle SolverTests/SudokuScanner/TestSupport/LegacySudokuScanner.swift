// Recognition baseline recovered from Puzzle Solver/SudokuImageImport.swift
// at 348bca125581c0178ce603aab409fabb1bbf5948. XCTest target only.
import UIKit
@preconcurrency import Vision
import CoreImage
import CoreGraphics
@testable import Puzzle_Solver

struct SudokuScanConfiguration {
    static let highConfidence: Float = 0.82
    static let mediumConfidence: Float = 0.58
    /// An OCR quality guard, not a uniqueness test. The solver remains authoritative.
    static let minimumCluesForReview = 17
    static let processingBoardSize: CGFloat = 900
    static let innerCellPaddingRatio: CGFloat = 0.16
    static let minimumInkDensity: CGFloat = 0.010
    static let maximumBlankInkDensity: CGFloat = 0.006
}

struct SudokuDetectedCell: Identifiable, Equatable, Hashable {
    enum SourceType: String { case imported, detected, manual }
    enum ReviewState: String { case blank, highConfidence, needsReview, lowConfidence, conflict }
    var id: String { "\(row)-\(column)" }
    let row: Int
    let column: Int
    var recognizedValue: Int?
    var confidence: Float?
    var sourceType: SourceType = .imported
    var reviewState: ReviewState = .blank
    var needsReview: Bool { reviewState == .needsReview || reviewState == .lowConfidence || reviewState == .conflict }
}

struct SudokuScanResult: Equatable, Identifiable {
    let id = UUID()
    var cells: [SudokuDetectedCell]
    var message: String? = nil
    var diagnostics: [String] = []
    var detectedCount: Int { cells.filter { $0.recognizedValue != nil }.count }
    var reviewCount: Int { cells.filter(\.needsReview).count }
    var conflictCount: Int { SudokuValidator.conflictingCoordinates(in: board).count }
    var board: SudokuBoard {
        var values = Array(repeating: Array<Int?>(repeating: nil, count: SudokuBoard.dimension), count: SudokuBoard.dimension)
        var givens = Set<LogicGridCoordinate>()
        for cell in cells where (0..<SudokuBoard.dimension).contains(cell.row) && (0..<SudokuBoard.dimension).contains(cell.column) && SudokuBoard.validDigits.contains(cell.recognizedValue ?? 0) {
            values[cell.row][cell.column] = cell.recognizedValue
            givens.insert(LogicGridCoordinate(row: cell.row, column: cell.column))
        }
        return SudokuBoard(values: values, givens: givens)
    }
}

enum SudokuScanState: Equatable {
    case idle, loadingImage, detectingBoard, correctingPerspective, readingCells, validating, readyForReview, failed, cancelled
    var progressText: String {
        switch self {
        case .idle: return "Ready to scan."
        case .loadingImage: return "Loading image…"
        case .detectingBoard: return "Finding Sudoku board…"
        case .correctingPerspective: return "Straightening board…"
        case .readingCells: return "Reading cells…"
        case .validating: return "Checking detected numbers…"
        case .readyForReview: return "Preparing review…"
        case .failed: return "Scanning stopped."
        case .cancelled: return "Scan cancelled."
        }
    }
}

enum SudokuImageImportError: LocalizedError, Equatable {
    case cameraPermissionDenied, photoLibraryPermissionDenied, imageCouldNotBeLoaded, boardCouldNotBeDetected, incorrectCrop, boardTooBlurry, ocrCouldNotReadEnoughNumbers, detectedPuzzleHasConflicts(String), importCancelled, processingFailure(String)
    var errorDescription: String? {
        switch self {
        case .cameraPermissionDenied: return "Camera permission denied. You can choose a photo or enter the Sudoku manually."
        case .photoLibraryPermissionDenied: return "Photo library permission denied. You can enter the Sudoku manually."
        case .imageCouldNotBeLoaded: return "Image could not be loaded. Try another image or enter it manually."
        case .boardCouldNotBeDetected: return "We could not clearly detect the Sudoku board. Try taking the photo straight above the puzzle."
        case .incorrectCrop: return "We could not find the full Sudoku board. Make sure all four corners are visible."
        case .boardTooBlurry: return "The image is too blurry. Try taking another photo in brighter light."
        case .ocrCouldNotReadEnoughNumbers: return "Not enough clues were recognized. Review the image or enter missing digits manually."
        case .detectedPuzzleHasConflicts(let detail): return "Detected puzzle contains conflicts. \(detail) Review highlighted cells or enter them manually."
        case .importCancelled: return "Import cancelled. Manual entry is still available."
        case .processingFailure(let detail): return "Processing failed. \(detail) Try another photo or enter the puzzle manually."
        }
    }
}

protocol SudokuCellRecognizing {
    func recognize(cells: [SudokuSegmentedCell]) async throws -> [SudokuDetectedCell]
}

enum SudokuScanObservation {
    #if DEBUG
    case quality(SudokuImageQuality)
    #endif
    case detection(normalizedImage: UIImage, corners: [CGPoint], confidence: Float)
    case correctedBoard(UIImage)
    case segmentedCells([SudokuSegmentedCell])
    case reviewedCells([SudokuDetectedCell])
}

final class SudokuScanCoordinator {
    enum Preprocessing: String {
        case legacy
        #if DEBUG
        case normalized
        #endif
    }

    typealias OCR = ([SudokuSegmentedCell]) async throws -> [SudokuDetectedCell]
    private let preprocessor: SudokuImagePreprocessor
    private let detector: SudokuBoardDetector
    private let corrector: SudokuPerspectiveCorrector
    private let segmenter: SudokuGridSegmenter
    private let recognize: OCR

    init(
        preprocessor: SudokuImagePreprocessor = SudokuImagePreprocessor(),
        detector: SudokuBoardDetector = SudokuBoardDetector(),
        corrector: SudokuPerspectiveCorrector = SudokuPerspectiveCorrector(),
        segmenter: SudokuGridSegmenter = SudokuGridSegmenter(),
        ocr: any SudokuCellRecognizing = SudokuCellOCRService()
    ) {
        self.preprocessor = preprocessor
        self.detector = detector
        self.corrector = corrector
        self.segmenter = segmenter
        recognize = ocr.recognize
    }

    /// Test seam for deterministic transport/error tests. End-to-end fixture tests
    /// use the default initializer and therefore execute Vision OCR.
    init(ocr: @escaping OCR) {
        preprocessor = SudokuImagePreprocessor()
        detector = SudokuBoardDetector()
        corrector = SudokuPerspectiveCorrector()
        segmenter = SudokuGridSegmenter()
        recognize = ocr
    }
    func process(
        image: UIImage,
        preprocessing: Preprocessing = .legacy,
        observe: @escaping (SudokuScanObservation) -> Void = { _ in }
    ) async throws -> SudokuScanResult {
        let worker = Task.detached(priority: .userInitiated) { [preprocessor, detector, corrector, segmenter, recognize] in
            try Task.checkCancellation()
            let board: UIImage
            switch preprocessing {
            case .legacy:
                let prepared = try preprocessor.prepare(image)
                try Task.checkCancellation()
                let detection = try detector.detectBoard(in: prepared.normalized)
                observe(.detection(normalizedImage: prepared.normalized, corners: detection.corners, confidence: detection.confidence))
                try Task.checkCancellation()
                board = try corrector.correct(image: prepared.contrast, detection: detection)
            #if DEBUG
            case .normalized:
                let prepared = try await SudokuImagePreprocessing().prepare(image)
                observe(.quality(prepared.quality))
                let grid = UIImage(cgImage: prepared.detection, scale: 1, orientation: .up)
                let detection = try detector.detectBoard(in: grid)
                observe(.detection(normalizedImage: grid, corners: detection.corners, confidence: detection.confidence))
                try Task.checkCancellation()
                let originalCorners = detection.corners.map(prepared.geometry.originalPoint(fromDetection:))
                board = try corrector.correct(
                    raster: prepared.digits,
                    detection: SudokuBoardDetection(corners: originalCorners, confidence: detection.confidence)
                )
            #endif
            }
            observe(.correctedBoard(board))
            try Task.checkCancellation()
            let segments = try segmenter.segment(board)
            observe(.segmentedCells(segments))
            var cells = try await recognize(segments)
            try Task.checkCancellation()
            cells = SudokuScanValidator.markReviewStates(cells)
            observe(.reviewedCells(cells))
            guard cells.filter({ $0.recognizedValue != nil }).count >= SudokuScanConfiguration.minimumCluesForReview else {
                throw SudokuImageImportError.ocrCouldNotReadEnoughNumbers
            }
            return SudokuScanResult(cells: cells, message: SudokuScanValidator.summary(for: cells), diagnostics: SudokuDiagnostics.messages(for: cells))
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}

struct SudokuPreparedImage { let normalized: UIImage; let grayscale: UIImage; let contrast: UIImage; let threshold: UIImage }

enum SudokuImageGeometry {
    /// Vision observations use a lower-left, normalized coordinate space. The scan
    /// pipeline converts them here into upper-left image *pixels*, never UIImage points.
    static func pixelPoint(fromVision point: CGPoint, pixelWidth: Int, pixelHeight: Int) -> CGPoint {
        CGPoint(x: point.x * CGFloat(pixelWidth), y: (1 - point.y) * CGFloat(pixelHeight))
    }

    static func pixelRect(fromVision rect: CGRect, pixelWidth: Int, pixelHeight: Int) -> CGRect {
        CGRect(x: rect.minX * CGFloat(pixelWidth),
               y: (1 - rect.maxY) * CGFloat(pixelHeight),
               width: rect.width * CGFloat(pixelWidth),
               height: rect.height * CGFloat(pixelHeight))
    }

    static func zeroOrigin(_ image: CIImage) -> CIImage {
        image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    static func cellRects(pixelWidth: Int, pixelHeight: Int, paddingRatio: CGFloat = SudokuScanConfiguration.innerCellPaddingRatio) -> [CGRect] {
        let cellWidth = CGFloat(pixelWidth) / 9
        let cellHeight = CGFloat(pixelHeight) / 9
        let insetX = cellWidth * paddingRatio
        let insetY = cellHeight * paddingRatio
        return (0..<9).flatMap { row in (0..<9).map { column in
            CGRect(x: CGFloat(column) * cellWidth + insetX,
                   y: CGFloat(row) * cellHeight + insetY,
                   width: cellWidth - insetX * 2,
                   height: cellHeight - insetY * 2).integral
        } }
    }
}

final class SudokuImagePreprocessor {
    private let context = CIContext()
    func prepare(_ image: UIImage) throws -> SudokuPreparedImage {
        guard let normalized = image.normalizedForSudokuImport(), let cg = normalized.cgImage else { throw SudokuImageImportError.imageCouldNotBeLoaded }
        let base = SudokuImageGeometry.zeroOrigin(CIImage(cgImage: cg))
        let scaled = base.transformed(by: CGAffineTransform(scaleX: min(1, SudokuScanConfiguration.processingBoardSize / max(base.extent.width, base.extent.height)), y: min(1, SudokuScanConfiguration.processingBoardSize / max(base.extent.width, base.extent.height))))
        let gray = scaled.applyingFilter("CIPhotoEffectMono")
        let contrast = gray.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.35, kCIInputBrightnessKey: 0.02])
        let threshold = contrast.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.85]).applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: 0.45])
        return try SudokuPreparedImage(normalized: render(scaled), grayscale: render(gray), contrast: render(contrast), threshold: render(threshold))
    }
    private func render(_ image: CIImage) throws -> UIImage { let canonical = SudokuImageGeometry.zeroOrigin(image); guard let cg = context.createCGImage(canonical, from: canonical.extent) else { throw SudokuImageImportError.processingFailure("Could not render preprocessed image.") }; return UIImage(cgImage: cg, scale: 1, orientation: .up) }
}

struct SudokuBoardDetection { let corners: [CGPoint]; let confidence: Float }

final class SudokuBoardDetector {
    func detectBoard(in image: UIImage) throws -> SudokuBoardDetection {
        guard let cgImage = image.cgImage else { throw SudokuImageImportError.imageCouldNotBeLoaded }
        let request = VNDetectRectanglesRequest(); request.minimumAspectRatio = 0.78; request.maximumAspectRatio = 1.22; request.minimumSize = 0.30; request.quadratureTolerance = 18; request.maximumObservations = 8
        try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
        let pixelWidth = cgImage.width, pixelHeight = cgImage.height
        let imageArea = CGFloat(pixelWidth * pixelHeight)
        let candidates = (request.results ?? []).map { observation -> SudokuBoardDetection in
            let corners = [observation.topLeft, observation.topRight, observation.bottomRight, observation.bottomLeft].map { SudokuImageGeometry.pixelPoint(fromVision: $0, pixelWidth: pixelWidth, pixelHeight: pixelHeight) }
            let minimumX: CGFloat = corners.map(\.x).min() ?? 0
            let maximumX: CGFloat = corners.map(\.x).max() ?? 0
            let minimumY: CGFloat = corners.map(\.y).min() ?? 0
            let maximumY: CGFloat = corners.map(\.y).max() ?? 0
            let boundingWidth: CGFloat = maximumX - minimumX
            let boundingHeight: CGFloat = maximumY - minimumY
            let boundingRect: CGRect = CGRect(x: minimumX, y: minimumY, width: boundingWidth, height: boundingHeight)

            let normalizedAspectDifference: CGFloat = min(abs(boundingRect.width / max(boundingRect.height, 1) - 1), 1)
            let aspectScore = Float(1 - normalizedAspectDifference)
            let normalizedArea: CGFloat = min((boundingRect.width * boundingRect.height) / max(imageArea, 1), 1)
            let areaScore = Float(normalizedArea)
            let confidence: Float = observation.confidence * 0.55 + aspectScore * 0.25 + areaScore * 0.20
            return SudokuBoardDetection(corners: corners, confidence: confidence)
        }.sorted { $0.confidence > $1.confidence }
        if let best = candidates.first, best.confidence >= 0.35 { return best }
        throw SudokuImageImportError.boardCouldNotBeDetected
    }
}

final class SudokuPerspectiveCorrector {
    private let context = CIContext()
    func correct(image: UIImage, detection: SudokuBoardDetection) throws -> UIImage {
        guard let cg = image.cgImage else { throw SudokuImageImportError.imageCouldNotBeLoaded }
        return try correct(raster: CIImage(cgImage: cg), detection: detection)
    }

    func correct(raster ci: CIImage, detection: SudokuBoardDetection) throws -> UIImage {
        guard detection.corners.count == 4 else { throw SudokuImageImportError.incorrectCrop }
        func vector(_ point: CGPoint) -> CIVector {
            #if DEBUG
            let projected = SudokuPixelGeometry.coreImagePoint(fromUpright: point, extent: ci.extent)
            return CIVector(x: projected.x, y: projected.y)
            #else
            return CIVector(x: point.x + ci.extent.minX, y: ci.extent.maxY - point.y)
            #endif
        }
        let corrected = ci.applyingFilter("CIPerspectiveCorrection", parameters: ["inputTopLeft": vector(detection.corners[0]), "inputTopRight": vector(detection.corners[1]), "inputBottomRight": vector(detection.corners[2]), "inputBottomLeft": vector(detection.corners[3])])
        let canonical = SudokuImageGeometry.zeroOrigin(corrected)
        let square = canonical.transformed(by: CGAffineTransform(scaleX: SudokuScanConfiguration.processingBoardSize / max(canonical.extent.width, 1), y: SudokuScanConfiguration.processingBoardSize / max(canonical.extent.height, 1)))
        guard let output = context.createCGImage(square, from: CGRect(x: 0, y: 0, width: SudokuScanConfiguration.processingBoardSize, height: SudokuScanConfiguration.processingBoardSize)) else { throw SudokuImageImportError.incorrectCrop }
        return UIImage(cgImage: output, scale: 1, orientation: .up)
    }
}

struct SudokuSegmentedCell { let row: Int; let column: Int; let original: UIImage; let enhanced: UIImage; let inkDensity: CGFloat }

final class SudokuGridSegmenter {
    private let preprocessor = SudokuImagePreprocessor()
    func segment(_ board: UIImage) throws -> [SudokuSegmentedCell] {
        guard let cg = board.cgImage else { throw SudokuImageImportError.imageCouldNotBeLoaded }
        let rects = SudokuImageGeometry.cellRects(pixelWidth: cg.width, pixelHeight: cg.height)
        return try (0..<9).flatMap { row in try (0..<9).map { column in
            let rect = rects[row * 9 + column]
            guard let crop = cg.cropping(to: rect) else { throw SudokuImageImportError.incorrectCrop }
            let original = UIImage(cgImage: crop, scale: 1, orientation: .up)
            let enhanced = try preprocessor.prepare(original).threshold
            return SudokuSegmentedCell(row: row, column: column, original: original, enhanced: enhanced, inkDensity: SudokuGridSegmenter.inkDensity(in: enhanced))
        } }
    }
    static func inkDensity(in image: UIImage) -> CGFloat {
        guard let cg = image.cgImage, let data = cg.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return 0 }
        let count = CFDataGetLength(data); guard count > 0 else { return 0 }
        var dark = 0; stride(from: 0, to: count, by: max(cg.bitsPerPixel / 8, 1)).forEach { if bytes[$0] < 110 { dark += 1 } }
        return CGFloat(dark) / CGFloat(max(count / max(cg.bitsPerPixel / 8, 1), 1))
    }
}

final class SudokuCellOCRService: SudokuCellRecognizing {
    func recognize(cells: [SudokuSegmentedCell]) async throws -> [SudokuDetectedCell] {
        var output: [SudokuDetectedCell] = []
        output.reserveCapacity(cells.count)
        for cell in cells {
            try Task.checkCancellation()
            output.append(try await recognize(cell))
        }
        return output.sorted { $0.row == $1.row ? $0.column < $1.column : $0.row < $1.row }
    }
    private func recognize(_ cell: SudokuSegmentedCell) async throws -> SudokuDetectedCell {
        guard cell.inkDensity >= SudokuScanConfiguration.maximumBlankInkDensity else { return SudokuDetectedCell(row: cell.row, column: cell.column, recognizedValue: nil, confidence: nil, reviewState: .blank) }
        let variants = [cell.original, cell.enhanced, cell.enhanced.invertedForOCR()].compactMap { $0 }
        var best: (digit: Int, confidence: Float)?
        for variant in variants { if let candidate = try await recognizeDigit(in: variant), (best?.confidence ?? -1) < candidate.confidence { best = candidate } }
        guard let best, best.confidence >= SudokuScanConfiguration.mediumConfidence, cell.inkDensity >= SudokuScanConfiguration.minimumInkDensity else { return SudokuDetectedCell(row: cell.row, column: cell.column, recognizedValue: nil, confidence: best?.confidence, reviewState: .lowConfidence) }
        return SudokuDetectedCell(row: cell.row, column: cell.column, recognizedValue: best.digit, confidence: best.confidence, sourceType: .detected, reviewState: best.confidence >= SudokuScanConfiguration.highConfidence ? .highConfidence : .needsReview)
    }
    private func recognizeDigit(in image: UIImage) async throws -> (digit: Int, confidence: Float)? {
        guard let cgImage = image.cgImage else { throw SudokuImageImportError.imageCouldNotBeLoaded }
        return try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                if let error { continuation.resume(throwing: error); return }
                let candidates = ((request.results as? [VNRecognizedTextObservation]) ?? []).flatMap { $0.topCandidates(3) }.compactMap { candidate -> (Int, Float)? in guard let digit = SudokuCellOCRService.recognizedDigit(from: candidate.string) else { return nil }; return (digit, candidate.confidence) }
                continuation.resume(returning: candidates.max { $0.1 < $1.1 })
            }
            request.recognitionLevel = .accurate; request.usesLanguageCorrection = false; request.recognitionLanguages = ["en-US"]; request.customWords = (1...9).map(String.init); request.minimumTextHeight = 0.20
            do { try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request]) } catch { continuation.resume(throwing: error) }
        }
    }
    static func recognizedDigit(from text: String) -> Int? { let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines); guard trimmed.count == 1, let value = Int(trimmed), SudokuBoard.validDigits.contains(value) else { return nil }; return value }
}

enum SudokuScanValidator {
    static func markReviewStates(_ cells: [SudokuDetectedCell]) -> [SudokuDetectedCell] {
        let result = SudokuScanResult(cells: cells); let conflicts = SudokuValidator.conflictingCoordinates(in: result.board)
        return cells.map { cell in
            var copy = cell
            if conflicts.contains(LogicGridCoordinate(row: cell.row, column: cell.column)) {
                copy.reviewState = .conflict
            } else if copy.recognizedValue == nil {
                copy.reviewState = copy.confidence == nil ? .blank : .lowConfidence
            } else if (copy.confidence ?? 0) >= SudokuScanConfiguration.highConfidence {
                copy.reviewState = .highConfidence
            } else {
                copy.reviewState = .needsReview
            }
            return copy
        }
    }
    static func summary(for cells: [SudokuDetectedCell]) -> String { let result = SudokuScanResult(cells: cells); return "\(result.detectedCount) numbers detected • \(result.reviewCount) cells need review • \(result.conflictCount) conflicts found" }
}

enum SudokuDiagnostics {
    static func messages(for cells: [SudokuDetectedCell]) -> [String] {
        #if DEBUG
        return cells.map { "r\($0.row)c\($0.column): \($0.recognizedValue.map(String.init) ?? "blank") confidence=\($0.confidence ?? 0) state=\($0.reviewState.rawValue)" }
        #else
        return []
        #endif
    }
}

private extension UIImage {
    func normalizedForSudokuImport() -> UIImage? {
        guard let source = CIImage(image: self, options: [.applyOrientationProperty: true]) else { return nil }
        let canonical = SudokuImageGeometry.zeroOrigin(source)
        guard let output = CIContext().createCGImage(canonical, from: canonical.extent) else { return nil }
        return UIImage(cgImage: output, scale: 1, orientation: .up)
    }
    func invertedForOCR() -> UIImage? { guard let cg = cgImage else { return nil }; let ci = CIImage(cgImage: cg).applyingFilter("CIColorInvert"); guard let out = CIContext().createCGImage(ci, from: ci.extent) else { return nil }; return UIImage(cgImage: out, scale: scale, orientation: .up) }
}
