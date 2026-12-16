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

@MainActor final class AppStore: ObservableObject {
    @Published var workspace = ImportWorkspace()
    @Published var config = ProtocolConfiguration()
    @Published var assessments: [SeriesAssessment] = []
    @Published var selectedSeriesID: String?
    @Published var reviewNavigation: ReviewNavigation?
    @Published var page = "Import"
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
    @Published var dcm2niixPath: String = UserDefaults.standard.string(forKey: "dcm2niix") ?? (["/opt/homebrew/bin/dcm2niix", "/usr/local/bin/dcm2niix"] + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { String($0) + "/dcm2niix" }).first(where: { FileManager.default.isExecutableFile(atPath: $0) }) ?? ""

    var selectedSeries: DICOMSeries? { workspace.series.first { $0.id == selectedSeriesID } }
    var selectedAssessment: SeriesAssessment? { assessments.first { $0.id == selectedSeriesID } }
    var includedCount: Int { assessments.filter { $0.status == "Included" }.count }
    var excludedCount: Int { assessments.filter { $0.status == "Excluded" }.count }
    var reviewCount: Int { assessments.filter { $0.status == "Needs review" }.count }
    var canConvert: Bool {
        let includedIDs = Set(assessments.filter { $0.status == "Included" }.map(\.id))
        let studyIDs = Set(workspace.series.filter { includedIDs.contains($0.id) }.map(\.studyID))
        return !busy && includedCount > 0 && reviewCount == 0 && !workspace.outputDirectory.isEmpty && workspace.studies.filter { studyIDs.contains($0.id) }.allSatisfy { $0.confirmed }
    }

    func perform(_ command: String, title: String, extra: [String: Any] = [:], completion: @escaping (EngineResponse) -> Void) {
        guard !busy else { return }
        do {
            var payload = extra
            payload["workspace"] = try Engine.object(workspace)
            payload["config"] = try Engine.object(config)
            let data = try Engine.request(command, values: payload)
            let jobID = UUID(); activeJobID = jobID
            busy = true; activity = title; progress = nil
            Task {
                do {
                    let response = try await Task.detached(priority: .userInitiated) {
                        try Engine.run(data) { update in
                            Task { @MainActor in if self.activeJobID == jobID { self.progress = update } }
                        }
                    }.value
                    activeJobID = nil; busy = false; progress = nil
                    completion(response)
                } catch {
                    activeJobID = nil; busy = false; progress = nil; self.error = error.localizedDescription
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
    func importURLs(_ urls: [URL]) {
        guard !urls.isEmpty, !busy else { return }
        if !workspace.series.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Replace the current import?"
            alert.informativeText = "This clears series decisions, study assignments, and one-time associations. Your reusable configuration is retained."
            alert.addButton(withTitle: "Replace import"); alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("BIDSwiz/Imports/" + UUID().uuidString)
        perform("index", title: "Reading DICOM headers…", extra: ["paths": urls.map(\.path), "cacheDirectory": cache.path, "outputDirectory": workspace.outputDirectory]) { response in
            if let workspace = response.workspace {
                self.workspace = workspace
                self.selectedSeriesID = workspace.series.first?.id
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
    func applyRule(_ rule: MappingRule) {
        if let index = config.rules.firstIndex(where: { $0.id == rule.id }) { config.rules[index] = rule }
        else { config.rules.append(rule) }
        dirty = true; refresh()
    }
    func impact(_ rule: MappingRule) -> Int {
        workspace.series.filter { series in
            !rule.conditions.isEmpty && rule.conditions.allSatisfy { condition in
                guard var actual = series.headers[condition.field] else { return false }
                var expected = condition.value
                if !condition.caseSensitive { actual = actual.lowercased(); expected = expected.lowercased() }
                switch condition.operation {
                case "contains": return actual.contains(expected)
                case "glob": return fnmatch(expected, actual, FNM_NOESCAPE) == 0
                default: return actual == expected
                }
            }
        }.count
    }
    func newRule(for series: DICOMSeries?) -> MappingRule {
        var rule = MappingRule()
        if let series {
            let field = (series.headers["SeriesDescription"] ?? "").isEmpty ? "ProtocolName" : "SeriesDescription"
            rule.name = series.name
            rule.conditions = [MatchCondition(field: field, operation: "equals", value: series.headers[field] ?? series.name, caseSensitive: true)]
            rule.output = series.suggestion?.output ?? BIDSAssignment(datatype: "", suffix: "")
            if let action = series.suggestion?.recommendedAction { rule.action = action }
        } else { rule.conditions = [MatchCondition()] }
        return rule
    }
    func chooseConfiguration() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.title = "Import BIDSwiz or dcm2bids configuration"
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
        present(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(self.config).write(to: url, options: .atomic)
                self.configurationURL = url.path; self.dirty = false; self.remember(url)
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
            for index in self.workspace.studies.indices { self.workspace.studies[index].confirmed = false }
            self.perform("suggest", title: "Suggesting unused participant labels…") { response in
                if let workspace = response.workspace { self.workspace = workspace }; self.refresh()
            }
        }
    }
    func locateConverter() {
        let panel = NSOpenPanel(); panel.title = "Locate the dcm2niix executable"
        present(panel) { response in
            if response == .OK, let url = panel.url {
                self.dcm2niixPath = url.path; UserDefaults.standard.set(url.path, forKey: "dcm2niix")
            }
        }
    }
    private func present(_ panel: NSSavePanel, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: completion) }
        else { panel.begin(completionHandler: completion) }
    }
    func convert() {
        perform("convert", title: "Converting included series with dcm2niix…", extra: ["dcm2niixPath": dcm2niixPath]) { response in
            self.message = response.message; self.conversionReport = response.report
            if let records = response.assessments { self.assessments = records }
        }
    }
}
