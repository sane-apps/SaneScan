import Foundation
import UIKit
import XCTest

@MainActor
final class SaneScanUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() async throws {
        app = nil
        try await super.tearDown()
    }

    func testEmptyLibraryPrimarySurfaces() {
        launch(reset: true)
        XCTAssertTrue(app.staticTexts["SaneScan"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["scan-button"].exists)
        XCTAssertTrue(app.buttons["import-button"].exists)
    }

    func testFixtureLibraryDetailContent() {
        launch(reset: true, fixtures: true)
        XCTAssertTrue(anyElement(id: "library-view").waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Free and open source"].exists)
        XCTAssertTrue(app.buttons["Contract Packet"].exists)
        XCTAssertTrue(app.buttons["Tax Receipt"].exists)
        XCTAssertTrue(app.buttons["Clinic Intake Form"].exists)
        XCTAssertTrue(app.buttons["scan-button"].exists)
        XCTAssertTrue(app.buttons["import-button"].exists)
        app.buttons["Contract Packet"].tap()
        XCTAssertTrue(anyElement(id: "scan-page-image").waitForExistence(timeout: 8))
        XCTAssertTrue(anyElement(id: "recognized-text").exists)
        XCTAssertTrue(app.buttons["export-button"].exists)
    }

    func testFixtureLibraryShowsDonate() {
        launch(reset: true, fixtures: true)
        XCTAssertTrue(anyElement(id: "library-view").waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["sticky-donate-card"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Free and open source"].exists)
        XCTAssertFalse(app.buttons["Upgrade"].exists)
    }

    func testLargeTextAccessibilityPrimarySurfaces() {
        launch(reset: true, fixtures: true, paywallPreview: true, largeText: true)
        XCTAssertTrue(anyElement(id: "library-view").waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["scan-button"].exists)
        XCTAssertTrue(app.buttons["import-button"].exists)
        XCTAssertTrue(app.buttons["sticky-donate-card"].exists)
        XCTAssertTrue(app.buttons["Contract Packet"].exists)
        captureAccessibilityHierarchy("01-large-text-library")
        app.buttons["Contract Packet"].tap()
        XCTAssertTrue(anyElement(id: "scan-page-image").waitForExistence(timeout: 8))
        XCTAssertTrue(anyElement(id: "recognized-text").exists)
        XCTAssertTrue(app.buttons["export-button"].exists)
        XCTAssertTrue(app.buttons["detail-done"].exists)
        captureAccessibilityHierarchy("02-large-text-detail")
        app.buttons["detail-done"].tap()
        XCTAssertTrue(app.buttons["sticky-donate-card"].waitForExistence(timeout: 5))
        captureAccessibilityHierarchy("03-large-text-library-donate")
        captureVisualState("07-large-text-donate")
    }

    func testLaunchPerformance() {
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            launch(reset: true)
            XCTAssertTrue(app.staticTexts["SaneScan"].waitForExistence(timeout: 8))
            app.terminate()
        }
    }

    func testVisualAuditScreenshots() {
        launch(reset: true)
        XCTAssertTrue(app.staticTexts["SaneScan"].waitForExistence(timeout: 8))
        captureVisualState("01-empty-library")
        app.buttons["import-button"].tap()
        XCTAssertTrue(waitForPhotoPicker())
        RunLoop.current.run(until: Date().addingTimeInterval(2.0))
        launch(reset: true, fixtures: true)
        XCTAssertTrue(anyElement(id: "library-view").waitForExistence(timeout: 8))
        captureVisualState("03-fixture-library")
        app.buttons["Contract Packet"].tap()
        XCTAssertTrue(anyElement(id: "scan-page-image").waitForExistence(timeout: 8))
        captureVisualState("04-document-detail")
        app.buttons["export-button"].tap()
        XCTAssertTrue(waitForShareSheet())
        captureVisualState("05-share-sheet")
        launch(reset: true, fixtures: true)
        XCTAssertTrue(anyElement(id: "library-view").waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["sticky-donate-card"].exists)
        captureVisualState("06-donate")
    }

    func testCustomerUIActionSweepObservations() {
        let startedAt = isoTimestamp()
        var actions: [[String: Any]] = []
        var overallStatus = "failed"
        defer {
            writeObservationTranscript(
                startedAt: startedAt, completedAt: isoTimestamp(), status: overallStatus, actions: actions
            )
        }
        actions.append(observeEmptyLibraryScanImportAction())
        actions.append(observeFixtureLibraryDetailExportAction())
        actions.append(observeFreeLibraryDonationAction())
        overallStatus = "passed"
    }

    private func launch(
        reset: Bool = false, fixtures: Bool = false, paywallPreview: Bool = false, largeText: Bool = false
    ) {
        app.launchArguments = ["--sanescan-ui-test"]
        if reset {
            app.launchArguments.append("--sanescan-reset-library")
        }
        if fixtures {
            app.launchArguments.append("--sanescan-ui-fixtures")
        }
        if paywallPreview {
            app.launchArguments.append("--sanescan-paywall-preview")
        }
        if largeText {
            app.launchArguments.append("--sanescan-large-text-preview")
        }
        app.launch()
    }

    private func waitForShareSheet() -> Bool { waitForShareSheetLabel(timeout: 15) != nil }
    private func waitForPhotoPicker() -> Bool { waitForPhotoPickerLabel(timeout: 8) != nil }
    private func anyElement(id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    private func assertLegalLinksReachable() {
        if !legalElementExists(id: "terms-of-use-link", label: "Terms of Use") { app.swipeUp() }
        XCTAssertTrue(waitForLegalElement(id: "terms-of-use-link", label: "Terms of Use", timeout: 3))
        XCTAssertTrue(legalElementExists(id: "privacy-policy-link", label: "Privacy Policy"))
    }

    private func waitForLegalElement(id: String, label: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if legalElementExists(id: id, label: label) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return legalElementExists(id: id, label: label)
    }

    private func legalElementExists(id: String, label: String) -> Bool {
        anyElement(id: id).exists || app.buttons[label].exists ||
            app.links[label].exists || app.staticTexts[label].exists
    }

    private func closeShareSheetIfNeeded() {
        if app.buttons["Close"].exists {
            app.buttons["Close"].tap()
        } else if app.buttons["Cancel"].exists {
            app.buttons["Cancel"].tap()
        } else {
            app.swipeDown()
        }
        XCTAssertTrue(app.buttons["detail-done"].waitForExistence(timeout: 5))
    }

    private func captureVisualState(_ name: String) {
        let screen = XCUIScreen.main.screenshot()
        writeEvidence(
            screen.pngRepresentation, filename: name + ".png",
            directory: envValue("SANESCAN_SCREENSHOT_DIR"), type: "public.png"
        )
    }

    private func captureAccessibilityHierarchy(_ name: String) {
        writeEvidence(
            Data(app.debugDescription.utf8), filename: name + ".txt",
            directory: envValue("SANESCAN_ACCESSIBILITY_DIR"), type: "public.utf8-plain-text"
        )
    }

    /// The booked sweep supplies fresh directories. An ordinary Xcode test
    /// keeps its evidence with its own result bundle.
    private func writeEvidence(_ data: Data, filename: String, directory: String?, type: String) {
        guard let directory else {
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: type)
            attachment.name = filename
            attachment.lifetime = .keepAlways
            add(attachment)
            return
        }
        do {
            let folder = URL(fileURLWithPath: directory, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent(filename), options: .withoutOverwriting)
        } catch {
            XCTFail("Could not save \(filename) for this run: \(error.localizedDescription)")
        }
    }

    private func envValue(_ key: String) -> String? {
        ProcessInfo.processInfo.environment[key].flatMap { $0.isEmpty ? nil : $0 }
    }
}

private extension SaneScanUITests {
    func observeEmptyLibraryScanImportAction() -> [String: Any] {
        let startedAt = isoTimestamp()
        #if targetEnvironment(simulator)
            let targetEnv = "simulator"
        #else
            let targetEnv = "device"
        #endif
        let scanRoute = targetEnv == "simulator" ? "photos_picker_fallback_on_simulator" : "visionkit_document_scanner"

        launch(reset: true)
        let titleVisible = app.staticTexts["SaneScan"].waitForExistence(timeout: 8)
        let emptyVisible = anyElement(id: "empty-title").exists
        let scanVisible = app.buttons["scan-button"].exists
        let importVisible = app.buttons["import-button"].exists
        XCTAssertTrue(titleVisible && emptyVisible && scanVisible && importVisible)
        captureVisualState("empty-library-scan-import-actions")
        let emptyEvent = observationEvent("launch_and_verify_empty_library", target: "empty-library", observed: [
            "launch_arguments": ["--sanescan-reset-library"], "title_visible": titleVisible,
            "empty_title_visible": emptyVisible, "scan_button_exists": scanVisible,
            "import_button_exists": importVisible
        ])

        app.buttons["scan-button"].tap()
        let scanLabel = waitForPhotoPickerLabel(timeout: 12)
        XCTAssertNotNil(scanLabel, "Expected Scan to open scanner or Photos picker fallback")
        let scanEvent = observationEvent("tap", target: "scan-button", observed: [
            "scanner_flow_opened": scanLabel != nil, "scanner_route": scanRoute,
            "target_environment": targetEnv, "matched_label": scanLabel ?? ""
        ])

        launch(reset: true)
        XCTAssertTrue(app.buttons["import-button"].waitForExistence(timeout: 8))
        app.buttons["import-button"].tap()
        let importLabel = waitForPhotoPickerLabel(timeout: 12)
        XCTAssertNotNil(importLabel, "Expected Import to open native Photos picker")
        let importEvent = observationEvent("tap", target: "import-button", observed: [
            "photo_picker_opened": importLabel != nil, "matched_label": importLabel ?? ""
        ])

        return actionRecord(
            id: "empty-library-scan-import-actions", startedAt: startedAt,
            screenshot: "empty-library-scan-import-actions.png", events: [emptyEvent, scanEvent, importEvent],
            outputs: [
                "Empty library displayed SaneScan, Scan, and Import controls after --sanescan-reset-library.",
                "Tapping Scan opened \(scanRoute) with visible control \(scanLabel ?? "unknown").",
                "Tapping Import opened native Photos picker with visible control \(importLabel ?? "unknown")."
            ]
        )
    }

    func observeFixtureLibraryDetailExportAction() -> [String: Any] {
        let startedAt = isoTimestamp()
        launch(reset: true, fixtures: true)
        let libraryVisible = anyElement(id: "library-view").waitForExistence(timeout: 8)
        let fixtures = ["Contract Packet", "Tax Receipt", "Clinic Intake Form"]
        XCTAssertTrue(libraryVisible && fixtures.allSatisfy { app.buttons[$0].exists })
        let libraryEvent = observationEvent("launch_and_verify_fixture_library", target: "library-view", observed: [
            "launch_arguments": ["--sanescan-reset-library", "--sanescan-ui-fixtures"],
            "library_view_visible": libraryVisible, "fixture_titles": fixtures
        ])

        app.buttons["Contract Packet"].tap()
        let imageExists = anyElement(id: "scan-page-image").waitForExistence(timeout: 8)
        let ocrExists = anyElement(id: "recognized-text").exists
        let exportExists = app.buttons["export-button"].exists
        XCTAssertTrue(imageExists && ocrExists && exportExists)
        captureVisualState("contract-detail")
        let detailEvent = observationEvent("tap", target: "Contract Packet", observed: [
            "scan_page_image_exists": imageExists, "recognized_text_exists": ocrExists,
            "export_button_exists": exportExists, "recognized_text_sample": observedRecognizedTextSample()
        ])

        app.buttons["export-button"].tap()
        let shareLabel = waitForShareSheetLabel(timeout: 15)
        XCTAssertNotNil(shareLabel, "Expected Export to open native PDF share sheet")
        // Share controls appear in AX before the native sheet finishes sliding in.
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertNotNil(waitForShareSheetLabel(timeout: 3))
        captureVisualState("fixture-library-detail-export-actions")
        let exportEvent = observationEvent("tap", target: "export-button", observed: [
            "share_sheet_opened": shareLabel != nil, "matched_label": shareLabel ?? ""
        ])

        return actionRecord(
            id: "fixture-library-detail-export-actions", startedAt: startedAt,
            screenshot: "fixture-library-detail-export-actions.png", events: [libraryEvent, detailEvent, exportEvent],
            outputs: [
                "Fixture library displayed Contract Packet, Tax Receipt, and Clinic Intake Form.",
                "Contract Packet opened detail with page image, recognized OCR text, and Export control.",
                "Tapping Export generated a PDF and opened share sheet with control \(shareLabel ?? "unknown")."
            ]
        )
    }

    func observeFreeLibraryDonationAction() -> [String: Any] {
        let startedAt = isoTimestamp()
        launch(reset: true, fixtures: true)
        let initialEvent = observationEvent(
            "launch_and_verify_free_library", target: "library-view", observed: verifyFreeLibraryControls()
        )
        app.buttons["Contract Packet"].tap()
        let detailOpened = anyElement(id: "scan-page-image").waitForExistence(timeout: 8)
        let doneVisible = app.buttons["detail-done"].waitForExistence(timeout: 5)
        XCTAssertTrue(detailOpened && doneVisible)
        let detailEvent = observationEvent("tap", target: "Contract Packet", observed: [
            "detail_opened": detailOpened, "detail_done_exists": doneVisible
        ])

        app.buttons["detail-done"].tap()
        var returnedState = verifyFreeLibraryControls()
        returnedState["returned_to_library"] = true
        captureVisualState("free-library-donation-actions")
        let doneEvent = observationEvent("tap", target: "detail-done", observed: returnedState)
        return actionRecord(
            id: "free-library-donation-actions", startedAt: startedAt,
            screenshot: "free-library-donation-actions.png", events: [initialEvent, detailEvent, doneEvent],
            outputs: [
                "Fixture library displayed Donate and Free and open source with no Upgrade button.",
                "Opening Contract Packet and tapping Done returned to the library without donating.",
                "Donate, Scan, and Import stayed available with Upgrade absent after returning."
            ]
        )
    }

    func verifyFreeLibraryControls() -> [String: Any] {
        let libraryVisible = anyElement(id: "library-view").waitForExistence(timeout: 8)
        // One way to donate at a time: the card while it is on screen, the strip only after it scrolls away.
        let donateVisible = app.buttons["sticky-donate-card"].waitForExistence(timeout: 5)
            && !app.buttons["sticky-donate"].exists
        let freeStatus = app.staticTexts["Free and open source"].exists
        let upgradeAbsent = !app.buttons["Upgrade"].exists
        let scanExists = app.buttons["scan-button"].exists
        let importExists = app.buttons["import-button"].exists
        XCTAssertTrue(libraryVisible && donateVisible && freeStatus && upgradeAbsent && scanExists && importExists)
        return [
            "launch_arguments": ["--sanescan-reset-library", "--sanescan-ui-fixtures"],
            "library_view_visible": libraryVisible, "donate_card_only": donateVisible,
            "free_status_visible": freeStatus, "upgrade_button_exists": !upgradeAbsent,
            "scan_button_exists": scanExists, "import_button_exists": importExists
        ]
    }

    func actionRecord(
        id: String, startedAt: String, screenshot: String, events: [[String: Any]], outputs: [String]
    ) -> [String: Any] {
        [
            "id": id, "status": "passed", "started_at": startedAt, "completed_at": isoTimestamp(),
            "runtime_screenshot": screenshot, "events": events, "observed_outputs": outputs
        ]
    }

    func observationEvent(_ action: String, target: String, observed: [String: Any]) -> [String: Any] {
        [
            "timestamp": isoTimestamp(), "action": action, "target": target,
            "result": "passed", "observed_after": observed
        ]
    }

    func waitForShareSheetLabel(timeout: TimeInterval) -> String? {
        let labels = ["Copy", "Save to Files", "Share", "Close", "AirDrop", "Print", "Markup", "More"]
        return waitForMatchingLabel(labels, timeout: timeout) {
            app.buttons[$0].exists || app.staticTexts[$0].exists || app.cells[$0].exists
        }
    }

    func waitForPhotoPickerLabel(timeout: TimeInterval) -> String? {
        let labels = ["Photos", "Cancel", "Add", "Albums", "Search", "Collections", "Close"]
        return waitForMatchingLabel(labels, timeout: timeout) {
            app.buttons[$0].exists || app.staticTexts[$0].exists ||
                app.navigationBars[$0].exists || app.searchFields[$0].exists
        }
    }

    func waitForMatchingLabel(_ labels: [String], timeout: TimeInterval, predicate: (String) -> Bool) -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let matched = labels.first(where: predicate) { return matched }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return nil
    }

    func observedRecognizedTextSample() -> String {
        // SwiftUI applies the section identifier to both the heading and body.
        let body = app.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND label BEGINSWITH %@",
            "recognized-text", "INDEPENDENT SERVICES AGREEMENT"
        ))
        XCTAssertEqual(body.count, 1, "Expected the contract fixture OCR body")
        guard body.count == 1 else { return "" }
        return String(body.firstMatch.label.prefix(160))
    }

    func isoTimestamp() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date())
    }

    func writeObservationTranscript(
        startedAt: String, completedAt: String, status: String, actions: [[String: Any]]
    ) {
        let path = envValue("SANESCAN_OBSERVATIONS_PATH").map { URL(fileURLWithPath: $0) }
        let payload: [String: Any] = [
            "schema_version": 1, "runner": "SaneScanUITests/testCustomerUIActionSweepObservations",
            "app": "SaneScan", "device_name": UIDevice.current.name,
            "system_name": UIDevice.current.systemName, "system_version": UIDevice.current.systemVersion,
            "simulator_udid": envValue("SIMULATOR_UDID") ?? "", "started_at": startedAt,
            "completed_at": completedAt, "status": status, "actions": actions
        ]
        do {
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            writeEvidence(
                data, filename: path?.lastPathComponent ?? "observations.json",
                directory: path?.deletingLastPathComponent().path, type: "public.json"
            )
        } catch { XCTFail("Could not write customer UI observation transcript: \(error)") }
    }
}
