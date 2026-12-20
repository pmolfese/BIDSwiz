// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Security

struct XNATSite: Codable, Hashable, Identifiable {
    let id: UUID
    let name: String
    let base: URL
    let account: String
    var remembered: Bool

    static func address(_ text: String) throws -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: trimmed), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, !trimmed.contains("\\"),
              !parts.percentEncodedPath.contains("%"),
              parts.path.split(separator: "/").allSatisfy({ XNATPath.valid(String($0)) })
        else { throw Engine.engineError("Enter an HTTPS server URL, including any XNAT site path, without credentials or query parameters.") }
        parts.scheme = "https"
        parts.host = host.lowercased()
        if parts.port == 443 { parts.port = nil }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        guard let url = parts.url else { throw Engine.engineError("Invalid XNAT server URL.") }
        return url
    }
}

enum XNATPath {
    static func valid(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && value.utf8.count <= 256 &&
        value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
            (97...122).contains($0) || [45,46,95].contains($0) }
    }

    static func check(_ id: String) throws -> String {
        guard valid(id) else { throw Engine.engineError("Unsupported XNAT identifier.") }
        return id
    }
}

struct XNATToken: Codable {
    let alias: String
    let secret: String
    var singleUse: Bool?

    var isValid: Bool {
        !alias.isEmpty && !secret.isEmpty && !alias.contains(":") &&
        !alias.contains(where: \.isWhitespace) && !secret.contains(where: \.isWhitespace)
    }
}

enum XNATCredentials {
    case password(username: String, password: String)
    case alias(XNATToken)
}

protocol XNATVault {
    func read(_ site: XNATSite) throws -> XNATToken?
    func store(_ token: XNATToken?, for site: XNATSite) throws
}

struct XNATKeychain: XNATVault {
    private func query(_ site: XNATSite) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "gov.nimh.nih.bidswiz.xnat." + site.id.uuidString,
         kSecAttrAccount as String: site.base.absoluteString + " " + site.account,
         kSecAttrSynchronizable as String: false]
    }

    private func check(_ code: OSStatus) throws {
        if code != errSecSuccess {
            throw Engine.engineError("XNAT Keychain access failed (\(code)). Check this Mac’s login keychain.")
        }
    }

    func read(_ site: XNATSite) throws -> XNATToken? {
        var request = query(site)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let code = SecItemCopyMatching(request as CFDictionary, &result)
        if code == errSecItemNotFound { return nil }
        try check(code)
        guard let data = result as? Data else { throw XNATError.signIn }
        return try JSONDecoder().decode(XNATToken.self, from: data)
    }

    func store(_ token: XNATToken?, for site: XNATSite) throws {
        var item = query(site)
        guard let token else {
            let code = SecItemDelete(item as CFDictionary)
            if code != errSecItemNotFound { try check(code) }
            return
        }
        let data = try JSONEncoder().encode(token)
        let changes = [kSecValueData as String: data]
        let code = SecItemUpdate(item as CFDictionary, changes as CFDictionary)
        if code == errSecItemNotFound {
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = "BIDSwiz · XNAT · " + site.name
            try check(SecItemAdd(item as CFDictionary, nil))
        } else { try check(code) }
    }
}

enum XNATError: String, LocalizedError {
    case signIn, denied, response, unavailable, changed, disabled
    case passwordRejected, tokenIssuance, blocked
    case repeatedPage, tooManyRows, incompleteListing, unsupportedDateFilter
    var errorDescription: String? {
        switch self {
        case .unsupportedDateFilter: return "XNAT could not limit the listing by date."
        case .repeatedPage: return "XNAT repeated a results page. Check the listing in the XNAT log."
        case .tooManyRows: return "The XNAT listing exceeds BIDSwiz’s record limit."
        case .incompleteListing: return "XNAT ended a listing before returning all the expected records."
        case .blocked: return "BIDSwiz blocked a request outside the XNAT read-only policy. No request was sent."
        case .signIn: return "Sign in again in Settings → Plug-ins → XNAT, then retry."
        case .passwordRejected: return "Check your XNAT username and password. If your site requires browser sign-in, choose Alias token."
        case .tokenIssuance: return "XNAT couldn’t issue an alias token. Check the server URL or choose Alias token to enter one from your XNAT account."
        case .denied: return "XNAT denied access. Check your project and scan permissions."
        case .response: return "Unexpected XNAT response. Check the server URL, API access and sign-in method."
        case .unavailable: return "XNAT could not complete the transfer. Check the server and network, then retry."
        case .changed: return "The XNAT files did not match the scan listing. Refresh the selection and try again."
        case .disabled: return "This XNAT connection is no longer available. Check Settings → Plug-ins."
        }
    }
}

actor XNATConnection {
    let base: URL
    let diagnostics: XNATDiagnostics?
    private let network: XNATReadOnlyPolicy
    private let vault: any XNATVault
    private var token: XNATToken?
    private var cookie: String?
    private var savedSite: XNATSite?
    private var login: Task<(String, String), Error>?
    private var generation = 0
    private var enabled = true

    init(base: URL, saved: XNATSite? = nil, transport: (any XNATTransport)? = nil,
         vault: any XNATVault = XNATKeychain(), diagnostics: XNATDiagnostics? = nil) {
        self.base = base
        self.diagnostics = diagnostics ?? (transport == nil ? .shared : nil)
        self.savedSite = saved
        self.network = XNATReadOnlyPolicy(base: base, transport: transport)
        self.vault = vault
    }

    private func basicRequest(_ path: String, user: String, secret: String) -> URLRequest {
        var request = URLRequest(url: base.appendingPathComponent(path), cachePolicy: .reloadIgnoringLocalCacheData)
        let encoded = Data((user + ":" + secret).utf8).base64EncodedString()
        request.setValue("Basic " + encoded, forHTTPHeaderField: "Authorization")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        return request
    }

    private func issueToken(username: String, password: String) async throws -> XNATToken {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, !user.contains(":"), !password.isEmpty else { throw XNATError.passwordRejected }
        var request = basicRequest("data/services/tokens/issue", user: user, secret: password)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        do {
            data = try await network.send(request, for: .issueToken)
        } catch XNATError.signIn {
            throw XNATError.passwordRejected
        } catch XNATError.denied, XNATError.response {
            throw XNATError.tokenIssuance
        }
        guard let issued = try? JSONDecoder().decode(XNATToken.self, from: data),
              issued.isValid, issued.secret != password else { throw XNATError.tokenIssuance }
        return issued
    }

    private func authenticate(_ token: XNATToken) async throws -> (String, String) {
        guard token.isValid else { throw XNATError.signIn }
        var request = basicRequest("data/JSESSION", user: token.alias, secret: token.secret)
        request.httpMethod = "POST"
        let data = try await network.send(request, for: .startSession)
        let session = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard XNATPath.valid(session), session.count >= 8 else { throw XNATError.response }
        try Task.checkCancellation()
        var who = URLRequest(url: base.appendingPathComponent("xapi/users/username"))
        who.setValue("JSESSIONID=" + session, forHTTPHeaderField: "Cookie")
        let identity = try await network.send(who, for: .verifyAccount)
        let account = String(decoding: identity, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        guard !account.isEmpty, account.count <= 256, !account.contains("<"), !account.contains("\n"),
              !["guest", "anonymoususer"].contains(account.lowercased()) else { throw XNATError.signIn }
        return (session, account)
    }

    func connect(credentials: XNATCredentials, name: String, existing: XNATSite?, remember: Bool) async throws -> XNATSite {
        try Task.checkCancellation()
        guard enabled else { throw XNATError.disabled }
        let version = generation
        let new: XNATToken
        switch credentials {
        case .password(let username, let password):
            new = try await issueToken(username: username, password: password)
            try Task.checkCancellation()
            guard version == generation, enabled else { throw XNATError.disabled }
        case .alias(let token):
            new = token
        }
        let (session, account) = try await authenticate(new)
        try Task.checkCancellation()
        guard version == generation, enabled else { throw XNATError.disabled }
        if let existing, existing.base != base || existing.account != account {
            throw Engine.engineError("That’s a different XNAT account. Add it as a separate server.")
        }
        // A single-use alias was consumed by POST /data/JSESSION.
        let reusable = new.singleUse == true ? nil : new
        let save = remember && reusable != nil
        let site = XNATSite(id: existing?.id ?? UUID(), name: name, base: base, account: account, remembered: save)
        if save || existing?.remembered == true { try vault.store(save ? reusable : nil, for: site) }
        generation += 1
        login?.cancel()
        login = nil
        savedSite = site
        token = reusable
        cookie = session
        return site
    }

    func setRemembered(_ site: XNATSite, _ value: Bool) throws -> Bool {
        if value && token == nil {
            if cookie != nil { throw Engine.engineError("XNAT issued a single-use token. You can stay signed in for this session only.") }
            throw XNATError.signIn
        }
        try vault.store(value ? token : nil, for: site)
        savedSite?.remembered = value
        return token != nil
    }

    func disconnect(_ site: XNATSite, removeSecret: Bool, disable: Bool = false) async throws {
        if removeSecret && site.remembered { try vault.store(nil, for: site) }
        let old = cookie
        generation += 1
        enabled = !disable
        login?.cancel()
        login = nil
        token = nil
        cookie = nil
        savedSite = removeSecret ? nil : site
        if let old {
            var request = URLRequest(url: base.appendingPathComponent("data/JSESSION"), timeoutInterval: 8)
            request.httpMethod = "DELETE"
            request.setValue("JSESSIONID=" + old, forHTTPHeaderField: "Cookie")
            _ = try? await network.send(request, for: .endSession)
        }
    }

    private func currentCookie() async throws -> String {
        guard enabled else { throw XNATError.disabled }
        if let cookie { return cookie }
        guard let site = savedSite else { throw XNATError.signIn }
        if token == nil, site.remembered { token = try vault.read(site) }
        guard let token else { throw XNATError.signIn }
        let version = generation
        if login == nil { login = Task { try await authenticate(token) } }
        guard let renewal = login else { throw XNATError.signIn }
        defer { if generation == version { login = nil } }
        let (value, account) = try await renewal.value
        guard version == generation, site.account == account else { throw XNATError.signIn }
        cookie = value
        return value
    }

    func read(_ operation: XNATRead, progress: XNATDownloadProgress? = nil) async throws -> Data {
        let url = try operation.url(at: base)
        let version = generation
        for attempt in 0...1 {
            try Task.checkCancellation()
            let session = try await currentCookie()
            var request = URLRequest(url: url)
            request.setValue("JSESSIONID=" + session, forHTTPHeaderField: "Cookie")
            do {
                let data = try await network.send(request, for: .read(operation), progress: progress)
                try Task.checkCancellation()
                guard generation == version else { throw XNATError.signIn }
                return data
            } catch XNATError.signIn {
                if cookie == session { cookie = nil }
                guard attempt == 0, generation == version else { throw XNATError.signIn }
            }
        }
        throw XNATError.signIn
    }
}
