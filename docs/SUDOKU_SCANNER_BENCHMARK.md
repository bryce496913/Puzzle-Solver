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

## Pass 09 end-to-end release gate

**NOT READY — ADDITIONAL RECOGNITION WORK REQUIRED.** The real-photo corpus and physical-device measurements are missing. An unmeasured target has no numerical shortfall yet. Photo Scan remains Coming Soon.

Run **SudokuEndToEndBenchmarkTests** in Debug with the simulator command above and use that class in the test filter. The runner loads bundled bytes through SudokuScanImage, runs the actual normalization, automatic grid detection, perspective correction, segmentation, isolation, Vision OCR and review generation, and records metrics before any edits. No mock reader, manual crop, clue correction or Sudoku solution participates. OCR uses the Debug scanner's accurate, en-US, language-correction-off Vision configuration and selective retries. The report records the runtime-selected Vision revision per successful board.

Development dataset **synthetic-v1** reuses the 11 Pass 01 fixtures. **synthetic-geometry-v1** adds ten existing Pass 04 layouts with separate annotated geometry where applicable. These are regression fixtures, including variants of a shared puzzle, and are excluded from acceptance. The geometry assay projects authored cell centers into the photo and maps them back through the detected quadrilateral to the actual extracted bounds. Cell indexing is also checked independently. Without authored geometry, mapping is reported as unmeasured.

The separate **acceptance-v1** manifest currently contains zero assets. It is skipped until the required categories are present. Clean acceptance requires at least 100 real printed photographs, plus the separate quotas of 20 screenshots, 20 rotated photos, 20 perspective photos, 15 low contrast, 15 uneven lighting, 10 surrounding text, and 15 invalid or incomplete cases. Give each image one category for quota accounting. Record image provenance and rights, media type, an underlying puzzle-group identifier, and an independent ground-truth verification record. Expected boards are 81 row-major values, using 0 for an empty cell. Record the four upright photo corners in top-left, top-right, bottom-right, bottom-left order for valid cases. Keep all variants of a puzzle group in one split. Freeze the manifest before running acceptance. The runner rejects shared exact development boards and the known synthetic puzzle group. Review provenance and puzzle grouping as part of corpus verification.

Digit and blank denominators include all expected cells from positive images, even if detection, correction or segmentation fails. Negative images are tracked separately. Printed accuracy gives no credit for blanks. Blank accuracy credits only confirmed machine blanks; unresolved or absent predictions earn no credit. Exact boards require all entries and blank classifications to match before review. The report separates generated review boards, review burden and import eligibility. Human-reviewed accuracy is **unmeasured** and must be recorded separately without feeding edits into OCR statistics.

The runner records per-stage wall duration, median and p95 total duration, request and retry counts, and the process lifetime peak RSS when available. RSS includes the runner and prior allocations and is not per-board or device memory. Device profiling must measure repeated scans and memory recovery. Reset Detection now reuses the existing source thumbnail. Quarter-turns operate on the 900×900 corrected image instead of rerunning perspective verification and warping the original image. There is no measured speedup yet and no recognition threshold changed.

### Release comparison

| Metric | Historical baseline | Measured starting baseline | Pass 09 result | Target and status |
| --- | --- | --- | --- | --- |
| Printed digit accuracy, correct / wrong / missed counts | About 70% reported historically, unreproduced | Unverified | Unverified | ≥98% real clean photos, blocked |
| Blank accuracy and false foreground | Unverified | Unverified | Unverified | ≥99.5% real clean photos, blocked |
| Automatic detection | Unverified | Unverified | Unverified | ≥99% real clean photos, blocked |
| Perspective correction and geometric mapping | Unverified | Unverified | Unverified | Report separately, blocked |
| Correct cell indexing | Unverified | Unverified | Unverified on Apple runtime | 100%, blocked |
| Exact full boards | Unverified | Unverified | Unverified | Report independently, blocked |
| High-confidence errors and mean review burden | Unverified | Unverified | Unverified | Report counts and mean, blocked |
| Median and p95 latency | Unverified | Unverified | Unverified | Median <3 seconds on a documented physical iPhone, blocked |
| Peak RSS and repeated-scan memory | Unverified | Unverified | Unverified | Profile on device, blocked |
| Silent import | Unverified | Unverified | Import gate and explicit-confirmation tests exist, runtime unverified | 0%, blocked |

Use the per-image stage and quality records to investigate detection failure, incorrect perspective, cell boundary drift, remaining grid lines, missed and wrong digits, false blanks and foreground, similar glyph confusion, low contrast, environmental quality and confidence errors. A suppressed line is diagnostic evidence, not proof of an OCR failure.

No Apple Vision run was available locally for this pass. The verified Git commit and actual device model, OS and Xcode version must accompany any published benchmark results. See [device testing](SUDOKU_SCANNER_DEVICE_TESTING.md) for the capture and profiling matrix.
