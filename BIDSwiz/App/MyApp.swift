//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import SwiftUI

@main struct MyApp: App {
    @NSApplicationDelegateAdaptor(QuitDelegate.self) private var quitDelegate

    @StateObject private var batch = BatchQueue()
    @State private var checkingForUpdates = false
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .defaultSize(width: 1280, height: 850)
        .commands {
            CommandGroup(after: .appInfo) {
                Button(checkingForUpdates ? "Checking for Updates…" : "Check for Updates…") {
                    Task { await checkForUpdates() }
                }
                .disabled(checkingForUpdates)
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

    @MainActor private func checkForUpdates() async {
        guard !checkingForUpdates else { return }
        checkingForUpdates = true
        defer { checkingForUpdates = false }

        let alert = NSAlert()
        do {
            let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            switch try await GitHubRelease.check(installedVersion: installed) {
            case let .available(tag, page):
                alert.messageText = "BIDSwiz \(tag) is available"
                alert.informativeText = "Open the release page to read what’s new and download the update."
                alert.addButton(withTitle: "Open Release Page")
                alert.addButton(withTitle: "Later").keyEquivalent = "\u{1b}"
                if alert.runModal() == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(page)
                }
                return
            case .current:
                alert.messageText = "BIDSwiz is up to date"
                alert.informativeText = "You’re running BIDSwiz \(installed)."
            }
        } catch {
            alert.alertStyle = .warning
            alert.messageText = "Couldn’t check for updates"
            alert.informativeText = error.localizedDescription
        }
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
