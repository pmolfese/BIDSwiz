//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import SwiftUI
import Combine
import AppKit
import UniformTypeIdentifiers
import Darwin

final class ImportCache {
    let directory: URL
    private let terminationObserver: NSObjectProtocol

    init(session: NativeCacheSession) throws {
        try session.acquire()
        let url = session.root.appendingPathComponent(UUID().uuidString)
        directory = url
        terminationObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                                     object: nil, queue: nil) { _ in
            NativeTemporaryFiles.releaseImport(url)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(terminationObserver)
        NativeTemporaryFiles.releaseImport(directory)
    }
}

@MainActor final class RecentProtocols: ObservableObject {
    static let shared = RecentProtocols()
    private let defaults: UserDefaults
    @Published private(set) var paths: [String] {
        didSet { defaults.set(paths, forKey: "configurations") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        paths = defaults.stringArray(forKey: "configurations") ?? []
    }

    func remember(_ url: URL) {
        paths = [url.path] + paths.filter { $0 != url.path }.prefix(11)
    }

    func remove(_ path: String) {
        paths.removeAll { $0 == path }
    }

    func pruneMissing() async {
        let candidates = paths
        let missing = await Task.detached(priority: .utility) {
            Set(candidates.filter { path in
                guard access(path, F_OK) != 0, errno == ENOENT else { return false }
                let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
                return access(folder.path, X_OK) == 0
            })
        }.value
        guard !Task.isCancelled, paths == candidates, !missing.isEmpty else { return }
        paths.removeAll { missing.contains($0) }
    }
}

@MainActor final class AppStore: ObservableObject {
    weak var associationUndoManager: UndoManager?
    var associationRevision = 0
    @Published var workspace = ImportWorkspace()
    @Published var config = ProtocolConfiguration()
    @Published var assessments: [SeriesAssessment] = []
    @Published var selectedSeriesIDs: Set<String> = []
    @Published var previewIDs: Set<String> = []
    var selectedSeriesID: String? { selectedSeriesIDs.count == 1 ? selectedSeriesIDs.first : nil }
    @Published var reviewNavigation: ReviewNavigation?
    @Published var page = "Import"
    @Published var sourceID = SourcePlugin.localID
    @Published var catalogURL: URL?
    @Published var downloadedSelection: URL?

    func showDownloaded(_ folder: URL) {
        UserDefaults.standard.set(folder.deletingLastPathComponent().path, forKey: XNATDownloads.folderKey)
        downloadedSelection = folder
        sourceID = SourcePlugin.downloadedID
        page = "Import"
    }

    private var importedDownload: DownloadExport?
    private var download: Task<(EngineResponse, DownloadExport?), Error>?
    var canCancelDownload: Bool { download != nil }
    func cancelDownload() { download?.cancel() }
    @Published private(set) var physiologyRequested = false

    func revealPhysiology() {
        physiologyRequested = true
        page = "Physiology"
    }
    private var importCache: ImportCache?
    var importDirectory: URL? { importCache?.directory }

    private var activeJobID: UUID?
    @Published var busy = false
    @Published var activity = ""
    @Published var progress: JobProgress?
    @Published var error: String?
    @Published var message: String?
    @Published var dirty = false
    @Published var configurationURL = ""
    @Published var showSettings = false
    @Published var showImportWarnings = false
    @Published var importWarnings: [String] = []
    @Published var conversionReport: String?
    @Published var defacerPreviews: [URL] = []
    var converterLocation: NativeConverterLocation { .resolve(override: UserDefaults.standard.string(forKey: NativeConverterLocation.preferenceKey) ?? "") }
    var converterUnavailable: Bool { !converterLocation.isAvailable }

    @discardableResult
    func restorePair(_ id: String) -> Bool {
        guard let edit = workspace.associationPairEdits?.first(where: { $0.id == id }) else { return false }
        var restored = workspace
        restored.associationPairEdits?.removeAll { $0.id == id }
        // Another row may have been moved into the original pairing since this edit.
        let board = AssociationPairings(restored, config, assessments)
        let pairs = board.runs.flatMap(\.pairs)
        if let original = pairs.first(where: {
            $0.id.owner == edit.owner && $0.id.group == edit.originalGroupID && $0.target == edit.originalTargetID
        }), pairs.contains(where: { $0.id != original.id && $0.target == original.target && $0.sources == original.sources }) {
            error = "Another association already uses the original pairing. Edit that row before restoring this one."
            return false
        }
        workspace = restored
        return true
    }

    func removeAssociation(_ entry: AssociationEntry) {
        var dismissed = workspace.dismissedAutomaticAssociationIDs ?? []
        switch entry.id {
        case .edited(let id):
            restorePair(id)
            return
        case .automatic(let id):
            dismissed.insert(id)
            workspace.dismissedAutomaticAssociationIDs = dismissed
            return
        case .recipe(let id):
            config.associationRules.removeAll { $0.id == id }
            dirty = true
        case .current(let id):
            workspace.associations.removeAll { $0.id == id }
        }
        // Removing a manual link can make the identical automatic pair eligible again.
        var automaticWorkspace = workspace
        automaticWorkspace.autoAssociateBlips = true
        for candidate in NativeConversion.associationEntries(automaticWorkspace, config, assessments) {
            guard case .automatic(let id) = candidate.id else { continue }
            let removed = Set(entry.groups.filter { Set($0.sourceIDs) == candidate.sourceIDs }.flatMap(\.targetIDs))
                .intersection(candidate.targetIDs)
            if !removed.isEmpty && removed == candidate.targetIDs { dismissed.insert(id) }
            else if !removed.isEmpty {
                var hidden = workspace.dismissedAutomaticTargets ?? [:]
                hidden[id, default: []].formUnion(removed)
                workspace.dismissedAutomaticTargets = hidden
            }
        }
        workspace.dismissedAutomaticAssociationIDs = dismissed
    }

    var selectedSeries: DICOMSeries? { workspace.series.first { $0.id == selectedSeriesID } }
    var selectedAssessment: SeriesAssessment? { assessments.first { $0.id == selectedSeriesID } }
    var includedCount: Int { assessments.filter { $0.status == "Included" }.count }
    var excludedCount: Int { assessments.filter { $0.status == "Excluded" }.count }
    var reviewCount: Int { assessments.filter { $0.status == "Needs review" }.count }
    var canConvert: Bool {
        !busy && includedCount > 0 && reviewCount == 0 && !workspace.outputDirectory.isEmpty &&
            NativeConversion.studyLabelIssues(workspace, assessments).isEmpty &&
            NativePhysiology.issue(workspace, assessments, config.enabledPhysiologyTiming) == nil
    }

    private var pendingLabelRefresh: Task<Void, Never>?
    func editStudyLabel(_ index: Int, _ field: WritableKeyPath<StudyAssignment, String>, _ value: String) {
        workspace.studies[index][keyPath: field] = value
        workspace.studies[index].labelsEdited = true
        pendingLabelRefresh?.cancel()
        pendingLabelRefresh = Task {
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            assessments = NativeRules.assess(workspace, config)
        }
    }

    func perform(_ command: String, title: String, extra: [String: Any] = [:],
                 remote: (any RemoteStudy)? = nil, downloaded: DownloadExport? = nil, completion: @escaping (EngineResponse) -> Void) {
        let jobs = AppJobs.shared
        guard !busy, !jobs.quitting else { return }
        do {
            var payload = extra
            payload["workspace"] = try Engine.object(workspace)
            payload["config"] = try Engine.object(config)
            let data = try Engine.request(command, values: payload)
            let jobID = UUID(); activeJobID = jobID
            busy = true; activity = title; progress = nil
            let staging = remote == nil ? nil : (extra["cacheDirectory"] as? String).map { RemoteStaging(cache: URL(fileURLWithPath: $0)) }
            let work = Task.detached(priority: .userInitiated) {
                let report: (JobProgress) -> Void = { update in
                    Task { @MainActor in if self.activeJobID == jobID { self.progress = update } }
                }
                defer { staging?.remove() }
                var saved = downloaded
                if let remote, let staging {
                    saved = try await remote.download(into: staging.input, progress: NativeProgress(report))
                    try Task.checkCancellation()
                }
                return (try Engine.run(data, onProgress: report), saved)
            }
            if remote != nil { download = work }
            jobs.register(jobID) { if command == "index" { work.cancel() } }
            Task {
                defer { jobs.finished(jobID) }
                do {
                    let (response, saved) = try await work.value
                    if command == "index", response.workspace != nil { importedDownload = saved }
                    download = nil
                    activeJobID = nil; busy = false; progress = nil
                    completion(response)
                } catch {
                    download = nil
                    activeJobID = nil; busy = false; progress = nil
                    if !jobs.quitting && !work.isCancelled { self.error = error.localizedDescription }
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    func refresh(completion: (() -> Void)? = nil) {
        let revision = associationRevision
        perform("assess", title: "Checking rules…") { response in
            self.assessments = revision == self.associationRevision ? response.assessments ?? [] : NativeRules.assess(self.workspace, self.config)
            completion?()
        }
    }
    func includeSeries(_ id: String) {
        guard let index = workspace.series.firstIndex(where: { $0.id == id }) else { return }
        workspace.series[index].decision = "include"
        refresh {
            guard self.selectedSeriesID == id else { return }
            self.reviewNavigation = ReviewNavigation(seriesID: id, target: "next")
        }
    }
    func chooseInputs() {
        let panel = NSOpenPanel()
        panel.title = "Import DICOM folders, archives or an XNAT catalog"
        panel.canChooseDirectories = true; panel.canChooseFiles = true; panel.allowsMultipleSelection = true
        present(panel) { response in if response == .OK { self.importURLs(panel.urls) } }
    }
    func chooseRecordings() {
        let panel = NSOpenPanel()
        panel.title = "Add physiology or eye-tracking recordings"
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        present(panel) { response in if response == .OK { self.attachRecordings(panel.urls) } }
    }

    func attachRecordings(_ urls: [URL]) {
        guard !busy, !urls.isEmpty else { return }
        guard let cache = importDirectory else { error = "Import the corresponding DICOM study first."; return }
        perform("attachPhysio", title: "Adding recordings…", extra: ["paths": urls.map(\.path), "cacheDirectory": cache.path]) { response in
            if let workspace = response.workspace {
                self.workspace = workspace
                self.page = "Physiology"
                self.refresh()
            }
        }
    }

    func importURLs(_ urls: [URL]) {
        guard !urls.isEmpty, !busy else { return }
        if let (source, url) = SourcePlugin.catalog(in: urls) {
            guard urls.count == 1 else { error = "Open one catalog at a time, separately from local scans."; return }
            catalogURL = url
            sourceID = source.id
            page = "Import"
            return
        }
        if urls.allSatisfy({ NativePhysiology.isWaveform($0) || NativePhysiology.isTable($0) ||
            $0.lastPathComponent.hasSuffix("_physio.json") || $0.lastPathComponent.lowercased() == "supplementary" ||
            ["edf", "asc", "1d", "tsv"].contains($0.pathExtension.lowercased()) }) {
            attachRecordings(urls)
            return
        }
        if sourceID != SourcePlugin.localID && page == "Import" {
            let alert = NSAlert()
            alert.messageText = "Switch to Local files?"
            alert.informativeText = "Import the dropped scans instead of downloading from the server."
            alert.addButton(withTitle: "Use local files"); alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        startImport(urls, remote: nil)
    }

    func startImport(_ urls: [URL], remote: (any RemoteStudy)?, downloaded: DownloadExport? = nil, onSuccess: (() -> Void)? = nil) {
        guard !busy else { return }
        if remote != nil && converterUnavailable { error = "Choose dcm2niix in Settings before downloading."; return }
        if !workspace.series.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Replace the current import?"
            alert.informativeText = "This clears series decisions, study assignments, and one-time associations. Your reusable configuration is retained."
            alert.addButton(withTitle: "Replace import"); alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let cache: ImportCache
        do { cache = try ImportCache(session: AppJobs.shared.cache) }
        catch { self.error = error.localizedDescription; return }
        if remote == nil { sourceID = SourcePlugin.localID }
        let paths = remote == nil ? urls.map(\.path) : [RemoteStaging(cache: cache.directory).input.path]
        perform("index", title: "Importing DICOM scans…", extra: ["paths": paths, "cacheDirectory": cache.directory.path,
                "dcm2niixPath": converterLocation.path,
                "outputDirectory": workspace.outputDirectory], remote: remote, downloaded: downloaded) { response in
            if var workspace = response.workspace {
                if remote != nil { workspace.inputPaths = [] }
                workspace.gePhysioOffset = self.workspace.gePhysioOffset
                workspace.bidsVersion = self.workspace.bidsVersion
                self.associationUndoManager?.removeAllActions(withTarget: self)
                self.importCache = cache
                self.physiologyRequested = false
                self.workspace = workspace
                self.selectedSeriesIDs = Set(workspace.series.prefix(1).map(\.id))
                self.conversionReport = nil
                self.defacerPreviews = []
                self.page = workspace.series.isEmpty ? "Import" : "Review series"
                if !workspace.series.isEmpty { onSuccess?() }
                self.refresh()
            }
        }
    }
    func updateSeries(_ id: String, _ update: (inout DICOMSeries) -> Void) {
        guard let index = workspace.series.firstIndex(where: { $0.id == id }) else { return }
        update(&workspace.series[index]); refresh()
    }
    var selectedFilenameFields: [String] {
        filenameFields(for: selectedSeriesIDs)
    }

    func filenameFields(for ids: Set<String>) -> [String] {
        let rows = assessments.filter { ids.contains($0.id) }
        guard !rows.isEmpty, rows.count == ids.count, let schema = workspace.filenameSchema else { return [] }
        let rules = rows.compactMap { $0.output.flatMap(schema.rule(for:)) }
        guard rules.count == rows.count else { return [] }
        return ["task", "acq", "dir", "part", "rec", "ce", "run"].filter { key in
            rules.allSatisfy { $0.entities[key] != nil }
        }
    }

    func setSelectedFilenameLabel(_ value: String?, for key: String) {
        guard !busy, selectedFilenameFields.contains(key) else { return }
        setFilenameLabel(value, for: key, seriesIDs: selectedSeriesIDs)
    }

    func setFilenameLabel(_ value: String?, for key: String, seriesIDs: Set<String>) {
        guard !busy, !seriesIDs.isEmpty else { return }
        if let value {
            guard NativeRules.validFilenameLabel(value, for: key) else { return }
        }
        for index in workspace.series.indices where seriesIDs.contains(workspace.series[index].id) {
            var labels = workspace.series[index].filenameLabels ?? [:]
            labels[key] = value
            workspace.series[index].filenameLabels = labels.isEmpty ? nil : labels
        }
        refresh()
    }
    func applyRule(_ rule: MappingRule) {
        var saved = rule
        if let index = config.rules.firstIndex(where: { $0.id == rule.id }) {
            let previous = config.rules[index]
            saved.exportIDLabel = previous.exportIDLabel ?? previous.name
            config.rules[index] = saved
        } else {
            saved.exportIDLabel = rule.exportIDLabel ?? rule.name
            config.rules.append(saved)
        }
        dirty = true; refresh()
    }
    func impact(_ rule: MappingRule) -> Int {
        workspace.series.filter { NativeRules.matches(rule, $0) }.count
    }
    func preview(_ rule: MappingRule) {
        let affected = Set(workspace.series.filter { series in
            NativeRules.matches(rule, series) && rule.blockedReasons.isEmpty &&
                (rule.action == "include" ? series.decision != "exclude" : series.decision != "include")
        }.map(\.id))
        if affected != previewIDs { previewIDs = affected }
    }
    func setDecision(_ decision: String, for seriesIDs: Set<String>) {
        guard !busy, !seriesIDs.isEmpty else { return }
        for index in workspace.series.indices where seriesIDs.contains(workspace.series[index].id) {
            workspace.series[index].decision = decision
        }
        refresh()
    }
    func newRule(for series: DICOMSeries?) -> MappingRule {
        var rule = MappingRule()
        if let series {
            let field = (series.headers["SeriesDescription"] ?? "").isEmpty ? "ProtocolName" : "SeriesDescription"
            rule.name = series.name
            rule.conditions = [MatchCondition(field: field, operation: "equals", value: series.headers[field] ?? series.name, caseSensitive: true)]
            rule.output = NativeRules.automaticAssignment(series)
            if let action = series.suggestion?.recommendedAction { rule.action = action }
        } else { rule.conditions = [MatchCondition()] }
        return rule
    }
    func chooseConfiguration() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json, .plainText]; panel.title = "Import BIDSwiz or dcm2bids JSON configuration"
        present(panel) { response in if response == .OK, let url = panel.url { self.loadConfiguration(url) } }
    }
    func loadConfiguration(_ url: URL) {
        guard allowDiscardConfig() else { return }
        do {
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
            perform("importConfig", title: "Importing configuration…", extra: ["data": object]) { response in
                guard let config = response.config else { return }
                self.associationUndoManager?.removeAllActions(withTarget: self)
                self.config = config; self.configurationURL = url.path
                self.dirty = !(response.notices ?? []).isEmpty
                self.importWarnings = response.notices ?? []
                self.showImportWarnings = !self.importWarnings.isEmpty
                RecentProtocols.shared.remember(url)
                if self.workspace.outputDirectory.isEmpty { self.workspace.outputDirectory = NSString(string: config.defaultOutputDirectory).expandingTildeInPath }
                self.refresh()
            }
        } catch { self.error = error.localizedDescription }
    }
    func allowDiscardConfig() -> Bool {
        guard dirty else { return true }
        let alert = NSAlert(); alert.messageText = "Discard unsaved configuration changes?"
        alert.informativeText = "Save the configuration first if you want to reuse these edits."
        alert.addButton(withTitle: "Discard changes"); alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
    func newConfiguration() {
        guard allowDiscardConfig() else { return }
        associationUndoManager?.removeAllActions(withTarget: self)
        config = ProtocolConfiguration(); configurationURL = ""; dirty = false; refresh()
    }
    func saveConfiguration(_ format: ConfigurationFormat) {
        let panel = NSSavePanel()
        if !configurationURL.isEmpty { panel.directoryURL = URL(fileURLWithPath: configurationURL).deletingLastPathComponent() }
        let options = ConfigurationSaveOptions(panel: panel, format: format, name: config.name)
        present(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                switch format {
                case .dcm2bids:
                    let external = try NativeDcm2BidsExport.make(self.config, workspace: self.workspace)
                    try ExternalCommand.dcm2bids.save(external.encoded(), to: url, companion: options.companion)
                case .heudiconv:
                    let heuristic = try NativeHeuDiConvExport.make(self.config, workspace: self.workspace)
                    try ExternalCommand.heudiconv.save(Data(heuristic.utf8), to: url, companion: options.companion)
                case .native:
                    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    try encoder.encode(self.config).write(to: url, options: .atomic)
                    self.configurationURL = url.path; self.dirty = false; RecentProtocols.shared.remember(url)
                }
            } catch { self.error = error.localizedDescription }
        }
    }
    func chooseOutput(useAsDefault: Bool = false) {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.title = "Choose BIDS output directory"
        present(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            self.workspace.outputDirectory = url.path
            if useAsDefault { self.config.defaultOutputDirectory = url.path; self.dirty = true }

            self.perform("suggest", title: "Suggesting unused participant labels…") { response in
                if let workspace = response.workspace { self.workspace = workspace }; self.refresh()
            }
        }
    }
    private func present(_ panel: NSSavePanel, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: completion) }
        else { panel.begin(completionHandler: completion) }
    }
    func convert() {
        var extra: [String: Any] = ["defaceT1w": UserDefaults.standard.bool(forKey: Defacer.preferenceKey)]
        extra["cacheDirectory"] = importDirectory?.path
        perform("convert", title: "Preparing BIDS output…", extra: extra) { response in
            self.importedDownload?.record()
            self.message = response.message; self.conversionReport = response.report
            self.defacerPreviews = response.defacerPreviews ?? []
            if let records = response.assessments { self.assessments = records }
        }
    }
}
