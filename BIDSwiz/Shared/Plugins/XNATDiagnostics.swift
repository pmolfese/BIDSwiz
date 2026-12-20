// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Darwin

/// Keep counts only. Identifiers, names and response fields must never reach the log.
struct XNATIdentifiers {
    enum Kind: String { case projects, sessions, scans }
    private enum Issue: String, CaseIterable {
        case missing, empty, conflicting, tooLong, dotSegment, whitespace, nonASCII, punctuation, control
    }

    let kind: Kind
    private var issues: [Issue: Int] = [:]
    private var checked = 0
    private var alternateCase = 0

    init(_ kind: Kind) { self.kind = kind }

    var skipped: Int { issues.values.reduce(0, +) }

    mutating func read(_ row: XNATConnection.Row) -> String? {
        checked += 1
        let values = ["ID", "id", "Id", "iD"].compactMap { row[$0] }
        guard let id = values.first else { return reject(.missing) }
        guard values.allSatisfy({ $0 == id }) else { return reject(.conflicting) }
        guard XNATPath.valid(id) else {
            if id.isEmpty { return reject(.empty) }
            if id.utf8.count > 256 { return reject(.tooLong) }
            if id == "." || id == ".." { return reject(.dotSegment) }
            if id.contains(where: \.isWhitespace) { return reject(.whitespace) }
            if id.unicodeScalars.contains(where: { !$0.isASCII }) { return reject(.nonASCII) }
            if id.rangeOfCharacter(from: .controlCharacters) != nil { return reject(.control) }
            return reject(.punctuation)
        }
        if row["ID"] == nil { alternateCase += 1 }
        return id
    }

    private mutating func reject(_ issue: Issue) -> String? {
        issues[issue, default: 0] += 1
        return nil
    }

    fileprivate var summary: String {
        let counts = Issue.allCases.compactMap { issue in
            issues[issue].map { "\(issue.rawValue)=\($0)" }
        }
        return (["\(kind.rawValue) checked=\(checked) alternateCase=\(alternateCase) rejected=\(skipped)"] + counts)
            .joined(separator: " ")
    }
}

/// Only typed summaries and fixed error categories can enter this local log.
actor XNATDiagnostics {
    static let shared = XNATDiagnostics(directory: URL.libraryDirectory.appending(path: "Logs/BIDSwiz"))
    let file: URL

    init(directory: URL) { file = directory.appendingPathComponent("XNAT.log") }

    func record(_ report: XNATIdentifiers) { append(report.summary) }

    func dateFallback(_ window: XNATDateWindow) {
        append("sessions dateFilter=\(window.field.rawValue) fallback=full days=\(window.days)")
    }

    private func milliseconds(_ elapsed: Duration) -> Int64 {
        let time = elapsed.components
        return time.seconds * 1_000 + time.attoseconds / 1_000_000_000_000_000
    }

    func sessionPage(recent: Bool, window: XNATDateWindow?, page: Int, received: Int, total: Int?, elapsed: Duration) {
        let stage = recent ? "recent" : "sessions"
        let filter = window.map { "\($0.field.rawValue) days=\($0.days)" } ?? "none"
        append("\(stage) page=\(page) received=\(received) total=\(total.map(String.init) ?? "unknown") elapsedMs=\(milliseconds(elapsed)) dateFilter=\(filter)")
    }

    func downloaded(scan: Int, count: Int, bytes: Int?, elapsed: Duration) {
        append("download scan=\(scan)/\(count) zipBytes=\(bytes.map(String.init) ?? "unknown") elapsedMs=\(milliseconds(elapsed))")
    }

    func failure(_ listing: XNATListing, error: Error) {
        let stage: String
        switch listing {
        case .projects: stage = "projects"
        case .sessions: stage = "sessions"
        case .scans: stage = "scans"
        case .dicomFiles: stage = "files"
        }
        append("\(stage) failed=\((error as? XNATError)?.rawValue ?? "other")")
    }

    private func append(_ summary: String) {
        // Logging is best effort and must never interrupt a listing or a transfer.
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let fd = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            let line = Data("\(Date().ISO8601Format()) \(summary)\n".utf8)
            if try handle.seekToEnd() + UInt64(line.count) > 64 * 1024 {
                try handle.truncate(atOffset: 0)
            }
            try handle.write(contentsOf: line)
        } catch { return }
    }
}
