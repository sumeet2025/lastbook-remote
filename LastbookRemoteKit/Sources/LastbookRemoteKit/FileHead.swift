import Foundation

/// Result of `HEAD` on a library file. The share listener sends `Content-Length` and
/// `Last-Modified`, not an `ETag`.
public struct FileHead: Equatable, Hashable, Sendable, Codable {
    public var contentLength: Int64?
    public var lastModified: String?

    public init(contentLength: Int64? = nil, lastModified: String? = nil) {
        self.contentLength = contentLength
        self.lastModified = lastModified
    }

    /// True when a copy we already have still matches the host.
    /// If the host gives a Last-Modified, both that and the length (when present) must agree.
    /// If it only gives a length, the length must agree. If it gives neither, we cannot tell.
    public func matches(bytes: Int64, lastModified cached: String?) -> Bool {
        if let hostMod = lastModified, !hostMod.isEmpty {
            guard let cached, cached == hostMod else { return false }
            if let len = contentLength, len >= 0 { return len == bytes }
            return true
        }
        if let len = contentLength, len >= 0 { return len == bytes }
        return false
    }
}

/// Where Lastbook may later serve an H.264 copy of a library video.
///
/// The local iPad app reads `derived/video-compat/h264-v1/<id>.mp4`. That folder is not on
/// the share allowlist today (`derived/` is refused), so a probe will usually get 403 or 404.
public enum VideoSidecar: Sendable {
    public static let version = "h264-v1"

    /// Library paths to try, in order, when the original file cannot play on this device.
    public static func candidatePaths(itemID: String) -> [String] {
        let safe = itemID.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" || $0 == "." ? String($0) : "_" }.joined()
        guard !safe.isEmpty else { return [] }
        return [
            "derived/video-compat/\(version)/\(safe).mp4",
        ]
    }
}
