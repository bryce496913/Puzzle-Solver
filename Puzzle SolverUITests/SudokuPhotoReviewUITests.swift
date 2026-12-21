import XCTest

final class SudokuPhotoReviewUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testSelectCompareAndCorrectLowConfidenceDigitThenUndo() {
        let app = launchReview()
        select(1, 3, in: app)
        XCTAssertTrue(app.buttons["review-cell-1-3"].label.contains("detected 3"))
        attachScreenshot("Recognized review grid")

        tap(app.buttons["review-source-toggle"], in: app, direction: .up)
        let source = app.descendants(matching: .any)["review-source-board"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 3))
        XCTAssertTrue(source.label.contains("row 1, column 3"))
        attachScreenshot("Straightened source comparison")

        tap(app.buttons["review-source-toggle"], in: app, direction: .up)
        XCTAssertTrue(app.buttons["review-cell-1-3"].isSelected)
        tap(app.buttons["sudoku-key-5"], in: app, direction: .down)
        XCTAssertTrue(app.staticTexts["review-cell-status"].label.contains("Current: 5"))
        XCTAssertTrue(app.staticTexts["Originally detected: 3"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["review-cell-image"].firstMatch.exists)

        tap(app.buttons["review-undo"], in: app, direction: .down)
        XCTAssertTrue(app.staticTexts["review-cell-status"].label.contains("Current: 3"))
        XCTAssertTrue(app.staticTexts["review-cell-status"].label.contains("Check digit"))
    }

    func testClearAndConfirmBlank() {
        let app = launchReview()
        select(2, 1, in: app)
        tap(app.buttons["sudoku-delete"], in: app, direction: .down)
        XCTAssertTrue(app.staticTexts["review-cell-status"].label.contains("Cleared"))
        tap(app.buttons["review-confirm-blank"], in: app, direction: .down)
        XCTAssertTrue(app.staticTexts["review-cell-status"].label.contains("Confirmed blank"))
        XCTAssertTrue(app.staticTexts["Originally detected: 7"].exists)
        tap(app.buttons["review-undo"], in: app, direction: .down)
        XCTAssertTrue(app.staticTexts["review-cell-status"].label.contains("Cleared"))
    }

    func testPrioritizesIssuesAndRequiresExplicitImport() {
        let app = launchReview()
        let importButton = app.buttons["review-import"]
        XCTAssertTrue(importButton.exists)
        XCTAssertFalse(importButton.isEnabled)

        tap(app.buttons["review-next-issue"], in: app, direction: .down)
        XCTAssertEqual(app.staticTexts["review-selection"].label, "Row 1, column 2")
        tap(app.buttons["sudoku-key-1"], in: app, direction: .down)
        XCTAssertFalse(app.buttons["review-cell-1-1"].label.contains("Duplicate digit"))
        XCTAssertFalse(importButton.isEnabled)

        tap(app.buttons["review-next-issue"], in: app, direction: .up)
        XCTAssertEqual(app.staticTexts["review-selection"].label, "Row 2, column 3")
        tap(app.buttons["sudoku-key-6"], in: app, direction: .down)
        tap(app.buttons["review-next-issue"], in: app, direction: .up)
        XCTAssertEqual(app.staticTexts["review-selection"].label, "Row 1, column 3")
        tap(app.buttons["sudoku-key-5"], in: app, direction: .down)
        tap(app.buttons["review-next-issue"], in: app, direction: .up)
        XCTAssertEqual(app.staticTexts["review-selection"].label, "Row 3, column 2")
        tap(app.buttons["review-confirm-digit"], in: app, direction: .down)
        XCTAssertTrue(importButton.isEnabled)
        XCTAssertFalse(app.otherElements["sudoku-manual-input"].exists)

        tap(importButton, in: app, direction: .down)
        let confirmation = app.alerts["Import reviewed puzzle?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        confirmation.buttons["Cancel"].tap()
        XCTAssertFalse(app.otherElements["sudoku-manual-input"].exists)
        tap(importButton, in: app, direction: .down)
        confirmation.buttons["Import"].tap()

        XCTAssertTrue(app.otherElements["sudoku-manual-input"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["sudoku-cell-1-2"].label.contains("value 1"))
        XCTAssertTrue(app.buttons["sudoku-cell-2-3"].label.contains("value 6"))
        XCTAssertTrue(app.buttons["Solve Sudoku"].exists)
        XCTAssertFalse(app.navigationBars["Sudoku Result"].exists)

        XCTAssertTrue(app.staticTexts["imported-sudoku-clue-advisory"].exists)
        tap(app.buttons["sudoku-cell-1-4"], in: app, direction: .up)
        tap(app.buttons["sudoku-key-2"], in: app, direction: .down)
        XCTAssertTrue(app.buttons["sudoku-cell-1-4"].label.contains("value 2"))
        tap(app.buttons["Solve Sudoku"], in: app, direction: .down)
        XCTAssertTrue(app.navigationBars["Sudoku Result"].waitForExistence(timeout: 5))
        let returnButton = app.buttons["sudoku-return-to-import"]
        XCTAssertTrue(returnButton.waitForExistence(timeout: 8))
        tap(returnButton, in: app, direction: .down)
        XCTAssertTrue(app.buttons["sudoku-cell-1-4"].label.contains("value 2"))

        tap(app.buttons["Reset"], in: app, direction: .down)
        XCTAssertTrue(app.buttons["sudoku-cell-1-4"].label.contains("empty"))
        XCTAssertFalse(app.buttons["Solve Sudoku"].isEnabled)
        app.navigationBars["Sudoku"].buttons.firstMatch.tap()
        tap(app.buttons["review-import"], in: app, direction: .down)
        app.alerts["Import reviewed puzzle?"].buttons["Import"].tap()
        XCTAssertTrue(app.otherElements["sudoku-manual-input"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["sudoku-cell-1-2"].label.contains("empty"))
    }

    func testRescanReturnsToAcquisitionWithoutImporting() {
        let app = launchReview()
        tap(app.buttons["review-rescan"], in: app, direction: .down)
        XCTAssertTrue(app.buttons["Take Photo"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.otherElements["sudoku-manual-input"].exists)
    }

    func testBundledImageUsesActualScannerThroughSolveAndReturnsToLogicMenu() {
        let app = launchScannerFromLogic()
        tap(app.buttons["scanner-test-image"], in: app, direction: .down)
        let usePhoto = app.buttons["Use Photo"]
        XCTAssertTrue(usePhoto.waitForExistence(timeout: 8))
        tap(usePhoto, in: app, direction: .up)
        let crop = app.buttons["Confirm Crop"]
        XCTAssertTrue(crop.waitForExistence(timeout: 12))
        tap(crop, in: app, direction: .down)
        let extract = app.buttons["Extract Cells"]
        XCTAssertTrue(extract.waitForExistence(timeout: 15))
        tap(extract, in: app, direction: .down)
        let read = app.buttons["Read Digits"]
        XCTAssertTrue(read.waitForExistence(timeout: 15))
        tap(read, in: app, direction: .down)
        XCTAssertTrue(app.navigationBars["Review Puzzle"].waitForExistence(timeout: 90))
        XCTAssertTrue(app.buttons["review-cell-1-1"].exists)

        let expected = [
            "530070000", "600195000", "098000060", "800060003", "400803001",
            "700020006", "060000280", "000419005", "000080079"
        ].flatMap { $0.compactMap(\.wholeNumberValue) }
        var recognizedPrinted = 0
        for index in expected.indices {
            let value = expected[index]
            let cell = app.buttons["review-cell-\(index / 9 + 1)-\(index % 9 + 1)"]
            if value > 0 && cell.label.contains("detected \(value)") { recognizedPrinted += 1 }
        }
        XCTAssertGreaterThan(recognizedPrinted, 0, "The test must observe actual Vision output before correcting")

        // UI integration verifies the reviewed board independently of OCR
        // accuracy. The end-to-end benchmark scores before any edits.
        for index in expected.indices {
            let value = expected[index]
            let cell = app.buttons["review-cell-\(index / 9 + 1)-\(index % 9 + 1)"]
            let current = cell.label
            let matched = value > 0 ? current.contains("detected \(value)") : current.contains("no digit")
            if index != 0 && matched && !current.contains("needs review") { continue }

            tap(cell, in: app, direction: .up)
            if value == 0 {
                if !current.contains("no digit") { tap(app.buttons["sudoku-delete"], in: app, direction: .down) }
                tap(app.buttons["review-confirm-blank"], in: app, direction: .down)
            } else {
                tap(app.buttons["sudoku-key-\(value)"], in: app, direction: .down)
            }
        }

        let importButton = app.buttons["review-import"]
        XCTAssertTrue(importButton.isEnabled)
        XCTAssertFalse(app.navigationBars["Sudoku Result"].exists)
        tap(importButton, in: app, direction: .down)
        app.alerts["Import reviewed puzzle?"].buttons["Import"].tap()
        XCTAssertTrue(app.otherElements["sudoku-manual-input"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["sudoku-cell-1-1"].label.contains("value 5"))
        XCTAssertTrue(app.buttons["sudoku-cell-1-3"].label.contains("empty"))
        tap(app.buttons["Solve Sudoku"], in: app, direction: .down)
        XCTAssertTrue(app.navigationBars["Sudoku Result"].waitForExistence(timeout: 10))
        let solved = [
            "534678912", "672195348", "198342567", "859761423", "426853791",
            "713924856", "961537284", "287419635", "345286179"
        ].flatMap { $0.compactMap(\.wholeNumberValue) }
        for index in solved.indices {
            let cell = app.buttons["sudoku-cell-\(index / 9 + 1)-\(index % 9 + 1)"]
            XCTAssertTrue(cell.label.contains("value \(solved[index])"), "Solution cell \(index)")
        }
        app.navigationBars["Sudoku Result"].buttons.firstMatch.tap()
        app.navigationBars["Sudoku"].buttons.firstMatch.tap()
        app.navigationBars["Review Puzzle"].buttons["Close"].tap()
        tap(app.buttons["Cancel"], in: app, direction: .down)
        XCTAssertTrue(app.buttons["scanner-debug-menu"].waitForExistence(timeout: 5))
    }

    func testFailedDetectionCanRescanCancelAndEnterManually() {
        let app = launchScannerFromLogic(noGrid: true)
        tap(app.buttons["scanner-test-image"], in: app, direction: .down)
        XCTAssertTrue(app.buttons["Use Photo"].waitForExistence(timeout: 8))
        tap(app.buttons["Use Photo"], in: app, direction: .up)
        let issue = app.staticTexts["scanner-grid-issue"]
        XCTAssertTrue(issue.waitForExistence(timeout: 15))
        XCTAssertTrue(issue.label.contains("No Sudoku") || issue.label.contains("blurry") || issue.label.contains("9×9"))
        XCTAssertFalse(app.buttons["Read Digits"].exists)
        tap(app.buttons["Retake or Choose Another"], in: app, direction: .down)
        XCTAssertTrue(app.buttons["Manual Entry"].waitForExistence(timeout: 5))
        tap(app.buttons["Manual Entry"], in: app, direction: .down)
        XCTAssertTrue(app.otherElements["sudoku-manual-input"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["sudoku-cell-1-1"].label.contains("empty"))
        app.navigationBars["Sudoku"].buttons.firstMatch.tap()
        tap(app.buttons["Cancel"], in: app, direction: .up)
        XCTAssertTrue(app.buttons["scanner-debug-menu"].waitForExistence(timeout: 5))
    }

    private func launchScannerFromLogic(noGrid: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-HasCompletedOnboarding", "YES", "-UITestSudokuScanner"]
        if noGrid { app.launchArguments.append("-UITestSudokuScannerNoGrid") }
        app.launch()
        let logic = app.staticTexts["Logic Puzzles"].firstMatch
        XCTAssertTrue(logic.waitForExistence(timeout: 7))
        tap(logic, in: app, direction: .down)
        let scanner = app.buttons["scanner-debug-menu"]
        XCTAssertTrue(scanner.waitForExistence(timeout: 5))
        tap(scanner, in: app, direction: .down)
        XCTAssertTrue(app.navigationBars["Sudoku Photo Scan"].exists)
        return app
    }

    private func launchReview() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestSudokuPhotoReview"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Review Puzzle"].waitForExistence(timeout: 5))
        return app
    }

    private func select(_ row: Int, _ column: Int, in app: XCUIApplication) {
        tap(app.buttons["review-cell-\(row)-\(column)"], in: app, direction: .up)
    }

    private enum ScrollDirection { case up, down }

    private func tap(_ element: XCUIElement, in app: XCUIApplication, direction: ScrollDirection,
                     file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<10 where !element.isHittable {
            if direction == .down { app.swipeUp() } else { app.swipeDown() }
        }
        XCTAssertTrue(element.isHittable, "Could not reach \(element)", file: file, line: line)
        element.tap()
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
