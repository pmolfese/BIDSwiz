//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.


import AppKit
import SwiftUI

@main struct ReviewNavigationTests {
    private final class SampleSource: RemoteStudy {
        let sourceID = "example:1"
        let title = "Example study"
        var staged: URL?
        func download(into directory: URL, progress: NativeProgress) async throws -> DownloadExport? {
            staged = directory
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for slice in 0..<8 {
                try ImageFixture.dicom(slice: slice).write(to: directory.appendingPathComponent("\(slice).dcm"))
            }
            return nil
        }
    }

    @MainActor static func checkSources() async throws {
        let store = AppStore()
        precondition(store.sourceID == SourcePlugin.localID)
        let catalog = URL(fileURLWithPath: "/sample.XCAT")
        store.importURLs([catalog])
        precondition(store.sourceID == "xnat" && store.catalogURL == catalog && !store.busy)
        store.catalogURL = nil
        let source = SampleSource()
        let batch = BatchQueue()
        batch.addStudies([source, source])
        precondition(batch.rows.count == 1 && batch.rows[0].title == source.title && source.staged == nil)
        guard !store.converterUnavailable else { return }
        store.startImport([], remote: source)
        for _ in 0..<500 where store.busy { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(!store.busy && store.error == nil && store.page == "Review series", store.error ?? "Import failed")
        precondition(store.workspace.series.count == 1 && store.workspace.inputPaths == [])
        precondition(!FileManager.default.fileExists(atPath: source.staged!.path))
        let image = try store.workspace.series[0].cachedImageURL()
        precondition(FileManager.default.fileExists(atPath: image.path))
    }

    @MainActor static func checkSettingsSidebar(window: NSWindow) async throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("plugins", forKey: SettingsTab.preferenceKey)
        defaults.set("defacer", forKey: SettingsTab.pluginKey)
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        let host = NSHostingView(rootView: AppSettingsView().defaultAppStorage(defaults))
        window.contentView = host
        defer { window.contentView = nil }
        try await Task.sleep(for: .milliseconds(300))
        func controls(_ node: AnyObject, depth: Int = 0) -> [AnyObject] {
            guard depth < 10 else { return [] }
            return [node] + (node.accessibilityChildren?() ?? []).flatMap { controls($0 as AnyObject, depth: depth + 1) }
        }
        func press(_ title: String) async throws {
            let nodes = controls(host)
            guard let item = nodes.first(where: { label($0) == title && $0.accessibilityRole?() != .staticText }) else {
                fatalError("Missing \(title) in \(nodes.map(label))")
            }
            _ = item.accessibilityPerformPress?()
            try await Task.sleep(for: .milliseconds(250))
        }
        precondition(!defaults.bool(forKey: Defacer.preferenceKey))
        try await press("Deface T1w images on export")
        precondition(defaults.bool(forKey: Defacer.preferenceKey))
        try await press("Saved Protocols")
        precondition(defaults.string(forKey: SettingsTab.preferenceKey) == "protocols")
        try await press("General")
        precondition(defaults.string(forKey: SettingsTab.preferenceKey) == "general")
        try await press("XNAT")
        precondition(defaults.string(forKey: SettingsTab.preferenceKey) == "plugins")
        precondition(defaults.string(forKey: SettingsTab.pluginKey) == "xnat")
        try await press("Defacer")
        precondition(defaults.string(forKey: SettingsTab.pluginKey) == "defacer")
        precondition(defaults.bool(forKey: Defacer.preferenceKey))
        defaults.set("xnat", forKey: SettingsTab.pluginKey)
        try await Task.sleep(for: .milliseconds(250))
        precondition(controls(host).contains { label($0) == "Add server…" })
        print("Passed sidebar navigation, saved selection, Defacer switch and XNAT shortcut checks.")
    }

    @MainActor static func checkXNATSignIn(window: NSWindow) async throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = XNATSite(id: UUID(), name: "Lab A", base: URL(string: "https://a.example/xnat")!,
                             account: "alice", remembered: false)
        let second = XNATSite(id: UUID(), name: "Lab B", base: URL(string: "https://b.example")!,
                              account: "bob", remembered: true)
        defaults.set(try JSONEncoder().encode([first, second]), forKey: "xnat.servers.v1")
        let settings = XNATSettings(defaults: defaults)
        let host = NSHostingView(rootView: XNATPreferences(settings: settings).padding())
        window.contentView = host
        defer { window.contentView = nil }
        func fields(in view: NSView) -> [NSTextField] {
            if let field = view as? NSTextField, field.isBezeled { return [field] }
            return view.subviews.flatMap { fields(in: $0) }
        }
        try await Task.sleep(for: .milliseconds(350))
        func check(_ title: String, site: XNATSite?) async throws {
            let source: AnyObject
            if let site {
                source = elements(host).first { $0.accessibilityRole?() == .group && label($0) == site.name }!
            } else { source = host }
            _ = button(title, in: source).accessibilityPerformPress?()
            try await Task.sleep(for: .milliseconds(450))
            let sheet = window.attachedSheet!.contentView!
            let inputs = fields(in: sheet)
            let values = inputs.filter { !($0 is NSSecureTextField) }.map(\.stringValue)
            precondition(values == [site?.base.absoluteString ?? "", site?.name ?? "", site?.account ?? ""])
            precondition(inputs[0].isEnabled == (site == nil))
            let password = inputs.first { $0 is NSSecureTextField }!
            precondition(password.stringValue.isEmpty)
            _ = button("Cancel", in: sheet).accessibilityPerformPress?()
            try await Task.sleep(for: .milliseconds(400))
        }
        try await check("Sign in…", site: first)
        try await check("Update sign-in…", site: second)
        try await check("Add server…", site: nil)
        try await check("Sign in…", site: first)
        precondition(settings.sites == [first, second])
        print("Passed XNAT sign-in, account switching and blank new server checks.")
    }

    @MainActor static func checkXNATScans(window: NSWindow) async throws {
        let lists = XNATScanLists()
        let session = XNATSession(id: "E1", label: "Example", scans: ["1", "2", "10"])
        let other = XNATSession(id: "E2", label: "Second", scans: ["1"])
        var selection = XNATSelection()
        let view = XNATSessionTable(sessions: [session, other], catalog: false, connection: nil, lists: lists,
            selection: Binding(get: { selection }, set: { selection = $0 }),
            columns: .constant(.init()), sort: .constant([.initial(.added)]))
        let host = NSHostingView(rootView: view)
        window.contentView = host
        defer { window.contentView = nil }
        func table(_ node: NSView) -> NSTableView? {
            (node as? NSTableView) ?? node.subviews.compactMap(table).first
        }
        try await Task.sleep(for: .milliseconds(300))
        let native = table(host)!
        func click(_ row: Int, role: NSAccessibility.Role) async throws {
            let cell = native.view(atColumn: 0, row: row, makeIfNecessary: true)!
            func cellControls(_ node: AnyObject, depth: Int = 0) -> [AnyObject] {
                guard depth < 8 else { return [] }
                return [node] + (node.accessibilityChildren?() ?? []).flatMap { cellControls($0 as AnyObject, depth: depth + 1) }
            }
            let controls = cellControls(cell)
            guard let control = controls.first(where: { $0.accessibilityRole?() == role }) else {
                fatalError("Missing \(role) on row \(row): \(controls.map(label))")
            }
            _ = control.accessibilityPerformPress?()
            try await Task.sleep(for: .milliseconds(220))
        }
        precondition(native.numberOfRows == 2 && lists.loaded.isEmpty)
        try await click(0, role: .button)
        precondition(native.numberOfRows == 5)
        try await click(2, role: .checkBox)
        precondition(selection.chosen(from: [session]).first?.scans == ["2"])
        let chosen = selection.chosen(from: [session])[0]
        try await click(0, role: .button)
        precondition(native.numberOfRows == 2 && selection.subsets["E1"] == ["2"])
        try await click(0, role: .button)
        precondition(lists.rows([other, session]).map(\.id) == ["E2", "E1", "E1/1", "E1/2", "E1/10"])
        try await click(0, role: .checkBox)
        precondition(selection.chosen(from: [session]).first?.scans == session.scans)
        let site = XNATSite(id: UUID(), name: "Lab", base: URL(string: "https://example.invalid")!, account: "demo", remembered: false)
        let connection = XNATConnection(base: site.base)
        let batch = BatchQueue()
        let study = XNATStudy(site: site, session: chosen, connection: connection)
        batch.addStudies([study, study, XNATStudy(site: site, session: session, connection: connection)])
        precondition(batch.rows.count == 2 && batch.rows[0].title.hasSuffix("Scan 2"))
        lists.reset()
        precondition(lists.loaded.isEmpty && lists.expanded.isEmpty)
        print("Passed nested XNAT scan selection, disclosure and batch checks.")
    }

    @MainActor static func checkXNATHeaderFilters(window: NSWindow) async throws {
        var opened: XNATHeaderFilter?
        var updated: XNATColumnFilters?
        let rows = [XNATSession(id: "E1", label: "MR1", project: "Demo")]
        func table(_ filters: XNATColumnFilters, enabled: Bool = true) -> some View {
            Table(rows, sortOrder: .constant([XNATSessionSort(.project)])) {
                TableColumn(XNATColumn.project.headerTitle, sortUsing: XNATSessionSort(.project)) { Text($0.project) }
                TableColumn(XNATColumn.label.headerTitle, sortUsing: XNATSessionSort(.label)) { Text($0.label) }
            }.overlay {
                XNATHeaderFilters(filters: Binding(get: { filters }, set: { updated = $0 }),
                                  enabled: enabled) { opened = $0 }
            }.padding()
        }
        let projects: XNATColumnFilter = .values(["Lab", "Demo", "", "Pilot"])
        precondition(projects.compactDescription == "4 values")
        precondition(XNATColumnFilter.dates(from: "2026-04-12", through: "2026-04-20").valueDescription == "2026-04-12 – 2026-04-20")
        precondition(XNATColumnFilter.dates(from: "2026-04-12", through: "2026-04-12").valueDescription == "2026-04-12")
        let host = NSHostingView(rootView: table([.project: projects]))
        window.contentView = host
        defer { window.contentView = nil }
        try await Task.sleep(for: .milliseconds(300))
        func findTable(_ view: NSView) -> NSTableView? {
            (view as? NSTableView) ?? view.subviews.compactMap(findTable).first
        }
        let native = findTable(host)!
        let header = native.headerView!
        let original = native.sortDescriptors
        func checkTargets(projectDetail: String?) {
            for (index, column) in native.tableColumns.enumerated() {
                let rect = header.headerRect(ofColumn: index)
                func hit(_ x: CGFloat) -> NSView? {
                    host.hitTest(header.convert(NSPoint(x: x, y: rect.midY), to: host.superview))
                }
                let project = column.title == XNATColumn.project.headerTitle
                let key: XNATColumn = project ? .project : .label
                guard let button = hit(rect.minX + 15) as? NSButton else { fatalError("Missing funnel for \(key)") }
                let detail = project ? projectDetail : nil
                precondition(button.contentTintColor == (detail == nil ? .secondaryLabelColor : .controlAccentColor))
                precondition(button.toolTip == "Filter \(key.title)" + (detail.map { "\n\($0)\nRight-click to clear this filter." } ?? ""))
                precondition(hit(rect.midX) === header, "The column title must still sort")
                opened = nil
                button.performClick(nil)
                precondition(opened?.column == key && updated == nil && native.sortDescriptors == original)
            }
        }
        func secondaryClick(_ key: XNATColumn, control: Bool = false) {
            let index = native.tableColumns.firstIndex { $0.title == key.headerTitle }!
            let rect = header.headerRect(ofColumn: index)
            let point = header.convert(NSPoint(x: rect.minX + 15, y: rect.midY), to: nil)
            let button = host.hitTest(host.superview!.convert(point, from: nil)) as! NSButton
            let event = NSEvent.mouseEvent(with: control ? .leftMouseDown : .rightMouseDown, location: point,
                                           modifierFlags: control ? .control : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            opened = nil
            updated = nil
            if control { button.mouseDown(with: event) } else { button.rightMouseDown(with: event) }
            precondition(opened == nil && native.sortDescriptors == original)
        }
        checkTargets(projectDetail: "Missing, Demo, Lab, Pilot")
        native.tableColumns[0].width -= 30
        native.moveColumn(0, toColumn: 1)
        try await Task.sleep(for: .milliseconds(250))
        checkTargets(projectDetail: "Missing, Demo, Lab, Pilot")
        host.rootView = table([.project: .values(["Demo"])])
        try await Task.sleep(for: .milliseconds(250))
        checkTargets(projectDetail: "Demo")
        let both: XNATColumnFilters = [.project: projects, .label: .values(["MR1"])]
        host.rootView = table(both, enabled: false)
        try await Task.sleep(for: .milliseconds(250))
        secondaryClick(.project)
        precondition(updated == nil)
        host.rootView = table(both)
        try await Task.sleep(for: .milliseconds(250))
        secondaryClick(.label)
        precondition(updated == [.project: projects])
        host.rootView = table(updated!)
        try await Task.sleep(for: .milliseconds(250))
        secondaryClick(.label)
        precondition(updated == nil)
        secondaryClick(.project, control: true)
        precondition(updated == [:])
        host.rootView = table(updated!)
        try await Task.sleep(for: .milliseconds(250))
        updated = nil
        checkTargets(projectDetail: nil)
        print("Passed XNAT filter button, secondary click, tooltip, sort target and column movement checks.")
    }

    @MainActor static func checkRecentProtocols() async throws {
        let id = UUID().uuidString
        let defaults = UserDefaults(suiteName: id)!
        defer { defaults.removePersistentDomain(forName: id) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = folder.appendingPathComponent("saved.json")
        try Data("{}".utf8).write(to: saved)
        let unavailable = folder.appendingPathComponent("offline/study.json")
        defaults.set([saved.path, folder.appendingPathComponent("deleted.json").path, unavailable.path], forKey: "configurations")
        let recent = RecentProtocols(defaults: defaults)
        await recent.pruneMissing()
        precondition(recent.paths == [saved.path, unavailable.path])
        recent.remove(saved.path)
        precondition(RecentProtocols(defaults: defaults).paths == [unavailable.path])
        precondition(FileManager.default.fileExists(atPath: saved.path))
        recent.remember(saved)
        precondition(RecentProtocols(defaults: defaults).paths == [saved.path, unavailable.path])
    }

    // SwiftUI exposes accessibility nodes through Objective-C selectors.
    // Some nodes implement those selectors without declaring NSAccessibilityProtocol.
    @MainActor static func elements(_ node: AnyObject, depth: Int = 0) -> [AnyObject] {
        guard depth < 5, depth == 0 || node.accessibilityRole?() == .group else { return [node] }
        let children = node.accessibilityChildren?() ?? []
        return [node] + children.flatMap { elements($0 as AnyObject, depth: depth + 1) }
    }
    @MainActor static func label(_ element: AnyObject) -> String {
        // SwiftUI can return an attributed label through the Objective-C API.
        guard let node = element as? NSObject else { return "" }
        for key in ["accessibilityLabel", "accessibilityTitle"] {
            let selector = NSSelectorFromString(key)
            guard node.responds(to: selector), let value = node.perform(selector)?.takeUnretainedValue() else { continue }
            if let text = value as? String, !text.isEmpty { return text }
            if let text = value as? NSAttributedString, !text.string.isEmpty { return text.string }
        }
        return ""
    }
    @MainActor static func button(_ name: String, in root: AnyObject) -> AnyObject {
        guard let button = elements(root).first(where: { $0.accessibilityRole?() == .button &&
            label($0) == name }) else {
            fatalError("Missing button “\(name)”")
        }
        return button
    }

    @MainActor static func checkReviewGroupArrows(_ store: AppStore) {
        var workspace = store.workspace
        workspace.autoAssociateBlips = false
        let outline = ReviewOutline(workspace.series, store.assessments)
        let groups = outline.roots.filter(\.isGroup)
        let source = groups.first { $0.numbers == "3" }!
        let targets = groups.filter { ["4", "8"].contains($0.numbers) }
        for echo in source.scans.indices {
            workspace.associations.append(ScanAssociation(name: "Multi-run correction", sourceIDs: [source.ids[echo]],
                                                          targetIDs: targets.map { $0.ids[echo] }))
        }
        let board = AssociationPairings(workspace, store.config, NativeRules.assess(workspace, store.config))
        for expandSource in [false, true] {
            for expandTargets in [false, true] {
                let rows = outline.visible(Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0.id == source.id ? expandSource : expandTargets) }))
                let arrows = ReviewArrows(rows: rows, board: board)
                precondition(arrows.routes.count == 2 && arrows.routes.allSatisfy { $0.style == .directed && rows[$0.source].id == source.id })
                precondition(Set(arrows.routes.map { rows[$0.target].id }) == Set(targets.map(\.id)))
                precondition(rows.filter { $0.parent != nil }.allSatisfy { arrows.linksByRow[$0.id] == nil })
                precondition(arrows.linksByRow[source.id]?.count == 2)
                for target in targets {
                    let links = arrows.linksByRow[target.id]!
                    precondition(links.count == 1 && Set(links[0].pairs.map(\.target)) == Set(target.ids))
                }
            }
        }
        let local = AppStore()
        local.config = store.config
        local.workspace = workspace
        let history = UndoManager()
        history.groupsByEvent = false
        local.associationUndoManager = history
        let arrows = ReviewArrows(rows: outline.roots, board: board)
        history.beginUndoGrouping()
        local.breakAssociation(arrows.linksByRow[targets[0].id]![0].pairs)
        history.endUndoGrouping()
        func linkedTargets() -> Set<String> {
            Set(AssociationPairings(local.workspace, local.config, local.assessments).runs.flatMap(\.pairs).map(\.target))
        }
        precondition(linkedTargets() == Set(targets[1].ids))
        history.undo()
        precondition(linkedTargets() == Set(targets.flatMap(\.ids)))
        history.redo()
        precondition(linkedTargets() == Set(targets[1].ids))
    }

    @MainActor static func checkCollapsedEchoPreviews(window: NSWindow) async throws {
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".nii")
        try ImageFixture.timingImage(shape: [3, 4, 5]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        func table(in view: NSView) -> NSTableView? {
            (view as? NSTableView) ?? view.subviews.compactMap { table(in: $0) }.first
        }
        func labels(in node: AnyObject, depth: Int = 0) -> [String] {
            guard depth < 16 else { return [] }
            var text = [label(node)]
            let selector = NSSelectorFromString("accessibilityValue")
            if let item = node as? NSObject, item.responds(to: selector), let value = item.perform(selector)?.takeUnretainedValue() {
                if let string = value as? String { text.append(string) }
                else if let attributed = value as? NSAttributedString { text.append(attributed.string) }
            }
            return text + (node.accessibilityChildren?() ?? []).flatMap { labels(in: $0 as AnyObject, depth: depth + 1) }
        }

        for count in 2...5 {
            let store = AppStore()
            let scans = (1...count).reversed().map { echo in
                var scan = ReviewFixture.series(5, "ME rest")
                scan.id += "-echo-\(echo)"
                scan.sourceSeriesID = "rest"
                scan.multiEchoIndex = echo
                scan.convertedImage = url.path
                return scan
            }
            let host = NSHostingView(rootView: ReviewSeriesTable(store: store, outline: ReviewOutline(scans, [])))
            window.contentView = host
            try await Task.sleep(nanoseconds: 250_000_000)
            host.layoutSubtreeIfNeeded()
            let list = table(in: host)!
            precondition(list.numberOfRows == 1)
            precondition(list.numberOfColumns == 5)
            let cell = list.view(atColumn: 2, row: 0, makeIfNecessary: true)!
            let position = cell.convert(NSPoint(x: cell.bounds.minX + 8, y: cell.bounds.midY), to: nil)
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let click = NSEvent.mouseEvent(with: kind, location: position, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                NSApp.postEvent(click, atStart: false)
            }
            let expected = (count > 4 ? [1, count] : Array(1...count)).map { "Center slice for echo " + String($0) }
            var contents: [String] = []
            for _ in 0..<20 {
                try await Task.sleep(nanoseconds: 100_000_000)
                contents = NSApp.windows.filter { $0.isVisible && $0 !== window }.compactMap(\.contentView).flatMap { labels(in: $0) }
                if Set(expected).isSubset(of: Set(contents)) { break }
            }
            precondition(Set(contents.filter { $0.hasPrefix("Center slice for echo ") }) == Set(expected), "Incorrect group preview for \(count) echoes: \(contents)")
            precondition(count <= 4 || contents.contains("\(count - 2) more"), "Missing omitted echo count: \(contents)")
            precondition(list.numberOfRows == 1)
            window.contentView = nil
        }
    }

    @MainActor static func checkAssociationViewer(window: NSWindow) async {
        let store = AppStore()
        // Request the same SwiftUI accessibility tree a macOS assistive client sees.
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        store.page = "Fieldmap associations"
        store.workspace = ReviewFixture.workspace()
        store.config = ProtocolConfiguration(name: "Cedar Rest Pilot")
        for (number, source, direction) in [(3, true, "j-"), (4, false, "j"), (7, true, "i-"), (8, false, "i")] {
            for echo in 1...3 {
                let name = "Resting state ME EPI" + (source ? " rev blip" : "")
                var scan = ReviewFixture.series(number, name)
                scan.sourceSeriesID = scan.id
                scan.id += "-echo-\(echo)"
                scan.filenameLabels = ["run": number <= 4 ? "01" : "02"]
                scan.multiEchoIndex = echo
                scan.headers["EchoNumbers"] = String(echo)
                scan.headers["EchoTime"] = String(10 * echo)
                scan.headers["PhaseEncodingDirection"] = direction
                scan.suggestion = NativeRules.guess(scan)
                store.workspace.series.append(scan)
            }
        }
        store.assessments = NativeRules.assess(store.workspace, store.config)
        checkReviewGroupArrows(store)
        let host = NSHostingView(rootView: ContentView(store: store))
        window.contentView = host
        window.setContentSize(NSSize(width: 1120, height: 720))
        func settle() async {
            try? await Task.sleep(nanoseconds: 300_000_000)
            host.layoutSubtreeIfNeeded()
        }
        await settle()
        let runs = AssociationPairings(store.workspace, store.config, store.assessments).runs
        let pages = AssociationsView.pages(runs, collapsed: [], capacity: 3)
        precondition(pages.count == 4 && pages.allSatisfy { $0.reduce(0) { $0 + 1 + $1.rows.count } <= 3 })
        precondition(pages.flatMap { $0.flatMap(\.rows) }.map(\.id) == runs.flatMap(\.pairs).map(\.id))
        let pencils = elements(host).filter { $0.accessibilityRole?() == .button && label($0).hasPrefix("Edit pairing for ") }
        precondition(pencils.count == 6, "Both three-echo runs fit at the minimum window size")
        let bounds = window.convertToScreen(host.convert(host.bounds, to: nil))
        precondition(pencils.allSatisfy { bounds.contains($0.accessibilityFrame?() ?? .zero) })
        let edit = "Edit pairing for S8 · Resting state ME EPI, echo 2"
        _ = button(edit, in: host).accessibilityPerformPress?()
        await settle()
        for field in ["Correction source", "Source echo", "Target scan", "Target echo", "Save", "Cancel"] {
            precondition(bounds.contains(button(field, in: host).accessibilityFrame?() ?? .zero), "Inline control outside window: " + field)
        }
        func choose(_ field: String, _ optionLabel: String) async {
            _ = button(field, in: host).accessibilityPerformPress?()
            await settle()
            let views = NSApplication.shared.windows.compactMap(\.contentView)
            let options: [AnyObject] = views.flatMap { elements($0) }
            guard let option = options.first(where: { $0.accessibilityRole?() == .button && label($0) == optionLabel }) else {
                fatalError("Missing choice “\(optionLabel)” for " + field)
            }
            _ = option.accessibilityPerformPress?()
            await settle()
        }
        await choose("Correction source", "S3 · Resting state ME EPI rev blip · Run 01")
        await choose("Target scan", "S4 · Resting state ME EPI · Run 01")
        await choose("Target echo", "Echo 3")
        _ = button("Cancel", in: host).accessibilityPerformPress?()
        await settle()
        precondition(store.workspace.associationPairEdits == nil)
        _ = button(edit, in: host).accessibilityPerformPress?()
        await settle()
        await choose("Source echo", "Echo 1")
        _ = button("Save", in: host).accessibilityPerformPress?()
        await settle()
        let links = try! NativeConversion.resolvedAssociations(store.workspace, store.config, store.assessments)
        precondition(links.contains { $0.sourceIDs == ["test-7-echo-1"] && $0.targetIDs == ["test-8-echo-2"] })
        precondition(links.flatMap(\.targetIDs).count == 6)
        _ = button(edit, in: host).accessibilityPerformPress?()
        await settle()
        _ = button("Restore automatic", in: host).accessibilityPerformPress?()
        await settle()
        precondition(store.workspace.associationPairEdits?.isEmpty == true)

        // Keep keyboard deletion coverage for a shared estimate, a one-time link, and an unmatched recipe.
        store.config.matchBlipEchoes = false
        store.config.associationRules = [AssociationRecipe(name: "Unmatched recipe", sourceRuleIDs: ["unused"], targetRuleIDs: ["unused"])]
        store.workspace.associations = [ScanAssociation(name: "Manual", sourceIDs: ["test-3-echo-3"], targetIDs: ["test-4-echo-3"])]
        let decisions = store.workspace.series.map(\.decision)
        await settle()
        _ = button("Manage associations…", in: host).accessibilityPerformPress?()
        await settle()
        guard let sheet = window.attachedSheet, let content = sheet.contentView else { fatalError("Missing association manager") }
        func table(_ node: NSView) -> NSTableView? { (node as? NSTableView) ?? node.subviews.compactMap(table).first }
        let list = table(content)!
        func entries() -> [AssociationEntry] { NativeConversion.associationEntries(store.workspace, store.config, store.assessments) }
        let second = entries().first { $0.targetIDs.contains("test-8-echo-2") }!
        precondition(second.sourceIDs.count == 3 && second.targetIDs.count == 3)
        for id in [second.id, .current(store.workspace.associations[0].id), .recipe(store.config.associationRules[0].id)] {
            sheet.makeFirstResponder(list)
            list.selectRowIndexes(IndexSet(integer: entries().firstIndex { $0.id == id }!), byExtendingSelection: false)
            await settle()
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber,
                context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!
            sheet.sendEvent(event)
            await settle()
            precondition(!entries().contains { $0.id == id })
        }
        precondition(store.workspace.series.map(\.decision) == decisions && store.dirty)
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        sheet.sendEvent(escape)
        await settle()
    }

    @MainActor static func main() throws {
        if CommandLine.arguments.count > 1 {
            if CommandLine.arguments[1] == "--cache-lifecycle" { try CacheLifecycleTests.run() }
            else { try CacheLifecycleTests.child() }
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let queue = BatchQueue()
        queue.protocolURL = URL(fileURLWithPath: "/example.bidswiz.json")
        queue.output = URL(fileURLWithPath: "/bids")
        let folder = URL(fileURLWithPath: "/one", isDirectory: true)
        let archive = URL(fileURLWithPath: "/two.zip")
        queue.addInputs([folder, archive, folder])
        queue.addInputs([archive])
        precondition(queue.rows.map(\.input) == [folder, archive])
        precondition(!queue.ready)
        queue.rows[0].participant = "001"; queue.rows[1].participant = "001"
        precondition(!queue.ready)
        queue.rows[1].session = "02"
        precondition(queue.ready)
        let store = AppStore()
        for i in 0..<16 {
            store.workspace.series.append(DICOMSeries(id: String(i), studyID: "study", number: String(i),
                name: "Synthetic", headers: ["SeriesDescription": "Synthetic", "RepetitionTime": "500"], warnings: [],
                decision: i == 0 ? "exclude" : "rule", reason: "", volumeEvidence: ""))
        }
        store.config.rules = [MappingRule(name: "Original rule", conditions: [MatchCondition(value: "Synthetic")])]
        store.assessments = NativeRules.assess(store.workspace, store.config)
        store.selectedSeriesIDs = ["1"]
        let preference = PhysiologyView.preferenceKey
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: preference)
        defaults.set(false, forKey: preference)
        let host = NSHostingView(rootView: ContentView(store: store))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.title = "Review navigation test"
        window.contentView = host
        window.makeKeyAndOrderFront(nil)

        @MainActor func settle() async {
            try? await Task.sleep(nanoseconds: 250_000_000)
            host.layoutSubtreeIfNeeded()
        }
        func firstView<T: NSView>(in view: NSView, matching: (T) -> Bool) -> T? {
            if let candidate = view as? T, matching(candidate) { return candidate }
            for child in view.subviews {
                if let found = firstView(in: child, matching: matching) { return found }
            }
            return nil
        }
        Task { @MainActor in
            try! await checkSources()
            try! await checkRecentProtocols()
            await settle()
            @MainActor func navigate(_ digit: String, _ page: String) async {
                let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: digit, charactersIgnoringModifiers: digit, isARepeat: false,
                    keyCode: digit == "5" ? 23 : UInt16(17 + Int(digit)!))!
                _ = window.performKeyEquivalent(with: key)
                await settle()
                precondition(store.page == page, "Command-\(digit) should navigate to \(page)")
            }
            await navigate("4", "Output")
            await navigate("3", "Fieldmap associations")
            defaults.set(true, forKey: preference)
            await settle()
            await navigate("3", "Physiology")
            defaults.set(false, forKey: preference)
            await settle()
            precondition(store.page == "Review series")
            store.workspace.physiology = [PhysioRecording(acquisitionID: "1", channel: "cardiac",
                file: URL(fileURLWithPath: "/tmp/test.1D"), originalName: "test.1D")]
            await settle()
            await navigate("3", "Physiology")
            store.workspace.physiology = []
            await settle()
            precondition(store.page == "Review series")
            store.revealPhysiology()
            await settle()
            for (digit, page) in [("5", "Output"), ("4", "Fieldmap associations"), ("3", "Physiology"), ("2", "Review series"), ("1", "Import")] {
                await navigate(digit, page)
            }
            store.page = "Review series"
            await settle()
            let tabs: NSSegmentedControl = firstView(in: host) {
                $0.segmentCount == 2 && $0.label(forSegment: 0) == "Match scans"
            }!
            for index in [1, 0] {
                tabs.selectedSegment = index
                tabs.sendAction(tabs.action!, to: tabs.target)
                await settle()
                let criterion: NSTextField? = firstView(in: host) { $0.placeholderString == "Header value" }
                precondition((criterion == nil) == (index == 1), "Only Match scans shows header conditions")
            }
            let header: NSPopUpButton = firstView(in: host) { $0.accessibilityLabel() == "Match header" }!
            precondition(header.selectedItem?.representedObject as? String == "SeriesDescription")
            let timingItem = header.itemArray.first { $0.representedObject as? String == "RepetitionTime" }!
            let title = timingItem.attributedTitle!
            precondition(title.string == "RepetitionTime — 500 ms")
            let fieldFont = title.attribute(.font, at: 0, effectiveRange: nil) as! NSFont
            let valueFont = title.attribute(.font, at: title.length - 1, effectiveRange: nil) as! NSFont
            precondition(fieldFont.pointSize > valueFont.pointSize)
            header.select(timingItem)
            header.sendAction(header.action!, to: header.target)
            await settle()
            precondition(header.title == "RepetitionTime")
            let valueField: NSTextField = firstView(in: host) { $0.placeholderString == "Header value" }!
            precondition(valueField.stringValue == "500", "Timing conditions use the raw value without the display unit")
            header.selectItem(at: header.indexOfItem(withRepresentedObject: "SeriesDescription"))
            header.sendAction(header.action!, to: header.target)
            await settle()
            precondition(valueField.stringValue == "Synthetic")
            let table: NSTableView = firstView(in: host) { $0.numberOfRows == 16 }!
            @MainActor func chooseRecommendation(_ title: String) async {
                let picker: NSSegmentedControl = firstView(in: host) {
                    $0.segmentCount == 2 && $0.label(forSegment: 0) == "Include"
                }!
                picker.selectedSegment = title == "Exclude" ? 1 : 0
                picker.sendAction(picker.action!, to: picker.target)
                await settle()
            }
            await chooseRecommendation("Exclude")
            precondition(store.config.rules.map(\.action) == ["exclude"] && store.excludedCount == 16)
            await chooseRecommendation("Include")
            precondition(store.config.rules.map(\.action) == ["include"] && store.excludedCount == 1)
            // Right-click an unselected row, then right-click a member of a multiselection.
            for (row, selected) in [(4, IndexSet(integer: 1)), (6, IndexSet([5, 6]))] {
                table.selectRowIndexes(selected, byExtendingSelection: false)
                await settle()
                let point = NSPoint(x: 50, y: table.rect(ofRow: row).midY)
                let event = NSEvent.mouseEvent(with: .rightMouseDown, location: table.convert(point, to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                let menu = table.menu(for: event)!
                menu.update()
                let title = selected.count == 1 ? "Exclude series" : "Exclude 2 series"
                let item = menu.indexOfItem(withTitle: title)
                precondition(item >= 0)
                menu.performActionForItem(at: item)
                await settle()
                let expected: Set<String> = selected.count == 1 ? ["4"] : ["5", "6"]
                precondition(table.numberOfRows == 16)
                precondition(Set(store.assessments.filter { $0.status == "Excluded" }.map(\.id)) == expected.union(["0"]))
                precondition(store.config.rules.map(\.action) == ["include"])
                store.setDecision("rule", for: expected)
                await settle()
            }
            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            await settle()
            let name: NSTextField = firstView(in: host) { $0.stringValue == "Original rule" }!
            window.makeFirstResponder(name)
            name.stringValue = "Unfinished edit"
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: name)
            for page in ["Import", "Fieldmap associations", "Output", "Import"] {
                store.page = page
                await settle()
                store.page = "Review series"
                await settle()
                precondition(name.window === window && name.stringValue == "Unfinished edit")
                precondition(table.window === window && !table.visibleRect.isEmpty)
                precondition(store.selectedSeriesIDs == ["1"] && store.excludedCount == 1)
            }
            let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            window.makeFirstResponder(name)
            let editor = name.currentEditor() as! NSTextView
            editor.selectAll(nil)
            editor.insertText("Renamed with Return", replacementRange: editor.selectedRange())
            window.sendEvent(enter)
            await settle()
            precondition(store.page == "Review series" && store.config.rules.map(\.name) == ["Renamed with Return"],
                         "Return in a rule field should update the rule once and keep Review open")
            let minimum: NSTextField = firstView(in: host) { $0.placeholderString == "No minimum" }!
            for value in ["invalid", "12"] {
                window.makeFirstResponder(minimum)
                let input = minimum.currentEditor() as! NSTextView
                input.selectAll(nil)
                input.insertText(value, replacementRange: input.selectedRange())
                window.sendEvent(enter)
                await settle()
                precondition(store.page == "Review series" && store.config.rules[0].minimumVolumes == Int(value))
            }
            store.config.rules[0].minimumVolumes = nil
            store.assessments = NativeRules.assess(store.workspace, store.config)
            for indices in [IndexSet([1, 2]), IndexSet()] {
                table.selectRowIndexes(indices, byExtendingSelection: false)
                await settle()
                store.page = "Import"
                await settle()
                store.page = "Review series"
                await settle()
                precondition(table.numberOfRows == 16 && table.selectedRowIndexes == indices)
                precondition(table.window === window && !table.isHiddenOrHasHiddenAncestor && !table.visibleRect.isEmpty,
                             "Review table collapsed after returning from Import")
            }
            try! await checkXNATHeaderFilters(window: window)
            try! await checkCollapsedEchoPreviews(window: window)
            try! await checkXNATScans(window: window)
            try! await checkSettingsSidebar(window: window)
            try! await checkXNATSignIn(window: window)
            await checkAssociationViewer(window: window)
            let naming = AppStore()
            naming.workspace = ReviewFixture.overlappingBlips(addEchoEstimate: false)
            naming.assessments = NativeRules.assess(naming.workspace, naming.config)
            let receiver = naming.assessments[1]
            let warning = receiver.reviewSteps!.first { $0.filenameSeriesID != nil }!
            naming.page = "Review series"
            naming.selectedSeriesIDs = [receiver.id]
            let namingHost = NSHostingView(rootView: ContentView(store: naming))
            window.contentView = namingHost
            naming.reviewNavigation = ReviewNavigation(seriesID: receiver.id, target: warning.target)
            await settle()
            let namingSheet = window.attachedSheet!
            let field: NSTextField = firstView(in: namingSheet.contentView!) { $0.placeholderString == "New acq label" }!
            namingSheet.makeFirstResponder(field)
            let input = field.currentEditor() as! NSTextView
            input.insertText("fast", replacementRange: input.selectedRange())
            let apply = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: namingSheet.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            namingSheet.sendEvent(apply)
            await settle()
            precondition(naming.workspace.series[0].filenameLabels?["acq"] == "fast")
            precondition(naming.workspace.series[1].filenameLabels == nil && naming.assessments.allSatisfy { $0.status == "Included" })
            // Exercise the actual ring drop destination, popover, and inline filename repair.
            naming.workspace = ReviewFixture.overlappingBlips(addEchoEstimate: false)
            naming.workspace.associations = []
            naming.assessments = NativeRules.assess(naming.workspace, naming.config)
            await settle()
            @MainActor func ring(_ id: String) -> ReviewRing.RingButton {
                firstView(in: namingHost) { (ring: ReviewRing.RingButton) in ring.ids == [id] }!
            }
            @MainActor func popoverAction(_ title: String) {
                @MainActor func find(_ node: AnyObject, depth: Int = 0) -> AnyObject? {
                    if node.accessibilityRole?() == .button, label(node) == title { return node }
                    guard depth < 18 else { return nil }
                    for child in node.accessibilityChildren?() ?? [] {
                        if let action = find(child as AnyObject, depth: depth + 1) { return action }
                    }
                    return nil
                }
                for root in NSApp.windows.compactMap(\.contentView) {
                    if let action = find(root) {
                        _ = action.accessibilityPerformPress?()
                        return
                    }
                }
                fatalError("Missing Review action " + title)
            }
            let origin = ring(naming.workspace.series[0].id), destination = ring(naming.workspace.series[3].id)
            let drag = RingTestDrag(origin)
            precondition(origin.draggingEntered(drag).isEmpty)
            precondition(destination.draggingEntered(drag) == .link && destination.prepareForDragOperation(drag))
            precondition(destination.performDragOperation(drag))
            await settle()
            popoverAction("Associate…")
            await settle()
            let repairField: NSTextField = NSApp.windows.compactMap(\.contentView).compactMap { view in
                firstView(in: view) { (field: NSTextField) in field.placeholderString == "Acquisition label (e.g. fast)" }
            }.first!
            repairField.window?.makeFirstResponder(repairField)
            let repairInput = repairField.currentEditor() as! NSTextView
            repairInput.insertText("fast", replacementRange: repairInput.selectedRange())
            await settle()
            popoverAction("Apply label and save")
            await settle()
            precondition(naming.workspace.series[0].filenameLabels?["acq"] == "fast" && naming.workspace.associations.count == 1)
            precondition(naming.assessments.allSatisfy { $0.status == "Included" })
            let history = naming.associationUndoManager!
            precondition(history.canUndo)
            history.undo()
            await settle()
            precondition(naming.workspace.associations.isEmpty && naming.workspace.series[0].filenameLabels?["acq"] == nil)
            history.redo()
            await settle()
            precondition(naming.workspace.associations.count == 1 && naming.workspace.series[0].filenameLabels?["acq"] == "fast")
            let canvas: ReviewArrowCanvas.Drawing = firstView(in: namingHost) { !$0.routes.isEmpty }!
            precondition(canvas.routes.count == 1 && canvas.routes[0].style == .directed)
            let image = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds)!
            canvas.cacheDisplay(in: canvas.bounds, to: image)
            // Sample the connection lane to the left of the column divider.
            let reviewTable: NSTableView = firstView(in: namingHost) { _ in true }!
            let divider = canvas.convert(reviewTable.rect(ofColumn: 0), from: reviewTable).maxX
            let laneWidth = Int((divider - 2) * CGFloat(image.pixelsWide) / canvas.bounds.width)
            let ink = (0..<image.pixelsHigh).contains { y in
                (0..<min(laneWidth, image.pixelsWide)).contains { x in (image.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 }
            }
            precondition(ink, "A persistent arrow must actually draw between the table rings")
            ring(naming.workspace.series[3].id).performClick(nil)
            await settle()
            popoverAction("Break link")
            await settle()
            precondition(canvas.routes.isEmpty)
            history.undo()
            await settle()
            precondition(canvas.routes.count == 1)
            history.redo()
            await settle()
            precondition(canvas.routes.isEmpty)
            history.undo()
            await settle()
            naming.page = "Fieldmap associations"
            await settle()
            precondition(elements(namingHost).contains { label($0).hasPrefix("Edit pairing for ") })
            naming.page = "Review series"
            var left = ReviewFixture.series(8, "Rest BOLD")
            var right = ReviewFixture.series(9, "Rest BOLD")
            left.headers["EchoTime"] = "12"
            right.headers["EchoTime"] = "28"
            naming.selectedSeriesIDs = []
            naming.workspace = ReviewFixture.workspace()
            naming.workspace.series = [left, right]
            naming.assessments = NativeRules.assess(naming.workspace, naming.config)
            await settle()
            ring(left.id).performClick(nil)
            await settle()
            ring(right.id).performClick(nil)
            await settle()
            popoverAction("Group echoes…")
            await settle()
            popoverAction("Group as one acquisition")
            await settle()
            let groupedTable: NSTableView = firstView(in: namingHost) { _ in true }!
            precondition(groupedTable.numberOfRows == 1 && naming.workspace.series.map(\.echoIndex) == [1, 2])
            groupedTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            await settle()
            precondition(naming.selectedSeriesIDs == [left.id, right.id])
            for (initial, value) in [("rest", "motor"), ("Unset acq", "me")] {
                let editor: NSTextField = firstView(in: namingHost) { $0.stringValue == initial || $0.placeholderString == initial }!
                window.makeFirstResponder(editor)
                let input = editor.currentEditor() as! NSTextView
                input.selectAll(nil)
                input.insertText(value, replacementRange: input.selectedRange())
                await settle()
            }
            popoverAction("Apply to 2 echoes")
            await settle()
            precondition(naming.workspace.series.allSatisfy { $0.filenameLabels?["task"] == "motor" && $0.filenameLabels?["acq"] == "me" })
            precondition(naming.assessments.map { $0.output?.entities["echo"] } == ["1", "2"])
            window.contentView = host
            // Choose the format before presenting the sheet. AppKit must use the displayed
            // filename for the destination as well, including when the protocol name has dots.
            for (format, suffix) in [(ConfigurationFormat.native, ".bidswiz.json"), (.dcm2bids, ".dcm2bids.json"), (.heudiconv, ".py")] {
                let panel = NSSavePanel()
                panel.directoryURL = FileManager.default.temporaryDirectory
                panel.isExtensionHidden = true
                let options = ConfigurationSaveOptions(panel: panel, format: format, name: "Pilot.v2.bidswiz.json")
                panel.beginSheetModal(for: window) { _ in }
                await settle()
                precondition(!panel.isExtensionHidden && panel.nameFieldStringValue == "Pilot.v2" + suffix)
                precondition(panel.url?.lastPathComponent == panel.nameFieldStringValue)
                precondition(panel.allowedContentTypes.first?.preferredFilenameExtension == (format == .heudiconv ? "py" : "json"))
                precondition(options.companion == nil)
                if format == .native {
                    precondition(panel.accessoryView == nil)
                } else {
                    precondition(!options.language.isEnabled && panel.accessoryView!.bounds.width >= 550)
                    options.script.performClick(nil)
                    precondition(options.language.isEnabled && options.companion == .python)
                    options.language.selectItem(at: 1)
                    precondition(options.companion == .zsh)
                }
                panel.cancel(nil)
                await settle()
            }
            store.workspace.series = [DICOMSeries(id: "fresh", studyID: "study", number: "1", name: "Synthetic",
                headers: ["SeriesDescription": "Synthetic"], warnings: [], decision: "rule",
                reason: "", volumeEvidence: "")]
            store.workspace.studies = [StudyAssignment(id: "study", date: "", description: "", patientID: "",
                                                       participant: "001", session: "01", labelsEdited: false)]
            store.workspace.outputDirectory = FileManager.default.temporaryDirectory.path
            store.assessments = NativeRules.assess(store.workspace, store.config)
            precondition(store.canConvert, "Suggested labels enable export immediately")
            store.editStudyLabel(0, \.participant, "invalid label")
            precondition(!store.canConvert)
            store.editStudyLabel(0, \.participant, "012")
            store.editStudyLabel(0, \.session, "")
            await settle()
            precondition(store.canConvert && store.assessments.contains { $0.preview.contains("sub-012/anat/sub-012_") })
            NativeImport.suggest(&store.workspace)
            precondition(store.workspace.studies[0].participant == "012" && store.workspace.studies[0].session.isEmpty)
            var secondStudy = store.workspace.studies[0]
            secondStudy.id = "second"; secondStudy.session = "02"
            store.workspace.studies.append(secondStudy)
            let fmap = MappingRule(conditions: [MatchCondition(value: "blip")],
                                   output: BIDSAssignment(datatype: "fmap", suffix: "epi", entities: ["dir": "*", "acq": "me"]))
            store.config.rules = [fmap]
            store.workspace.series = (0..<3).map { i in
                DICOMSeries(id: String(i), studyID: i == 1 ? "second" : "study", number: String(i),
                            name: "blip", headers: ["SeriesDescription": "blip", "PhaseEncodingDirection": "j-"],
                            warnings: [], decision: "rule", reason: "", volumeEvidence: "", multiEchoIndex: i + 1)
            }
            store.assessments = NativeRules.assess(store.workspace, store.config)
            store.selectedSeriesIDs = ["0", "1"]
            precondition(store.selectedFilenameFields.contains("dir") && !store.selectedFilenameFields.contains("task"))
            store.setSelectedFilenameLabel("dir-blip", for: "dir")
            precondition(store.workspace.series.allSatisfy { $0.filenameLabels == nil })
            store.setSelectedFilenameLabel("blip", for: "dir")
            await settle()
            precondition(store.assessments[0].preview.contains("_acq-meEcho1_dir-blip_epi."))
            precondition(store.assessments[1].preview.contains("_ses-02_acq-meEcho2_dir-blip_epi."))
            precondition(store.assessments[2].preview.contains("_acq-meEcho3_dir-jneg_epi."))
            precondition(store.selectedSeriesIDs == ["0", "1"] && store.workspace.series.allSatisfy { $0.headers["PhaseEncodingDirection"] == "j-" })
            store.setSelectedFilenameLabel(nil, for: "dir")
            await settle()
            precondition(store.assessments.allSatisfy { $0.output?.entities["dir"] == "jneg" && $0.ruleID == fmap.id })
            print("Passed review navigation, association membership, keyboard deletion, and bulk filename checks.")
            store.config.rules = [MappingRule(name: "Rest", conditions: [MatchCondition(field: "ProtocolName", value: "rest")],
                output: BIDSAssignment(datatype: "func", suffix: "bold", entities: ["task": "rest"]))]
            store.workspace.series = ["Short", String(repeating: "Long acquisition description ", count: 5)].enumerated().map { i, name in
                DICOMSeries(id: String(i), studyID: "study", number: String(i + 1), name: name,
                            headers: ["ProtocolName": "rest", "SeriesDescription": name], warnings: [],
                            decision: "rule", reason: "", volumeEvidence: "",
                            boldTiming: BOLDTimingEvidence(dimensions: [1, 1, 1, 1], headerTRSeconds: 2, metadata: ["RepetitionTime": .number(2)]))
            }
            store.workspace.physiology = [PhysioRecording(acquisitionID: "0", channel: "cardiac",
                file: URL(fileURLWithPath: "/example/ECG.1D"), originalName: "ECG.1D")]
            store.assessments = NativeRules.assess(store.workspace, store.config)
            store.revealPhysiology()
            await settle()
            let physiologyHost = NSHostingView(rootView: PhysiologyView(store: store))
            window.contentView = physiologyHost
            for width in [1120, 1440] {
                window.setContentSize(NSSize(width: width, height: 850))
                await settle()
                let list: NSTableView = firstView(in: physiologyHost) { $0.numberOfRows >= 2 }!
                @MainActor func labelFieldBounds() -> NSRect {
                    let field: NSTextField = firstView(in: physiologyHost) { $0.placeholderString == "Automatic" }!
                    return field.convert(field.bounds, to: physiologyHost)
                }
                let initialBounds = labelFieldBounds()
                for row in [list.numberOfRows - 1, list.numberOfRows - 2] {
                    list.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    await settle()
                    precondition(list.selectedRow == row)
                    let bounds = labelFieldBounds()
                    let available = physiologyHost.bounds.width - list.convert(list.bounds, to: physiologyHost).maxX
                    precondition(available >= physiologyHost.bounds.width * 0.54 &&
                                 abs(bounds.minX - initialBounds.minX) <= 1 && abs(bounds.width - initialBounds.width) <= 1,
                                 "Selecting a run must preserve the inspector width at either window size")
                    precondition(bounds.maxX <= physiologyHost.bounds.width && bounds.width > available * 0.45,
                                 "The editable field fills the available inspector and stays inside the pane")
                }
            }
            print("Passed physiology inspector width checks while alternating acquisitions and resizing the window.")
            let original = try! NativeDcm2BidsExport.make(store.config, workspace: store.workspace)
            var renamed = store.config.rules[0]
            renamed.name = "Updated display label"
            store.applyRule(renamed)
            await settle()
            let reloaded = try! NativeConfiguration.load(JSONEncoder().encode(store.config)).config!
            let updated = try! NativeDcm2BidsExport.make(reloaded, workspace: store.workspace)
            precondition(reloaded.rules[0].name == renamed.name &&
                         original.descriptions.compactMap(\.id) == updated.descriptions.compactMap(\.id),
                         "Renaming a Review rule and reopening its protocol preserves dcm2bids references")
            defaults.set(previous, forKey: preference)
            app.terminate(nil)
        }
        app.run()
    }
}

/// Supplies a local session pasteboard to the same AppKit destination methods used on drop.
@MainActor private final class RingTestDrag: NSObject, NSDraggingInfo {
    let source: ReviewRing.RingButton
    let draggingPasteboard = NSPasteboard.withUniqueName()
    init(_ source: ReviewRing.RingButton) {
        self.source = source
        super.init()
        draggingPasteboard.setData(try! JSONEncoder().encode(source.dragIDs), forType: ReviewRing.RingButton.pasteboardType)
    }
    var draggingDestinationWindow: NSWindow? { source.window }
    var draggingSource: Any? { source }
    var draggingSourceOperationMask: NSDragOperation { .link }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    nonisolated var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
    func slideDraggedImage(to screenPoint: NSPoint) {}
    nonisolated override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
