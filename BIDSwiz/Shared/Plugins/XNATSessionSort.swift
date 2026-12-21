// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

/// Stable customization IDs are independent of the displayed header text.
enum XNATColumn: String, CaseIterable, Codable {
    case use, label, scanCount
    case project, scanner, subject, added, scanned, accession
    case fieldStrength, coil, sessionType, modality, operatorName

    static let configurable = allCases.filter { $0 != .use && $0 != .label && $0 != .scanCount }

    var field: XNATSessionField? {
        switch self {
        case .fieldStrength: .fieldStrength
        case .coil: .coil
        case .sessionType: .sessionType
        case .modality: .modality
        case .operatorName: .operatorName
        default: nil
        }
    }

    func value(_ row: XNATSession) -> String {
        switch self {
        case .label: row.label
        case .scanCount: row.scans.map { String($0.count) } ?? ""
        case .use: ""
        case .project: row.project
        case .scanner: row.scanner
        case .subject: row.subject
        case .added: row.added
        case .scanned: row.scanned
        case .accession: row.id
        default: field.flatMap { row.details[$0] } ?? ""
        }
    }
}

/// SwiftUI uses this comparator for the header indicator. Only the column and
/// direction are saved. Checked IDs are supplied to a temporary copy for sorting.
struct XNATSessionSort: SortComparator, Codable {
    let column: XNATColumn
    var order: SortOrder
    private var checked: Set<String> = []

    private enum CodingKeys: CodingKey { case column, order }

    init(_ column: XNATColumn, order: SortOrder = .forward) {
        self.column = column
        self.order = order
    }

    static func initial(_ column: XNATColumn) -> Self {
        Self(column, order: column == .added || column == .scanned ? .reverse : .forward)
    }

    static func sorted(_ rows: [XNATSession], by keys: [Self], selected: Set<String>) -> [XNATSession] {
        var comparators = keys
        if let index = comparators.firstIndex(where: { $0.column == .use }) {
            comparators[index].checked = selected
        }
        // Apply deterministic tie breakers only after all user-chosen keys tie.
        comparators.append(Self(.label))
        comparators.append(Self(.accession))
        return rows.sorted(using: comparators)
    }

    func compare(_ lhs: XNATSession, _ rhs: XNATSession) -> ComparisonResult {
        let primary: ComparisonResult
        if column == .use {
            let a = checked.contains(lhs.id), b = checked.contains(rhs.id)
            primary = a == b ? .orderedSame : (a ? .orderedAscending : .orderedDescending)
        } else {
            let a = column.value(lhs)
            let b = column.value(rhs)
            if a.isEmpty != b.isEmpty { return a.isEmpty ? .orderedDescending : .orderedAscending }
            primary = compareValues(a, b)
        }
        if primary == .orderedSame || order == .forward { return primary }
        return primary == .orderedAscending ? .orderedDescending : .orderedAscending
    }

    private func compareValues(_ a: String, _ b: String) -> ComparisonResult {
        if column == .added || column == .scanned {
            // Session dates arrive as ISO year-month-day strings.
            return a.compare(b)
        }
        if column == .fieldStrength {
            let x = Double(a).flatMap { $0.isFinite ? $0 : nil }
            let y = Double(b).flatMap { $0.isFinite ? $0 : nil }
            if let x, let y {
                return x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
            }
            if (x == nil) != (y == nil) { return x == nil ? .orderedDescending : .orderedAscending }
        }
        return a.localizedStandardCompare(b)
    }
}

extension Array where Element == XNATSessionSort {
    /// AppKit prepends ordinary clicks and appends Option-clicks. A new
    /// primary starts a fresh sort, while reversing a key keeps its priority.
    func applyingHeaderSort(_ proposed: Self) -> Self {
        guard let primary = proposed.first else { return self }
        if primary.column != first?.column { return [.initial(primary.column)] }
        return proposed.map { key in
            contains(where: { $0.column == key.column }) ? key : .initial(key.column)
        }
    }
}
