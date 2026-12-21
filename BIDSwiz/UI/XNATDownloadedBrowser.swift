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
    @State private var refresh = UUID()
    @State private var loading = false
    @State private var skipped = 0
    @State private var error: String?

    private var folder: URL { XNATDownloads.directory(downloadFolder) }
    private var chosen: [XNATDownloadedSession] { sessions.filter { selected.contains($0.id) } }
    private var visible: [XNATDownloadedSession] {
        sessions.filter { search.isEmpty || [$0.label, $0.sessionID, $0.project].contains { $0.localizedCaseInsensitiveContains(search) } }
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
                if loading { ProgressView().controlSize(.small) }
            }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if skipped > 0 {
                Text("Skipped \(skipped) unreadable or unsupported download entries. Check their index files and folder permissions.")
                    .font(.callout).foregroundStyle(.orange)
            }
            HStack(alignment: .top, spacing: 18) {
                Table(visible, selection: $selected) {
                    TableColumn("Session") { row in
                        VStack(alignment: .leading) {
                            Text(row.label).lineLimit(1).help(row.label)
                            if !row.sessionID.isEmpty && row.sessionID != row.label {
                                Text(row.sessionID).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.width(min: 120, ideal: 190)
                    TableColumn("Project", value: \.project).width(min: 70, ideal: 100)
                    TableColumn("Scans") { Text($0.scans.count.formatted()) }.width(50)
                    TableColumn("Size") { Text(ByteCountFormatter.string(fromByteCount: $0.bytes, countStyle: .file)) }.width(75)
                    TableColumn("Downloaded") { Text($0.downloaded, style: .date) }.width(100)
                    TableColumn("Status") { row in
                        Text(row.ready ? "Ready" : "Missing files")
                            .foregroundStyle(row.ready ? Color.green : Color.orange)
                    }.width(90)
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
                Spacer()
                Button("Add to Batch") {
                    do {
                        for session in chosen { _ = try session.archives() }
                        batch.addDownloaded(chosen)
                        openWindow(id: "batch")
                    } catch { self.error = error.localizedDescription; refresh = UUID() }
                }.disabled(loading || batch.running || chosen.isEmpty || chosen.contains { !$0.ready })
                Button("Open in Review", action: review)
                    .buttonStyle(.borderedProminent)
                    .disabled(loading || store.busy || chosen.count != 1 || chosen.first?.ready != true)
            }
            Text("Original downloads stay in this folder. Select one session for Review; select multiple sessions for Batch.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task(id: folder.path + refresh.uuidString) { await load() }
        .onChange(of: store.downloadedSelection) { _, value in
            if value != nil { refresh = UUID() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh = UUID()
        }
    }

    private func inspector(_ session: XNATDownloadedSession) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(session.label).font(.title2.bold()).textSelection(.enabled)
            Text("\(session.scans.count) saved scans").foregroundStyle(.secondary)
            if session.missing > 0 {
                Text("\(session.missing) ZIP file(s) missing or empty. Restore the files and refresh before importing.")
                    .foregroundStyle(.orange)
            }
            Divider()
            Text("Scans").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(session.scans.enumerated()), id: \.offset) { _, scan in
                        Label("Scan " + scan.id, systemImage: "doc.zipper").font(.callout)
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
            refresh = UUID()
        }
    }

    private func review() {
        guard chosen.count == 1, let session = chosen.first else { return }
        do { store.startImport(try session.archives(), remote: nil) }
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
