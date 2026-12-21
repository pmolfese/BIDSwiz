// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

enum XNATColumnFilter: Codable, Equatable {
    case values(Set<String>)
    case dates(from: String, through: String)

    func matches(_ value: String) -> Bool {
        switch self {
        case .values(let values): values.contains(value)
        case .dates(let from, let through): !value.isEmpty && from <= value && value <= through
        }
    }
}

extension XNATColumn {
    var isDate: Bool { self == .added || self == .scanned }

    var canSaveFilter: Bool {
        switch self {
        case .project, .scanner, .added, .scanned, .fieldStrength, .coil, .modality, .sessionType: true
        case .use, .scanCount, .label, .subject, .accession, .operatorName: false
        }
    }
}

typealias XNATColumnFilters = [XNATColumn: XNATColumnFilter]

extension Dictionary where Key == XNATColumn, Value == XNATColumnFilter {
    var hasDates: Bool { keys.contains(where: \.isDate) }

    var savable: Self { filter { $0.key.canSaveFilter } }

    /// Combine columns with AND. Multiple checked values of one column use OR.
    func matches(_ row: XNATSession) -> Bool {
        allSatisfy { column, filter in filter.matches(column.value(row)) }
    }

    mutating func setValue(_ value: String, for column: XNATColumn, included: Bool) {
        var values = Set<String>()
        if case .values(let existing) = self[column] { values = existing }
        if included { values.insert(value) } else { values.remove(value) }
        self[column] = values.isEmpty ? nil : .values(values)
    }

    /// Fixed dates take the place of the rolling window until cleared.
    func filtered(_ sessions: [XNATSession], scope: XNATSearch, text: String) -> [XNATSession] {
        let since = hasDates ? "" : scope.since()
        return sessions.filter {
            $0.matches(text, since: since, byScanDate: scope.byScan, scanner: scope.scanner) && matches($0)
        }
    }
}
