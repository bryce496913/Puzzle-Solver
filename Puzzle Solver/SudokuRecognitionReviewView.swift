import SwiftUI
import UIKit

@MainActor
struct SudokuRecognitionReviewView: View {
    @Environment(\.dismiss) private var dismiss
    @State var result: SudokuRecognitionResult
    let source: CGImage
    let cellBounds: [CGRect]
    let onEdit: (SudokuRecognitionResult) -> Void
    let onRescan: () -> Void

    @State private var selected = 0
    @State private var showSource = false
    @State private var autoAdvance = false
    @State private var history: [SudokuCellRecognition] = []
    @State private var showImportConfirmation = false
    @State private var showingImportedBoard = false
    @Binding var importedDraft: SudokuImportedDraft?

    init(result: SudokuRecognitionResult, source: CGImage, cellBounds: [CGRect],
         importedDraft: Binding<SudokuImportedDraft?>, onEdit: @escaping (SudokuRecognitionResult) -> Void, onRescan: @escaping () -> Void) {
        _result = State(initialValue: result)
        self.source = source
        self.cellBounds = cellBounds
        _importedDraft = importedDraft
        self.onEdit = onEdit
        self.onRescan = onRescan
    }

    var body: some View {
        NavigationStack {
            AppScreenContainer(title: "Review Puzzle", subtitle: "Check the readings against the photo before importing.") {
                recognitionSummary
                comparisonControl
                if showSource {
                    sourceBoard
                } else {
                    reviewBoard
                }
                issueControls
                selectedCellEditor
                importControls
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .alert("Import reviewed puzzle?", isPresented: $showImportConfirmation) {
                Button("Import", action: importBoard)
                    .accessibilityIdentifier("review-import-accept")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(importMessage)
            }
            .navigationDestination(isPresented: $showingImportedBoard) {
                if let draft = importedDraft {
                    SudokuInputView(reviewedBoard: draft.board) { board in
                        if importedDraft?.id == draft.id { importedDraft?.board = board }
                    }
                    .id(draft.id)
                }
            }
        }
    }

    private var recognitionSummary: some View {
        let detected = result.cells.filter { $0.originalDigit != nil }.count
        let flagged = result.cells.filter(\.requiresReview).count
        let conflicting = result.cells.filter(\.hasConflict).count
        return VStack(alignment: .leading, spacing: 4) {
            Text("\(detected) \(detected == 1 ? "digit" : "digits") detected")
            Text("\(flagged) \(flagged == 1 ? "cell needs" : "cells need") review")
            Text("\(conflicting) conflicting \(conflicting == 1 ? "cell" : "cells")")
        }
        .font(.body)
        .foregroundStyle(AppTheme.text)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("review-summary")
    }

    private var comparisonControl: some View {
        Button(showSource ? "Show Recognized Board" : "Show Original") { showSource.toggle() }
            .buttonStyle(AppSecondaryButtonStyle())
            .accessibilityIdentifier("review-source-toggle")
    }

    private var reviewBoard: some View {
        GeometryReader { proxy in
            let side = SudokuLayout.boardSide(for: proxy.size.width)
            LogicGridView(rows: 9, columns: 9, majorLineFrequency: 3) { coordinate in
                boardCell(result.cells[coordinate.row * 9 + coordinate.column], side: side / 9)
            }
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recognized Sudoku board")
    }

    private func boardCell(_ entry: SudokuCellRecognition, side: CGFloat) -> some View {
        Button { selected = entry.id } label: {
            SudokuCellView(cell: SudokuCell(value: entry.digit, isGiven: entry.digit != nil),
                           side: side, isSelected: selected == entry.id, isRelated: false,
                           isMatchingValue: false, isConflicting: entry.hasConflict)
                .overlay(alignment: .bottomTrailing) {
                    if let symbol = statusSymbol(entry.status) {
                        Image(systemName: symbol)
                            .font(.system(size: max(8, side * 0.24), weight: .bold))
                            .foregroundStyle(AppTheme.text)
                            .padding(2)
                    }
                }
                .overlay(alignment: .center) {
                    if entry.digit == nil && entry.requiresReview {
                        Image(systemName: "questionmark")
                            .font(.system(size: max(12, side * 0.46), weight: .semibold))
                            .foregroundStyle(AppTheme.text)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("review-cell-\(entry.row + 1)-\(entry.column + 1)")
        .accessibilityLabel(accessibilityLabel(entry))
        .accessibilityAddTraits(entry.id == selected ? .isSelected : [])
    }

    private var sourceBoard: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let bounds = cellBounds[selected]
            let width = side / CGFloat(source.width)
            let height = side / CGFloat(source.height)
            ZStack(alignment: .topLeading) {
                Image(decorative: source, scale: 1)
                    .resizable()
                    .frame(width: side, height: side)
                Rectangle()
                    .strokeBorder(.black, lineWidth: 5)
                    .overlay { Rectangle().strokeBorder(.white, lineWidth: 2) }
                    .frame(width: bounds.width * width, height: bounds.height * height)
                    .offset(x: bounds.minX * width, y: bounds.minY * height)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Original straightened board, row \(selected / 9 + 1), column \(selected % 9 + 1) highlighted")
        .accessibilityIdentifier("review-source-board")
    }

    private var issueControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("Next Issue") { goToNextIssue() }
                .buttonStyle(AppPrimaryButtonStyle())
                .disabled(result.nextIssue(after: selected) == nil)
                .accessibilityIdentifier("review-next-issue")
            Toggle("Advance after correction", isOn: $autoAdvance)
                .foregroundStyle(AppTheme.text)
        }
    }

    private var selectedCellEditor: some View {
        let cell = result.cells[selected]
        return VStack(alignment: .leading, spacing: 12) {
            Text("Row \(cell.row + 1), column \(cell.column + 1)")
                .appH2()
                .accessibilityIdentifier("review-selection")
            cellNavigation
            if let original = source.cropping(to: cellBounds[selected]) {
                Image(uiImage: UIImage(cgImage: original))
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 160, maxHeight: 128)
                    .accessibilityLabel("Enlarged original cell image")
                    .accessibilityIdentifier("review-cell-image")
            }
            Text("Current: \(cell.digit.map(String.init) ?? "blank") · \(statusText(cell.status))")
                .appParagraph()
                .accessibilityIdentifier("review-cell-status")
            Text("Originally detected: \(cell.originalDigit.map(String.init) ?? "no digit")")
                .appParagraph()
            if !cell.alternatives.isEmpty {
                let candidates = cell.alternatives.prefix(4).map { String($0.digit) }.joined(separator: ", ")
                Text("Other OCR readings: \(candidates)").appParagraph()
            }
            SudokuKeypadView { digit in
                if let digit { edit { $0.confirm(digit, at: $1) } }
                else { edit(advance: false) { $0.clear(at: $1) } }
            }
            Button("Confirm Detected Digit") {
                if let value = cell.digit { edit { $0.confirm(value, at: $1) } }
            }
            .buttonStyle(AppSecondaryButtonStyle())
            .disabled(cell.digit == nil)
            .accessibilityIdentifier("review-confirm-digit")
            Button("Confirm Blank") { edit { $0.confirm(nil, at: $1) } }
                .buttonStyle(AppSecondaryButtonStyle())
                .disabled(cell.digit != nil || cell.status == .userConfirmedBlank)
                .accessibilityIdentifier("review-confirm-blank")
            Button("Undo Correction", action: undo)
                .buttonStyle(AppSecondaryButtonStyle())
                .disabled(history.isEmpty)
                .accessibilityIdentifier("review-undo")
        }
        .appCardStyle()
    }

    // Full-size navigation and keypad targets are available even when nine
    // 44-point cells cannot fit across the display.
    private var cellNavigation: some View {
        ViewThatFits(in: .horizontal) {
            HStack { cellNavigationButtons }
            VStack(alignment: .leading) { cellNavigationButtons }
        }
    }

    @ViewBuilder
    private var cellNavigationButtons: some View {
        Button("Previous Cell") { selected -= 1 }
            .buttonStyle(AppSecondaryButtonStyle())
            .disabled(selected == 0)
        Button("Next Cell") { selected += 1 }
            .buttonStyle(AppSecondaryButtonStyle())
            .disabled(selected == 80)
    }

    private var importControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let explanation = result.importExplanation {
                Text(explanation).appParagraph().accessibilityIdentifier("review-import-explanation")
            } else if let advisory = SudokuImportedDraft.clueAdvisory(for: result.confirmedClueCount) {
                Text(advisory).appParagraph().accessibilityIdentifier("review-clue-advisory")
            }
            if importedDraft != nil {
                Button("Resume Imported Board") { showingImportedBoard = true }
                    .buttonStyle(AppSecondaryButtonStyle())
                    .accessibilityIdentifier("review-resume-import")
            }
            Button("Confirm and Import") { showImportConfirmation = true }
                .buttonStyle(AppPrimaryButtonStyle())
                .disabled(result.importExplanation != nil)
                .accessibilityIdentifier("review-import")
            Button("Rescan", action: onRescan)
                .buttonStyle(AppSecondaryButtonStyle())
                .accessibilityIdentifier("review-rescan")
        }
    }

    private func edit(advance: Bool = true, _ change: (inout SudokuRecognitionResult, Int) -> Void) {
        let index = selected
        let previous = result.cells[index]
        change(&result, index)
        let current = result.cells[index]
        guard previous.digit != current.digit || previous.evidenceStatus != current.evidenceStatus else { return }
        history.append(previous)
        onEdit(result)
        if advance && autoAdvance { goToNextIssue() }
    }

    private func undo() {
        guard let previous = history.popLast() else { return }
        result.restore(previous)
        selected = previous.id
        onEdit(result)
    }

    private func goToNextIssue() {
        if let next = result.nextIssue(after: selected) { selected = next }
    }

    private var importMessage: String {
        if let draft = importedDraft, let reviewed = result.reviewedBoard() {
            if draft.reviewedBoard == reviewed {
                return "This reopens the imported board with your manual edits."
            }
            return "This replaces the imported board with the newly reviewed digits. Use Resume Imported Board to keep your manual edits."
        }
        return "This opens the reviewed digits in Sudoku entry. You can still edit them there."
    }

    private func importBoard() {
        guard !showingImportedBoard, let board = result.reviewedBoard() else { return }
        if importedDraft == nil { importedDraft = SudokuImportedDraft(reviewedBoard: board) }
        else { importedDraft?.accept(board) }
        showingImportedBoard = true
    }

    private func accessibilityLabel(_ cell: SudokuCellRecognition) -> String {
        let digit = cell.digit.map { cell.evidenceStatus == .manuallyCorrected ? "entered \($0)" : "detected \($0)" } ?? "no digit"
        let review = cell.requiresReview ? ", needs review" : ""
        return "Row \(cell.row + 1), column \(cell.column + 1), \(digit), \(statusText(cell.status))\(review)"
    }

    private func statusText(_ status: SudokuRecognitionStatus) -> String {
        switch status {
        case .confirmedBlank: return "Likely blank"
        case .highConfidenceDigit: return "High confidence"
        case .lowConfidenceDigit: return "Check digit"
        case .unrecognizedPrintedContent: return "Unrecognized content"
        case .conflictingDigit: return "Duplicate digit"
        case .manuallyCorrected: return "Manually confirmed"
        case .userConfirmedBlank: return "Confirmed blank"
        case .clearedNeedsConfirmation: return "Cleared, confirm blank or enter a digit"
        }
    }

    private func statusSymbol(_ status: SudokuRecognitionStatus) -> String? {
        switch status {
        case .lowConfidenceDigit: return "questionmark.circle"
        case .manuallyCorrected: return "pencil"
        case .userConfirmedBlank: return "checkmark"
        default: return nil
        }
    }
}
#if DEBUG
/// Deterministic Debug-only entry point for XCUITest and screenshots.
@MainActor
struct SudokuReviewFixtureView: View {
    let onRescan: () -> Void
    @State private var importedDraft: SudokuImportedDraft?

    private static let printed: [Int: Int] = [0: 8, 1: 1, 2: 5, 11: 6, 19: 4, 30: 9]
    private static let bounds: [CGRect] = (0..<81).map { index in
        CGRect(x: (index % 9) * 100, y: (index / 9) * 100, width: 100, height: 100)
    }

    var body: some View {
        if let source = Self.fixtureSource() {
            SudokuRecognitionReviewView(result: Self.fixtureResult(), source: source,
                                        cellBounds: Self.bounds, importedDraft: $importedDraft, onEdit: { _ in }, onRescan: onRescan)
        }
    }

    private static func fixtureResult() -> SudokuRecognitionResult {
        let readings: [Int: Int] = [0: 8, 1: 8, 2: 3, 9: 7, 19: 4, 30: 9]
        let cells = (0..<81).map { index -> SudokuCellRecognition in
            let digit = readings[index]
            let status: SudokuRecognitionStatus
            switch index {
            case 2, 19: status = .lowConfidenceDigit
            case 11: status = .unrecognizedPrintedContent
            default: status = digit == nil ? .confirmedBlank : .highConfidenceDigit
            }
            let alternatives: [SudokuRankedDigit] = index == 2
                ? [.init(digit: 5, visionConfidence: 0.57, score: 0.50, agreeingVariants: 1)] : []
            return SudokuCellRecognition(row: index / 9, column: index % 9, digit: digit,
                                         ocrConfidence: digit == nil ? nil : (status == .lowConfidenceDigit ? 0.60 : 0.96),
                                         alternatives: alternatives, agreeingVariants: digit == nil ? 0 : 1,
                                         attemptedVariants: digit == nil ? 0 : 1,
                                         foregroundConfidence: Self.printed[index] == nil ? 0 : 0.9,
                                         evidenceStatus: status)
        }
        return SudokuRecognitionResult(cells: cells, initialRequests: 7, retryRequests: 3, revision: 3)
    }

    private static func fixtureSource() -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let frame = CGRect(x: 0, y: 0, width: 900, height: 900)
        return UIGraphicsImageRenderer(size: frame.size, format: format).image { canvas in
            let context = canvas.cgContext
            context.setFillColor(UIColor.white.cgColor)
            context.fill(frame)
            context.setStrokeColor(UIColor.black.cgColor)
            for index in 0...9 {
                let offset = CGFloat(index * 100)
                context.setLineWidth(index.isMultiple(of: 3) ? 5 : 2)
                context.move(to: CGPoint(x: offset, y: 0))
                context.addLine(to: CGPoint(x: offset, y: 900))
                context.move(to: CGPoint(x: 0, y: offset))
                context.addLine(to: CGPoint(x: 900, y: offset))
                context.strokePath()
            }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 58, weight: .medium),
                .foregroundColor: UIColor.black
            ]
            for (index, value) in printed {
                let text = String(value) as NSString
                let size = text.size(withAttributes: attributes)
                let cell = bounds[index]
                text.draw(at: CGPoint(x: cell.midX - size.width / 2, y: cell.midY - size.height / 2),
                          withAttributes: attributes)
            }
        }.cgImage
    }
}
#endif
