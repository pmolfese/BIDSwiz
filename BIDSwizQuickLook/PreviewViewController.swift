// Adapted from EVAQuickLook by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import AppKit
import QuickLookUI
import SwiftUI

final class PreviewViewController: NSViewController, QLPreviewingController {
    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 960, height: 680))
    }

    func preparePreviewOfFile(at url: URL) async throws {
        view.subviews.forEach { $0.removeFromSuperview() }
        let model = try await Task.detached(priority: .userInitiated) {
            try NIfTIQuickLookReader.read(from: url)
        }.value
        try Task.checkCancellation()
        let hosting = NSHostingView(rootView: NIfTIPreviewView(model: model))
        hosting.frame = view.bounds
        hosting.autoresizingMask = [.width, .height]
        view.addSubview(hosting)
        preferredContentSize = NSSize(width: 960, height: 680)
    }
}
