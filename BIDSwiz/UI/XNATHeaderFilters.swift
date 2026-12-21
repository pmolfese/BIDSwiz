// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI

extension XNATColumn {
    // A sortable SwiftUI header only accepts text. An em and a half-em
    // reserve the button's space even when AppKit truncates the title.
    var headerTitle: String { "\u{2003}\u{2002}" + title }
}

struct XNATHeaderFilter: Identifiable {
    let column: XNATColumn
    let anchor: CGRect
    var id: XNATColumn { column }
}

/// Keep funnel clicks outside the native header's sort and drag gesture.
/// Only the buttons intercept input. All other hits go through to the table.
struct XNATHeaderFilters: NSViewRepresentable {
    @Binding var filters: XNATColumnFilters
    let enabled: Bool
    let open: (XNATHeaderFilter) -> Void

    func makeNSView(context: Context) -> Bridge {
        let bridge = Bridge()
        bridge.clipsToBounds = true
        return bridge
    }

    func updateNSView(_ view: Bridge, context: Context) {
        view.configuration = self
        view.scheduleLayout()
    }

    static func dismantleNSView(_ view: Bridge, coordinator: ()) {
        view.configuration = nil
        view.detach()
    }

    private final class FunnelButton: NSButton {
        var clearFilter: (() -> Void)?

        override func rightMouseDown(with event: NSEvent) {
            clearFilter?()
        }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) {
                clearFilter?()
            } else {
                super.mouseDown(with: event)
            }
        }
    }

    final class Bridge: NSView {
        var configuration: XNATHeaderFilters?
        private weak var header: NSTableHeaderView?
        private var buttons: [XNATColumn: FunnelButton] = [:]
        private var displayedFilters: XNATColumnFilters = [:]
        private var pending = false

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            let hit = super.hitTest(point)
            return hit === self ? nil : hit
        }
        override func viewDidMoveToWindow() {
            if window == nil { detach() } else { scheduleLayout() }
        }
        override func layout() {
            super.layout()
            scheduleLayout()
        }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            buttons.values.forEach { $0.removeFromSuperview() }
            buttons.removeAll()
            displayedFilters.removeAll()
            header = nil
        }

        @objc private func geometryChanged(_ notification: Notification) { scheduleLayout() }

        func scheduleLayout() {
            guard !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                self?.pending = false
                self?.syncButtons()
            }
        }

        private func findHeader() -> NSTableHeaderView? {
            guard let root = window?.contentView, !bounds.isEmpty else { return nil }
            let point = convert(NSPoint(x: bounds.midX, y: 12), to: root.superview)
            var hit = root.hitTest(point)
            while let view = hit {
                if let header = view as? NSTableHeaderView { return header }
                hit = view.superview
            }
            return nil
        }

        private func syncButtons() {
            guard let configuration, window != nil else { return }
            if header?.window !== window {
                detach()
                guard let found = findHeader(), let table = found.tableView else { return }
                header = found
                // SwiftUI can back a flat Table with an NSOutlineView, which
                // publishes its own column notifications.
                let events = table is NSOutlineView
                    ? [NSOutlineView.columnDidMoveNotification, NSOutlineView.columnDidResizeNotification]
                    : [NSTableView.columnDidMoveNotification, NSTableView.columnDidResizeNotification]
                for event in events {
                    NotificationCenter.default.addObserver(self, selector: #selector(geometryChanged(_:)),
                                                           name: event, object: table)
                }
                if let clip = found.superview {
                    clip.postsBoundsChangedNotifications = true
                    NotificationCenter.default.addObserver(self, selector: #selector(geometryChanged(_:)),
                                                           name: NSView.boundsDidChangeNotification, object: clip)
                }
            }
            guard let header, let table = header.tableView else { return }
            var visible = Set<XNATColumn>()
            for (index, native) in table.tableColumns.enumerated() where !native.isHidden {
                guard let column = XNATColumn.allCases.first(where: { $0.headerTitle == native.title }),
                      column != .use, column != .scanCount else { continue }
                let rect = convert(header.headerRect(ofColumn: index), from: header)
                guard rect.width >= 32 else { continue }
                visible.insert(column)
                let button = buttons[column] ?? FunnelButton()
                if button.superview !== self {
                    button.isBordered = false
                    button.imagePosition = .imageOnly
                    button.target = self
                    button.action = #selector(clicked(_:))
                    button.clearFilter = { [weak self] in
                        guard let configuration = self?.configuration, configuration.enabled,
                              configuration.filters[column] != nil else { return }
                        configuration.filters[column] = nil
                    }
                    button.identifier = .init("xnat.filter.\(column.rawValue)")
                    addSubview(button)
                    buttons[column] = button
                }
                let filter = configuration.filters[column]
                if button.toolTip == nil || displayedFilters[column] != filter {
                    let label = "Filter \(column.title)"
                    let detail = filter?.valueDescription
                    button.image = filter == nil ? Self.outline : Self.filled
                    button.contentTintColor = filter == nil ? .secondaryLabelColor : .controlAccentColor
                    button.toolTip = detail.map { "\(label)\n\($0)\nRight-click to clear this filter." } ?? label
                    button.setAccessibilityLabel(filter == nil ? label : "\(label) (active)")
                    button.setAccessibilityHelp(detail)
                }
                button.isEnabled = configuration.enabled
                button.frame = NSRect(x: rect.minX + 5, y: rect.midY - 10, width: 20, height: 20)
            }
            displayedFilters = configuration.filters
            for key in buttons.keys where !visible.contains(key) {
                buttons.removeValue(forKey: key)?.removeFromSuperview()
            }
        }

        @objc private func clicked(_ sender: NSButton) {
            guard let column = buttons.first(where: { $0.value === sender })?.key else { return }
            configuration?.open(.init(column: column, anchor: sender.frame))
        }

        private static let outline = funnel(filled: false)
        private static let filled = funnel(filled: true)

        private static func funnel(filled: Bool) -> NSImage {
            let image = NSImage(size: NSSize(width: 14, height: 14), flipped: true) { _ in
                let path = NSBezierPath()
                path.move(to: .init(x: 1.5, y: 2))
                path.line(to: .init(x: 12.5, y: 2))
                path.line(to: .init(x: 8.5, y: 7.5))
                path.line(to: .init(x: 8.5, y: 11))
                path.line(to: .init(x: 5.5, y: 12.5))
                path.line(to: .init(x: 5.5, y: 7.5))
                path.close()
                path.lineJoinStyle = .round
                path.lineWidth = 1.3
                NSColor.black.set()
                if filled { path.fill() }
                path.stroke()
                return true
            }
            image.isTemplate = true
            return image
        }
    }
}
