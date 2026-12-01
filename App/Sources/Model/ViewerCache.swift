import Foundation
import LastbookRemoteKit

/// Temporary copies of documents being viewed (PDFKit needs a file or the whole data; it cannot add
/// the access header). Lives in Caches, so iOS may purge it; "Clear cache" empties it. This is not
/// Save for offline: nothing here is listed in Downloaded.
final class ViewerCache: @unchecked Sendable {
    static let shared = ViewerCache()

    let folder: URL
    /// Keep the folder under this size by deleting the oldest files.
    let limit: Int64 = 500 * 1024 * 1024
    static let chunkSize: Int64 = 8 * 1024 * 1024

    init() {
        folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Viewing", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func file(for item: LibraryItem, server: UUID, client: LastbookClient) async throws -> URL {
        guard let path = item.path else { throw LastbookError.notFound("This item has no file.") }
        let ext = (path as NSString).pathExtension
        let name = "\(server.uuidString)-\(Self.hash(item.id + "|" + path))" + (ext.isEmpty ? "" : ".\(ext)")
        let dest = folder.appendingPathComponent(name)
        let metaURL = folder.appendingPathComponent(name + ".meta")

        var remote: FileHead?
        do {
            remote = try await client.head(path: path)
        } catch let e as LastbookError where e.isConnectivity || e == .timedOut {
            if FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: dest.path)
                return dest
            }
            throw e
        }

        if FileManager.default.fileExists(atPath: dest.path) {
            let localBytes = Self.size(of: dest)
            let cached = Self.loadHead(metaURL)
            if let remote, remote.matches(bytes: localBytes, lastModified: cached?.lastModified) {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: dest.path)
                return dest
            }
        }

        let part = folder.appendingPathComponent(name + ".part")
        var done = Self.size(of: part)
        var total = remote?.contentLength ?? -1
        if !FileManager.default.fileExists(atPath: part.path) {
            _ = FileManager.default.createFile(atPath: part.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        try handle.seekToEnd()
        while total < 0 || done < total {
            try Task.checkCancellation()
            let want = total > 0 ? min(Self.chunkSize, total - done) : Self.chunkSize
            let (data, reported) = try await client.range(path: path, from: done, count: want)
            if let r = reported, r > 0, total <= 0 { total = r }
            if data.isEmpty { break }
            try handle.write(contentsOf: data)
            done += Int64(data.count)
            if total < 0 && Int64(data.count) < want { break }
        }
        try handle.synchronize()
        try handle.close()
        if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
        try FileManager.default.moveItem(at: part, to: dest)
        if let remote {
            Self.saveHead(remote, to: metaURL)
        }
        trim()
        return dest
    }

    func clear() {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func trim() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return }
        var entries = files.compactMap { url -> (URL, Int64, Date)? in
            if url.pathExtension == "meta" || url.pathExtension == "part" { return nil }
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, Int64(v.fileSize ?? 0), v.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        entries.sort { $0.2 < $1.2 }
        for e in entries where total > limit {
            try? FileManager.default.removeItem(at: e.0)
            try? FileManager.default.removeItem(at: e.0.appendingPathExtension("meta"))
            total -= e.1
        }
    }

    static func size(of url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    static func loadHead(_ url: URL) -> FileHead? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(FileHead.self, from: data)
    }

    static func saveHead(_ head: FileHead, to url: URL) {
        if let data = try? JSONEncoder().encode(head) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func hash(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 36)
    }
}
