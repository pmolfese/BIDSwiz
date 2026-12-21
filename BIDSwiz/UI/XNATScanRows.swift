// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI

/// Scan lists belong to one browser and one server/query. Only an explicit
/// disclosure starts a request. Catalogs already contain their allowed scan IDs.
@MainActor @Observable final class XNATScanLists {
    private(set) var expanded: Set<String> = []
    private(set) var loaded: [String: [XNATScan]] = [:]
    private var errors: [String: String] = [:]
    private var pending: [String: Task<Void, Never>] = [:]

    func toggle(_ session: XNATSession, connection: XNATConnection?) {
        let id = session.id
        if expanded.remove(id) != nil {
            pending.removeValue(forKey: id)?.cancel()
            errors[id] = nil
            return
        }
        expanded.insert(id)
        guard loaded[id] == nil else { return }
        if let catalog = session.scans {
            loaded[id] = catalog.map { XNATScan(id: $0) }
        } else {
            fetch(id, connection: connection)
        }
    }

    func fetch(_ id: String, connection: XNATConnection?) {
        guard expanded.contains(id), pending[id] == nil, loaded[id] == nil else { return }
        errors[id] = nil
        pending[id] = Task { [weak self] in
            do {
                guard let connection else { throw XNATError.signIn }
                let result = try await connection.scans(in: id)
                guard !Task.isCancelled else { return }
                self?.loaded[id] = result
            } catch {
                guard !Task.isCancelled else { return }
                self?.errors[id] = error.localizedDescription
            }
            self?.pending[id] = nil
        }
    }

    func cancelPending() {
        expanded.subtract(pending.keys)
        pending.values.forEach { $0.cancel() }
        pending.removeAll()
    }

    func reset() {
        cancelPending()
        expanded.removeAll()
        loaded.removeAll()
        errors.removeAll()
    }

    func rows(_ sessions: [XNATSession]) -> [XNATBrowserRow] {
        var result = [XNATBrowserRow]()
        result.reserveCapacity(sessions.count)
        for session in sessions {
            result.append(XNATBrowserRow(session: session))
            guard expanded.contains(session.id) else { continue }
            if let scans = loaded[session.id] {
                for scan in scans {
                    result.append(XNATBrowserRow(session: session, child: .scan(scan)))
                }
            } else {
                result.append(XNATBrowserRow(session: session, child: errors[session.id].map { .failure($0) } ?? .loading))
            }
        }
        return result
    }
}

// Flatten only after filtering and sorting the parents. The native table keeps
// its column customization, header controls and stable index-based updates.
struct XNATBrowserRow: Identifiable {
    enum Child {
        case loading, failure(String), scan(XNATScan)
    }
    let session: XNATSession
    var child: Child? = nil
    var id: String {
        switch child {
        case nil: session.id
        case .scan(let scan): session.id + "/" + scan.id
        default: session.id + "/"
        }
    }
}

struct XNATBrowserSort: SortComparator {
    var key: XNATSessionSort
    init(_ key: XNATSessionSort) { self.key = key }
    init(_ column: XNATColumn) { key = XNATSessionSort(column) }
    var order: SortOrder {
        get { key.order }
        set { key.order = newValue }
    }
    func compare(_ lhs: XNATBrowserRow, _ rhs: XNATBrowserRow) -> ComparisonResult {
        key.compare(lhs.session, rhs.session)
    }
}

struct XNATSessionTable: View {
    let sessions: [XNATSession]
    let catalog: Bool
    let connection: XNATConnection?
    let lists: XNATScanLists
    @Binding var selection: XNATSelection
    @Binding var columns: XNATColumnLayout
    @Binding var sort: [XNATSessionSort]

    private var header: Binding<[XNATBrowserSort]> {
        Binding(get: { sort.map(XNATBrowserSort.init) }, set: { sort = $0.map(\.key) })
    }

    var body: some View {
        let rows = lists.rows(sessions)
        if catalog {
            Table(of: XNATBrowserRow.self, sortOrder: header) {
                TableColumn("Use", sortUsing: XNATBrowserSort(.use)) { check($0) }.width(58)
                TableColumn("MR session", sortUsing: XNATBrowserSort(.label)) { label($0) }
                TableColumn("DICOM scans", sortUsing: XNATBrowserSort(.scanCount)) { row in
                    if row.child == nil {
                        Text(row.session.scans.map { String($0.count) } ?? "All")
                            .help(row.session.scans?.joined(separator: ", ") ?? "All scans")
                    }
                }
            } rows: {
                ForEach(rows.indices, id: \.self) { index in TableRow(rows[index]) }
            }
        } else {
            Table(of: XNATBrowserRow.self, sortOrder: header, columnCustomization: $columns) {
                TableColumn("Use", sortUsing: XNATBrowserSort(.use)) { check($0) }.width(58)
                    .customizationID("use").disabledCustomizationBehavior(.all)
                TableColumn(XNATColumn.label.headerTitle, sortUsing: XNATBrowserSort(.label)) { label($0) }
                    .width(min: 150, ideal: 235)
                    .customizationID("label").disabledCustomizationBehavior([.visibility, .reorder])
                column(.project)
                column(.scanner)
                column(.subject)
                column(.added)
                column(.scanned)
                column(.accession)
                acquisitionColumns
            } rows: {
                ForEach(rows.indices, id: \.self) { index in TableRow(rows[index]) }
            }
        }
    }

    private func scanBinding(_ scan: XNATScan, session: String) -> Binding<Bool> {
        Binding(get: { selection.contains(scan.id, in: session) }, set: { value in
            guard let available = lists.loaded[session] else { return }
            selection.setScan(scan.id, in: session, available: available, included: value)
        })
    }

    @ViewBuilder private func check(_ row: XNATBrowserRow) -> some View {
        let id = row.session.id
        switch row.child {
        case nil:
            HStack(spacing: 5) {
                let expanded = lists.expanded.contains(id)
                Button {
                    lists.toggle(row.session, connection: connection)
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption.bold()).frame(width: 16, height: 20).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel((expanded ? "Collapse scans for " : "Show scans for ") + row.session.label)
                    .help(expanded ? "Hide scans" : "Show scans and choose individual downloads")
                let title = "Select all scans in " + row.session.label
                if selection.subsets[id] != nil, let scans = lists.loaded[id] {
                    Toggle(title, sources: scans.map { scanBinding($0, session: id) }, isOn: \.self)
                        .help("Some scans selected. Click to select all.")
                } else {
                    Toggle(title, isOn: Binding(get: { selection.selected.contains(id) },
                                                set: { selection.setSession(id, included: $0) }))
                }
            }.labelsHidden().toggleStyle(.checkbox)
        case .scan(let scan):
            Toggle("Select scan \(scan.id) in \(row.session.label)", isOn: scanBinding(scan, session: id))
                .labelsHidden().toggleStyle(.checkbox).padding(.leading, 33)
        default: EmptyView()
        }
    }

    @ViewBuilder private func label(_ row: XNATBrowserRow) -> some View {
        let id = row.session.id
        switch row.child {
        case nil:
            HStack(spacing: 5) {
                Text(row.session.label).lineLimit(1).help(row.session.label + " · " + id)
                if let scans = lists.loaded[id] {
                    let count = selection.subsets[id]?.count ?? (selection.selected.contains(id) ? scans.count : 0)
                    Text("\(count)/\(scans.count)").font(.caption.monospacedDigit()).fixedSize()
                        .foregroundStyle(selection.subsets[id] == nil ? Color.secondary : Color.accentColor)
                        .help("\(count) of \(scans.count) scans selected")
                }
            }
        case .loading:
            HStack { ProgressView().controlSize(.small); Text("Loading scans…") }.foregroundStyle(.secondary)
        case .failure(let message):
            HStack {
                Button("Retry") { lists.fetch(id, connection: connection) }.buttonStyle(.link)
                Text(message).lineLimit(1).foregroundStyle(.red)
            }.help(message)
        case .scan(let scan):
            Text(scan.label).font(.callout).lineLimit(1).padding(.leading, 10)
                .help(scan.summary).accessibilityLabel(scan.summary)
        }
    }

    @TableColumnBuilder<XNATBrowserRow, XNATBrowserSort>
    private var acquisitionColumns: some TableColumnContent<XNATBrowserRow, XNATBrowserSort> {
        column(.fieldStrength)
        column(.coil)
        column(.sessionType)
        column(.modality)
        column(.operatorName)
    }

    private func column(_ column: XNATColumn) -> some TableColumnContent<XNATBrowserRow, XNATBrowserSort> {
        let longTitle = [.accession, .fieldStrength, .sessionType].contains(column)
        return TableColumn(column.headerTitle, sortUsing: XNATBrowserSort(column)) { row in
            if row.child == nil {
                let value = column.value(row.session)
                Text(value.isEmpty ? "—" : value).lineLimit(1).help(value)
            }
        }
        .width(min: longTitle ? 106 : column.isDate ? 96 : 82, ideal: longTitle ? 124 : 108)
        .customizationID(column.rawValue)
        .defaultVisibility(column.defaultVisibility)
    }
}
