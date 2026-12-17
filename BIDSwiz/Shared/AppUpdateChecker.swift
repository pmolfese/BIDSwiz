//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import AppKit
import Combine

@MainActor final class AppUpdateChecker: ObservableObject {
    static let launchPreferenceKey = "checkForUpdatesOnLaunch"

    @Published private(set) var checkingForUpdates = false

    private let checkRelease: @MainActor (String) async throws -> GitHubRelease.Update
    private let presentAlert: @MainActor (NSAlert) -> NSApplication.ModalResponse
    private let openPage: @MainActor (URL) -> Void

    init(checkRelease: @escaping @MainActor (String) async throws -> GitHubRelease.Update = GitHubRelease.check,
         presentAlert: @escaping @MainActor (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() },
         openPage: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.checkRelease = checkRelease
        self.presentAlert = presentAlert
        self.openPage = openPage
    }

    func checkOnLaunch(defaults: UserDefaults = .standard) async {
        guard defaults.bool(forKey: Self.launchPreferenceKey) else { return }
        await checkForUpdates(automatically: true)
    }

    func checkForUpdates(automatically: Bool = false) async {
        guard !checkingForUpdates else { return }
        checkingForUpdates = true
        defer { checkingForUpdates = false }

        let alert = NSAlert()
        do {
            let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            switch try await checkRelease(installed) {
            case let .available(tag, page):
                alert.messageText = "BIDSwiz \(tag) is available"
                alert.informativeText = "Open the release page to read what’s new and download the update."
                alert.addButton(withTitle: "Open Release Page")
                alert.addButton(withTitle: "Later").keyEquivalent = "\u{1b}"
                if presentAlert(alert) == .alertFirstButtonReturn {
                    openPage(page)
                }
                return
            case .current:
                guard !automatically else { return }
                alert.messageText = "BIDSwiz is up to date"
                alert.informativeText = "You’re running BIDSwiz \(installed)."
            }
        } catch {
            guard !automatically else { return }
            alert.alertStyle = .warning
            alert.messageText = "Couldn’t check for updates"
            alert.informativeText = error.localizedDescription
        }
        alert.addButton(withTitle: "OK")
        _ = presentAlert(alert)
    }
}
