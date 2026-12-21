// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Testing

@Suite("Downloaded XNAT sessions")
struct XNATDownloadedSessionsTests {
    private func indexed(_ root: URL, folder: String = "session-001", archive: String = "DICOM/scan-001.zip") throws -> URL {
        let download = root.appendingPathComponent("XNAT-example")
        try FileManager.default.createDirectory(at: download, withIntermediateDirectories: true)
        let index: [[String: Any]] = [["folder": folder, "sessionID": "E1", "label": "Example", "project": "Study A",
                                      "scans": [["id": "7", "archive": archive]]]]
        try JSONSerialization.data(withJSONObject: index).write(to: download.appendingPathComponent("index.json"))
        return download
    }

    @Test("Selecting scans excludes missing siblings and never widens or changes saved data")
    func scanSelection() throws {
        let fixture = try ArchiveFixture()
        let folder = fixture.root.appendingPathComponent("session")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let archive = folder.appendingPathComponent("scan15.zip")
        let original = Data("saved ZIP".utf8)
        try original.write(to: archive)
        let session = XNATDownloadedSession(folder: folder, label: "Session", sessionID: "E1", project: "P",
            scans: [.init(id: "13", archive: "scan13.zip"), .init(id: "15", archive: "scan15.zip"),
                    .init(id: "99", archive: "scan99.zip")], downloaded: Date(), bytes: 9, missing: 2)
        let subset = try session.selectingArchives(["scan15.zip"])
        #expect(subset.scans.map(\.id) == ["15"])
        #expect(subset.ready && subset.bytes == Int64(original.count))
        #expect(try subset.archives() == [archive])
        #expect(subset.importID != session.importID)
        #expect(try session.selectingArchives(["scan15.zip"]).importID == subset.importID)
        #expect(throws: (any Error).self) { try session.selectingArchives([]) }
        #expect(throws: (any Error).self) { try session.selectingArchives(["unknown.zip"]) }
        #expect(throws: (any Error).self) { try session.selectingArchives(["scan13.zip", "scan15.zip"]) }
        #expect(session.scans.count == 3 && session.missing == 2)
        #expect(try Data(contentsOf: archive) == original)
    }

    @Test("Finds indexed and legacy sessions, skips partial downloads and reports missing ZIPs")
    func discovery() throws {
        let fixture = try ArchiveFixture()
        let fm = FileManager.default
        let download = try indexed(fixture.root)
        var listing = try XNATDownloadedSessions.list(in: fixture.root)
        let missing = try #require(listing.sessions.first)
        #expect(listing.sessions.count == 1 && missing.missing == 1 && !missing.ready)
        #expect(throws: (any Error).self) { try missing.archives() }
        let dicom = download.appendingPathComponent("session-001/DICOM")
        try fm.createDirectory(at: dicom, withIntermediateDirectories: true)
        try Data("archive".utf8).write(to: dicom.appendingPathComponent("scan-001.zip"))
        for name in ["XNAT-legacy", ".hidden.partial", "XNAT-pending.partial", "Unrelated"] {
            let folder = fixture.root.appendingPathComponent(name)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("zip".utf8).write(to: folder.appendingPathComponent("scan-001.zip"))
        }
        listing = try XNATDownloadedSessions.list(in: fixture.root)
        #expect(listing.sessions.count == 2 && listing.skipped == 0)
        let session = try #require(listing.sessions.first { $0.sessionID == "E1" })
        #expect(session.label == "Example" && session.project == "Study A")
        #expect(session.scans.map(\.id) == ["7"] && session.bytes == 7 && session.ready)
        #expect(session.scans[0].description == nil && session.scans[0].label == "Scan 7")
        let files = try session.archives()
        #expect(files.count == 1 && files[0].lastPathComponent == "scan-001.zip")
        try fm.removeItem(at: files[0])
        #expect(throws: (any Error).self) { try session.archives() }
        #expect(try XNATDownloadedSessions.list(in: fixture.root.appendingPathComponent("absent")).sessions.isEmpty)
    }

    @Test("Completion selects only sessions in the newly published download, even with duplicate session IDs")
    func completionSelection() throws {
        let fixture = try ArchiveFixture()
        let download = try indexed(fixture.root)
        let older = fixture.root.appendingPathComponent("XNAT-older")
        try FileManager.default.copyItem(at: download, to: older)
        let listing = try XNATDownloadedSessions.list(in: fixture.root)
        #expect(listing.sessions.count == 2)
        let selected = listing.selection(in: download)
        #expect(selected.count == 1)
        #expect(selected.isDisjoint(with: listing.selection(in: older)))
        #expect(listing.selection(in: fixture.root).isEmpty)
    }

    @Test("Invalid indexes and escaping paths cannot introduce arbitrary local inputs")
    func malformed() throws {
        let fixture = try ArchiveFixture()
        for path in ["../outside.zip", "/outside.zip", "DICOM/../../outside.zip", "DICOM/image.dcm"] {
            _ = try indexed(fixture.root, archive: path)
            let listing = try XNATDownloadedSessions.list(in: fixture.root)
            #expect(listing.sessions.isEmpty && listing.skipped == 1)
        }
        let download = try indexed(fixture.root)
        try FileManager.default.createSymbolicLink(at: download.appendingPathComponent("session-001"),
                                                   withDestinationURL: fixture.inputs)
        let listing = try XNATDownloadedSessions.list(in: fixture.root)
        #expect(listing.sessions.isEmpty && listing.skipped == 1)
        try Data("not JSON".utf8).write(to: download.appendingPathComponent("index.json"))
        #expect(try XNATDownloadedSessions.list(in: fixture.root).skipped == 1)
    }

    @Test("Batch staging extracts all scans together and leaves downloaded archives untouched")
    func staging() throws {
        let fixture = try ArchiveFixture()
        let fm = FileManager.default
        try Data("DICOM fixture".utf8).write(to: fixture.inputs.appendingPathComponent("image.dcm"))
        let archive = try fixture.makeArchive(.zip)
        let download = try indexed(fixture.root)
        let directory = download.appendingPathComponent("session-001/DICOM")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let saved = directory.appendingPathComponent("scan-001.zip")
        try fm.copyItem(at: archive, to: saved)
        let original = try Data(contentsOf: saved)
        try fm.copyItem(at: archive, to: directory.appendingPathComponent("scan-002.zip"))
        let rows: [[String: Any]] = [["folder": "session-001", "sessionID": "E1", "label": "Example", "project": "Study A",
                                    "scans": [["id": "7", "archive": "DICOM/scan-001.zip"],
                                              ["id": "8", "archive": "DICOM/scan-002.zip"]]]]
        try JSONSerialization.data(withJSONObject: rows).write(to: download.appendingPathComponent("index.json"))
        let listing = try XNATDownloadedSessions.list(in: fixture.root)
        let session = try #require(listing.sessions.first)
        let staging = fixture.root.appendingPathComponent("staged/input")
        try session.stage(into: staging, progress: NativeProgress { _ in })
        #expect(try String(contentsOf: staging.appendingPathComponent("scan-0/image.dcm"), encoding: .utf8) == "DICOM fixture")
        #expect(try String(contentsOf: staging.appendingPathComponent("scan-1/image.dcm"), encoding: .utf8) == "DICOM fixture")
        try fm.removeItem(at: staging.deletingLastPathComponent())
        #expect(try Data(contentsOf: saved) == original)
        try Data("invalid zip".utf8).write(to: saved)
        #expect(throws: (any Error).self) { try session.stage(into: staging, progress: NativeProgress { _ in }) }
        #expect(!fm.fileExists(atPath: staging.path))
        #expect(fm.fileExists(atPath: saved.path))
    }
}
