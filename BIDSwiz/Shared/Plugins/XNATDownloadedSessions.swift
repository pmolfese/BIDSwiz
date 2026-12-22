// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

struct XNATDownloadedSession: Identifiable {
    struct Scan: Decodable {
        let id: String
        let archive: String
        var description: String? = nil
        var type: String? = nil
        var quality: String? = nil
        var label: String {
            let name = [description, type].compactMap { $0 }.first { !$0.isEmpty }
            return "Scan " + id + (name.map { " · " + $0 } ?? "")
        }
    }
    let folder: URL
    let label: String
    let sessionID: String
    let project: String
    let scans: [Scan]
    let downloaded: Date
    let bytes: Int64
    let missing: Int
    var export: DownloadExport?
    var id: String { folder.standardizedFileURL.path }
    var ready: Bool { !scans.isEmpty && missing == 0 }

    /// A selection is a new import value; the on-disk index and ZIPs are unchanged.
    func selectingArchives(_ selected: Set<String>) throws -> XNATDownloadedSession {
        let subset = scans.filter { selected.contains($0.archive) }
        guard !subset.isEmpty else { throw Engine.engineError("Select at least one scan to import.") }
        var size: Int64 = 0
        for scan in subset {
            let url = try XNATDownloadedSessions.contained(scan.archive, in: folder)
            guard let bytes = try XNATDownloadedSessions.fileSize(url) else {
                throw Engine.engineError("Scan \(scan.id) is missing or empty. Restore its ZIP and refresh before importing.")
            }
            let (total, overflow) = size.addingReportingOverflow(bytes)
            guard !overflow else { throw XNATError.response }
            size = total
        }
        var selection = export
        if subset.count < scans.count { selection?.subset = true }
        return XNATDownloadedSession(folder: folder, label: label, sessionID: sessionID,
                                     project: project, scans: subset, downloaded: downloaded,
                                     bytes: size, missing: 0, export: selection)
    }

    var importID: String {
        // Length prefixes distinguish paths containing punctuation from separators.
        ([id] + scans.map(\.archive).sorted()).map { "\($0.utf8.count):\($0)" }.joined()
    }

    func archives() throws -> [URL] {
        try scans.map { scan in
            let url = try XNATDownloadedSessions.contained(scan.archive, in: folder)
            guard try XNATDownloadedSessions.fileSize(url) != nil else {
                throw Engine.engineError("A downloaded ZIP is missing or empty. Refresh Downloaded sessions and check the download folder.")
            }
            return url
        }
    }

    // Batch accepts one input directory per study. Extract this session's local
    // ZIPs into disposable staging, without copying or changing the originals.
    func stage(into directory: URL, progress: NativeProgress) throws {
        let files = try archives()
        try Task.checkCancellation()
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var complete = false
        defer { if !complete { try? fm.removeItem(at: directory) } }
        var bytes: Int64 = 0, entries = 0
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            progress.report("Opening downloaded session", "Scan \(index + 1) of \(files.count)", force: true)
            try NativeArchive.extract(file, into: directory.appendingPathComponent("scan-\(index)"),
                                      bytes: &bytes, entries: &entries, progress: progress)
        }
        try Task.checkCancellation()
        complete = true
    }
}

enum XNATDownloadedSessions {
    private struct Entry: Decodable {
        let folder: String
        let sessionID: String
        let label: String
        let project: String
        let scans: [XNATDownloadedSession.Scan]
    }
    struct Listing {
        var sessions: [XNATDownloadedSession] = []
        var skipped = 0

        func selection(in download: URL) -> Set<String> {
            let root = download.resolvingSymlinksInPath().standardizedFileURL
            return Set(sessions.filter {
                $0.folder.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL == root
            }.map(\.id))
        }
    }

    static func contained(_ path: String, in folder: URL) throws -> URL {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") }),
              !path.contains("\\"), !path.contains("\0") else { throw XNATError.response }
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        let url = root.appendingPathComponent(path).standardizedFileURL
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.pathComponents.starts(with: root.pathComponents), resolved != root else { throw XNATError.response }
        return url
    }

    static func fileSize(_ url: URL) throws -> Int64? {
        try fileInfo(url)?.size
    }

    private static func fileInfo(_ url: URL) throws -> (size: Int64, modified: Date)? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0 else { return nil }
        return (Int64(size), values.contentModificationDate ?? .distantPast)
    }

    static func list(in folder: URL, defaults: UserDefaults = .standard) throws -> Listing {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return Listing() }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        let children = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        var result = Listing()
        for download in children where download.lastPathComponent.hasPrefix("XNAT-") && !download.lastPathComponent.hasSuffix(".partial") {
            try Task.checkCancellation()
            do {
                let values = try download.resourceValues(forKeys: Set(keys))
                guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
                let date = values.contentModificationDate ?? .distantPast
                let index = download.appendingPathComponent("index.json")
                if fm.fileExists(atPath: index.path) {
                    _ = try contained("index.json", in: download)
                    guard let size = try fileSize(index), size <= 16 * 1_024 * 1_024 else { throw XNATError.response }
                    let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: index))
                    var seen = Set<String>()
                    for entry in entries {
                        do {
                            guard !entry.folder.contains("/"), seen.insert(entry.folder).inserted else { throw XNATError.response }
                            let sessionFolder = try contained(entry.folder, in: download)
                            if !fm.fileExists(atPath: sessionFolder.path), defaults.bool(forKey: DownloadExport.trashKey(sessionFolder)) { continue }
                            result.sessions.append(try session(folder: sessionFolder, label: entry.label, sessionID: entry.sessionID,
                                                               project: entry.project, scans: entry.scans, date: date))
                        } catch is CancellationError { throw CancellationError() }
                        catch { result.skipped += 1 }
                    }
                } else {
                    // Older “Keep DICOM ZIPs” downloads have one flat folder per session.
                    if let saved = try flatSession(in: download, date: date) { result.sessions.append(saved) }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { result.skipped += 1 }
        }
        result.sessions.sort { $0.downloaded == $1.downloaded ? $0.id < $1.id : $0.downloaded > $1.downloaded }
        return result
    }

    static func flatSession(in download: URL, date: Date = Date()) throws -> XNATDownloadedSession? {
        let files = try FileManager.default.contentsOfDirectory(at: download, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { $0.pathExtension.lowercased() == "zip" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty else { return nil }
        let scans = files.map { XNATDownloadedSession.Scan(id: $0.deletingPathExtension().lastPathComponent, archive: $0.lastPathComponent) }
        return try session(folder: download, label: download.lastPathComponent, sessionID: "", project: "", scans: scans, date: date)
    }

    private static func session(folder: URL, label: String, sessionID: String, project: String,
                                scans: [XNATDownloadedSession.Scan], date: Date) throws -> XNATDownloadedSession {
        guard !scans.isEmpty, Set(scans.map(\.archive)).count == scans.count else { throw XNATError.response }
        var bytes: Int64 = 0, missing = 0
        var archives: [String] = []
        for scan in scans {
            try Task.checkCancellation()
            guard scan.archive.lowercased().hasSuffix(".zip") else { throw XNATError.response }
            let url = try contained(scan.archive, in: folder)
            if let info = try fileInfo(url) {
                archives.append("\(scan.archive):\(info.size):\(info.modified.timeIntervalSinceReferenceDate)")
                let (total, overflow) = bytes.addingReportingOverflow(info.size)
                guard !overflow else { throw XNATError.response }
                bytes = total
            } else {
                archives.append("\(scan.archive):missing")
                missing += 1
            }
        }
        return XNATDownloadedSession(folder: folder, label: label.isEmpty ? sessionID : label,
                                     sessionID: sessionID, project: project, scans: scans,
                                     downloaded: date, bytes: bytes, missing: missing,
                                     export: DownloadExport(folder: folder, archives: archives))
    }
}
