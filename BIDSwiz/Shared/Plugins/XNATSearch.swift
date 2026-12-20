// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

/// Cross-project requests require a scanner. Project listings can be filtered locally.
enum XNATSessionQuery: Equatable {
    case project(String)
    case scanner(String)
}

/// Only persist repeatable criteria. Subject/session text and selected IDs stay transient.
struct XNATSearch: Codable, Equatable {
    var project: String?
    var scanner = ""
    var days = 30
    var byScan = false

    var query: XNATSessionQuery? {
        if let project { return .project(project) }
        return scanner.isEmpty ? nil : .scanner(scanner)
    }

    func since(_ now: Date = Date()) -> String {
        guard days > 0 else { return "" }
        let date = Calendar.current.date(byAdding: .day, value: 1 - days, to: now) ?? now
        return date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }

    func dateWindow(_ filters: XNATColumnFilters, now: Date = Date()) -> XNATDateWindow? {
        if filters.hasDates {
            // One bounded column is sufficient. Intersections and noncontiguous
            // selections are applied to the returned rows locally.
            for column in [XNATColumn.scanned, .added] {
                guard let rule = filters[column] else { continue }
                let field: XNATDateWindow.Field = column == .scanned ? .scanned : .added
                switch rule {
                case .dates(let start, let end):
                    if let range = XNATDateWindow(field: field, start: start, end: end) { return range }
                case .values(let values):
                    guard !values.contains(""), let start = values.min(), let end = values.max() else { continue }
                    if let range = XNATDateWindow(field: field, start: start, end: end) { return range }
                }
            }
            return nil
        }
        guard days > 0 else { return nil }
        let today = now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        return XNATDateWindow(field: byScan ? .scanned : .added, start: since(now), end: today)
    }
}

struct XNATSavedSearch: Identifiable, Codable {
    let id: UUID
    let siteID: UUID
    let name: String
    let filters: XNATSearch
    var isDefault: Bool
    // Keep the native table's layout separate from query criteria and row data.
    // Searches saved before column customization have no layout.
    var columnLayout: Data?
    var columnFilters: XNATColumnFilters?
    // Keep the original primary key readable by single-column versions.
    var sort: XNATSessionSort?
    var secondarySorts: [XNATSessionSort]?

    var sortOrder: [XNATSessionSort] {
        get {
            guard let sort else { return [] }
            return [sort] + (secondarySorts ?? [])
        }
        set {
            sort = newValue.first
            secondarySorts = newValue.count > 1 ? Array(newValue.dropFirst()) : nil
        }
    }
}

struct XNATSearchLibrary: Codable {
    private var entries: [XNATSavedSearch] = []

    func searches(for siteID: UUID) -> [XNATSavedSearch] {
        entries.filter { $0.siteID == siteID }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    mutating func save(_ search: XNATSavedSearch) {
        var search = search
        search.columnFilters = search.columnFilters?.savable
        if search.isDefault { setDefault(nil, for: search.siteID) }
        entries.removeAll { $0.id == search.id }
        entries.append(search)
    }

    mutating func updateColumns(_ layout: Data, sortOrder: [XNATSessionSort], filters: XNATColumnFilters,
                                for id: UUID, siteID: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id && $0.siteID == siteID }) else { return }
        entries[index].columnLayout = layout
        entries[index].columnFilters = filters.savable
        entries[index].sortOrder = sortOrder
    }

    mutating func setDefault(_ id: UUID?, for siteID: UUID) {
        for i in entries.indices where entries[i].siteID == siteID {
            entries[i].isDefault = entries[i].id == id
        }
    }

    mutating func remove(_ id: UUID) { entries.removeAll { $0.id == id } }
    mutating func forget(siteID: UUID) { entries.removeAll { $0.siteID == siteID } }
}
