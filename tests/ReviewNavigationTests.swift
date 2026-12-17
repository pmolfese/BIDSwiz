//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.


import AppKit
import SwiftUI

@main struct ReviewNavigationTests {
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
            store.page = "Fieldmap associations"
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
            store.page = "Fieldmap associations"
            await settle()
            let exported = try! NativeConversion.resolvedAssociations(store.workspace, store.config, store.assessments)
            precondition(exported.count == 1 && exported[0].sourceIDs == ["1"] && exported[0].targetIDs == ["2"])
            precondition(store.workspace.series.map(\.decision) == decisions && store.dirty)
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
