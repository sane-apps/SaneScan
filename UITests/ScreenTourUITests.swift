import XCTest

/// Opens every screen a customer can reach and saves a picture of each, so a person can look at all of them before a release.
/// Run with scripts/screen_tour.sh. Skipped when SANESCAN_TOUR_DIR is not set, so the normal test run stays quick.
final class ScreenTourUITests: XCTestCase {
    private var app: XCUIApplication!
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let path = ProcessInfo.processInfo.environment["SANESCAN_TOUR_DIR"] ?? ""
        try XCTSkipIf(path.isEmpty, "Set SANESCAN_TOUR_DIR to run the screen tour")
        directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        continueAfterFailure = false
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    func testEmptyLibraryAndPhotoPicker() {
        launch(["--sanescan-reset-library"])
        XCTAssertTrue(app.staticTexts["empty-title"].waitForExistence(timeout: 10))
        snap("01-empty-library")
        rotate(.landscapeLeft)
        snap("02-empty-library-landscape")
        rotate(.portrait)
        app.buttons["import-button"].tap()
        let pickerButton = app.buttons.matching(NSPredicate(format: "label IN {'Cancel', 'Close', 'Add'}")).firstMatch
        XCTAssertTrue(pickerButton.waitForExistence(timeout: 15))
        snap("03-photo-picker")
    }

    func testLibraryAndDetail() {
        launch(["--sanescan-reset-library", "--sanescan-ui-fixtures", "--sanescan-long-library"])
        XCTAssertTrue(app.buttons["Contract Packet"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["sticky-donate-card"].exists)
        XCTAssertFalse(app.buttons["sticky-donate"].exists, "Donate is shown twice")
        snap("04-library")
        scrollLibrary(up: true)
        snap("05-library-scrolled")
        scrollLibrary(up: false)
        app.buttons["Tax Receipt"].press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 5))
        snap("06-row-menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.18)).tap()
        XCTAssertTrue(app.buttons["Delete"].waitForNonExistence(timeout: 5))
        rotate(.landscapeLeft)
        snap("07-library-landscape")
        if UIDevice.current.userInterfaceIdiom == .phone {
            scrollLibrary(up: true)
            XCTAssertTrue(app.buttons["sticky-donate"].waitForExistence(timeout: 5), "No way to donate once the card has scrolled away")
            snap("07b-library-landscape-scrolled")
            scrollLibrary(up: false)
            XCTAssertTrue(app.buttons["sticky-donate"].waitForNonExistence(timeout: 5), "Donate is shown twice")
        }
        rotate(.portrait)

        app.buttons["Contract Packet"].tap()
        XCTAssertTrue(app.buttons["export-button"].waitForExistence(timeout: 10))
        snap("08-detail")
        app.swipeUp()
        app.swipeUp()
        snap("09-detail-text")
        app.buttons["export-button"].tap()
        let shareAction = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label IN {'Copy', 'Save to Files', 'AirDrop'}")).firstMatch
        XCTAssertTrue(shareAction.waitForExistence(timeout: 20))
        snap("10-share-sheet")
    }

    // Start inside the list, clear of the navigation bar and bottom Donate strip.
    private func scrollLibrary(up: Bool) {
        let list = app.scrollViews["library-view"]
        let top = list.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.26))
        let bottom = list.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.74))
        (up ? bottom : top).press(forDuration: 0.05, thenDragTo: up ? top : bottom,
                                  withVelocity: .fast, thenHoldForDuration: 0)
    }

    func testLargeText() {
        launch(["--sanescan-reset-library", "--sanescan-ui-fixtures"] + largeText)
        XCTAssertTrue(app.buttons["Contract Packet"].waitForExistence(timeout: 10))
        snap("11-library-large-text")
        app.buttons["Contract Packet"].tap()
        XCTAssertTrue(app.buttons["export-button"].waitForExistence(timeout: 10))
        app.swipeUp()
        snap("12-detail-large-text")
        launch(["--sanescan-reset-library"] + largeText)
        XCTAssertTrue(app.staticTexts["empty-title"].waitForExistence(timeout: 10))
        snap("13-empty-large-text")
    }

    /// The phone's own text size setting, so sheets grow too.
    private let largeText = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]

    private func launch(_ arguments: [String]) {
        app.launchArguments = arguments
        app.launch()
    }

    private func rotate(_ orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        let wide = orientation.isLandscape
        let turned = NSPredicate { _, _ in
            let size = self.app.windows.firstMatch.frame.size
            return wide ? size.width > size.height : size.height > size.width
        }
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: turned, object: nil)], timeout: 8)
        XCTAssertEqual(result, .completed, "The screen did not turn")
    }

    /// Now and then the simulator hands back a one-pixel picture.
    private func isWholeScreen(_ png: Data) -> Bool {
        (UIImage(data: png)?.size.width ?? 0) > 100
    }

    /// Saves the picture once two in a row match, so a moving animation is never what gets judged.
    private func snap(_ name: String) {
        var last = XCUIScreen.main.screenshot().pngRepresentation
        let settled = NSPredicate { _, _ in
            let next = XCUIScreen.main.screenshot().pngRepresentation
            defer { last = next }
            return next == last && self.isWholeScreen(next)
        }
        _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 10)
        XCTAssertTrue(isWholeScreen(last), "\(name): the picture came out empty")
        do {
            try last.write(to: directory.appendingPathComponent("\(name).png"))
        } catch {
            XCTFail("\(name): \(error)")
        }
    }
}
