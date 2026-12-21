// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

typealias XNATDownloadProgress = (_ received: Int64, _ expected: Int64) -> Void

protocol XNATTransport {
    func send(_ request: URLRequest, to file: URL?, progress: XNATDownloadProgress?) async throws -> Data
}

// Never forward a session or an Authorization header to a redirected URL.
final class XNATRedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let progress: XNATDownloadProgress?
    private var observation: NSKeyValueObservation?

    init(progress: XNATDownloadProgress? = nil) { self.progress = progress }

    // Async download(for:) doesn't forward didWriteData. Each download gets
    // its own delegate so simultaneous studies cannot share counters.
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        guard let progress else { return }
        observation = task.observe(\.countOfBytesReceived, options: [.initial, .new]) { task, _ in
            progress(task.countOfBytesReceived, task.countOfBytesExpectedToReceive)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private final class XNATHTTP: XNATTransport {
    private let session: URLSession
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        session = URLSession(configuration: config, delegate: XNATRedirectBlocker(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }

    private func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw XNATError.response }
        switch http.statusCode {
        case 200:
            if http.mimeType == "text/html" { throw XNATError.signIn }
        case 401: throw XNATError.signIn
        case 403: throw XNATError.denied
        case 500...599: throw XNATError.unavailable
        default: throw XNATError.response
        }
    }

    func send(_ request: URLRequest, to file: URL?, progress: XNATDownloadProgress?) async throws -> Data {
        do {
            if let file {
                let (temporary, response) = try await session.download(for: request, delegate: XNATRedirectBlocker(progress: progress))
                defer { try? FileManager.default.removeItem(at: temporary) }
                try validate(response)
                try Task.checkCancellation()
                try FileManager.default.moveItem(at: temporary, to: file)
                return Data()
            }
            let (data, response) = try await session.data(for: request)
            try validate(response)
            return data
        } catch is URLError {
            try Task.checkCancellation()
            throw XNATError.unavailable
        }
    }
}

/// The live HTTP implementation is private to this file. Both real and injected
/// transports must pass the same checks, including on retries and session renewal.
struct XNATReadOnlyPolicy {
    enum Purpose {
        case read(XNATRead)
        case issueToken, startSession, verifyAccount, endSession
    }

    private let base: URL
    private let transport: any XNATTransport

    init(base: URL, transport: (any XNATTransport)? = nil) {
        self.base = base
        self.transport = transport ?? XNATHTTP()
    }

    func send(_ request: URLRequest, for purpose: Purpose, progress: XNATDownloadProgress? = nil) async throws -> Data {
        guard (try? XNATSite.address(base.absoluteString)) == base,
              !base.path.contains("//"), request.httpBody == nil, request.httpBodyStream == nil,
              let url = request.url, url.baseURL == nil else { throw XNATError.blocked }

        let method: String
        let allowedURL: URL
        var file: URL?
        var basic = false
        switch purpose {
        case .issueToken:
            method = "GET"
            allowedURL = base.appendingPathComponent("data/services/tokens/issue")
            basic = true
        case .startSession:
            method = "POST"
            allowedURL = base.appendingPathComponent("data/JSESSION")
            basic = true
        case .verifyAccount:
            method = "GET"
            allowedURL = base.appendingPathComponent("xapi/users/username")
        case .endSession:
            method = "DELETE"
            allowedURL = base.appendingPathComponent("data/JSESSION")
        case .read(let operation):
            method = "GET"
            allowedURL = try operation.url(at: base)
            if case .download(_, _, let destination) = operation {
                guard destination.isFileURL else { throw XNATError.blocked }
                file = destination
            }
        }
        // Compare the serialized target, without decoding or normalizing untrusted
        // paths. This binds scheme, host, port, site path and every query item.
        guard request.httpMethod == method,
              url.absoluteString.utf8.elementsEqual(allowedURL.absoluteString.utf8),
              Self.allowedHeaders(request, basic: basic) else { throw XNATError.blocked }
        return try await transport.send(request, to: file, progress: progress)
    }

    private static func allowedHeaders(_ request: URLRequest, basic: Bool) -> Bool {
        let headers = request.allHTTPHeaderFields ?? [:]
        if basic {
            guard let authorization = request.value(forHTTPHeaderField: "Authorization"),
                  authorization.hasPrefix("Basic "),
                  let value = Data(base64Encoded: String(authorization.dropFirst(6))), !value.isEmpty,
                  request.value(forHTTPHeaderField: "Cache-Control") == "no-store" else { return false }
            return headers.allSatisfy { name, value in
                switch name.lowercased() {
                case "authorization", "cache-control": return true
                case "accept": return value == "application/json"
                default: return false
                }
            }
        }
        let prefix = "JSESSIONID="
        guard headers.count == 1, let cookie = request.value(forHTTPHeaderField: "Cookie"),
              cookie.hasPrefix(prefix) else { return false }
        return XNATPath.valid(String(cookie.dropFirst(prefix.count)))
    }
}

/// Accept only calendar dates and fixed field names, including for restored searches.
struct XNATDateWindow: Equatable {
    enum Field: String { case scanned = "date", added = "insert_date" }
    let field: Field
    let start: String
    let end: String
    let days: Int
    let parameter: String

    init?(field: Field, start: String, end: String) {
        let style = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
        guard start.count == 10, end.count == 10, start <= end,
              let first = try? style.parse(start), style.format(first) == start,
              let last = try? style.parse(end), style.format(last) == end else { return nil }
        self.field = field
        self.start = start
        self.end = end
        days = Int(last.timeIntervalSince(first) / 86400) + 1
        func format(_ iso: String) -> String {
            "\(iso.dropFirst(5).prefix(2))/\(iso.suffix(2))/\(iso.prefix(4))"
        }
        // Include uploads throughout the final day even for timestamp comparisons
        // against midnight. The exact inclusive day filter still runs locally.
        let upper = field == .added ? style.format(last.addingTimeInterval(86400)) : end
        parameter = start == upper ? format(start) : "\(format(start))-\(format(upper))"
    }

    func covers(_ other: Self?) -> Bool {
        guard let other else { return false }
        return field == other.field && start <= other.start && end >= other.end
    }

    func contains(_ session: XNATSession) -> Bool {
        let day = field == .added ? session.added : session.scanned
        return start <= day && day <= end
    }
}

/// No caller-supplied URL, path, HTTP method or query dictionary. Adding an
/// operation requires an explicit decision here about its route and parameters.
enum XNATListing {
    case projects
    case sessions(XNATSessionQuery, fields: Set<XNATSessionField> = [], window: XNATDateWindow? = nil)
    case scans(session: String)
    case dicomFiles(session: String, scan: String)

    var pageSize: Int? {
        switch self {
        case .sessions: 5_000
        case .projects: 500
        // These endpoints normally return one complete, unpaged list.
        case .scans, .dicomFiles: nil
        }
    }
}

enum XNATRead {
    case page(XNATListing, offset: Int)
    case download(session: String, scan: String, to: URL)

    func url(at base: URL) throws -> URL {
        let path: String
        var items: [URLQueryItem]
        switch self {
        case .download(let session, let scan, _):
            path = try Self.files(session, scan)
            items = [.init(name: "format", value: "zip")]
        case .page(let listing, let offset):
            guard offset >= 0, offset <= NativeArchive.entryLimit else { throw XNATError.blocked }
            items = [.init(name: "format", value: "json")]
            if listing.pageSize != nil || offset > 0 {
                items.append(.init(name: "limit", value: String(listing.pageSize ?? 500)))
                items.append(.init(name: "offset", value: String(offset)))
            }
            switch listing {
            case .projects:
                path = "projects"
                items.append(.init(name: "accessible", value: "true"))
            case .sessions(let query, let fields, let window):
                items.append(.init(name: "xsiType", value: "xnat:mrSessionData"))
                if let window { items.append(.init(name: window.field.rawValue, value: window.parameter)) }
                let required = "ID,label,subject_ID,date,insert_date,xsiType,project,scanner"
                let extra = XNATSessionField.allCases.filter(fields.contains).map(\.rawValue)
                items.append(.init(name: "columns", value: ([required] + extra).joined(separator: ",")))
                switch query {
                case .project(let project):
                    path = "projects/\(try Self.identifier(project))/experiments"
                case .scanner(let value):
                    let scanner = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !scanner.isEmpty, !scanner.contains("*"),
                          scanner.rangeOfCharacter(from: .controlCharacters) == nil else { throw XNATError.blocked }
                    path = "experiments"
                    items.append(.init(name: "scanner", value: scanner))
                }
            case .scans(let session):
                path = "experiments/\(try Self.identifier(session))/scans"
            case .dicomFiles(let session, let scan):
                path = try Self.files(session, scan)
            }
        }
        let endpoint = base.appendingPathComponent("data/" + path)
        guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { throw XNATError.blocked }
        parts.queryItems = items
        // Preserve literal plus signs and semicolons in scanner names even on
        // servers that interpret these as spaces or parameter separators.
        parts.percentEncodedQuery = parts.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
            .replacingOccurrences(of: ";", with: "%3B")
        guard let url = parts.url else { throw XNATError.blocked }
        return url
    }

    private static func identifier(_ value: String) throws -> String {
        guard XNATPath.valid(value) else { throw XNATError.blocked }
        return value
    }

    private static func files(_ session: String, _ scan: String) throws -> String {
        guard scan.uppercased() != "ALL" else { throw XNATError.blocked }
        return "experiments/\(try identifier(session))/scans/\(try identifier(scan))/resources/DICOM/files"
    }
}
