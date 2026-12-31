import SwiftUI

@MainActor
struct SudokuGridAdjustmentView: View {
    let input: SudokuScanImage
    let chooseAnother: () -> Void
    let onCancel: () -> Void

    @State private var prepared: SudokuImagePreprocessing.Output?
    @State private var preview: CGImage?
    @State private var search: SudokuGridSearch?
    @State private var corners: SudokuGridCorners?
    @State private var selectedCandidate: Int?
    @State private var manuallyAdjusted = false
    @State private var corrected: CGImage?
    @State private var turns = 0
    @State private var error: String?
    @State private var searchID = UUID()
    @State private var cropRequest: CropRequest?
    @State private var searching = true
    @State private var segmentationRequest: UUID?
    @State private var segmentation: SudokuCellSegmentationResult?
    @State private var segmentationError: String?
    @State private var recognition: SudokuRecognitionResult?
    @State private var recognitionRequest: UUID?
    @State private var recognitionProgress: SudokuRecognitionProgress?
    @State private var recognitionError: String?
    @State private var reviewing = false
    @State private var importedDraft: SudokuImportedDraft?

    private struct CropRequest: Identifiable {
        let id = UUID()
        let corners: SudokuGridCorners
        let turns: Int
    }

    var body: some View {
        AppScreenContainer(
            title: corrected == nil ? "Find Sudoku grid" : "Review straightened grid",
            subtitle: corrected == nil
                ? "Move the four corners to the outside edges of the grid."
                : "Rotate the board until the digits are upright."
        ) {
            if let corrected {
                Image(decorative: corrected, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel("Straightened Sudoku board")
                Button("Rotate 90° clockwise") { confirm(turns: turns + 1) }
                    .buttonStyle(AppPrimaryButtonStyle())
                    .disabled(cropRequest != nil || segmentationRequest != nil || recognitionRequest != nil)
                Button("Adjust Corners") {
                    self.corrected = nil
                    turns = 0
                    error = nil
                    segmentation = nil
                    segmentationError = nil
                    clearRecognition()
                }
                .buttonStyle(AppSecondaryButtonStyle())
                .disabled(cropRequest != nil || segmentationRequest != nil || recognitionRequest != nil)
                if let segmentation {
                    let blank = segmentation.cells.filter { $0.content == .likelyBlank }.count
                    let uncertain = segmentation.cells.filter { $0.content == .uncertain }.count
                    Text("\(segmentation.cells.count) cells extracted · \(blank) likely blank · \(uncertain) uncertain")
                        .appParagraph()
                    if let recognition {
                        let flagged = recognition.cells.filter(\.requiresReview).count
                        Button("Review Digits (\(flagged) flagged)") { reviewing = true }
                            .buttonStyle(AppPrimaryButtonStyle())
                    } else {
                        Button("Read Digits") {
                            recognitionError = nil
                            recognitionProgress = nil
                            recognitionRequest = UUID()
                        }
                        .buttonStyle(AppPrimaryButtonStyle())
                        .disabled(recognitionRequest != nil || cropRequest != nil)
                    }
                    if let progress = recognitionProgress, recognitionRequest != nil {
                        ProgressView(progress.phase.rawValue, value: Double(progress.completed), total: Double(progress.total))
                    }
                    if let recognitionError { Text(recognitionError).appParagraph() }
                } else {
                    Button("Extract Cells") {
                        segmentationError = nil
                        segmentationRequest = UUID()
                    }
                    .buttonStyle(AppPrimaryButtonStyle())
                    .disabled(cropRequest != nil || segmentationRequest != nil || recognitionRequest != nil)
                }
                if let segmentationError { Text(segmentationError).appParagraph() }
                if segmentationRequest != nil { ProgressView("Extracting cells…") }
            } else {
                if let preview, let prepared, let corners {
                    adjustmentCanvas(preview, size: prepared.geometry.originalSize, corners: corners)
                    candidateButtons
                }
                if let issue = search?.issue, let message = issue.errorDescription {
                    Text(message).appParagraph().accessibilityIdentifier("scanner-grid-issue")
                }
                if let quality = prepared?.quality {
                    let issues = quality.issues.filter { issue in
                        search?.candidates.isEmpty != false || issue != .underexposed
                    }
                    ForEach(issues, id: \.self) { issue in
                        Text(issue.guidance).appParagraph()
                    }
                }
                Button("Confirm Crop") { confirm(turns: 0) }
                    .buttonStyle(AppPrimaryButtonStyle())
                    .disabled(!canConfirm)
                Button("Reset Detection") { resetDetection() }
                    .buttonStyle(AppSecondaryButtonStyle())
                    .disabled(searching || cropRequest != nil)
            }

            if let error { Text(error).appParagraph() }
            if searching { ProgressView("Finding grid…") }
            if cropRequest != nil { ProgressView("Straightening grid…") }
            Button("Retake or Choose Another") { chooseAnother() }
                .buttonStyle(AppSecondaryButtonStyle())
            Button("Cancel", action: onCancel)
                .buttonStyle(AppSecondaryButtonStyle())
        }
        .task(id: searchID) { await findGrid() }
        .task(id: cropRequest?.id) {
            guard let request = cropRequest else { return }
            await crop(request)
        }
        .task(id: segmentationRequest) {
            if segmentationRequest != nil { await segmentBoard() }
        }
        .task(id: recognitionRequest) {
            if let request = recognitionRequest { await readDigits(request) }
        }
        .sheet(isPresented: $reviewing) {
            if let recognition, let board = corrected, let segmentation {
                SudokuRecognitionReviewView(
                    result: recognition, source: board,
                    cellBounds: segmentation.cells.map(\.originalBounds),
                    importedDraft: $importedDraft,
                    onEdit: { self.recognition = $0 },
                    onRescan: {
                        reviewing = false
                        chooseAnother()
                    }
                )
            }
        }
    }

    @ViewBuilder
    private var candidateButtons: some View {
        if let search, search.candidates.count > 1 {
            ForEach(search.candidates.indices, id: \.self) { index in
                Button("Board \(index + 1)") {
                    corners = search.candidates[index].corners
                    selectedCandidate = index
                    manuallyAdjusted = false
                    error = nil
                }
                .buttonStyle(AppSecondaryButtonStyle())
                .accessibilityAddTraits(selectedCandidate == index ? .isSelected : [])
                .disabled(cropRequest != nil)
            }
        }
    }

    private func adjustmentCanvas(_ image: CGImage, size: CGSize, corners: SudokuGridCorners) -> some View {
        GeometryReader { geometry in
            let mapping = SudokuGridPreviewMapping(pixels: size, viewport: geometry.size)
            let points = corners.points.map(mapping.previewPoint(_:))
            let outline = polygon(points)
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: mapping.fitted.width, height: mapping.fitted.height)
                    .position(x: mapping.fitted.midX, y: mapping.fitted.midY)
                    .accessibilityLabel("Source image")
                Path { path in
                    path.addRect(mapping.fitted)
                    path.addPath(outline)
                }
                .fill(.black.opacity(0.56), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)

                outline.stroke(.white, lineWidth: 3)
                    .allowsHitTesting(false)

                ForEach(points.indices, id: \.self) { index in
                    Circle()
                        .fill(AppTheme.cyan)
                        .overlay { Circle().stroke(.black, lineWidth: 2) }
                        .frame(width: 20, height: 20)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .position(points[index])
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("grid-corners"))
                            .onChanged { value in
                                guard cropRequest == nil, let current = self.corners else { return }
                                let target = mapping.pixelPoint(value.location)
                                if let moved = current.moving(index, to: target, within: size) {
                                    self.corners = moved
                                    manuallyAdjusted = true
                                    error = nil
                                }
                            })
                        .accessibilityLabel(["Top left", "Top right", "Bottom right", "Bottom left"][index])
                }
            }
            .coordinateSpace(name: "grid-corners")
        }
        .frame(height: 340)
    }

    private func polygon(_ points: [CGPoint]) -> Path {
        Path { path in
            guard let first = points.first else { return }
            path.move(to: first)
            for point in points.dropFirst() { path.addLine(to: point) }
            path.closeSubpath()
        }
    }

    private var canConfirm: Bool {
        guard !searching, cropRequest == nil, corners != nil else { return false }
        return search?.issue != .ambiguous || selectedCandidate != nil || manuallyAdjusted
    }

    private func resetDetection() {
        searching = true
        error = nil
        selectedCandidate = nil
        manuallyAdjusted = false
        search = nil
        searchID = UUID()
    }

    private func findGrid() async {
        do {
            let service = SudokuGridDetection()
            let prepared: SudokuImagePreprocessing.Output
            if let existing = self.prepared {
                prepared = existing
            } else {
                prepared = try await SudokuImagePreprocessing().prepare(input.image)
            }
            let source: CGImage
            if let preview { source = preview }
            else { source = try await service.sourcePreview(prepared) }
            try Task.checkCancellation()
            self.prepared = prepared
            preview = source
            let fallback = SudokuGridCorners.inset(in: prepared.geometry.originalSize)
            corners = fallback
            let search = try await service.search(prepared)
            try Task.checkCancellation()
            self.search = search
            if let initial = search.candidates.first {
                corners = initial.corners
                if search.issue != .ambiguous { selectedCandidate = 0 }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            self.error = "Grid detection couldn’t finish. Adjust the corners or try another photo."
        }
        searching = false
    }

    private func confirm(turns: Int) {
        guard canConfirm, let corners else { return }
        error = nil
        cropRequest = CropRequest(corners: corners, turns: turns % 4)
    }

    private func crop(_ request: CropRequest) async {
        guard let prepared else { return }
        do {
            let detector = SudokuGridDetection()
            let result: CGImage
            if let corrected {
                result = try await detector.rotateRectifiedBoard(corrected, clockwiseTurns: request.turns - turns)
            } else {
                result = try await detector.rectify(prepared, corners: request.corners, clockwiseTurns: request.turns)
            }
            try Task.checkCancellation()
            corrected = result
            segmentation = nil
            segmentationError = nil
            clearRecognition()
            turns = request.turns
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        cropRequest = nil
    }

    private func segmentBoard() async {
        guard let corrected else { return }
        do {
            let result = try await SudokuCellSegmentation().segment(corrected)
            try Task.checkCancellation()
            segmentation = result
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            segmentationError = error.localizedDescription
        }
        segmentationRequest = nil
    }


    private func readDigits(_ request: UUID) async {
        guard let segmentation else { return }
        do {
            let result = try await SudokuDigitRecognition().recognize(segmentation) { progress in
                await MainActor.run {
                    if recognitionRequest == request { recognitionProgress = progress }
                }
            }
            try Task.checkCancellation()
            guard recognitionRequest == request else { return }
            recognition = result
            reviewing = true
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, recognitionRequest == request else { return }
            recognitionError = "The digits couldn’t be read. Retry or adjust the crop."
        }
        recognitionRequest = nil
    }

    private func clearRecognition() {
        recognition = nil
        recognitionRequest = nil
        recognitionProgress = nil
        recognitionError = nil
        reviewing = false
    }

}
