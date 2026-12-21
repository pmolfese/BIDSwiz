// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI

@MainActor struct SourceActions {
    let catalog: URL?
    let closeCatalog: () -> Void
    let review: ((any RemoteStudy, [any RemoteStudy]) -> Void)?
    let addToBatch: ([any RemoteStudy]) -> Void
    let downloaded: (URL) -> Void
}

/// Bundled sources supply their own browser and preference panel. Conversion
/// receives only a temporary directory through the RemoteStudy contract.
@MainActor struct SourcePlugin: Identifiable {
    let id: String
    let name: String
    let icon: String
    let catalogExtensions: Set<String>
    let settings: () -> AnyView
    let browser: (SourceActions) -> AnyView

    static let localID = "local"
    static let downloadedID = "downloaded"
    static let bundled = [
        SourcePlugin(id: "xnat", name: "XNAT", icon: "server.rack", catalogExtensions: ["xcat"],
                     settings: { AnyView(XNATPreferences()) },
                     browser: { AnyView(XNATBrowser(actions: $0)) })
    ]

    static func catalog(in urls: [URL]) -> (SourcePlugin, URL)? {
        for url in urls {
            if let plugin = bundled.first(where: { $0.catalogExtensions.contains(url.pathExtension.lowercased()) }) {
                return (plugin, url)
            }
        }
        return nil
    }
}
