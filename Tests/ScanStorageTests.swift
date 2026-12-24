@testable import SaneScan
import Foundation
import Testing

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
}
