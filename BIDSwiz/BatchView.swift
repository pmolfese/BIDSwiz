// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI
import Combine
import UniformTypeIdentifiers
import AppKit

@MainActor final class BatchQueue: ObservableObject {
    struct Row: Identifiable {
        let id = UUID()
        let input: URL
        var participant = ""
        var session = ""
        var result = ""
        var complete = false
    }
    @Published var rows: [Row] = []
    @Published var protocolURL: URL?
    @Published var output: URL?
    @Published var running = false
    @Published var error: String?
    @Published var progress: JobProgress?
    private var worker: Task<EngineResponse, Error>?
    private var stopRequested = false

    var ready: Bool {
        let pending = rows.filter { !$0.complete }
        let keys = pending.map { [$0.participant, $0.session] }
        return !running && protocolURL != nil && output != nil && !pending.isEmpty && Set(keys).count == keys.count &&
            pending.allSatisfy { NativeRules.label($0.participant) && ($0.session.isEmpty || NativeRules.label($0.session)) }
    }

    func stop() { stopRequested = true; worker?.cancel() }
    func run() {
        let jobs = AppJobs.shared
        guard ready, !jobs.quitting, let protocolURL, let output else { return }
        do {
            let data = try Data(contentsOf: protocolURL)
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], object["schemaVersion"] as? Int == 1,
                  let config = try NativeConfiguration.load(data).config, config.rules.contains(where: { $0.action == "include" }),
                  config.rules.allSatisfy({ $0.blockedReasons.isEmpty }) else {
                throw Engine.engineError("Choose a saved BIDSwiz configuration with valid include rules.")
            }
            let converter = NativeConverterLocation.resolve(override: UserDefaults.standard.string(forKey: NativeConverterLocation.preferenceKey) ?? "")
            guard converter.isAvailable else { throw Engine.engineError("Choose dcm2niix in BIDSwiz Settings first.") }
            let version = UserDefaults.standard.string(forKey: NativeFilenameSchema.preferenceKey) ?? NativeFilenameSchema.defaultVersion
            let job = UUID()
            running = true; stopRequested = false
            jobs.register(job) { self.stop() }
            Task {
                defer { running = false; worker = nil; progress = nil; jobs.finished(job) }
                for i in rows.indices where !rows[i].complete {
                    if stopRequested { break }
                    let row = rows[i]
                    rows[i].result = "Processing…"
                    do {
                        let cache = try ImportCache(session: jobs.cache)
                        let work = Task.detached(priority: .userInitiated) {
                            try NativeBatch.convert(input: row.input, participant: row.participant, session: row.session,
                                output: output, config: config, version: version, converter: converter.path, cache: cache.directory,
                                progress: NativeProgress { update in Task { @MainActor in
                                    if self.running && self.rows.indices.contains(i) && self.rows[i].result == "Processing…" { self.progress = update }
                                } })
                        }
                        worker = work
                        let response = try await work.value
                        rows[i].result = response.message ?? "Exported"
                        rows[i].complete = true
                    } catch { rows[i].result = error is CancellationError ? "Stopped" : error.localizedDescription }
                    progress = nil
                }
            }
        } catch { self.error = error.localizedDescription }
    }
}

struct BatchView: View {
    @ObservedObject var queue: BatchQueue
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack { Button("Choose configuration…") { choose(false) { queue.protocolURL = $0.first } }
                    Text(queue.protocolURL?.lastPathComponent ?? "Saved BIDSwiz protocol") }
                HStack { Button("Choose output folder…") { choose(true) { queue.output = $0.first } }
                    Text(queue.output?.path ?? "BIDS dataset").lineLimit(1).truncationMode(.middle) }
                HStack {
                    Button("Add study folders…") { choose(true, multiple: true) { urls in
                        for url in urls where !queue.rows.contains(where: { $0.input == url }) { queue.rows.append(.init(input: url)) }
                    } }
                    Text("One study per folder. Enter a unique participant/session pair for each row. Unmatched scans are skipped.").font(.caption)
                }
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

    private func choose(_ folders: Bool, multiple: Bool = false, selected: ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folders; panel.canChooseFiles = !folders
        panel.allowsMultipleSelection = multiple
        if !folders { panel.allowedContentTypes = [.json] }
        if panel.runModal() == .OK { selected(panel.urls) }
    }
}
