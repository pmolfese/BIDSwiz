//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import SwiftUI
import AppKit

struct BulkFilenameInspector: View {
    @ObservedObject var store: AppStore
    var acquisition: DICOMSeries?
    @Environment(\.dismiss) private var dismiss
    @State private var chosenField = ""
    @State private var draft = ""

    var body: some View {
        let ids: Set<String>
        if let acquisition {
            let mapped = Set(store.assessments.filter { $0.output != nil && $0.status != "Excluded" }.map(\.id))
            ids = Set(store.workspace.series.filter {
                $0.studyID == acquisition.studyID && $0.acquisitionID == acquisition.acquisitionID && mapped.contains($0.id)
            }.map(\.id))
        } else {
            ids = store.selectedSeriesIDs
        }
        let fields = store.filenameFields(for: ids)
        let preferred = acquisition != nil && fields.contains("acq") ? "acq" : (fields.first ?? "")
        let field = fields.contains(chosenField) ? chosenField : preferred
        let selected = store.assessments.filter { ids.contains($0.id) }
        let values = Set(selected.map { $0.output?.entities[field] ?? "" })
        let current = values.count == 1 ? (values.first ?? "") : "Mixed values"
        let label = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let valid = NativeRules.validFilenameLabel(label, for: field)
        let apply = {
            let submitted = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !store.busy, NativeRules.validFilenameLabel(submitted, for: field) else { return }
            store.setFilenameLabel(submitted, for: field, seriesIDs: ids)
            draft = ""
            if acquisition != nil { dismiss() }
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let acquisition {
                    HStack {
                        Text("Series \(acquisition.number) · \(AssociationPairings.scanName(acquisition))").font(.title2.bold())
                        Spacer()
                        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    }
                } else {
                    Text("\(ids.count) series selected").font(.title2.bold())
                }
                Text("Edit filename labels").font(.headline)
                if fields.isEmpty {
                    Text("Select scans with a shared BIDS filename field.").foregroundStyle(.secondary)
                } else {
                    Picker("Field", selection: Binding(get: { field }, set: { chosenField = $0; draft = "" })) {
                        ForEach(fields, id: \.self) { Text($0).tag($0) }
                    }
                    LabeledContent("Current value", value: current.isEmpty ? "Unset" : current)
                    TextField("New \(field) label", text: $draft).onSubmit(apply)
                    if !label.isEmpty && !valid {
                        Text(field == "run" ? "Enter a positive whole run number." : field == "part" ? "Choose mag, phase, real, or imag." : "Enter a label using letters and numbers only.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button(selected.count == 1 ? "Apply to this scan" : "Apply to \(selected.count) scans", action: apply).buttonStyle(.borderedProminent).disabled(!valid || store.busy)
                    if store.workspace.series.contains(where: {
                        ids.contains($0.id) && $0.filenameLabels?[field] != nil
                    }) {
                        Button("Restore inherited \(field) labels") { store.setFilenameLabel(nil, for: field, seriesIDs: ids); draft = "" }
                    }
                    Text("Changes apply to the selected scans in this import.").font(.caption).foregroundStyle(.secondary)
                    let planned = selected.filter { !$0.preview.isEmpty }
                    if !planned.isEmpty {
                        DisclosureGroup("Preview filenames") {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(planned) { record in
                                    Text(URL(fileURLWithPath: record.preview).lastPathComponent)
                                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                        }
                    }
                }
                if acquisition == nil {
                    Divider()
                    Button("Restore default decisions") { store.setDecision("rule", for: ids) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
        }
    }
}

struct SeriesInspector: View {
    @ObservedObject var store: AppStore
    var series: DICOMSeries
    @State private var filenameAcquisition: DICOMSeries?
    @State private var overrideOpen = false
    @State private var overrideTarget = "next"
    @State private var ruleTab = RuleEditor.Section.match
    @State private var ruleFocus: InspectorFocusRequest?
    @State private var evidenceExpanded = false
    @FocusState private var inspectorFocus: String?
    var assessment: SeriesAssessment? { store.assessments.first { $0.id == series.id } }
    var rule: MappingRule? { store.config.rules.first { $0.id == assessment?.ruleID } }
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Series \(series.number)").font(.headline)
                    Spacer()
                    StatusBadge(status: assessment?.status ?? "Needs review")
                }
                Text(series.name).lineLimit(2).foregroundStyle(.secondary).help(series.name)
                RuleSectionPicker(section: $ruleTab)
            }.padding(12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if ruleTab == .match {
                            if series.decision != "rule" || assessment?.status == "Excluded" ||
                                assessment?.reviewSteps?.contains(where: { ["header-warning", "volume-evidence"].contains($0.id) && $0.blocking }) == true {
                                GroupBox {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text("Series decision").font(.headline)
                                        if series.decision == "exclude" || assessment?.status == "Excluded" ||
                                            assessment?.reviewSteps?.contains(where: { ["header-warning", "volume-evidence"].contains($0.id) && $0.blocking }) == true {
                                            Button("Include this acquisition") { store.includeSeries(series.id) }
                                        }
                                        if series.decision == "include", rule?.action == "exclude" {
                                            Text("This acquisition has an explicit Include decision. Restore the default decision to follow the exclusion rule.")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                        if series.decision != "rule" {
                                            Button("Restore default decision") { store.updateSeries(series.id) { $0.decision = "rule" } }.font(.caption)
                                        }
                                        if series.decision == "exclude" {
                                            TextField("Exclusion reason (optional)", text: Binding(get: { series.reason }, set: { value in
                                                if let index = store.workspace.series.firstIndex(where: { $0.id == series.id }) { store.workspace.series[index].reason = value }
                                            }))
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading).padding(5)
                                }
                            }
                            if let members = assessment?.greMembers {
                                GroupBox("GRE field-map estimate") {
                                    VStack(alignment: .leading) {
                                        ForEach(members, id: \.self) { path in
                                            Text((path as NSString).lastPathComponent).font(.caption).textSelection(.enabled)
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            if let steps = assessment?.reviewSteps, !steps.isEmpty {
                                VStack(alignment: .leading, spacing: 10) {
                                    ForEach(steps) { step in
                                        VStack(alignment: .leading, spacing: 4) {
                                            let accepted = assessment?.output.map { series.accepts(step, for: $0) } ?? false
                                            if accepted {
                                                DisclosureGroup("Warning overridden for this series") {
                                                    Text(step.title).font(.caption)
                                                }
                                            } else {
                                                ReviewStepCard(step: step) { navigate(step.target, proxy: proxy) }
                                            }
                                            if step.allowsOverride, let output = assessment?.output {
                                                Button(accepted ? "Undo warning override" : "Override warning for this series") {
                                                    store.updateSeries(series.id) { $0.setWarning(step, for: output, accepted: !accepted) }
                                                }.disabled(store.busy)
                                            } else if step.id == "conflicting-rules" {
                                                Button("Override assignment for this series…") {
                                                    overrideTarget = "datatype"
                                                    overrideOpen = true
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            if assessment?.reviewSteps?.contains(where: { $0.target == "rules" }) == true {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Repair matching rules").font(.headline)
                                    Text("Edit their conditions so one enabled rule matches this series.").font(.caption).foregroundStyle(.secondary)
                                    Button("Open Configuration Settings") { store.showSettings = true }
                                        .focused($inspectorFocus, equals: "rules")
                                }.padding(10).background(Color.orange.opacity(inspectorFocus == "rules" ? 0.15 : 0.05), in: RoundedRectangle(cornerRadius: 8)).id("rules")
                            }
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text(rule == nil ? "Create a configuration rule" : "Matched configuration rule").font(.headline)
                            if rule == nil, let suggestion = series.suggestion {
                                DisclosureGroup("Suggested: " + suggestion.summary) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(suggestion.reason)
                                        ForEach(suggestion.notes, id: \.self) { Text($0) }
                                    }.font(.caption)
                                }
                            }
                            Text("Use Apply rule to save your edits, or press Return in a text field.").font(.caption).foregroundStyle(.secondary)
                            RuleEditor(store: store, section: $ruleTab, initial: rule ?? store.newRule(for: series), sourceSeries: series, focusRequest: ruleFocus, onFocus: { target in
                                withAnimation { proxy.scrollTo("rule-" + target, anchor: .center) }
                            }) { store.applyRule($0) }
                                .id(rule.map { rule in
                                let encoder = JSONEncoder()
                                encoder.outputFormatting = .sortedKeys
                                return (try? encoder.encode(rule).base64EncodedString()) ?? rule.id
                            } ?? "new")
                        }
                        if ruleTab == .naming {
                            Divider()
                            VStack(alignment: .leading, spacing: 9) {
                                HStack { Text("Series assignment").font(.headline); Spacer(); if series.override != nil || series.filenameLabels != nil { Text("Override").font(.caption).foregroundStyle(.orange) } }
                                Text(assessment?.preview.isEmpty == false ? assessment!.preview : "Assign a rule and study labels to preview the filename.").font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                if let run = assessment?.output?.entities["run"] {
                                    Text("Planned run-" + run + ". Repeated scans and existing output files are numbered automatically.").font(.caption).foregroundStyle(.secondary)
                                }
                                Button("Override assignment for this series…") { overrideTarget = "next"; overrideOpen = true }.font(.caption)
                                if series.override != nil || series.filenameLabels != nil {
                                    Button("Use rule assignment") { store.updateSeries(series.id) { $0.override = nil; $0.filenameLabels = nil } }.font(.caption)
                                }
                            }
                        } else {
                            DisclosureGroup("Converted image evidence", isExpanded: $evidenceExpanded) {
                                VStack(alignment: .leading, spacing: 8) {
                                    if let image = series.convertedImage {
                                        Text(URL(fileURLWithPath: image).lastPathComponent).textSelection(.enabled)
                                    }
                                    Text(series.volumeEvidence).foregroundStyle(.secondary)
                                    ForEach(series.headers.keys.sorted(), id: \.self) { field in
                                        VStack(alignment: .leading, spacing: 2) { Text(field).fontWeight(.medium); Text(series.headers[field] ?? "").foregroundStyle(.secondary).textSelection(.enabled) }
                                    }
                                    Text("Study UID: \(series.studyID)").textSelection(.enabled)
                                }.font(.caption).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                            }.id("evidence")
                        }
                    }.padding(18)
                }.background(.background)
                .task(id: store.reviewNavigation?.id) {
                    guard let request = store.reviewNavigation, request.seriesID == series.id else { return }
                    await Task.yield()
                    navigate(request.target, proxy: proxy)
                }
                    .sheet(item: $filenameAcquisition) { acquisition in
                        BulkFilenameInspector(store: store, acquisition: acquisition).frame(width: 480, height: 330)
                    }
                    .sheet(isPresented: $overrideOpen) { OverrideView(store: store, series: series, initial: assessment?.output ?? BIDSAssignment(), focusTarget: overrideTarget) }
            }
        }
    }
    private func navigate(_ requested: String, proxy: ScrollViewProxy) {
        var target = requested
        if target == "next" {
            guard assessment?.status != "Included" else { return }
            if assessment?.reviewSteps?.contains(where: { $0.target == "rules" && $0.blocking }) == true { target = "rules" }
            else if assessment?.reviewSteps?.contains(where: { $0.target == "override:run" }) == true { target = "override:run" }
        }
        if (target == "filenameLabels" || target == "next"),
           let id = assessment?.reviewSteps?.first(where: { $0.blocking && $0.filenameSeriesID != nil })?.filenameSeriesID {
            filenameAcquisition = store.workspace.series.first { $0.id == id }
        } else if target == "associations" {
            store.page = "Fieldmap associations"
        } else if target == "rules" {
            ruleTab = .match
            withAnimation { proxy.scrollTo("rules", anchor: .center) }
            inspectorFocus = "rules"
        } else if target == "evidence" {
            ruleTab = .match
            evidenceExpanded = true
            withAnimation { proxy.scrollTo("evidence", anchor: .top) }
        } else if target == "sidecars" {
            ruleFocus = InspectorFocusRequest(target: target)
        } else if target.hasPrefix("override:") || series.override != nil || series.filenameLabels?[target] != nil || (rule?.action == "exclude" && series.decision == "include") {
            overrideTarget = target.replacingOccurrences(of: "override:", with: "")
            overrideOpen = true
        } else {
            ruleFocus = InspectorFocusRequest(target: target)
        }
    }
}

struct ReviewStepCard: View {
    var step: ReviewStep
    var onResolve: () -> Void
    @State private var helpOpen = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Text(step.title).font(.callout.weight(.medium)).foregroundStyle(step.blocking ? Color.orange : Color.secondary)
                Spacer(minLength: 4)
                Button { helpOpen.toggle() } label: { Image(systemName: "questionmark.circle").foregroundStyle(.orange) }
                    .buttonStyle(.plain).help(step.instruction).accessibilityLabel("What to do: " + step.title)
                    .popover(isPresented: $helpOpen) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("What to do next").font(.headline)
                            Text(step.instruction).fixedSize(horizontal: false, vertical: true)
                            Button(step.action) { helpOpen = false; onResolve() }
                        }.padding(16).frame(width: 300)
                    }
            }
            Text(step.instruction).font(.caption).foregroundStyle(.secondary)
            Button(step.action, action: onResolve).font(.caption)
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(step.blocking ? 0.07 : 0.025), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct AssignmentEditor: View {
    let schema: NativeFilenameSchema?
    @Binding var output: BIDSAssignment
    var sourceSeries: DICOMSeries? = nil
    var focusRequest: InspectorFocusRequest? = nil
    var onFocus: (String) -> Void = { _ in }
    @FocusState private var fieldFocus: String?
    private let suffixes = ReviewGuidance.suffixes
    private var entityFields: [String] { ReviewGuidance.entities + output.entities.keys.filter { !ReviewGuidance.entities.contains($0) }.sorted() }
    @State private var moreFields = false
    private func entityRow(_ key: String, resolved: BIDSAssignment?) -> some View {
        HStack {
            Text(key).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).frame(width: 36, alignment: .leading)
            TextField(placeholder(for: key), text: Binding(get: { output.entities[key] ?? "" }, set: { value in output.entities[key] = value.isEmpty ? nil : value }))
                .focused($fieldFocus, equals: key).accessibilityLabel(key)
            if output.entities[key] == "*", let resolved {
                Text(resolved.entities[key] ?? (key == "run" ? "Auto" : "—"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !ReviewGuidance.entities.contains(key) { Button("Remove") { output.entities[key] = nil }.help("Remove unsupported entity") }
        }.guidedField(fieldFocus == key).id("rule-" + key)
    }
    private func placeholder(for key: String) -> String {
        switch key {
        case "run": return "Automatic for repeats"
        case "dir", "part": return "Automatic when needed"
        case "task" where output.datatype == "func": return "Required · e.g. rest or nback"
        default: return "Optional label"
        }
    }
    var body: some View {
        let resolved = sourceSeries.map { NativeRules.resolve(output, for: $0, schema: schema) }
        let allowed = schema?.rule(for: output)?.entities
        let fields = entityFields.filter { key in
            let explicit = output.entities[key].map { $0 != "*" } ?? false
            return allowed == nil || allowed?[key] != nil || explicit ||
                (key == "echo" && ["fmap", "dwi"].contains(output.datatype))
        }
        let primary = fields.filter { key in
            ["task", "acq", "dir", "echo"].contains(key) || allowed?[key] == "required"
        }
        let additional = fields.filter { !primary.contains($0) }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Type", selection: $output.datatype) {
                    if output.datatype.isEmpty { Text("Choose type").tag("") }
                    ForEach(["anat", "func", "dwi", "fmap"], id: \.self) { Text($0) }
                }
                    .onChange(of: output.datatype) { _, value in output.suffix = suffixes[value]?.first ?? "T1w" }
                    .focused($fieldFocus, equals: "datatype").guidedField(fieldFocus == "datatype").id("rule-datatype")
                Picker("Suffix", selection: $output.suffix) {
                    if output.suffix.isEmpty { Text("Choose subtype").tag("") }
                    ForEach(suffixes[output.datatype] ?? [output.suffix], id: \.self) { Text($0) }
                }
                .focused($fieldFocus, equals: "suffix").guidedField(fieldFocus == "suffix").id("rule-suffix")
            }
            ForEach(primary, id: \.self) { entityRow($0, resolved: resolved) }
            if !additional.isEmpty {
                DisclosureGroup("More filename fields", isExpanded: $moreFields) {
                    ForEach(additional, id: \.self) { entityRow($0, resolved: resolved) }
                }
            }
        }
        .onAppear {
            if additional.contains(where: { key in output.entities[key].map { $0 != "*" } ?? false }) { moreFields = true }
        }
        .task(id: focusRequest?.id) {
            guard let request = focusRequest else { return }
            await Task.yield()
            let target = request.target == "next" ? ReviewGuidance.firstMissingField(output) : request.target
            if let target, additional.contains(target) { moreFields = true; await Task.yield() }
            fieldFocus = target
            if let target { onFocus(target) }
        }
    }
}

extension View {
    func guidedField(_ active: Bool) -> some View {
        self.padding(3).background(active ? Color.orange.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(active ? Color.orange : .clear, lineWidth: 2))
    }
}

struct RuleSectionPicker: View {
    @Binding var section: RuleEditor.Section
    var body: some View {
        Picker("Rule editor", selection: $section) {
            Text("Match scans").tag(RuleEditor.Section.match)
            Text("Name files").tag(RuleEditor.Section.naming)
        }.pickerStyle(.segmented).labelsHidden()
    }
}

private struct MatchHeaderPicker: NSViewRepresentable {
    @Binding var field: String
    let series: DICOMSeries?

    final class Coordinator: NSObject {
        var selection: Binding<String>
        init(_ selection: Binding<String>) { self.selection = selection }

        @objc func selectField(_ sender: NSPopUpButton) {
            if let field = sender.selectedItem?.representedObject as? String {
                selection.wrappedValue = field
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($field) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        if let cell = button.cell as? NSPopUpButtonCell {
            cell.usesItemFromMenu = false
            cell.menuItem = NSMenuItem()
        }
        button.target = context.coordinator
        button.action = #selector(Coordinator.selectField)
        button.setAccessibilityLabel("Match header")
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for key in NativeBulkImport.indexedFields {
            button.addItem(withTitle: key)
            button.lastItem?.representedObject = key
        }
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.selection = $field
        button.isEnabled = context.environment.isEnabled
        for item in button.itemArray {
            guard let key = item.representedObject as? String else { continue }
            let title = ReviewGuidance.headerMenuTitle(key, from: series)
            let styled = NSMutableAttributedString(string: title, attributes: [.font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize)])
            styled.addAttribute(.font, value: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold),
                                range: NSRange(location: 0, length: (key as NSString).length))
            item.attributedTitle = styled
            item.setAccessibilityLabel(title)
        }
        button.selectItem(at: button.indexOfItem(withRepresentedObject: field))
        (button.cell as? NSPopUpButtonCell)?.menuItem?.title = field
    }
}

struct RuleEditor: View {
    @ObservedObject var store: AppStore
    enum Section { case match, naming }
    @Binding var section: Section
    @State private var draft: MappingRule
    @State private var minimum: String
    @State private var sidecars: String
    @State private var localError: String?
    @State private var assignmentFocus: InspectorFocusRequest?
    @State private var sidecarsExpanded = false
    @FocusState private var controlFocus: String?
    var sourceSeries: DICOMSeries?
    var focusRequest: InspectorFocusRequest?
    var onFocus: (String) -> Void
    var onApply: (MappingRule) -> Void
    init(store: AppStore, section: Binding<Section>, initial: MappingRule, sourceSeries: DICOMSeries? = nil, focusRequest: InspectorFocusRequest? = nil, onFocus: @escaping (String) -> Void = { _ in }, onApply: @escaping (MappingRule) -> Void) {
        _section = section
        self.store = store; self.onApply = onApply
        self.sourceSeries = sourceSeries; self.focusRequest = focusRequest; self.onFocus = onFocus
        _draft = State(initialValue: initial); _minimum = State(initialValue: initial.minimumVolumes.map(String.init) ?? "")
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        _sidecars = State(initialValue: String(data: (try? encoder.encode(initial.sidecarOverrides)) ?? Data("{}".utf8), encoding: .utf8) ?? "{}")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("Rule name") {
                TextField("Rule name", text: $draft.name).labelsHidden().focused($controlFocus, equals: "name")
            }
            .help("This name identifies the rule in the protocol. The header conditions determine which scans match.")
            .id("rule-name")
            if section == .match { matchingFields }
            else if draft.action == "include" { namingFields }
            else { Text("Excluded scans have no output filename.").foregroundStyle(.secondary) }
            if let localError { Text(localError).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Apply rule", action: applyRule).disabled(store.busy)
                Text("Matches \(store.impact(draft)) series").font(.caption).foregroundStyle(.secondary)
            }
        }.textFieldStyle(.roundedBorder)
        .onSubmit { applyRule() }
        .task(id: focusRequest?.id) {
            guard let request = focusRequest else { return }
            await Task.yield()
            focusField(request.target == "next" ? ReviewGuidance.nextRuleField(draft, minimum: minimum) : request.target)
        }
        .onChange(of: draft, initial: true) { _, rule in
            if sourceSeries != nil { store.preview(rule) }
        }
        .onChange(of: sourceSeries?.decision) { _, _ in
            if sourceSeries != nil { store.preview(draft) }
        }
        .onDisappear { if sourceSeries != nil { store.previewIDs = [] } }
    }
    @ViewBuilder private var matchingFields: some View {
        if draft.conditions.count > 1 {
            Picker("Match", selection: Binding(get: { draft.matchAnyCondition == true }, set: { draft.matchAnyCondition = $0 ? true : nil })) {
                Text("All conditions (AND)").tag(false)
                Text("Any condition (OR)").tag(true)
            }
        }
        ForEach(draft.conditions.indices, id: \.self) { index in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    MatchHeaderPicker(field: $draft.conditions[index].field, series: sourceSeries)
                        .onChange(of: draft.conditions[index].field) { _, field in
                            guard sourceSeries != nil else { return }
                            draft.conditions[index].value = ReviewGuidance.headerValue(field, from: sourceSeries) ?? ""
                            controlFocus = "condition-\(index)"
                        }
                    Button { draft.conditions.remove(at: index) } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
                }
                HStack {
                    Picker("Match", selection: $draft.conditions[index].operation) { Text("equals").tag("equals"); Text("glob").tag("glob"); Text("contains").tag("contains") }.labelsHidden().frame(width: 95)
                    TextField("Header value", text: $draft.conditions[index].value)
                        .focused($controlFocus, equals: "condition-\(index)")
                }
                if sourceSeries != nil && (ReviewGuidance.headerValue(draft.conditions[index].field, from: sourceSeries) ?? "").isEmpty {
                    Text("This series has no \(draft.conditions[index].field) value. Choose another header or enter a match value.").font(.caption).foregroundStyle(.orange)
                }
                Toggle("Case sensitive", isOn: $draft.conditions[index].caseSensitive).font(.caption)
            }.padding(8).background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
                .guidedField(controlFocus == "condition-\(index)").id("rule-condition-\(index)")
        }
        Button("Add header condition") {
            draft.conditions.append(MatchCondition(value: ReviewGuidance.headerValue("SeriesDescription", from: sourceSeries) ?? ""))
        }.font(.caption).focused($controlFocus, equals: "addCondition").guidedField(controlFocus == "addCondition").id("rule-addCondition")
        Picker("Rule recommendation", selection: $draft.action) {
            Text("Include").tag("include")
            Text("Exclude").tag("exclude")
        }
        .pickerStyle(.segmented).fixedSize()
        .onChange(of: draft.action) { _, _ in applyRule() }
        if draft.action == "include" {
            HStack { Text("Minimum volumes").font(.caption); TextField("No minimum", text: $minimum).frame(width: 95).focused($controlFocus, equals: "minimum") }
                .guidedField(controlFocus == "minimum").id("rule-minimum")
            Text("Matching scans below this minimum or with an unknown count need review.").font(.caption).foregroundStyle(.secondary)
        }
        if !draft.blockedReasons.isEmpty {
            Text(draft.blockedReasons.joined(separator: "\n")).font(.caption).foregroundStyle(.orange)
            Button("I have repaired the unsupported settings") { draft.blockedReasons = [] }.font(.caption)
                .focused($controlFocus, equals: "migration").guidedField(controlFocus == "migration").id("rule-migration")
        }
    }
    @ViewBuilder private var namingFields: some View {
        Button("Auto-fill empty entities") {
            for key in ReviewGuidance.entities where draft.output.entities[key] == nil { draft.output.entities[key] = "*" }
        }.font(.caption).disabled(ReviewGuidance.entities.allSatisfy { draft.output.entities[$0] != nil })
        Text("Use * to take the filename label from each matched scan.").font(.caption).foregroundStyle(.secondary)
        AssignmentEditor(schema: store.workspace.filenameSchema, output: $draft.output, sourceSeries: sourceSeries, focusRequest: assignmentFocus, onFocus: onFocus)
        if draft.output.datatype == "func", draft.output.suffix == "bold" {
            Toggle("Sparse BOLD acquisition", isOn: Binding(get: { draft.sparseBOLD == true }, set: { draft.sparseBOLD = $0 ? true : nil }))
                .onChange(of: draft.sparseBOLD) { _, _ in applyRule() }
        }
        DisclosureGroup("Sidecar metadata overrides", isExpanded: $sidecarsExpanded) {
            Text("Verified JSON values added after conversion. Manage B0 references in Fieldmap associations.").font(.caption).foregroundStyle(.secondary)
            if draft.output.datatype == "func", draft.output.suffix == "bold" {
                Text("Set a timing key to null to remove its scanner value. Dataset-level timing can still be inherited.").font(.caption)
            }
            TextField("Sidecar JSON", text: $sidecars, axis: .vertical)
                .font(.system(.caption, design: .monospaced)).lineLimit(4...10).focused($controlFocus, equals: "sidecars")
        }.font(.caption).guidedField(controlFocus == "sidecars").id("rule-sidecars")
    }
    private func applyRule() {
        guard !store.busy else { return }
        let next = ReviewGuidance.nextRuleField(draft, minimum: minimum)
        guard next == "applyRule" else {
            localError = "Complete the highlighted setting and press Return."
            focusField(next)
            return
        }
        if draft.action == "include", let sourceSeries, NativeRules.matches(draft, sourceSeries),
           let field = ReviewGuidance.firstMissingField(NativeRules.resolve(draft.output, for: sourceSeries, schema: store.workspace.filenameSchema)) {
            localError = "Enter a value for \(field) for this acquisition."
            focusField(field)
            return
        }
        var rule = draft
        if draft.action == "exclude" {
            // Naming metadata and volume checks are inactive for an exclusion rule.
            // Retain the saved settings for a later switch back to Include.
            localError = nil
            onApply(rule)
            return
        }
        rule.minimumVolumes = Int(minimum)
        do {
            rule.sidecarOverrides = try JSONDecoder().decode([String: JSONValue].self, from: Data(sidecars.utf8))
            localError = nil
            onApply(rule)
        } catch {
            localError = "Correct the sidecar JSON and press Return. " + error.localizedDescription
            focusField("sidecars")
        }
    }
    private func focusField(_ target: String) {
        if ["datatype", "suffix"].contains(target) || draft.output.entities.keys.contains(target) || ReviewGuidance.entities.contains(target) {
            section = .naming
            controlFocus = nil
            assignmentFocus = InspectorFocusRequest(target: target)
        } else {
            section = target == "sidecars" ? .naming : .match
            if target == "sidecars" { sidecarsExpanded = true }
            let field = target == "applyRule" ? "name" : target
            controlFocus = field
            onFocus(field)
        }
    }
}

struct OverrideView: View {
    @ObservedObject var store: AppStore
    var series: DICOMSeries
    @State private var output: BIDSAssignment
    @State private var focusRequest: InspectorFocusRequest?
    @State private var validationMessage: String?
    var focusTarget: String
    @Environment(\.dismiss) private var dismiss
    init(store: AppStore, series: DICOMSeries, initial: BIDSAssignment, focusTarget: String = "next") {
        self.store = store; self.series = series; self.focusTarget = focusTarget; _output = State(initialValue: initial)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Override series \(series.number) assignment").font(.title2.bold())
            Text("Only this acquisition. The reusable rule and Include/Exclude decision stay unchanged.").foregroundStyle(.secondary)
            AssignmentEditor(schema: store.workspace.filenameSchema, output: $output, focusRequest: focusRequest)
                .onSubmit { applyOverride() }
            if let validationMessage { Text(validationMessage).foregroundStyle(.orange).font(.caption) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Apply override", action: applyOverride).buttonStyle(.borderedProminent)
            }
        }.padding(24).frame(width: 460)
        .onAppear { focusRequest = InspectorFocusRequest(target: focusTarget) }
    }
    private func applyOverride() {
        if let field = ReviewGuidance.firstMissingField(output) {
            validationMessage = "Complete the highlighted \(field) field, then apply the override."
            focusRequest = InspectorFocusRequest(target: field)
        } else {
            store.updateSeries(series.id) { $0.override = output; $0.filenameLabels = nil }
            dismiss()
        }
    }
}

struct ProtocolSettingsView: View {
    @ObservedObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var ruleTab = RuleEditor.Section.match
    @State private var editing: MappingRule?
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack { Text("Configuration settings").font(.title2.bold()); Spacer(); Button("Done") { dismiss() } }
            TextField("Protocol name", text: $store.config.name).onChange(of: store.config.name) { store.dirty = true }
            HStack {
                VStack(alignment: .leading) { Text("Default output directory").font(.headline); Text(store.config.defaultOutputDirectory.isEmpty ? "Not set" : store.config.defaultOutputDirectory).font(.caption).textSelection(.enabled) }
                Spacer(); Button("Choose…") { store.chooseOutput(useAsDefault: true) }
            }
            Text("Participant labels are suggested from unused numeric labels in the output dataset. Participant and session labels can be edited in Output.").font(.caption).foregroundStyle(.secondary)
            HStack { Text("Saved rules, including unmatched rules").font(.headline); Spacer(); Button("Add rule") { editing = store.newRule(for: nil) } }
            List {
                ForEach(store.config.rules) { rule in
                    HStack {
                        VStack(alignment: .leading) { Text(rule.name); Text(rule.blockedReasons.isEmpty ? "\(store.impact(rule)) matching series" : "Disabled · migration needs review").font(.caption).foregroundStyle(rule.blockedReasons.isEmpty ? Color.secondary : Color.orange) }
                        Spacer(); Button("Edit") { editing = rule }
                        Button { store.config.rules.removeAll { $0.id == rule.id }; store.dirty = true; store.refresh() } label: { Image(systemName: "trash") }
                    }
                }
            }.frame(minHeight: 130)
            Divider()
            HStack { Text("Saves rules and association recipes. Series exclusions and overrides belong only to the current import.").font(.caption).foregroundStyle(.secondary); Spacer(); ConfigurationSaveMenu(save: store.saveConfiguration) }
        }.padding(24).frame(width: 680, height: 600).textFieldStyle(.roundedBorder)
        .sheet(item: $editing, onDismiss: { ruleTab = .match }) { rule in
            VStack(alignment: .leading) {
                HStack { Text("Edit reusable rule").font(.title2.bold()); Spacer(); Button("Close") { editing = nil } }.padding()
                RuleSectionPicker(section: $ruleTab).padding(.horizontal)
                Text("Use Apply rule to save your edits, or press Return in a text field.").font(.caption).foregroundStyle(.secondary).padding(.horizontal)
                ScrollView { RuleEditor(store: store, section: $ruleTab, initial: rule) { store.applyRule($0); editing = nil }.padding() }
            }.frame(width: 520, height: 720)
        }
    }
}
