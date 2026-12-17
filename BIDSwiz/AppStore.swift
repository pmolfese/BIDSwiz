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

@MainActor final class ConfigurationFormatPicker: NSObject {
    let menu = NSPopUpButton()
    let note = NSTextField(wrappingLabelWithString: "")
    let script = NSButton(checkboxWithTitle: "Save a companion script", target: nil, action: nil)
    let language = NSPopUpButton()
    weak var panel: NSSavePanel?
    enum Format: Int { case native, dcm2bids, heudiconv }
    var format: Format { Format(rawValue: menu.indexOfSelectedItem) ?? .native }
    var companion: ExternalCommand.ScriptLanguage? {
        guard format != .native, script.state == .on else { return nil }
        return language.indexOfSelectedItem == 0 ? .python : .zsh
    }

    init(panel: NSSavePanel) {
        self.panel = panel
        super.init()
        menu.addItems(withTitles: ["BIDSwiz (.bidswiz.json)", "dcm2bids 3.x (.dcm2bids.json)", "HeuDiConv heuristic (.py)"])
        menu.setAccessibilityLabel("Configuration format")
        menu.target = self
        menu.action = #selector(formatChanged)
        language.addItems(withTitles: ["Python 3 (.py)", "zsh (.zsh)"])
        language.setAccessibilityLabel("Companion script language")
        script.target = self
        script.action = #selector(scriptChanged)
        let row = NSStackView(views: [NSTextField(labelWithString: "Format"), menu])
        let scriptRow = NSStackView(views: [script, language])
        let accessory = NSStackView(views: [row, scriptRow, note])
        accessory.orientation = .vertical
        accessory.alignment = .leading
        accessory.spacing = 10
        accessory.edgeInsets = NSEdgeInsets(top: 14, left: 24, bottom: 14, right: 24)
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 504
        note.widthAnchor.constraint(equalToConstant: 504).isActive = true
        accessory.widthAnchor.constraint(equalToConstant: 552).isActive = true
        accessory.setFrameSize(NSSize(width: 552, height: 130))
        panel.contentMinSize = NSSize(width: max(panel.contentMinSize.width, 580), height: panel.contentMinSize.height)
        panel.accessoryView = accessory
        formatChanged()
    }

    @objc private func scriptChanged() { language.isEnabled = script.state == .on }

    @objc private func formatChanged() {
        guard let panel else { return }
        var stem = panel.nameFieldStringValue
        for suffix in [".bidswiz.json", ".dcm2bids.json", ".json", ".bidswiz", ".dcm2bids", ".py"] where stem.lowercased().hasSuffix(suffix) {
            stem.removeLast(suffix.count)
            break
        }
        script.isHidden = format == .native
        language.isHidden = format == .native
        scriptChanged()
        let suffix: String
        switch format {
        case .native:
            suffix = ".bidswiz.json"
            note.stringValue = "Saves the editable BIDSwiz protocol, including review settings and association recipes."
        case .dcm2bids:
            suffix = ".dcm2bids.json"
            note.stringValue = "Exports include rules and blip links. The optional script gives each session its own B0 identifiers."
        case .heudiconv:
            suffix = ".py"
            note.stringValue = "Exports include rules, saved recipes and automatic blip matching. The heuristic gives each session its own B0 identifiers."
        }
        panel.allowedContentTypes = format == .heudiconv ? [.pythonScript] : [.json]
        panel.nameFieldStringValue = stem + suffix
    }
}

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

@MainActor final class AppStore: ObservableObject {
    @Published var workspace = ImportWorkspace()
    @Published var config = ProtocolConfiguration()
    @Published var assessments: [SeriesAssessment] = []
    @Published var selectedSeriesIDs: Set<String> = []
    @Published var previewIDs: Set<String> = []
    var selectedSeriesID: String? { selectedSeriesIDs.count == 1 ? selectedSeriesIDs.first : nil }
    @Published var reviewNavigation: ReviewNavigation?
    @Published var page = "Import"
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
    @Published var recentConfigurations: [String] = UserDefaults.standard.stringArray(forKey: "configurations") ?? []
    @Published var showSettings = false
    @Published var showImportWarnings = false
    @Published var importWarnings: [String] = []
    @Published var conversionReport: String?
    var converterLocation: NativeConverterLocation { .resolve(override: UserDefaults.standard.string(forKey: NativeConverterLocation.preferenceKey) ?? "") }
    var converterUnavailable: Bool { !converterLocation.isAvailable }

    func removeAssociation(_ entry: AssociationEntry) {
        var dismissed = workspace.dismissedAutomaticAssociationIDs ?? []
        switch entry.id {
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
            if entry.groups.contains(where: {
                Set($0.sourceIDs) == candidate.sourceIDs && Set($0.targetIDs) == candidate.targetIDs
            }) { dismissed.insert(id) }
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

    func perform(_ command: String, title: String, extra: [String: Any] = [:], completion: @escaping (EngineResponse) -> Void) {
        let jobs = AppJobs.shared
        guard !busy, !jobs.quitting else { return }
        do {
            var payload = extra
            payload["workspace"] = try Engine.object(workspace)
            payload["config"] = try Engine.object(config)
            let data = try Engine.request(command, values: payload)
            let jobID = UUID(); activeJobID = jobID
            busy = true; activity = title; progress = nil
            let work = Task.detached(priority: .userInitiated) {
                try Engine.run(data) { update in
                    Task { @MainActor in if self.activeJobID == jobID { self.progress = update } }
                }
            }
            jobs.register(jobID) { if command == "index" { work.cancel() } }
            Task {
                defer { jobs.finished(jobID) }
                do {
                    let response = try await work.value
                    activeJobID = nil; busy = false; progress = nil
                    completion(response)
                } catch {
                    activeJobID = nil; busy = false; progress = nil
                    if !jobs.quitting { self.error = error.localizedDescription }
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    func refresh(completion: (() -> Void)? = nil) {
        perform("assess", title: "Checking rules…") { response in
            self.assessments = response.assessments ?? []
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
        panel.title = "Import DICOM folders or archives"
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
            if let workspace = response.workspace { self.workspace = workspace; self.page = "Physiology" }
        }
    }

    func importURLs(_ urls: [URL]) {
        guard !urls.isEmpty, !busy else { return }
        if urls.allSatisfy({ NativePhysiology.isWaveform($0) || NativePhysiology.isTable($0) ||
            $0.lastPathComponent.hasSuffix("_physio.json") || $0.lastPathComponent.lowercased() == "supplementary" ||
            ["edf", "asc", "1d", "tsv"].contains($0.pathExtension.lowercased()) }) {
            attachRecordings(urls)
            return
        }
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
        perform("index", title: "Importing DICOM scans…", extra: ["paths": urls.map(\.path), "cacheDirectory": cache.directory.path,
                "dcm2niixPath": converterLocation.path,
                "outputDirectory": workspace.outputDirectory]) { response in
            if var workspace = response.workspace {
                workspace.bidsVersion = self.workspace.bidsVersion
                self.importCache = cache
                self.physiologyRequested = false
                self.workspace = workspace
                self.selectedSeriesIDs = Set(workspace.series.prefix(1).map(\.id))
                self.conversionReport = nil
                self.page = workspace.series.isEmpty ? "Import" : "Review series"
                self.refresh()
            }
        }
    }
    func updateSeries(_ id: String, _ update: (inout DICOMSeries) -> Void) {
        guard let index = workspace.series.firstIndex(where: { $0.id == id }) else { return }
        update(&workspace.series[index]); refresh()
    }
    var selectedFilenameFields: [String] {
        let rows = assessments.filter { selectedSeriesIDs.contains($0.id) }
        guard !rows.isEmpty, rows.count == selectedSeriesIDs.count, let schema = workspace.filenameSchema else { return [] }
        let rules = rows.compactMap { $0.output.flatMap(schema.rule(for:)) }
        guard rules.count == rows.count else { return [] }
        return ["task", "acq", "dir", "part", "rec", "ce"].filter { key in
            rules.allSatisfy { $0.entities[key] != nil }
        }
    }

    func setSelectedFilenameLabel(_ value: String?, for key: String) {
        guard !busy, selectedFilenameFields.contains(key) else { return }
        if let value {
            guard NativeRules.validFilenameLabel(value, for: key) else { return }
        }
        for index in workspace.series.indices where selectedSeriesIDs.contains(workspace.series[index].id) {
            var labels = workspace.series[index].filenameLabels ?? [:]
            labels[key] = value
            workspace.series[index].filenameLabels = labels.isEmpty ? nil : labels
        }
        refresh()
    }
    func applyRule(_ rule: MappingRule) {
        if let index = config.rules.firstIndex(where: { $0.id == rule.id }) { config.rules[index] = rule }
        else { config.rules.append(rule) }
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
                self.config = config; self.configurationURL = url.path
                self.dirty = !(response.notices ?? []).isEmpty
                self.importWarnings = response.notices ?? []
                self.showImportWarnings = !self.importWarnings.isEmpty
                self.remember(url)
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
        config = ProtocolConfiguration(); configurationURL = ""; dirty = false; refresh()
    }
    func remember(_ url: URL) {
        recentConfigurations.removeAll { $0 == url.path }; recentConfigurations.insert(url.path, at: 0)
        recentConfigurations = Array(recentConfigurations.prefix(12))
        UserDefaults.standard.set(recentConfigurations, forKey: "configurations")
    }
    func saveConfiguration() {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = config.name + ".bidswiz.json"
        if !configurationURL.isEmpty { panel.directoryURL = URL(fileURLWithPath: configurationURL).deletingLastPathComponent() }
        let format = ConfigurationFormatPicker(panel: panel)
        present(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                switch format.format {
                case .dcm2bids:
                    let external = try NativeDcm2BidsExport.make(self.config, workspace: self.workspace)
                    try ExternalCommand.dcm2bids.save(external.encoded(), to: url, companion: format.companion)
                case .heudiconv:
                    let heuristic = try NativeHeuDiConvExport.make(self.config, workspace: self.workspace)
                    try ExternalCommand.heudiconv.save(Data(heuristic.utf8), to: url, companion: format.companion)
                case .native:
                    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    try encoder.encode(self.config).write(to: url, options: .atomic)
                    self.configurationURL = url.path; self.dirty = false; self.remember(url)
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
        let extra = importDirectory.map { ["cacheDirectory": $0.path] } ?? [:]
        perform("convert", title: "Preparing BIDS output…", extra: extra) { response in
            self.message = response.message; self.conversionReport = response.report
            if let records = response.assessments { self.assessments = records }
        }
    }
}
