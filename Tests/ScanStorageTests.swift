@testable import SaneScan
import Foundation
import Testing
import UIKit

struct ScanStorageTests {
    private func withLibrary(_ run: (inout ScanStorage, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "SaneScan-Storage-" + UUID().uuidString, isDirectory: true
        )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        var storage = ScanStorage(root: root)
        try run(&storage, root.appendingPathComponent("library.json"))
    }

    @Test func corruptIndexSurvivesFailedLoadAndSave() throws {
        try withLibrary { store, index in
            let original = Data("not an index".utf8)
            try original.write(to: index)
            #expect(throws: (any Error).self) { _ = try store.read() }
            #expect(throws: ScanStorageError.self) { try store.replace(with: []) }
            #expect(try Data(contentsOf: index) == original)
        }
    }

    @Test func staleWriterCannotReplaceAnotherSave() throws {
        try withLibrary { store, index in
            _ = try store.read()
            var second = ScanStorage(root: store.root)
            _ = try second.read()
            let document = ScanDocument(title: "First", mode: .photo)
            try store.replace(with: [document])
            let original = try Data(contentsOf: index)
            #expect(throws: ScanStorageError.self) { try second.replace(with: []) }
            #expect(try Data(contentsOf: index) == original)
            #expect(try second.read().map(\.id) == [document.id])
            try store.replace(with: [])
            #expect(throws: ScanStorageError.self) { try second.replace(with: [document]) }
            #expect(try second.read().isEmpty)
        }
    }

    @Test func missingIndexWithExistingImagesDoesNotStartAnEmptyLibrary() throws {
        try withLibrary { store, index in
            _ = try store.read()
            let image = store.images.appendingPathComponent("prior.jpg")
            try Data([1, 2]).write(to: image)
            #expect(throws: ScanStorageError.self) { _ = try store.read() }
            #expect(throws: ScanStorageError.self) { try store.replace(with: []) }
            #expect(!FileManager.default.fileExists(atPath: index.path))
            #expect(try Data(contentsOf: image) == Data([1, 2]))
        }
    }

    @Test func sameMinuteExportKeepsBothFilesAndNoStagingDirectory() throws {
        try withLibrary { store, _ in
            _ = try store.read()
            let a = try store.savePDF(Data([1]), title: "Receipt 9:00/AM")
            let b = try store.savePDF(Data([2]), title: "Receipt 9:00/AM")
            #expect(a.lastPathComponent == "Receipt 9-00-AM.pdf")
            #expect(b.lastPathComponent == "Receipt 9-00-AM (2).pdf")
            #expect(try Data(contentsOf: a) == Data([1]))
            #expect(try Data(contentsOf: b) == Data([2]))
            #expect(try FileManager.default.contentsOfDirectory(atPath: store.exports.path).count == 2)
        }
    }

    @Test func deletingOneScanPreservesSharedImagesAndUnknownFiles() throws {
        try withLibrary { store, _ in
            _ = try store.read()
            let page = ScanPage(imageFilename: "unique.jpg", enhancedFilename: "shared.jpg")
            let first = ScanDocument(title: "A", mode: .photo, pages: [page])
            let second = ScanDocument(title: "B", mode: .document, pages: [ScanPage(imageFilename: "shared.jpg")])
            try store.replace(with: [first, second])
            for name in ["unique.jpg", "shared.jpg", "extra.jpg"] {
                try Data([3]).write(to: store.images.appendingPathComponent(name))
            }
            try store.replace(with: [second])
            try store.removePages(of: first, keeping: [second])
            #expect(try FileManager.default.contentsOfDirectory(atPath: store.images.path).sorted() == ["extra.jpg", "shared.jpg"])
            #expect(try store.read().map(\.id) == [second.id])
        }
    }

    @Test func indexAliasesAndUnsafePageNamesAreRejected() throws {
        try withLibrary { store, index in
            _ = try store.read()
            let sentinel = store.root.appendingPathComponent("outside.jpg")
            try Data([8]).write(to: sentinel)
            let link = store.images.appendingPathComponent("link.jpg")
            let directory = store.images.appendingPathComponent("not-a-page.jpg", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: sentinel)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            for name in ["../outside.jpg", "link.jpg", "not-a-page.jpg", "/", ".", ""] {
                #expect(throws: ScanStorageError.self) { _ = try ScanStorage.pageURL(in: store.images, name: name) }
                let row = ScanDocument(title: "Test", mode: .photo, pages: [ScanPage(imageFilename: name)])
                #expect(throws: ScanStorageError.self) { try store.removePages(of: row, keeping: []) }
            }
            try FileManager.default.createSymbolicLink(at: index, withDestinationURL: sentinel)
            #expect(throws: ScanStorageError.self) { try store.replace(with: []) }
            #expect(try Data(contentsOf: sentinel) == Data([8]))
            #expect(FileManager.default.fileExists(atPath: directory.path))
        }
    }

    @Test func pagesFromAnInterruptedFirstScanAreRecovered() throws {
        try withLibrary { store, index in
            _ = try store.read()
            let picture = try #require(UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
                .image { $0.fill(CGRect(x: 0, y: 0, width: 8, height: 8)) }.jpegData(compressionQuality: 0.9))
            let id = UUID()
            // Eleven pages prove the order is by number. The last page has no enhanced copy yet.
            for page in 0 ... 10 {
                try picture.write(to: store.images.appendingPathComponent("\(id.uuidString)-\(page)-original.jpg"))
                if page < 10 { try picture.write(to: store.images.appendingPathComponent("\(id.uuidString)-\(page)-enhanced.jpg")) }
            }
            let rows = try store.read()
            #expect(rows.map(\.id) == [id])
            #expect(rows[0].pages.map(\.imageFilename) == (0 ... 10).map { "\(id.uuidString)-\($0)-original.jpg" })
            #expect(rows[0].pages.last?.enhancedFilename == nil)
            #expect(!FileManager.default.fileExists(atPath: index.path))

            let new = ScanDocument(title: "New", mode: .photo)
            try store.replace(with: [new] + rows)
            #expect(try Set(store.read().map(\.id)) == [new.id, id])
            #expect(try FileManager.default.contentsOfDirectory(atPath: store.images.path).count == 21)
        }
    }

    @MainActor @Test func unreadablePhotosAreReportedNotDropped() throws {
        let picture = try #require(UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }.pngData())
        let mixed = try ScanLibrary.readableImages(from: [picture, Data("no".utf8), nil])
        #expect(mixed.images.count == 1)
        #expect(mixed.warning == "2 of 3 photos couldn’t be read and were left out. The rest were imported.")
        #expect(try ScanLibrary.readableImages(from: [picture]).warning == nil)
        #expect(throws: ScanLibraryError.self) { _ = try ScanLibrary.readableImages(from: [nil]) }
    }

    @Test func anExportBelongsToTheScanThatStartedIt() throws {
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("iOS/Views")
        let detail = try String(contentsOf: views.appendingPathComponent("DocumentDetailView.swift"), encoding: .utf8)
        #expect(detail.contains("@State private var exportedFile"))
        #expect(detail.contains(".onDisappear { exportTask?.cancel() }"))
        for name in ["ContentView.swift", "ScanSheets.swift"] {
            #expect(try !String(contentsOf: views.appendingPathComponent(name), encoding: .utf8).contains("exportedFile"))
        }
    }
}
