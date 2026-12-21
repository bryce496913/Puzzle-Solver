# Sudoku Photo Scan 08 validation and solver integration

Photo Scan remains Coming Soon in production. The Debug scanner opens editable Sudoku entry only after **Review Puzzle → Confirm and Import → Import**. The user then chooses **Solve Sudoku** to open the existing result screen. Import never starts the solver.

## Conversion and validation

The review first checks that it has exactly 81 records with the expected row-major coordinates. This happens before constructing SudokuBoard because the manual initializer can pad partial data. A single conversion builds nine rows of nine optional values. Retained high-confidence values and user-confirmed or corrected values become givens only after board confirmation. Confirmed blanks transfer as empty. The production SudokuValidator checks the dimensions, digit ranges, and duplicate rows, columns, and boxes. Pending low-confidence values, unresolved content, and unconfirmed clears block import.

The review counts confirmed non-empty clues and warns below 17. A structurally valid sparse board can still be imported for manual completion, or the user can return to review, rescan, or choose another image. The warning also updates with edits in the imported input screen. Seventeen or more clues do not establish uniqueness. Manual entry's validation and Solve eligibility are unchanged.

## Navigation and drafts

A scan keeps one imported draft separate from the review and from ordinary manual-entry sessions. The input screen writes manual edits and Reset back to that draft. The result screen receives a value snapshot, so going back from a solve retains all input edits. The review can resume the draft while the scan is open. Reimporting the same reviewed board reopens that draft, including a reset. Importing different reviewed values explicitly replaces it after a warning. Rescan or exiting the scanner ends the in-memory session. No source data or draft is persisted by default.

The final import handler checks the current review again and guards against a duplicate push. OCR tasks are owned by the acquisition flow; the imported input is seeded from the explicitly confirmed snapshot and receives no OCR callbacks.

## Solver outcomes

Both entry paths use SudokuSolver and the same input and result views. Invalid boards surface validator issues. A complete valid import displays Already solved. A uniquely solvable board displays its verified solution. Unsolvable, multiple-solution and timeout states show no solution board. Cancel Solve on an imported result stops the request and ignores late results. On unsuccessful or cancelled imported results, Return to Puzzle opens the existing draft for clue correction. No new solver or OCR inference was added.

## Tests

Run **SudokuScanSolverIntegrationTests** and **SudokuPhotoReviewUITests** in Debug on an iPhone simulator. The unit cases cover recognized and corrected unique boards with an independently specified full solution, row/column/box conflicts, fewer than 17 clues, structurally valid unsolvable and ambiguous puzzles, completed boards, interruption and repeat imports. The UI flow also covers imported edits, returning from a failed solve, reset, and reimporting without restoring cleared values.

The earlier Debug build's crop-state shadowing error is fixed by assigning to the view state explicitly. Static checks and an independent fixture-solution check run in Linux. An Apple CI run is needed to verify the Xcode build, XCTest, and navigation behavior.
