# Sudoku Photo Scan 07 interactive review

Sudoku Photo Scan stays Coming Soon in production. Use **-DebugSudokuPhotoAcquisition** in a Debug run to acquire an image, confirm its crop, extract cells, and read digits. A successful OCR run opens **Review Puzzle**. For a deterministic Debug walkthrough with no camera or Vision dependency, use **-UITestSudokuPhotoReview**.

## Review and import

The review reports detected digits, flagged cells, and cells involved in duplicates. It has no estimated accuracy percentage. Show Original switches from the editable board to the straightened photograph with the selected cell outlined using its measured crop bounds. The enlarged original cell, current value, original detected value, and OCR alternatives remain available in the selected-cell editor.

The existing Sudoku grid geometry, cell styling, 3×3 dividers, and number keypad are reused. Cell buttons have disjoint hit regions. On a narrow phone, the board cells can be smaller than 44 points. The enlarged editor provides full-size Previous Cell and Next Cell controls and keypad buttons, so editing does not depend on hitting a small grid cell. VoiceOver labels identify row, column, detected or entered value, and review state. A border indicates selection. Symbols accompany conflicts, uncertain cells and manual edits. The surrounding controls use Dynamic Type and scroll vertically.

Next Issue cycles by priority and then row-major position within a priority. Duplicates come first, then unresolved or cleared cells, then low-confidence readings. The user can enable advance after correction. Clearing keeps the cell unresolved until a digit or blank is confirmed. Undo restores the prior cell value and confirmation, then recalculates conflicts across the board. Undo history is available during the current review presentation. Current conflict state is recalculated after every edit and kept separate from the original digit, confidence, and user confirmation. Clearing one duplicate immediately returns its former partners to their underlying states. Rescan discards the Debug review and reopens acquisition.

Confirm and Import is disabled for an invalid board, duplicates, unrecognized content, an unconfirmed cleared cell, or a low-confidence entry. The screen explains the current blocker. The enabled action still requires confirmation in an alert. Only the alert's Import button opens the existing editable Sudoku screen with the reviewed givens. The normal manual entry route continues to open an empty board. The user must choose Solve Sudoku separately.

## Verification and screenshots

The Debug XCUITest class **SudokuPhotoReviewUITests** covers selecting readings, comparing the source with selection intact, low-confidence corrections, clearing and confirming blank, undo, duplicate resolution, priority navigation, blocking import, cancelling final confirmation, explicit import, and rescanning. It keeps screenshots of the recognized board and corrected source in the result bundle. Recognition unit tests additionally cover evidence preservation, restoring conflicts, and invalid or incomplete input.

On macOS with Xcode 26 or later, set PUZZLE_SIMULATOR_ID to an available iPhone simulator UDID:

```sh
xcodebuild test \
  -project 'Puzzle Solver.xcodeproj' \
  -scheme 'Puzzle Solver' \
  -configuration Debug \
  -destination "platform=iOS Simulator,id=${PUZZLE_SIMULATOR_ID:?Set an available iPhone simulator UDID}" \
  -only-testing:'Puzzle SolverUITests/SudokuPhotoReviewUITests' \
  -only-testing:'Puzzle SolverTests/SudokuDigitRecognitionTests/testReviewGatesImportAndUndoRestoresEvidenceAndConflictState' \
  -only-testing:'Puzzle SolverTests/SudokuDigitRecognitionTests/testReviewRejectsInvalidValueAndIncompleteLayout' \
  -resultBundlePath SudokuPhotoReview.xcresult \
  CODE_SIGNING_ALLOWED=NO
```

Swift syntax and project checks can run on Linux. Xcode, XCUITest, simulator screenshots, VoiceOver, and narrow-phone ergonomics require an Apple runtime. Verify those behaviors using the fixture launch argument before drawing conclusions about the device experience.
