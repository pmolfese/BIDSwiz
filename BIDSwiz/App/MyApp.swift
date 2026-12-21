//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

@main struct MyApp: App {
    @NSApplicationDelegateAdaptor(QuitDelegate.self) private var quitDelegate

    @StateObject private var batch = BatchQueue.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup(id: "main", for: URL.self) { $download in
            ContentView(downloadedFrom: download)
        }
        .defaultSize(width: 1280, height: 850)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(checker: quitDelegate.updateChecker)
            }
            CommandGroup(after: .newItem) {
                Button("Batch conversion…") { openWindow(id: "batch") }.keyboardShortcut("b")
                Button("Activity log…") { openWindow(id: "activity-log") }
            }
        }
        Window("Batch conversion", id: "batch") { BatchView(queue: batch).frame(minWidth: 660, minHeight: 380) }
            .defaultSize(width: 780, height: 500)
        Window("Activity log", id: "activity-log") { ActivityLogView() }
            .defaultSize(width: 850, height: 600)
        Settings {
            AppSettingsView()
        }
    }
}

private struct CheckForUpdatesButton: View {
    @ObservedObject var checker: AppUpdateChecker

    var body: some View {
        Button(checker.checkingForUpdates ? "Checking for Updates…" : "Check for Updates…") {
            Task { await checker.checkForUpdates() }
        }
        .disabled(checker.checkingForUpdates)
    }
}

/// In-memory diagnostics shared by the main windows; retained until cleared or quit.
@MainActor final class ActivityLog: ObservableObject {
    static let shared = ActivityLog()
    struct Entry: Identifiable {
        let id = UUID()
        let date = Date()
        let message: String
        let needsSettings: Bool
        var title: String { String(message.split(separator: "\n", maxSplits: 1).first ?? "Error") }
        var text: String { "\(date.formatted())\n\n\(message)" }
    }
    @Published private(set) var entries: [Entry] = []
    @Published var selectedID: UUID?
    func record(_ message: String, needsSettings: Bool) {
        let entry = Entry(message: message, needsSettings: needsSettings)
        entries.insert(entry, at: 0)
        entries = Array(entries.prefix(10))
        selectedID = entry.id
    }
    func clear() { entries = []; selectedID = nil }
}

private struct ActivityLogView: View {
    @ObservedObject private var log = ActivityLog.shared
    @Environment(\.openSettings) private var openSettings
    @AppStorage(SettingsTab.preferenceKey) private var settingsTab = SettingsTab.general
    @State private var saveError: String?
    private var entry: ActivityLog.Entry? { log.entries.first { $0.id == log.selectedID } }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Activity log").font(.title2.bold())
                Spacer()
                if entry?.needsSettings == true {
                    Button("Open Settings…") { settingsTab = .general; openSettings() }
                }
                Button("Copy") {
                    guard let entry else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entry.text, forType: .string)
                }.disabled(entry == nil)
                Button("Save…", action: save).disabled(entry == nil)
                Button("Clear") { log.clear() }.disabled(log.entries.isEmpty)
            }
            if !log.entries.isEmpty {
                Picker("Report", selection: $log.selectedID) {
                    ForEach(log.entries) { item in
                        Text("\(item.date.formatted(date: .omitted, time: .standard)) — \(item.title)")
                            .lineLimit(1).tag(Optional(item.id))
                    }
                }
            }
            if let saveError { Text(saveError).foregroundStyle(.red).textSelection(.enabled) }
            ScrollView([.vertical, .horizontal]) {
                Text(entry?.text ?? "No errors recorded in this app session.")
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(12)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.background).border(.separator)
            Text("Keeps the latest 10 reports until you clear them or quit. Save a report to keep it.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(20).frame(minWidth: 650, minHeight: 380)
    }
    private func save() {
        guard let entry else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "BIDSwiz-error-log.txt"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try entry.text.write(to: url, atomically: true, encoding: .utf8)
                saveError = nil
            } catch { saveError = "Could not save report: " + error.localizedDescription }
        }
    }
}
