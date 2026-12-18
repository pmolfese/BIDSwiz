// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI

struct ReviewSeriesTable: View {
    @ObservedObject var store: AppStore
    let outline: ReviewOutline
    @State private var locations = ReviewRingLocations()
    @State private var inspecting: String?
    @State private var expanded: [String: Bool] = [:]
    @State private var armed: [String] = []
    @State private var drop: ReviewDrop?
    @State private var savedAssociation: Bool?

    var body: some View {
        let rows = outline.visible(expanded)
        let board = AssociationPairings(store.workspace, store.config, store.assessments)
        let arrows = ReviewArrows(rows: rows, board: board)
        let selection = Binding<Set<String>>(get: {
            var ids = store.selectedSeriesIDs
            for group in outline.roots where group.isGroup && Set(group.ids).isSubset(of: ids) {
                ids.subtract(group.ids)
                ids.insert(group.id)
            }
            return ids
        }, set: { selected in
            store.selectedSeriesIDs = scanIDs(selected)
        })
        VStack(alignment: .leading, spacing: 0) {
            Table(rows, selection: selection) {
                TableColumn("") { row in
                    if row.parent == nil { connectionCell(row, links: arrows.linksByRow[row.id] ?? []) }
                }.width(24)
                TableColumn("Series") { row in nameCell(row) }.width(min: 136, ideal: 226)
                TableColumn("View") { row in
                    ScanPreviewButton(scans: row.scans)
                }.width(35)
                TableColumn("Volumes") { row in
                    let counts = Set(row.scans.map(\.volumeDisplay))
                    Text(counts.count == 1 ? row.scan.volumeDisplay : "Mixed")
                        .foregroundStyle(.secondary).help(row.isGroup ? "Volumes per echo" : "Volumes")
                }.width(70)
                TableColumn("Decision / BIDS target") { row in decisionCell(row) }.width(min: 120, ideal: 136)
            }
            .overlay { ReviewArrowCanvas(rows: rows, routes: arrows.routes, locations: locations).allowsHitTesting(false).accessibilityHidden(true) }
            .contextMenu(forSelectionType: String.self) { selected in
                let ids = scanIDs(selected)
                if !ids.isEmpty {
                    Button(ids.count == 1 ? "Exclude series" : "Exclude \(ids.count) series") { store.setDecision("exclude", for: ids) }
                    if let group = outline.roots.first(where: { $0.isGroup && selected.contains($0.id) && $0.scan.reviewedEcho != nil }) {
                        Button("Ungroup manually grouped echoes") {
                            let members = Set(group.ids)
                            for i in store.workspace.series.indices where members.contains(store.workspace.series[i].id) {
                                store.workspace.series[i].reviewedEcho = nil
                            }
                            store.refresh()
                        }
                    }
                }
            }
            .onDeleteCommand {
                if store.page == "Review series", !store.selectedSeriesIDs.isEmpty { store.setDecision("exclude", for: store.selectedSeriesIDs) }
            }
            if !arrows.linksByRow.isEmpty && armed.isEmpty {
                Text("Correction source → target · Click a linked ring to inspect or break a link.")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
            }
            if !armed.isEmpty {
                HStack {
                    Text("Choose another ring to connect the scans.").font(.caption)
                    Button("Cancel") { armed = [] }.keyboardShortcut(.cancelAction)
                }.padding(.horizontal, 12)
            } else if let savedAssociation {
                HStack {
                    Label(savedAssociation ? "Association saved" : "Echoes grouped", systemImage: "checkmark").font(.caption)
                    if savedAssociation { Button("View in Fieldmap associations") { store.page = "Fieldmap associations" } }
                }.padding(.horizontal, 12)
            }
        }
        .onChange(of: store.associationRevision) { savedAssociation = nil; inspecting = nil; drop = nil }
        .onChange(of: store.reviewNavigation?.id) {
            if let id = store.reviewNavigation?.seriesID, let group = outline.roots.first(where: { $0.isGroup && $0.ids.contains(id) }) { expanded[group.id] = true }
        }
        .onChange(of: store.page) { armed = []; inspecting = nil; drop = nil; savedAssociation = nil }
        .onChange(of: store.workspace.series.map(\.id)) { armed = []; inspecting = nil; drop = nil; expanded = [:]; savedAssociation = nil }
    }

    private func scanIDs(_ selected: Set<String>) -> Set<String> {
        var ids = selected
        for row in outline.roots where row.isGroup && selected.contains(row.id) { ids.remove(row.id); ids.formUnion(row.ids) }
        return ids
    }

    private func startDrop(_ ids: [String], onto row: ReviewScanRow) {
        armed = []
        savedAssociation = nil
        do {
            let connection = try ReviewConnection(ids, row.ids, in: store.workspace, records: store.assessments)
            drop = ReviewDrop(destination: row.id, connection: connection)
        } catch { store.error = error.localizedDescription }
    }

    private func connectionCell(_ row: ReviewScanRow, links: [ReviewArrows.Link]) -> some View {
        let selected = store.selectedSeriesIDs
        let dragIDs = Set(row.ids).isSubset(of: selected) && selected.count > row.scans.count
            ? outline.roots.filter { Set($0.ids).isSubset(of: selected) }.flatMap(\.ids) : row.ids
        return ReviewRing(row: row, dragIDs: dragIDs, linked: !links.isEmpty, locations: locations, armed: !armed.isEmpty && Set(row.ids).isSubset(of: armed), clicked: {
            if !Set(armed).isDisjoint(with: row.ids) { armed = [] }
            else if armed.isEmpty && !links.isEmpty { inspecting = row.id }
            else if armed.isEmpty { armed = dragIDs }
            else { startDrop(armed, onto: row) }
        }, dropped: { startDrop($0, onto: row) })
        .frame(width: 20, height: 22).padding(.leading, 4)
        .popover(isPresented: Binding(get: { drop?.destination == row.id || inspecting == row.id }, set: { if !$0 { if inspecting == row.id { inspecting = nil }; if drop?.destination == row.id { drop = nil } } })) {
            if let drop, drop.destination == row.id { ReviewConnectionEditor(store: store, drop: drop, close: { self.drop = nil }, saved: { savedAssociation = $0 }).id(drop.id) }
            else if inspecting == row.id {
                reviewLinks(links) { inspecting = nil; armed = dragIDs }
            }
        }
    }

    private func nameCell(_ row: ReviewScanRow) -> some View {
        let record = outline.records[row.scan.id]
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(row.numbers).monospacedDigit()
                if row.isGroup {
                    Button {
                        expanded[row.id] = !outline.isExpanded(row, overrides: expanded)
                    } label: {
                        Image(systemName: outline.isExpanded(row, overrides: expanded) ? "chevron.down" : "chevron.right")
                            .frame(width: 13, height: 20)
                    }.buttonStyle(.plain).accessibilityLabel("Toggle echoes for series " + row.numbers)
                }
                if !store.previewIDs.isDisjoint(with: row.ids) {
                    Image(systemName: "circle.fill").font(.caption2).foregroundStyle(.blue).accessibilityLabel("Matches draft rule")
                }
                Text(row.parent != nil ? "Echo " + String(row.scan.echoIndex ?? 1) : row.isGroup ? AssociationPairings.scanName(row.scan) : row.scan.name)
                    .fontWeight(.medium).lineLimit(2)
            }
            Group {
                if row.isGroup {
                    Text("\(row.scans.count) echoes").font(.caption).foregroundStyle(.secondary)
                } else if row.parent != nil, let te = row.scan.headers["EchoTime"] {
                    Text("TE " + te + " ms").font(.caption).foregroundStyle(.secondary)
                } else if let run = record?.output?.entities["run"] {
                    Text("run-" + run).font(.caption).foregroundStyle(.secondary)
                } else if record?.output == nil, record?.status != "Excluded", let suggestion = row.scan.suggestion {
                    Text("Suggested: " + suggestion.summary).font(.caption).foregroundStyle(Color.accentColor).lineLimit(2)
                } else if let name = row.scan.headers["ProtocolName"], !name.isEmpty, name != row.scan.name {
                    Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }.padding(.leading, row.parent == nil ? 0 : 15)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(store.previewIDs.isDisjoint(with: row.ids) ? .clear : Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
    }

    private func reviewLinks(_ links: [ReviewArrows.Link], connect: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Associations").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(links) { link in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(link.title).font(.callout)
                                if link.id.style == .pending { Text("Awaiting fieldmap assignment").font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Button("Break link") {
                                inspecting = nil
                                savedAssociation = nil
                                store.breakAssociation(link.pairs)
                            }
                        }
                    }
                }
            }.frame(height: min(230, CGFloat(links.count) * 62))
            Button("Connect another scan…", action: connect)
        }.padding(14).frame(width: 360)
    }

    private func decisionCell(_ row: ReviewScanRow) -> some View {
        let records = row.ids.compactMap { outline.records[$0] }
        let statuses = Set(records.map(\.status))
        let targets = Set(records.filter { $0.status != "Excluded" }.compactMap { $0.output }.filter { !$0.datatype.isEmpty && !$0.suffix.isEmpty }.map { $0.datatype + "/" + $0.suffix })
        return VStack(alignment: .leading, spacing: 3) {
            if row.isGroup, statuses.count > 1 {
                let issues = records.filter { $0.status == "Needs review" }.count
                Text(issues == 0 ? "\(records.filter { $0.status == "Included" }.count) included" : issues == 1 ? "1 needs review" : "\(issues) need review")
                    .font(.caption).foregroundStyle(issues == 0 ? Color.secondary : Color.orange)
            } else {
                StatusBadge(status: statuses.first ?? "Needs review", helpText: records.first?.reviewSteps?.first?.instruction)
            }
            if !targets.isEmpty {
                Text(targets.count == 1 ? targets.first! : "Mixed targets").font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 3)
    }
}
