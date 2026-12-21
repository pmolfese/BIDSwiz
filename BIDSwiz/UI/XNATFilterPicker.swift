// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI

extension XNATSearch {
    func summary(columnFilters: XNATColumnFilters) -> String {
        let range = days == 0 ? "All dates" : "\(byScan ? "Scanned" : "Added") in the last \(days) days"
        let parts = [project ?? "All projects", scanner, columnFilters.hasDates ? "" : range, columnFilters.filterSummary]
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

extension XNATColumnFilter {
    var valueDescription: String {
        switch self {
        case .values(let values):
            values.sorted().map { $0.isEmpty ? "Missing" : $0 }.joined(separator: ", ")
        case .dates(let from, let through):
            from == through ? from : "\(from) – \(through)"
        }
    }

    var compactDescription: String {
        if case .values(let values) = self, values.count > 3 { return "\(values.count) values" }
        return valueDescription
    }
}

extension Dictionary where Key == XNATColumn, Value == XNATColumnFilter {
    var filterSummary: String {
        XNATColumn.allCases.compactMap { column -> String? in
            guard let rule = self[column] else { return nil }
            return "\(column.title) · \(rule.compactDescription)"
        }.joined(separator: "   /   ")
    }
}

struct XNATFilterPicker: View {
    @Binding var filters: XNATColumnFilters
    let sessions: [XNATSession]
    let scope: XNATSearch
    let text: String
    let layout: XNATColumnLayout
    let shown: Int
    @State private var showing = false
    @State private var column = XNATColumn.scanned

    var body: some View {
        Button {
            column = layout.filterFields(filters).first { filters[$0] != nil } ?? (scope.byScan ? .scanned : .added)
            showing.toggle()
        } label: {
            Label(filters.isEmpty ? "Filters" : "Filters (\(filters.count))",
                  systemImage: filters.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .help(filters.isEmpty ? "Filter loaded sessions by column" : filters.filterSummary)
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            XNATFilterPanel(filters: $filters, sessions: sessions, scope: scope, text: text, layout: layout,
                            shown: shown, column: column)
        }
    }
}

extension TableColumnCustomization where RowValue == XNATBrowserRow {
    func filterFields(_ filters: XNATColumnFilters) -> [XNATColumn] {
        [.scanned, .added, .scanner, .project, .label, .accession, .subject] + XNATColumn.configurable.filter {
            $0.field != nil && (shows($0) || filters[$0] != nil)
        }
    }
}

/// Both entry points edit the same rules. The header only exposes its own column.
struct XNATFilterPanel: View {
    @Binding var filters: XNATColumnFilters
    let sessions: [XNATSession]
    let scope: XNATSearch
    let text: String
    let layout: XNATColumnLayout
    let shown: Int
    @State var column: XNATColumn
    var singleColumn = false
    @Environment(\.dismiss) private var dismiss
    @State private var find = ""

    private var fields: [XNATColumn] {
        layout.filterFields(filters)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if singleColumn {
                HStack {
                    Text("Filter \(column.title)").font(.headline)
                    Spacer()
                    Button("Clear filter") { filters[column] = nil }
                        .buttonStyle(.link).disabled(filters[column] == nil)
                }
            } else {
                HStack {
                    Text("Column filters").font(.headline)
                    Spacer()
                    Button("Clear all") { filters.removeAll() }.buttonStyle(.link).disabled(filters.isEmpty)
                }
                if !filters.isEmpty {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(fields.filter { filters[$0] != nil }, id: \.self) { field in
                                HStack {
                                    Button(filters.filter { $0.key == field }.filterSummary) { column = field }
                                        .lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Button("Clear \(field.title)", systemImage: "xmark.circle.fill") {
                                        filters[field] = nil
                                    }.labelStyle(.iconOnly).help("Clear \(field.title)")
                                }.frame(height: 20)
                            }
                        }.buttonStyle(.borderless).padding(.trailing, 10)
                    }.frame(height: CGFloat(min(3, filters.count) * 24))
                }
                Divider()
                Picker("Column", selection: $column) {
                    ForEach(fields, id: \.self) { field in
                        Text(field.title).tag(field)
                    }
                }.onChange(of: column) { find = "" }
                    .onChange(of: fields) { if !fields.contains(column) { column = .scanned } }
            }
            if column.isDate {
                dateControls
            }
            if case .dates = filters[column] {
                dateRange
            } else {
                valuesList
            }
            if !column.canSaveFilter || (!singleColumn && filters.keys.contains(where: { !$0.canSaveFilter })) {
                Text("Session, subject, accession and operator filters stay in this window.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Text("\(shown) of \(sessions.count) sessions shown").foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16).frame(width: 370)
    }

    // Offer values matching the other columns, including selected values that
    // have since fallen to zero matches. Dates can reach beyond the preset.
    private var counts: [String: Int] {
        var other = filters
        other[column] = nil
        var base = scope
        if column.isDate { base.days = 0 }
        var result: [String: Int] = [:]
        for row in other.filtered(sessions, scope: base, text: text) {
            result[column.value(row), default: 0] += 1
        }
        if case .values(let selected) = filters[column] {
            for value in selected where result[value] == nil { result[value] = 0 }
        }
        return result
    }

    private var valuesList: some View {
        let counts = counts
        let values = counts.keys.filter { find.isEmpty || display($0).localizedCaseInsensitiveContains(find) }
            .sorted { column.isDate ? $0 > $1 : $0.localizedStandardCompare($1) == .orderedAscending }
        return VStack(spacing: 8) {
            TextField("Find a value", text: $find).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(values, id: \.self) { value in
                        HStack {
                            Toggle(display(value), isOn: Binding(
                                get: { filters[column]?.matches(value) ?? false },
                                set: { filters.setValue(value, for: column, included: $0) }
                            )).lineLimit(1).help(display(value))
                            Spacer()
                            Text("\(counts[value] ?? 0)").monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    if values.isEmpty { Text("No matching values").foregroundStyle(.secondary) }
                }.padding(8)
            }
            .frame(height: 170).background(.background, in: RoundedRectangle(cornerRadius: 6))
            .id(column)
        }
    }

    private func display(_ value: String) -> String { value.isEmpty ? "Missing" : value }

    private var dateControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Dates", selection: Binding(get: {
                if case .dates = filters[column] { return true }
                return false
            }, set: { range in
                if range {
                    let days = counts.keys.filter { $0.count == 10 }
                    let today = dayStyle.format(.now)
                    filters[column] = .dates(from: days.min() ?? today, through: days.max() ?? today)
                } else {
                    filters[column] = nil
                }
            })) {
                Text("Specific dates").tag(false)
                Text("Date range").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            Text("Fixed dates replace the rolling date window until cleared.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var dayStyle: Date.ISO8601FormatStyle {
        Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
    }

    @ViewBuilder private var dateRange: some View {
        if case .dates(let start, let end) = filters[column] {
            Grid(alignment: .leading, verticalSpacing: 8) {
                GridRow {
                    Text("From")
                    DatePicker("From", selection: Binding(get: { (try? dayStyle.parse(start)) ?? .now }, set: {
                        let day = dayStyle.format($0)
                        filters[column] = .dates(from: day, through: max(day, end))
                    }), displayedComponents: .date).labelsHidden()
                }
                GridRow {
                    Text("Through")
                    DatePicker("Through", selection: Binding(get: { (try? dayStyle.parse(end)) ?? .now }, set: {
                        let day = dayStyle.format($0)
                        filters[column] = .dates(from: min(start, day), through: day)
                    }), displayedComponents: .date).labelsHidden()
                }
            }
        }
    }
}
