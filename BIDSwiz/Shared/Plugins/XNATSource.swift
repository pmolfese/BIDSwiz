// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

/// A batch row keeps a reference, never the credentials or a temporary file path.
/// The host owns the private directory for the entire lifetime of the conversion.
protocol RemoteStudy {
    var sourceID: String { get }
    var title: String { get }
    func download(into directory: URL, progress: NativeProgress) async throws
}

struct XNATProject: Identifiable, Hashable {
    let id: String
    let name: String
}

struct XNATSession: Identifiable, Hashable {
    let id: String
    let label: String
    var subject = ""
    var added = ""
    var scanned = ""
    // nil requests the complete session. A catalog pins an explicit subset.
    var scans: [String]?

    func matches(_ text: String, since: String, byScanDate: Bool) -> Bool {
        let date = byScanDate ? scanned : added
        return (since.isEmpty || date >= since) &&
            (text.isEmpty || [label, subject, id].contains { $0.localizedCaseInsensitiveContains(text) })
    }
}

extension XNATConnection {
    typealias Row = [String: String]

    func rows(_ path: String, filters: [String: String] = [:]) async throws -> [Row] {
        var result: [Row] = []
        let pageSize = 500
        var previous: [Row] = []
        while true {
            var params = filters
            params["format"] = "json"
            params["limit"] = String(pageSize)
            params["offset"] = String(result.count)
            let data = try await get(path, query: params.map { URLQueryItem(name: $0.key, value: $0.value) })
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let set = root["ResultSet"] as? [String: Any],
                  let values = set["Result"] as? [[String: Any]] else { throw XNATError.response }
            let page = values.map { row in
                row.compactMapValues { value -> String? in
                    if let number = value as? NSNumber { return number.stringValue }
                    return value as? String
                }
            }
            let total = set["totalRecords"].flatMap { Int(String(describing: $0)) }
            if page.isEmpty {
                if let total, result.count < total { throw XNATError.response }
                break
            }
            guard previous != page, result.count + page.count <= NativeArchive.entryLimit else {
                throw Engine.engineError("XNAT returned too many records or repeated a page.")
            }
            result += page
            if let total {
                if result.count >= total { break }
            } else if page.count < pageSize { break }
            previous = page
        }
        return result
    }

    func projects() async throws -> [XNATProject] {
        try await rows("projects", filters: ["accessible": "true"]).map { row in
            let id = try XNATPath.check(row["ID"] ?? "")
            return XNATProject(id: id, name: row["name"] ?? id)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func sessions(project: String) async throws -> [XNATSession] {
        let path = "projects/" + (try XNATPath.check(project)) + "/experiments"
        let experiments = try await rows(path, filters: ["xsiType": "xnat:mrSessionData",
            "columns": "ID,label,subject_ID,date,insert_date,xsiType"])
        return try experiments.compactMap { row in
            if let type = row["xsiType"], type.lowercased() != "xnat:mrsessiondata" { return nil }
            let id = try XNATPath.check(row["ID"] ?? "")
            return XNATSession(id: id, label: row["label"] ?? id, subject: row["subject_ID"] ?? row["subject_id"] ?? "",
                               added: String((row["insert_date"] ?? "").prefix(10)), scanned: String((row["date"] ?? "").prefix(10)))
        }
    }
}

struct XNATStudy: RemoteStudy {
    let site: XNATSite
    let session: XNATSession
    let connection: XNATConnection
    var sourceID: String { "xnat:" + site.id.uuidString + ":" + session.id }
    var title: String { site.name + " · " + session.label }

    func download(into directory: URL, progress: NativeProgress) async throws {
        let fm = FileManager.default
        let path = "experiments/" + (try XNATPath.check(session.id)) + "/scans"
        progress.report("Checking XNAT session", "Listing MR scans…", force: true)
        let scans: [String]
        if let selected = session.scans {
            scans = try selected.map(XNATPath.check)
        } else {
            scans = try await connection.rows(path).map { try XNATPath.check($0["ID"] ?? "") }
        }
        guard !scans.isEmpty, Set(scans).count == scans.count, !scans.contains(where: { $0.uppercased() == "ALL" }) else {
            throw Engine.engineError("The XNAT session has no scans or repeated scan identifiers.")
        }
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try fm.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: attributes)
        // Clean up only directories created by this transfer.
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: attributes)
        var success = false
        defer { if !success { try? fm.removeItem(at: directory) } }
        var bytes: Int64 = 0, entries = 0
        for (index, scan) in scans.enumerated() {
            try Task.checkCancellation()
            let detail = "Scan \(index + 1) of \(scans.count)"
            progress.report("Checking DICOM files", detail, index, scans.count, force: true)
            let endpoint = path + "/" + scan + "/resources/DICOM/files"
            let files = try await connection.rows(endpoint)
            guard !files.isEmpty else { throw Engine.engineError("\(detail) has no DICOM files. Check the session in XNAT.") }
            let zip = directory.appendingPathComponent(UUID().uuidString + ".zip")
            defer { try? fm.removeItem(at: zip) }
            for attempt in 0...1 {
                progress.report(attempt == 0 ? "Downloading from XNAT" : "Retrying XNAT download", detail, index, scans.count, force: true)
                do {
                    _ = try await connection.get(endpoint, query: [URLQueryItem(name: "format", value: "zip")], to: zip)
                    break
                } catch XNATError.unavailable where attempt == 0 {
                    try? fm.removeItem(at: zip)
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
            let folder = directory.appendingPathComponent("scan-\(index)", isDirectory: true)
            try NativeArchive.extract(zip, into: folder, bytes: &bytes, entries: &entries, progress: progress)
            try Self.verify(folder, files: files)
            progress.report("Verified DICOM files", detail, index + 1, scans.count, force: true)
        }
        success = true
    }

    // Match names and sizes without relying on XNAT's configurable ZIP directory layout.
    static func verify(_ directory: URL, files: [XNATConnection.Row]) throws {
        var expected: [String: [Int64?]] = [:]
        for file in files {
            guard let name = file["Name"], !name.isEmpty else { throw XNATError.response }
            expected[(name as NSString).lastPathComponent, default: []].append(file["Size"].flatMap(Int64.init))
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .isHiddenKey]
        guard let iterator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys)) else {
            throw XNATError.changed
        }
        for case let file as URL in iterator {
            try Task.checkCancellation()
            let info = try file.resourceValues(forKeys: keys)
            guard info.isHidden != true, file.lastPathComponent != "__MACOSX" else { throw XNATError.changed }
            guard info.isRegularFile == true else { continue }
            let name = file.lastPathComponent
            guard let size = info.fileSize, size > 0, var remaining = expected[name],
                  let index = remaining.firstIndex(of: Int64(size)) ?? remaining.firstIndex(of: nil) else { throw XNATError.changed }
            remaining.remove(at: index)
            expected[name] = remaining.isEmpty ? nil : remaining
        }
        guard expected.isEmpty else { throw XNATError.changed }
    }
}
