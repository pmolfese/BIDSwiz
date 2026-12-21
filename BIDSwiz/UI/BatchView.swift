// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI
import UniformTypeIdentifiers
import AppKit

struct BatchView: View {
    @AppStorage(Defacer.preferenceKey) private var defaceT1w = false
    @ObservedObject var queue: BatchQueue
    @Environment(\.openWindow) private var openWindow
    @State private var dropTargeted = false
    @State private var source: SourcePlugin?
    @State private var catalog: URL?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack { Button("Choose configuration…") { choose(files: true, directories: false) { queue.protocolURL = $0.first } }
                    Text(queue.protocolURL?.lastPathComponent ?? "Saved BIDSwiz protocol") }
                HStack { Button("Choose output folder…") { choose(files: false, directories: true) { queue.output = $0.first } }
                    Text(queue.output?.path ?? "BIDS dataset").lineLimit(1).truncationMode(.middle) }
                HStack(spacing: 12) {
                    Image(systemName: "tray.and.arrow.down").font(.title).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Drop study files or folders here").font(.headline)
                        Text("Each item adds one study row.").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    ForEach(SourcePlugin.bundled) { plugin in
                        Button("Add from \(plugin.name)…") { catalog = nil; source = plugin }
                    }
                    Button("Choose files or folders…") {
                        choose(files: true, directories: true, multiple: true, selected: addInputs)
                    }
                }
                .padding(14)
                .background(Color.accentColor.opacity(dropTargeted ? 0.14 : 0.04), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(dropTargeted ? 1 : 0.55),
                                                                         style: StrokeStyle(lineWidth: 1.5, dash: [6])))
                .contentShape(Rectangle())
                .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                    guard !queue.running else { return false }
                    return DropCollector.load(providers, completion: addInputs)
                }
                if defaceT1w && !queue.running {
                    Label("Defacer will process T1w images. Review the PNGs and keep sourcedata/pre-deface/ private.", systemImage: "lock.fill").font(.callout)
                }
                Text("Enter a unique participant/session pair for each row. Unmatched scans are skipped.").font(.caption)
                ScrollView {
                    VStack(alignment: .leading) {
                        ForEach($queue.rows) { $row in
                            VStack(alignment: .leading) {
                                HStack {
                                    Text(row.title).lineLimit(1).help(row.input?.path ?? row.title)
                                    Spacer()
                                    Text("sub-"); TextField("Participant", text: $row.participant).frame(width: 90).disabled(row.complete)
                                    Text("ses-"); TextField("Optional", text: $row.session).frame(width: 90).disabled(row.complete)
                                    Button { let id = row.id; queue.rows.removeAll { $0.id == id } } label: { Image(systemName: "minus.circle") }
                                }
                                if !row.result.isEmpty { Text(row.result).font(.caption).textSelection(.enabled) }
                            }.padding(.vertical, 4)
                        }
                    }
                }
                Divider()
            }.disabled(queue.running)
            .padding([.horizontal, .top], 20)
            HStack {
                if let update = queue.progress { JobProgressView(progress: update, fallback: "Batch conversion") }
                Spacer()
                if queue.running { Button("Stop batch") { queue.stop() } }
                else { Button("Run batch") { queue.run() }.disabled(!queue.ready).buttonStyle(.borderedProminent) }
            }.padding(16)
        }
        .sheet(item: $source) { plugin in
            VStack {
                HStack {
                    Text("Add from \(plugin.name)").font(.title2.bold())
                    Spacer()
                    Button("Cancel") { source = nil }.keyboardShortcut(.cancelAction)
                }
                plugin.browser(SourceActions(catalog: catalog, closeCatalog: { catalog = nil }, review: nil,
                    addToBatch: { queue.addStudies($0); source = nil }, downloaded: { folder in
                        source = nil
                        openWindow(id: "main", value: folder)
                    }))
            }.padding(22).frame(width: 880, height: 555)
        }
        .alert("Batch conversion", isPresented: Binding(get: { queue.error != nil }, set: { if !$0 { queue.error = nil } })) {
            Button("OK") { queue.error = nil }
        } message: { Text(queue.error ?? "") }
    }

    private func addInputs(_ urls: [URL]) {
        if let (plugin, url) = SourcePlugin.catalog(in: urls) {
            guard urls.count == 1 else { queue.error = "Open a single catalog separately from local studies."; return }
            catalog = url
            source = plugin
        } else { queue.addInputs(urls) }
    }

    private func choose(files: Bool, directories: Bool, multiple: Bool = false, selected: ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = directories; panel.canChooseFiles = files
        panel.allowsMultipleSelection = multiple
        if !directories { panel.allowedContentTypes = [.json] }
        if panel.runModal() == .OK { selected(panel.urls) }
    }
}
