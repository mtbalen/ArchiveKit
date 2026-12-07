import CArchiveKit
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum ArchiveReader {
    /// Whether the file name has a supported archive extension.
    public static func supports(_ archive: URL) -> Bool {
        Format(rawValue: archive.pathExtension.lowercased()) != nil
    }

    /// Lists eligible members in archive order, without creating any output files.
    public static func entries(in archive: URL, limits: ArchiveLimits = .init()) throws -> [ArchiveEntry] {
        var entries: [ArchiveEntry] = []
        try scan(archive, limits: limits) { _, entry, _ in
            entries.append(entry)
            return true
        }
        return entries
    }

    /// Streams selected members to private temporary files. Each URL is valid only during its callback.
    public static func visitEntries(
        in archive: URL,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        limits: ArchiveLimits = .init(),
        shouldExtract: (ArchiveEntry) throws -> Bool = { _ in true },
        _ body: (ArchiveEntry, URL) throws -> Void
    ) throws {
        try scan(archive, limits: limits) { reader, entry, remainingBytes in
            if try shouldExtract(entry) {
                try withTemporaryFile(for: entry, in: temporaryDirectory) { file, url in
                    try extract(from: reader, to: file, limits: limits, remainingBytes: &remainingBytes)
                    try file.close()
                    try body(entry, url)
                }
            }
            return true
        }
    }

    /// Finds a previously listed member and supplies a temporary file for the duration of the callback.
    public static func withExtractedEntry<Result>(
        _ entry: ArchiveEntry,
        in archive: URL,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        limits: ArchiveLimits = .init(),
        _ body: (URL) throws -> Result
    ) throws -> Result {
        var result: Result?
        try scan(archive, limits: limits) { reader, candidate, remainingBytes in
            guard candidate.ordinal <= entry.ordinal else { return false }
            guard candidate == entry else { return true }

            result = try withTemporaryFile(for: candidate, in: temporaryDirectory) { file, url in
                try extract(from: reader, to: file, limits: limits, remainingBytes: &remainingBytes)
                try file.close()
                return try body(url)
            }
            return false
        }
        guard let result else { throw ArchiveError.entryUnavailable(entry) }
        return result
    }

    private enum Format: String {
        case zip
        case sevenZip = "7z"
        case rar

        func configure(_ reader: OpaquePointer) throws {
            try check(archive_read_support_filter_none(reader), on: reader)
            switch self {
            case .zip:
                try check(archive_read_support_format_zip(reader), on: reader)
            case .sevenZip:
                try check(archive_read_support_format_7zip(reader), on: reader)
            case .rar:
                try check(archive_read_support_format_rar(reader), on: reader)
                try check(archive_read_support_format_rar5(reader), on: reader)
            }
        }
    }

    private static func scan(
        _ archive: URL,
        limits: ArchiveLimits,
        visit: (OpaquePointer, ArchiveEntry, inout Int64) throws -> Bool
    ) throws {
        guard archive.isFileURL, let format = Format(rawValue: archive.pathExtension.lowercased()) else {
            throw ArchiveError.unsupportedFormat(archive.lastPathComponent)
        }
        guard limits.maximumArchiveBytes > 0, limits.maximumEntries > 0,
              limits.maximumEntryBytes > 0, limits.maximumExpandedBytes > 0,
              limits.maximumPathBytes > 0 else {
            throw ArchiveError.invalidLimits
        }
        try Task.checkCancellation()

        let descriptor = try archive.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw POSIXError(.EINVAL) }
            let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
            guard descriptor >= 0 else { throw posixError() }
            return descriptor
        }
        defer { _ = close(descriptor) }

        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0 else { throw posixError() }
        guard (metadata.st_mode & S_IFMT) == S_IFREG else {
            throw ArchiveError.invalidArchive("The source must be a regular file.")
        }
        guard metadata.st_size <= limits.maximumArchiveBytes else { throw ArchiveError.limitExceeded(.archiveBytes) }
        guard let reader = archive_read_new() else { throw ArchiveError.invalidArchive("Could not allocate a reader.") }
        defer { _ = archive_read_free(reader) }
        try format.configure(reader)
        try check(archive_read_open_fd(reader, descriptor, 64 * 1_024), on: reader)

        var ordinal = 0
        var remainingBytes = limits.maximumExpandedBytes
        while true {
            try Task.checkCancellation()
            var header: OpaquePointer?
            let status = archive_read_next_header(reader, &header)
            if status == ARCHIVE_EOF { return }
            try check(status, on: reader)
            guard let header else { throw ArchiveError.invalidArchive("Missing entry header.") }
            guard ordinal < limits.maximumEntries else { throw ArchiveError.limitExceeded(.entries) }
            ordinal += 1

            let size = try declaredSize(of: header, limits: limits)
            let beforeEntry = remainingBytes
            guard (size ?? 0) <= remainingBytes else { throw ArchiveError.limitExceeded(.expandedBytes) }

            if archive_entry_filetype(header) == S_IFREG,
               archive_entry_hardlink(header) == nil, archive_entry_symlink(header) == nil,
               archive_entry_is_encrypted(header) <= 0,
               let path = try relativePath(of: header, maximumBytes: limits.maximumPathBytes) {
                let entry = ArchiveEntry(ordinal: ordinal, relativePath: path, uncompressedSize: size)
                if try !visit(reader, entry, &remainingBytes) { return }
            }

            // Charge the larger of the declared and extracted sizes once for this header.
            remainingBytes = min(remainingBytes, beforeEntry - (size ?? 0))
            try check(archive_read_data_skip(reader), on: reader)
        }
    }

    private static func declaredSize(of header: OpaquePointer, limits: ArchiveLimits) throws -> Int64? {
        guard archive_entry_size_is_set(header) != 0 else { return nil }
        let size = archive_entry_size(header)
        guard size >= 0 else { throw ArchiveError.invalidArchive("An entry has a negative size.") }
        guard size <= limits.maximumEntryBytes else { throw ArchiveError.limitExceeded(.entryBytes) }
        return size
    }

    private static func relativePath(of header: OpaquePointer, maximumBytes: Int) throws -> String? {
        guard let name = archive_entry_pathname_utf8(header) ?? archive_entry_pathname(header) else { return nil }
        let length = strnlen(name, maximumBytes)
        if length == maximumBytes, name[length] != 0 { throw ArchiveError.limitExceeded(.pathBytes) }
        guard let path = String(validatingCString: name),
              !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }

        let components = path.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: false)
            .drop(while: { $0 == "." })
        guard let first = components.first,
              !components.contains(where: { $0.isEmpty || $0 == ".." || $0 == "." }) else { return nil }
        if let letter = first.utf8.first, (65...90).contains(letter) || (97...122).contains(letter),
           first.utf8.dropFirst().first == 58 { return nil }
        return components.joined(separator: "/")
    }

    private static func withTemporaryFile<Result>(
        for entry: ArchiveEntry,
        in directory: URL,
        _ body: (FileHandle, URL) throws -> Result
    ) throws -> Result {
        guard directory.isFileURL else { throw POSIXError(.EINVAL) }
        let templateURL = directory.appendingPathComponent("ArchiveKit.XXXXXXXX")
        let privateDirectory = try templateURL.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw POSIXError(.EINVAL) }
            var template = Array(UnsafeBufferPointer(start: path, count: strlen(path) + 1))
            return try template.withUnsafeMutableBufferPointer { buffer in
                guard let path = mkdtemp(buffer.baseAddress) else { throw posixError() }
                return URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil)
            }
        }
        defer { try? FileManager.default.removeItem(at: privateDirectory) }

        let pathExtension = entry.pathExtension
        var url = privateDirectory.appendingPathComponent("member", isDirectory: false)
        if !pathExtension.isEmpty, pathExtension.utf8.count <= 64,
           pathExtension.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) {
            url.appendPathExtension(pathExtension)
        }
        let file = try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw POSIXError(.EINVAL) }
            let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw posixError() }
            return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        }
        return try body(file, url)
    }

    private static func extract(
        from reader: OpaquePointer,
        to file: FileHandle,
        limits: ArchiveLimits,
        remainingBytes: inout Int64
    ) throws {
        var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
        var entryBytes: Int64 = 0
        while true {
            try Task.checkCancellation()
            let count = buffer.withUnsafeMutableBytes { archive_read_data(reader, $0.baseAddress, $0.count) }
            if count == 0 { return }
            guard count > 0 else { throw readerError(reader) }
            guard count <= limits.maximumEntryBytes - entryBytes else { throw ArchiveError.limitExceeded(.entryBytes) }
            guard count <= remainingBytes else { throw ArchiveError.limitExceeded(.expandedBytes) }
            try file.write(contentsOf: Data(buffer.prefix(count)))
            entryBytes += Int64(count)
            remainingBytes -= Int64(count)
        }
    }

    private static func check(_ status: Int32, on reader: OpaquePointer) throws {
        guard status == ARCHIVE_OK else { throw readerError(reader) }
    }

    private static func readerError(_ reader: OpaquePointer) -> ArchiveError {
        ArchiveError.invalidArchive(archive_error_string(reader).map { String(cString: $0) } ?? "Unknown libarchive error.")
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
