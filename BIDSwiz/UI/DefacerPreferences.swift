// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI

struct DefacerPreferences: View {
    @AppStorage(Defacer.preferenceKey) private var enabled = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsGroup {
                Toggle(isOn: $enabled) {
                    SettingsLabel(title: "Deface T1w images on export",
                                  detail: "Applies to new conversions and batches on this Mac.")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.toggleStyle(.switch)
                .accessibilityLabel("Deface T1w images on export")
            }
            if enabled {
                SettingsGroup(title: "Export locations") {
                    location("Defaced images", detail: "Ready for review", path: "anat/", isPrivate: false)
                    Divider()
                    location("Private originals", detail: "Image, JSON and preview", path: Defacer.originals,
                             isPrivate: true)
                }
                Label {
                    SettingsLabel(title: "Keep originals private",
                                  detail: "Exclude \(Defacer.originals) before sharing. The review PNG also shows the original face.")
                } icon: { Image(systemName: "lock.fill").foregroundStyle(Color.settingsTeal).frame(width: 18) }
                Label {
                    SettingsLabel(title: "Review every result",
                                  detail: "Check for visible facial features and lost brain tissue. Review metadata separately.")
                } icon: { Image(systemName: "eye").foregroundStyle(.secondary) }
            } else {
                Label {
                    SettingsLabel(title: "Defacer is off",
                                  detail: "New T1w exports will retain facial features. Existing files stay unchanged.")
                } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
            Divider()
            DisclosureGroup("How Defacer works") {
                Text("BIDSwiz aligns each included T1w volume to a head template and zeros the face and ears on the original grid. If alignment fails, the export or batch row stops. Other scan types and saved protocols stay unchanged.")
                    .font(.callout).foregroundStyle(.secondary).padding(.top, 6)
            }.foregroundStyle(Color.accentColor)
        }
    }

    private func location(_ title: String, detail: String, path: String, isPrivate: Bool) -> some View {
        HStack(spacing: 11) {
            Image(systemName: "folder").font(.title2)
                .overlay(alignment: .bottomTrailing) {
                    if isPrivate {
                        Image(systemName: "lock.fill").font(.caption)
                            .padding(1).background(in: Circle()).offset(x: 3, y: 3)
                    }
                }
                .foregroundStyle(isPrivate ? Color.settingsTeal : .blue).frame(width: 22)
            SettingsLabel(title: title, detail: detail)
            Spacer()
            Text(path).font(.callout.monospaced()).textSelection(.enabled)
        }
    }
}
