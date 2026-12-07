import ArchiveKit
import Foundation
import Testing

struct ArchiveReaderTests {
    @Test func testReadsSevenZipAndBothRarVariants() throws {
        for (name, ext) in [("disclosure", "7z"), ("disclosure-rar4", "rar"), ("disclosure-rar5", "rar")] {
            let archive = try fixture(name, ext)
            #expect(ArchiveReader.supports(archive))
            let entries = try ArchiveReader.entries(in: archive)
            #expect(entries.map(\.relativePath) == ["Disclosure/Report.TXT", "Disclosure/Notes.txt"])
            #expect(entries.map(\.uncompressedSize) == [13, 14])

            var extracted: [String] = []
            try ArchiveReader.visitEntries(in: archive) { entry, url in
                #expect(url.pathExtension == entry.pathExtension)
                extracted.append(try String(contentsOf: url, encoding: .utf8))
            }
            #expect(extracted == ["First report\n", "Second report\n"])
        }
    }

    @Test func testZipPreservesPathsAndDistinctDuplicateMembers() throws {
        let archive = try fixture("disclosure", "zip")
        let entries = try ArchiveReader.entries(in: archive)
        #expect(entries.map(\.relativePath) == [
            "Disclosure/Report.TXT", "Disclosure/Notes.txt", "Disclosure/café.txt",
            "Disclosure/Report.TXT", "Disclosure/empty.txt",
        ])
        #expect(entries.first?.citation(in: archive) == "disclosure.zip › Disclosure/Report.TXT")
        #expect(entries.first?.citation(in: "B01") == "B01 › Disclosure/Report.TXT")

        let reports = entries.filter { $0.relativePath.hasSuffix("/Report.TXT") }
        #expect(reports.map(\.ordinal) == [2, 5])
        let reportContents = try reports.map { entry in
            try ArchiveReader.withExtractedEntry(entry, in: archive) { url in
                try String(contentsOf: url, encoding: .utf8)
            }
        }
        #expect(reportContents == ["First report\n", "Duplicate report\n"])
    }

    @Test func testVisitFiltersBeforeCreatingFilesAndCleansAfterFailure() throws {
        let archive = try fixture("disclosure", "zip")
        let temporaryDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        var temporaryURL: URL?
        var filteredPaths: [String] = []
        try ArchiveReader.visitEntries(in: archive, temporaryDirectory: temporaryDirectory, shouldExtract: { entry in
            let contents = try FileManager.default.contentsOfDirectory(atPath: temporaryDirectory.path)
            #expect(contents.isEmpty)
            filteredPaths.append(entry.relativePath)
            return entry.relativePath.hasSuffix("/empty.txt")
        }) { entry, url in
            #expect(entry.relativePath == "Disclosure/empty.txt")
            #expect(url.lastPathComponent == "member.txt")
            let data = try Data(contentsOf: url)
            #expect(data.isEmpty)
            temporaryURL = url
        }
        #expect(filteredPaths.count == 5)
        #expect(!FileManager.default.fileExists(atPath: try #require(temporaryURL).path))

        enum CallbackError: Error { case stop }
        #expect(throws: CallbackError.stop) {
            try ArchiveReader.visitEntries(in: archive, temporaryDirectory: temporaryDirectory) { _, url in
                temporaryURL = url
                throw CallbackError.stop
            }
        }
        #expect(!FileManager.default.fileExists(atPath: try #require(temporaryURL).path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: temporaryDirectory.path).isEmpty)
    }

    @Test func testLimitsApplyToSkippedEntriesAndMayEndAVisitAfterDelivery() throws {
        let archive = try fixture("disclosure", "7z")
        for (limits, limit) in [
            (ArchiveLimits(maximumArchiveBytes: 1), ArchiveError.Limit.archiveBytes),
            (ArchiveLimits(maximumEntries: 1), .entries),
            (ArchiveLimits(maximumEntryBytes: 12), .entryBytes),
            (ArchiveLimits(maximumExpandedBytes: 26), .expandedBytes),
            (ArchiveLimits(maximumPathBytes: 10), .pathBytes),
        ] {
            #expect(throws: ArchiveError.limitExceeded(limit)) {
                _ = try ArchiveReader.entries(in: archive, limits: limits)
            }
        }

        var delivered: [String] = []
        #expect(throws: ArchiveError.limitExceeded(.expandedBytes)) {
            try ArchiveReader.visitEntries(in: archive, limits: .init(maximumExpandedBytes: 26)) { entry, _ in
                delivered.append(entry.relativePath)
            }
        }
        #expect(delivered == ["Disclosure/Report.TXT"])

        try ArchiveReader.visitEntries(in: archive, limits: .init(maximumExpandedBytes: 27)) { _, _ in }
    }

    @Test func testEmptyArchiveAndUnavailableMember() throws {
        let empty = try fixture("empty", "zip")
        #expect(try ArchiveReader.entries(in: empty) == [])
        let entry = try #require(ArchiveReader.entries(in: fixture("disclosure", "zip")).first)
        #expect(throws: ArchiveError.entryUnavailable(entry)) {
            try ArchiveReader.withExtractedEntry(entry, in: empty) { _ in }
        }
    }

    private func fixture(_ name: String, _ pathExtension: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: pathExtension, subdirectory: "Fixtures"))
    }
}
