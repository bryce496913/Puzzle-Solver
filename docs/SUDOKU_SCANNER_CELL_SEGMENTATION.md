# Sudoku Photo Scan 05 cell segmentation and digit isolation

Sudoku Photo Scan stays Coming Soon. In the Debug flow, confirm the crop, rotate it if needed, and select **Extract Cells**. The flow reports how many cells are likely blank or uncertain. The extracted cells feed the [Pass 06 Debug recognition and review flow](SUDOKU_SCANNER_VISION_OCR.md). The legacy scanner benchmark remains available for comparison in later passes.

## Segmentation strategy

1. Read the upright 900 × 900 board in grayscale. Search around each expected boundary for a sustained line across the orthogonal axis. Measure the contiguous ink band around the winning line instead of assuming fixed width.
2. Recover one or two sparse missing boundaries from neighboring lines when at least eight per axis are observed. With six or seven strong boundaries, use equal spacing only for missing lines and only if both outer lines are observed and all observed positions are near the regular grid. Reject bad spacing, empty interiors, and images without sufficient grid evidence.
3. Record the original rectangle between adjacent boundary centers. Remove the measured facing ink bands from the interior, with no extra fixed margin. Suppress residual long, thin components at the extreme edges. Keep a narrow interior stroke or one near an edge when it lacks the extent of a grid line.
4. Estimate foreground from the difference between a pixel and its local background using an integral image. Group pixels using eight-connected components. Ignore sparse one- to three-pixel specks and preserve the union of retained nearby fragments. Keep weak or competing content as uncertain. If sufficiently dense weak evidence has no retained component, keep the interior image for review.
5. Center the isolated content into a white 64 × 64 image using one scale for both axes. The longest foreground dimension is 48 pixels with padding on its long axis. The result is a preliminary image and content class without digit labels or Sudoku inference.

A successful result contains exactly 81 records, indexed top-to-bottom and left-to-right by row × 9 + column. It carries original bounds, processed image, foreground ratio, central ink density, largest and retained component counts, removed-line pixel count, distance of retained content from the boundary, and optional interior and foreground bounds. Processing runs off the main actor and checks cancellation between grid bands and cells. Only test fixtures are persisted as diagnostics.

## Fixtures and benchmark

The tests use three independently drawn 900 × 900 boards with authored rows, columns and digit positions. They cover uneven sizes, thick 3×3 lines and outer borders, first and last cells, a narrow digit near the left grid band, off-center print, a faint digit, isolated noise, a disconnected stroke and coherent weak content. A separate test erases three lines to verify the controlled fallback and checks that an empty raster is rejected.

| Linux reference replay | Expected blanks | Likely blank | Blank marked digit | Blank marked uncertain | Printed cells marked likely digit |
| --- | ---: | ---: | ---: | ---: | ---: |
| Clean regular | 70 | 70 | 0 | 0 | 11 / 11 |
| Clean uneven | 70 | 70 | 0 | 0 | 11 / 11 |
| Low contrast and noise | 70 | 69 | 0 | 1 | 11 / 11 |

The independent Python/NumPy replay of the projection and component rules checked all 243 fixture cells and produced **140/140 clean blanks (100%)** against the 99.5% target on this small synthetic set. It did not run the Swift, Core Graphics or XCTest path. iOS data-path accuracy, timing and real-photo generalization remain unverified.

Run **SudokuCellSegmentationTests** in Debug on an iPhone simulator. The JSON attachment sudoku-cell-segmentation.json includes per-fixture time, strict blank accuracy, false blank and false digit counts, uncertain counts, and per-cell measurements. Attachments show the source board, boundaries, bounding boxes, content classifications and original/processed contact sheets. Gray means likely blank, green likely digit and orange uncertain. A blank marked uncertain counts against blank accuracy.

## Failure modes to inspect

- A grid line touching a digit can remove part of that digit with the measured border. The original rectangle and optional diagnostics retain the location for review.
- Broken or irregular boundaries beyond the recovery limits require crop adjustment. Large perspective errors can shift lines outside the search window.
- Stains, pencil marks and glare edges can become competing components. The classifier preserves measurable weak content, but very faint marks below the local threshold can still be missed.
- The fixtures verify isolation and indexing. They do not measure recognition of narrow digits or grid lines by OCR.
