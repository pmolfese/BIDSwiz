// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI

extension Color {
    static let settingsTeal = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .systemMint : NSColor(srgbRed: 0, green: 0.48, blue: 0.45, alpha: 1)
    })
}

// Keep the stored tab and plug-in keys used by shortcuts elsewhere in the app.
enum SettingsTab: String {
    case general, protocols, plugins
    static let preferenceKey = "settingsTab"
    static let pluginKey = "selectedPlugin"
}

@MainActor private struct SettingsItem: Identifiable {
    let id: String
    let tab: SettingsTab
    let title: String
    let subtitle: String
    let symbol: String
    let tint: Color
    let content: @MainActor () -> AnyView

    static let general = Self(id: "general", tab: .general, title: "General", subtitle: "BIDSwiz settings",
                              symbol: "gearshape", tint: Color(red: 0.41, green: 0.45, blue: 0.51)) {
        AnyView(ConverterSettingsView())
    }
    static let protocols = Self(id: "protocols", tab: .protocols, title: "Saved Protocols", subtitle: "Recent configurations",
                                symbol: "list.bullet", tint: Color(red: 0.49, green: 0.30, blue: 0.87)) {
        AnyView(ProtocolPreferences())
    }
    static let defacer = Self(id: "defacer", tab: .plugins, title: "Defacer", subtitle: "T1w image privacy",
                              symbol: "faceid", tint: Color(red: 0, green: 0.54, blue: 0.50)) {
        AnyView(DefacerPreferences())
    }
    static let quickLook = Self(id: "quickLook", tab: .plugins, title: "Quick Look", subtitle: "NIfTI previews in Finder",
                                symbol: "eye", tint: .indigo) {
        AnyView(QuickLookPreferences())
    }
    static let plugins = SourcePlugin.bundled.map { source in
        Self(id: source.id, tab: .plugins, title: source.name, subtitle: "Remote DICOM import",
             symbol: source.icon, tint: .blue) { source.settings() }
    } + [.defacer, .quickLook]

    func icon(size: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.58, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: size / 4))
            .shadow(color: .black.opacity(0.13), radius: 1, y: 1)
            .accessibilityHidden(true)
    }
}

struct AppSettingsView: View {
    @AppStorage(SettingsTab.preferenceKey) private var tab = SettingsTab.general
    @AppStorage(SettingsTab.pluginKey) private var pluginID = SettingsItem.plugins.first?.id ?? ""
    @FocusState private var focusedItem: String?
    @Environment(\.colorScheme) private var colorScheme

    private var selection: SettingsItem {
        switch tab {
        case .general: .general
        case .protocols: .protocols
        case .plugins: SettingsItem.plugins.first { $0.id == pluginID } ?? .general
        }
    }

    private func select(_ item: SettingsItem) {
        if item.tab == .plugins { pluginID = item.id }
        tab = item.tab
        focusedItem = item.id
    }

    var body: some View {
        if #available(macOS 15, *) {
            panes.toolbar(removing: .title)
        } else {
            panes.navigationTitle("")
        }
    }

    private var panes: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    row(.general)
                    row(.protocols)
                    Text("Plug-ins").font(.caption.bold()).foregroundStyle(.secondary)
                        .padding(.leading, 9).padding(.top, 21).padding(.bottom, 4)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(SettingsItem.plugins) { row($0) }
                }
                .padding(.horizontal, 10).padding(.top, 58)
            }
            .frame(width: 184)
            .background(colorScheme == .dark ? Color(white: 0.17) : Color(red: 0.92, green: 0.93, blue: 0.94))
            .onMoveCommand { direction in
                let items = [SettingsItem.general, .protocols] + SettingsItem.plugins
                guard direction == .up || direction == .down,
                      let index = items.firstIndex(where: { $0.id == focusedItem }) else { return }
                let next = index + (direction == .up ? -1 : 1)
                if items.indices.contains(next) { select(items[next]) }
            }
            Divider().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 19) {
                    header
                    selection.content()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(23)
            }
            .id(selection.id)
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(width: 706, height: 520)
        .toolbarBackground(.hidden, for: .windowToolbar)
        .background(colorScheme == .dark ? Color(white: 0.13) : Color(white: 0.97))
    }

    private func row(_ item: SettingsItem) -> some View {
        let selected = selection.id == item.id
        return Button { select(item) } label: {
            HStack(spacing: 9) {
                item.icon(size: 24)
                Text(item.title).fontWeight(selected ? .semibold : .regular)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focusedItem, equals: item.id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var header: some View {
        HStack(spacing: 12) {
            selection.icon(size: 47)
            VStack(alignment: .leading, spacing: 2) {
                Text(selection.title).font(.system(size: 22, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text(selection.subtitle).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if selection.id == SettingsItem.defacer.id {
                badge("Experimental", tint: colorScheme == .dark ? .orange : Color(red: 0.65, green: 0.32, blue: 0))
            } else if selection.id == "xnat" {
                badge("Read-only", tint: Color.settingsTeal)
                    .help("BIDSwiz enforces read-only access to study data. Your XNAT account permissions stay the same.")
            }
        }
    }

    private func badge(_ title: String, tint: Color) -> some View {
        Text(title).font(.caption.bold()).foregroundStyle(tint)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
    }
}

struct SettingsGroup<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    var title: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title { Text(title).font(.headline).accessibilityAddTraits(.isHeader) }
            VStack(alignment: .leading, spacing: 12, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(13)
                .background(colorScheme == .dark ? Color(white: 0.18) : .white, in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.primary.opacity(0.12)))
        }
    }
}

struct SettingsLabel: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ProtocolPreferences: View {
    @ObservedObject private var recent = RecentProtocols.shared

    var body: some View {
        Group {
            if recent.paths.isEmpty {
                ContentUnavailableView("No saved protocols", systemImage: "list.bullet",
                                       description: Text("Protocols you save or open in BIDSwiz appear here."))
                    .frame(minHeight: 300)
            } else {
                Text("Removing a protocol from the menu keeps its file on disk.").foregroundStyle(.secondary)
                SettingsGroup {
                    ForEach(recent.paths, id: \.self) { path in
                        if path != recent.paths.first { Divider() }
                        HStack {
                            VStack(alignment: .leading) {
                                Text(URL(fileURLWithPath: path).lastPathComponent)
                                Text(path).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle).help(path)
                            }
                            Spacer()
                            Button("Remove from Menu") { recent.remove(path) }
                                .accessibilityLabel("Remove " + path + " from menu")
                        }
                    }
                }
            }
        }
        .task { await recent.pruneMissing() }
    }
}
