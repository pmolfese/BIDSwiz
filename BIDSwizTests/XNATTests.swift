// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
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
        var user = "researcher"
        var issuance: Result<String, XNATError> = .success(#"{"alias":"demo","secret":"test-secret","singleUse":false,"id":1}"#)
        func respondToIssue(_ result: Result<String, XNATError>) { issuance = result }
        func changeUser() { user = "other" }
        func corruptListing() { wrongSize = true }

        func send(_ request: URLRequest, to file: URL?) async throws -> Data {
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
            if request.httpMethod == "DELETE" { return Data() }
            if url.path == "/xnat/xapi/users/username" { return Data(user.utf8) }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func param(_ name: String) -> String? { query.first { $0.name == name }?.value }
            func json(_ rows: [[String: Any]], total: Int? = nil) throws -> Data {
                try JSONSerialization.data(withJSONObject: ["ResultSet": ["Result": rows, "totalRecords": String(total ?? rows.count)]])
            }
            switch url.path {
            case "/xnat/data/projects":
                if expireOnce { expireOnce = false; throw XNATError.signIn }
                #expect(param("accessible") == "true")
                let id = param("offset") == "0" ? "A" : "B"
                return try json([["ID": id, "name": "Study " + id]], total: 2)
            case "/xnat/data/projects/A/experiments":
                #expect(param("xsiType") == "xnat:mrSessionData")
                return try json([["ID": "E1", "label": "MR001", "xsiType": "xnat:mrSessionData",
                                  "date": "2025-01-01", "insert_date": "2026-12-01 10:12:00", "subject_ID": "S1"],
                                 ["ID": "E2", "xsiType": "xnat:petSessionData"]])
            case "/xnat/data/experiments/E1/scans": return try json([["ID": 1], ["ID": "2"]])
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
                    try FileManager.default.copyItem(at: fixture.makeArchive(.zip), to: file)
                    return Data()
                }
                #expect(param("format") == "json")
                return try json(listing)
            default: throw XNATError.response
            }
        }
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
        let projects = try await relaunched.projects()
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
        let projects = try await relaunched.projects()
        #expect(projects.map(\.id) == ["A", "B"])
        let attempts = await http.requests.filter { $0.httpMethod == "POST" }
        #expect(attempts.count == 4)
        let sessions = try await relaunched.sessions(project: "A")
        #expect(sessions.count == 1)
        let row = try #require(sessions.first)
        #expect(row.matches("s1", since: "2026-11-01", byScanDate: false))
        #expect(!row.matches("", since: "2026-11-01", byScanDate: true))
        await http.changeUser()
        let changed = XNATConnection(base: server, saved: site, transport: http, vault: vault)
        await #expect(throws: XNATError.signIn) { try await changed.projects() }
        try await relaunched.disconnect(site, removeSecret: true)
        #expect(vault.items.isEmpty)
        await #expect(throws: XNATError.signIn) { try await relaunched.projects() }
    }

    @Test("Downloads one ZIP per scan, verifies before import and removes partial sessions")
    func downloads() async throws {
        let http = Server()
        let client = XNATConnection(base: server, transport: http, vault: Vault())
        let site = try await client.connect(credentials: .alias(token), name: "Lab", existing: nil, remember: false)
        let study = XNATStudy(site: site, session: XNATSession(id: "E1", label: "Demo"), connection: client)
        let root = try ArchiveFixture()
        let quiet = NativeProgress { _ in }
        let target = root.root.appendingPathComponent("session")
        try await study.download(into: target, progress: quiet)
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
