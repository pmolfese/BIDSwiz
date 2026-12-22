// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import CoreFoundation

/// The host removes the input and any sibling working files after conversion.
struct RemoteStaging {
    let root: URL
    var input: URL { root.appendingPathComponent("input", isDirectory: true) }
    init(cache: URL) { root = cache.appendingPathComponent("source", isDirectory: true) }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

/// A batch row keeps a reference, never the credentials or a temporary file path.
protocol RemoteStudy {
    var sourceID: String { get }
    var title: String { get }
    @discardableResult
    func download(into directory: URL, progress: NativeProgress) async throws -> DownloadExport?
}

struct XNATProject: Identifiable, Hashable {
    let id: String
    let name: String
}

/// The only optional columns accepted by the session listing endpoint.
enum XNATSessionField: String, CaseIterable {
    case fieldStrength, coil, sessionType = "session_type", modality, operatorName = "operator"

    func value(in row: XNATConnection.Row) -> String? {
        if let value = row[rawValue] { return value }
        let key = rawValue.lowercased()
        return row.first { name, _ in
            let path = name.lowercased()
            return path == key || path == "xnat:mrsessiondata/" + key || path == "xnat:imagesessiondata/" + key
        }?.value
    }
}

struct XNATSession: Identifiable, Hashable {
    let id: String
    let label: String
    var subject = ""
    var added = ""
    var scanned = ""
    var project = ""
    var scanner = ""
    var details: [XNATSessionField: String] = [:]
    // nil requests the complete session. A catalog or browser selection pins an explicit subset.
    var scans: [String]?

    func matches(_ text: String, since: String, byScanDate: Bool, scanner filter: String = "") -> Bool {
        let date = byScanDate ? scanned : added
        return (filter.isEmpty || scanner.caseInsensitiveCompare(filter) == .orderedSame) &&
            (since.isEmpty || date >= since) &&
            (text.isEmpty || [label, subject, id].contains { $0.localizedCaseInsensitiveContains(text) })
    }
}

enum XNATSessionUpdate {
    case recent([XNATSession])
    case loading(received: Int, total: Int?)
}

extension XNATConnection {
    typealias Row = [String: String]
    typealias SessionUpdate = @MainActor @Sendable (XNATSessionUpdate) -> Void

    func rows(_ listing: XNATListing, firstPageOnly: Bool = false, update: SessionUpdate? = nil) async throws -> [Row] {
        do {
            return try await fetchRows(listing, firstPageOnly: firstPageOnly, update: update)
        } catch {
            if !Task.isCancelled { await diagnostics?.failure(listing, error: error) }
            throw error
        }
    }

    private func fetchRows(_ listing: XNATListing, firstPageOnly: Bool, update: SessionUpdate?) async throws -> [Row] {
        let started = ContinuousClock.now
        var result: [Row] = []
        var previous: [Row] = []
        var pageNumber = 0
        var total: Int?
        while true {
            let data = try await read(.page(listing, offset: result.count))
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let set = root["ResultSet"] as? [String: Any],
                  let values = set["Result"] as? [[String: Any]] else { throw XNATError.response }
            let page = values.map { row in
                row.compactMapValues { value -> String? in
                    if let number = value as? NSNumber {
                        return CFGetTypeID(number) == CFBooleanGetTypeID() ? nil : number.stringValue
                    }
                    return value as? String
                }
            }
            if let count = set["totalRecords"].flatMap({ Int(String(describing: $0)) }), count >= 0 {
                total = count
            }
            if page.isEmpty {
                if let total, result.count < total { throw XNATError.incompleteListing }
                break
            }
            guard previous != page else { throw XNATError.repeatedPage }
            guard result.count + page.count <= NativeArchive.entryLimit else { throw XNATError.tooManyRows }
            result += page
            pageNumber += 1
            if case .sessions(_, _, let window) = listing {
                await diagnostics?.sessionPage(recent: firstPageOnly, window: window, page: pageNumber, received: result.count,
                                               total: total, elapsed: started.duration(to: .now))
                if firstPageOnly { break }
                // An unsupported upload-date query can yield an unfiltered first
                // page. Switch to the normal search before walking that history.
                if pageNumber == 1, let window, window.field == .added,
                   page.contains(where: { String(($0["insert_date"] ?? "").prefix(10)) < window.start }) {
                    throw XNATError.unsupportedDateFilter
                }
                try Task.checkCancellation()
                await update?(.loading(received: result.count, total: total))
            }
            if let total {
                if result.count >= total { break }
            } else if listing.pageSize == nil || page.count < 500 {
                // File and scan lists without a total are complete responses. Older
                // experiment endpoints may cap larger requests at 500 rows.
                break
            }
            previous = page
        }
        return result
    }

    func projects() async throws -> (items: [XNATProject], skipped: Int) {
        var ids = XNATIdentifiers(.projects)
        var seen = Set<String>()
        let items = try await rows(.projects).compactMap { row -> XNATProject? in
            guard let id = ids.read(row), seen.insert(id).inserted else { return nil }
            return XNATProject(id: id, name: row["name"] ?? id)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        await diagnostics?.record(ids)
        return (items, ids.skipped)
    }

    func sessions(_ query: XNATSessionQuery, fields: Set<XNATSessionField> = [],
                  window: XNATDateWindow? = nil, update: SessionUpdate? = nil)
        async throws -> (items: [XNATSession], skipped: Int, coverage: XNATDateWindow?) {
        var scannerFilter: String?
        var project = ""
        switch query {
        case .project(let id):
            project = id
        case .scanner(let identifier):
            let scanner = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !scanner.isEmpty, !scanner.contains("*") else {
                throw Engine.engineError("Enter an exact scanner identifier without wildcards.")
            }
            scannerFilter = scanner
        }
        func parse(_ rows: [Row]) throws -> (items: [XNATSession], ids: XNATIdentifiers) {
            let result = sessionRows(rows, project: project, scannerFilter: scannerFilter, fields: fields)
            if scannerFilter != nil, !rows.isEmpty, !result.hasScanner {
                throw Engine.engineError("XNAT returned no scanner identifiers. Open a project to check its Scanner column.")
            }
            return (result.items, result.ids)
        }
        if let window {
            do {
                let rows = try await rows(.sessions(query, fields: fields, window: window), update: update)
                // Some servers interpret an unsupported timestamp range as a
                // literal string that never matches. Don't report a false empty list.
                if window.field == .added && rows.isEmpty { throw XNATError.unsupportedDateFilter }
                let result = try parse(rows)
                await diagnostics?.record(result.ids)
                return (result.items.filter(window.contains), result.ids.skipped, window)
            } catch XNATError.unsupportedDateFilter, XNATError.response, XNATError.unavailable {
                try Task.checkCancellation()
                await diagnostics?.dateFallback(window)
            }
        }
        if let update, window?.field != .scanned, let recentWindow = XNATSearch(byScan: true).dateWindow([:]) {
            do {
                let first = try await rows(.sessions(query, fields: fields, window: recentWindow), firstPageOnly: true)
                let preview = sessionRows(first, project: project, scannerFilter: scannerFilter, fields: fields)
                let recent = preview.items.filter(recentWindow.contains)
                try Task.checkCancellation()
                if !recent.isEmpty { await update(.recent(recent)) }
            } catch XNATError.response, XNATError.unavailable {
                // Some sites do not support a date range. The full listing is authoritative.
            }
        }
        try Task.checkCancellation()
        let experiments = try await rows(.sessions(query, fields: fields), update: update)
        let result = try parse(experiments)
        await diagnostics?.record(result.ids)
        return (result.items, result.ids.skipped, nil)
    }

    private func sessionRows(_ experiments: [Row], project: String, scannerFilter: String?,
                             fields: Set<XNATSessionField>) -> (items: [XNATSession], ids: XNATIdentifiers, hasScanner: Bool) {
        var ids = XNATIdentifiers(.sessions)
        var seen = Set<String>()
        var hasScanner = false
        let matches = experiments.compactMap { row -> XNATSession? in
            if let type = row["xsiType"], type.lowercased() != "xnat:mrsessiondata" { return nil }
            let scanner = (row["scanner"] ?? row["SCANNER"] ?? row["xnat:mrSessionData/scanner"] ?? row["xnat:imageSessionData/scanner"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !scanner.isEmpty { hasScanner = true }
            // Some servers return a broader result set than requested.
            if let scannerFilter, scanner.caseInsensitiveCompare(scannerFilter) != .orderedSame { return nil }
            guard let id = ids.read(row), seen.insert(id).inserted else { return nil }
            var details: [XNATSessionField: String] = [:]
            for field in fields { details[field] = field.value(in: row) }
            return XNATSession(id: id, label: row["label"] ?? id, subject: row["subject_ID"] ?? row["subject_id"] ?? "",
                               added: String((row["insert_date"] ?? "").prefix(10)), scanned: String((row["date"] ?? "").prefix(10)),
                               project: row["project"] ?? project, scanner: scanner, details: details)
        }
        return (matches, ids, hasScanner)
    }
}

struct XNATStudy: RemoteStudy {
    let site: XNATSite
    let session: XNATSession
    let connection: XNATConnection
    var keepZIPsIn: URL? = nil
    var sourceID: String {
        let subset = session.scans.map { ":" + $0.sorted().joined(separator: ",") } ?? ""
        return "xnat:" + site.id.uuidString + ":" + session.id + subset
    }
    var title: String {
        let name = [site.name, session.project, session.label].filter { !$0.isEmpty }.joined(separator: " · ")
        guard let scans = session.scans else { return name }
        return name + (scans.count == 1 ? " · Scan " : " · Scans ") + scans.joined(separator: ", ")
    }

    @discardableResult
    func download(into directory: URL, progress: NativeProgress) async throws -> DownloadExport? {
        try await download(into: directory, progress: progress, manifests: nil, archivesFolder: nil)
    }

    func scanIDsForDownload(metadata: [XNATScan]) throws -> [String] {
        let ids = try (session.scans ?? metadata.map(\.id)).map(XNATPath.check)
        guard !ids.isEmpty, Set(ids).count == ids.count,
              !ids.contains(where: { $0.uppercased() == "ALL" }) else {
            throw Engine.engineError("The XNAT session has no scans or repeated scan identifiers.")
        }
        return ids
    }

    func scanIDs() async throws -> [String] {
        let id = try XNATPath.check(session.id)
        let scans: [String]
        if let selected = session.scans {
            scans = try selected.map(XNATPath.check)
        } else {
            scans = try await connection.scans(in: id).map(\.id)
        }
        guard !scans.isEmpty, Set(scans).count == scans.count, !scans.contains(where: { $0.uppercased() == "ALL" }) else {
            throw Engine.engineError("The XNAT session has no scans or repeated scan identifiers.")
        }
        return scans
    }

    @discardableResult
    func download(into directory: URL, progress: NativeProgress,
                  manifests: [XNATDownloads.Scan]?, archivesFolder: URL?, received: ((Int64) -> Void)? = nil) async throws -> DownloadExport? {
        let fm = FileManager.default
        let id = try XNATPath.check(session.id)
        progress.report("Checking XNAT session", "Listing MR scans…", force: true)
        let scans: [String]
        if let manifests { scans = manifests.map(\.id) }
        else { scans = try await scanIDs() }
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try fm.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: attributes)
        // Clean up only directories created by this transfer.
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: attributes)
        var success = false
        defer { if !success { try? fm.removeItem(at: directory) } }
        // Keep the compressed files outside the tree passed to dcm2niix.
        let archives = archivesFolder ?? directory.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: archives, withIntermediateDirectories: false, attributes: attributes)
        defer { if !success { try? fm.removeItem(at: archives) } }
        var bytes: Int64 = 0, entries = 0
        for (index, scan) in scans.enumerated() {
            try Task.checkCancellation()
            let detail = "Scan \(index + 1) of \(scans.count)"
            progress.report("Checking DICOM files", detail, force: true)
            let files: [XNATConnection.Row]
            if let manifest = manifests?[index].files { files = manifest }
            else { files = try await connection.rows(.dicomFiles(session: id, scan: scan)) }
            guard !files.isEmpty else { throw Engine.engineError("\(detail) has no DICOM files. Check the session in XNAT.") }
            let zip = archives.appendingPathComponent(String(format: "scan-%03d.zip", index + 1))
            let started = ContinuousClock.now
            for attempt in 0...1 {
                let byteCounter = received.map { XNATDownloadByteCounter(received: $0) }
                let stage = "\(attempt == 0 ? "Downloading" : "Retrying") scan \(index + 1) of \(scans.count)"
                progress.report("Requesting scan \(index + 1) of \(scans.count)", "Waiting for XNAT…", force: true)
                do {
                    _ = try await connection.read(.download(session: id, scan: scan, to: zip)) { received, expected in
                        byteCounter?.update(received)
                        let known = expected > 0 && received <= expected
                        let size = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
                        let total = known ? " of " + ByteCountFormatter.string(fromByteCount: expected, countStyle: .file) : ""
                        progress.report(stage, "\(size)\(total) received", fraction: known ? Double(received) / Double(expected) : nil,
                                        force: received == expected)
                    }
                    break
                } catch XNATError.unavailable where attempt == 0 {
                    try? fm.removeItem(at: zip)
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
            let size = try? zip.resourceValues(forKeys: [.fileSizeKey]).fileSize
            await connection.diagnostics?.downloaded(scan: index + 1, count: scans.count, bytes: size, elapsed: started.duration(to: .now))
            let folder = directory.appendingPathComponent("scan-\(index)", isDirectory: true)
            try NativeArchive.extract(zip, into: folder, bytes: &bytes, entries: &entries, progress: progress)
            progress.report("Verifying DICOM files", detail, force: true)
            try Self.verify(folder, files: files)
        }
        try Task.checkCancellation()
        var saved: DownloadExport?
        if let keepZIPsIn {
            progress.report("Saving verified DICOM ZIPs", keepZIPsIn.lastPathComponent, force: true)
            let folder = try XNATDownloads.save(archives, in: keepZIPsIn)
            saved = try? XNATDownloadedSessions.flatSession(in: folder)?.export
        }
        success = true
        return saved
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
