// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Combine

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

    func addInputs(_ urls: [URL]) {
        guard !running else { return }
        var queued = Set(rows.map { $0.input.standardizedFileURL.path })
        for url in urls where url.isFileURL {
            if queued.insert(url.standardizedFileURL.path).inserted {
                rows.append(Row(input: url))
            }
        }
    }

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
            let geOffset = UserDefaults.standard.string(forKey: NativePhysiology.GEOffset.preferenceKey) ?? NativePhysiology.GEOffset.defaultText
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
                                output: output, config: config, version: version, gePhysioOffset: geOffset, converter: converter.path, cache: cache.directory,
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
