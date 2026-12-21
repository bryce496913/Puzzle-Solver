#if DEBUG
import AVFoundation
import SwiftUI
import UIKit

/// The detector receives the original raster and its orientation through this
/// input. The preview and framing guide never transform the scanner input.
struct SudokuScanImage {
    let image: UIImage

    init(_ image: UIImage) throws {
        guard image.cgImage != nil else { throw SudokuAcquisitionIssue.invalidImage }
        self.image = image
    }

    init(data: Data) throws {
        guard let image = UIImage(data: data) else { throw SudokuAcquisitionIssue.invalidImage }
        try self.init(image)
    }
}

enum SudokuImageOrigin: Equatable {
    case camera, photos
}

struct SudokuImageSource {
    let origin: SudokuImageOrigin
    let load: @MainActor () async throws -> SudokuScanImage
}

enum SudokuAcquisitionIssue: Error, Identifiable, Equatable {
    case cameraUnavailable, cameraDenied, cameraRestricted, invalidImage, photoLoadingFailed

    var id: Self { self }

    var message: String {
        switch self {
        case .cameraUnavailable: return "A rear camera is unavailable. Choose an image from Photos or enter the puzzle manually."
        case .cameraDenied: return "Allow camera access in Settings to take a Sudoku photo. You can still choose from Photos."
        case .cameraRestricted: return "Camera access is restricted on this device. Choose from Photos or enter the puzzle manually."
        case .invalidImage: return "This image couldn’t be opened. Try another photo or retake it."
        case .photoLoadingFailed: return "The selected photo couldn’t be loaded. Try choosing it again."
        }
    }
}

struct SudokuCameraAccess {
    let isAvailable: @MainActor () -> Bool
    let status: @MainActor () -> AVAuthorizationStatus
    let request: @MainActor () async -> Bool

    static let system = Self(
        isAvailable: {
            UIImagePickerController.isSourceTypeAvailable(.camera)
                && UIImagePickerController.isCameraDeviceAvailable(.rear)
        },
        status: { AVCaptureDevice.authorizationStatus(for: .video) },
        request: { await AVCaptureDevice.requestAccess(for: .video) }
    )

    @MainActor
    func issue() async -> SudokuAcquisitionIssue? {
        guard isAvailable() else { return .cameraUnavailable }
        switch status() {
        case .authorized: return nil
        case .notDetermined:
            if await request() { return nil }
            return status() == .restricted ? .cameraRestricted : .cameraDenied
        case .denied: return .cameraDenied
        case .restricted: return .cameraRestricted
        @unknown default: return .cameraRestricted
        }
    }
}

@MainActor
final class SudokuPhotoAcquisition: ObservableObject {
    struct Picker: Identifiable {
        let id = UUID()
        let origin: SudokuImageOrigin
    }

    struct Preview {
        let input: SudokuScanImage
        let origin: SudokuImageOrigin
    }

    @Published private(set) var picker: Picker?
    @Published private(set) var preview: Preview?
    @Published private(set) var isLoading = false
    @Published private(set) var isCheckingCamera = false
    @Published var issue: SudokuAcquisitionIssue?

    private let cameraAccess: SudokuCameraAccess
    private var work: Task<Void, Never>?
    private var requestID = UUID()

    init(cameraAccess: SudokuCameraAccess = .system) {
        self.cameraAccess = cameraAccess
    }

    deinit { work?.cancel() }

    @discardableResult
    func openCamera() -> Task<Void, Never> {
        resetRequest()
        let id = requestID
        isCheckingCamera = true
        let task = Task { [weak self, cameraAccess] in
            let issue = await cameraAccess.issue()
            guard let self, self.isCurrent(id) else { return }
            self.isCheckingCamera = false
            self.work = nil
            if let issue {
                self.issue = issue
            } else {
                self.picker = Picker(origin: .camera)
            }
        }
        work = task
        return task
    }

    func openPhotos() {
        resetRequest()
        picker = Picker(origin: .photos)
    }

    @discardableResult
    func finishPicker(_ id: UUID, source: SudokuImageSource?) -> Task<Void, Never>? {
        guard let picker, picker.id == id else { return nil }
        guard let source else {
            resetRequest()
            return nil
        }
        guard source.origin == picker.origin else { return nil }
        resetRequest()
        let request = requestID
        isLoading = true
        let task = Task { [weak self] in
            do {
                try Task.checkCancellation()
                let input = try await source.load()
                guard let self, self.isCurrent(request) else { return }
                self.preview = Preview(input: input, origin: source.origin)
            } catch is CancellationError {
                // Cancellation is silent.
            } catch {
                guard let self, self.isCurrent(request) else { return }
                self.issue = error as? SudokuAcquisitionIssue ?? .photoLoadingFailed
            }
            guard let self, self.isCurrent(request) else { return }
            self.isLoading = false
            self.work = nil
        }
        work = task
        return task
    }

    func cancel() {
        resetRequest()
        preview = nil
    }

    func confirm() -> SudokuScanImage? {
        guard !isLoading, !isCheckingCamera, picker == nil, let input = preview?.input else { return nil }
        preview = nil
        return input
    }

    private func resetRequest() {
        requestID = UUID()
        work?.cancel()
        work = nil
        picker = nil
        issue = nil
        isLoading = false
        isCheckingCamera = false
    }

    private func isCurrent(_ id: UUID) -> Bool {
        requestID == id && !Task.isCancelled
    }
}
#endif
