import CoreImage
import Foundation
import Vision

/// Points follow the perimeter clockwise in the upright, top-left pixel space.
struct SudokuGridCorners: Equatable, Sendable {
    let topLeft: CGPoint
    let topRight: CGPoint
    let bottomRight: CGPoint
    let bottomLeft: CGPoint

    var points: [CGPoint] { [topLeft, topRight, bottomRight, bottomLeft] }

    init(topLeft: CGPoint, topRight: CGPoint, bottomRight: CGPoint, bottomLeft: CGPoint) {
        self.topLeft = topLeft
        self.topRight = topRight
        self.bottomRight = bottomRight
        self.bottomLeft = bottomLeft
    }

    static func inset(in size: CGSize) -> Self {
        Self(topLeft: CGPoint(x: size.width * 0.08, y: size.height * 0.08),
             topRight: CGPoint(x: size.width * 0.92, y: size.height * 0.08),
             bottomRight: CGPoint(x: size.width * 0.92, y: size.height * 0.92),
             bottomLeft: CGPoint(x: size.width * 0.08, y: size.height * 0.92))
    }

    func map(_ transform: (CGPoint) -> CGPoint) -> Self {
        Self(topLeft: transform(topLeft), topRight: transform(topRight),
             bottomRight: transform(bottomRight), bottomLeft: transform(bottomLeft))
    }

    func moving(_ index: Int, to point: CGPoint, within size: CGSize) -> Self? {
        var updated = points
        guard updated.indices.contains(index) else { return nil }
        updated[index] = CGPoint(x: min(size.width, max(0, point.x)),
                                 y: min(size.height, max(0, point.y)))
        let candidate = Self(topLeft: updated[0], topRight: updated[1],
                             bottomRight: updated[2], bottomLeft: updated[3])
        return candidate.isValid(in: size) ? candidate : nil
    }

    var area: CGFloat {
        let vertices = points
        var sum: CGFloat = 0
        for index in vertices.indices {
            let a = vertices[index]
            let b = vertices[(index + 1) % 4]
            sum += a.x * b.y - a.y * b.x
        }
        return sum / 2
    }

    func isValid(in size: CGSize) -> Bool {
        let vertices = points
        let minimumEdge = max(3, min(size.width, size.height) * 0.015)
        guard vertices.allSatisfy({
            $0.x.isFinite && $0.y.isFinite && $0.x >= 0 && $0.y >= 0 &&
                $0.x <= size.width && $0.y <= size.height
        }), area >= max(16, size.width * size.height * 0.002) else { return false }
        for index in vertices.indices {
            let a = vertices[index]
            let b = vertices[(index + 1) % 4]
            let c = vertices[(index + 2) % 4]
            let ab = CGVector(dx: b.x - a.x, dy: b.y - a.y)
            let bc = CGVector(dx: c.x - b.x, dy: c.y - b.y)
            let cross = ab.dx * bc.dy - ab.dy * bc.dx
            let edge = hypot(ab.dx, ab.dy)
            guard edge >= minimumEdge, cross > minimumEdge * minimumEdge else { return false }
        }
        return true
    }

    func relativeDistance(to other: Self) -> CGFloat {
        let distances = zip(points, other.points).map { pair in
            hypot(pair.0.x - pair.1.x, pair.0.y - pair.1.y)
        }
        return (distances.max() ?? 0) / max(1, sqrt(min(area, other.area)))
    }
}

struct SudokuGridPreviewMapping {
    let pixels: CGSize
    let fitted: CGRect

    init(pixels: CGSize, viewport: CGSize) {
        self.pixels = pixels
        let scale = min(viewport.width / pixels.width, viewport.height / pixels.height)
        let size = CGSize(width: pixels.width * scale, height: pixels.height * scale)
        fitted = CGRect(x: (viewport.width - size.width) / 2, y: (viewport.height - size.height) / 2,
                        width: size.width, height: size.height)
    }

    func previewPoint(_ pixel: CGPoint) -> CGPoint {
        CGPoint(x: fitted.minX + pixel.x / pixels.width * fitted.width,
                y: fitted.minY + pixel.y / pixels.height * fitted.height)
    }

    func pixelPoint(_ point: CGPoint) -> CGPoint {
        guard fitted.width > 0, fitted.height > 0 else { return .zero }
        return CGPoint(x: (point.x - fitted.minX) / fitted.width * pixels.width,
                       y: (point.y - fitted.minY) / fitted.height * pixels.height)
    }
}

enum SudokuGridIssue: String, Error, LocalizedError, Sendable {
    case noGrid, incompleteGrid, ambiguous, lowConfidence, invalidCrop, correctionFailed, blurry

    var errorDescription: String? {
        switch self {
        case .noGrid: return "No Sudoku grid found. Move the corners to outline the grid or try another photo."
        case .incompleteGrid: return "A complete 9×9 grid couldn’t be verified. Include all four corners and all rows and columns."
        case .ambiguous: return "More than one Sudoku grid found. Choose the board you want."
        case .lowConfidence: return "Check the suggested crop and adjust the corners if needed."
        case .invalidCrop: return "Keep the four corners in order around the grid and leave enough space inside the crop."
        case .correctionFailed: return "The grid couldn’t be straightened. Adjust its corners or try another photo."
        case .blurry: return "The grid looks blurry. Hold the phone steady and tap the grid to focus."
        }
    }
}

struct SudokuGridCandidate: Sendable {
    let corners: SudokuGridCorners
    let score: Double
    let horizontalLines: Int
    let verticalLines: Int
}

struct SudokuGridSearch: Sendable {
    let candidates: [SudokuGridCandidate]
    let issue: SudokuGridIssue?

    var automatic: SudokuGridCandidate? { issue == nil ? candidates.first : nil }
}

final class SudokuGridDetection {
    static let boardSide = 900
    private static let probeSide = 270
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let rgb = CGColorSpaceCreateDeviceRGB()

    func search(_ prepared: SudokuImagePreprocessing.Output) async throws -> SudokuGridSearch {
        try await Self.run {
            try Self.find(prepared)
        }
    }

    func sourcePreview(_ prepared: SudokuImagePreprocessing.Output) async throws -> CGImage {
        try await Self.run {
            let target = prepared.geometry.detectionSize
            let source = prepared.geometry.originalSize
            let scaled = prepared.original.transformed(by: CGAffineTransform(
                scaleX: target.width / source.width, y: target.height / source.height
            ))
            let bounds = CGRect(origin: .zero, size: target)
            guard let image = Self.context.createCGImage(scaled, from: bounds) else {
                throw SudokuGridIssue.correctionFailed
            }
            return image
        }
    }

    func rectify(
        _ prepared: SudokuImagePreprocessing.Output,
        corners: SudokuGridCorners,
        clockwiseTurns: Int = 0
    ) async throws -> CGImage {
        try await Self.run {
            let detection = CIImage(cgImage: prepared.detection)
            let size = prepared.geometry.originalSize
            let reduced = prepared.geometry.detectionSize
            let probeCorners = corners.map { point in
                CGPoint(x: point.x * reduced.width / size.width, y: point.y * reduced.height / size.height)
            }
            guard corners.isValid(in: size) else { throw SudokuGridIssue.invalidCrop }
            let probe = try Self.warp(detection, corners: probeCorners, side: Self.probeSide)
            let evidence = try Self.inspect(probe, dark: prepared.quality.meanLuminance < 0.22)
            guard evidence.isPlausible else {
                throw prepared.quality.issues.contains(.blurry) ? SudokuGridIssue.blurry : .incompleteGrid
            }
            try Task.checkCancellation()
            let board = try Self.warp(prepared.digits, corners: corners, side: Self.boardSide)
            return try Self.renderBoard(board, clockwiseTurns: clockwiseTurns)
        }
    }

    func rotateRectifiedBoard(_ board: CGImage, clockwiseTurns: Int) async throws -> CGImage {
        guard board.width == Self.boardSide, board.height == Self.boardSide else {
            throw SudokuGridIssue.invalidCrop
        }
        if clockwiseTurns.isMultiple(of: 4) { return board }
        return try await Self.run {
            try Self.renderBoard(CIImage(cgImage: board), clockwiseTurns: clockwiseTurns)
        }
    }

    private static func renderBoard(_ board: CIImage, clockwiseTurns: Int) throws -> CGImage {
        let turns = ((clockwiseTurns % 4) + 4) % 4
        let orientations: [Int32] = [1, 6, 3, 8]
        let rotated = board.oriented(forExifOrientation: orientations[turns])
        let origin = rotated.extent.origin
        let upright = rotated.transformed(by: CGAffineTransform(translationX: -origin.x, y: -origin.y))
        let rect = CGRect(x: 0, y: 0, width: boardSide, height: boardSide)
        guard let output = context.createCGImage(upright, from: rect) else {
            throw SudokuGridIssue.correctionFailed
        }
        return output
    }

    private static func run<T: Sendable>(_ operation: @escaping () throws -> T) async throws -> T {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try operation()
        }
        return try await withTaskCancellationHandler {
            let result = try await worker.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            worker.cancel()
        }
    }

    private static func find(_ prepared: SudokuImagePreprocessing.Output) throws -> SudokuGridSearch {
        let request = VNDetectRectanglesRequest()
        request.minimumAspectRatio = 0.25
        request.maximumAspectRatio = 1
        request.minimumSize = 0.12
        request.minimumConfidence = 0.30
        request.quadratureTolerance = 45
        request.maximumObservations = 24
        try VNImageRequestHandler(cgImage: prepared.detection, options: [:]).perform([request])
        let raster = CIImage(cgImage: prepared.detection)
        let geometry = prepared.geometry
        var verified: [SudokuGridCandidate] = []
        var suggestion: SudokuGridCandidate?
        var warpFailed = false
        var plausibleGeometry = false
        for observation in request.results ?? [] {
            try Task.checkCancellation()
            let vision = SudokuGridCorners(topLeft: observation.topLeft, topRight: observation.topRight,
                                           bottomRight: observation.bottomRight, bottomLeft: observation.bottomLeft)
            let corners = vision.map(geometry.detectionPoint(fromVision:))
            guard corners.isValid(in: geometry.detectionSize) else { continue }
            plausibleGeometry = true
            let evidence: Evidence
            do {
                let probe = try warp(raster, corners: corners, side: probeSide)
                evidence = try inspect(probe, dark: prepared.quality.meanLuminance < 0.22)
            } catch let failure as SudokuGridIssue where failure == .correctionFailed {
                warpFailed = true
                continue
            }

            let totalArea = geometry.detectionSize.width * geometry.detectionSize.height
            let areaScore = min(1.0, Double(corners.area / totalArea) / 0.6)
            let confidence = Double(observation.confidence)
            let geometryScore = cornerGeometryScore(corners)
            let score = 0.80 * evidence.score + 0.08 * confidence + 0.07 * geometryScore + 0.05 * areaScore
            let candidate = SudokuGridCandidate(
                corners: corners.map(geometry.originalPoint(fromDetection:)), score: score,
                horizontalLines: evidence.rows.count, verticalLines: evidence.columns.count
            )
            if candidate.score > (suggestion?.score ?? 0) { suggestion = candidate }
            if evidence.isPlausible { verified.append(candidate) }
        }
        var distinct: [SudokuGridCandidate] = []
        for candidate in verified.sorted(by: { $0.score > $1.score }) {
            if distinct.allSatisfy({ $0.corners.relativeDistance(to: candidate.corners) > 0.065 }) {
                distinct.append(candidate)
            }
        }
        if let best = distinct.first {
            let equallyPlausible = distinct.filter { best.score - $0.score <= 0.13 }
            if equallyPlausible.count > 1 { return SudokuGridSearch(candidates: equallyPlausible, issue: .ambiguous) }
            let complete = best.horizontalLines >= 9 && best.verticalLines >= 9 && best.score >= 0.69
            let blurry = prepared.quality.issues.contains(.blurry)
            let issue: SudokuGridIssue? = blurry ? .blurry : (complete ? nil : .lowConfidence)
            return SudokuGridSearch(candidates: [best], issue: issue)
        }
        if prepared.quality.meanLuminance < 0.22,
           let corners = try alignedGrid(in: prepared.detection),
           corners.isValid(in: geometry.detectionSize) {
            let probe = try warp(raster, corners: corners, side: probeSide)
            let evidence = try inspect(probe, dark: prepared.quality.meanLuminance < 0.22)
            if evidence.isPlausible {
                let candidate = SudokuGridCandidate(
                    corners: corners.map(geometry.originalPoint(fromDetection:)), score: evidence.score,
                    horizontalLines: evidence.rows.count, verticalLines: evidence.columns.count
                )
                return SudokuGridSearch(candidates: [candidate], issue: .lowConfidence)
            }
        }
        let issue: SudokuGridIssue
        if prepared.quality.issues.contains(.blurry) {
            issue = .blurry
        } else if suggestion != nil {
            issue = (suggestion?.horizontalLines ?? 0) >= 5 || (suggestion?.verticalLines ?? 0) >= 5
                ? .incompleteGrid : .noGrid
        } else if plausibleGeometry && warpFailed {
            issue = .correctionFailed
        } else {
            issue = .noGrid
        }
        let usefulSuggestion = issue == .incompleteGrid || issue == .blurry ? suggestion : nil
        return SudokuGridSearch(candidates: usefulSuggestion.map { [$0] } ?? [], issue: issue)
    }

    /// Screenshot fallback: match eight regularly spaced inner separators
    /// on each axis, then infer the outside edges. Perspective photos still
    /// use the Vision quadrilateral path.
    private static func alignedGrid(in image: CGImage) throws -> SudokuGridCorners? {
        let factor = min(1, 450 / CGFloat(max(image.width, image.height)))
        let width = Int((CGFloat(image.width) * factor).rounded())
        let height = Int((CGFloat(image.height) * factor).rounded())
        guard width >= 90, height >= 90 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height)
        let loaded = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard loaded else { return nil }
        func bounds(transpose: Bool) throws -> (Double, Double)? {
            let side = transpose ? width : height
            let cross = transpose ? height : width
            func pixel(_ position: Int, _ along: Int) -> Int {
                Int(pixels[transpose ? along * width + position : position * width + along])
            }
            var strengths = [Double](repeating: 0, count: side)
            for position in 3..<(side - 3) {
                var supported = 0
                var samples = 0
                for along in stride(from: cross / 5, to: cross - cross / 5, by: 2) {
                    let reference = min(pixel(position - 3, along), pixel(position + 3, along))
                    if reference - pixel(position, along) >= 4 { supported += 1 }
                    samples += 1
                }
                strengths[position] = Double(supported) / Double(samples)
            }
            // Collapse adjacent pixels belonging to the same separator.
            var peaks: [Int] = []
            for position in strengths.indices where strengths[position] >= 0.43 {
                if let last = peaks.last, position - last <= 2 {
                    if strengths[position] > strengths[last] { peaks[peaks.count - 1] = position }
                } else {
                    peaks.append(position)
                }
            }
            peaks = Array(peaks.sorted { strengths[$0] > strengths[$1] }.prefix(36)).sorted()
            var best: (start: Double, end: Double, score: Double)?
            for first in peaks {
                try Task.checkCancellation()
                for last in peaks where last > first {
                    let spacing = Double(last - first) / 7
                    let start = Double(first) - spacing
                    let end = Double(last) + spacing
                    guard spacing >= Double(side) * 0.045, start >= -2, end <= Double(side) + 2 else { continue }
                    var score = 0.0
                    var count = 0
                    for index in 0..<8 {
                        let expected = Double(first) + Double(index) * spacing
                        let tolerance = max(1.5, spacing * 0.06)
                        if let peak = peaks.filter({ abs(Double($0) - expected) <= tolerance })
                            .max(by: { strengths[$0] < strengths[$1] }) {
                            score += strengths[peak] - abs(Double(peak) - expected) * 0.03
                            count += 1
                        }
                    }
                    if count == 8 && score > (best?.score ?? 0) { best = (start, end, score) }
                }
            }
            return best.map { (max(0, $0.start), min(Double(side), $0.end)) }
        }
        guard let (left, right) = try bounds(transpose: true),
              let (top, bottom) = try bounds(transpose: false) else { return nil }
        let ratio = (right - left) / (bottom - top)
        guard (0.94...1.06).contains(ratio) else { return nil }
        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: x * Double(image.width) / Double(width),
                    y: y * Double(image.height) / Double(height))
        }
        return SudokuGridCorners(topLeft: point(left, top), topRight: point(right, top),
                                 bottomRight: point(right, bottom), bottomLeft: point(left, bottom))
    }

    private static func cornerGeometryScore(_ corners: SudokuGridCorners) -> Double {
        let points = corners.points
        let boundsWidth = (points.map(\.x).max() ?? 0) - (points.map(\.x).min() ?? 0)
        let boundsHeight = (points.map(\.y).max() ?? 0) - (points.map(\.y).min() ?? 0)
        return Double(corners.area / max(1, boundsWidth * boundsHeight))
    }

    private static func warp(_ source: CIImage, corners: SudokuGridCorners, side: Int) throws -> CIImage {
        guard corners.isValid(in: source.extent.size) else { throw SudokuGridIssue.invalidCrop }
        func vector(_ point: CGPoint) -> CIVector {
            let converted = SudokuPixelGeometry.coreImagePoint(fromUpright: point, extent: source.extent)
            return CIVector(x: converted.x, y: converted.y)
        }
        let warped = source.applyingFilter("CIPerspectiveCorrection", parameters: [
            "inputTopLeft": vector(corners.topLeft), "inputTopRight": vector(corners.topRight),
            "inputBottomLeft": vector(corners.bottomLeft), "inputBottomRight": vector(corners.bottomRight)
        ])
        let bounds = warped.extent
        guard !bounds.isInfinite, !bounds.isEmpty, bounds.width >= 2, bounds.height >= 2,
              bounds.width.isFinite, bounds.height.isFinite else { throw SudokuGridIssue.correctionFailed }
        let zero = warped.transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
        let square = zero.transformed(by: CGAffineTransform(
            scaleX: CGFloat(side) / bounds.width, y: CGFloat(side) / bounds.height
        ))
        return square.cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
    }

    private struct Axis {
        let count: Int
        let outerCount: Int
        let strength: Double
        let spacing: Double
        var interiorCount: Int { count - outerCount }
    }

    private struct Evidence {
        let rows: Axis
        let columns: Axis
        let allowsMissingOuter: Bool

        var isPlausible: Bool {
            let enoughRows = rows.count - rows.outerCount >= 7 && rows.outerCount >= 1
            let enoughColumns = columns.count - columns.outerCount >= 7 && columns.outerCount >= 1
            let strongInterior = rows.interiorCount == 8 && columns.interiorCount == 8 &&
                rows.spacing >= 0.70 && columns.spacing >= 0.70
            return (allowsMissingOuter && strongInterior) || (enoughRows && enoughColumns && rows.spacing >= 0.45 && columns.spacing >= 0.45)
        }

        var score: Double {
            let coverage = Double(rows.count + columns.count) / 20
            let spacing = (rows.spacing + columns.spacing) / 2
            let strength = (rows.strength + columns.strength) / 2
            return 0.72 * coverage + 0.17 * spacing + 0.11 * strength
        }
    }

    private static func inspect(_ board: CIImage, dark: Bool) throws -> Evidence {
        let side = probeSide
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        let grayscale = board.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
        rgba.withUnsafeMutableBytes { buffer in
            guard let address = buffer.baseAddress else { return }
            context.render(grayscale, toBitmap: address, rowBytes: side * 4, bounds: board.extent,
                           format: .RGBA8, colorSpace: rgb)
        }
        try Task.checkCancellation()
        let pixels = stride(from: 0, to: rgba.count, by: 4).map { rgba[$0] }
        let rows = axis(pixels, transpose: false, contrast: dark ? 4 : 19)
        let columns = axis(pixels, transpose: true, contrast: dark ? 4 : 19)
        return Evidence(rows: rows, columns: columns, allowsMissingOuter: dark)
    }

    private static func axis(_ pixels: [UInt8], transpose: Bool, contrast: Int) -> Axis {
        let side = probeSide
        let step = side / 9
        let inner = 8
        var strengths: [Double] = []
        var errors: [Double] = []
        var outerCount = 0
        func sample(_ position: Int, _ along: Int) -> Int {
            let offset = transpose ? along * side + position : position * side + along
            return Int(pixels[offset])
        }

        for slot in 0...9 {
            let expected = slot == 9 ? side - 1 : slot * step
            let reach = (slot == 0 || slot == 9) ? 4 : 8
            let lower = max(0, expected - reach)
            let upper = min(side - 1, expected + reach)
            var bestPosition = expected
            var bestStrength = 0.0
            for position in lower...upper {
                var supported = 0
                var count = 0
                for along in stride(from: inner, to: side - inner, by: 3) {
                    let center = sample(position, along)
                    let low = sample(max(0, position - 8), along)
                    let high = sample(min(side - 1, position + 8), along)
                    let background: Int
                    if slot == 0 { background = high }
                    else if slot == 9 { background = low }
                    else { background = min(low, high) }
                    if background - center >= contrast { supported += 1 }
                    count += 1
                }
                let strength = Double(supported) / Double(count)
                if strength > bestStrength {
                    bestStrength = strength
                    bestPosition = position
                }
            }
            if bestStrength >= 0.42 {
                strengths.append(bestStrength)
                if slot == 0 || slot == 9 { outerCount += 1 }
                else { errors.append(Double(abs(bestPosition - expected)) / Double(reach)) }
            }
        }
        let strength = strengths.reduce(0, +) / Double(max(1, strengths.count))
        let spacing = errors.isEmpty ? 0 : 1 - errors.reduce(0, +) / Double(errors.count)
        return Axis(count: strengths.count, outerCount: outerCount, strength: strength, spacing: spacing)
    }
}
