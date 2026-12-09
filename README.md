# ArchiveKit

ArchiveKit lists and extracts individual members of ZIP, 7z, RAR4 and RAR5 disclosure bundles. It uses the macOS system libarchive and requires Swift 6.1 and macOS 14 or later. Add `.package(url: "https://github.com/mtbalen/ArchiveKit", exact: "0.1.0")` and the `ArchiveKit` product to a SwiftPM consumer.

## Indexing an archive

Use `visitEntries` to dispatch members to the same readers used for ordinary files. Pass the original extension for format selection and keep the citation and archive member identity for search results.

```swift
import ArchiveKit
import Foundation

func indexArchive(
    _ archive: URL,
    supportedExtensions: Set<String>,
    readDocument: (URL, String) throws -> String?,
    stageDocument: (ArchiveEntry, String, String) throws -> Void
) throws {
    try ArchiveReader.visitEntries(in: archive, shouldExtract: { entry in
        supportedExtensions.contains(entry.pathExtension.lowercased())
    }) { entry, temporaryURL in
        if let text = try readDocument(temporaryURL, entry.pathExtension) {
            try stageDocument(entry, entry.citation(in: archive), text)
        }
    }
}
```

For example, a result from `Bundle.7z` can display `Bundle.7z › Reports/Survey.pdf`. Store the archive's identifier and version together with the member's `ordinal`, since duplicate member paths can occur in the same archive. The ordinal is one-based and includes skipped headers. Keep `relativePath` for display and `uncompressedSize` if you need to compare member metadata.

Callbacks are delivered as the scan progresses. If the archive fails later or the callback throws, earlier callbacks may already have staged records. Use the host's transaction or staging mechanism to make an index update atomic.

Use `entries(in:)` for a listing and `withExtractedEntry(_:in:_:)` to open a previously listed member. Check the archive version before reopening a saved member. The lookup compares the ordinal, path and declared size, then stops after extracting the match.

## Extraction behavior

The reader visits regular, unencrypted files with safe relative paths. It skips directories, links, special files and names that are absolute, traverse parent directories or contain invalid text. It normalizes path separators to `/` and strips leading `./` components. Password-protected archive headers, multi-volume archives and compression methods unsupported by the system libarchive may produce a read error.

Each selected member is streamed to a private directory under the provided `temporaryDirectory`, which defaults to the system temporary directory. The file uses an opaque basename and retains the original extension when it is at most 64 ASCII alphanumeric characters. Extracted URLs are valid only while the synchronous callback runs. ArchiveKit removes the temporary directory on callback exit, including when the callback throws.

`ArchiveLimits` bounds the source size at open, number of archive headers processed, eligible member path length, per-member expanded size and cumulative expanded size. The default limits are 16 GiB source size, 100,000 headers, 4,096 UTF-8 bytes per eligible path, 2 GiB per member and 64 GiB total expanded size. Each scanned header is charged its declared expanded size, including skipped headers. For extracted members the reader also checks actual streamed bytes and charges the greater of the two sizes. Limits apply per scan and take effect as headers and data are read. Solid compression can require library work even when a member is skipped.

## Tests

Run `swift test`. The fixtures contain original sample text in Deflate ZIP, 7z, and stored RAR4 and RAR5 layouts. The RAR fixtures were built using the published format specifications. [RAR4 technical note](https://github.com/php/pecl-file_formats-rar/blob/master/technote.txt) · [RAR5 technical note](https://www.rarlab.com/technote.htm)

## Licence

MIT. See [LICENSE](LICENSE).
