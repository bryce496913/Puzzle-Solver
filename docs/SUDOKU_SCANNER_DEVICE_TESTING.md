# Sudoku scanner physical-device validation

Status for every row: **not run**. This task runs on Linux and has no physical iPhone. Use the Debug launch argument **-DebugSudokuPhotoAcquisition**. Record commit, corpus version, iPhone model, iOS version, Xcode version, Vision revision, thermal state and whether the run is cold or warm. Use an older supported iPhone, a standard current iPhone, and a large current iPhone. Choose one documented representative model for the under-three-second median target.

| Check | Older supported | Standard current | Large current | What to record |
| --- | --- | --- | --- | --- |
| Camera, printed paper and different fonts/densities | Not run | Not run | Not run | Auto detection, exact crop and digit metrics |
| Photo Library and screenshots | Not run | Not run | Not run | Metadata orientation, image loading and digit metrics |
| Angled views, small and large distances | Not run | Not run | Not run | Rectification, cell mapping and rejected boards |
| Glare, shadows, low contrast and colored paper | Not run | Not run | Not run | Failure stage, review flags and recoverability |
| Denied/restricted camera permission | Not run | Not run | Not run | Prompt, Settings recovery and Photos fallback |
| Repeated scans and rotating or adjusting crops | Not run | Not run | Not run | 20 sequential scans, resident memory trend and releases |
| Backgrounding, cancelling and replacing input | Not run | Not run | Not run | Cancellation latency and absence of stale results |
| Review, explicit import and manual recovery | Not run | Not run | Not run | Corrections, gating, user confirmation and editable draft |

Time from decoded image input to assembled review without human dwell. Report median and p95, warm and cold separately. Use Instruments Allocations and Time Profiler to inspect full-resolution copies, render passes, CIContext reuse, Vision request count, main-thread activity and peak memory. Record RSS before the sequence, after each scan and after letting the app settle. Capture automatic metrics before manual edits. If also measuring human review, attach a separate reviewed-board score and count corrections without crediting them to OCR. Do not use private photographs as repository assets. Keep photographed puzzle groups, including all transformed variants, in one split.
