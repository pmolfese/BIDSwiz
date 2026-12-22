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

extension XNATDownloadedSessionsTests {
    private func savedPair(in root: URL) throws -> URL {
        let folder = root.appendingPathComponent("XNAT-2026-12-22T102030Z-ABCD1234")
        let rows = try ["session-001", "session-002"].map { name -> [String: Any] in
            let directory = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: directory.appendingPathComponent("DICOM"), withIntermediateDirectories: true)
            let scans = try ["001", "002"].map { number in
                let archive = "DICOM/scan-\(number).zip"
                try Data(number.utf8).write(to: directory.appendingPathComponent(archive))
                return ["id": number, "archive": archive]
            }
            return ["folder": name, "sessionID": "same", "label": name, "project": "P", "scans": scans]
        }
        try JSONSerialization.data(withJSONObject: rows).write(to: folder.appendingPathComponent("index.json"))
        return folder
    }

    @Test("Export history survives reload, distinguishes duplicate IDs and detects changed ZIPs")
    func exportHistory() throws {
        let fixture = try ArchiveFixture()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        _ = try savedPair(in: fixture.root)
        let sessions = try XNATDownloadedSessions.list(in: fixture.root).sessions
        let original = try #require(sessions.first)
        let full = try #require(original.export)
        let subset = try original.selectingArchives(["DICOM/scan-001.zip"])
        let partial = try #require(subset.export)
        #expect(partial.status(in: defaults) == nil)
        partial.record(in: defaults)
        #expect(full.status(in: defaults) == .partial)
        full.record(in: defaults)
        partial.record(in: defaults)
        let reloaded = try XNATDownloadedSessions.list(in: fixture.root).sessions
        #expect(reloaded.first?.export?.status(in: defaults) == .converted)
        #expect(reloaded.last?.export?.status(in: defaults) == nil)
        try Data("replacement".utf8).write(to: original.folder.appendingPathComponent("DICOM/scan-001.zip"))
        let changed = try XNATDownloadedSessions.list(in: fixture.root).sessions
        #expect(changed.first?.export?.status(in: defaults) == nil)
        #expect(throws: (any Error).self) {
            try XNATDownloadedSessions.moveToTrash([original], in: fixture.root) { _ in Issue.record("Moved a changed session") }
        }
    }

    @Test("Trash preserves other sessions, shared indexes and Put Back, and groups a whole download")
    func trashSelection() throws {
        let fixture = try ArchiveFixture()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = try savedPair(in: fixture.root)
        let index = folder.appendingPathComponent("index.json")
        let original = try Data(contentsOf: index)
        let sessions = try XNATDownloadedSessions.list(in: fixture.root, defaults: defaults).sessions
        let first = try #require(sessions.first)
        let trash = fixture.root.appendingPathComponent("Trash")
        try XNATDownloadedSessions.moveToTrash([first], in: fixture.root, defaults: defaults) { url in
            #expect(url.path == first.folder.path)
            try FileManager.default.moveItem(at: url, to: trash)
        }
        #expect(try Data(contentsOf: index) == original)
        let remaining = try XNATDownloadedSessions.list(in: fixture.root, defaults: defaults)
        #expect(remaining.sessions.count == 1 && remaining.sessions.first?.label == "session-002")
        #expect(remaining.sessions.first?.ready == true)
        try FileManager.default.moveItem(at: trash, to: first.folder)
        let restored = try XNATDownloadedSessions.list(in: fixture.root, defaults: defaults)
        #expect(restored.sessions.count == 2)
        var moved: [String] = []
        try XNATDownloadedSessions.moveToTrash(restored.sessions, in: fixture.root, defaults: defaults) { moved.append($0.path) }
        #expect(moved == [folder.resolvingSymlinksInPath().path])
    }

    @Test("Trash refuses extra files, linked directories, partial imports and foreign folders")
    func trashSafety() throws {
        let fixture = try ArchiveFixture()
        let fm = FileManager.default
        let group = try savedPair(in: fixture.root)
        let sessions = try XNATDownloadedSessions.list(in: fixture.root).sessions
        let first = try #require(sessions.first)
        var moved: [URL] = []
        func attempt(_ selected: [XNATDownloadedSession], in root: URL) throws {
            try XNATDownloadedSessions.moveToTrash(selected, in: root) { moved.append($0) }
        }
        let subset = try first.selectingArchives(["DICOM/scan-001.zip"])
        #expect(throws: (any Error).self) { try attempt([subset], in: fixture.root) }
        #expect(throws: (any Error).self) { try attempt([first], in: fixture.inputs) }
        let extra = group.appendingPathComponent("session-002/DICOM/other.txt")
        try Data("unrelated".utf8).write(to: extra)
        #expect(throws: (any Error).self) { try attempt(sessions, in: fixture.root) }
        try fm.removeItem(at: extra)
        let directory = first.folder.appendingPathComponent("DICOM")
        let relocated = first.folder.appendingPathComponent("other")
        try fm.moveItem(at: directory, to: relocated)
        try fm.createSymbolicLink(at: directory, withDestinationURL: relocated)
        #expect(throws: (any Error).self) { try attempt([first], in: fixture.root) }
        #expect(moved.isEmpty)
    }
}
