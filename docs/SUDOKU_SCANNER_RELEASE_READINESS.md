# Sudoku Photo Scan 10 release readiness

**NOT READY — ADDITIONAL RECOGNITION WORK REQUIRED.** Photo Scan stays Coming Soon. The real-photo acceptance set remains empty. Passing a synthetic fixture or showing the Debug scanner cannot authorize production activation.

## Navigation and verification

The availability catalog in Color+Extensions.swift keeps sudoku-photo-scan at Coming Soon. ProductionPuzzleDestination and PuzzleModeRegistry in PuzzleSolver.swift still have no scanner destination. LogicPuzzleMenuView uses the active catalog for normal navigation. The manual Sudoku card, onboarding counts, and Coming Soon counts keep their existing source of truth. Existing release-contract tests still assert informational-only availability.

The Debug-only **-UITestSudokuScanner** launch argument adds a dedicated scanner card under Logic Puzzles and a bundled-image acquisition action. It does not register a production destination. The card and standalone Debug launch use the same scanner flow and concise printed-puzzle wording. The bundled image passes through the Photos acquisition model, native decoding, normalization, detection, crop, segmentation, Vision OCR, review and explicit import. The test checks that Vision actually read some clues, then independently corrects the reviewed board and verifies the expected solution in the shared Sudoku result. Accuracy is scored before corrections by the separate Pass 09 benchmark. A no-grid fixture exercises recovery, manual fallback and cancellation. The review fixture tests cover unresolved import, conflict correction, rescan and repeated imports.

The flow offers Camera, Photos and manual entry. Camera unavailability or restricted access leaves alternative input available. Permission denial exposes Settings. Invalid images report loading errors. Poor quality and partial grids lead to crop adjustment or rescan. Review exposes uncertain and duplicate readings. Sparse imports warn before completion. The existing solver returns ambiguous or unsolvable results without displaying a suggested solution, and returns the user to the editable draft. The Debug menu and fixture controls are compiled out of Release.

## Evidence at this pass

| Release check | Evidence |
| --- | --- |
| Printed-digit accuracy ≥98% | Unmeasured on real clean photos |
| Blank-cell accuracy ≥99.5% | Unmeasured on real clean photos |
| Automatic detection ≥99% | Unmeasured on real clean photos |
| Median processing under 3 seconds | Unmeasured on physical iPhone |
| Review, blocked import and solver integration | Debug implementation and tests present. Check latest Apple CI for execution results. |
| Camera and Photos physical validation | Not run |
| VoiceOver, Dynamic Type, supported appearance and small/large device layouts | Source inspection only. Device behavior remains unverified. |
| Full Debug/unit/UI/Release/archive gate | Existing V1 Release Gate is the authority. A queued or failed run does not clear this gate. |

## Privacy audit

Source review found on-device Core Image and Vision processing, in-memory source and draft state, and no scanner code that uploads images, records image analytics, saves them to the photo library, or writes them to disk. The system Photos picker supplies selected assets without requesting broad library access, and may fetch an iCloud-backed asset itself. Camera usage text accurately describes taking a Sudoku-grid photo for on-device entry and is restricted to Debug. Diagnostic exports stay in the XCTest fixture runner. The app entitlements, privacy manifest and Release camera/Photos declarations were left as-is. An archive inspection, on-device permission check and network/privacy validation remain required before production activation.

The review uses the manual Sudoku board geometry and keypad, semantic controls, descriptive accessibility labels and symbols for conflict and uncertainty, and full-size alternate cell navigation on narrow screens. Keyboard and camera behavior, VoiceOver, and large text still need actual device coverage. See the [device matrix](SUDOKU_SCANNER_DEVICE_TESTING.md) and [acceptance benchmark](SUDOKU_SCANNER_BENCHMARK.md).

## Activation handoff

After independently verified real-photo results, physical-device checks and a green release gate, wire sudoku-photo-scan to the shared landing flow in the production destination registry, update the Release camera purpose string and privacy documentation, and change only this catalog entry to active. Update catalog contracts and run the full workflow again. Derive totals from the catalog. Until then, leave the Release route and permissions disabled.
