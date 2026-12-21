#if DEBUG
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SudokuCameraPicker: UIViewControllerRepresentable {
    let complete: (SudokuImageSource?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(complete: complete) }

    func makeUIViewController(context: Context) -> UIViewController {
        // Camera availability can change between authorization and presentation.
        guard UIImagePickerController.isSourceTypeAvailable(.camera),
              UIImagePickerController.isCameraDeviceAvailable(.rear) else {
            let placeholder = UIViewController()
            DispatchQueue.main.async {
                complete(SudokuImageSource(origin: .camera) { throw SudokuAcquisitionIssue.cameraUnavailable })
            }
            return placeholder
        }
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraDevice = .rear
        picker.cameraCaptureMode = .photo
        picker.mediaTypes = [UTType.image.identifier]
        picker.allowsEditing = false
        picker.showsCameraControls = true
        picker.delegate = context.coordinator
        // UIKit owns the shutter, native retake, cancel, flash and tap to focus.
        // The overlay is decorative and lets touches reach the native controls.
        picker.cameraOverlayView = FramingGuide(frame: picker.view.bounds)
        return picker
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let complete: (SudokuImageSource?) -> Void

        init(complete: @escaping (SudokuImageSource?) -> Void) { self.complete = complete }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { complete(nil) }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            let original = info[.originalImage] as? UIImage
            complete(SudokuImageSource(origin: .camera) {
                guard let original else { throw SudokuAcquisitionIssue.invalidImage }
                return try SudokuScanImage(original)
            })
        }
    }

    private final class FramingGuide: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            autoresizingMask = [.flexibleWidth, .flexibleHeight]
            contentMode = .redraw
        }

        required init?(coder: NSCoder) { return nil }

        override func draw(_ rect: CGRect) {
            let side = min(bounds.width * 0.80, bounds.height * 0.50)
            guard side > 0 else { return }
            let square = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2,
                                width: side, height: side)
            let outline = UIBezierPath(roundedRect: square, cornerRadius: 8)
            UIColor.black.withAlphaComponent(0.65).setStroke()
            outline.lineWidth = 5
            outline.stroke()
            UIColor.white.setStroke()
            outline.lineWidth = 2
            outline.stroke()
        }
    }
}

struct SudokuPhotosPicker: UIViewControllerRepresentable {
    let complete: (SudokuImageSource?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(complete: complete) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let complete: (SudokuImageSource?) -> Void

        init(complete: @escaping (SudokuImageSource?) -> Void) { self.complete = complete }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let provider = results.first?.itemProvider else {
                complete(nil)
                return
            }
            complete(SudokuImageSource(origin: .photos) {
                let data = try await Self.loadImageData(from: provider)
                try Task.checkCancellation()
                return try SudokuScanImage(data: data)
            })
        }

        private static func loadImageData(from provider: NSItemProvider) async throws -> Data {
            guard let type = provider.registeredTypeIdentifiers.first(where: {
                UTType($0)?.conforms(to: .image) == true
            }) else { throw SudokuAcquisitionIssue.invalidImage }

            // Terminating iteration cancels the provider's work, including an
            // outstanding fetch from the user's system Photos library.
            let stream = AsyncThrowingStream<Data, Error> { continuation in
                let progress = provider.loadDataRepresentation(forTypeIdentifier: type) { data, error in
                    if let data {
                        continuation.yield(data)
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: error ?? SudokuAcquisitionIssue.photoLoadingFailed)
                    }
                }
                continuation.onTermination = { state in
                    if case .cancelled = state { progress.cancel() }
                }
            }
            for try await data in stream { return data }
            try Task.checkCancellation()
            throw SudokuAcquisitionIssue.photoLoadingFailed
        }
    }
}
#endif
