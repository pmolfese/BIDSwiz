// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import SwiftUI
import Testing

@Suite("XNAT source plug-in")
struct XNATTests {
    private let server = URL(string: "https://demo.example/xnat")!
    private let token = XNATToken(alias: "demo", secret: "test-secret")
    private let passwordLogin = XNATCredentials.password(username: " researcher ", password: " pa:ss ")

    private final class Vault: XNATVault {
        var items: [UUID: XNATToken] = [:]
        func read(_ site: XNATSite) throws -> XNATToken? { items[site.id] }
        func store(_ token: XNATToken?, for site: XNATSite) throws { items[site.id] = token }
    }

    private actor Server: XNATTransport {
        var requests: [URLRequest] = []
        var expireOnce = true
        var wrongSize = false
        var cancelTransfer = false
        var omitSizes = false
        func omitFileSizes() { omitSizes = true }
        func cancelNextTransfer() { cancelTransfer = true }
        var mixedIDs = false
        func useMixedIDs() { mixedIDs = true }
        var user = "researcher"
        var issuance: Result<String, XNATError> = .success(#"{"alias":"demo","secret":"test-secret","singleUse":false,"id":1}"#)
        func respondToIssue(_ result: Result<String, XNATError>) { issuance = result }
        func changeUser() { user = "other" }
        func corruptListing() { wrongSize = true }

        func send(_ request: URLRequest, to file: URL?, progress: XNATDownloadProgress?) async throws -> Data {
            requests.append(request)
            let url = try #require(request.url)
            #expect(url.host == "demo.example")
            #expect(url.scheme == "https")
            #expect(!url.absoluteString.contains("test-secret"))
            if url.path == "/xnat/data/services/tokens/issue" {
                #expect(request.httpMethod == "GET")
                #expect(url.absoluteString == "https://demo.example/xnat/data/services/tokens/issue")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("researcher: pa:ss ".utf8).base64EncodedString())
                #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
                #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-store")
                #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
                return Data(try issuance.get().utf8)
            }
            if request.httpMethod == "POST" {
                #expect(url.path == "/xnat/data/JSESSION")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("demo:test-secret".utf8).base64EncodedString())
                return Data("abc123456.route".utf8)
            }
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.value(forHTTPHeaderField: "Cookie") == "JSESSIONID=abc123456.route")
            if request.httpMethod == "DELETE" {
                #expect(url.path == "/xnat/data/JSESSION")
                return Data()
            }
            #expect(request.httpMethod == "GET")
            if url.path == "/xnat/xapi/users/username" { return Data(user.utf8) }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func param(_ name: String) -> String? { query.first { $0.name == name }?.value }
            func json(_ rows: [[String: Any]], total: Int? = nil) throws -> Data {
                try JSONSerialization.data(withJSONObject: ["ResultSet": ["Result": rows, "totalRecords": String(total ?? rows.count)]])
            }
            switch url.path {
            case "/xnat/data/projects":
                if mixedIDs {
                    return try json([["id": "A"], ["ID": "sensitive/path"], ["name": "Private project"],
                                     ["ID": "B", "id": "C"], ["ID": true], ["ID": "A"]])
                }
                if expireOnce { expireOnce = false; throw XNATError.signIn }
                #expect(param("accessible") == "true")
                let id = param("offset") == "0" ? "A" : "B"
                return try json([["ID": id, "name": "Study " + id]], total: 2)
            case "/xnat/data/projects/Bounded/experiments":
                if param("insert_date") != nil {
                    #expect(param("insert_date") == "12/01/2026-12/21/2026")
                    return try json([["ID": "Late", "insert_date": "2026-12-20 17:25:00", "date": "2015-04-11"],
                                     ["ID": "Next", "insert_date": "2026-12-21 00:00:00"]])
                }
                #expect(param("date") == "12/01/2026-12/20/2026")
                if param("offset") == "0" {
                    return try json([["ID": "First", "date": "2026-12-01"]], total: 2)
                }
                #expect(param("offset") == "1")
                return try json([["ID": "Last", "date": "2026-12-20"]], total: 2)
            case "/xnat/data/projects/Large/experiments", "/xnat/data/projects/Legacy/experiments":
                #expect(param("limit") == "5000")
                let window = try #require(XNATSearch(byScan: true).dateWindow([:]))
                let recent = ["ID": "New", "date": window.end, "insert_date": window.end]
                let late = ["ID": "Late", "date": "2001-01-01", "insert_date": window.end]
                if let date = param("date") {
                    #expect(date == window.parameter)
                    #expect(param("offset") == "0")
                    if url.path.contains("Legacy") { throw XNATError.response }
                    // A server can ignore the date filter or return only a small first page.
                    return try json([recent, late], total: 3)
                }
                if param("offset") == "0" { return try json([late, recent], total: 3) }
                #expect(param("offset") == "2")
                return try json([["ID": "Old", "date": "2000-01-01"]], total: 3)
            case "/xnat/data/projects/A/experiments":
                if mixedIDs {
                    return try json([["Id": "E1", "label": "Private label"], ["ID": "Private session"], ["ID": ".."]])
                }
                #expect(param("xsiType") == "xnat:mrSessionData")
                #expect(param("scanner") == nil)
                #expect(param("columns")?.contains("scanner") == true)
                if param("columns")?.contains("fieldStrength") == true {
                    #expect(param("columns") == "ID,label,subject_ID,date,insert_date,xsiType,project,scanner,fieldStrength,coil,session_type,modality")
                    return try json([["ID": "E1", "fieldstrength": 3, "xnat:mrSessionData/coil": "Head 32",
                                      "xnat:imageSessionData/session_type": "Research", "MODALITY": "MR", "operator": "ignored"],
                                     ["ID": "E2"]])
                }
                return try json([["ID": "E1", "label": "MR001", "xsiType": "xnat:mrSessionData",
                                  "date": "2025-01-01", "insert_date": "2026-12-01 10:12:00", "subject_ID": "S1"],
                                 ["ID": "E2", "xsiType": "xnat:petSessionData"]])
            case "/xnat/data/experiments":
                #expect(param("xsiType") == "xnat:mrSessionData")
                if param("scanner") == "UNKNOWN" { return try json([["ID": "E3", "project": "B"]]) }
                #expect(param("scanner") == "MR 3T & 1")
                #expect(param("columns") == "ID,label,subject_ID,date,insert_date,xsiType,project,scanner")
                #expect(param("format") == "json")
                #expect(file == nil)
                if param("offset") == "0" {
                    return try json([["ID": "E1", "project": "A", "scanner": "MR 3T & 1", "label": "V1"],
                                     ["ID": "E2", "project": "B", "scanner": "MR 3T & 10"],
                                     ["ID": "E3", "project": "B"]], total: 6)
                }
                #expect(param("offset") == "3")
                return try json([["ID": "E4", "project": "B", "scanner": "mr 3t & 1 ", "label": "V1"],
                                 ["ID": "E1", "project": "A", "scanner": "MR 3T & 1"],
                                 ["ID": "E5", "scanner": "MR 3T & 1", "xsiType": "xnat:petSessionData"]], total: 6)
            case "/xnat/data/experiments/E1/scans":
                if mixedIDs { return try json([["id": 1], ["ID": "Private/scan"]]) }
                return try json([["ID": "2", "type": "BOLD"], ["id": 1, "series_description": "T1 MPRAGE", "type": "T1", "quality": "usable"]])
            case "/xnat/data/experiments/E2/scans/1/resources/DICOM/files":
                #expect(url.query == "format=json")
                let names = (0..<1201).map { ["Name": "\($0).dcm"] }
                return try JSONSerialization.data(withJSONObject: ["ResultSet": ["Result": names]])
            case "/xnat/data/experiments/E2/scans/2/resources/DICOM/files":
                return try json([["Name": "one.dcm"]], total: 2)
            case "/xnat/data/experiments/E1/scans/1/resources/DICOM/files",
                 "/xnat/data/experiments/E1/scans/2/resources/DICOM/files":
                let number = url.path.contains("/scans/1/") ? 1 : 2
                let fixture = try ArchiveFixture()
                var listing: [[String: Any]] = []
                for slice in 0..<8 {
                    let data = ImageFixture.dicom(number: number, slice: slice, name: "MPRAGE")
                    let name = "\(slice).dcm"
                    try data.write(to: fixture.inputs.appendingPathComponent(name))
                    listing.append(["Name": name, "Size": data.count + (wrongSize && number == 2 ? 1 : 0)])
                }
                if let file {
                    #expect(param("format") == "zip")
                    progress?(1024, number == 1 ? 4096 : NSURLSessionTransferSizeUnknown)
                    try FileManager.default.copyItem(at: fixture.makeArchive(.zip), to: file)
                    if cancelTransfer {
                        cancelTransfer = false
                        withUnsafeCurrentTask { $0?.cancel() }
                        try Task.checkCancellation()
                    }
                    return Data()
                }
                #expect(param("format") == "json")
                return try json(omitSizes ? listing.map { row in
                    var copy = row; copy["Size"] = nil; return copy
                } : listing)
            default: throw XNATError.response
            }
        }
    }

    private actor ConcurrentServer: XNATTransport {
        let base = Server()
        let failFirst: Bool
        let slow: Bool
        var active = 0
        var peak = 0
        var started = 0
        init(failFirst: Bool = false, slow: Bool = false) { self.failFirst = failFirst; self.slow = slow }

        func send(_ request: URLRequest, to file: URL?, progress: XNATDownloadProgress?) async throws -> Data {
            guard let file else { return try await base.send(request, to: nil, progress: progress) }
            active += 1; started += 1; peak = max(peak, active)
            let first = started == 1
            defer { active -= 1 }
            if failFirst && first {
                try await Task.sleep(for: .milliseconds(150))
                try Data("partial".utf8).write(to: file)
                throw XNATError.changed
            }
            try await Task.sleep(for: .milliseconds(slow || failFirst ? 5_000 : 200))
            return try await base.send(request, to: file, progress: progress)
        }
    }

    @Test("Simultaneous session transfers respect the chosen limit and preserve output order", arguments: [1, 2, 4])
    func concurrentDownloads(limit: Int) async throws {
        let root = try ArchiveFixture()
        let http = ConcurrentServer()
        let client = XNATConnection(base: server, transport: http, vault: Vault())
        let site = try await client.connect(credentials: .alias(token), name: "Lab", existing: nil, remember: false)
        let studies = (1...6).map { XNATStudy(site: site, session: XNATSession(id: "E1", label: "Session \($0)", scans: ["1"]), connection: client) }
        let quiet = NativeProgress { _ in }
        let plan = try await XNATDownloads.plan(studies, progress: quiet)
        let meter = XNATDownloadRate(start: 0)
        let output = try await XNATDownloads.download(plan, to: root.root.appendingPathComponent("Downloads"), progress: quiet,
                                                    concurrency: limit, received: { meter.record($0) })
        #expect(await http.peak == limit)
        #expect(await http.active == 0)
        #expect(await http.started == 6)
        #expect(meter.snapshot(at: 1).bytes == 6 * 1_024)
        let index = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent("index.json"))) as? [[String: Any]])
        #expect(index.compactMap { $0["label"] as? String } == (1...6).map { "Session \($0)" })
        let listing = try XNATDownloadedSessions.list(in: output.deletingLastPathComponent())
        #expect(listing.sessions.count == 6 && listing.sessions.allSatisfy(\.ready))
        #expect(listing.sessions.allSatisfy { $0.scans.first?.description == "T1 MPRAGE" && $0.scans.first?.quality == "usable" })
    }

    @Test("Failure and cancellation stop concurrent workers before removing partial output", arguments: [false, true])
    func concurrentCleanup(cancel: Bool) async throws {
        let root = try ArchiveFixture()
        let http = ConcurrentServer(failFirst: !cancel, slow: true)
        let client = XNATConnection(base: server, transport: http, vault: Vault())
        let site = try await client.connect(credentials: .alias(token), name: "Lab", existing: nil, remember: false)
        let study = XNATStudy(site: site, session: XNATSession(id: "E1", label: "Demo", scans: ["1"]), connection: client)
        let quiet = NativeProgress { _ in }
        let plan = try await XNATDownloads.plan([study, study, study, study], progress: quiet)
        let folder = root.root.appendingPathComponent("Downloads")
        let job = Task { try await XNATDownloads.download(plan, to: folder, progress: quiet) }
        if cancel {
            for _ in 0..<200 {
                if await http.active == 2 { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(await http.active == 2)
            job.cancel()
            await #expect(throws: CancellationError.self) { try await job.value }
        } else {
            await #expect(throws: XNATError.changed) { try await job.value }
        }
        #expect(await http.active == 0)
        #expect(await http.started == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test("Date filters request only the bounded listing and stop when all matching pages have arrived")
    func boundedSessions() async throws {
        let http = Server()
        let client = XNATConnection(base: server, transport: http, vault: Vault())
        _ = try await client.connect(credentials: .alias(token), name: "Lab", existing: nil, remember: false)
        let scope = XNATSearch(project: "Bounded")
        #expect(scope.dateWindow([:])?.days == 30)
        let added = try #require(scope.dateWindow([.added: .dates(from: "2026-12-01", through: "2026-12-20")]))
        #expect(added.days == 20)
        let byUpload = try await client.sessions(.project("Bounded"), window: added) { _ in }
        #expect(byUpload.items.map(\.id) == ["Late"])
        #expect(byUpload.coverage == added)
        #expect(await http.requests.count == 3)
        let scan = try #require(scope.dateWindow([.scanned: .values(["2026-12-20", "2026-12-01"])]))
        let byScan = try await client.sessions(.project("Bounded"), window: scan) { _ in }
        #expect(byScan.items.map(\.id) == ["First", "Last"])
        #expect(byScan.coverage == scan)
        #expect(await http.requests.count == 5)
        #expect(!scan.covers(added))
        #expect(scan.covers(scope.dateWindow([.scanned: .values(["2026-12-10"])])))
        #expect(!scan.covers(nil))
        #expect(scope.dateWindow([.added: .values(["", "2026-12-19"])]) == nil)
        #expect(XNATSearch(days: 0).dateWindow([:]) == nil)
        #expect(XNATSearch(days: 7).dateWindow([:])?.field == .added)
        #expect(XNATSearch(days: 90, byScan: true).dateWindow([:])?.field == .scanned)
    }

    @Test("An ignored upload filter falls back to a complete listing including late uploads")
    func uploadFallback() async throws {
        let http = Server()
        let client = XNATConnection(base: server, transport: http, vault: Vault())
        _ = try await client.connect(credentials: .alias(token), name: "Lab", existing: nil, remember: false)
        let window = try #require(XNATDateWindow(field: .added, start: "2026-09-01", end: "2026-12-20"))
        let result = try await client.sessions(.project("A"), window: window)
        #expect(result.items.map(\.id) == ["E1"])
        #expect(result.coverage == nil)
        #expect(await http.requests.count == 4)
    }

    @Test("Large file manifests without a total are read once, while genuinely repeated pages are refused")
    func fileManifest() async throws {
        let http = Server()
        let client = XNATConnection(base: server, transport: http, vault: Vault())
        _ = try await client.connect(credentials: .alias(token), name: "Lab", existing: nil, remember: false)
        let files = try await client.rows(.dicomFiles(session: "E2", scan: "1"))
        #expect(files.count == 1201)
        #expect(files.last?["Name"] == "1200.dcm")
        #expect(await http.requests.count == 3)
        await #expect(throws: XNATError.repeatedPage) {
            try await client.rows(.dicomFiles(session: "E2", scan: "2"))
        }
    }

    @Test("Recent scans arrive before the full listing, with late uploads retained and smaller pages honored")
    @MainActor func recentSessions() async throws {
        let http = Server()
        let root = try ArchiveFixture()
        let log = XNATDiagnostics(directory: root.root.appendingPathComponent("Logs"))
        let client = XNATConnection(base: server, transport: http, vault: Vault(), diagnostics: log)
        _ = try await client.connect(credentials: .alias(token), name: "Lab", existing: nil, remember: false)
        for project in ["Large", "Legacy"] {
            var events: [String] = []
            let result = try await client.sessions(.project(project)) { event in
                switch event {
                case .recent(let rows): events.append(rows.map(\.id).joined(separator: ","))
                case .loading(let count, let total):
                    #expect(total == 3)
                    events.append(String(count))
                }
            }
            #expect(events == (project == "Large" ? ["New", "2", "3"] : ["2", "3"]))
            #expect(result.items.map(\.id) == ["Late", "New", "Old"])
            let added = XNATColumnFilters().filtered(result.items, scope: .init(project: project), text: "")
            #expect(added.map(\.id) == ["Late", "New"])
        }
        let report = try String(contentsOf: log.file, encoding: .utf8)
        #expect(report.contains("sessions page=2 received=3 total=3 elapsedMs="))
        #expect(report.contains("dateFilter=date days=30"))
        #expect(!report.contains("Large") && !report.contains("Legacy") && !report.contains("Late"))
    }

    @Test("Invalid IDs are isolated when browsing, stop incomplete downloads and produce only redacted counts")
    func listingDiagnostics() async throws {
        let root = try ArchiveFixture()
        let log = XNATDiagnostics(directory: root.root.appendingPathComponent("Logs"))
        let http = Server()
        await http.useMixedIDs()
        let client = XNATConnection(base: server, transport: http, vault: Vault(), diagnostics: log)
        let site = try await client.connect(credentials: .alias(token), name: "Lab", existing: nil, remember: false)
        let projects = try await client.projects()
        #expect(projects.items.map(\.id) == ["A"])
        #expect(projects.skipped == 4)
        let sessions = try await client.sessions(.project("A"))
        #expect(sessions.items.map(\.id) == ["E1"])
        #expect(sessions.skipped == 2)
        let study = XNATStudy(site: site, session: try #require(sessions.items.first), connection: client)
        let target = root.root.appendingPathComponent("session")
        await #expect(throws: (any Error).self) {
            try await study.download(into: target, progress: NativeProgress { _ in })
        }
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(await http.requests.count == 5)
        await #expect(throws: XNATError.blocked) { try await client.sessions(.project("sensitive/path")) }
        #expect(await http.requests.count == 5)
        let contents = try String(contentsOf: log.file, encoding: .utf8)
        #expect(contents.contains("projects checked=6 alternateCase=1 rejected=4 missing=2 conflicting=1 punctuation=1"))
        #expect(contents.contains("sessions checked=3 alternateCase=1 rejected=2 dotSegment=1 whitespace=1"))
        #expect(contents.contains("scans checked=2 alternateCase=1 rejected=1 punctuation=1"))
        #expect(contents.contains("sessions failed=blocked"))
        for privateValue in ["Private", "sensitive", "researcher", "E1", "demo", token.secret, "abc123456", "https"] {
            #expect(!contents.contains(privateValue))
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: log.file.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
    }

    @Test("Cross-project searches use paged scanner GETs, verify exact matches and deduplicate by accession")
    func byScanner() async throws {
        let http = Server()
        let client = XNATConnection(base: server, transport: http, vault: Vault())
        _ = try await client.connect(credentials: .alias(token), name: "Lab", existing: nil, remember: false)
        let rows = try await client.sessions(.scanner(" MR 3T & 1 ")).items
        #expect(rows.map(\.id) == ["E1", "E4"])
        #expect(rows.map(\.project) == ["A", "B"])
        #expect(rows.allSatisfy { $0.matches("", since: "", byScanDate: false, scanner: "MR 3T & 1") })
        for invalid in [" ", "*", "MR*"] {
            await #expect(throws: (any Error).self) { try await client.sessions(.scanner(invalid)) }
        }
        #expect(await http.requests.count == 4)
        await #expect(throws: (any Error).self) { try await client.sessions(.scanner("UNKNOWN")) }
    }

    @Test("Search criteria round-trip locally, roll forward by day and have one default per connection")
    func savedSearches() throws {
        let a = UUID(), b = UUID()
        var library = XNATSearchLibrary()
        let project = XNATSearch(project: "A")
        let scanner = XNATSearch(scanner: "MRI01", days: 7, byScan: true)
        #expect(project.query == .project("A"))
        #expect(scanner.query == .scanner("MRI01"))
        #expect(XNATSearch().query == nil)
        #expect(XNATSearch(days: 0).since().isEmpty)
        let day = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 4, hour: 12)))
        #expect(scanner.since(day) == "2025-12-29")
        #expect(scanner.since(day.addingTimeInterval(86400)) == "2025-12-30")
        let first = XNATSavedSearch(id: UUID(), siteID: a, name: "Study", filters: project, isDefault: true)
        let second = XNATSavedSearch(id: UUID(), siteID: a, name: "Weekly", filters: scanner, isDefault: true)
        library.save(first)
        library.save(.init(id: UUID(), siteID: b, name: "Study", filters: project, isDefault: true))
        library.save(second)
        library = try JSONDecoder().decode(XNATSearchLibrary.self, from: JSONEncoder().encode(library))
        #expect(library.searches(for: a).filter(\.isDefault).map(\.filters) == [scanner])
        library.setDefault(first.id, for: a)
        #expect(library.searches(for: a).filter(\.isDefault).map(\.filters) == [project])
        library.remove(first.id)
        #expect(library.searches(for: a).map(\.id) == [second.id])
        library.forget(siteID: a)
        #expect(library.searches(for: a).isEmpty)
        #expect(library.searches(for: b).first?.isDefault == true)
    }

    @Test("Column filters combine values, independent dates, exact studies, scanner scope and text")
    func filterColumns() {
        let rows = [
            XNATSession(id: "A1", label: "Study1", subject: "S1", added: "2001-02-03", scanned: "2001-01-01",
                        project: "A", scanner: "MR1", details: [.coil: "Head"]),
            XNATSession(id: "A2", label: "Study10", added: "2001-02-04", scanned: "2001-01-02", project: "A", scanner: "MR2"),
            XNATSession(id: "B1", label: "Study1", added: "2001-02-04", scanned: "2001-01-03", project: "B", scanner: "MR1"),
            XNATSession(id: "B2", label: "Study2", project: "B", scanner: "MR1")
        ]
        var rules: XNATColumnFilters = [:]
        func ids(_ text: String = "", scanner: String = "") -> [String] {
            rules.filtered(rows, scope: .init(scanner: scanner), text: text).map(\.id)
        }
        #expect(ids().isEmpty)
        rules.setValue("2001-01-01", for: .scanned, included: true)
        rules.setValue("2001-01-03", for: .scanned, included: true)
        #expect(ids() == ["A1", "B1"])
        rules[.scanned] = .dates(from: "2001-01-01", through: "2001-01-03")
        #expect(ids() == ["A1", "A2", "B1"])
        #expect(ids(scanner: "mr1") == ["A1", "B1"])
        #expect(ids("S1") == ["A1"])
        rules[.added] = .dates(from: "2001-02-04", through: "2001-02-04")
        #expect(ids() == ["A2", "B1"])
        rules[.added] = nil
        rules[.project] = .values(["A"])
        rules[.scanner] = .values(["MR1", "MR2"])
        rules[.label] = .values(["Study1"])
        #expect(ids() == ["A1"])
        rules.setValue("Study1", for: .label, included: false)
        #expect(rules[.label] == nil)
        rules[.coil] = .values([""])
        #expect(ids() == ["A2"])
        rules[.scanned] = nil
        #expect(ids().isEmpty)
    }

    @Test("Saved searches retain reusable filters and omit identifying column values on save and update")
    func saveColumnFilters() throws {
        let site = UUID(), id = UUID()
        var library = XNATSearchLibrary()
        let keep: XNATColumnFilters = [.project: .values(["A", "B"]), .scanner: .values(["MR1"]),
                                      .scanned: .dates(from: "2026-01-04", through: "2026-02-10")]
        var filters = keep
        for key in [XNATColumn.label, .subject, .accession, .operatorName] {
            filters[key] = .values(["private-\(key.rawValue)"])
        }
        library.save(.init(id: id, siteID: site, name: "Winter", filters: .init(scanner: "MR1"),
                           isDefault: true, columnFilters: filters))
        #expect(library.searches(for: site).first?.columnFilters == keep)
        filters[.scanned] = .values(["2026-01-10", "2026-02-01"])
        library.updateColumns(Data(), sortOrder: [.init(.project), .initial(.scanned)],
                              filters: filters, for: id, siteID: site)
        let data = try JSONEncoder().encode(library)
        #expect(!String(decoding: data, as: UTF8.self).contains("private-"))
        let restored = try JSONDecoder().decode(XNATSearchLibrary.self, from: data)
        let item = try #require(restored.searches(for: site).first)
        #expect(item.columnFilters == filters.savable)
        #expect(item.sortOrder == [.init(.project), .initial(.scanned)])
        #expect(item.isDefault)
    }

    @Test("Optional acquisition columns are requested explicitly and missing fields leave the session intact")
    func optionalColumns() async throws {
        let http = Server()
        let client = XNATConnection(base: server, transport: http, vault: Vault())
        _ = try await client.connect(credentials: .alias(token), name: "Lab", existing: nil, remember: false)
        let rows = try await client.sessions(.project("A"), fields: [.modality, .sessionType, .coil, .fieldStrength]).items
        #expect(rows.map(\.id) == ["E1", "E2"])
        #expect(rows.first?.details == [.fieldStrength: "3", .coil: "Head 32", .sessionType: "Research", .modality: "MR"])
        #expect(rows.last?.details.isEmpty == true)
        #expect(await http.requests.count == 3)
    }

    @Test("Session sorts use natural labels, numeric strengths, stable ties and missing values last")
    func sortRows() {
        let rows = [
            XNATSession(id: "E10", label: "MR10", added: "2026-02-10", scanned: "2025-12-01",
                        project: "B", details: [.fieldStrength: "1.5"], scans: ["1"]),
            XNATSession(id: "E2", label: "MR2", added: "2026-01-01", scanned: "2026-01-01",
                        project: "A", details: [.fieldStrength: "1.25"], scans: ["1", "2"]),
            XNATSession(id: "E1", label: "MR2", project: "A")
        ]
        func ids(_ column: XNATColumn, _ order: SortOrder = .forward) -> [String] {
            XNATSessionSort.sorted(rows, by: [.init(column, order: order)], selected: ["E10"]).map(\.id)
        }
        #expect(ids(.label) == ["E1", "E2", "E10"])
        #expect(ids(.project, .reverse) == ["E10", "E1", "E2"])
        #expect(ids(.accession, .reverse) == ["E10", "E2", "E1"])
        #expect(ids(.added, .reverse) == ["E10", "E2", "E1"])
        #expect(ids(.scanned, .reverse) == ["E2", "E10", "E1"])
        #expect(ids(.fieldStrength) == ["E2", "E10", "E1"])
        #expect(ids(.fieldStrength, .reverse) == ["E10", "E2", "E1"])
        #expect(ids(.use) == ["E10", "E1", "E2"])
        #expect(ids(.use, .reverse) == ["E1", "E2", "E10"])
        #expect(ids(.scanCount, .reverse) == ["E2", "E10", "E1"])
    }

    @Test("Project groups use newest scans first before any label or accession tie breakers")
    func multiColumnSort() {
        let rows = [
            XNATSession(id: "1", label: "A1", scanned: "2026-02-01", project: "A"),
            XNATSession(id: "2", label: "B1", scanned: "2026-09-01", project: "B"),
            XNATSession(id: "3", label: "A2", scanned: "2026-03-01", project: "A"),
            XNATSession(id: "4", label: "A0", project: "A"),
            XNATSession(id: "5", label: "A3", scanned: "2026-03-01", project: "A"),
            XNATSession(id: "6", label: "B2", scanned: "2026-11-01", project: "B")
        ]
        func ids(_ keys: [XNATSessionSort]) -> [String] {
            XNATSessionSort.sorted(rows, by: keys, selected: ["5"]).map(\.id)
        }
        let byProject = [XNATSessionSort(.project)]
        let keys = byProject.applyingHeaderSort(byProject + [.init(.scanned)])
        #expect(keys == [.init(.project), .init(.scanned, order: .reverse)])
        #expect(ids(keys) == ["3", "5", "1", "4", "6", "2"])
        #expect(ids(keys.applyingHeaderSort([keys[0], .init(.scanned)])) == ["1", "3", "5", "4", "2", "6"])
        #expect(ids(keys.applyingHeaderSort([.init(.project, order: .reverse), keys[1]])) == ["6", "2", "3", "5", "1", "4"])
        #expect(ids(keys.applyingHeaderSort(keys + [.init(.use)])) == ["5", "3", "1", "4", "6", "2"])
        #expect(keys.applyingHeaderSort([.init(.added)] + keys) == [XNATSessionSort(.added, order: .reverse)])
    }

    @Test("Existing searches and identical filters can have independent column layouts and sorts")
    func searchColumns() throws {
        typealias Layout = TableColumnCustomization<XNATSession>
        let site = UUID(), other = UUID(), oldID = UUID()
        let legacy = """
        {"entries":[{"id":"\(oldID)","siteID":"\(site)","name":"Existing","isDefault":true,
        "filters":{"project":"A","scanner":"","days":30,"byScan":false}}]}
        """
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        var library = try decoder.decode(XNATSearchLibrary.self, from: Data(legacy.utf8))
        let original = try #require(library.searches(for: site).first)
        #expect(original.columnLayout == nil)
        #expect(original.columnFilters == nil)
        #expect(original.sort == nil)
        var layout = Layout()
        layout[visibility: "scanner"] = .hidden
        layout[visibility: "coil"] = .visible
        let custom = XNATSavedSearch(id: UUID(), siteID: site, name: "Coils", filters: original.filters,
                                    isDefault: false, columnLayout: try encoder.encode(layout), sort: XNATSessionSort(.coil))
        library.save(custom)
        layout[visibility: "coil"] = .hidden
        let updated = try encoder.encode(layout)
        let sort = [XNATSessionSort(.project), XNATSessionSort(.scanned, order: .reverse)]
        library.updateColumns(updated, sortOrder: sort, filters: [:], for: oldID, siteID: other)
        #expect(library.searches(for: site).first(where: \.isDefault)?.columnLayout == nil)
        #expect(library.searches(for: site).first(where: \.isDefault)?.sort == nil)
        library.updateColumns(updated, sortOrder: sort, filters: [:], for: oldID, siteID: site)
        let restored = try decoder.decode(XNATSearchLibrary.self, from: encoder.encode(library)).searches(for: site)
        let first = try #require(restored.first { $0.isDefault })
        let second = try #require(restored.first { $0.id == custom.id })
        #expect(first.id == oldID && first.name == original.name && first.filters == original.filters)
        #expect(first.sortOrder == sort)
        #expect(second.sortOrder == [XNATSessionSort(.coil)])
        #expect(try decoder.decode(Layout.self, from: #require(first.columnLayout))[visibility: "coil"] == .hidden)
        let secondLayout = try decoder.decode(Layout.self, from: #require(second.columnLayout))
        #expect(secondLayout[visibility: "coil"] == .visible)
        #expect(secondLayout[visibility: "scanner"] == .hidden)
    }

    @Test("Password sign-in exchanges credentials once. Only the alias is used to reconnect.")
    func passwordSignIn() async throws {
        let vault = Vault(), http = Server()
        let client = XNATConnection(base: server, transport: http, vault: vault)
        let site = try await client.connect(credentials: passwordLogin, name: "Lab", existing: nil, remember: true)
        #expect(site.account == "researcher")
        #expect(site.remembered)
        #expect(vault.items[site.id]?.alias == token.alias)
        #expect(vault.items[site.id]?.secret == token.secret)
        let preferences = String(decoding: try JSONEncoder().encode(site), as: UTF8.self)
        #expect(!preferences.contains("pa:ss") && !preferences.contains(token.secret))
        let relaunched = XNATConnection(base: server, saved: site, transport: http, vault: vault)
        let projects = try await relaunched.projects().items
        #expect(projects.count == 2)
        let requests = await http.requests
        #expect(requests.filter { $0.url?.lastPathComponent == "issue" }.count == 1)
        #expect(requests.filter { $0.httpMethod == "POST" }.count == 3)
    }

    @Test("Temporary sign-in and consumed single-use aliases stay out of Keychain")
    func passwordWithoutStorage() async throws {
        let vault = Vault(), http = Server()
        let client = XNATConnection(base: server, transport: http, vault: vault)
        let first = try await client.connect(credentials: passwordLogin, name: "Lab", existing: nil, remember: false)
        #expect(vault.items.isEmpty)
        await http.respondToIssue(.success(#"{"alias":"demo","secret":"test-secret","singleUse":true}"#))
        let session = try await client.connect(credentials: passwordLogin, name: "Lab", existing: first, remember: true)
        #expect(!session.remembered)
        await #expect(throws: XNATError.signIn) { try await client.projects() }
        #expect(vault.items.isEmpty)
    }

    @Test("Failed token issuance never falls back to password authentication or changes saved access")
    func rejectedPassword() async throws {
        let vault = Vault(), http = Server()
        let client = XNATConnection(base: server, transport: http, vault: vault)
        let first = try await client.connect(credentials: .alias(token), name: "Lab", existing: nil, remember: true)
        await http.respondToIssue(.failure(.signIn))
        await #expect(throws: XNATError.passwordRejected) {
            try await client.connect(credentials: passwordLogin, name: "Lab", existing: first, remember: true)
        }
        let failures: [Result<String, XNATError>] = [
            .failure(.denied), .failure(.response), .success("<html>Login</html>"),
            .success(#"{"alias":"invalid","secret":""}"#), .success(#"{"secret":"test-secret"}"#)
        ]
        for failure in failures {
            await http.respondToIssue(failure)
            await #expect(throws: XNATError.tokenIssuance) {
                try await client.connect(credentials: passwordLogin, name: "Lab", existing: first, remember: false)
            }
        }
        let requests = await http.requests
        #expect(requests.count == 3 + failures.count)
        #expect(requests.dropFirst(2).allSatisfy { $0.url?.lastPathComponent == "issue" })
        #expect(vault.items[first.id]?.secret == token.secret)
    }

    @Test("A temporary session never saves a token. Saved access renews once and is bound to the account.")
    func credentials() async throws {
        let vault = Vault(), http = Server()
        let client = XNATConnection(base: server, transport: http, vault: vault)
        let first = try await client.connect(credentials: .alias(token), name: "Lab", existing: nil, remember: false)
        #expect(vault.items.isEmpty)
        let site = try await client.connect(credentials: .alias(token), name: "Lab", existing: first, remember: true)
        #expect(vault.items[site.id]?.secret == token.secret)
        let encoded = try JSONEncoder().encode(site)
        #expect(!String(decoding: encoded, as: UTF8.self).contains(token.secret))
        let relaunched = XNATConnection(base: server, saved: site, transport: http, vault: vault)
        let projects = try await relaunched.projects().items
        #expect(projects.map(\.id) == ["A", "B"])
        let attempts = await http.requests.filter { $0.httpMethod == "POST" }
        #expect(attempts.count == 4)
        let sessions = try await relaunched.sessions(.project("A")).items
        #expect(sessions.count == 1)
        let row = try #require(sessions.first)
        #expect(row.project == "A" && row.scanner.isEmpty)
        #expect(!row.matches("", since: "", byScanDate: false, scanner: "MR01"))
        #expect(row.matches("s1", since: "2026-11-01", byScanDate: false))
        #expect(!row.matches("", since: "2026-11-01", byScanDate: true))
        await http.changeUser()
        let changed = XNATConnection(base: server, saved: site, transport: http, vault: vault)
        await #expect(throws: XNATError.signIn) { try await changed.projects() }
        try await relaunched.disconnect(site, removeSecret: true)
        #expect(vault.items.isEmpty)
        await #expect(throws: XNATError.signIn) { try await relaunched.projects() }
    }

    @Test("Inspecting a scan list is metadata only and partial imports request just the selected scan")
    func scanSelections() async throws {
        let http = Server()
        let client = XNATConnection(base: server, transport: http, vault: Vault())
        let site = try await client.connect(credentials: .alias(token), name: "Lab", existing: nil, remember: false)
        let session = XNATSession(id: "E1", label: "MR")
        let other = XNATSession(id: "E2", label: "Other")
        let scans = try await client.scans(in: session.id)
        #expect(scans.map(\.id) == ["1", "2"])
        #expect(scans[0].label == "1 · T1 MPRAGE")
        #expect(scans[0].summary.contains("usable"))
        #expect(scans[1].label == "2 · BOLD")
        #expect(await http.requests.count == 3)
        #expect(await http.requests.last?.url?.query == "format=json")

        var selection = XNATSelection()
        selection.setSession("E1", included: true)
        selection.setScan("1", in: "E1", available: scans, included: false)
        selection.selectShown(["E1", "E2"])
        #expect(selection.selected == ["E1", "E2"])
        #expect(selection.contains("2", in: "E1"))
        #expect(!selection.contains("1", in: "E1"))
        let chosen = selection.chosen(from: [other, session])
        #expect(chosen[0].scans == nil && chosen[1].scans == ["2"])
        let study = XNATStudy(site: site, session: chosen[1], connection: client)
        #expect(study.sourceID != XNATStudy(site: site, session: session, connection: client).sourceID)
        #expect(study.title.hasSuffix("Scan 2"))
        selection.retain(["E2"])
        #expect(selection.subsets.isEmpty && selection.selected == ["E2"])
        let root = try ArchiveFixture()
        try await study.download(into: root.root.appendingPathComponent("input"), progress: NativeProgress { _ in })
        let downloads = await http.requests.dropFirst(3).compactMap(\.url)
        #expect(downloads.map(\.query) == ["format=json", "format=zip"])
        #expect(downloads.allSatisfy { $0.path.hasSuffix("/E1/scans/2/resources/DICOM/files") })
    }

    @Test("Individual scan choices move between empty, partial and whole without widening a catalog")
    func scanCheckboxes() {
        let available = [XNATScan(id: "2"), XNATScan(id: "10")]
        let catalog = XNATSession(id: "A", label: "Example", scans: ["2", "10"])
        var selection = XNATSelection()
        selection.setScan("1", in: "A", available: available, included: true)
        #expect(selection.selected.isEmpty)
        selection.setScan("10", in: "A", available: available, included: true)
        #expect(selection.chosen(from: [catalog]).first?.scans == ["10"])
        selection.setScan("2", in: "A", available: available, included: true)
        #expect(selection.subsets.isEmpty)
        #expect(selection.chosen(from: [catalog]).first?.scans == ["2", "10"])
        selection.setScan("10", in: "A", available: available, included: false)
        selection.setScan("2", in: "A", available: available, included: false)
        #expect(selection.selected.isEmpty && selection.subsets.isEmpty)
        selection.setScan("10", in: "A", available: available, included: true)
        selection.setSession("A", included: false)
        #expect(selection.selected.isEmpty && selection.subsets.isEmpty)
    }

    @Test("Downloads one ZIP per scan, verifies before import and removes partial sessions")
    func downloads() async throws {
        let http = Server()
        let client = XNATConnection(base: server, transport: http, vault: Vault())
        let site = try await client.connect(credentials: .alias(token), name: "Lab", existing: nil, remember: false)
        let study = XNATStudy(site: site, session: XNATSession(id: "E1", label: "Demo"), connection: client)
        let root = try ArchiveFixture()
        let quiet = NativeProgress { _ in }
        let staging = RemoteStaging(cache: root.root)
        let target = staging.input
        var updates: [JobProgress] = []
        try await study.download(into: target, progress: NativeProgress { updates.append($0) })
        let known = try #require(updates.first { $0.stage == "Downloading scan 1 of 2" })
        #expect(known.converterFraction == 0.25)
        let unknown = try #require(updates.first { $0.stage == "Downloading scan 2 of 2" })
        #expect(unknown.converterFraction == nil && unknown.fraction == nil)
        #expect(unknown.detail.contains("received"))
        #expect(updates.filter { $0.stage.hasPrefix("Requesting scan") }.allSatisfy { $0.fraction == nil })
        let transfers = await http.requests.filter { $0.url?.query == "format=zip" }
        #expect(transfers.count == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).sorted() == ["scan-0", "scan-1"])
        let converter = NativeConverterLocation.resolve(override: ProcessInfo.processInfo.environment["BIDSWIZ_DCM2NIIX"] ?? "")
        if converter.isAvailable {
            let workspace = try NativeImport.index(paths: [target.path], cache: root.root.appendingPathComponent("cache").path,
                                                   output: "", executable: converter.path, progress: quiet)
            #expect(workspace.studies.count == 1)
            #expect(workspace.series.count == 2)
        }
        staging.remove()
        #expect(!FileManager.default.fileExists(atPath: staging.root.path))
        await http.corruptListing()
        let incomplete = root.root.appendingPathComponent("incomplete")
        await #expect(throws: XNATError.changed) { try await study.download(into: incomplete, progress: quiet) }
        #expect(!FileManager.default.fileExists(atPath: incomplete.path))
        let partial = XNATStudy(site: site, session: XNATSession(id: "E1", label: "Demo", scans: ["1"]), connection: client)
        try await partial.download(into: incomplete, progress: quiet)
        #expect(try FileManager.default.contentsOfDirectory(atPath: incomplete.path) == ["scan-0"])
        if converter.isAvailable {
            let output = root.root.appendingPathComponent("dataset")
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let config = ProtocolConfiguration(rules: [MappingRule(conditions: [MatchCondition(value: "MPRAGE")])])
            let result = try NativeBatch.convert(input: incomplete, participant: "007", session: "02", output: output,
                config: config, version: NativeFilenameSchema.defaultVersion, converter: converter.path,
                cache: root.root.appendingPathComponent("batch"), progress: quiet)
            #expect(result.files?.count == 1)
            let anat = output.appendingPathComponent("sub-007/ses-02/anat")
            let names = try FileManager.default.contentsOfDirectory(atPath: anat.path)
            #expect(names.contains { $0.hasPrefix("sub-007_ses-02") && $0.hasSuffix("_T1w.nii.gz") })
        }
    }

    @Test("Kept ZIPs survive staging cleanup, exclude incomplete sessions and use private unique folders")
    func retainedZIPs() async throws {
        let root = try ArchiveFixture()
        let http = Server()
        let log = XNATDiagnostics(directory: root.root.appendingPathComponent("Logs"))
        let client = XNATConnection(base: server, transport: http, vault: Vault(), diagnostics: log)
        let site = try await client.connect(credentials: .alias(token), name: "Lab", existing: nil, remember: false)
        let folder = root.root.appendingPathComponent("Downloads/BIDSwiz", isDirectory: true)
        #expect(XNATDownloads.directory("").path == URL.downloadsDirectory.appendingPathComponent("BIDSwiz").path)
        #expect(XNATDownloads.directory(folder.path) == folder)
        let study = XNATStudy(site: site, session: XNATSession(id: "E1", label: "PrivateName"),
                              connection: client, keepZIPsIn: folder)
        let staging = RemoteStaging(cache: root.root)
        let fm = FileManager.default
        let quiet = NativeProgress { _ in }
        for _ in 0..<2 {
            let saved = try await study.download(into: staging.input, progress: quiet)
            staging.remove()
            let listing = try XNATDownloadedSessions.list(in: folder)
            #expect(saved != nil && listing.sessions.contains { $0.export == saved })
            #expect(saved?.status() == nil)
            var targets: [URL] = []
            try XNATDownloadedSessions.moveToTrash(listing.sessions, in: folder) { targets.append($0) }
            #expect(targets.count == listing.sessions.count)
        }
        await http.corruptListing()
        await #expect(throws: XNATError.changed) { try await study.download(into: staging.input, progress: quiet) }
        #expect(try fm.contentsOfDirectory(atPath: staging.root.path).isEmpty)
        let sessions = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(sessions.count == 2)
        for session in sessions {
            #expect(session.lastPathComponent.hasPrefix("XNAT-") && !session.lastPathComponent.contains("PrivateName"))
            #expect(try fm.attributesOfItem(atPath: session.path)[.posixPermissions] as? Int == 0o700)
            #expect(try fm.contentsOfDirectory(atPath: session.path).sorted() == ["scan-001.zip", "scan-002.zip"])
        }
        let report = try String(contentsOf: log.file, encoding: .utf8)
        #expect(report.contains("download scan=2/2 zipBytes=") && report.contains("elapsedMs="))
        #expect(!report.contains("PrivateName") && !report.contains(folder.path))
    }

    @Test("Download-only preflights all sizes, preserves subsets and publishes verified ZIPs with an index")
    func downloadOnly() async throws {
        let root = try ArchiveFixture()
        let http = Server()
        let client = XNATConnection(base: server, transport: http, vault: Vault())
        let site = try await client.connect(credentials: .alias(token), name: "Lab", existing: nil, remember: false)
        let study = XNATStudy(site: site, session: XNATSession(id: "E1", label: "Demo", scans: ["2"]), connection: client)
        let quiet = NativeProgress { _ in }
        let plan = try await XNATDownloads.plan([study, study], checkSize: true, progress: quiet)
        #expect(plan.studies.count == 2 && plan.studies.allSatisfy { $0.scans.map(\.id) == ["2"] })
        #expect(plan.archiveBytes == plan.largestScan * 2)
        #expect(plan.largestSession == plan.bytes / 2)
        #expect(try XNATDownloads.requiredSpace(for: plan, concurrency: 2) > XNATDownloads.requiredSpace(for: plan, concurrency: 1))
        #expect(try XNATDownloads.requiredSpace(for: plan) < plan.archiveBytes * 3 + 512 * 1_024 * 1_024)
        #expect(await http.requests.allSatisfy { $0.url?.query != "format=zip" })
        let folder = root.root.appendingPathComponent("Downloads")
        await #expect(throws: (any Error).self) {
            try await XNATDownloads.download(plan, to: folder, progress: quiet, capacity: { _ in 0 })
        }
        #expect(await http.requests.allSatisfy { $0.url?.query != "format=zip" })
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        // A roomy destination must not hide an undersized temporary volume.
        await #expect(throws: (any Error).self) {
            try await XNATDownloads.download(plan, to: folder, progress: quiet, capacity: {
                $0 == folder ? Int64.max : 0
            })
        }
        #expect(await http.requests.allSatisfy { $0.url?.query != "format=zip" })
        let destination = try await XNATDownloads.download(plan, to: folder, progress: quiet, capacity: { _ in Int64.max })
        let fm = FileManager.default
        #expect(try fm.contentsOfDirectory(atPath: destination.path).sorted() == ["index.json", "session-001", "session-002"])
        for name in ["session-001", "session-002"] {
            #expect(try fm.contentsOfDirectory(atPath: destination.appendingPathComponent(name).path) == ["DICOM"])
            #expect(try fm.contentsOfDirectory(atPath: destination.appendingPathComponent(name + "/DICOM").path) == ["scan-001.zip"])
        }
        let index = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: destination.appendingPathComponent("index.json"))) as? [[String: Any]])
        #expect(index.count == 2 && index[0]["sessionID"] as? String == "E1")
        let scans = try #require(index[0]["scans"] as? [[String: String]])
        #expect(scans == [["id": "2", "archive": "DICOM/scan-001.zip", "description": "", "type": "BOLD", "quality": ""]])
        #expect(await http.requests.filter { $0.url?.query == "format=zip" }.count == 2)
    }

    @Test("Size checking defaults off, skips the preflight and accepts manifests without sizes")
    func optionalDownloadSize() async throws {
        let root = try ArchiveFixture()
        let http = Server()
        let client = XNATConnection(base: server, transport: http, vault: Vault())
        let site = try await client.connect(credentials: .alias(token), name: "Lab", existing: nil, remember: false)
        let study = XNATStudy(site: site, session: XNATSession(id: "E1", label: "Demo", scans: ["1", "2"]), connection: client)
        await http.omitFileSizes()
        let quiet = NativeProgress { _ in }
        let plan = try await XNATDownloads.plan([study], progress: quiet)
        #expect(!plan.checkSize && plan.studies[0].scans.allSatisfy { $0.files == nil })
        #expect(await http.requests.allSatisfy { $0.url?.path.hasSuffix("/files") != true })
        let output = try await XNATDownloads.download(plan, to: root.root.appendingPathComponent("Downloads"), progress: quiet,
                                                    capacity: { _ in Issue.record("Size check must be skipped"); return 0 })
        #expect(FileManager.default.fileExists(atPath: output.appendingPathComponent("index.json").path))
        let queries = await http.requests.filter { $0.url?.path.hasSuffix("/files") == true }.map { $0.url?.query }
        #expect(queries == ["format=json", "format=zip", "format=json", "format=zip"])
        await #expect(throws: (any Error).self) { try await XNATDownloads.plan([study], checkSize: true, progress: quiet) }
    }

    @Test("Download space estimates reject missing, invalid and overflowing sizes")
    func downloadEstimates() throws {
        for size in [nil, "", "unknown", "-1", "0", "9223372036854775808"] as [String?] {
            var row = ["Name": "image.dcm"]
            row["Size"] = size
            #expect(throws: (any Error).self) { try XNATDownloads.estimatedBytes([row]) }
        }
        #expect(throws: (any Error).self) { try XNATDownloads.estimatedBytes([]) }
        #expect(throws: (any Error).self) { try XNATDownloads.requiredSpace(for: Int64.max) }
        let files: [XNATConnection.Row] = [["Name": "image.dcm", "Size": "100"]]
        #expect(try XNATDownloads.estimatedBytes(files) == 100)
        let needed = try XNATDownloads.requiredSpace(for: 100)
        #expect(needed > 300)
        try XNATDownloads.checkSpace(needed, at: URL(fileURLWithPath: "/"), capacity: { _ in needed })
        #expect(throws: (any Error).self) {
            try XNATDownloads.checkSpace(needed, at: URL(fileURLWithPath: "/"), capacity: { _ in needed - 1 })
        }
    }

    @Test("Download-only removes partial output on verification failure and cancellation")
    func downloadOnlyCleanup() async throws {
        let root = try ArchiveFixture()
        let http = Server()
        let client = XNATConnection(base: server, transport: http, vault: Vault())
        let site = try await client.connect(credentials: .alias(token), name: "Lab", existing: nil, remember: false)
        let study = XNATStudy(site: site, session: XNATSession(id: "E1", label: "Demo"), connection: client)
        let quiet = NativeProgress { _ in }
        await http.corruptListing()
        let plan = try await XNATDownloads.plan([study], checkSize: true, progress: quiet)
        let folder = root.root.appendingPathComponent("Downloads")
        await #expect(throws: XNATError.changed) {
            try await XNATDownloads.download(plan, to: folder, progress: quiet, capacity: { _ in Int64.max })
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        await http.cancelNextTransfer()
        let cancelled = Task {
            try await XNATDownloads.download(plan, to: folder, progress: quiet, capacity: { _ in Int64.max })
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test("Catalogs retain exact DICOM scan subsets and never supply credentials or destinations")
    func catalog() throws {
        let xml = """
        <cat:Catalog xmlns:cat="http://nrg.wustl.edu/catalog">
          <cat:sets><cat:entrySet ID="E1"><cat:entries>
            <cat:entry URI="https://demo.example/xnat/data/experiments/E1/scans/2/resources/DICOM/files?format=zip&amp;projectIncludedInPath=true"/>
            <cat:entry URI="/archive/experiments/E1/scans/2/resources/DICOM/files"/>
            <cat:entry URI="/archive/experiments/E1/scans/3/resources/SNAPSHOTS/files"/>
            <cat:entry URI="/data/experiments/E2/scans/10/resources/DICOM/files"/>
          </cat:entries></cat:entrySet></cat:sets>
        </cat:Catalog>
        """
        let parsed = try XNATCatalog.parse(Data(xml.utf8))
        #expect(parsed.server == server)
        #expect(parsed.sessions.map(\.id) == ["E1", "E2"])
        #expect(parsed.sessions.first?.scans == ["2"])
        #expect(parsed.ignored == 1)
        let relative = "/archive/experiments/E1/scans/2/resources/DICOM/files"
        for bad in ["https://other.example" + relative, "/data/experiments/E1/scans/ALL/resources/DICOM/files",
                    "file:///tmp/example", "https://token@demo.example" + relative, relative.replacingOccurrences(of: "E1", with: "%2e%2e")] {
            #expect(throws: (any Error).self) { try XNATCatalog.parse(Data(xml.replacingOccurrences(of: relative, with: bad).utf8)) }
        }
        #expect(throws: (any Error).self) { try XNATCatalog.parse(Data(("<!DOCTYPE catalog>" + xml).utf8)) }
        for url in ["http://demo.example", "https://login:pass@demo.example", "https://demo.example/x?token=bad"] {
            #expect(throws: (any Error).self) { try XNATSite.address(url) }
        }
    }
}
