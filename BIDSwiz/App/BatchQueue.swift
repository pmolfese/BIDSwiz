// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Combine

@MainActor final class BatchQueue: ObservableObject {
    static let shared = BatchQueue()
    enum Source {
        case local(URL)
        case downloaded(XNATDownloadedSession)
        case remote(any RemoteStudy)
    }
    struct Row: Identifiable {
        let id = UUID()
        let source: Source
        var input: URL? {
            if case .local(let url) = source { return url }
            return nil
        }
        var title: String {
            switch source {
            case .local(let url): return url.lastPathComponent
            case .downloaded(let session): return session.label
            case .remote(let study): return study.title
            }
        }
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
    private var worker: Task<(EngineResponse, DownloadExport?), Error>?
    private var stopRequested = false

    func addInputs(_ urls: [URL]) {
        guard !running else { return }
        var queued = Set(rows.compactMap { $0.input?.standardizedFileURL.path })
        for url in urls where url.isFileURL {
            if queued.insert(url.standardizedFileURL.path).inserted {
                rows.append(Row(source: .local(url)))
            }
        }
    }

    func addDownloaded(_ sessions: [XNATDownloadedSession]) {
        guard !running else { error = "Finish the current batch before adding sessions."; return }
        var queued = Set(rows.compactMap { row -> String? in
            if case .downloaded(let session) = row.source { return session.importID }
            return nil
        })
        for session in sessions where session.ready {
            if queued.insert(session.importID).inserted { rows.append(Row(source: .downloaded(session))) }
        }
    }

    func addStudies(_ studies: [any RemoteStudy]) {
        guard !running else { error = "Finish the current batch before adding studies."; return }
        var queued = Set(rows.compactMap { row -> String? in
            if case .remote(let study) = row.source { return study.sourceID }
            return nil
        })
        var skipped = 0
        for study in studies {
            if queued.insert(study.sourceID).inserted { rows.append(Row(source: .remote(study))) }
            else { skipped += 1 }
        }
        if skipped > 0 { error = "Skipped \(skipped) sessions already in this queue." }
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
            let defaceT1w = UserDefaults.standard.bool(forKey: Defacer.preferenceKey)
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
                            let progress = NativeProgress { update in Task { @MainActor in
                                if self.running && self.rows.indices.contains(i) && self.rows[i].result == "Processing…" { self.progress = update }
                            } }
                            let input: URL
                            var staging: RemoteStaging?
                            var saved: DownloadExport?
                            defer { staging?.remove() }
                            switch row.source {
                            case .local(let url): input = url
                            case .downloaded(let session):
                                let source = RemoteStaging(cache: cache.directory)
                                staging = source
                                input = source.input
                                try session.stage(into: input, progress: progress)
                                saved = session.export
                            case .remote(let study):
                                let source = RemoteStaging(cache: cache.directory)
                                staging = source
                                input = source.input
                                saved = try await study.download(into: input, progress: progress)
                                try Task.checkCancellation()
                            }
                            let response = try NativeBatch.convert(input: input, participant: row.participant, session: row.session,
                                output: output, config: config, version: version, gePhysioOffset: geOffset, converter: converter.path,
                                cache: cache.directory, defaceT1w: defaceT1w, progress: progress)
                            return (response, saved)
                        }
                        worker = work
                        let (response, saved) = try await work.value
                        saved?.record()
                        rows[i].result = response.message ?? "Exported"
                        rows[i].complete = true
                    } catch XNATError.signIn {
                        rows[i].result = "Paused. Sign in again in Settings → Plug-ins, then run the batch to resume."
                        break
                    } catch { rows[i].result = error is CancellationError ? "Stopped" : error.localizedDescription }
                    progress = nil
                }
            }
        } catch { self.error = error.localizedDescription }
    }
}
