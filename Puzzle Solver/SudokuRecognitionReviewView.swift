#if DEBUG
import SwiftUI

struct SudokuRecognitionReviewView: View {
    @Environment(\.dismiss) private var dismiss
    @State var result: SudokuRecognitionResult
    let onEdit: (SudokuRecognitionResult) -> Void

    @State private var selected = 0

    var body: some View {
        let cell = result.cells[selected]
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 2), count: 9)
        NavigationStack {
            AppScreenContainer(title: "Review Sudoku photo",
                               subtitle: "Check flagged cells against the printed grid.") {
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(result.cells) { entry in
                        Button {
                            selected = entry.id
                        } label: {
                            Text(entry.digit.map(String.init) ?? (entry.requiresReview ? "?" : " "))
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .foregroundStyle(AppTheme.text)
                                .background(entry.requiresReview ? AppTheme.highlight.opacity(0.42) : AppTheme.surface)
                                .overlay { Rectangle().stroke(entry.id == selected ? AppTheme.cyan : .clear, lineWidth: 2) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(accessibilityLabel(entry))
                        .accessibilityAddTraits(entry.id == selected ? .isSelected : [])
                    }
                }
                Text("Row \(cell.row + 1), column \(cell.column + 1) · \(description(cell.status))")
                    .appParagraph()
                if !cell.alternatives.isEmpty && cell.requiresReview {
                    Text("Other readings: \(cell.alternatives.prefix(3).map { String($0.digit) }.joined(separator: ", "))")
                        .appParagraph()
                }
                SudokuKeypadView { digit in confirm(digit) }
                Button("Confirm Blank") { confirm(nil) }
                    .buttonStyle(AppSecondaryButtonStyle())
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func confirm(_ digit: Int?) {
        result.confirm(digit, at: selected)
        onEdit(result)
    }

    private func accessibilityLabel(_ cell: SudokuCellRecognition) -> String {
        let digit = cell.digit.map { ", \($0)" } ?? ""
        return "Row \(cell.row + 1), column \(cell.column + 1)\(digit), \(description(cell.status))"
    }

    private func description(_ status: SudokuRecognitionStatus) -> String {
        switch status {
        case .confirmedBlank: return "Likely blank"
        case .highConfidenceDigit: return "High confidence"
        case .lowConfidenceDigit: return "Check digit"
        case .unrecognizedPrintedContent: return "Unrecognized content"
        case .conflictingDigit: return "Duplicate digit"
        case .manuallyCorrected: return "Manually confirmed"
        case .userConfirmedBlank: return "Confirmed blank"
        }
    }
}
#endif
