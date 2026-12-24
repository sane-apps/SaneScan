import Foundation

enum ScanStorageError: LocalizedError {
    case unreadable, changed, unsafeFile, cleanup

    var errorDescription: String? {
        switch self {
        case .unreadable: "SaneScan couldn’t open your library. Your saved scans are still in place."
        case .changed: "Your library changed. Reopen SaneScan before making more changes."
        case .unsafeFile: "SaneScan couldn’t safely open this file."
        case .cleanup: "The scan was removed from the list, but a page file could not be removed."
        }
    }
}

/// Owned by the library on the main actor. Never infer an empty index from
/// an unreadable file. Keep the last good bytes in memory, not a second copy
/// of the user's recognized text on disk.
struct ScanStorage {
    let root: URL
    var images: URL { root.appendingPathComponent("Images", isDirectory: true) }
    var exports: URL { root.appendingPathComponent("Exports", isDirectory: true) }
    private var index: URL { root.appendingPathComponent("library.json") }

    private enum Snapshot {
        case unopened
        case loaded(Data?)
    }
    private var snapshot: Snapshot = .unopened

    init(root: URL) {
        self.root = root
    }

    mutating func read() throws -> [ScanDocument] {
        snapshot = .unopened
        for directory in [root, images, exports] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Self.requireDirectory(directory)
        }
        let bytes = try indexBytes()
        if bytes == nil {
            let names = try FileManager.default.contentsOfDirectory(atPath: images.path)
            guard !names.contains(where: { $0.lowercased().hasSuffix(".jpg") }) else {
                throw ScanStorageError.unreadable
            }
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let rows = try bytes.map { try decoder.decode([ScanDocument].self, from: $0) } ?? []
        guard Set(rows.map(\.id)).count == rows.count else { throw ScanStorageError.unreadable }
        snapshot = .loaded(bytes)
        return rows.sorted { $0.createdAt > $1.createdAt }
    }

    func checkWritable() throws {
        guard case let .loaded(expected) = snapshot else { throw ScanStorageError.unreadable }
        try Self.requireDirectory(root)
        guard try indexBytes() == expected else { throw ScanStorageError.changed }
    }

    mutating func replace(with rows: [ScanDocument]) throws {
        guard Set(rows.map(\.id)).count == rows.count else { throw ScanStorageError.changed }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(rows)
        try checkWritable()
        switch snapshot {
        case .unopened: throw ScanStorageError.unreadable
        case .loaded(nil): try Self.writeNew(data, to: index)
        case .loaded(.some): try data.write(to: index, options: .atomic)
        }
        snapshot = .loaded(data)
    }

    private func indexBytes() throws -> Data? {
        guard let type = try Self.fileType(index) else { return nil }
        guard type == .typeRegular else { throw ScanStorageError.unsafeFile }
        return try Data(contentsOf: index)
    }

    private static func fileType(_ url: URL) throws -> FileAttributeType? {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let type = attributes[.type] as? FileAttributeType else { throw ScanStorageError.unsafeFile }
            return type
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    private static func requireDirectory(_ url: URL) throws {
        guard try fileType(url) == .typeDirectory else { throw ScanStorageError.unsafeFile }
    }

    static func pageURL(in images: URL, name: String, existing: Bool = true) throws -> URL {
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
              !name.utf8.contains(0) else { throw ScanStorageError.unsafeFile }
        try requireDirectory(images.deletingLastPathComponent())
        try requireDirectory(images)
        let url = images.appendingPathComponent(name, isDirectory: false)
        if existing, try fileType(url) != .typeRegular { throw ScanStorageError.unsafeFile }
        return url
    }

    // The file enters the library only once it is complete. Even a collision
    // between choosing a name and the final move must preserve the first file.
    static func writeNew(_ data: Data, to url: URL) throws {
        let folder = url.deletingLastPathComponent()
        try requireDirectory(folder)
        guard try fileType(url) == nil else { throw CocoaError(.fileWriteFileExists) }
        let staging = folder.appendingPathComponent(".scan-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: staging) }
        let complete = staging.appendingPathComponent("payload")
        try data.write(to: complete, options: .withoutOverwriting)
        try FileManager.default.moveItem(at: complete, to: url)
    }

    func savePDF(_ data: Data, title: String) throws -> URL {
        try Self.requireDirectory(root)
        try Self.requireDirectory(exports)
        let stem = title.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        guard !stem.isEmpty, !stem.utf8.contains(0) else { throw ScanStorageError.unsafeFile }
        for n in 1...1000 {
            let name = n == 1 ? stem : "\(stem) (\(n))"
            let url = exports.appendingPathComponent(name + ".pdf")
            do {
                try Self.writeNew(data, to: url)
                return url
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// Only after the index commits. Use the stored row, never filenames
    /// supplied by a stale selection. Compare aliases on case-insensitive disks.
    func removePages(of removed: ScanDocument, keeping rows: [ScanDocument]) throws {
        func files(_ document: ScanDocument) -> [String] {
            document.pages.flatMap { [$0.imageFilename, $0.enhancedFilename].compactMap { $0 } }
        }
        let kept = Set(rows.flatMap(files).map { $0.lowercased() })
        var failed = false
        for name in Set(files(removed)) where !kept.contains(name.lowercased()) {
            do {
                let url = try Self.pageURL(in: images, name: name, existing: false)
                guard let type = try Self.fileType(url) else { continue }
                guard type == .typeRegular else { throw ScanStorageError.unsafeFile }
                try FileManager.default.removeItem(at: url)
            } catch {
                failed = true
            }
        }
        if failed { throw ScanStorageError.cleanup }
    }
}
