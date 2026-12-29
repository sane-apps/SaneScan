import Foundation
import UIKit

enum ScanLibraryError: LocalizedError {
    case jpegEncodingFailed
    case imageLoadFailed

    var errorDescription: String? {
        switch self {
        case .jpegEncodingFailed: "The scan image could not be encoded."
        case .imageLoadFailed: "The scan image could not be loaded."
        }
    }
}

@MainActor
final class ScanLibrary: ObservableObject {
    @Published private(set) var documents: [ScanDocument] = []
    @Published private(set) var scansThisMonth = 0
    @Published private(set) var storageIssue: String?

    private let ocrService = OCRService()
    private let pdfService = PDFExportService()

    enum Storage {
        case documents(URL)
        case fixtures

        static func launch(arguments: [String], environment: [String: String]) -> Self {
            let fixtureFlags = [
                "--sanescan-ui-test", "--sanescan-reset-library", "--sanescan-ui-fixtures",
                "--sanescan-paywall-preview", "--sanescan-large-text-preview"
            ]
            if arguments.contains(where: fixtureFlags.contains)
                || environment["XCTestConfigurationFilePath"] != nil
                || environment["XCTestSessionIdentifier"] != nil
                || environment["XCTestBundlePath"] != nil {
                return .fixtures
            }
            return .documents(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0])
        }
    }

    // Only this type owns a removable directory. A library opened from
    // Documents can never be switched to fixture mode by a reset request.
    private final class FixtureFolder {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SaneScan-fixture-" + UUID().uuidString, isDirectory: true)

        deinit { try? FileManager.default.removeItem(at: url) }
    }

    private var fixtureFolder: FixtureFolder?
    private var files: ScanStorage
    var rootURL: URL { files.root }
    var imagesURL: URL { files.images }
    var exportsURL: URL { files.exports }
    var isFixtureLibrary: Bool { fixtureFolder != nil }

    func renewFixtureFolder() -> Bool {
        guard isFixtureLibrary else { return false }
        let next = FixtureFolder()
        files = ScanStorage(root: next.url)
        fixtureFolder = next
        publish([])
        load()
        return storageIssue == nil
    }

    init(storage: Storage = .launch(
        arguments: ProcessInfo.processInfo.arguments,
        environment: ProcessInfo.processInfo.environment
    )) {
        switch storage {
        case let .documents(directory):
            files = ScanStorage(root: directory.appendingPathComponent("SaneScan", isDirectory: true))
        case .fixtures:
            let folder = FixtureFolder()
            fixtureFolder = folder
            files = ScanStorage(root: folder.url)
        }
    }

    func load() {
        do {
            let rows = try files.read()
            publish(rows)
            storageIssue = nil
        } catch {
            storageIssue = ScanStorageError.unreadable.localizedDescription
        }
    }

    private func publish(_ rows: [ScanDocument]) {
        documents = rows
        scansThisMonth = rows.filter {
            !$0.isFixture && Calendar.current.isDate($0.createdAt, equalTo: Date(), toGranularity: .month)
        }.count
    }

    func commit(_ rows: [ScanDocument]) throws {
        try files.replace(with: rows)
        publish(rows)
    }

    func quota(hasPro: Bool) -> ScanQuota {
        ScanQuota(hasPro: hasPro, scansThisMonth: scansThisMonth)
    }

    func createDocument(from images: [UIImage], mode: ScanMode) async throws -> ScanDocument {
        guard !images.isEmpty else { throw ScanLibraryError.imageLoadFailed }

        try files.checkWritable()
        try Task.checkCancellation()
        let root = rootURL
        let documentID = UUID()
        var created: [URL] = []
        var saved = false
        defer {
            if !saved {
                for url in created { try? FileManager.default.removeItem(at: url) }
            }
        }
        var pages: [ScanPage] = []

        for image in images {
            try Task.checkCancellation()
            guard root == rootURL else { throw ScanStorageError.changed }
            let cleaned = ImageEnhancementService.cleanedImage(from: image)
            let originalFilename = "\(documentID.uuidString)-\(pages.count)-original.jpg"
            let enhancedFilename = "\(documentID.uuidString)-\(pages.count)-enhanced.jpg"
            created.append(try writeJPEG(image, filename: originalFilename))
            created.append(try writeJPEG(cleaned, filename: enhancedFilename))

            let text = try await recognizeText(in: cleaned)
            pages.append(ScanPage(
                imageFilename: originalFilename,
                enhancedFilename: enhancedFilename,
                recognizedText: text
            ))
        }

        let title = "\(mode.title) \(Self.titleFormatter.string(from: Date()))"
        let document = ScanDocument(id: documentID, title: title, mode: mode, pages: pages)
        try Task.checkCancellation()
        guard root == rootURL else { throw ScanStorageError.changed }
        try commit([document] + documents)
        saved = true
        return document
    }

    /// Photos that can be read, and how many could not, so nothing is left out unsaid.
    static func readableImages(from files: [Data?]) throws -> (images: [UIImage], warning: String?) {
        let images = files.compactMap { $0.flatMap(UIImage.init(data:)) }
        guard !images.isEmpty else { throw ScanLibraryError.imageLoadFailed }
        let missing = files.count - images.count
        guard missing > 0 else { return (images, nil) }
        let verb = missing == 1 ? "was" : "were"
        return (images, "\(missing) of \(files.count) photos couldn’t be read and \(verb) left out. The rest were imported.")
    }

    func image(for page: ScanPage, enhanced: Bool = true) -> UIImage? {
        let filename = enhanced ? (page.enhancedFilename ?? page.imageFilename) : page.imageFilename
        guard let url = try? ScanStorage.pageURL(in: imagesURL, name: filename) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    func exportPDF(for document: ScanDocument) async throws -> URL {
        let root = rootURL
        let data = try await pdfService.render(document: document) { [imagesURL] page in
            let filename = page.enhancedFilename ?? page.imageFilename
            let url = try ScanStorage.pageURL(in: imagesURL, name: filename)
            guard let image = UIImage(contentsOfFile: url.path) else {
                throw PDFExportError.missingImage
            }
            return image
        }
        try Task.checkCancellation()
        guard root == rootURL, documents.contains(where: { $0.id == document.id && $0.pages == document.pages }) else { throw ScanStorageError.changed }
        return try files.savePDF(data, title: document.title)
    }

    func delete(_ document: ScanDocument) throws {
        guard let row = documents.first(where: { $0.id == document.id }) else { throw ScanStorageError.changed }
        let remaining = documents.filter { $0.id != row.id }
        try commit(remaining)
        try files.removePages(of: row, keeping: remaining)
    }

    private func recognizeText(in image: UIImage) async throws -> String {
        guard let cgImage = image.cgImage else { return "" }
        return try await ocrService.recognizeText(in: cgImage)
    }

    private func writeJPEG(_ image: UIImage, filename: String) throws -> URL {
        guard let data = image.jpegData(compressionQuality: 0.92) else {
            throw ScanLibraryError.jpegEncodingFailed
        }
        let url = try ScanStorage.pageURL(in: imagesURL, name: filename, existing: false)
        try ScanStorage.writeNew(data, to: url)
        return url
    }

    private static let titleFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}
