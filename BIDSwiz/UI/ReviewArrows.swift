// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import AppKit
import SwiftUI

/// Review connects acquisitions. Each link retains the image pairs it represents.
struct ReviewArrows {
    enum Style: Hashable { case directed, shared, pending }
    struct Route: Hashable {
        let source: Int, target: Int
        let style: Style
    }
    struct Link: Identifiable {
        struct ID: Hashable {
            let sources: [Int]
            let target: Int?
            let style: Style
        }
        let id: ID
        let title: String
        let pairs: [AssociationPair]
    }

    let routes: [Route]
    let linksByRow: [String: [Link]]

    init(rows: [ReviewScanRow], board: AssociationPairings) {
        var indices = [String: Int]()
        for (index, row) in rows.enumerated() where row.parent == nil {
            for scan in row.ids { indices[scan] = index }
        }

        var paths = Set<Route>()
        var grouped = [Link.ID: [AssociationPair]]()
        var order = [Link.ID]()
        let pending = Set(board.entries.filter(\.awaitingRoles).map(\.id))
        for pair in board.runs.flatMap(\.pairs) {
            guard let target = indices[pair.target] else { continue }
            let sources = Set(pair.sources.compactMap { indices[$0] }).sorted()
            let peers = pair.sources.contains(pair.target)
            let style: Style = pending.contains(pair.id.owner) ? .pending : peers ? .shared : .directed
            let key = Link.ID(sources: sources, target: peers ? nil : target, style: style)
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(pair)
            for source in sources where source != target {
                paths.insert(Route(source: style == .directed ? source : min(source, target),
                                   target: style == .directed ? target : max(source, target), style: style))
            }
        }
        func label(_ index: Int) -> String {
            let row = rows[index]
            return "S" + row.numbers + " · " + AssociationPairings.scanName(row.scan)
        }
        var byRow = [String: [Link]]()
        for key in order {
            let sourceNames = key.sources.map(label)
            let title = key.target.map { sourceNames.joined(separator: ", ") + (key.style == .pending ? " — " : " → ") + label($0) }
                ?? sourceNames.joined(separator: " ↔ ")
            let link = Link(id: key, title: title, pairs: grouped[key]!)
            var endpoints = Set(key.sources)
            if let target = key.target { endpoints.insert(target) }
            for index in endpoints { byRow[rows[index].id, default: []].append(link) }
        }
        linksByRow = byRow
        routes = paths.sorted { ($0.source, $0.target) < ($1.source, $1.target) }
    }
}

@MainActor final class ReviewRingLocations {
    let views = NSMapTable<NSString, ReviewRing.RingButton>.strongToWeakObjects()
    weak var canvas: ReviewArrowCanvas.Drawing?
}

struct ReviewArrowCanvas: NSViewRepresentable {
    let rows: [ReviewScanRow]
    let routes: [ReviewArrows.Route]
    let locations: ReviewRingLocations

    func makeNSView(context: Context) -> Drawing { Drawing() }
    func updateNSView(_ view: Drawing, context: Context) {
        view.rowIDs = rows.map(\.id)
        view.routes = routes
        view.locations = locations
        locations.canvas = view
        view.needsDisplay = true
    }

    final class Drawing: NSView {
        var rowIDs: [String] = []
        var routes: [ReviewArrows.Route] = []
        weak var locations: ReviewRingLocations?
        private weak var lastTable: NSTableView?
        private weak var clip: NSClipView?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var isOpaque: Bool { false }
        @objc private func scrolled() { needsDisplay = true }
        override func draw(_ dirtyRect: NSRect) {
            guard let locations else { return }
            var table: NSTableView?
            var centers: [Int: CGPoint] = [:]
            for (i, id) in rowIDs.enumerated() {
                guard let ring = locations.views.object(forKey: id as NSString), ring.window === window, ring.rowID == id else { continue }
                if table == nil {
                    var parent = ring.superview
                    while parent != nil, !(parent is NSTableView) { parent = parent?.superview }
                    table = parent as? NSTableView
                }
                guard table?.row(for: ring) == i else { continue }
                centers[i] = ring.convert(CGPoint(x: ring.bounds.midX - 6, y: ring.bounds.midY), to: self)
            }
            guard let table = table ?? lastTable, table.window === window, let scroll = table.enclosingScrollView,
                  table.numberOfColumns > 0 else { return }
            lastTable = table
            if clip !== scroll.contentView {
                NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
                clip = scroll.contentView
                scroll.contentView.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
            }
            let viewport = convert(scroll.contentView.bounds, from: scroll.contentView)
            NSBezierPath(rect: viewport).addClip()
            let column = convert(table.rect(ofColumn: 0), from: table)
            NSColor.separatorColor.setFill()
            NSRect(x: column.maxX, y: viewport.minY, width: 1 / (window?.backingScaleFactor ?? 1), height: viewport.height).fill()
            guard !routes.isEmpty, let x = centers.values.first?.x else { return }
            func point(_ row: Int) -> CGPoint {
                if let center = centers[row] { return center }
                return CGPoint(x: x, y: convert(table.rect(ofRow: row), from: table).midY)
            }
            var occupied: [Int] = []
            let ordered = routes.sorted { min($0.source, $0.target) < min($1.source, $1.target) }
            for route in ordered where max(route.source, route.target) < table.numberOfRows {
                let low = min(route.source, route.target), high = max(route.source, route.target)
                let lane = occupied.firstIndex(where: { $0 < low }) ?? occupied.count
                if lane == occupied.count { occupied.append(high) } else { occupied[lane] = high }
                let a = point(route.source), b = point(route.target)
                let bend = max(viewport.minX + 2, min(a.x, b.x) - CGFloat(8 + min(lane, 4) * 3))
                let sign: CGFloat = a.y < b.y ? 1 : -1
                let line = NSBezierPath()
                line.move(to: a)
                line.curve(to: CGPoint(x: bend, y: a.y + 5 * sign), controlPoint1: CGPoint(x: bend, y: a.y), controlPoint2: CGPoint(x: bend, y: a.y))
                line.line(to: CGPoint(x: bend, y: b.y - 5 * sign))
                line.curve(to: b, controlPoint1: CGPoint(x: bend, y: b.y), controlPoint2: CGPoint(x: bend, y: b.y))
                if route.style == .pending { line.setLineDash([3, 3], count: 2, phase: 0) }
                let ink: NSColor = route.style == .pending ? .secondaryLabelColor : .controlAccentColor
                NSColor.windowBackgroundColor.setStroke()
                line.lineWidth = 3.5; line.stroke()
                ink.setStroke()
                line.lineWidth = 1.7; line.stroke()
                if route.style != .pending {
                    for tip in route.style == .shared ? [a, b] : [b] {
                        let arrow = NSBezierPath()
                        arrow.move(to: tip)
                        arrow.line(to: CGPoint(x: tip.x - 5, y: tip.y - 3.5))
                        arrow.line(to: CGPoint(x: tip.x - 5, y: tip.y + 3.5))
                        arrow.close()
                        ink.setFill(); arrow.fill()
                    }
                }
            }
        }
    }
}
