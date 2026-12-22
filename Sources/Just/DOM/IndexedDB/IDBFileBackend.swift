#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation

/// A binary property list per database. Replacing one file commits the whole transaction.
nonisolated public final class JustFileIndexedDB: JustIndexedDBBackend, @unchecked Sendable {
    private static let lock = NSLock()
    private let directory: URL

    public init(directory: URL) { self.directory = directory }

    private func component(_ value: String) -> String {
        #if canImport(CryptoKit)
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        #else
        PortableSHA.sha256(Array(value.utf8)).map { String(format: "%02x", $0) }.joined()
        #endif
    }

    private func folder(_ origin: String) -> URL {
        directory.appendingPathComponent(component(origin), isDirectory: true)
    }

    private func file(_ origin: String, _ name: String) -> URL {
        folder(origin).appendingPathComponent(component(name)).appendingPathExtension("plist")
    }

    private func read(_ url: URL) throws -> JustIDBDatabaseImage? {
        do { return try PropertyListDecoder().decode(JustIDBDatabaseImage.self, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    public func databaseNames(origin: String) throws -> [String] {
        Self.lock.lock(); defer { Self.lock.unlock() }
        do {
            let urls = try FileManager.default.contentsOfDirectory(at: folder(origin), includingPropertiesForKeys: nil)
            return try urls.filter { $0.pathExtension == "plist" }.compactMap { try read($0)?.name }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    /// The logical size of committed database files in this origin only. No database contents are decoded.
    public func bytes(origin: String) throws -> UInt64 {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let scope = folder(origin)
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        do {
            guard try scope.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { return 0 }
            let urls = try FileManager.default.contentsOfDirectory(at: scope, includingPropertiesForKeys: Array(keys))
            var total: UInt64 = 0
            for url in urls where url.pathExtension == "plist" && Self.isDigest(url.deletingPathExtension().lastPathComponent) {
                let info = try url.resourceValues(forKeys: keys)
                if info.isRegularFile == true, info.isSymbolicLink != true, let bytes = info.fileSize {
                    total += UInt64(clamping: bytes)
                }
            }
            return total
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return 0 }
    }

    private static func isDigest(_ name: String) -> Bool {
        name.utf8.count == 64 && name.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public func load(origin: String, name: String) throws -> JustIDBDatabaseImage? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        return try read(file(origin, name))
    }

    public func commit(origin: String, name: String, expectedRevision: UUID?, changes: [JustIDBChange]) throws -> UUID {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let url = file(origin, name)
        let image = try JustIDBDatabaseImage.applying(changes, to: read(url), name: name, expected: expectedRevision)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(image)
        try FileManager.default.createDirectory(at: folder(origin), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return image.revision
    }

    /// Clear website data in this backend's dedicated storage directory.
    /// Holds the commit lock so a transaction using the old revision cannot recreate a cleared database.
    public func removeAllDatabases() throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let files = FileManager.default
        let origins: [URL]
        do { origins = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return }
        for origin in origins where Self.isDigest(origin.lastPathComponent) {
            let type = try origin.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard type.isDirectory == true, type.isSymbolicLink != true else { continue }
            for db in try files.contentsOfDirectory(at: origin, includingPropertiesForKeys: [.isRegularFileKey])
                where db.pathExtension == "plist" && Self.isDigest(db.deletingPathExtension().lastPathComponent) {
                if try db.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { try files.removeItem(at: db) }
            }
            if try files.contentsOfDirectory(atPath: origin.path).isEmpty { try files.removeItem(at: origin) }
        }
    }

    public func delete(origin: String, name: String, expectedRevision: UUID?) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let url = file(origin, name)
        let image = try read(url)
        guard image?.revision == expectedRevision else { throw JustIDBStorageError.staleSnapshot }
        if image != nil { try FileManager.default.removeItem(at: url) }
    }
}
