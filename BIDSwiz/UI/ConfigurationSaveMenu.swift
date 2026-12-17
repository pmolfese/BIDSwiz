//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import SwiftUI
import UniformTypeIdentifiers

enum ConfigurationFormat: CaseIterable {
    case native, dcm2bids, heudiconv

    var title: String {
        switch self {
        case .native: "BIDSwiz protocol"
        case .dcm2bids: "dcm2bids 3.x configuration"
        case .heudiconv: "HeuDiConv heuristic"
        }
    }

    var suffix: String {
        switch self {
        case .native: ".bidswiz.json"
        case .dcm2bids: ".dcm2bids.json"
        case .heudiconv: ".py"
        }
    }

    func filename(for name: String) -> String {
        let suffixes = Self.allCases.map(\.suffix) + [".json"]
        let previous = suffixes.first { name.lowercased().hasSuffix($0) }
        let stem = name.dropLast(previous?.count ?? 0)
        return (stem.isEmpty ? "Untitled protocol" : String(stem)) + suffix
    }
}

struct ConfigurationSaveMenu: View {
    let save: (ConfigurationFormat) -> Void
    var body: some View {
        Menu("Save configuration…") {
            ForEach(ConfigurationFormat.allCases, id: \.self) { format in
                Button(format.title + " (" + format.suffix + ")…") { save(format) }
            }
        }.fixedSize()
    }
}

@MainActor final class ConfigurationSaveOptions: NSObject {
    let script = NSButton(checkboxWithTitle: "Save a companion script", target: nil, action: nil)
    let language = NSPopUpButton()
    var companion: ExternalCommand.ScriptLanguage? {
        guard script.state == .on else { return nil }
        return language.indexOfSelectedItem == 0 ? .python : .zsh
    }

    init(panel: NSSavePanel, format: ConfigurationFormat, name: String) {
        super.init()
        panel.title = "Save " + format.title
        panel.allowedContentTypes = format == .heudiconv ? [.pythonScript] : [.json]
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = format.filename(for: name)
        guard format != .native else { return }

        language.addItems(withTitles: ["Python 3 (.py)", "zsh (.zsh)"])
        language.setAccessibilityLabel("Companion script language")
        language.isEnabled = false
        script.target = self
        script.action = #selector(scriptChanged)
        let row = NSStackView(views: [script, language])
        let message = format == .dcm2bids
            ? "Exports include rules and blip links. The optional script gives each session its own B0 identifiers."
            : "Exports include rules, saved recipes and automatic blip matching. The heuristic gives each session its own B0 identifiers."
        let note = NSTextField(wrappingLabelWithString: message)
        let accessory = NSStackView(views: [row, note])
        accessory.orientation = .vertical
        accessory.alignment = .leading
        accessory.spacing = 10
        accessory.edgeInsets = NSEdgeInsets(top: 14, left: 24, bottom: 14, right: 24)
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 504
        note.widthAnchor.constraint(equalToConstant: 504).isActive = true
        accessory.widthAnchor.constraint(equalToConstant: 552).isActive = true
        accessory.setFrameSize(NSSize(width: 552, height: 100))
        panel.contentMinSize = NSSize(width: max(panel.contentMinSize.width, 580), height: panel.contentMinSize.height)
        panel.accessoryView = accessory
    }

    @objc private func scriptChanged() { language.isEnabled = script.state == .on }
}
