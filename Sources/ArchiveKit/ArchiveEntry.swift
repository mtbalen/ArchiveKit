import Foundation

/// A regular, unencrypted member with a safe, relative path inside an archive.
public struct ArchiveEntry: Hashable, Sendable {
    /// The member's one-based position among all archive headers, including skipped entries.
    public let ordinal: Int
    public let relativePath: String
    /// The size reported by the archive header, when present.
    public let uncompressedSize: Int64?

    public var pathExtension: String {
        (relativePath as NSString).pathExtension
    }

    public func citation(in archive: URL) -> String {
        citation(in: archive.lastPathComponent)
    }

    public func citation(in archiveName: String) -> String {
        "\(archiveName) › \(relativePath)"
    }
}

/// Limits applied independently to each archive read.
public struct ArchiveLimits: Sendable {
    public let maximumArchiveBytes: Int64
    public let maximumEntries: Int
    public let maximumEntryBytes: Int64
    public let maximumExpandedBytes: Int64
    public let maximumPathBytes: Int

    public init(
        maximumArchiveBytes: Int64 = 16 * 1_024 * 1_024 * 1_024,
        maximumEntries: Int = 100_000,
        maximumEntryBytes: Int64 = 2 * 1_024 * 1_024 * 1_024,
        maximumExpandedBytes: Int64 = 64 * 1_024 * 1_024 * 1_024,
        maximumPathBytes: Int = 4_096
    ) {
        self.maximumArchiveBytes = maximumArchiveBytes
        self.maximumEntries = maximumEntries
        self.maximumEntryBytes = maximumEntryBytes
        self.maximumExpandedBytes = maximumExpandedBytes
        self.maximumPathBytes = maximumPathBytes
    }
}

public enum ArchiveError: LocalizedError, Equatable, Sendable {
    public enum Limit: String, Sendable {
        case archiveBytes = "archive file size"
        case entries = "entry count"
        case entryBytes = "entry size"
        case expandedBytes = "total expanded size"
        case pathBytes = "entry path length"
    }

    case unsupportedFormat(String)
    case invalidLimits
    case limitExceeded(Limit)
    case invalidArchive(String)
    case entryUnavailable(ArchiveEntry)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let fileName): "Unsupported archive format for \(fileName)."
        case .invalidLimits: "Archive limits must be positive."
        case .limitExceeded(let limit): "The archive exceeded the \(limit.rawValue) limit."
        case .invalidArchive(let detail): "Could not read the archive. \(detail)"
        case .entryUnavailable(let entry): "The archive member \(entry.relativePath) at position \(entry.ordinal) is unavailable."
        }
    }
}
