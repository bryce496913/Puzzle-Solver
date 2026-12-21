# Sudoku Photo Scan 02 acquisition

Sudoku Photo Scan remains Coming Soon. Run the Debug app with the launch argument **-DebugSudokuPhotoAcquisition** to open the acquisition screen. In Xcode, add it under the scheme's Run arguments. Back returns to the normal app. Manual Entry opens the existing Sudoku input. The Release build has no acquisition code, launch route, or camera purpose string.

## Image handoff

The camera screen uses the native rear-camera still-photo picker. Its shutter, cancel, retake, flash, and focus controls are provided by iOS where the device supports them. The square guide is a noninteractive overlay. The acquisition model receives the original UIImage, including its raster dimensions and orientation. It performs no crop, resize, or pixel rotation.

The system Photos picker requests one image and uses its current representation. Images are loaded from the item provider and passed through native UIImage decoding, which supports JPEG, PNG, and HEIC on supported iOS versions. Screenshots and portrait and landscape images use the same input type. The full image is shown with aspect fit in the confirmation screen. Retake opens the camera, Choose Another opens Photos, and cancelling a replacement picker restores the previous preview. Use Photo consumes the confirmed image once and calls the scanner-facing completion. The Debug harness acknowledges that handoff without invoking recognition.

Outstanding provider loads are cancelled when replaced or dismissed. Request IDs discard callbacks and results from older operations, even when a source returns after cancellation. Images and previews are held in memory. The app does not upload, log, export, or automatically save photos. Photos may fetch a selected asset through Apple's system provider.

## Permissions

Only Debug has the camera purpose string, “Take a photo of a Sudoku grid for on-device puzzle entry.” The camera requests permission if the status is undetermined. Denied access shows Open Settings. Restricted access and camera unavailability, including Simulator, show a message and leave Photos and manual entry available. The system Photos picker needs no broad library permission. Cancelling either picker is silent. Loading and decoding failures show a recoverable message.

## Verification

Linux checks cover Swift syntax, Xcode project structure, source membership, and Debug/Release build settings. Xcode, XCTest, the simulator, and physical camera controls are unavailable here. Apple compilation, the built Debug purpose string, HEIC decoding on device, and picker behavior remain unverified.

On a host with Xcode 26 or later and an iPhone simulator, run the acquisition and permission tests using an available simulator UDID:

```sh
xcodebuild test \
  -project 'Puzzle Solver.xcodeproj' \
  -scheme 'Puzzle Solver' \
  -configuration Debug \
  -destination "platform=iOS Simulator,id=${PUZZLE_SIMULATOR_ID:?Set an available iPhone simulator UDID}" \
  -only-testing:'Puzzle SolverTests/SudokuPhotoAcquisitionTests' \
  -only-testing:'Puzzle SolverTests/ProductionPrivacyTests' \
  CODE_SIGNING_ALLOWED=NO
```

On an iPhone, check the first camera prompt, deny and reopen via Settings, and verify rear camera, shutter, guide placement, focus, and flash. Capture portrait and landscape photos, inspect orientation and full framing through both confirmation screens, and confirm that retake and cancellation release the old capture. Import JPEG, PNG screenshots, and HEIC from Photos. Verify replacement and dismissal during slow loading, then confirm that normal navigation still presents Photo Scan only as Coming Soon in both Debug and Release.
