// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

enum XNATDownloads {
    static let folderKey = "xnat.downloadFolder"
    static let keepKey = "xnat.keepDICOMZIPs"
    static let checkSizeKey = "xnat.checkDownloadSize"
    static let concurrencyKey = "xnat.simultaneousDownloads"
    static let defaultConcurrency = 2
    static func concurrencyLimit(_ value: Int) -> Int { min(6, max(1, value)) }

    static func directory(_ path: String) -> URL {
        path.isEmpty ? URL.downloadsDirectory.appending(path: "BIDSwiz", directoryHint: .isDirectory)
                     : URL(fileURLWithPath: path, isDirectory: true)
    }

    static func prepare(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    struct Scan {
        let id: String
        let files: [XNATConnection.Row]?
        let bytes: Int64
        var archiveBytes: Int64 = 0
    }

    struct PlannedStudy {
        let study: XNATStudy
        let scans: [Scan]
        var metadata: [XNATScan] = []
    }

    struct Plan {
        let studies: [PlannedStudy]
        let bytes: Int64
        let largestScan: Int64
        let largestSession: Int64
        let archiveBytes: Int64
        let checkSize: Bool
    }

    // Sum the DICOM sizes reported by XNAT. Refuse unknown sizes rather
    // than claiming that the complete selection fits based on a partial total.
    static func estimatedBytes(_ files: [XNATConnection.Row]) throws -> Int64 {
        guard !files.isEmpty else { throw Engine.engineError("A selected scan has no DICOM files.") }
        var bytes: Int64 = 0
        for file in files {
            guard let size = file["Size"].flatMap(Int64.init), size > 0,
                  let name = file["Name"], !name.isEmpty else {
                throw Engine.engineError("XNAT did not provide valid sizes for every selected DICOM file. Available disk space cannot be confirmed.")
            }
            bytes = try adding(bytes, size)
        }
        return bytes
    }

    private static func adding(_ lhs: Int64, _ rhs: Int64) throws -> Int64 {
        let (value, overflow) = lhs.addingReportingOverflow(rhs)
        guard !overflow else { throw Engine.engineError("The selected download is too large to estimate safely.") }
        return value
    }

    static func requiredSpace(for bytes: Int64) throws -> Int64 {
        guard bytes >= 0 else { throw Engine.engineError("Invalid download size.") }
        return try adding(bytes, 512 * 1_024 * 1_024)
    }

    private static func workingBytes(_ plan: Plan, concurrency: Int) throws -> (verification: Int64, temporary: Int64) {
        let count = concurrencyLimit(concurrency)
        let sessions = try plan.studies.map { try $0.scans.reduce(Int64(0)) { try adding($0, $1.bytes) } }
        let archives = plan.studies.map { $0.scans.map(\.archiveBytes).max() ?? 0 }
        let verification = try sessions.sorted(by: >).prefix(count).reduce(Int64(0), adding)
        let temporary = try archives.sorted(by: >).prefix(count).reduce(Int64(0), adding)
        return (verification, temporary)
    }

    static func requiredSpace(for plan: Plan, concurrency: Int = defaultConcurrency) throws -> Int64 {
        let work = try workingBytes(plan, concurrency: concurrency)
        return try requiredSpace(for: adding(plan.archiveBytes, adding(work.verification, work.temporary)))
    }

    static func plan(_ studies: [XNATStudy], checkSize: Bool = false, progress: NativeProgress) async throws -> Plan {
        guard !studies.isEmpty else { throw Engine.engineError("Select at least one session to download.") }
        var planned: [PlannedStudy] = []
        var bytes: Int64 = 0, largest: Int64 = 0, largestSession: Int64 = 0, archiveBytes: Int64 = 0
        for (index, study) in studies.enumerated() {
            try Task.checkCancellation()
            progress.report(checkSize ? "Checking download size" : "Preparing download",
                            "Session \(index + 1) of \(studies.count)", force: true)
            var scans: [Scan] = []
            var sessionBytes: Int64 = 0
            let metadata = try await study.connection.scans(in: study.session.id)
            let ids = try study.scanIDsForDownload(metadata: metadata)
            for id in ids {
                try Task.checkCancellation()
                if checkSize {
                    let files = try await study.connection.rows(.dicomFiles(session: study.session.id, scan: id))
                    let size = try estimatedBytes(files)
                    // Allow 1% for compression expansion plus 1 KiB of ZIP headers per file.
                    let zip = try adding(adding(size, size / 100), Int64(files.count) * 1_024)
                    bytes = try adding(bytes, size)
                    sessionBytes = try adding(sessionBytes, size)
                    archiveBytes = try adding(archiveBytes, zip)
                    largest = max(largest, zip)
                    scans.append(Scan(id: id, files: files, bytes: size, archiveBytes: zip))
                } else {
                    // Fetch the verification manifest immediately before each scan,
                    // without an up-front size listing or a capacity query.
                    scans.append(Scan(id: id, files: nil, bytes: 0))
                }
            }
            largestSession = max(largestSession, sessionBytes)
            planned.append(PlannedStudy(study: study, scans: scans, metadata: metadata))
        }
        return Plan(studies: planned, bytes: bytes, largestScan: largest, largestSession: largestSession,
                    archiveBytes: archiveBytes, checkSize: checkSize)
    }

    static func availableSpace(at folder: URL) throws -> Int64 {
        // Includes reclaimable storage available to user-requested downloads.
        let freshURL = URL(fileURLWithPath: folder.path, isDirectory: true)
        let values = try? freshURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let capacity = values?.volumeAvailableCapacityForImportantUsage, capacity > 0 { return capacity }
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: folder.path)
        guard let number = attributes[.systemFreeSize] as? NSNumber, number.int64Value >= 0 else {
            throw Engine.engineError("Could not determine available disk space at \(folder.path).")
        }
        return number.int64Value
    }

    static func checkSpace(_ required: Int64, at folder: URL,
                           capacity: (URL) throws -> Int64 = availableSpace) throws {
        let free = try capacity(folder)
        guard free >= required else {
            let needed = ByteCountFormatter.string(fromByteCount: required, countStyle: .file)
            let available = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
            throw Engine.engineError("Not enough disk space at \(folder.path). Estimated working space: \(needed); available: \(available). Choose another drive or free some space.")
        }
    }

    static func download(_ plan: Plan, to folder: URL, progress: NativeProgress,
                         concurrency: Int = defaultConcurrency,
                         sessionUpdate: ((Int, JobProgress) -> Void)? = nil,
                         received: ((Int64) -> Void)? = nil,
                         capacity: (URL) throws -> Int64 = availableSpace) async throws -> URL {
        let fm = FileManager.default
        try Task.checkCancellation()
        guard !plan.studies.isEmpty else { throw Engine.engineError("Select at least one session to download.") }
        let limit = min(concurrencyLimit(concurrency), plan.studies.count)
        try prepare(folder)
        let work = try workingBytes(plan, concurrency: limit)
        func checkCapacity(remaining: Int64) throws {
            guard plan.checkSize else { return }
            try checkSpace(requiredSpace(for: adding(remaining, adding(work.verification, work.temporary))),
                           at: folder, capacity: capacity)
            try checkSpace(requiredSpace(for: work.temporary), at: fm.temporaryDirectory, capacity: capacity)
        }
        try checkCapacity(remaining: plan.archiveBytes)
        let id = UUID().uuidString
        let partial = folder.appendingPathComponent(".\(id).partial", isDirectory: true)
        try fm.createDirectory(at: partial, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var published = false
        defer { if !published { try? fm.removeItem(at: partial) } }
        let updates = ConcurrentProgress(total: plan.studies.count, limit: limit, progress: progress, sessionUpdate: sessionUpdate)
        // Structured children finish (including cancellation cleanup) before the
        // enclosing partial directory is removed or published.
        try await withThrowingTaskGroup(of: Int.self) { group in
            var next = 0
            var remaining = plan.archiveBytes
            func enqueue(_ index: Int) {
                group.addTask {
                    try Task.checkCancellation()
                    try await downloadSession(plan.studies[index], index: index, in: partial, updates: updates, received: received)
                    return index
                }
            }
            for index in 0..<limit { enqueue(index); next += 1 }
            while let index = try await group.next() {
                try Task.checkCancellation()
                updates.complete(index)
                for scan in plan.studies[index].scans { remaining -= scan.archiveBytes }
                if next < plan.studies.count {
                    try checkCapacity(remaining: remaining)
                    enqueue(next)
                    next += 1
                }
            }
        }
        let indexRows: [[String: Any]] = plan.studies.enumerated().map { index, item in
            ["folder": String(format: "session-%03d", index + 1), "sessionID": item.study.session.id,
             "label": item.study.session.label, "project": item.study.session.project,
             "scans": item.scans.enumerated().map { offset, scan in
                let details = item.metadata.first { $0.id == scan.id }
                return ["id": scan.id, "archive": String(format: "DICOM/scan-%03d.zip", offset + 1),
                        "description": details?.description ?? "", "type": details?.type ?? "",
                        "quality": details?.quality ?? ""]
             }]
        }
        try JSONSerialization.data(withJSONObject: indexRows, options: [.prettyPrinted, .sortedKeys])
            .write(to: partial.appendingPathComponent("index.json"))
        try Task.checkCancellation()
        let stamp = Date().ISO8601Format().replacingOccurrences(of: ":", with: "")
        let destination = folder.appendingPathComponent("XNAT-\(stamp)-\(id.prefix(8))", isDirectory: true)
        try fm.moveItem(at: partial, to: destination)
        published = true
        return destination
    }

    private static func downloadSession(_ item: PlannedStudy, index: Int, in partial: URL,
                                        updates: ConcurrentProgress, received: ((Int64) -> Void)?) async throws {
        let sessionFolder = partial.appendingPathComponent(String(format: "session-%03d", index + 1), isDirectory: true)
        let input = sessionFolder.appendingPathComponent("verification", isDirectory: true)
        let archives = sessionFolder.appendingPathComponent("DICOM", isDirectory: true)
        var study = item.study
        study.keepZIPsIn = nil
        let progress = NativeProgress { updates.report(index, $0) }
        try await study.download(into: input, progress: progress, manifests: item.scans, archivesFolder: archives, received: received)
        try FileManager.default.removeItem(at: input)
    }

    // NativeProgress is mutable. Serialize aggregate updates while every session
    // keeps its own progress reporter and staging directory.
    private final class ConcurrentProgress: @unchecked Sendable {
        private let lock = NSLock()
        private let total: Int
        private let limit: Int
        private let progress: NativeProgress
        private let sessionUpdate: ((Int, JobProgress) -> Void)?
        private var finished = 0

        init(total: Int, limit: Int, progress: NativeProgress, sessionUpdate: ((Int, JobProgress) -> Void)?) {
            self.total = total; self.limit = limit; self.progress = progress; self.sessionUpdate = sessionUpdate
        }

        func report(_ index: Int, _ update: JobProgress) {
            lock.lock(); defer { lock.unlock() }
            sessionUpdate?(index, update)
            publish(force: false)
        }

        func complete(_ index: Int) {
            lock.lock(); defer { lock.unlock() }
            finished += 1
            sessionUpdate?(index, JobProgress(stage: "Complete", detail: "Verified DICOM ZIPs saved", converterFraction: 1))
            publish(force: true)
        }

        private func publish(force: Bool) {
            progress.report("Downloading sessions", "\(finished) of \(total) sessions complete · up to \(limit) at once",
                            fraction: Double(finished) / Double(total), force: force)
        }
    }

    // Publish only complete, verified downloads. A fresh directory for every
    // import avoids both overwrites and identifiers in Finder.
    static func save(_ archives: URL, in folder: URL) throws -> URL {
        let fm = FileManager.default
        try prepare(folder)
        let id = UUID().uuidString
        let partial = folder.appendingPathComponent(".\(id).partial", isDirectory: true)
        try fm.createDirectory(at: partial, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var published = false
        defer { if !published { try? fm.removeItem(at: partial) } }
        for file in try fm.contentsOfDirectory(at: archives, includingPropertiesForKeys: nil) {
            try Task.checkCancellation()
            try fm.copyItem(at: file, to: partial.appendingPathComponent(file.lastPathComponent))
        }
        try Task.checkCancellation()
        let stamp = Date().ISO8601Format().replacingOccurrences(of: ":", with: "")
        let destination = folder.appendingPathComponent("XNAT-\(stamp)-\(id.prefix(8))", isDirectory: true)
        try fm.moveItem(at: partial, to: destination)
        published = true
        return destination
    }
}
