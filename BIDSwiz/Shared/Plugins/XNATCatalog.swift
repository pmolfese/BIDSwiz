// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

/// Only extract identifiers. Never follow a URL, destination path, or credential from XML.
final class XNATCatalog: NSObject, XMLParserDelegate {
    private(set) var server: URL?
    private(set) var ignored = 0
    private var selection: [String: Set<String>] = [:]
    private var depth = 0
    private var error: Error?

    var sessions: [XNATSession] {
        selection.keys.sorted().map { id in
            XNATSession(id: id, label: id, scans: selection[id]?.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        }
    }

    static func load(_ url: URL) throws -> XNATCatalog {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw Engine.engineError("Choose a local .xcat file.")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try parse(file.read(upToCount: 8_388_609) ?? Data())
    }

    static func parse(_ data: Data) throws -> XNATCatalog {
        guard data.count <= 8_388_608, !data.contains(0), let text = String(data: data, encoding: .utf8),
              !text.localizedCaseInsensitiveContains("<!DOCTYPE"), !text.localizedCaseInsensitiveContains("<!ENTITY") else {
            throw Engine.engineError("Choose a UTF-8 XNAT catalog up to 8 MiB without DTDs or entities.")
        }
        let result = XNATCatalog()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = result
        let parsed = parser.parse()
        if let error = result.error { throw error }
        guard parsed, result.depth == 0, !result.selection.isEmpty else {
            throw Engine.engineError("Choose an XNAT XML download catalog containing scan-level DICOM resources.")
        }
        return result
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attrs: [String: String]) {
        depth += 1
        do {
            guard depth <= 32, depth != 1 || elementName.lowercased() == "catalog" else { throw XNATError.response }
            if elementName.lowercased() == "entry" {
                try add(attrs["URI"] ?? attrs["uri"] ?? "")
            }
        } catch {
            self.error = error
            parser.abortParsing()
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        depth -= 1
    }

    private func add(_ uri: String) throws {
        let unsupported = Engine.engineError("Unsupported XNAT catalog entry. Choose a scan-level DICOM download catalog.")
        guard var parts = URLComponents(string: uri), parts.user == nil, parts.password == nil, parts.fragment == nil,
              !uri.contains("\\"), !uri.hasPrefix("//"), !parts.percentEncodedPath.contains("%"),
              parts.path.hasPrefix("/") else { throw unsupported }
        let fields = parts.path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        guard fields.allSatisfy(XNATPath.valid),
              let start = fields.firstIndex(where: { $0 == "data" || $0 == "archive" }) else { throw unsupported }
        if parts.host != nil {
            parts.path = fields.prefix(start).map { "/" + $0 }.joined()
            parts.query = nil
            let site = try XNATSite.address(parts.string ?? "")
            guard server == nil || server == site else { throw Engine.engineError("Choose a catalog from a single XNAT server.") }
            server = site
        } else if parts.scheme != nil || start != 0 { throw unsupported }

        let path = Array(fields.dropFirst(start + 1))
        guard let experiment = path.firstIndex(of: "experiments"), path.count == experiment + 7,
              path[experiment + 2] == "scans", path[experiment + 4] == "resources", path.last == "files" else {
            if path.contains("assessors") || path.contains("reconstructions") ||
                (path.count == 5 && path[0] == "experiments" && path[2] == "resources" && path.last == "files") {
                ignored += 1
                return
            }
            throw unsupported
        }
        let scan = path[experiment + 3]
        guard scan.uppercased() != "ALL" else { throw unsupported }
        guard path[experiment + 5] == "DICOM" else {
            if path[experiment + 5].allSatisfy(\.isNumber) { throw unsupported }
            ignored += 1
            return
        }
        selection[path[experiment + 1], default: []].insert(scan)
    }
}
