// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI

struct AssociationsView: View {
    @ObservedObject var store: AppStore
    private enum Sheet: String, Identifiable {
        case create, manage
        var id: Self { self }
    }
    private struct Draft {
        let pair: AssociationPair
        var sources: [String]
        var target: String
    }
    @State private var sheet: Sheet?
    @State private var editing: Draft?
    @State private var page = 0
    @State private var reveal: AssociationEntry.ID?
    @State private var collapsed: Set<AssociationPairings.Run.ID> = []

    var body: some View {
        let board = AssociationPairings(store.workspace, store.config, store.assessments)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Fieldmap associations").font(.title.bold())
                Spacer()
                Button("Manage associations…") { sheet = .manage }.disabled(board.entries.isEmpty || editing != nil)
                Button("New association…") { sheet = .create }.disabled(editing != nil)
            }
            HStack(spacing: 16) {
                Toggle("Auto-match blips", isOn: Binding(get: { store.workspace.autoAssociateBlips != false }, set: {
                    let enabled = $0
                    store.changeAssociations("Change Automatic Associations") { store.workspace.autoAssociateBlips = enabled }
                    reveal = nil
                    page = 0
                    store.refresh()
                }))
                if store.workspace.autoAssociateBlips != false {
                    Picker("Multi-echo", selection: Binding(get: { store.config.matchBlipEchoes }, set: {
                        let matching = $0
                        store.changeAssociations("Change Echo Matching") { store.config.matchBlipEchoes = matching }
                        store.dirty = true
                        reveal = nil
                        page = 0
                        store.refresh()
                    })) {
                        Text("Match corresponding echoes").tag(true)
                        Text("Share one estimate across echoes").tag(false)
                    }.fixedSize()
                }
            }.disabled(editing != nil)
            if let issue = board.entries.compactMap(\.issue).first {
                Label(issue, systemImage: "exclamationmark.circle").foregroundStyle(.orange).lineLimit(2).help(issue)
            }
            GeometryReader { geometry in
                let capacity = max(2, Int((geometry.size.height - 108) / 34))
                let pages = Self.pages(board.runs, collapsed: collapsed, capacity: capacity)
                let selectedPage = pages.firstIndex { sections in
                    sections.contains { section in
                        section.rows.contains { editing != nil ? $0.id == editing?.pair.id : $0.id.owner == reveal }
                    }
                }
                let index = selectedPage ?? min(page, max(0, pages.count - 1))
                VStack(alignment: .leading, spacing: 0) {
                    if pages.isEmpty {
                        ContentUnavailableView("No source–target pairings", systemImage: "link",
                                               description: Text("Create an association or review the mappings in Review series."))
                    } else {
                        columns {
                            Text("Correction source")
                        } sourceEcho: { Text("Source echo") } target: { Text("Target scan") }
                          targetEcho: { Text("Target echo") } actions: { Text("") }
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .frame(height: 28).background(.quaternary)
                        ForEach(pages[index]) { section in
                            Button {
                                page = index
                                reveal = nil
                                if !collapsed.insert(section.id).inserted { collapsed.remove(section.id) }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: collapsed.contains(section.id) ? "chevron.right" : "chevron.down").frame(width: 12)
                                    Text(section.title).fontWeight(.semibold).lineLimit(1)
                                    Spacer()
                                    Text("\(section.total) " + (section.total == 1 ? "pairing" : "pairings")).font(.caption)
                                }.padding(.horizontal, 10).frame(height: 32)
                                    .background(Color.accentColor.opacity(0.10)).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(editing != nil)
                            ForEach(section.rows) { pair in
                                pairRow(pair, board: board)
                                    .contextMenu {
                                        Button("Break link") { store.breakAssociation(board.breakMembers(of: pair)); editing = nil }
                                    }
                                if let editing, editing.pair.id == pair.id { editControls(editing, board) }
                                Divider()
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    if pages.count > 1 {
                        HStack {
                            Spacer()
                            Button("Previous") { reveal = nil; page = index - 1 }.disabled(index == 0)
                            Text("Page \(index + 1) of \(pages.count)").monospacedDigit()
                            Button("Next") { reveal = nil; page = index + 1 }.disabled(index + 1 >= pages.count)
                        }.disabled(editing != nil).padding(.top, 4)
                    }
                }
            }
        }.padding(18)
        .sheet(item: $sheet) { mode in AssociationManager(creating: mode == .create, store: store) }
    }

    struct Section: Identifiable {
        let id: AssociationPairings.Run.ID
        let title: String
        let total: Int
        let rows: [AssociationPair]
    }

    /// Count group headings against the same budget as rows, including a repeated
    /// heading when a long run continues on the next page.
    static func pages(_ runs: [AssociationPairings.Run], collapsed: Set<AssociationPairings.Run.ID>, capacity: Int) -> [[Section]] {
        var result: [[Section]] = [], current: [Section] = []
        var room = capacity
        for run in runs {
            let rows = collapsed.contains(run.id) ? [] : run.pairs
            var offset = 0
            repeat {
                if room < (rows.isEmpty ? 1 : 2) {
                    result.append(current)
                    current = []
                    room = capacity
                }
                let end = min(rows.count, offset + room - 1)
                current.append(Section(id: run.id, title: run.title, total: run.pairs.count, rows: Array(rows[offset..<end])))
                room -= 1 + end - offset
                offset = end
            } while offset < rows.count
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private func columns<S: View, E: View, T: View, F: View, A: View>(
        directionIcon: String = "arrow.right", @ViewBuilder source: () -> S, @ViewBuilder sourceEcho: () -> E, @ViewBuilder target: () -> T,
        @ViewBuilder targetEcho: () -> F, @ViewBuilder actions: () -> A
    ) -> some View {
        HStack(spacing: 8) {
            source().frame(maxWidth: .infinity, alignment: .leading)
            sourceEcho().frame(width: 105, alignment: .leading)
            Image(systemName: directionIcon).font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            target().frame(maxWidth: .infinity, alignment: .leading)
            targetEcho().frame(width: 105, alignment: .leading)
            actions().frame(width: 105, alignment: .trailing)
        }.padding(.horizontal, 10)
    }

    @ViewBuilder private func pairRow(_ pair: AssociationPair, board: AssociationPairings) -> some View {
        if let draft = editing, draft.pair.id == pair.id {
            let study = board.series[pair.target]?.studyID ?? pair.sources.compactMap { board.series[$0]?.studyID }.first
            let choices = board.eligible.filter { $0.studyID == study }
            columns {
                scanPicker(true, draft, choices, board)
            } sourceEcho: {
                echoPicker(true, draft, choices, board)
            } target: {
                scanPicker(false, draft, choices, board)
            } targetEcho: {
                echoPicker(false, draft, choices, board)
            } actions: {
                Button("Save") { save(draft, board) }.buttonStyle(.borderedProminent)
                    .disabled((draft.sources == pair.sources && draft.target == pair.target) ||
                              board.validation(pair, sources: draft.sources, target: draft.target) != nil)
            }.frame(height: 33).background(Color.accentColor.opacity(0.06))
        } else {
            let pending = board.entries.first { $0.id == pair.id.owner }?.awaitingRoles == true
            columns(directionIcon: pending ? "link" : pair.sources.contains(pair.target) ? "arrow.left.and.right" : "arrow.right") {
                scanText(pair.sources, board)
            } sourceEcho: {
                Text(board.echoLabel(pair.sources)).lineLimit(1).help(board.echoLabel(pair.sources))
            } target: {
                scanText([pair.target], board)
            } targetEcho: {
                Text(board.echoLabel([pair.target]))
            } actions: {
                HStack(spacing: 6) {
                    Text(pair.id.owner.scope).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    Button {
                        editing = Draft(pair: pair, sources: pair.sources, target: pair.target)
                    } label: { Image(systemName: "pencil") }
                        .accessibilityLabel("Edit pairing for " + board.scanLabel([pair.target]) + ", echo " + board.echoLabel([pair.target]))
                        .help("Edit this pairing").disabled(editing != nil)
                }
            }.frame(height: 33)
        }
    }

    private func scanText(_ ids: [String], _ board: AssociationPairings) -> some View {
        Text(board.scanLabel(ids)).lineLimit(1)
            .help(ids.map { board.series[$0]?.name ?? "Missing scan" }.joined(separator: "\n"))
    }

    private func editControls(_ draft: Draft, _ board: AssociationPairings) -> some View {
        HStack {
            Text(board.validation(draft.pair, sources: draft.sources, target: draft.target) ?? "Applies to this import.")
                .font(.callout).foregroundStyle(.secondary)
            Spacer()
            if case .edited(let id) = draft.pair.id.owner {
                let owner = store.workspace.associationPairEdits?.first { $0.id == id }?.owner
                Button(owner?.scope == "Automatic" ? "Restore automatic" : "Restore original") {
                    var restored = false
                    store.changeAssociations("Restore Pairing") { restored = store.restorePair(id) }
                    if restored {
                        editing = nil
                        store.refresh()
                    }
                }
            }
            Button("Cancel") { editing = nil }.keyboardShortcut(.cancelAction)
        }.frame(height: 36)
    }

    private func save(_ draft: Draft, _ board: AssociationPairings) {
        guard board.validation(draft.pair, sources: draft.sources, target: draft.target) == nil else { return }
        store.changeAssociations("Edit Pairing") { reveal = store.workspace.savePair(draft.pair, sources: draft.sources, target: draft.target) }
        if let scan = board.series[draft.target] {
            collapsed.remove(.init(study: scan.studyID, acquisition: scan.acquisitionID))
        }
        editing = nil
        store.refresh()
    }

    private func scanPicker(_ source: Bool, _ draft: Draft, _ choices: [DICOMSeries], _ board: AssociationPairings) -> some View {
        let ids = source ? draft.sources : [draft.target]
        let families = Dictionary(grouping: choices, by: \.acquisitionID)
        let options = families.compactMap { key, members -> PairingOption? in
            guard let first = members.first else { return nil }
            let run = AssociationPairings.runNumber(board.records[first.id]).map { " · Run " + $0 } ?? ""
            return PairingOption(id: key, label: board.scanLabel([first.id]) + run)
        }.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        return PairingChooser(title: source ? "Correction source" : "Target scan", value: board.scanLabel(ids), options: options) { key in
            guard let members = families[key] else { return }
            let desired = Set(ids.map { board.echo($0) })
            let matches = members.filter { desired.contains(board.echo($0.id)) }
            let selected = matches.isEmpty ? [members[0]] : matches
            if source { editing?.sources = (ids.count > 1 ? selected.map(\.id) : [selected[0].id]).sorted() }
            else { editing?.target = selected[0].id }
        }
    }

    private func echoPicker(_ source: Bool, _ draft: Draft, _ choices: [DICOMSeries], _ board: AssociationPairings) -> some View {
        let ids = source ? draft.sources : [draft.target]
        let families = Set(ids.compactMap { board.series[$0]?.acquisitionID })
        let members = choices.filter { families.contains($0.acquisitionID) }.sorted {
            (board.echo($0.id) ?? 0, $0.id) < (board.echo($1.id) ?? 0, $1.id)
        }
        let counts = Dictionary(grouping: members, by: { board.echo($0.id) })
        var options = members.map { row in
            let echo = board.echo(row.id)
            var label = echo.map { "Echo \($0)" } ?? "Single image"
            if (counts[echo]?.count ?? 0) > 1 { label += " · " + (board.records[row.id]?.preview.nonEmptyFilename ?? row.name) }
            return PairingOption(id: row.id, label: label)
        }
        let all = source && members.count > 1
        if all { options.insert(.init(id: "", label: "All \(members.count) source images"), at: 0) }
        let value = board.echoLabel(ids)
        return PairingChooser(title: source ? "Source echo" : "Target echo", value: value == "—" ? "Single image" : value, options: options) { id in
            if source { editing?.sources = id.isEmpty ? members.map(\.id).sorted() : [id] }
            else { editing?.target = id }
        }
    }
}

private extension String {
    var nonEmptyFilename: String? { isEmpty ? nil : (self as NSString).lastPathComponent }
}

private struct PairingOption: Identifiable {
    let id: String
    let label: String
}

private struct PairingChooser: View {
    let title: String
    let value: String
    let options: [PairingOption]
    let choose: (String) -> Void
    @State private var showing = false
    @State private var query = ""
    @State private var page = 0
    private let count = 6

    var body: some View {
        Button {
            query = ""
            page = 0
            showing = true
        } label: {
            HStack { Text(value).lineLimit(1); Spacer(minLength: 0); Image(systemName: "chevron.up.chevron.down").font(.caption2) }
        }
        .accessibilityLabel(title).accessibilityValue(value).help(title + " · " + value)
        .popover(isPresented: $showing) {
            let filtered = options.filter { query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) }
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                if options.count > count {
                    TextField("Find a scan", text: $query).onChange(of: query) { _, _ in page = 0 }
                }
                ForEach(Array(filtered.dropFirst(page * count).prefix(count))) { option in
                    Button { choose(option.id); showing = false } label: {
                        Text(option.label).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    }.help(option.label)
                }
                if filtered.isEmpty { Text("No matching scans").foregroundStyle(.secondary) }
                if filtered.count > count {
                    HStack {
                        Button("Previous") { page -= 1 }.disabled(page == 0)
                        Spacer()
                        Button("Next") { page += 1 }.disabled((page + 1) * count >= filtered.count)
                    }
                }
            }.padding(12).frame(width: 330)
        }
    }
}
