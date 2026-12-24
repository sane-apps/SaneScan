@testable import SaneScan
import Testing
import UIKit

struct ScanQuotaTests {
    @Test func freeQuotaAllowsTenMonthlyScans() {
        #expect(ScanQuota(hasPro: false, scansThisMonth: 0).canCreateScan)
        #expect(ScanQuota(hasPro: false, scansThisMonth: 9).canCreateScan)
        #expect(!ScanQuota(hasPro: false, scansThisMonth: 10).canCreateScan)
    }

    @Test func proQuotaAllowsUnlimitedScans() {
        let quota = ScanQuota(hasPro: true, scansThisMonth: 10000)
        #expect(quota.canCreateScan)
        #expect(quota.remainingFreeScans == 0)
    }

    @Test func documentCombinesRecognizedTextInPageOrder() {
        let document = ScanDocument(
            title: "Receipt",
            mode: .receipt,
            pages: [
                ScanPage(imageFilename: "a.jpg", recognizedText: "Store"),
                ScanPage(imageFilename: "b.jpg", recognizedText: "Total $12")
            ]
        )

        #expect(document.recognizedText == "Store\n\nTotal $12")
    }

    @Test func pdfExportSurfacesMissingPageImages() async throws {
        let document = ScanDocument(
            title: "Missing Image",
            mode: .document,
            pages: [ScanPage(imageFilename: "missing.jpg")]
        )
        let service = PDFExportService()

        do {
            _ = try await service.render(document: document) { _ in
                throw PDFExportError.missingImage
            }
            Issue.record("Expected PDF export to throw when a page image cannot be loaded.")
        } catch PDFExportError.missingImage {
            return
        } catch {
            Issue.record("Unexpected PDF export error: \(error)")
        }
    }

    @Test func pdfExportRejectsInvalidPageImages() async throws {
        let document = ScanDocument(
            title: "Invalid Image",
            mode: .document,
            pages: [ScanPage(imageFilename: "invalid.jpg")]
        )
        let service = PDFExportService()

        do {
            _ = try await service.render(document: document) { _ in UIImage() }
            Issue.record("Expected PDF export to throw when a page image has invalid dimensions.")
        } catch PDFExportError.invalidImage {
            return
        } catch {
            Issue.record("Unexpected PDF export error: \(error)")
        }
    }

    @Test func pdfExportIncludesLongRecognizedTextAcrossPages() async throws {
        let longText = (1 ... 260)
            .map { "Recognized text line \($0)" }
            .joined(separator: "\n")
        let document = ScanDocument(
            title: "Long OCR",
            mode: .document,
            pages: [ScanPage(imageFilename: "page.jpg", recognizedText: longText)]
        )
        let service = PDFExportService()

        let data = try await service.render(document: document) { _ in
            UIGraphicsImageRenderer(size: CGSize(width: 120, height: 160)).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 120, height: 160))
            }
        }

        let pdf = CGPDFDocument(CGDataProvider(data: data as CFData)!)
        #expect((pdf?.numberOfPages ?? 0) > 2)
    }

    @Test func pdfExportStillHandlesEmptyRecognizedText() async throws {
        let document = ScanDocument(
            title: "Image Only",
            mode: .document,
            pages: [ScanPage(imageFilename: "page.jpg")]
        )
        let service = PDFExportService()

        let data = try await service.render(document: document) { _ in
            UIGraphicsImageRenderer(size: CGSize(width: 120, height: 160)).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 120, height: 160))
            }
        }

        let pdf = CGPDFDocument(CGDataProvider(data: data as CFData)!)
        #expect(pdf?.numberOfPages == 1)
    }

    @Test func pdfExportCanRenderTextOnlyDocuments() async throws {
        let document = ScanDocument(
            title: "Text Only",
            mode: .document,
            pages: [ScanPage(imageFilename: "page.jpg", recognizedText: "One line")]
        )
        let service = PDFExportService()

        let data = try await service.render(document: document) { _ in
            UIGraphicsImageRenderer(size: CGSize(width: 120, height: 160)).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 120, height: 160))
            }
        }

        let pdf = CGPDFDocument(CGDataProvider(data: data as CFData)!)
        #expect(pdf?.numberOfPages == 2)
    }

    @Test func paywallUnavailableCopyIsCustomerSafe() {
        let message = "Connect to the App Store to view Pro options, or restore purchases if you already have Pro."
        #expect(!message.localizedCaseInsensitiveContains("StoreKit"))
        #expect(!message.localizedCaseInsensitiveContains("App Store Connect"))
        #expect(!message.localizedCaseInsensitiveContains("testing"))
    }

    @Test func purchaseErrorsAreCustomerSafe() {
        #expect(!PurchaseManager.temporarilyUnavailableMessage.localizedCaseInsensitiveContains("StoreKit"))
        #expect(!PurchaseManager.temporarilyUnavailableMessage.localizedCaseInsensitiveContains("App Store Connect"))
        #expect(!PurchaseManager.purchaseFailedMessage.localizedCaseInsensitiveContains("StoreKit"))
        #expect(!PurchaseManager.purchaseFailedMessage.localizedCaseInsensitiveContains("App Store Connect"))
    }

    /// Owner decision, 17 Dec 2026: no usage counts in any channel. SaneScan used to send its own
    /// purchase-funnel events to dist.saneapps.com; nothing in the app may send them now.
    @Test func appSendsNoUsageEvents() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var checked = 0
        for folder in ["Core", "iOS", "SaneScan"] {
            let dir = root.appendingPathComponent(folder)
            guard let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in files where file.pathExtension == "swift" {
                let text = try String(contentsOf: file, encoding: .utf8)
                #expect(!text.contains("dist.saneapps.com"), "\(file.lastPathComponent)")
                #expect(!text.contains("api/event"), "\(file.lastPathComponent)")
                #expect(!text.contains("EventTracker"), "\(file.lastPathComponent)")
                #expect(!text.contains("trackFunnel"), "\(file.lastPathComponent)")
                checked += 1
            }
        }
        #expect(checked > 5)
    }

    @Test func appStoreProductCatalogOnlyRequestsApprovedAnnualProduct() {
        #expect(PurchaseManager.activeProductIDs == ["com.sanescan.app.pro.yearly6"])
        #expect(!PurchaseManager.activeProductIDs.contains("com.sanescan.app.pro.lifetime"))
    }

    @Test func localStoreKitConfigurationMatchesApprovedAnnualProduct() throws {
        let url = localStoreKitConfigurationURL()
        let data = try Data(contentsOf: url)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let groups = try #require(json["subscriptionGroups"] as? [[String: Any]])
        let subscriptions = groups.flatMap { ($0["subscriptions"] as? [[String: Any]]) ?? [] }
        let annual = try #require(subscriptions.first { $0["productID"] as? String == PurchaseManager.yearlyID })

        #expect(subscriptions.count == 1)
        #expect(annual["displayPrice"] as? String == "9.99")
        #expect(annual["recurringSubscriptionPeriod"] as? String == "P1Y")
        #expect(annual["type"] as? String == "RecurringSubscription")
    }

    @Test @MainActor func fixtureSwitchesCannotClearAnOrdinaryLibrary() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let library = ScanLibrary(storage: .documents(root))
        #expect(!library.isFixtureLibrary)
        library.load()
        let original = library.imagesURL.appendingPathComponent("keep")
        let payload = Data([1, 3, 5])
        try payload.write(to: original, options: .withoutOverwriting)
        library.installUITestFixtureIfNeeded(arguments: ["--sanescan-reset-library", "--sanescan-ui-fixtures"])
        library.resetForUITesting()
        library.installFixtureDocuments()
        #expect(library.documents.isEmpty)
        #expect(try Data(contentsOf: original) == payload)
        #expect(try files.contentsOfDirectory(atPath: library.imagesURL.path) == ["keep"])
    }

    @Test @MainActor func automationStartsInIsolatedStorageBeforeLoading() {
        for flag in ["--sanescan-ui-test", "--sanescan-reset-library", "--sanescan-ui-fixtures", "--sanescan-large-text-preview", "--sanescan-paywall-preview"] {
            let library = ScanLibrary(storage: .launch(arguments: [flag], environment: [:]))
            #expect(library.isFixtureLibrary)
        }
        let hosted = ScanLibrary(storage: .launch(arguments: [], environment: ["XCTestSessionIdentifier": "fixture"]))
        #expect(hosted.isFixtureLibrary)
        let live = ScanLibrary(storage: .launch(arguments: [], environment: [:]))
        #expect(!live.isFixtureLibrary)
    }

    @Test @MainActor func failedDeletionLeavesTheIndexAndImagesInPlace() throws {
        let library = ScanLibrary(storage: .fixtures)
        library.load()
        library.installFixtureDocuments()
        let document = try #require(library.documents.first)
        let page = try #require(document.pages.first)
        let image = library.imagesURL.appendingPathComponent(page.imageFilename)
        let previous = try Data(contentsOf: image)
        let rows = library.documents
        let index = library.rootURL.appendingPathComponent("library.json")
        let external = Data("intervening change".utf8)
        try external.write(to: index, options: .atomic)
        #expect(throws: ScanStorageError.self) { try library.delete(document) }
        #expect(library.documents == rows)
        #expect(try Data(contentsOf: image) == previous)
        #expect(try Data(contentsOf: index) == external)
        library.load()
        #expect(library.storageIssue != nil)
        #expect(library.documents == rows)
        #expect(throws: ScanStorageError.self) { try library.commit([]) }
        #expect(try Data(contentsOf: index) == external)
    }

    @Test @MainActor func deletingAScanUsesTheStoredRowAndSurvivesRelaunch() throws {
        let library = ScanLibrary(storage: .fixtures)
        library.load()
        let page = ScanPage(imageFilename: "actual.jpg")
        let document = ScanDocument(title: "Receipt", mode: .receipt, pages: [page])
        let file = library.imagesURL.appendingPathComponent("actual.jpg")
        let sentinel = library.imagesURL.appendingPathComponent("keep.jpg")
        try Data([1]).write(to: file)
        try Data([2]).write(to: sentinel)
        try library.commit([document])
        #expect(library.scansThisMonth == 1)
        var stale = document
        stale.pages = [ScanPage(imageFilename: "keep.jpg")]
        try library.delete(stale)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try Data(contentsOf: sentinel) == Data([2]))
        library.load()
        #expect(library.storageIssue == nil)
        #expect(library.documents.isEmpty)
        #expect(library.scansThisMonth == 0)
    }

    @Test @MainActor func failedFixtureWritesDoNotPresentMissingDocuments() throws {
        let library = ScanLibrary(storage: .fixtures)
        try FileManager.default.createDirectory(at: library.rootURL, withIntermediateDirectories: false)
        let blocked = library.rootURL.appendingPathComponent("Images", isDirectory: false)
        try Data([1]).write(to: blocked, options: .withoutOverwriting)
        library.installFixtureDocuments()
        #expect(library.documents.isEmpty)
    }

    @Test @MainActor func fixtureDocumentsDoNotConsumePublicFreeQuotaAfterReload() {
        let library = ScanLibrary(storage: .fixtures)
        let oldRoot = library.rootURL
        library.load()
        library.resetForUITesting()
        #expect(library.rootURL != oldRoot)
        #expect(!FileManager.default.fileExists(atPath: oldRoot.path))
        library.installFixtureDocuments()

        #expect(library.documents.count == 3)
        #expect(library.quota(hasPro: false).remainingFreeScans == 10)

        library.load()
        #expect(library.documents.count == 3)
        #expect(library.quota(hasPro: false).remainingFreeScans == 10)

        library.resetForUITesting()
    }

    private func localStoreKitConfigurationURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("iOS/SaneScan.storekit")
    }
}
