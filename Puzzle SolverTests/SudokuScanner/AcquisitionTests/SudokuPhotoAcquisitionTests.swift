#if DEBUG
import AVFoundation
import UIKit
import XCTest
@testable import Puzzle_Solver

final class SudokuPhotoAcquisitionTests: XCTestCase {
    @MainActor
    func testSelectsPNGAndConfirmsOnlyOnce() async throws {
        let acquisition = SudokuPhotoAcquisition()
        let data = try XCTUnwrap(makeImage().pngData())
        acquisition.openPhotos()
        let request = try XCTUnwrap(acquisition.picker)
        let work = try XCTUnwrap(acquisition.finishPicker(request.id, source: SudokuImageSource(origin: .photos) {
            try SudokuScanImage(data: data)
        }))
        await work.value

        XCTAssertEqual(acquisition.preview?.origin, .photos)
        XCTAssertEqual(acquisition.preview?.input.image.cgImage?.width, 24)
        XCTAssertFalse(acquisition.isLoading)
        XCTAssertNotNil(acquisition.confirm())
        XCTAssertNil(acquisition.confirm())
    }

    @MainActor
    func testCameraResultPreservesFullRasterAndOrientation() async throws {
        let acquisition = SudokuPhotoAcquisition(cameraAccess: camera(status: .authorized))
        await acquisition.openCamera().value
        let request = try XCTUnwrap(acquisition.picker)
        XCTAssertEqual(request.origin, .camera)
        let raster = try XCTUnwrap(makeImage().cgImage)
        let rotated = UIImage(cgImage: raster, scale: 1, orientation: .right)
        let work = try XCTUnwrap(acquisition.finishPicker(request.id, source: SudokuImageSource(origin: .camera) {
            try SudokuScanImage(rotated)
        }))
        await work.value

        XCTAssertEqual(acquisition.preview?.origin, .camera)
        let image = try XCTUnwrap(acquisition.confirm()?.image)
        XCTAssertTrue(image === rotated)
        XCTAssertEqual(image.cgImage?.width, 24)
        XCTAssertEqual(image.cgImage?.height, 16)
        XCTAssertEqual(image.imageOrientation, .right)
    }

    @MainActor
    func testPermissionDenialAndRestrictionDoNotOpenCamera() async {
        let cases: [(AVAuthorizationStatus, SudokuAcquisitionIssue)] = [
            (.denied, .cameraDenied), (.restricted, .cameraRestricted)
        ]
        for (status, issue) in cases {
            let acquisition = SudokuPhotoAcquisition(cameraAccess: camera(status: status))
            await acquisition.openCamera().value
            XCTAssertNil(acquisition.picker)
            XCTAssertEqual(acquisition.issue, issue)
            XCTAssertFalse(acquisition.isCheckingCamera)
        }
    }

    @MainActor
    func testUnavailableCameraDoesNotAskForPermission() async {
        let access = SudokuCameraAccess(isAvailable: { false }, status: {
            XCTFail("Camera permission should not be checked without a camera")
            return .notDetermined
        }, request: {
            XCTFail("Camera permission should not be requested without a camera")
            return false
        })
        let acquisition = SudokuPhotoAcquisition(cameraAccess: access)
        await acquisition.openCamera().value
        XCTAssertEqual(acquisition.issue, .cameraUnavailable)
        XCTAssertNil(acquisition.picker)
    }

    @MainActor
    func testFirstPermissionRequestHonorsSystemChoice() async {
        for granted in [true, false] {
            var requests = 0
            let access = SudokuCameraAccess(isAvailable: { true }, status: { .notDetermined }, request: {
                requests += 1
                return granted
            })
            let acquisition = SudokuPhotoAcquisition(cameraAccess: access)
            await acquisition.openCamera().value
            XCTAssertEqual(requests, 1)
            XCTAssertEqual(acquisition.picker?.origin, granted ? .camera : nil)
            XCTAssertEqual(acquisition.issue, granted ? nil : .cameraDenied)
        }
    }

    @MainActor
    func testCancellingPickerKeepsPreviousPreviewAndIgnoresLateCallback() async throws {
        let acquisition = SudokuPhotoAcquisition()
        let previous = try SudokuScanImage(makeImage())
        await select(previous, on: acquisition)
        acquisition.openPhotos()
        let cancelled = try XCTUnwrap(acquisition.picker)
        XCTAssertNil(acquisition.finishPicker(cancelled.id, source: nil))
        XCTAssertNil(acquisition.finishPicker(cancelled.id, source: SudokuImageSource(origin: .photos) {
            XCTFail("A cancelled picker must not load an image")
            return previous
        }))

        XCTAssertTrue(acquisition.preview?.input.image === previous.image)
        XCTAssertNil(acquisition.picker)
        XCTAssertNil(acquisition.issue)
    }

    @MainActor
    func testInvalidImageDataReturnsRecoverableIssue() async throws {
        let acquisition = SudokuPhotoAcquisition()
        acquisition.openPhotos()
        let request = try XCTUnwrap(acquisition.picker)
        let work = try XCTUnwrap(acquisition.finishPicker(request.id, source: SudokuImageSource(origin: .photos) {
            try SudokuScanImage(data: Data([0, 1, 2]))
        }))
        await work.value

        XCTAssertEqual(acquisition.issue, .invalidImage)
        XCTAssertNil(acquisition.preview)
        XCTAssertFalse(acquisition.isLoading)
    }

    @MainActor
    func testReplacementCancelsOldLoaderAndKeepsNewestImage() async throws {
        let acquisition = SudokuPhotoAcquisition()
        let previous = try SudokuScanImage(makeImage())
        await select(previous, on: acquisition)

        let deferred = DeferredImage()
        acquisition.openPhotos()
        let request = try XCTUnwrap(acquisition.picker)
        let obsolete = try XCTUnwrap(acquisition.finishPicker(request.id, source: SudokuImageSource(origin: .photos) {
            await deferred.load()
        }))
        await deferred.waitUntilLoading()
        XCTAssertNil(acquisition.confirm())

        let jpeg = try XCTUnwrap(makeImage().jpegData(compressionQuality: 0.9))
        let newest = try SudokuScanImage(data: jpeg)
        await select(newest, on: acquisition)
        deferred.finish(previous)
        await obsolete.value

        XCTAssertTrue(deferred.wasCancelled)
        XCTAssertTrue(acquisition.preview?.input.image === newest.image)
        XCTAssertNil(acquisition.issue)
    }

    @MainActor
    func testDismissalCancelsLoaderAndDiscardsLateImage() async throws {
        let acquisition = SudokuPhotoAcquisition()
        let deferred = DeferredImage()
        acquisition.openPhotos()
        let request = try XCTUnwrap(acquisition.picker)
        let work = try XCTUnwrap(acquisition.finishPicker(request.id, source: SudokuImageSource(origin: .photos) {
            await deferred.load()
        }))
        await deferred.waitUntilLoading()

        acquisition.cancel()
        deferred.finish(try SudokuScanImage(makeImage()))
        await work.value

        XCTAssertTrue(deferred.wasCancelled)
        XCTAssertNil(acquisition.preview)
        XCTAssertNil(acquisition.picker)
        XCTAssertNil(acquisition.issue)
        XCTAssertFalse(acquisition.isLoading)
    }

    @MainActor
    private func select(_ image: SudokuScanImage, on acquisition: SudokuPhotoAcquisition) async {
        acquisition.openPhotos()
        guard let picker = acquisition.picker,
              let work = acquisition.finishPicker(picker.id, source: SudokuImageSource(origin: .photos, load: { image }))
        else { return XCTFail("Could not start loading selected photo") }
        await work.value
    }

    private func camera(status: AVAuthorizationStatus) -> SudokuCameraAccess {
        SudokuCameraAccess(isAvailable: { true }, status: { status }, request: {
            XCTFail("An existing permission decision must be honored")
            return false
        })
    }

    @MainActor
    private func makeImage() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 24, height: 16), format: format).image { context in
            context.cgContext.setFillColor(UIColor.black.cgColor)
            context.cgContext.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        }
    }

    @MainActor
    private final class DeferredImage {
        private var waiter: CheckedContinuation<Void, Never>?
        private var result: CheckedContinuation<SudokuScanImage, Never>?
        private(set) var wasCancelled = false

        func load() async -> SudokuScanImage {
            let image = await withCheckedContinuation { continuation in
                result = continuation
                waiter?.resume()
                waiter = nil
            }
            wasCancelled = Task.isCancelled
            return image
        }

        func waitUntilLoading() async {
            if result != nil { return }
            await withCheckedContinuation { waiter = $0 }
        }

        func finish(_ image: SudokuScanImage) {
            result?.resume(returning: image)
            result = nil
        }
    }
}
#endif
