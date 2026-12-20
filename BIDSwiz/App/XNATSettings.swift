// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Combine

@MainActor final class XNATSettings: ObservableObject {
    static let shared = XNATSettings()
    private let key = "xnat.servers.v1"
    private let searchesKey = "xnat.savedSearches.v1"
    private let defaults: UserDefaults
    @Published var library: XNATSearchLibrary {
        didSet { defaults.set(try? JSONEncoder().encode(library), forKey: searchesKey) }
    }
    @Published private(set) var sites: [XNATSite]
    @Published private(set) var connected: Set<UUID> = []
    @Published private(set) var changing = false
    private var connections: [UUID: XNATConnection] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        library = (try? JSONDecoder().decode(XNATSearchLibrary.self, from: defaults.data(forKey: searchesKey) ?? Data())) ?? XNATSearchLibrary()
        let entries = (try? JSONDecoder().decode([XNATSite].self, from: defaults.data(forKey: key) ?? Data())) ?? []
        sites = entries.filter { (try? XNATSite.address($0.base.absoluteString)) == $0.base }
        for site in sites { connections[site.id] = XNATConnection(base: site.base, saved: site) }
    }

    func connection(_ site: XNATSite) -> XNATConnection? { connections[site.id] }

    func available(_ site: XNATSite) -> Bool { site.remembered || connected.contains(site.id) }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(sites), forKey: key)
    }

    func connect(_ existing: XNATSite?, name: String, address: String, credentials: XNATCredentials, remember: Bool) async throws {
        guard !changing else { return }
        changing = true
        defer { changing = false }
        let base = try XNATSite.address(address)
        let client = existing.flatMap(connection) ?? XNATConnection(base: base)
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let site = try await client.connect(credentials: credentials, name: label.isEmpty ? base.host ?? "XNAT" : label,
                                            existing: existing, remember: remember)
        if let i = sites.firstIndex(where: { $0.id == site.id }) { sites[i] = site }
        else { sites.append(site) }
        connections[site.id] = client
        connected.insert(site.id)
        persist()
    }

    func signOut(_ site: XNATSite, remove: Bool) async throws {
        guard !changing, let client = connections[site.id] else { return }
        changing = true
        defer { changing = false }
        try await client.disconnect(site, removeSecret: true, disable: remove)
        connected.remove(site.id)
        if remove {
            library.forget(siteID: site.id)
            connections[site.id] = nil
            sites.removeAll { $0.id == site.id }
        } else if let i = sites.firstIndex(where: { $0.id == site.id }) {
            sites[i].remembered = false
        }
        persist()
    }

    func remember(_ value: Bool, for site: XNATSite) async throws {
        guard !changing, let client = connections[site.id],
              let i = sites.firstIndex(where: { $0.id == site.id }) else { return }
        changing = true
        defer { changing = false }
        let active = try await client.setRemembered(site, value)
        sites[i].remembered = value
        if active { connected.insert(site.id) }
        persist()
    }
}
