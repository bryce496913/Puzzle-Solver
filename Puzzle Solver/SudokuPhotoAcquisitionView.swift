import SwiftUI
import UIKit

@MainActor
struct SudokuPhotoAcquisitionView: View {
    let onUsePhoto: (SudokuScanImage) -> Void
    let onCancel: () -> Void

    @Environment(\.openURL) private var openURL
    @StateObject private var acquisition = SudokuPhotoAcquisition()
    @State private var manualEntry = false

    var body: some View {
        AppScreenContainer(
            title: "Sudoku Photo Scan",
            subtitle: "Position the entire Sudoku grid inside the frame. Make sure all four corners are visible and avoid glare or heavy shadows."
        ) {
            if let preview = acquisition.preview {
                Image(uiImage: preview.input.image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 380)
                    .accessibilityLabel("Selected Sudoku photo")

                Button("Use Photo") {
                    if let image = acquisition.confirm() { onUsePhoto(image) }
                }
                .buttonStyle(AppPrimaryButtonStyle())
                .disabled(acquisition.isLoading || acquisition.isCheckingCamera)

                Button("Retake") { acquisition.openCamera() }
                    .buttonStyle(AppSecondaryButtonStyle())
                    .disabled(acquisition.isCheckingCamera)
                Button("Choose Another") { acquisition.openPhotos() }
                    .buttonStyle(AppSecondaryButtonStyle())
                Button("Cancel") { acquisition.cancel() }
                    .buttonStyle(AppSecondaryButtonStyle())
            } else {
                Button("Take Photo") { acquisition.openCamera() }
                    .buttonStyle(AppPrimaryButtonStyle())
                    .disabled(acquisition.isCheckingCamera)
                Button("Choose from Photos") { acquisition.openPhotos() }
                    .buttonStyle(AppSecondaryButtonStyle())
                #if DEBUG
                if SudokuScannerUITestImage.isEnabled {
                    Button("Choose Bundled Test Image") {
                        acquisition.openPhotos()
                        if let picker = acquisition.picker {
                            acquisition.finishPicker(picker.id, source: SudokuImageSource(origin: .photos) {
                                try SudokuScanImage(data: SudokuScannerUITestImage.data())
                            })
                        }
                    }
                    .buttonStyle(AppSecondaryButtonStyle())
                    .accessibilityIdentifier("scanner-test-image")
                }
                #endif
                Button("Manual Entry") {
                    acquisition.cancel()
                    manualEntry = true
                }
                .buttonStyle(AppSecondaryButtonStyle())
            }
            if acquisition.isLoading {
                ProgressView("Loading photo…")
            } else if acquisition.isCheckingCamera {
                ProgressView("Checking camera access…")
            }
        }
        .navigationDestination(isPresented: $manualEntry) { SudokuInputView() }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(acquisition.preview == nil ? "Cancel" : "Back") {
                    acquisition.cancel()
                    onCancel()
                }
            }
        }
        .fullScreenCover(item: picker(for: .camera)) { request in
            SudokuCameraPicker { source in acquisition.finishPicker(request.id, source: source) }
                .ignoresSafeArea()
        }
        .sheet(item: picker(for: .photos)) { request in
            SudokuPhotosPicker { source in acquisition.finishPicker(request.id, source: source) }
        }
        .alert(item: $acquisition.issue) { issue in
            if issue == .cameraDenied {
                return Alert(
                    title: Text("Camera access"),
                    message: Text(issue.message),
                    primaryButton: .default(Text("Open Settings")) {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    },
                    secondaryButton: .cancel()
                )
            }
            return Alert(title: Text("Sudoku Photo Scan"), message: Text(issue.message),
                         dismissButton: .default(Text("OK")))
        }
        .onDisappear {
            // Full-screen camera presentation may temporarily hide the landing
            // view. Its own delegate or presentation dismissal handles that case.
            if acquisition.picker == nil { acquisition.cancel() }
        }
    }

    private func picker(for origin: SudokuImageOrigin) -> Binding<SudokuPhotoAcquisition.Picker?> {
        Binding {
            guard acquisition.picker?.origin == origin else { return nil }
            return acquisition.picker
        } set: { picker in
            if picker == nil, let current = acquisition.picker, current.origin == origin {
                acquisition.finishPicker(current.id, source: nil)
            }
        }
    }
}

#if DEBUG
@MainActor
struct SudokuPhotoAcquisitionDemo: View {
    let onCancel: () -> Void

    var body: some View {
        NavigationStack { SudokuPhotoScannerFlow(onCancel: onCancel) }
    }
}

#endif

@MainActor
struct SudokuPhotoScannerDestination: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SudokuPhotoScannerFlow { dismiss() }
    }
}

@MainActor
private struct SudokuPhotoScannerFlow: View {
    let onCancel: () -> Void
    @State private var confirmedImage: SudokuScanImage?

    var body: some View {
        Group {
            if let confirmedImage {
                SudokuGridAdjustmentView(
                    input: confirmedImage,
                    chooseAnother: { self.confirmedImage = nil },
                    onCancel: onCancel
                )
            } else {
                SudokuPhotoAcquisitionView(
                    onUsePhoto: { confirmedImage = $0 },
                    onCancel: onCancel
                )
            }
        }
    }
}
