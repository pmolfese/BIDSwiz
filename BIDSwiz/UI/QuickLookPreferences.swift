// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI
import Combine

@MainActor final class QuickLookSettings: ObservableObject {
    static let shared = QuickLookSettings()
    @Published private(set) var enabled: Bool?
    @Published private(set) var updating = false
    @Published private(set) var error: String?

    func refresh(enabled: Bool? = nil) async {
        guard !updating, let appID = Bundle.main.bundleIdentifier else { return }
        updating = true
        error = nil
        defer { updating = false }
        do {
            self.enabled = try await Task.detached(priority: .utility) {
                let extensionSettings = NIfTIQuickLook(identifier: appID + ".quicklook")
                // Launch Services can take several seconds to discover a new extension.
                for delay in [1, 2, 4] {
                    do {
                        return try extensionSettings.configure(enabled: enabled)
                    } catch NIfTIQuickLook.Failure.unregistered {
                        try await Task.sleep(for: .seconds(delay))
                    }
                }
                return try extensionSettings.configure(enabled: enabled)
            }.value
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct QuickLookPreferences: View {
    @ObservedObject private var settings = QuickLookSettings.shared

    var body: some View {
        SettingsGroup {
            Toggle(isOn: Binding(get: { settings.enabled ?? false }, set: { enabled in
                Task { await settings.refresh(enabled: enabled) }
            })) {
                SettingsLabel(title: "Use BIDSwiz for NIfTI previews",
                              detail: "Select a .nii or .nii.gz file in Finder and press Space to see three center slices and image details. For 4D scans, the preview shows the first volume.")
            }
            .toggleStyle(.switch)
            .disabled(settings.updating || settings.enabled == nil)
            Divider()
            Text("BIDSwiz starts with previews off if another NIfTI Quick Look provider is available. This switch only changes the BIDSwiz extension.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if settings.updating {
                ProgressView("Checking Quick Look…").controlSize(.small)
            } else if let message = settings.error {
                Text(message).foregroundStyle(.secondary)
                Button("Try Again") { Task { await settings.refresh() } }
            }
        }
        .task { await settings.refresh() }
    }
}
