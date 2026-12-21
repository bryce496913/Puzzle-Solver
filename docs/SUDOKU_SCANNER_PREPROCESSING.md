# Sudoku Photo Scan 03 preprocessing

Sudoku Photo Scan remains Coming Soon. The Debug acquisition demo now prepares the confirmed camera or Photos image and shows actionable quality hints. The [Pass 04 Debug flow](SUDOKU_SCANNER_GRID_DETECTION.md) uses those images and hints for grid detection and crop adjustment. The XCTest benchmark connects the same service to the existing detector, perspective correction, segmenter, OCR, and review gate.

## Coordinate conventions

| Representation | Conversion |
| --- | --- |
| UIKit | UIImage.size is in points and is used only for display. Read CGImage.width and height for raster dimensions. UIImage(data:) supplies the decoded EXIF orientation through UIImage.imageOrientation. Create Core Image input from the raw CGImage and apply the explicitly mapped EXIF tag once, including all four mirrored cases. |
| Canonical raster and CGImage crops | Upright pixel edges, origin at the top left, X right and Y down. The pixel at row r and column c has its center at (c + 0.5, r + 0.5). An image edge may lie at width or height. |
| Core Image | Cartesian pixels with a lower-left origin. Translate input and post-orientation extents to zero. For an arbitrary extent and upright point (x, y), the Core Image point is (minX + x, maxY − y). |
| Vision | Normalized lower-left coordinates. Convert a point (u, v) to detection-raster pixels with (u × width, (1 − v) × height). Multiply each axis by the corresponding original-to-detection pixel dimension ratio before correcting perspective on the original-resolution digit graph. |

The longest detection edge defaults to 1200 pixels and never exceeds the original longest edge. Lanczos resampling preserves aspect ratio to the nearest whole pixel. Geometry uses the actual output width and height so rounding on the short side does not shift mapped grid edges.

## Processing stages and memory

- **Original** is a lazy, upright Core Image graph retaining the original source. The direct CIImage entry point accepts an explicit EXIF orientation and supports non-zero finite extents.
- **Detection** renders the small raster with grayscale, modest contrast, dark-scene exposure lift, local contrast, and mild sharpening.
- **Digits** retain original spatial resolution and use milder contrast and dark-scene exposure adjustment. This graph feeds perspective correction without an extra full-resolution CGImage render. Noise reduction, local contrast, Gaussian-neighborhood adaptive threshold blending, and sharpening are independently configurable per profile. Adaptive thresholding and noise reduction are off by default to protect thin digits until benchmark evidence supports enabling them.
- **Quality** samples the normalized luminance at up to 128 pixels on the long edge. Mean luminance flags underexposure, percentiles estimate contrast, the clipped fraction helps identify washed-out images, and Laplacian energy is a blur proxy. Bright-patch edges are a possible-glare heuristic. Native short-edge dimensions flag low resolution. These are advisory image-wide signals. A white page, fine strokes or uneven lighting can affect them. They do not reject a scan or measure the grid specifically.
- A reusable CIContext with intermediate caching disabled performs rendering off the main actor. Unused full-resolution variants are never materialized. Cancellation propagates to the worker and is checked before and between stages. A Core Image render already in progress can finish before cancellation is observed. The Debug demo releases the original after reporting quality and stores no photo.

## Benchmark comparison

Run the Xcode command in [the benchmark guide](SUDOKU_SCANNER_BENCHMARK.md) in Debug to get two reports. Both use the same 11 fixture cases, 278 expected digits, Vision OCR and scoring. The legacy test writes sudoku-scanner-baseline.json. The normalized test writes sudoku-scanner-normalized.json, including quality measurements. Compare detection misses, printed-digit accuracy, end-to-end accuracy, complete boards and processing time. Inspect clean-printed-large first to isolate the historical corner mapping mismatch, and compare thin print and low contrast crops before tuning the profiles.

**Measured accuracy and timing remain unverified on this Linux host.** The normalized path changes both geometry and filtering. A difference between the reports measures the combined preprocessing change.

## Tests

SudokuImagePreprocessingTests covers the eight UIImage orientations with asymmetric pixel markers, scale 1/2/3, translated Core Image extents, rounded resize dimensions, Vision-to-original and Core Image mapping, a clean fixture and its deterministic low-exposure derivative, adaptive stage bounds, and cancellation between assessment and detection rendering. On iOS, also test actual EXIF/HEIC files, thin print and glare from phone captures, and memory on a high-resolution camera input.
