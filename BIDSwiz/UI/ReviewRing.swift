// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI
import AppKit

/// A native drag source/destination inside the SwiftUI Table. Dragging elsewhere still selects table rows.
struct ReviewRing: NSViewRepresentable {
    let row: ReviewScanRow
    let dragIDs: [String]
    let linked: Bool
    let locations: ReviewRingLocations
    let armed: Bool
    let clicked: () -> Void
    let dropped: ([String]) -> Void

    func makeNSView(context: Context) -> RingButton { RingButton() }
    func updateNSView(_ button: RingButton, context: Context) {
        button.rowID = row.id
        button.locations = locations
        locations.views.setObject(button, forKey: row.id as NSString)
        button.linked = linked
        button.toolTip = linked ? "Click to inspect or break an association. Drag to add a connection." : "Drag to another ring, or click two rings to connect scans."
        button.ids = row.ids
        button.dragIDs = dragIDs
        button.armed = armed
        button.onClick = clicked
        button.onDrop = dropped
        button.setAccessibilityLabel("Connect series " + row.numbers + (row.isGroup ? ", all echoes" : ""))
        button.updateAppearance()
    }

    final class RingButton: NSButton, NSDraggingSource {
        static let pasteboardType = NSPasteboard.PasteboardType("org.bidswiz.review-series")
        weak var locations: ReviewRingLocations?
        var rowID = ""
        var linked = false
        override func layout() { super.layout(); locations?.canvas?.needsDisplay = true }
        var ids: [String] = []
        var dragIDs: [String] = []
        var onClick: (() -> Void)?
        var onDrop: (([String]) -> Void)?
        var armed = false
        private var targeted = false
        private var start: NSPoint?
        private var connector: Connector?

        init() {
            super.init(frame: .zero)
            title = ""
            isBordered = false
            imagePosition = .imageOnly
            target = self
            action = #selector(choose)
            toolTip = "Drag to another ring, or click two rings, to associate scans or group echoes."
            registerForDraggedTypes([Self.pasteboardType])
        }
        required init?(coder: NSCoder) { nil }
        @objc private func choose() { onClick?() }
        func updateAppearance() {
            image = NSImage(systemSymbolName: targeted || armed ? "circle.inset.filled" : linked ? "link.circle.fill" : "circle", accessibilityDescription: nil)
            contentTintColor = targeted || armed || linked ? .controlAccentColor : .secondaryLabelColor
        }
        override func mouseDown(with event: NSEvent) { start = event.locationInWindow }
        override func mouseUp(with event: NSEvent) {
            if start != nil, bounds.contains(convert(event.locationInWindow, from: nil)) { choose() }
            start = nil
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start, hypot(start.x - event.locationInWindow.x, start.y - event.locationInWindow.y) >= 3,
                  let data = try? JSONEncoder().encode(dragIDs) else { return }
            self.start = nil
            let item = NSPasteboardItem()
            item.setData(data, forType: Self.pasteboardType)
            let draggingItem = NSDraggingItem(pasteboardWriter: item)
            draggingItem.setDraggingFrame(bounds, contents: image)
            if let content = window?.contentView {
                let overlay = Connector(frame: content.bounds)
                overlay.autoresizingMask = [.width, .height]
                content.addSubview(overlay)
                overlay.start = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: overlay)
                overlay.end = overlay.convert(event.locationInWindow, from: nil)
                connector = overlay
            }
            beginDraggingSession(with: [draggingItem], event: event, source: self)
        }
        override func rightMouseDown(with event: NSEvent) { mouseDown(with: event) }
        override func rightMouseDragged(with event: NSEvent) { mouseDragged(with: event) }
        override func rightMouseUp(with event: NSEvent) { mouseUp(with: event) }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? .link : []
        }
        func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
            guard let window, let connector else { return }
            connector.end = connector.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
            connector.needsDisplay = true
        }
        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            connector?.removeFromSuperview()
            connector = nil
        }
        private func payload(_ sender: NSDraggingInfo) -> [String]? {
            guard let source = sender.draggingSource as? RingButton, source.window === window,
                  let data = sender.draggingPasteboard.data(forType: Self.pasteboardType),
                  let from = try? JSONDecoder().decode([String].self, from: data),
                  !from.isEmpty, Set(from).isDisjoint(with: ids) else { return nil }
            return from
        }
        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            targeted = payload(sender) != nil
            updateAppearance()
            return targeted ? .link : []
        }
        override func draggingExited(_ sender: NSDraggingInfo?) { targeted = false; updateAppearance() }
        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { payload(sender) != nil }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            targeted = false
            updateAppearance()
            guard let from = payload(sender) else { return false }
            onDrop?(from)
            return true
        }
    }

    private final class Connector: NSView {
        var start = NSPoint.zero, end = NSPoint.zero
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.controlAccentColor.setStroke()
            let curve = NSBezierPath()
            let bow = min(32, abs(end.y - start.y) / 2)
            curve.move(to: start)
            curve.curve(to: end, controlPoint1: NSPoint(x: start.x - bow, y: start.y),
                        controlPoint2: NSPoint(x: end.x - bow, y: end.y))
            curve.lineWidth = 2
            curve.stroke()
        }
    }
}
