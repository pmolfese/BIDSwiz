// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Testing

@Suite("Archive extraction")
struct ArchiveExtractionTests {
    private let fixture: ArchiveFixture
    private let content = Data("scan".utf8)
    private let quiet = NativeProgress { _ in }

    init() throws { fixture = try ArchiveFixture() }

    @Test("Extraction preserves every DICOM and counts expanded bytes and entries", arguments: ArchiveFixture.Format.allCases)
    func roundTrip(format: ArchiveFixture.Format) throws {
        let (workspace, _) = ReviewFixture.anatomicalStudy()
        try fixture.writeStudy(workspace)
        let archive = try fixture.makeArchive(format)
        let destination = fixture.root.appendingPathComponent("extracted")
        var bytes: Int64 = 0, entries = 0
        try NativeArchive.extract(archive, into: destination, bytes: &bytes, entries: &entries, progress: quiet)
        var expectedBytes: Int64 = 0
        for row in workspace.series {
            for slice in 0..<8 {
                let path = "series\(row.number)/\(slice).dcm"
                let expected = try Data(contentsOf: fixture.inputs.appendingPathComponent(path))
                let actual = try Data(contentsOf: destination.appendingPathComponent(path))
                #expect(actual == expected, "\(format.rawValue) member \(path)")
                expectedBytes += Int64(expected.count)
            }
        }
        #expect(bytes == expectedBytes)
        #expect(entries == 46)
    }

    @Test("A multi-chunk file with an escaped name fits at the exact limits")
    func inclusiveLimits() throws {
        let name = "  café\t[1]\nscan.dcm"
        let payload = Data((0..<160_000).map { UInt8(truncatingIfNeeded: $0) })
        try payload.write(to: fixture.inputs.appendingPathComponent(name))
        let archive = try fixture.makeArchive(.tar, paths: [name])
        let destination = fixture.root.appendingPathComponent("extracted")
        var bytes = NativeArchive.byteLimit - Int64(payload.count), entries = NativeArchive.entryLimit - 1
        try NativeArchive.extract(archive, into: destination, bytes: &bytes, entries: &entries, progress: quiet)
        #expect(try Data(contentsOf: destination.appendingPathComponent(name)) == payload)
        #expect(bytes == NativeArchive.byteLimit)
        #expect(entries == NativeArchive.entryLimit)
    }

    private func expectRejection(_ archive: URL, usedBytes: Int64 = 0, usedEntries: Int = 0) {
        let destination = fixture.root.appendingPathComponent(UUID().uuidString)
        var bytes = usedBytes, entries = usedEntries
        #expect(throws: (any Error).self) {
            try NativeArchive.extract(archive, into: destination, bytes: &bytes, entries: &entries, progress: quiet)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(bytes == usedBytes)
        #expect(entries == usedEntries)
    }

    @Test("Extraction enforces the selection's remaining byte and entry budgets")
    func exhaustedBudget() throws {
        let archive = fixture.root.appendingPathComponent("single.zip")
        try ArchiveFixture.zip("one.dcm", contents: content).write(to: archive)
        expectRejection(archive, usedBytes: NativeArchive.byteLimit - 3)
        expectRejection(archive, usedEntries: NativeArchive.entryLimit)
    }

    @Test("Invalid member paths and symbolic links are rejected", arguments: [
        ("../escape", UInt32(0o100600)), ("/absolute", 0o100600), ("folder\\..\\escape", 0o100600),
        ("volume:name", 0o100600), ("link", 0o120777)
    ])
    func invalidMember(name: String, mode: UInt32) throws {
        let archive = fixture.root.appendingPathComponent("single.zip")
        try ArchiveFixture.zip(name, contents: content, mode: mode).write(to: archive)
        expectRejection(archive)
    }

    @Test("A corrupt ZIP member is rejected")
    func corruptMember() throws {
        let name = "one.dcm"
        var corrupt = ArchiveFixture.zip(name, contents: content)
        corrupt[30 + name.utf8.count] ^= 0xff
        let archive = fixture.root.appendingPathComponent("single.zip")
        try corrupt.write(to: archive)
        expectRejection(archive)
    }

    @Test("A repeated TAR member is rejected")
    func duplicateMember() throws {
        try content.write(to: fixture.inputs.appendingPathComponent("scan"))
        expectRejection(try fixture.makeArchive(.tar, paths: ["scan", "scan"]))
    }

    @Test("Mac metadata entries also consume the selection's budgets")
    func metadataBudget() throws {
        let metadata = fixture.inputs.appendingPathComponent("__MACOSX")
        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        try content.write(to: metadata.appendingPathComponent("._scan"))
        try content.write(to: fixture.inputs.appendingPathComponent("scan"))
        let archive = try fixture.makeArchive(.zip, paths: ["scan", "__MACOSX/._scan"])
        expectRejection(archive, usedEntries: NativeArchive.entryLimit - 1)
        expectRejection(archive, usedBytes: NativeArchive.byteLimit - Int64(content.count))
    }

    @Test("Hard links are rejected")
    func hardLink() throws {
        let original = fixture.inputs.appendingPathComponent("scan")
        try content.write(to: original)
        try FileManager.default.linkItem(at: original, to: fixture.inputs.appendingPathComponent("hardlink"))
        expectRejection(try fixture.makeArchive(.tgz, paths: ["scan", "hardlink"]))
    }

    @Test("FIFOs are rejected")
    func fifoMember() throws {
        let fifo = fixture.inputs.appendingPathComponent("fifo")
        try #require(mkfifo(fifo.path, 0o600) == 0)
        expectRejection(try fixture.makeArchive(.tar, paths: ["fifo"]))
    }
}
