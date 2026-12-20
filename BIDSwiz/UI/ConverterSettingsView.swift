//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import SwiftUI
import AppKit

enum SettingsTab: String {
    case general, protocols, plugins
    static let preferenceKey = "settingsTab"
}

struct AppSettingsView: View {
    @AppStorage(SettingsTab.preferenceKey) private var tab = SettingsTab.general
    @ObservedObject private var recentProtocols = RecentProtocols.shared
    @State private var pluginID = SourcePlugin.bundled[0].id

    var body: some View {
        TabView(selection: $tab) {
            ConverterSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }.tag(SettingsTab.general)
            VStack(alignment: .leading, spacing: 10) {
                Text("Removing a protocol from the menu keeps its file on disk.").font(.callout)
                if recentProtocols.paths.isEmpty {
                    ContentUnavailableView("No saved protocols", systemImage: "list.bullet")
                } else {
                    List(recentProtocols.paths, id: \.self) { path in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(URL(fileURLWithPath: path).lastPathComponent)
                                Text(path).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle).help(path)
                            }
                            Spacer()
                            Button("Remove from Menu") { recentProtocols.remove(path) }
                                .accessibilityLabel("Remove " + path + " from menu")
                        }.padding(.vertical, 3)
                    }
                }
            }
            .padding(20).frame(width: 560, height: 350)
            .task { await recentProtocols.pruneMissing() }
            .tabItem { Label("Saved Protocols", systemImage: "list.bullet") }.tag(SettingsTab.protocols)
            VStack(alignment: .leading) {
                if SourcePlugin.bundled.count > 1 {
                    Picker("Data source", selection: $pluginID) {
                        ForEach(SourcePlugin.bundled) { source in Text(source.name).tag(source.id) }
                    }
                }
                SourcePlugin.bundled.first(where: { $0.id == pluginID })?.settings()
            }
            .padding(20).frame(width: 560, height: 440)
            .tabItem { Label("Plug-ins", systemImage: "puzzlepiece.extension") }.tag(SettingsTab.plugins)
        }
    }
}

struct ConverterSettingsView: View {
    @AppStorage(NativeConverterLocation.preferenceKey) private var executableOverride = ""
    @AppStorage(NativeFilenameSchema.preferenceKey) private var bidsVersion = NativeFilenameSchema.defaultVersion
    @AppStorage(NativePhysiology.GEOffset.preferenceKey) private var gePhysioOffset = NativePhysiology.GEOffset.defaultText
    @AppStorage(PhysiologyView.preferenceKey) private var alwaysShowPhysiology = false
    @AppStorage(AppUpdateChecker.launchPreferenceKey) private var checkForUpdatesOnLaunch = false
    @State private var refreshID = UUID()
    @State private var selectionError: String?
    @State private var version = ""
    @State private var checkingVersion = false
    private var location: NativeConverterLocation { .resolve(override: executableOverride) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Toggle("Automatically check for updates on launch", isOn: $checkForUpdatesOnLaunch)
            Divider()
            Picker("BIDS version", selection: $bidsVersion) {
                ForEach(NativeFilenameSchema.versions, id: \.self) { Text($0).tag($0) }
            }
            HStack {
                Text("Filename rules are bundled for offline use.").foregroundStyle(.secondary)
                Spacer()
                if let url = URL(string: "https://bids-specification.readthedocs.io/en/v\(bidsVersion)/schema.json") {
                    Link("Official schema JSON", destination: url)
                }
            }.font(.callout)
            Divider()
            Toggle("Always show the Physiology tab", isOn: $alwaysShowPhysiology)
            Text("The tab also appears when a study contains recordings or you choose Add physiology in Review.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text("GE physiology start offset (s)")
                TextField("Seconds", text: $gePhysioOffset)
                    .textFieldStyle(.roundedBorder).frame(width: 84)
                    .accessibilityLabel("Default GE physiology start offset in seconds")
            }
            if !gePhysioOffset.isEmpty && NativePhysiology.GEOffset.seconds(gePhysioOffset) == nil {
                Text("Enter a finite number of seconds, such as -2.5.").font(.caption).foregroundStyle(.orange)
            } else {
                Text("For raw GE ECG and respiration, relative to the first saved volume. Clear to enter offsets in Physiology.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Label("dcm2niix", systemImage: "gearshape.2").font(.title2.bold())
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Text(executableOverride.isEmpty ? "Automatic discovery" : "Custom executable").font(.headline)
                    Label(location.isAvailable ? "Ready · \(location.source)" : "Choose an executable or install dcm2niix, then refresh.",
                          systemImage: location.isAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle")
                        .foregroundStyle(location.isAvailable ? Color.green : Color.orange)
                    if !location.path.isEmpty {
                        Text(location.path).font(.system(.callout, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Button("Choose executable…", action: chooseExecutable)
                        if !executableOverride.isEmpty {
                            Button("Use automatic discovery") { executableOverride = "" }
                        }
                        Spacer()
                        Button("Refresh") { refreshID = UUID(); version = "" }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }.id(refreshID)
            Text("BIDSwiz looks for dcm2niix on the app’s PATH, then in /opt/homebrew/bin and /usr/local/bin. It checks the PATH for dcm2niix_afni last. Choose a custom executable if your shell uses a different PATH.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Check version", action: checkVersion).disabled(!location.isAvailable || checkingVersion)
                if checkingVersion { ProgressView().controlSize(.small) }
            }
            if !version.isEmpty { Text(version).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            Text("These settings apply across protocols on this Mac.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(24).frame(width: 560)
        .onChange(of: executableOverride) { version = "" }
        .alert("Cannot use this executable", isPresented: Binding(get: { selectionError != nil }, set: { if !$0 { selectionError = nil } })) {
            Button("OK") { selectionError = nil }
        } message: { Text(selectionError ?? "") }
    }

    private func chooseExecutable() {
        let panel = NSOpenPanel()
        panel.title = "Choose dcm2niix"
        panel.message = "Select the dcm2niix executable. Press Command-Shift-G to enter a folder such as /opt/homebrew/bin."
        panel.canChooseDirectories = false; panel.canChooseFiles = true; panel.allowsMultipleSelection = false
        if !location.path.isEmpty { panel.directoryURL = URL(fileURLWithPath: location.path).deletingLastPathComponent() }
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            guard NativeConverterLocation.isExecutable(url.path) else {
                selectionError = "Select an executable file. The chosen file cannot be run."; return
            }
            executableOverride = url.path
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: completion) }
        else { panel.begin(completionHandler: completion) }
    }

    private func checkVersion() {
        let path = location.path
        checkingVersion = true; version = ""
        Task { @MainActor in
            let message = await Task.detached(priority: .userInitiated) {
                do {
                    let (status, output) = try NativeConversion.runConverter(path, arguments: ["--version"], timeout: 10) { _ in }
                    // dcm2niix can return a nonzero status (e.g. 3) for a successful version query.
                    let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
                    return text.isEmpty ? "No version information returned (exit \(status))." : String(text.prefix(2000))
                } catch { return error.localizedDescription }
            }.value
            if location.path == path { version = message }
            checkingVersion = false
        }
    }
}

struct ConverterSummaryView: View {
    @Environment(\.openSettings) private var openSettings
    @AppStorage(SettingsTab.preferenceKey) private var settingsTab = SettingsTab.general
    @AppStorage(NativeConverterLocation.preferenceKey) private var executableOverride = ""
    private var location: NativeConverterLocation { .resolve(override: executableOverride) }
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text("dcm2niix converter").font(.headline)
                Text(location.isAvailable ? "\(location.source) · \(location.path)" : "Not available. Open Settings to choose dcm2niix.")
                    .font(.caption).foregroundStyle(location.isAvailable ? Color.secondary : Color.orange).textSelection(.enabled)
            }
            Spacer()
            Button("Settings…") {
                settingsTab = .general
                openSettings()
            }
        }
    }
}
