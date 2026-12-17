//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.


import AppKit
import SwiftUI

@main struct ReviewNavigationTests {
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
        queue.rows = [.init(input: URL(fileURLWithPath: "/one")), .init(input: URL(fileURLWithPath: "/two"))]
        precondition(!queue.ready)
        queue.rows[0].participant = "001"; queue.rows[1].participant = "001"
        precondition(!queue.ready)
        queue.rows[1].session = "02"
        precondition(queue.ready)
        let store = AppStore()
        for i in 0..<16 {
            store.workspace.series.append(DICOMSeries(id: String(i), studyID: "study", number: String(i),
                name: "Synthetic", headers: ["SeriesDescription": "Synthetic"], warnings: [],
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
            await navigate("3", "Associations")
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
            for (digit, page) in [("5", "Output"), ("4", "Associations"), ("3", "Physiology"), ("2", "Review series"), ("1", "Import")] {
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
            for page in ["Import", "Associations", "Output", "Import"] {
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
            store.config.matchBlipEchoes = false
            // Two automatic groups, including a four-echo family, and a one-time link.
            for (i, family, echo, source) in [(1, "fast", 1, true), (2, "fast", 1, false)] +
                (0..<8).map({ (3 + $0, "slow", $0 % 4 + 1, $0 < 4) }) {
                let name = family + (source ? " rev blip" : "")
                store.workspace.series[i].headers = ["SeriesDescription": name, "PhaseEncodingDirection": source ? "j-" : "j"]
                store.workspace.series[i].sourceSeriesID = name
                store.workspace.series[i].multiEchoIndex = echo
                store.assessments[i].status = "Included"
                store.assessments[i].output = BIDSAssignment(datatype: source ? "fmap" : "func", suffix: source ? "epi" : "bold")
            }
            store.workspace.associations = [ScanAssociation(name: "Manual", sourceIDs: ["11"], targetIDs: ["12"])]
            store.config.associationRules = [AssociationRecipe(name: "Unmatched recipe", sourceRuleIDs: ["unused"], targetRuleIDs: ["unused"])]
            store.page = "Associations"
            await settle()
            let links: NSTableView = firstView(in: host) { $0.numberOfRows == 4 }!
            @MainActor func entries() -> [AssociationEntry] {
                NativeConversion.associationEntries(store.workspace, store.config, store.assessments)
            }
            let decisions = store.workspace.series.map(\.decision)
            let slow = entries().first { $0.sourceIDs.count == 4 }!
            precondition(slow.sourceIDs == ["3", "4", "5", "6"] && slow.targetIDs == ["7", "8", "9", "10"])
            for id in [slow.id, .current(store.workspace.associations[0].id), .recipe(store.config.associationRules[0].id)] {
                guard let index = entries().firstIndex(where: { $0.id == id }) else { fatalError("Missing association") }
                window.makeFirstResponder(links)
                links.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                await settle()
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!
                window.sendEvent(event)
                await settle()
                precondition(!entries().contains { $0.id == id }, "Delete must remove the selected association")
            }
            store.page = "Output"
            await settle()
            store.page = "Associations"
            await settle()
            let exported = try! NativeConversion.resolvedAssociations(store.workspace, store.config, store.assessments)
            precondition(exported.count == 1 && exported[0].sourceIDs == ["1"] && exported[0].targetIDs == ["2"])
            precondition(store.workspace.series.map(\.decision) == decisions && store.dirty)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "Rest protocol.bidswiz.json"
            let format = ConfigurationFormatPicker(panel: panel)
            panel.beginSheetModal(for: window) { _ in }
            await settle()
            precondition(format.script.isHidden && format.script.state == .off)
            format.menu.selectItem(at: 1)
            format.menu.sendAction(format.menu.action!, to: format.menu.target)
            precondition(!format.script.isHidden && format.script.state == .off && format.format == .dcm2bids && panel.nameFieldStringValue == "Rest protocol.dcm2bids.json")
            await settle()
            precondition(panel.frame.width >= 550 && panel.accessoryView!.bounds.width >= 550,
                         "The presented save sheet must fit the padded controls")
            precondition(format.companion == nil && !format.language.isEnabled)
            format.script.performClick(nil)
            precondition(format.companion == .python && format.language.isEnabled)
            format.language.selectItem(at: 1)
            precondition(format.companion == .zsh)
            precondition(panel.accessoryView!.fittingSize.width >= 550)
            format.menu.selectItem(at: 2)
            format.menu.sendAction(format.menu.action!, to: format.menu.target)
            precondition(format.format == .heudiconv && panel.nameFieldStringValue == "Rest protocol.py")
            precondition(panel.allowedContentTypes.first?.preferredFilenameExtension == "py")
            format.menu.selectItem(at: 0)
            format.menu.sendAction(format.menu.action!, to: format.menu.target)
            precondition(format.companion == nil && format.language.isHidden && format.format == .native && panel.nameFieldStringValue == "Rest protocol.bidswiz.json")
            panel.cancel(nil)
            await settle()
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
            defaults.set(previous, forKey: preference)
            app.terminate(nil)
        }
        app.run()
    }
}
