//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import SwiftUI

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
            }
        }
        Window("Batch conversion", id: "batch") { BatchView(queue: batch).frame(minWidth: 660, minHeight: 380) }
            .defaultSize(width: 780, height: 500)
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
