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
    @StateObject private var store = AppStore()
    @State private var dropTargeted = false
    private let pages = [("Import", "square.and.arrow.down"), ("Review series", "list.bullet.rectangle"), ("Associations", "link"), ("Output", "folder")]
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Label("BIDSwiz", systemImage: "square.stack.3d.up").font(.title2.bold())
                Text("MRI → BIDS").foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button("New configuration") { store.newConfiguration() }
                    ForEach(store.recentConfigurations, id: \.self) { path in
                        Button(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent) { store.loadConfiguration(URL(fileURLWithPath: path)) }
                    }
                    Divider()
                    Button("Import configuration…") { store.chooseConfiguration() }
                } label: { Label(store.config.name + (store.dirty ? " •" : ""), systemImage: "slider.horizontal.3") }.frame(maxWidth: 260)
                Button("Save configuration…") { store.saveConfiguration() }
                Button { store.showSettings = true } label: { Image(systemName: "gearshape") }.help("Protocol configuration settings")
            }.padding(18).background(.bar)
            Divider()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(pages, id: \.0) { title, symbol in
                        Button { store.page = title } label: {
                            Label(title, systemImage: symbol).frame(maxWidth: .infinity, alignment: .leading).padding(9)
                                .background(store.page == title ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 7))
                        }.buttonStyle(.plain)
                    }
                    Spacer()
                    Text("LOCAL PROCESSING").font(.caption2.bold()).foregroundStyle(.secondary)
                    Text("Original DICOM files are unchanged.").font(.caption).foregroundStyle(.secondary)
                    Text("Development build · 0.2").font(.caption2).foregroundStyle(.tertiary).padding(.top, 6)
                }.padding(12).frame(width: 170).background(.quaternary.opacity(0.35))
                Divider()
                Group {
                    switch store.page {
                    case "Review series": ReviewView(store: store)
                    case "Associations": AssociationsView(store: store)
                    case "Output": OutputView(store: store)
                    default: ImportView(store: store)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                if store.busy { JobProgressView(progress: store.progress, fallback: store.activity) }
                else { Text("\(store.includedCount) included  ·  \(store.excludedCount) excluded  ·  \(store.reviewCount) need review").foregroundStyle(.secondary) }
                Spacer()
                if store.page != "Output" { Button("Review output", systemImage: "arrow.right") { store.page = "Output" }.disabled(store.workspace.series.isEmpty) }
                Button("Convert To BIDS", systemImage: "play.fill") { store.convert() }.buttonStyle(.borderedProminent).disabled(!store.canConvert)
            }.padding(12).background(.bar)
        }.frame(minWidth: 1120, minHeight: 720).disabled(store.busy)
        .overlay { if dropTargeted { RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor, lineWidth: 4).padding(5).allowsHitTesting(false) } }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            guard !store.busy else { return false }
            let group = DispatchGroup(), collector = DropCollector()
            for provider in providers {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) { collector.add(url) }
                    else if let url = item as? URL { collector.add(url) }
                    group.leave()
                }
            }
            group.notify(queue: .main) { store.importURLs(collector.urls) }; return true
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
            if store.converterUnavailable { SettingsLink { Text("Open Settings…") } }
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
        .alert("Conversion complete", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("Show output") { NSWorkspace.shared.open(URL(fileURLWithPath: store.workspace.outputDirectory)); store.message = nil }
            Button("Done") { store.message = nil }
        } message: { Text(store.message ?? "") }
    }
}

final class DropCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [URL] = []
    func add(_ url: URL) { lock.lock(); values.append(url); lock.unlock() }
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return values }
}

struct ImportView: View {
    @ObservedObject var store: AppStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Start with your DICOM scans").font(.largeTitle.bold())
                Text("Choose a saved protocol above, or create rules as you review. Import reads headers before any conversion takes place.").foregroundStyle(.secondary)
                VStack(spacing: 18) {
                    Image(systemName: "tray.and.arrow.down").font(.system(size: 48)).foregroundStyle(Color.accentColor)
                    Text("Drop DICOM folders or archives here").font(.title2.weight(.medium))
                    Text("Folders of folders · .zip · .tgz · .tar.gz").foregroundStyle(.secondary)
                    Button("Choose files or folders…") { store.chooseInputs() }.buttonStyle(.borderedProminent)
                }.frame(maxWidth: .infinity).padding(55).background(Color.accentColor.opacity(0.04), in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.accentColor.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [6])))
                HStack(alignment: .top, spacing: 30) {
                    feature("1", "Review each series", "Map headers to BIDS names. Include or exclude individual acquisitions.")
                    feature("2", "Connect related scans", "Associate B0 correction sources, including reverse phase-encoded scans, with their targets.")
                    feature("3", "Convert when ready", "Confirm study labels and output. Only included scans reach dcm2niix.")
                }
                if !store.workspace.notices.isEmpty { GroupBox("Last import") { Text(store.workspace.notices.joined(separator: "\n")).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) } }
            }.padding(35)
        }
    }
    func feature(_ number: String, _ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) { Text(number).font(.headline).foregroundStyle(Color.accentColor); Text(title).font(.headline); Text(detail).font(.callout).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ReviewView: View {
    @ObservedObject var store: AppStore
    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) { Text("Review series").font(.title2.bold()); Text("\(store.workspace.series.count) series · \(store.workspace.studies.count) studies").foregroundStyle(.secondary) }
                    Spacer(); Button("Replace import…") { store.chooseInputs() }
                }.padding(20)
                if !store.workspace.notices.isEmpty {
                    DisclosureGroup("Import report") {
                        Text(store.workspace.notices.joined(separator: "\n"))
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.padding(.horizontal, 20).padding(.bottom, 10)
                }
                Table(store.workspace.series, selection: $store.selectedSeriesID) {
                    TableColumn("Series") { series in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(series.number)  \(series.name)").fontWeight(.medium).lineLimit(2)
                            if let assessment = store.assessments.first(where: { $0.id == series.id }), let output = assessment.output {
                                Text(output.datatype + "/" + output.suffix + (output.entities["run"].map { " · run-" + $0 } ?? "")).font(.caption).foregroundStyle(.secondary)
                            } else if let suggestion = series.suggestion {
                                Text("Suggested: " + suggestion.summary).font(.caption).foregroundStyle(Color.accentColor).lineLimit(2)
                            } else { Text(series.headers["ProtocolName"] ?? "No ProtocolName").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        }.padding(.vertical, 5)
                    }.width(min: 160, ideal: 230)
                    TableColumn("Files") { series in Text("\(series.files.count)").monospacedDigit() }.width(45)
                    TableColumn("Volumes") { series in Text(series.volumeCount.map { "~\($0)" } ?? "Unknown").foregroundStyle(.secondary) }.width(70)
                    TableColumn("Decision") { series in
                        let assessment = store.assessments.first { $0.id == series.id }
                        StatusBadge(status: assessment?.status ?? "Needs review", helpText: assessment?.reviewSteps?.first?.instruction)
                    }.width(105)
                }
                Text("Volume counts are header estimates, not proof of completeness.").font(.caption).foregroundStyle(.secondary).padding(14)
            }.frame(minWidth: 490)
            if let series = store.selectedSeries { SeriesInspector(store: store, series: series).id(series.id).frame(minWidth: 350, idealWidth: 390, maxWidth: 490) }
            else { ContentUnavailableView("Select a series", systemImage: "sidebar.right", description: Text("Its decision and matched rule appear here.")).frame(minWidth: 350) }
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
            HStack {
                Text(progress?.stage ?? fallback).fontWeight(.medium)
                Spacer()
                if let fraction = progress?.fraction { Text("\(Int(fraction * 100))%").monospacedDigit().foregroundStyle(.secondary) }
            }
            if let fraction = progress?.fraction { ProgressView(value: fraction).progressViewStyle(.linear) }
            else { ProgressView().progressViewStyle(.linear) }
            if let progress {
                Text(progress.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(progress.detail)
                if progress.stage == "Converting with dcm2niix" {
                    HStack {
                        Text("Current series").font(.caption)
                        if let fraction = progress.converterFraction {
                            ProgressView(value: fraction).progressViewStyle(.linear)
                            Text("\(Int(fraction * 100))%").font(.caption).monospacedDigit()
                        } else {
                            ProgressView().progressViewStyle(.linear)
                            Text("Waiting for converter progress").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }.frame(minWidth: 340, idealWidth: 510, maxWidth: 610)
    }
}
