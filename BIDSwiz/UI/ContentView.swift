//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var recentProtocols = RecentProtocols.shared
    @AppStorage(SettingsTab.preferenceKey) private var settingsTab = SettingsTab.general
    @StateObject private var store: AppStore

    private let downloadedFrom: URL?
    init(store: AppStore? = nil, downloadedFrom: URL? = nil) {
        self.downloadedFrom = downloadedFrom
        _store = StateObject(wrappedValue: store ?? AppStore())
    }
    @AppStorage(NativeFilenameSchema.preferenceKey) private var bidsVersion = NativeFilenameSchema.defaultVersion
    @State private var dropTargeted = false
    @AppStorage(NativePhysiology.GEOffset.preferenceKey) private var gePhysioOffset = NativePhysiology.GEOffset.defaultText
    @AppStorage(PhysiologyView.preferenceKey) private var alwaysShowPhysiology = false
    private var showsPhysiology: Bool {
        alwaysShowPhysiology || store.physiologyRequested || store.workspace.physiology?.isEmpty == false
    }
    private var pages: [String] {
        ["Import", "Review series"] + (showsPhysiology ? ["Physiology"] : []) + ["Fieldmap associations", "Output"]
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Label {
                    Text("BIDSwiz").font(.title2.bold())
                } icon: {
                    if let icon = NSApplication.shared.applicationIconImage {
                        Image(nsImage: icon).renderingMode(.original).resizable().scaledToFit()
                            .frame(width: 28, height: 28).accessibilityHidden(true)
                    }
                }
                Text("MRI → BIDS").foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button("New configuration") { store.newConfiguration() }
                    ForEach(recentProtocols.paths, id: \.self) { path in
                        Button(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent) { store.loadConfiguration(URL(fileURLWithPath: path)) }
                    }
                    Divider()
                    Button("Manage saved protocols…") {
                        settingsTab = .protocols
                        openSettings()
                    }
                    Button("Import configuration…") { store.chooseConfiguration() }
                } label: { Label(store.config.name + (store.dirty ? " •" : ""), systemImage: "slider.horizontal.3") }.frame(maxWidth: 260)
                Button("Batch…") { openWindow(id: "batch") }.help("Batch conversion (⌘B)")
                ConfigurationSaveMenu(save: store.saveConfiguration)
                Button { store.showSettings = true } label: { Image(systemName: "gearshape") }.help("Protocol configuration settings")
            }.padding(18).background(.bar)
            Divider()
            HStack(spacing: 10) {
                ForEach(Array(pages.enumerated()), id: \.element) { index, page in
                    let current = page == store.page
                    if index > 0 {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    Button { store.page = page } label: {
                        HStack {
                            Text(String(index + 1)).font(.caption.bold()).monospacedDigit()
                                .frame(width: 21, height: 21)
                                .background(current ? Color.accentColor : Color.secondary.opacity(0.12), in: Circle())
                                .foregroundStyle(current ? Color.white : Color.secondary)
                            Text(page).fontWeight(current ? .semibold : .regular)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                        .background(current ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                        .help("\(page) (⌘\(index + 1))")
                        .accessibilityLabel("Step \(index + 1) of \(pages.count), \(page)")
                        .accessibilityAddTraits(current ? .isSelected : [])
                }
                if let index = pages.firstIndex(of: store.page) {
                    Divider().frame(height: 22)
                    HStack(spacing: 6) {
                        Button("Back") { store.page = pages[index - 1] }
                            .disabled(index == 0)
                            .help(index > 0 ? "Back to " + pages[index - 1] : "First step")
                        Button("Next") { store.page = pages[index + 1] }
                            .disabled(index == pages.count - 1 || (index == 0 && store.workspace.series.isEmpty))
                            .help(index + 1 < pages.count ? "Next step: " + pages[index + 1] : "Last step")
                    }.buttonStyle(.bordered)
                }
            }.padding(.horizontal, 18).padding(.vertical, 7)
            Divider()
            ZStack {
                // The native split view and table own scroll, selection, and editor state.
                // Keep them alive for this import while another step is visible.
                if !store.workspace.series.isEmpty {
                    let reviewing = store.page == "Review series"
                    ReviewView(store: store, showAddPhysiology: !showsPhysiology)
                        .id(store.importDirectory)
                        .opacity(reviewing ? 1 : 0)
                        .disabled(!reviewing)
                        .allowsHitTesting(reviewing)
                        .accessibilityHidden(!reviewing)
                }
                switch store.page {
                case "Review series":
                    if store.workspace.series.isEmpty {
                        ContentUnavailableView("No series to review", systemImage: "tray",
                                               description: Text("Choose DICOM files or folders on the Import page."))
                    }
                case "Physiology": PhysiologyView(store: store)
                case "Fieldmap associations": AssociationsView(store: store)
                case "Output": OutputView(store: store)
                default: ImportView(store: store)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                if store.busy { JobProgressView(progress: store.progress, fallback: store.activity) }
                else { Text("Image series · \(store.includedCount) included  ·  \(store.excludedCount) excluded  ·  \(store.reviewCount) need review").foregroundStyle(.secondary) }
                Spacer()
                if store.page == pages.last {
                    Button("Finalize BIDS export", systemImage: "play.fill") { store.convert() }
                        .buttonStyle(.borderedProminent).disabled(!store.canConvert)
                }
            }.padding(12).background(.bar)
        }.background(AssociationWindow(store: store, manager: undoManager).frame(width: 0, height: 0))
        .frame(minWidth: 1120, minHeight: 720).disabled(store.busy)
        .overlay(alignment: .bottomTrailing) {
            if store.canCancelDownload {
                Button("Cancel import") { store.cancelDownload() }.padding(14)
            }
        }
        .task(id: scenePhase) {
            if scenePhase == .active { await recentProtocols.pruneMissing() }
        }
        .onChange(of: pages) { _, steps in
            if !steps.contains(store.page) { store.page = store.workspace.series.isEmpty ? "Import" : "Review series" }
        }
        .onChange(of: bidsVersion, initial: true) { _, _ in syncSchema() }
        .onChange(of: gePhysioOffset, initial: true) { _, _ in syncPhysioOffset() }
        .onChange(of: store.busy) { _, busy in
            if !busy { syncPhysioOffset(); syncSchema() }
        }
        .overlay { if dropTargeted && store.page != "Physiology" { RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor, lineWidth: 4).padding(5).allowsHitTesting(false) } }
        .onChange(of: downloadedFrom, initial: true) { _, folder in
            if let folder { store.showDownloaded(folder) }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            guard !store.busy, store.page != "Physiology" else { return false }
            return DropCollector.load(providers, completion: store.importURLs)
        }
        .sheet(isPresented: $store.showSettings) { ProtocolSettingsView(store: store) }
        .sheet(isPresented: $store.showImportWarnings) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Configuration import review").font(.title2.bold())
                ScrollView { Text(store.importWarnings.joined(separator: "\n\n")).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                Text("Unsupported rules stay disabled until repaired in Configuration Settings.").foregroundStyle(.secondary)
                HStack { Spacer(); Button("Done") { store.showImportWarnings = false } }
            }.padding(24).frame(width: 650, height: 480)
        }
        .alert("BIDSwiz", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            if store.converterUnavailable {
                Button("Open Settings…") {
                    settingsTab = .general
                    openSettings()
                }
            }
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
        .alert("Conversion complete", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("Show output") { NSWorkspace.shared.open(URL(fileURLWithPath: store.workspace.outputDirectory)); store.message = nil }
            Button("Done") { store.message = nil }
        } message: { Text(store.message ?? "") }
    }
    private func syncPhysioOffset() {
        if !store.busy, store.workspace.gePhysioOffset != gePhysioOffset {
            store.workspace.gePhysioOffset = gePhysioOffset
        }
    }

    private func syncSchema() {
        guard !store.busy, store.workspace.targetBIDSVersion != bidsVersion else { return }
        store.workspace.bidsVersion = bidsVersion
        if !store.workspace.series.isEmpty { store.refresh() }
    }

}

final class DropCollector: @unchecked Sendable {
    static func load(_ providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) -> Bool {
        let files = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !files.isEmpty else { return false }
        let group = DispatchGroup(), collector = DropCollector()
        for provider in files {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) { collector.add(url) }
                else if let url = item as? URL { collector.add(url) }
            }
        }
        group.notify(queue: .main) { MainActor.assumeIsolated { completion(collector.urls) } }
        return true
    }

    private let lock = NSLock()
    private var values: [URL] = []
    func add(_ url: URL) { lock.lock(); values.append(url); lock.unlock() }
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return values }
}

struct ImportView: View {
    @ObservedObject var store: AppStore
    @ObservedObject private var batch = BatchQueue.shared
    @Environment(\.openWindow) private var openWindow
    @State private var visited = Set<String>()
    private var source: SourcePlugin? { SourcePlugin.bundled.first { $0.id == store.sourceID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text(store.sourceID == SourcePlugin.downloadedID ? "Downloaded sessions" : (source.map { "Import from " + $0.name } ?? "Start with your DICOM scans")).font(.largeTitle.bold())
                Spacer()
                Picker("Source", selection: $store.sourceID) {
                    Label("Local files", systemImage: "folder").tag(SourcePlugin.localID)
                    ForEach(SourcePlugin.bundled) { item in
                        Label(item.name, systemImage: item.icon).tag(item.id)
                    }
                    Label("Downloaded", systemImage: "arrow.down.circle").tag(SourcePlugin.downloadedID)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            ZStack(alignment: .topLeading) {
                if store.sourceID == SourcePlugin.downloadedID {
                    XNATDownloadedBrowser(store: store)
                } else if source == nil { local }
                ForEach(SourcePlugin.bundled) { plugin in
                    if store.sourceID == plugin.id || visited.contains(plugin.id) {
                        plugin.browser(SourceActions(catalog: store.catalogURL, closeCatalog: { store.catalogURL = nil },
                            review: { first, rest in
                                store.startImport([], remote: first) {
                                    if !rest.isEmpty { batch.addStudies(rest); openWindow(id: "batch") }
                                }
                            }, addToBatch: { studies in batch.addStudies(studies); openWindow(id: "batch") },
                            downloaded: { store.showDownloaded($0) }))
                            .onAppear { visited.insert(plugin.id) }
                            .opacity(store.sourceID == plugin.id ? 1 : 0)
                            .allowsHitTesting(store.sourceID == plugin.id)
                            .disabled(store.sourceID != plugin.id)
                            .accessibilityHidden(store.sourceID != plugin.id)
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.padding(30)
    }

    private var local: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("dcm2niix converts the selection for review. Volume counts come from each NIfTI header.").foregroundStyle(.secondary)
                VStack(spacing: 18) {
                    Image(systemName: "tray.and.arrow.down").font(.system(size: 48)).foregroundStyle(Color.accentColor)
                    Text("Drop DICOM folders or archives here").font(.title2.weight(.medium))
                    Text("Folders of folders · .zip · .tar · .tgz · .tar.gz · XNAT .xcat catalog").foregroundStyle(.secondary)
                    Button("Choose files or folders…") { store.chooseInputs() }.buttonStyle(.borderedProminent)
                }.frame(maxWidth: .infinity).padding(55).background(Color.accentColor.opacity(0.04), in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.accentColor.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [6])))
                if !store.workspace.notices.isEmpty { GroupBox("Last import") { Text(store.workspace.notices.joined(separator: "\n")).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) } }
            }
        }
    }

}

struct ReviewView: View {
    @ObservedObject var store: AppStore
    let showAddPhysiology: Bool
    var body: some View {
        let outline = ReviewOutline(store.workspace.series, store.assessments)
        HSplitView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) { Text("Review series").font(.title2.bold()); Text("\(outline.roots.count) acquisitions · \(store.workspace.series.count) images").foregroundStyle(.secondary) }
                    Spacer()
                    if showAddPhysiology { Button("Add physiology…") { store.revealPhysiology() } }
                    Button("Exclude") { store.setDecision("exclude", for: store.selectedSeriesIDs) }.disabled(store.selectedSeriesIDs.isEmpty)
                        .help("Exclude the selected acquisitions (Delete)")
                    Button("Replace import…") { store.chooseInputs() }
                }.padding(20)
                if !store.workspace.notices.isEmpty {
                    DisclosureGroup("Import report") {
                        Text(store.workspace.notices.joined(separator: "\n"))
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.padding(.horizontal, 20).padding(.bottom, 10)
                }
                ReviewSeriesTable(store: store, outline: outline)
                Text("Volume counts come from the converted NIfTI headers.").font(.caption).foregroundStyle(.secondary).padding(14)
            }.frame(minWidth: 490, maxHeight: .infinity)
            ZStack {
                if let series = store.selectedSeries {
                    SeriesInspector(store: store, series: series).id(series.id)
                } else if let group = outline.roots.first(where: { $0.isGroup && Set($0.ids) == store.selectedSeriesIDs }) {
                    EchoGroupInspector(store: store, group: group).id(group.ids)
                } else if store.selectedSeriesIDs.count > 1 {
                    BulkFilenameInspector(store: store).id(store.selectedSeriesIDs)
                } else {
                    ContentUnavailableView("Select a series", systemImage: "sidebar.right",
                                           description: Text("Its decision and matched rule appear here."))
                }
            }.frame(minWidth: 350, idealWidth: 390, maxWidth: 490, maxHeight: .infinity)
        }
    }
}

struct StatusBadge: View {
    var status: String
    var helpText: String? = nil
    var body: some View {
        Label(status, systemImage: status == "Included" ? "checkmark.circle.fill" : status == "Excluded" ? "minus.circle" : "exclamationmark.circle")
            .font(.caption).foregroundStyle(status == "Included" ? Color.green : status == "Excluded" ? Color.secondary : Color.orange)
            .help(helpText ?? (status == "Needs review" ? "Select this series and follow the next-step instructions in the inspector." : status))
    }
}

struct JobProgressView: View {
    var progress: JobProgress?
    var fallback: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            let fraction = progress?.converterFraction ?? progress?.fraction
            HStack {
                Text(progress?.stage ?? fallback).fontWeight(.medium)
                Spacer()
                if let fraction { Text("\(Int((fraction * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary) }
            }
            if let fraction { ProgressView(value: fraction).progressViewStyle(.linear) }
            else { ProgressView().progressViewStyle(.linear) }
            if let progress {
                Text(progress.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(progress.detail)
            }
        }.frame(minWidth: 340, idealWidth: 510, maxWidth: 610)
    }
}

private struct AssociationWindow: NSViewRepresentable {
    let store: AppStore
    let manager: UndoManager?
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        view.attach = { [weak store] window in store?.associationUndoManager = manager ?? window.undoManager }
        if let window = view.window { view.attach?(window) }
    }
    final class Probe: NSView {
        var attach: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if let window { attach?(window) } }
    }
}
