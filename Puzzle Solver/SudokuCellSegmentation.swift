import CoreGraphics
import Foundation

enum SudokuCellContent: String, Encodable {
    case likelyBlank, likelyDigit, uncertain
}

struct SudokuCellMeasurements: Encodable {
    let foregroundRatio: Double
    let centralInkDensity: Double
    let largestComponentPixels: Int
    let retainedComponents: Int
    let suppressedLinePixels: Int
    let distanceFromCellBoundary: CGFloat?
    let foregroundAspectRatio: CGFloat?
    let foregroundHeightRatio: CGFloat
}

struct SudokuSegmentedCellRecord {
    let row: Int
    let column: Int
    var index: Int { row * 9 + column }
    let originalBounds: CGRect
    let processedImage: CGImage
    let measurements: SudokuCellMeasurements
    let content: SudokuCellContent
    let diagnostics: Diagnostics?

    struct Diagnostics {
        let interiorBounds: CGRect
        /// Board-space union of retained foreground components.
        let foregroundBounds: CGRect?
    }
}

struct SudokuCellSegmentationResult {
    let cells: [SudokuSegmentedCellRecord]
    let horizontalBoundaries: [Int]
    let verticalBoundaries: [Int]
    let usedEqualSubdivision: Bool
}

final class SudokuCellSegmentation {
    enum Failure: LocalizedError {
        case invalidBoard, unreliableBoundaries, rasterUnavailable

        var errorDescription: String? {
            switch self {
            case .invalidBoard: return "Straighten the board to a 900 × 900 image before extracting cells."
            case .unreliableBoundaries: return "The cell boundaries couldn’t be located. Adjust the crop to include the full grid."
            case .rasterUnavailable: return "The board image couldn’t be read. Try confirming the crop again."
            }
        }
    }

    private static let boardSide = 900
    private static let outputSide = 64
    private static let gray = CGColorSpaceCreateDeviceGray()

    func segment(_ board: CGImage, diagnostics: Bool = false) async throws -> SudokuCellSegmentationResult {
        let worker = Task.detached(priority: .userInitiated) {
            try Self.extract(board, diagnostics: diagnostics)
        }
        return try await withTaskCancellationHandler {
            let result = try await worker.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            worker.cancel()
        }
    }

    private struct Boundary {
        let position: Int
        let inkStart: Int
        let inkEnd: Int // Exclusive pixel edge.
    }

    private struct Axis {
        let boundaries: [Boundary]
        let usedEqualSubdivision: Bool
    }

    private struct Component {
        let pixels: [Int]
        let bounds: CGRect
        let strongCount: Int
    }

    private static func extract(_ image: CGImage, diagnostics: Bool) throws -> SudokuCellSegmentationResult {
        try Task.checkCancellation()
        let side = boardSide
        guard image.width == side, image.height == side else { throw Failure.invalidBoard }
        var luma = [UInt8](repeating: 255, count: side * side)
        let loaded = luma.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side, space: gray,
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            let area = CGRect(x: 0, y: 0, width: side, height: side)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(area)
            context.draw(image, in: area)
            return true
        }
        guard loaded else { throw Failure.rasterUnavailable }
        let average = luma.reduce(0) { $0 + Int($1) } / luma.count
        let dark = average < 70
        let horizontal = try findBoundaries(luma, transpose: false, contrast: dark ? 5 : 15)
        let vertical = try findBoundaries(luma, transpose: true, contrast: dark ? 5 : 15)
        var cells: [SudokuSegmentedCellRecord] = []
        cells.reserveCapacity(81)
        for row in 0..<9 {
            for column in 0..<9 {
                try Task.checkCancellation()
                let top = horizontal.boundaries[row]
                let bottom = horizontal.boundaries[row + 1]
                let left = vertical.boundaries[column]
                let right = vertical.boundaries[column + 1]
                let original = CGRect(x: left.position, y: top.position,
                                      width: right.position - left.position, height: bottom.position - top.position)
                let interior = CGRect(x: left.inkEnd, y: top.inkEnd, width: right.inkStart - left.inkEnd,
                                      height: bottom.inkStart - top.inkEnd)
                guard interior.width >= 18, interior.height >= 18 else { throw Failure.unreliableBoundaries }
                cells.append(try isolate(luma, row: row, column: column, original: original,
                                         interior: interior, lightDigits: dark, diagnostics: diagnostics))
            }
        }
        return SudokuCellSegmentationResult(
            cells: cells, horizontalBoundaries: horizontal.boundaries.map(\.position),
            verticalBoundaries: vertical.boundaries.map(\.position),
            usedEqualSubdivision: horizontal.usedEqualSubdivision || vertical.usedEqualSubdivision
        )
    }

    private static func findBoundaries(_ luma: [UInt8], transpose: Bool, contrast: Int) throws -> Axis {
        let side = boardSide
        let cell = side / 9
        let reach = 33
        func sample(_ position: Int, _ along: Int) -> Int {
            let index = transpose ? along * side + position : position * side + along
            return Int(luma[index])
        }

        var found = [Boundary?](repeating: nil, count: 10)
        for slot in 0...9 {
            try Task.checkCancellation()
            let expected = slot * cell
            let search = max(0, expected - reach)...min(side - 1, expected + reach)
            let probe = max(0, search.lowerBound - 16)...min(side - 1, search.upperBound + 16)
            var support = [Double](repeating: 0, count: probe.count)
            for position in probe {
                let lower = max(0, position - 16)
                let upper = min(side - 1, position + 16)
                var count = 0
                var total = 0
                for along in stride(from: 12, to: side - 12, by: 4) {
                    let center = sample(position, along)
                    let low = sample(lower, along)
                    let high = sample(upper, along)
                    let reference = slot == 0 ? high : slot == 9 ? low : min(low, high)
                    if reference - center >= contrast { count += 1 }
                    total += 1
                }
                support[position - probe.lowerBound] = Double(count) / Double(total)
            }
            func strength(_ position: Int) -> Double { support[position - probe.lowerBound] }
            func rank(_ position: Int) -> Double {
                strength(position) - 0.001 * Double(abs(position - expected))
            }
            guard let peak = search.max(by: { rank($0) < rank($1) }), strength(peak) >= 0.46 else { continue }
            let cutoff = max(0.35, strength(peak) * 0.57)
            var start = peak
            var end = peak
            while start > probe.lowerBound, peak - start < 16, strength(start - 1) >= cutoff { start -= 1 }
            while end < probe.upperBound, end - peak < 16, strength(end + 1) >= cutoff { end += 1 }
            let position = start == 0 ? 0 : end == side - 1 ? side : (start + end + 1) / 2
            found[slot] = Boundary(position: position, inkStart: start, inkEnd: end + 1)
        }

        let hits = found.compactMap { $0 }.count
        let regular = found.enumerated().allSatisfy { slot, boundary in
            guard let boundary else { return true }
            return abs(boundary.position - slot * cell) <= 10
        }
        guard hits >= 8 || (hits >= 6 && regular && found[0] != nil && found[9] != nil) else {
            throw Failure.unreliableBoundaries
        }
        let equalFallback = hits < 8
        let boundaries = found.enumerated().map { slot, known -> Boundary in
            if let known { return known }
            var position = slot * cell
            if !equalFallback {
                let before = (0..<slot).last { found[$0] != nil }
                let after = ((slot + 1)..<10).first { found[$0] != nil }
                if let before, let after, let left = found[before], let right = found[after] {
                    position = left.position + (right.position - left.position) * (slot - before) / (after - before)
                }
            }
            return Boundary(position: position, inkStart: position, inkEnd: position)
        }
        for (first, second) in zip(boundaries, boundaries.dropFirst()) {
            let gap = second.position - first.position
            guard (52...148).contains(gap), second.inkStart - first.inkEnd >= 18 else {
                throw Failure.unreliableBoundaries
            }
        }
        return Axis(boundaries: boundaries, usedEqualSubdivision: equalFallback)
    }

    private static func isolate(
        _ board: [UInt8], row: Int, column: Int, original: CGRect, interior: CGRect, lightDigits: Bool, diagnostics: Bool
    ) throws -> SudokuSegmentedCellRecord {
        let width = Int(interior.width)
        let height = Int(interior.height)
        let left = Int(interior.minX)
        let top = Int(interior.minY)
        var pixels: [UInt8] = []
        pixels.reserveCapacity(width * height)
        for y in top..<(top + height) {
            let start = y * boardSide + left
            pixels.append(contentsOf: board[start..<(start + width)])
        }

        if lightDigits { pixels = pixels.map { 255 - $0 } }
        let delta = foregroundDelta(pixels, width: width, height: height)
        let components = connectedComponents(delta, width: width, height: height)
        var retained: [Component] = []
        var suppressed = 0
        var speckPixels = 0
        for component in components {
            if isEdgeLine(component.bounds, width: width, height: height) {
                suppressed += component.pixels.count
            } else if component.pixels.count > 3 {
                retained.append(component)
            } else {
                speckPixels += component.pixels.count
            }
        }

        var bounds = CGRect.null
        var kept = 0
        var central = 0
        var signal = [UInt8](repeating: 255, count: pixels.count)
        let center = CGRect(x: width / 4, y: height / 4,
                            width: width - 2 * (width / 4), height: height - 2 * (height / 4))
        for component in retained {
            bounds = bounds.union(component.bounds)
            kept += component.pixels.count
            for index in component.pixels {
                let point = CGPoint(x: index % width, y: index / width)
                if center.contains(point) { central += 1 }
                signal[index] = UInt8(max(0, 255 - Int(delta[index]) * 8))
            }
        }
        let foreground = Double(kept) / Double(pixels.count)
        let largest = retained.max { $0.pixels.count < $1.pixels.count }
        let content: SudokuCellContent
        if let largest {
            let stroke = largest.bounds.height >= 10 && largest.strongCount >= 6 && largest.pixels.count >= 10
            let competing = retained.contains { component in
                let neighborhood = largest.bounds.insetBy(dx: -10, dy: -10)
                return !neighborhood.intersects(component.bounds) &&
                    component.pixels.count * 2 >= largest.pixels.count
            }
            content = stroke && !competing && foreground <= 0.42 ? .likelyDigit : .uncertain
        } else {
            content = speckPixels >= max(12, pixels.count / 150) ? .uncertain : .likelyBlank
        }

        let boardBounds = bounds.isNull ? nil : bounds.offsetBy(dx: interior.minX, dy: interior.minY)
        let nearest = boardBounds.map { box in
            min(box.minX - original.minX, original.maxX - box.maxX,
                box.minY - original.minY, original.maxY - box.maxY)
        }
        let measurements = SudokuCellMeasurements(
            foregroundRatio: foreground, centralInkDensity: Double(central) / Double(center.width * center.height),
            largestComponentPixels: largest?.pixels.count ?? 0, retainedComponents: retained.count,
            suppressedLinePixels: suppressed, distanceFromCellBoundary: nearest,
            foregroundAspectRatio: boardBounds.map { $0.width / $0.height },
            foregroundHeightRatio: (boardBounds?.height ?? 0) / original.height
        )
        let processed: CGImage
        if bounds.isNull && content == .uncertain {
            let full = CGRect(x: 0, y: 0, width: width, height: height)
            processed = try normalizedImage(pixels, width: width, bounds: full)
        } else {
            processed = try normalizedImage(signal, width: width, bounds: bounds)
        }
        return SudokuSegmentedCellRecord(
            row: row, column: column, originalBounds: original, processedImage: processed,
            measurements: measurements, content: content,
            diagnostics: diagnostics ? .init(interiorBounds: interior, foregroundBounds: boardBounds) : nil
        )
    }

    private static func foregroundDelta(_ pixels: [UInt8], width: Int, height: Int) -> [UInt8] {
        let stride = width + 1
        var prefix = [Int](repeating: 0, count: stride * (height + 1))
        for y in 0..<height {
            var sum = 0
            for x in 0..<width {
                sum += Int(pixels[y * width + x])
                prefix[(y + 1) * stride + x + 1] = prefix[y * stride + x + 1] + sum
            }
        }
        var delta = [UInt8](repeating: 0, count: pixels.count)
        for y in 0..<height {
            let top = max(0, y - 11)
            let bottom = min(height, y + 12)
            for x in 0..<width {
                let left = max(0, x - 11)
                let right = min(width, x + 12)
                let total = prefix[bottom * stride + right] - prefix[top * stride + right]
                    - prefix[bottom * stride + left] + prefix[top * stride + left]
                let average = total / ((right - left) * (bottom - top))
                let index = y * width + x
                delta[index] = UInt8(max(0, average - Int(pixels[index])))
            }
        }
        return delta
    }

    private static func connectedComponents(_ delta: [UInt8], width: Int, height: Int) -> [Component] {
        var visited = [Bool](repeating: false, count: delta.count)
        var components: [Component] = []
        for seed in delta.indices where !visited[seed] && delta[seed] >= 6 {
            visited[seed] = true
            var queue = [seed]
            var cursor = 0
            var minX = width
            var minY = height
            var maxX = 0
            var maxY = 0
            var strong = 0
            while cursor < queue.count {
                let index = queue[cursor]
                cursor += 1
                let x = index % width
                let y = index / width
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
                if delta[index] >= 10 { strong += 1 }

                for ny in max(0, y - 1)...min(height - 1, y + 1) {
                    for nx in max(0, x - 1)...min(width - 1, x + 1) {
                        let next = ny * width + nx
                        if !visited[next] && delta[next] >= 6 {
                            visited[next] = true
                            queue.append(next)
                        }
                    }
                }
            }
            let bounds = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
            components.append(Component(pixels: queue, bounds: bounds, strongCount: strong))
        }
        return components
    }

    private static func isEdgeLine(_ bounds: CGRect, width: Int, height: Int) -> Bool {
        let atSide = bounds.minX <= 1 || CGFloat(width) - bounds.maxX <= 1
        let atEnd = bounds.minY <= 1 || CGFloat(height) - bounds.maxY <= 1
        let vertical = atSide && bounds.width <= 5 && bounds.height >= CGFloat(height) * 0.78
        let horizontal = atEnd && bounds.height <= 5 && bounds.width >= CGFloat(width) * 0.78
        return vertical || horizontal
    }

    private static func normalizedImage(_ pixels: [UInt8], width: Int, bounds: CGRect) throws -> CGImage {
        let side = outputSide
        var output = [UInt8](repeating: 255, count: side * side)
        if !bounds.isNull {
            let scale = 48 / max(bounds.width, bounds.height)
            let target = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            let left = (CGFloat(side) - target.width) / 2
            let top = (CGFloat(side) - target.height) / 2
            for y in 0..<side {
                let sourceY = (CGFloat(y) + 0.5 - top) / scale
                guard sourceY >= 0, sourceY < bounds.height else { continue }
                for x in 0..<side {
                    let sourceX = (CGFloat(x) + 0.5 - left) / scale
                    guard sourceX >= 0, sourceX < bounds.width else { continue }
                    let row = Int(bounds.minY) + Int(sourceY)
                    let column = Int(bounds.minX) + Int(sourceX)
                    output[y * side + x] = pixels[row * width + column]
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(output) as CFData),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: side, space: gray, bitmapInfo: CGBitmapInfo(rawValue: 0),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent) else { throw Failure.rasterUnavailable }
        return image
    }
}
