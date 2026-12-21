// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

struct XNATScan: Identifiable, Hashable {
    let id: String
    var description = ""
    var type = ""
    var quality = ""

    var label: String {
        let name = description.isEmpty ? type : description
        return name.isEmpty ? "Scan \(id)" : "\(id) · \(name)"
    }

    var summary: String {
        var values = ["Scan \(id)", description]
        if type != description { values.append(type) }
        if !quality.isEmpty { values.append("Quality: \(quality)") }
        return values.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

extension XNATConnection {
    // Expansion and whole-session downloads enforce the same validation.
    func scans(in session: String) async throws -> [XNATScan] {
        let rows = try await rows(.scans(session: session))
        var ids = XNATIdentifiers(.scans)
        let scans = rows.compactMap { row -> XNATScan? in
            guard let id = ids.read(row) else { return nil }
            func field(_ key: String) -> String {
                (row[key] ?? row.first { $0.key.lowercased() == key }?.value ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return XNATScan(id: id, description: field("series_description"), type: field("type"), quality: field("quality"))
        }
        await diagnostics?.record(ids)
        guard ids.skipped == 0 else {
            throw Engine.engineError("XNAT returned missing or unsupported scan IDs. Check the XNAT log in Plug-in Settings.")
        }
        guard !scans.isEmpty else { throw Engine.engineError("This session has no scans.") }
        guard Set(scans.map(\.id)).count == scans.count, !scans.contains(where: { $0.id.uppercased() == "ALL" }) else {
            throw Engine.engineError("XNAT returned duplicate or unsupported scan IDs.")
        }
        return scans.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }
}

/// Selection is independent of visibility, sort position and disclosure state.
/// Only whole-session choices may use an unrestricted scan list.
struct XNATSelection {
    private(set) var selected: Set<String> = []
    private(set) var subsets: [String: [String]] = [:]

    mutating func setSession(_ id: String, included: Bool) {
        subsets[id] = nil
        if included { selected.insert(id) } else { selected.remove(id) }
    }

    func contains(_ scan: String, in session: String) -> Bool {
        selected.contains(session) && (subsets[session]?.contains(scan) ?? true)
    }

    mutating func setScan(_ scan: String, in session: String, available: [XNATScan], included: Bool) {
        guard available.contains(where: { $0.id == scan }) else { return }
        let ids = available.map(\.id).filter { $0 == scan ? included : contains($0, in: session) }
        setSession(session, included: !ids.isEmpty)
        if !ids.isEmpty && ids.count < available.count { subsets[session] = ids }
    }

    mutating func selectShown(_ ids: Set<String>) {
        // Adding other sessions must never widen a hand-picked subset.
        selected.formUnion(ids)
    }

    mutating func retain(_ ids: Set<String>) {
        selected.formIntersection(ids)
        subsets = subsets.filter { ids.contains($0.key) }
    }

    func chosen(from sessions: [XNATSession]) -> [XNATSession] {
        sessions.compactMap { session in
            guard selected.contains(session.id) else { return nil }
            guard let subset = subsets[session.id] else { return session }
            var copy = session
            if let catalog = session.scans {
                let allowed = Set(catalog)
                guard subset.allSatisfy(allowed.contains) else { return nil }
            }
            copy.scans = subset
            return copy
        }
    }
}
