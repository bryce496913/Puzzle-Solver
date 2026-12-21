# Sudoku Photo Scan 01 benchmark

**Baseline unverified.** This Linux environment has no Xcode or Apple Vision runtime. No iOS build, accuracy result, XCTest/XCUITest result, or physical-device test was obtained. The historical estimate of approximately 70% remains unverified.

## Corpus and ground truth

The scanner directory under Puzzle SolverTests contains ten repository-owned PNGs rasterized with Inkscape from historical SVGs at 348bca125581c0178ce603aab409fabb1bbf5948. Checked-in rasters fix the render and font choices. One fixture uses clean pixels rotated 90° counterclockwise and is loaded with UIImage orientation right. The clean raster also runs at UIImage scale 3.

ExpectedBoards/manifest.json defines eleven cases. It records identifiers, source, raw dimensions, UIImage orientation and scale, difficulty, expected detector outcome, printed-digit count, and 81 row-major digits with 0 for blank. Ground truth was verified independently of OCR by reading SVG digit labels at their authored cell positions and comparing them to the six historical positive-board manifests. The sparse board has eight source labels, and the negative control has no grid or clues. The raster montage was visually inspected.

| Cases | Count | Expected printed digits |
| --- | ---: | ---: |
| Clean, slight rotation, affine skew, low contrast, surrounding text, difficult print | 6 | 180 |
| Clean scale 3 and UIImage orientation right | 2 | 60 |
| Clean at 1600×1600 | 1 | 30 |
| Sparse grid, expected to reach detection | 1 | 8 |
| No-grid control, expected detection failure | 1 | 0 |
| Total | 11 | 278 |

The skew case retains the historical perspective-skewed name. The corpus is synthetic and largely shares one puzzle. Each case has equal weight per printed clue, so clean-image repeats contribute separately. The 1600×1600 raster exercises the historical resize path. Embedded EXIF and physical acquisition remain outside this corpus.

## Run with Xcode 26 or later

In the repository root, set PUZZLE_SIMULATOR_ID to an available iPhone simulator UDID. Use a fresh result-bundle path for each run.

```sh
xcrun simctl list devices available
xcodebuild test \
  -project 'Puzzle Solver.xcodeproj' \
  -scheme 'Puzzle Solver' \
  -configuration Debug \
  -destination "platform=iOS Simulator,id=${PUZZLE_SIMULATOR_ID:?Set an available iPhone simulator UDID}" \
  -only-testing:'Puzzle SolverTests/SudokuScannerBenchmarkTests' \
  -resultBundlePath SudokuScannerBaseline.xcresult \
  CODE_SIGNING_ALLOWED=NO
```

In Xcode, open the result bundle and expand testHistoricalVisionBaseline. Its JSON attachment and test log record aggregate metrics and per-fixture counts, outcomes, confidence, coordinates, and timings. Record the commit, Xcode version, OS runtime and simulator or device model when comparing runs. The legacy requests use the runtime's default Vision revision. The existing full release gate is defined in .github/workflows/ios-ci.yml.

## Reading the report

- **Digit accuracy** divides correct printed digits by all expected printed digits. Wrong nonzero digits count as incorrect. Observed zeros and unavailable predictions on printed cells count as misses, including every printed digit on failed detections. Blank cells never enter the denominator.
- **End-to-end digit accuracy** uses the same denominator and credits only correct digits from returned boards. It includes the effect of the historical 17-clue gate even when useful pre-gate OCR predictions exist. Both metrics precede manual editing and solving.
- **Grid counts** separate detector acceptance, explicit rejection, and errors before a detection outcome. Acceptance on the negative control increments the mismatch count. Detection and recognition quality are reported without a pass threshold. Unexpected execution errors fail the test after recording the outcome.
- **Blank counts** distinguish correct observed blanks, false digits, and unevaluated blanks. A detection failure earns no blank credit. The JSON uses 0 for an observed blank and omits the optional recognized-digit field when no prediction was available.
- **Review-required cells** count the post-validator flags, including on scans rejected by the clue gate. **Exact full-board matches** require a returned board and matching all 81 cells. Processing duration is monotonic wall time around the scanner, excluding image loading, report generation, and attached diagnostics.
- The Debug test retains the original fixture, a detected-boundary overlay when available, the rectified board, and original/enhanced crop sheets. Locate a crop by its zero-based row and column in the JSON, which also records expected and recognized digits, confidence, ink density, and review state. Only bundled fixture images are persisted as test attachments. No production interface or automatic user-image persistence was added.

Use the outline and crops to distinguish detector, warp, segmentation, blank-classification, and OCR failures before interpreting the aggregate.
