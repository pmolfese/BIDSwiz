// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI

typealias XNATColumnLayout = TableColumnCustomization<XNATBrowserRow>

extension Array where Element == XNATSessionSort {
    var summary: String { map(\.summary).joined(separator: "  →  ") }
}

extension XNATSessionSort {
    var summary: String {
        if column == .use { return order == .forward ? "Checked first" : "Unchecked first" }
        let direction: String
        if column == .added || column == .scanned {
            direction = order == .forward ? "oldest first" : "newest first"
        } else {
            direction = order == .forward ? "ascending" : "descending"
        }
        return "\(column.title) · \(direction)"
    }
}

extension XNATColumn {
    var title: String {
        switch self {
        case .use: "Use"
        case .label: "MR session"
        case .scanCount: "DICOM scans"
        case .project: "Project"
        case .scanner: "Scanner"
        case .subject: "Subject ID"
        case .added: "Added"
        case .scanned: "Scanned"
        case .accession: "Accession ID"
        case .fieldStrength: "Field strength"
        case .coil: "Coil"
        case .sessionType: "Session type"
        case .modality: "Modality"
        case .operatorName: "Operator"
        }
    }

    var defaultVisibility: Visibility {
        field == nil && self != .accession ? .visible : .hidden
    }
}

extension TableColumnCustomization where RowValue == XNATBrowserRow {
    init(saved data: Data?) {
        self = data.flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    func shows(_ column: XNATColumn) -> Bool {
        let visibility = self[visibility: column.rawValue]
        return (visibility == .automatic ? column.defaultVisibility : visibility) == .visible
    }

    var requestedFields: Set<XNATSessionField> {
        Set(XNATColumn.configurable.filter(shows).compactMap(\.field))
    }
}

struct XNATColumnPicker: View {
    @Binding var layout: XNATColumnLayout
    @Binding var keys: [XNATSessionSort]
    let filters: XNATColumnFilters
    let savedSearch: XNATSavedSearch?
    let update: (XNATSavedSearch, Data) -> Void
    @State private var showing = false
    @State private var error: String?

    var body: some View {
        Button { showing.toggle() } label: {
            Label("Columns", systemImage: "rectangle.split.3x1")
        }
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Session columns").font(.headline)
                    Spacer()
                    Button("Reset") {
                        layout = .init()
                        keys = []
                    }.buttonStyle(.link)
                }
                Text("Click a header to sort. Option-click to add a column or reverse its direction. Drag headers to reorder columns.")
                    .font(.callout).foregroundStyle(.secondary)
                sortEditor
                Divider()
                HStack(alignment: .top, spacing: 18) {
                    choices("Session", fields: false)
                    choices("Acquisition", fields: true)
                }
                Text("Acquisition fields load from XNAT when shown. A dash means no value was returned.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                if let savedSearch, (savedSearch.columnFilters ?? [:]) != filters.savable {
                    Text("Update also saves changes to reusable column filters.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error { Text(error).foregroundStyle(.red) }
                HStack {
                    if let savedSearch {
                        Button {
                            do {
                                update(savedSearch, try JSONEncoder().encode(layout))
                                showing = false
                            } catch { self.error = error.localizedDescription }
                        } label: {
                            Text("Update “\(savedSearch.name)”").lineLimit(1).truncationMode(.middle)
                        }.help("Save the columns, reusable filters and sort order to \(savedSearch.name)")
                    } else {
                        Text("Save a search to keep the layout and sort order.").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Done") { showing = false }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(16).frame(width: 378)
        }
    }

    private var sortEditor: some View {
        let available = XNATColumn.allCases.filter { column in
            column != .scanCount && layout.shows(column) && !keys.contains { $0.column == column }
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Sort order").font(.subheadline.bold())
                Spacer()
                Menu("Then by") {
                    ForEach(available, id: \.self) { column in
                        Button(column.title) { keys.append(.initial(column)) }
                    }
                }.fixedSize().disabled(available.isEmpty)
            }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(Array(keys.enumerated()), id: \.element.column) { index, key in
                        HStack(spacing: 10) {
                            Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary)
                            Button {
                                keys[index].order = key.order == .forward ? .reverse : .forward
                            } label: {
                                Label(key.summary, systemImage: key.order == .forward ? "arrow.up" : "arrow.down")
                            }.help("Reverse \(key.column.title)")
                            Spacer()
                            if index > 0 {
                                Button("Move \(key.column.title) up", systemImage: "chevron.up") {
                                    keys.swapAt(index, index - 1)
                                }.labelStyle(.iconOnly).help("Move up in sort order")
                            }
                            if keys.count > 1 {
                                Button("Remove \(key.column.title)", systemImage: "minus.circle") {
                                    keys.remove(at: index)
                                }.labelStyle(.iconOnly).help("Remove from sort order")
                            }
                        }.frame(height: 22)
                    }
                }.buttonStyle(.borderless).padding(.trailing, 10)
            }
            .frame(height: CGFloat(min(keys.count, 4) * 26))
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func choices(_ title: String, fields: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.subheadline.bold())
            ForEach(XNATColumn.configurable.filter { ($0.field != nil) == fields }, id: \.self) { column in
                Toggle(column.title, isOn: Binding(get: { layout.shows(column) }, set: { visible in
                    layout[visibility: column.rawValue] = visible ? .visible : .hidden
                }))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
