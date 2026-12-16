//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import SwiftUI

struct SeriesInspector: View {
    @ObservedObject var store: AppStore
    var series: DICOMSeries
    @State private var overrideOpen = false
    @State private var overrideTarget = "next"
    @State private var ruleFocus: InspectorFocusRequest?
    @State private var evidenceExpanded = false
    @FocusState private var inspectorFocus: String?
    var assessment: SeriesAssessment? { store.assessments.first { $0.id == series.id } }
    var rule: MappingRule? { store.config.rules.first { $0.id == assessment?.ruleID } }
    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) { Text("Series \(series.number)").font(.title2.bold()); Text(series.name).foregroundStyle(.secondary) }
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Series decision").font(.headline)
                        Text("Only this acquisition in the current import.").font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button { store.includeSeries(series.id) } label: { Label("Include", systemImage: series.decision == "include" ? "checkmark.circle.fill" : "checkmark.circle") }
                            Button { store.updateSeries(series.id) { $0.decision = "exclude" } } label: { Label("Exclude", systemImage: series.decision == "exclude" ? "minus.circle.fill" : "minus.circle") }
                            Spacer()
                        }
                        StatusBadge(status: assessment?.status ?? "Needs review")
                        if series.decision == "include" {
                            Text(assessment?.status == "Included" ? "Included. No more series settings are required here." : "Include selected. Complete the assignment below to finish this series.")
                                .font(.caption).foregroundStyle(assessment?.status == "Included" ? Color.green : Color.orange)
                        }
                        if series.decision != "rule" { Button("Use rule recommendation") { store.updateSeries(series.id) { $0.decision = "rule" } }.font(.caption) }
                        else { Text("Using rule recommendation").font(.caption).foregroundStyle(.secondary) }
                        if series.decision == "exclude" {
                            TextField("Exclusion reason (optional)", text: Binding(get: { series.reason }, set: { value in
                                if let index = store.workspace.series.firstIndex(where: { $0.id == series.id }) { store.workspace.series[index].reason = value }
                            }))
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(5)
                }
                if let steps = assessment?.reviewSteps, !steps.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(steps) { step in
                            ReviewStepCard(step: step) { navigate(step.target, proxy: proxy) }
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
                VStack(alignment: .leading, spacing: 8) {
                    Text(rule == nil ? "Create a configuration rule" : "Matched configuration rule").font(.headline)
                    if rule == nil, let suggestion = series.suggestion {
                        VStack(alignment: .leading, spacing: 7) {
                            Label("Suggested: " + suggestion.summary, systemImage: "lightbulb").fontWeight(.medium)
                            Text(suggestion.reason).font(.caption)
                            ForEach(suggestion.notes, id: \.self) { Text($0).font(.caption) }
                            Text("Review the proposed assignment below, then Apply rule to use it. Saving the configuration reuses the exact header match on future imports.").font(.caption).foregroundStyle(.secondary)
                        }.padding(10).background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                    Text("Edits affect matching scans and save with the protocol. Manual Include/Exclude decisions stay in place.").font(.caption).foregroundStyle(.secondary)
                    RuleEditor(store: store, initial: rule ?? store.newRule(for: series), sourceSeries: series, focusRequest: ruleFocus, onFocus: { target in
                        withAnimation { proxy.scrollTo("rule-" + target, anchor: .center) }
                    }) { store.applyRule($0) }
                        .id(rule.map { (try? JSONEncoder().encode($0).base64EncodedString()) ?? $0.id } ?? "new")
                }
                Divider()
                VStack(alignment: .leading, spacing: 9) {
                    HStack { Text("Series assignment").font(.headline); Spacer(); if series.override != nil { Text("Override").font(.caption).foregroundStyle(.orange) } }
                    Text(assessment?.preview.isEmpty == false ? assessment!.preview : "Assign a rule and study labels to preview the filename.").font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    if let run = assessment?.output?.entities["run"] {
                        Text("Planned run-" + run + ". Repeated scans and existing output files are numbered automatically.").font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Override assignment for this series…") { overrideTarget = "next"; overrideOpen = true }.font(.caption)
                    if series.override != nil { Button("Use rule assignment") { store.updateSeries(series.id) { $0.override = nil } }.font(.caption) }
                }
                DisclosureGroup("DICOM header evidence", isExpanded: $evidenceExpanded) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(series.files.count) files · \(series.frameCount) frames").fontWeight(.medium)
                        Text(series.volumeEvidence).foregroundStyle(.secondary)
                        ForEach(series.headers.keys.sorted(), id: \.self) { field in
                            VStack(alignment: .leading, spacing: 2) { Text(field).fontWeight(.medium); Text(series.headers[field] ?? "").foregroundStyle(.secondary).textSelection(.enabled) }
                        }
                        Text("Study UID: \(series.studyID)").textSelection(.enabled)
                    }.font(.caption).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                }.id("evidence")
            }.padding(18)
        }.background(.background)
        .task(id: store.reviewNavigation?.id) {
            guard let request = store.reviewNavigation, request.seriesID == series.id else { return }
            await Task.yield()
            navigate(request.target, proxy: proxy)
        }
        .sheet(isPresented: $overrideOpen) { OverrideView(store: store, series: series, initial: assessment?.output ?? BIDSAssignment(), focusTarget: overrideTarget) }
        }
    }
    private func navigate(_ requested: String, proxy: ScrollViewProxy) {
        var target = requested
        if target == "next" {
            guard assessment?.status != "Included" else { return }
            if assessment?.reviewSteps?.contains(where: { $0.target == "rules" && $0.blocking }) == true { target = "rules" }
            else if assessment?.reviewSteps?.contains(where: { $0.target == "override:run" }) == true { target = "override:run" }
        }
        if target == "rules" {
            withAnimation { proxy.scrollTo("rules", anchor: .center) }
            inspectorFocus = "rules"
        } else if target == "evidence" {
            evidenceExpanded = true
            withAnimation { proxy.scrollTo("evidence", anchor: .top) }
        } else if target.hasPrefix("override:") || series.override != nil || (rule?.action == "exclude" && series.decision == "include") {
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
    @Binding var output: BIDSAssignment
    var focusRequest: InspectorFocusRequest? = nil
    var onFocus: (String) -> Void = { _ in }
    @FocusState private var fieldFocus: String?
    private let suffixes = ReviewGuidance.suffixes
    private var entityFields: [String] { ReviewGuidance.entities + output.entities.keys.filter { !ReviewGuidance.entities.contains($0) }.sorted() }
    var body: some View {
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
            ForEach(entityFields, id: \.self) { key in
                HStack {
                    Text(key).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).frame(width: 36, alignment: .leading)
                    TextField(key == "run" ? "Automatic for repeats" : key == "task" && output.datatype == "func" ? "Required · e.g. rest or nback" : "Optional label", text: Binding(get: { output.entities[key] ?? "" }, set: { value in output.entities[key] = value.isEmpty ? nil : value }))
                        .focused($fieldFocus, equals: key).accessibilityLabel(key)
                    if !ReviewGuidance.entities.contains(key) { Button("Remove") { output.entities[key] = nil }.help("Remove unsupported entity") }
                }.guidedField(fieldFocus == key).id("rule-" + key)
            }
        }
        .task(id: focusRequest?.id) {
            guard let request = focusRequest else { return }
            await Task.yield()
            let target = request.target == "next" ? ReviewGuidance.firstMissingField(output) : request.target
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

struct RuleEditor: View {
    @ObservedObject var store: AppStore
    @State private var draft: MappingRule
    @State private var minimum: String
    @State private var sidecars: String
    @State private var confirm = false
    @State private var localError: String?
    @State private var assignmentFocus: InspectorFocusRequest?
    @State private var sidecarsExpanded = false
    @FocusState private var controlFocus: String?
    @State private var highlightedControl: String?
    var sourceSeries: DICOMSeries?
    var focusRequest: InspectorFocusRequest?
    var onFocus: (String) -> Void
    var onApply: (MappingRule) -> Void
    init(store: AppStore, initial: MappingRule, sourceSeries: DICOMSeries? = nil, focusRequest: InspectorFocusRequest? = nil, onFocus: @escaping (String) -> Void = { _ in }, onApply: @escaping (MappingRule) -> Void) {
        self.store = store; self.onApply = onApply
        self.sourceSeries = sourceSeries; self.focusRequest = focusRequest; self.onFocus = onFocus
        _draft = State(initialValue: initial); _minimum = State(initialValue: initial.minimumVolumes.map(String.init) ?? "")
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        _sidecars = State(initialValue: String(data: (try? encoder.encode(initial.sidecarOverrides)) ?? Data("{}".utf8), encoding: .utf8) ?? "{}")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Rule name", text: $draft.name)
            ForEach(draft.conditions.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Picker("Header", selection: $draft.conditions[index].field) {
                            ForEach(["ProtocolName", "SeriesDescription", "ImageType", "Modality", "Manufacturer", "SequenceName", "ScanningSequence", "SequenceVariant", "MRAcquisitionType", "EchoTime", "RepetitionTime", "FlipAngle", "EchoNumbers", "SeriesNumber", "Rows", "Columns", "InPlanePhaseEncodingDirection"], id: \.self) { Text($0) }
                        }.labelsHidden().onChange(of: draft.conditions[index].field) { _, field in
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
            Button("Add header condition (AND)") {
                draft.conditions.append(MatchCondition(value: ReviewGuidance.headerValue("SeriesDescription", from: sourceSeries) ?? ""))
            }.font(.caption).focused($controlFocus, equals: "addCondition").guidedField(controlFocus == "addCondition").id("rule-addCondition")
            Picker("Rule recommendation", selection: $draft.action) { Text("Include").tag("include"); Text("Exclude").tag("exclude") }
            if draft.action == "include" {
                AssignmentEditor(output: $draft.output, focusRequest: assignmentFocus, onFocus: onFocus)
                HStack { Text("Minimum volumes").font(.caption); TextField("No minimum", text: $minimum).frame(width: 95).focused($controlFocus, equals: "minimum") }
                    .guidedField(controlFocus == "minimum").id("rule-minimum")
                Text("Below the minimum or unknown → Needs review. This does not prove an acquisition is incomplete.").font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("Sidecar metadata overrides", isExpanded: $sidecarsExpanded) {
                    Text("Verified JSON values added after conversion. Manage B0 references in Associations.").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $sidecars).font(.system(.caption, design: .monospaced)).frame(height: 120).border(.quaternary).focused($controlFocus, equals: "sidecars")
                }.font(.caption).guidedField(controlFocus == "sidecars").id("rule-sidecars")
            }
            if !draft.blockedReasons.isEmpty {
                Text(draft.blockedReasons.joined(separator: "\n")).font(.caption).foregroundStyle(.orange)
                Button("I have repaired the unsupported settings") { draft.blockedReasons = [] }.font(.caption)
                    .focused($controlFocus, equals: "migration").guidedField(controlFocus == "migration").id("rule-migration")
            }
            if let localError { Text(localError).font(.caption).foregroundStyle(.red) }
            HStack {
                Text("Matches \(store.impact(draft)) series").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Apply rule…") {
                    do {
                        let next = ReviewGuidance.nextRuleField(draft, minimum: minimum)
                        if next != "applyRule" {
                            localError = "Complete the highlighted setting, then apply the rule."
                            focusField(next)
                            return
                        }
                        if !minimum.isEmpty && (Int(minimum) == nil || Int(minimum)! < 1) { throw Engine.engineError("Minimum volumes must be a positive integer.") }
                        guard !draft.conditions.isEmpty, draft.conditions.allSatisfy({ !$0.field.isEmpty && !$0.value.isEmpty }) else { throw Engine.engineError("Add a header field and nonempty match value.") }
                        draft.minimumVolumes = Int(minimum)
                        do { draft.sidecarOverrides = try JSONDecoder().decode([String: JSONValue].self, from: Data(sidecars.utf8)) }
                        catch { focusField("sidecars"); throw Engine.engineError("Correct the sidecar JSON, then apply the rule. " + error.localizedDescription) }
                        localError = nil; confirm = true
                    } catch { localError = error.localizedDescription }
                }.buttonStyle(.borderedProminent).focusable().focused($controlFocus, equals: "applyRule").guidedField(highlightedControl == "applyRule").id("rule-applyRule")
            }
        }.textFieldStyle(.roundedBorder)
        .task(id: focusRequest?.id) {
            guard let request = focusRequest else { return }
            await Task.yield()
            focusField(request.target == "next" ? ReviewGuidance.nextRuleField(draft, minimum: minimum) : request.target)
        }
        .alert("Apply reusable rule?", isPresented: $confirm) {
            Button("Apply rule") { onApply(draft) }; Button("Cancel", role: .cancel) { }
        } message: {
            Text("This rule will match \(store.impact(draft)) current series. All assignments will be recalculated; scans that no longer match may need review. Manual Include/Exclude decisions and assignment overrides remain. Save the configuration to reuse this rule on future imports.")
        }
    }
    private func focusField(_ target: String) {
        highlightedControl = target
        if ["datatype", "suffix"].contains(target) || draft.output.entities.keys.contains(target) || ReviewGuidance.entities.contains(target) {
            controlFocus = nil
            assignmentFocus = InspectorFocusRequest(target: target)
        } else {
            if target == "sidecars" { sidecarsExpanded = true }
            controlFocus = target
            onFocus(target)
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
            AssignmentEditor(output: $output, focusRequest: focusRequest)
            if let validationMessage { Text(validationMessage).foregroundStyle(.orange).font(.caption) }
            HStack { Spacer(); Button("Cancel") { dismiss() }; Button("Apply override") {
                if let field = ReviewGuidance.firstMissingField(output) {
                    validationMessage = "Complete the highlighted \(field) field, then apply the override."
                    focusRequest = InspectorFocusRequest(target: field)
                } else { store.updateSeries(series.id) { $0.override = output }; dismiss() }
            }.buttonStyle(.borderedProminent) }
        }.padding(24).frame(width: 460)
        .onAppear { focusRequest = InspectorFocusRequest(target: focusTarget) }
    }
}

struct SettingsView: View {
    @ObservedObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var editing: MappingRule?
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack { Text("Configuration settings").font(.title2.bold()); Spacer(); Button("Done") { dismiss() } }
            TextField("Protocol name", text: $store.config.name).onChange(of: store.config.name) { store.dirty = true }
            HStack {
                VStack(alignment: .leading) { Text("Default output directory").font(.headline); Text(store.config.defaultOutputDirectory.isEmpty ? "Not set" : store.config.defaultOutputDirectory).font(.caption).textSelection(.enabled) }
                Spacer(); Button("Choose…") { store.chooseOutput(useAsDefault: true) }
            }
            Text("Participant labels are suggested from unused numeric labels in the output dataset. Confirm identity and session for each imported study before conversion.").font(.caption).foregroundStyle(.secondary)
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
            HStack { VStack(alignment: .leading) { Text("dcm2niix executable").font(.headline); Text(store.dcm2niixPath.isEmpty ? "Not found" : store.dcm2niixPath).font(.caption).textSelection(.enabled) }; Spacer(); Button("Locate…") { store.locateConverter() } }
            HStack { Text("Saves rules and association recipes. Series exclusions and overrides belong only to the current import.").font(.caption).foregroundStyle(.secondary); Spacer(); Button("Save configuration…") { store.saveConfiguration() } }
        }.padding(24).frame(width: 680, height: 600).textFieldStyle(.roundedBorder)
        .sheet(item: $editing) { rule in
            VStack(alignment: .leading) {
                HStack { Text("Edit reusable rule").font(.title2.bold()); Spacer(); Button("Close") { editing = nil } }.padding()
                ScrollView { RuleEditor(store: store, initial: rule) { store.applyRule($0); editing = nil }.padding() }
            }.frame(width: 520, height: 720)
        }
    }
}
