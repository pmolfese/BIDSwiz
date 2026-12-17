// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI
import UniformTypeIdentifiers
import AppKit

struct BatchView: View {
    @ObservedObject var queue: BatchQueue
    @State private var dropTargeted = false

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
                    Button("Choose files or folders…") {
                        choose(files: true, directories: true, multiple: true, selected: queue.addInputs)
                    }
                }
                .padding(14)
                .background(Color.accentColor.opacity(dropTargeted ? 0.14 : 0.04), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(dropTargeted ? 1 : 0.55),
                                                                         style: StrokeStyle(lineWidth: 1.5, dash: [6])))
                .contentShape(Rectangle())
                .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                    guard !queue.running else { return false }
                    return DropCollector.load(providers, completion: queue.addInputs)
                }
                Text("Enter a unique participant/session pair for each row. Unmatched scans are skipped.").font(.caption)
                ScrollView {
                    VStack(alignment: .leading) {
                        ForEach($queue.rows) { $row in
                            VStack(alignment: .leading) {
                                HStack {
                                    Text(row.input.lastPathComponent).lineLimit(1).help(row.input.path)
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
        .alert("Batch conversion", isPresented: Binding(get: { queue.error != nil }, set: { if !$0 { queue.error = nil } })) {
            Button("OK") { queue.error = nil }
        } message: { Text(queue.error ?? "") }
    }

    private func choose(files: Bool, directories: Bool, multiple: Bool = false, selected: ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = directories; panel.canChooseFiles = files
        panel.allowsMultipleSelection = multiple
        if !directories { panel.allowedContentTypes = [.json] }
        if panel.runModal() == .OK { selected(panel.urls) }
    }
}
