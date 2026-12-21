// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Testing

@Suite("XNAT read-only enforcement")
struct XNATReadOnlyTests {
    private typealias Purpose = XNATReadOnlyPolicy.Purpose
    private let base = URL(string: "https://example.org:8443/lab/xnat")!
    private let list = XNATRead.page(.projects, offset: 0)
    private let zip = URL(fileURLWithPath: "/tmp/fictional-scan.zip")

    private actor Recorder: XNATTransport {
        var count = 0
        func send(_ request: URLRequest, to file: URL?, progress: XNATDownloadProgress?) async throws -> Data {
            count += 1
            return Data()
        }
    }

    private func request(_ url: URL, _ method: String = "GET", basic: Bool = false) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if basic {
            request.setValue("Basic " + Data("user:fixture".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
            request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        } else {
            request.setValue("JSESSIONID=fixture.id", forHTTPHeaderField: "Cookie")
        }
        return request
    }

    private func blocked(_ requests: [(URLRequest, Purpose)], server: URL? = nil) async {
        let recorder = Recorder()
        let network = XNATReadOnlyPolicy(base: server ?? base, transport: recorder)
        for (request, purpose) in requests {
            await #expect(throws: XNATError.blocked) { try await network.send(request, for: purpose) }
        }
        #expect(await recorder.count == 0)
    }

    @Test("Research writes, unknown GETs and method overrides never reach the transport")
    func researchWrites() async throws {
        let read = Purpose.read(list)
        let projects = try list.url(at: base)
        let download = XNATRead.download(session: "E1", scan: "1", to: zip)
        let files = try download.url(at: base)
        var rejects: [(URLRequest, Purpose)] = [
            (request(base.appendingPathComponent("data/projects/A"), "DELETE"), .endSession),
            (request(base.appendingPathComponent("data/experiments/E1"), "PATCH"), read),
            (request(files, "PUT"), .read(download)),
            (request(files, "POST", basic: true), .startSession),
            (request(base.appendingPathComponent("data/unknown")), read),
            (request(files), read), (request(projects), .read(download))
        ]
        for method in ["POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS", "MOVE"] {
            rejects.append((request(projects, method), read))
        }
        for name in ["X-HTTP-Method-Override", "X-Method-Override", "X-Original-URL", "Host", "Content-Type"] {
            var override = request(projects)
            override.setValue("fixture", forHTTPHeaderField: name)
            rejects.append((override, read))
        }
        var body = request(projects)
        body.httpBody = Data("fixture".utf8)
        var stream = request(files)
        stream.httpBodyStream = InputStream(data: Data("fixture".utf8))
        rejects += [(body, read), (stream, .read(download))]
        await blocked(rejects)
    }

    @Test("Only the configured HTTPS origin, port, site path and exact query are authorized")
    func targetAndParameters() async throws {
        let projects = try list.url(at: base)
        let suffix = "/data/projects?" + (try #require(projects.query))
        let servers = ["http://example.org:8443/lab/xnat", "https://other.example:8443/lab/xnat",
                       "https://example.org/lab/xnat", "https://example.org:8443/lab/xnat2",
                       "https://example.org:8443/other/xnat", "https://user@example.org:8443/lab/xnat",
                       base.absoluteString + "/../xnat", base.absoluteString + "/%2e%2e/xnat",
                       base.absoluteString + "/"]
        var rejects = try servers.map { (request(try #require(URL(string: $0 + suffix))), Purpose.read(list)) }
        for extra in ["&new=value", "&format=json", "&offset=3", "&_method=DELETE", "#fragment"] {
            rejects.append((request(try #require(URL(string: projects.absoluteString + extra))), .read(list)))
        }
        rejects.append((request(try XNATRead.page(.projects, offset: 1).url(at: base)), .read(list)))
        rejects.append((request(base.appendingPathComponent("data/projects")), .read(list)))
        let zipRead = XNATRead.download(session: "E1", scan: "1", to: zip)
        let fileURL = try zipRead.url(at: base)
        for replacement in ["DICOM2", "OTHER", "%44ICOM", "DICOM%2Ffiles"] {
            let changed = fileURL.absoluteString.replacingOccurrences(of: "DICOM", with: replacement)
            rejects.append((request(try #require(URL(string: changed))), .read(zipRead)))
        }
        await blocked(rejects)
        let insecure = try #require(URL(string: servers[0]))
        await blocked([(request(try list.url(at: insecure)), .read(list))], server: insecure)
    }

    @Test("Authentication exceptions are bound to their method, path, credential type and purpose")
    func authentication() async throws {
        let issue = base.appendingPathComponent("data/services/tokens/issue")
        let login = base.appendingPathComponent("data/JSESSION")
        let who = base.appendingPathComponent("xapi/users/username")
        var body = request(login, "POST", basic: true)
        body.httpBody = Data("fixture".utf8)
        await blocked([
            (request(issue, basic: true), .read(list)),
            (request(issue), .issueToken),
            (request(issue, "POST", basic: true), .issueToken),
            (request(issue.appendingPathComponent("user/other"), basic: true), .issueToken),
            (request(login, "POST", basic: true), .endSession),
            (request(login, "DELETE"), .startSession),
            (request(login, "DELETE"), .read(list)),
            (request(login.appendingPathComponent("other"), "DELETE"), .endSession),
            (request(login.appending(queryItems: [.init(name: "extra", value: "x")]), "DELETE"), .endSession),
            (request(login, "POST"), .startSession), (body, .startSession),
            (request(who, basic: true), .verifyAccount),
            (request(try list.url(at: base), basic: true), .read(list))
        ])
        let recorder = Recorder()
        let network = XNATReadOnlyPolicy(base: base, transport: recorder)
        _ = try await network.send(request(issue, basic: true), for: .issueToken)
        _ = try await network.send(request(login, "POST", basic: true), for: .startSession)
        _ = try await network.send(request(who), for: .verifyAccount)
        _ = try await network.send(request(login, "DELETE"), for: .endSession)
        #expect(await recorder.count == 4)
    }

    @Test("The column chooser cannot introduce arbitrary session fields or expand a different request")
    func columnAllowlist() async throws {
        let query = XNATSessionQuery.scanner("MR-03")
        let standard = XNATRead.page(.sessions(query), offset: 0)
        let expanded = XNATRead.page(.sessions(query, fields: [.operatorName, .fieldStrength]), offset: 0)
        let url = try expanded.url(at: base)
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.first { $0.name == "columns" }?.value == "ID,label,subject_ID,date,insert_date,xsiType,project,scanner,fieldStrength,operator")
        let edited = try #require(URL(string: url.absoluteString.replacingOccurrences(of: "operator", with: "otherField")))
        await blocked([(request(url), .read(standard)), (request(edited), .read(expanded))])
    }

    @Test("The recent scan range and file manifest cannot be substituted for other reads")
    func recentListing() async throws {
        let recent = try #require(XNATDateWindow(field: .scanned, start: "2025-12-01", end: "2026-01-01"))
        let query = XNATSessionQuery.project("A")
        let full = XNATRead.page(.sessions(query), offset: 0)
        let preview = XNATRead.page(.sessions(query, window: recent), offset: 0)
        let files = XNATRead.page(.dicomFiles(session: "E1", scan: "1"), offset: 0)
        let url = try preview.url(at: base)
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.first { $0.name == "date" }?.value == recent.parameter)
        #expect(recent.parameter == "12/01/2025-01/01/2026")
        #expect(XNATDateWindow(field: .scanned, start: "2025-12-01&foo=true", end: "2026-01-01") == nil)
        #expect(XNATDateWindow(field: .added, start: "2026-02-30", end: "2026-03-01") == nil)
        let upload = try #require(XNATDateWindow(field: .added, start: recent.start, end: recent.end))
        let added = XNATRead.page(.sessions(query, window: upload), offset: 0)
        #expect(upload.parameter == "12/01/2025-01/02/2026")
        let manifest = try files.url(at: base)
        #expect(manifest.query == "format=json")
        await blocked([
            (request(url), .read(full)), (request(try full.url(at: base)), .read(preview)),
            (request(url), .read(added)), (request(try added.url(at: base)), .read(preview)),
            (request(url.appending(queryItems: [.init(name: "date", value: "*")])), .read(preview)),
            (request(manifest.appending(queryItems: [.init(name: "format", value: "zip")])), .read(files))
        ])
    }

    @Test("Typed operations reject unsafe path components and keep a scanner name inside one parameter")
    func typedOperations() async throws {
        let invalid: [XNATRead] = [
            .page(.projects, offset: -1), .page(.sessions(.project("..")), offset: 0),
            .page(.sessions(.scanner("*")), offset: 0), .page(.scans(session: "E1/../other"), offset: 0),
            .page(.dicomFiles(session: "E1", scan: "%2F"), offset: 0),
            .download(session: "E1", scan: "ALL", to: zip), .download(session: "E1", scan: "1?x", to: zip)
        ]
        for op in invalid {
            #expect(throws: XNATError.blocked) { try op.url(at: base) }
        }
        let remote = XNATRead.download(session: "E1", scan: "1", to: base)
        await blocked([(request(try remote.url(at: base)), .read(remote))])
        let value = "3T+; room &format=zip"
        let op = XNATRead.page(.sessions(.scanner(value)), offset: 500)
        let url = try op.url(at: base)
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.filter { $0.name == "format" }.map(\.value) == ["json"])
        #expect(items.first { $0.name == "scanner" }?.value == value)
        #expect(!url.absoluteString.contains("+") && !url.absoluteString.contains(";"))
    }

    @Test("Redirects are refused even within the same server")
    func redirects() async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let original = try list.url(at: base)
        let task = session.dataTask(with: original) // Never resumed.
        for target in [base.appendingPathComponent("data/services/tokens/issue"), URL(string: "https://other.example/")!] {
            let response = try #require(HTTPURLResponse(url: original, statusCode: 307, httpVersion: nil,
                                                        headerFields: ["Location": target.absoluteString]))
            let result: URLRequest? = await withCheckedContinuation { continuation in
                XNATRedirectBlocker().urlSession(session, task: task, willPerformHTTPRedirection: response,
                                                newRequest: request(target)) { continuation.resume(returning: $0) }
            }
            #expect(result == nil)
        }
    }
}
