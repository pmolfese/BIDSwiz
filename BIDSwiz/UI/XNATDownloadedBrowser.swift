// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI

struct XNATDownloadedBrowser: View {
    @ObservedObject var store: AppStore
    @ObservedObject private var batch = BatchQueue.shared
    @Environment(\.openWindow) private var openWindow
    @AppStorage(XNATDownloads.folderKey) private var downloadFolder = ""
    @State private var sessions: [XNATDownloadedSession] = []
    @State private var selected = Set<String>()
    @State private var search = ""
    @State private var excluded: [String: Set<String>] = [:]
    @State private var expanded = Set<String>()
    @State private var refresh = UUID()
    @State private var loading = false
    @State private var skipped = 0
    @State private var error: String?
    @State private var trashSelection: [XNATDownloadedSession] = []
    @State private var movingToTrash = false
    @State private var trashError: String?

    private var folder: URL { XNATDownloads.directory(downloadFolder) }
    private var chosen: [XNATDownloadedSession] { sessions.filter { selected.contains($0.id) } }
    private var visible: [XNATDownloadedSession] {
        sessions.filter { search.isEmpty || [$0.label, $0.sessionID, $0.project].contains { $0.localizedCaseInsensitiveContains(search) } }
    }

    private var trashUnavailable: String? {
        if loading || movingToTrash || store.busy || batch.running { return "Wait for the current operation to finish." }
        if selected.isEmpty { return "Select one or more sessions." }
        if !selected.isSubset(of: Set(visible.map(\.id))) { return "Clear the search to review all selected sessions." }
        if batch.rows.contains(where: { row in
            if case .downloaded(let session) = row.source { return !row.complete && selected.contains(session.id) }
            return false
        }) { return "Remove selected sessions from the pending batch first." }
        return nil
    }

    private func includedScans(_ session: XNATDownloadedSession) -> Set<String> {
        Set(session.scans.map(\.archive)).subtracting(excluded[session.id] ?? [])
    }
    private func scanBinding(_ scan: XNATDownloadedSession.Scan, in session: XNATDownloadedSession) -> Binding<Bool> {
        Binding(get: { !(excluded[session.id] ?? []).contains(scan.archive) }, set: { include in
            if include { excluded[session.id, default: []].remove(scan.archive) }
            else { excluded[session.id, default: []].insert(scan.archive) }
        })
    }
    private func importSelection() throws -> [XNATDownloadedSession] {
        try chosen.map { try $0.selectingArchives(includedScans($0)) }
    }

    private struct Row: Identifiable {
        let session: XNATDownloadedSession
        var scan: XNATDownloadedSession.Scan? = nil
        var id: String { session.id + (scan.map { "#" + $0.archive } ?? "") }
    }
    private var rows: [Row] {
        visible.flatMap { session in
            [Row(session: session)] + (expanded.contains(session.id)
                ? session.scans.map { Row(session: session, scan: $0) } : [])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Open saved sessions in Review or add them to Batch.").foregroundStyle(.secondary)
            HStack {
                Image(systemName: "folder")
                Text(folder.path).lineLimit(1).truncationMode(.middle).help(folder.path).textSelection(.enabled)
                Spacer()
                Button("Choose folder…", action: chooseFolder)
                Button("Refresh") { refresh = UUID() }.disabled(loading)
            }.font(.callout)
            HStack {
                TextField("Find session or project", text: $search).textFieldStyle(.roundedBorder)
                if loading || movingToTrash { ProgressView().controlSize(.small) }
            }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if skipped > 0 {
                Text("Skipped \(skipped) unreadable or unsupported download entries. Check their index files and folder permissions.")
                    .font(.callout).foregroundStyle(.orange)
            }
            HStack(alignment: .top, spacing: 18) {
                Table(rows, selection: Binding(get: { selected }, set: { ids in
                    selected = Set(ids.compactMap { id in rows.first { $0.id == id }?.session.id })
                })) {
                    TableColumn("Use") { row in
                        if let scan = row.scan {
                            Toggle("Include " + scan.label, isOn: scanBinding(scan, in: row.session))
                                .labelsHidden().toggleStyle(.checkbox)
                        } else {
                            Toggle("Include all scans in " + row.session.label, isOn: Binding(
                                get: { includedScans(row.session).count == row.session.scans.count },
                                set: { all in excluded[row.session.id] = all ? [] : Set(row.session.scans.map(\.archive)) }
                            )).labelsHidden().toggleStyle(.checkbox)
                                .help("Select or clear all scans in this session")
                        }
                    }.width(34)
                    TableColumn("Session / Scan") { row in
                        HStack {
                            if let scan = row.scan {
                                Label(scan.label, systemImage: "doc.zipper")
                                    .padding(.leading, 24).help(scan.label)
                            } else {
                                Button {
                                    if !expanded.insert(row.session.id).inserted { expanded.remove(row.session.id) }
                                } label: {
                                    Image(systemName: expanded.contains(row.session.id) ? "chevron.down" : "chevron.right")
                                }.buttonStyle(.plain)
                                    .accessibilityLabel("Show or hide scans for " + row.session.label)
                                VStack(alignment: .leading) {
                                    Text(row.session.label).help(row.session.label)
                                    Text(row.session.sessionID).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }.lineLimit(1)
                    }.width(min: 145, ideal: 320)
                    TableColumn("Converted") { row in
                        if row.scan == nil {
                            switch row.session.export?.status() {
                            case .converted:
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                    .accessibilityLabel("Converted to BIDS")
                                    .help("BIDS export succeeded with all scans selected. The export may exclude individual series.")
                            case .partial:
                                Text("Partial").foregroundStyle(.secondary)
                                    .help("BIDS export succeeded with only some scans selected.")
                            case nil:
                                Text("—").foregroundStyle(.secondary).accessibilityLabel("No recorded BIDS export")
                            }
                        }
                    }.width(68)
                    TableColumn("Project / Type") { row in
                        Text(row.scan.map { $0.type ?? "" } ?? row.session.project)
                    }.width(min: 85, ideal: 110)
                    TableColumn("Scans") { row in
                        if row.scan == nil { Text("\(includedScans(row.session).count)/\(row.session.scans.count)") }
                    }.width(40)
                    TableColumn("Size") { row in
                        if row.scan == nil { Text(ByteCountFormatter.string(fromByteCount: row.session.bytes, countStyle: .file)) }
                    }.width(62)
                    TableColumn("Downloaded") { row in
                        if row.scan == nil { Text(row.session.downloaded, format: .dateTime.month(.abbreviated).day().year()) }
                    }.width(88)
                    TableColumn("Status / Quality") { row in
                        if let scan = row.scan { Text(scan.quality ?? "") }
                        else {
                            Text(row.session.ready ? "Ready" : "Missing files")
                                .foregroundStyle(row.session.ready ? Color.green : Color.orange)
                        }
                    }.width(98)
                }
                .overlay {
                    if visible.isEmpty && !loading {
                        ContentUnavailableView(search.isEmpty ? "No downloaded sessions" : "No matching sessions",
                                               systemImage: "arrow.down.circle",
                                               description: Text(search.isEmpty
                                                   ? "Download from XNAT into this folder, or choose the folder containing your BIDSwiz downloads."
                                                   : "Try another session or project name."))
                    }
                }
                if chosen.count == 1, let session = chosen.first { inspector(session).frame(width: 225) }
            }
            HStack {
                Text("\(visible.count) shown · \(selected.count) selected").foregroundStyle(.secondary)
                if !selected.isEmpty { Button("Clear") { selected.removeAll() } }
                Button(role: .destructive) {
                    trashSelection = chosen
                } label: {
                    Label("Move to Trash…", systemImage: "trash")
                }
                .disabled(trashUnavailable != nil)
                .help(trashUnavailable ?? "Move the selected sessions and all their scans to the Trash.")
                .confirmationDialog(trashTitle, isPresented: Binding(
                    get: { !trashSelection.isEmpty }, set: { if !$0 { trashSelection = [] } }
                ), titleVisibility: .visible, presenting: trashSelection) { selection in
                    Button("Move to Trash", role: .destructive) { moveToTrash(selection) }
                    Button("Cancel", role: .cancel) {}
                } message: { selection in
                    Text(trashMessage(selection))
                }
                Spacer()
                Button("Add to Batch") {
                    do {
                        let selection = try importSelection()
                        batch.addDownloaded(selection)
                        openWindow(id: "batch")
                    } catch { self.error = error.localizedDescription; refresh = UUID() }
                }.disabled(loading || batch.running || chosen.isEmpty || chosen.contains { includedScans($0).isEmpty })
                Button("Open in Review", action: review)
                    .buttonStyle(.borderedProminent)
                    .disabled(loading || store.busy || chosen.count != 1 || chosen.first.map { includedScans($0).isEmpty } != false)
            }
            Text("Scan checkboxes apply to Review and Batch. Move to Trash includes every scan in each selected session.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .disabled(movingToTrash)
        .alert("Couldn’t move all selected downloads to the Trash", isPresented: Binding(
            get: { trashError != nil }, set: { if !$0 { trashError = nil } }
        )) { Button("OK") { trashError = nil } } message: { Text(trashError ?? "") }
        .onReceive(NotificationCenter.default.publisher(for: DownloadExport.changed)) { _ in refresh = UUID() }
        .task(id: folder.path + refresh.uuidString) { await load() }
        .onChange(of: store.downloadedSelection) { _, value in
            if value != nil { refresh = UUID() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh = UUID()
        }
    }

    private var trashTitle: String {
        if trashSelection.count == 1, let session = trashSelection.first { return "Move “\(session.label)” to the Trash?" }
        return "Move \(trashSelection.count) downloaded sessions to the Trash?"
    }

    private func trashMessage(_ selection: [XNATDownloadedSession]) -> String {
        let bytes = selection.reduce(Int64(0)) { min($0, Int64.max - $1.bytes) + $1.bytes }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        var message = "This moves all downloaded scans (\(size)), including unchecked scans. BIDS output is kept."
        if selection.contains(where: { $0.export?.status() != .converted }) {
            message += "\n\nAt least one session has no recorded BIDS export with all scans selected."
        }
        return message
    }

    private func moveToTrash(_ selection: [XNATDownloadedSession]) {
        guard trashUnavailable == nil, selected == Set(selection.map(\.id)) else {
            trashError = trashUnavailable ?? "The selection changed. Review the selected sessions and try again."
            return
        }
        movingToTrash = true
        let directory = folder
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try XNATDownloadedSessions.moveToTrash(selection, in: directory)
                }.value
            } catch { trashError = error.localizedDescription }
            movingToTrash = false
            NotificationCenter.default.post(name: DownloadExport.changed, object: nil)
        }
    }

    private func inspector(_ session: XNATDownloadedSession) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(session.label).font(.title2.bold()).textSelection(.enabled)
            Text("\(includedScans(session).count) of \(session.scans.count) scans included").foregroundStyle(.secondary)
            if session.missing > 0 {
                Text("\(session.missing) ZIP file(s) missing or empty. Restore the files and refresh before importing.")
                    .foregroundStyle(.orange)
            }
            if session.scans.allSatisfy({ $0.description == nil && $0.type == nil }) {
                Text("Scan descriptions were not saved with this download.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Text("Scans").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(session.scans.enumerated()), id: \.offset) { _, scan in
                        VStack(alignment: .leading, spacing: 4) {
                            Toggle(scan.label, isOn: scanBinding(scan, in: session)).toggleStyle(.checkbox).font(.callout)
                            if let quality = scan.quality, !quality.isEmpty {
                                Text("Quality: " + quality).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([session.folder]) }
        }.padding(.vertical, 6)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose the XNAT download folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        if panel.runModal() == .OK, let url = panel.url {
            downloadFolder = url.path
            selected.removeAll()
            excluded.removeAll()
            refresh = UUID()
        }
    }

    private func review() {
        guard chosen.count == 1, let session = chosen.first else { return }
        do {
            let subset = try session.selectingArchives(includedScans(session))
            store.startImport(try subset.archives(), remote: nil, downloaded: subset.export)
        }
        catch { self.error = error.localizedDescription; refresh = UUID() }
    }

    private func load() async {
        loading = true
        error = nil
        let directory = folder
        let task = Task.detached { try XNATDownloadedSessions.list(in: directory) }
        defer { if !Task.isCancelled { loading = false } }
        do {
            let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try Task.checkCancellation()
            sessions = result.sessions
            skipped = result.skipped
            if let download = store.downloadedSelection {
                selected = result.selection(in: download)
                for id in selected { excluded.removeValue(forKey: id) }
                search = ""
                store.downloadedSelection = nil
            } else {
                selected.formIntersection(Set(sessions.map(\.id)))
            }
        } catch {
            if !Task.isCancelled {
                sessions = []; selected.removeAll(); skipped = 0
                self.error = error.localizedDescription
            }
        }
    }
}
