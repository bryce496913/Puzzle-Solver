# Sudoku Photo Scan 04 grid detection and perspective correction

Sudoku Photo Scan stays Coming Soon. Launch the Debug acquisition flow with **-DebugSudokuPhotoAcquisition**, select a photo, and tap Use Photo. The 900×900 board preview feeds the [Pass 05 cell extraction flow](SUDOKU_SCANNER_CELL_SEGMENTATION.md). The existing OCR and historical benchmarks are retained.

## Candidate verification

The previous detector ranked rectangles primarily on Vision confidence, squareness, and area. It could choose a page border and had no test for internal Sudoku structure. The new Debug detector asks Vision for up to 24 quadrilaterals with a permissive 0.25 short-to-long aspect ratio and 45° quadrature tolerance. Candidate corners must form a convex, nondegenerate, in-bounds quadrilateral. Area and original geometry contribute to ranking without requiring an approximately square photograph.

Each candidate gets a 270×270 provisional warp on the detection raster. Row and column projections look for local dark line support near ten regularly spaced boundaries. Sampling across each line tolerates gaps, and comparing it with nearby pixels retains thin lines and thick 3×3 separators. A candidate needs at least seven of eight interior boundaries and at least one outer boundary on each axis, with plausible spacing. Automatic acceptance also requires at least nine total boundaries on each axis and adequate weighted confidence. Structure dominates the score, with smaller contributions from Vision's observation confidence, quadrilateral geometry and area. Vision supplies confidence for the observation as a whole rather than individual corners.

Near-duplicate outlines are consolidated. Multiple distinct, similarly scored boards require user selection. Weak, incomplete, blurred and missing grids remain manual or retake outcomes. Decorative rectangles without Sudoku-like boundaries are rejected. Other visibly similar 9×9 grids can pass structural verification. The detector does not infer puzzle identity from digits.

## Correction and manual recovery

Vision coordinates map through the reduced raster into the upright original pixel raster. The perspective corrector passes named top-left, top-right, bottom-left and bottom-right points to Core Image in its lower-left coordinate system. It zeroes the corrected extent and renders a 900×900 square from the full-resolution digit graph. The original normalized image remains available while editing.

The adjustment screen displays a source thumbnail, four draggable handles, a quadrilateral outline and outside dimming. Aspect-fit padding is removed when mapping drags back to source pixels. Invalid, crossed, tiny and out-of-order outlines cannot be confirmed. Reset Detection restores automatic suggestions. Retake or Choose Another returns to acquisition. Confirm Crop verifies the grid structure again, including on manual edits, before exposing the corrected preview. Rotate 90° clockwise applies a quarter-turn to the corrected board in pixel space. No OCR runs from this screen.

Vision and Core Image rendering run off the main actor. The reusable CIContext disables intermediate caching. Candidate verification uses one bounded probe at a time. The source stays in memory for edits and is released when leaving the flow. A render or Vision request already in progress may finish before cancellation is observed.

## Benchmark and verification

The 11 repository-generated fixtures include straight print, slight and quarter-turn rotation, perspective from left, right and above, surrounding text, a larger page border, two grids, a cropped grid, and a decorative rectangle. The manifest records independently authored corners in clockwise perimeter order. An asymmetric colored marker checks where a known board coordinate lands after correction and quarter-turn rotation.

Run the Debug unit test **SudokuGridDetectionTests** on an iPhone simulator. Its sudoku-grid-detection.json attachment reports correctly matched and rectified automatic results divided by eight single-grid synthetic positives. Ambiguity and false acceptances are distinct. Manual fallback attempts use authored corners and report separately, including both boards in the two-grid fixture. This validates crop recovery and does not measure how accurately a person places the handles.

Static Swift and project checks and an independent Pillow fixture/warp check passed on Linux. Apple Vision, Core Image rendering and XCTest results for this pass remain unverified. The **99% automatic detection target** remains unmeasured on representative clean printed photos. Test on real photos with glare, shadows, severe perspective, small grids, and partial edges before drawing conclusions from the synthetic fixture scores.
