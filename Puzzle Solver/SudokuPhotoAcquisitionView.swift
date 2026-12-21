#if DEBUG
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

@MainActor
struct SudokuPhotoAcquisitionDemo: View {
    let onCancel: () -> Void
    @State private var didConfirm = false
    @State private var imageToPrepare: SudokuScanImage?
    @State private var quality: SudokuImageQuality?
    @State private var processingError: String?

    var body: some View {
        NavigationStack {
            if didConfirm {
                AppScreenContainer(title: "Prepare photo", subtitle: "Check image quality before scanning the grid.") {
                    if let processingError {
                        Text(processingError).appParagraph()
                    } else if let quality {
                        if quality.issues.isEmpty {
                            Text("Photo is ready for grid detection.").appParagraph()
                        } else {
                            ForEach(quality.issues, id: \.self) { issue in
                                Text(issue.guidance).appParagraph()
                            }
                        }
                    } else {
                        ProgressView("Preparing photo…")
                    }
                    Button("Choose Another") { reset() }
                        .buttonStyle(AppPrimaryButtonStyle())
                    Button("Back", action: onCancel)
                        .buttonStyle(AppSecondaryButtonStyle())
                }
                .task { await preparePhoto() }
            } else {
                SudokuPhotoAcquisitionView(
                    onUsePhoto: { image in
                        imageToPrepare = image
                        didConfirm = true
                    },
                    onCancel: onCancel
                )
            }
        }
    }

    private func preparePhoto() async {
        guard let imageToPrepare else { return }
        do {
            let output = try await SudokuImagePreprocessing().prepare(imageToPrepare.image)
            try Task.checkCancellation()
            quality = output.quality
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            processingError = error.localizedDescription
        }
        self.imageToPrepare = nil
    }

    private func reset() {
        imageToPrepare = nil
        quality = nil
        processingError = nil
        didConfirm = false
    }

}
#endif
