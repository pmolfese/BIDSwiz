//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import SwiftUI
import AppKit

struct AssociationsView: View {
    @ObservedObject var store: AppStore
    @State private var sources: Set<String> = []
    @State private var targets: Set<String> = []
    @State private var name = "B0 correction"
    @State private var reusable = true
    @State private var selectedID: AssociationEntry.ID?
    var included: [DICOMSeries] {
        let ids = Set(store.assessments.filter { $0.status == "Included" }.map(\.id))
        return store.workspace.series.filter { ids.contains($0.id) }
    }

    var body: some View {
        let entries = NativeConversion.associationEntries(store.workspace, store.config, store.assessments)
        let selected = entries.first { $0.id == selectedID }
        let rulesBySeries = Dictionary(uniqueKeysWithValues: store.assessments.compactMap { record in
            record.ruleID.map { (record.id, $0) }
        })
        let missingRules = reusable ? sources.union(targets).subtracting(rulesBySeries.keys) : []
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Fieldmap associations").font(.largeTitle.bold())
                Toggle("Automatically associate matching blips and runs", isOn: Binding(
                    get: { store.workspace.autoAssociateBlips != false },
                    set: { store.workspace.autoAssociateBlips = $0 }
                ))
                if store.workspace.autoAssociateBlips != false {
                    Picker("Multi-echo correction", selection: Binding(
                        get: { store.config.matchBlipEchoes },
                        set: { store.config.matchBlipEchoes = $0; store.dirty = true }
                    )) {
                        Text("Match corresponding echoes").tag(true)
                        Text("Share one estimate across echoes").tag(false)
                    }.fixedSize()
                    .help("Match corresponding echoes links each blip to scans with the same echo number. Share one estimate links the blip echoes together to correct all target echoes.")
                }
                if entries.isEmpty {
                    Text("No associations. Choose correction sources and their target scans below.").foregroundStyle(.secondary)
                } else {
                    Table(entries, selection: $selectedID) {
                        TableColumn("Association") { entry in Text(entry.name) }
                        TableColumn("Type") { entry in Text(entry.id.scope) }.width(120)
                        TableColumn("Sources") { entry in Text(String(entry.sourceIDs.count)) }.width(65)
                        TableColumn("Targets") { entry in Text(String(entry.targetIDs.count)) }.width(65)
                    }
                    .frame(height: CGFloat(min(entries.count, 6)) * 28 + 36)
                    .onDeleteCommand {
                        if store.page == "Fieldmap associations", let selected { remove(selected) }
                    }
                }
                if let selected {
                    HStack {
                        Text(selected.name).font(.headline)
                        Spacer()
                        Button("New association") { selectedID = nil }
                        Button(selected.id.scope == "Protocol recipe" ? "Delete recipe" : "Delete association") { remove(selected) }
                    }
                    if let issue = selected.issue { Text(issue).foregroundStyle(.orange) }
                    if case .recipe(let id) = selected.id, let recipe = store.config.associationRules.first(where: { $0.id == id }) {
                        Text(ruleNames(recipe.sourceRuleIDs) + " → " + ruleNames(recipe.targetRuleIDs)).foregroundStyle(.secondary)
                    }
                } else {
                    HStack { TextField("Association name", text: $name); Toggle("Save as protocol recipe", isOn: $reusable) }
                }
                HStack(alignment: .top, spacing: 16) {
                    selection("Correction sources", draft: $sources, members: selected?.sourceIDs, missingRules: missingRules)
                    selection("Target scans", draft: $targets, members: selected?.targetIDs, missingRules: missingRules)
                }
                if selected == nil {
                    HStack {
                        if missingRules.isEmpty {
                            Text(reusable ? "Apply these rules within each matching study." : "Link these scans in this import.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Create a matching rule in Review series for each marked scan, or turn off “Save as protocol recipe” to link these scans for this import.")
                                .font(.callout)
                        }
                        Spacer()
                        Button("Add association") { add(rulesBySeries: rulesBySeries) }
                            .buttonStyle(.borderedProminent)
                            .disabled(sources.isEmpty || targets.isEmpty || !missingRules.isEmpty)
                    }
                }
            }.padding(24)
        }.textFieldStyle(.roundedBorder)
    }

    private func remove(_ entry: AssociationEntry) {
        selectedID = nil
        store.removeAssociation(entry)
    }

    private func selection(_ title: String, draft: Binding<Set<String>>, members: Set<String>?, missingRules: Set<String>) -> some View {
        let includedIDs = Set(included.map(\.id))
        let scans = store.workspace.series.filter { includedIDs.contains($0.id) || members?.contains($0.id) == true }
        return GroupBox(title) {
            VStack(alignment: .leading, spacing: 2) {
                if scans.isEmpty { Text("Include and map scans in Review first.").foregroundStyle(.secondary) }
                ForEach(scans) { series in
                    let label = VStack(alignment: .leading) {
                        Text("\(series.number) · \(series.name)")
                        if let study = store.workspace.studies.first(where: { $0.id == series.studyID }) {
                            Text(["sub-" + study.participant, study.date].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if members == nil && draft.wrappedValue.contains(series.id) && missingRules.contains(series.id) {
                            Label("Needs a Review rule", systemImage: "exclamationmark.circle")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if !includedIDs.contains(series.id) { Text("Outside included scans").font(.caption) }
                    }
                    if let members {
                        let member = members.contains(series.id)
                        HStack {
                            Image(systemName: member ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(member ? Color.accentColor : Color.secondary.opacity(0.5))
                            label
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                        .background(member ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .accessibilityElement(children: .combine)
                        .accessibilityValue(member ? "In selected association" : "Outside selected association")
                    } else {
                        Toggle(isOn: Binding(get: { draft.wrappedValue.contains(series.id) }, set: { checked in
                            if checked { draft.wrappedValue.insert(series.id) } else { draft.wrappedValue.remove(series.id) }
                        })) { label }.padding(6)
                    }
                }
            }.padding(4).frame(maxWidth: .infinity, minHeight: 100, alignment: .topLeading)
        }.frame(maxWidth: .infinity)
    }

    private func ruleNames(_ ids: [String]) -> String {
        ids.map { id in store.config.rules.first { $0.id == id }?.name ?? "Missing rule" }.joined(separator: ", ")
    }

    private func add(rulesBySeries: [String: String]) {
        let selected = included.filter { sources.union(targets).contains($0.id) }
        guard Set(selected.map(\.studyID)).count == 1 else { store.error = "Select sources and targets from a single study to define this association."; return }
        if reusable {
            guard sources.union(targets).isSubset(of: rulesBySeries.keys) else { return }
            let sourceRules = Set(sources.compactMap { rulesBySeries[$0] })
            let targetRules = Set(targets.compactMap { rulesBySeries[$0] })
            store.config.associationRules.append(AssociationRecipe(name: name, sourceRuleIDs: sourceRules.sorted(), targetRuleIDs: targetRules.sorted()))
            store.dirty = true
        } else { store.workspace.associations.append(ScanAssociation(name: name, sourceIDs: sources.sorted(), targetIDs: targets.sorted())) }
        sources = []; targets = []
    }
}

struct OutputView: View {
    @ObservedObject var store: AppStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Text("Review output").font(.largeTitle.bold())
                    Spacer()
                    Text("BIDS " + store.workspace.targetBIDSVersion).foregroundStyle(.secondary)
                }
                if !store.workspace.series.isEmpty {
                    Label("Using images converted at import", systemImage: "checkmark.circle")
                } else { ConverterSummaryView() }
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("BIDS dataset directory").font(.headline)
                        Text(store.workspace.outputDirectory.isEmpty ? "Choose a destination" : store.workspace.outputDirectory).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer(); Button("Choose folder…") { store.chooseOutput() }
                }
                Text("Study assignments").font(.title3.bold())
                Text("Labels below are suggestions, not inferred identities. Edit the participant or session as needed. Enter labels without sub- or ses-; leave session empty to omit it.").foregroundStyle(.secondary)
                ForEach(store.workspace.studies.indices, id: \.self) { index in
                    studyRow(index)
                }
                if let recordings = store.workspace.physiology, !recordings.isEmpty {
                    let targets = NativePhysiology.targets(store.workspace, store.assessments)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Physiological recordings").font(.headline)
                            Spacer()
                            Button("Review physiology") { store.page = "Physiology" }
                        }
                        if let timing = store.config.enabledPhysiologyTiming {
                            if let issue = NativePhysiology.issue(store.workspace, store.assessments, timing) {
                                Label(issue, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                            } else {
                                Text("\(targets.count) of \(recordings.count) recordings will be exported.")
                                if targets.count < recordings.count {
                                    Text("Recordings assigned to scans outside the included BOLD runs are skipped.").foregroundStyle(.secondary)
                                }
                                if !targets.isEmpty {
                                    DisclosureGroup("Planned recording files") {
                                        ForEach(targets, id: \.recording.id) { target in
                                            Text(target.stem + ".tsv.gz").font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                        }
                                    }
                                }
                            }
                        } else {
                            Text("Recording export is off. All \(recordings.count) recordings will be skipped.").foregroundStyle(.secondary)
                        }
                    }
                }
                Divider()
                HStack { Text("Planned NIfTI files").font(.title3.bold()); Spacer(); Text("\(store.includedCount) included · \(store.excludedCount) excluded").foregroundStyle(.secondary) }
                Text("Repeated assignments receive unused run numbers automatically. Each image also receives a JSON sidecar; DWI retains bval/bvec files. Actual converter outputs are checked before publication. New participants are added to participants.tsv.").font(.caption).foregroundStyle(.secondary)
                ForEach(store.assessments.filter { $0.status != "Excluded" }) { record in
                    let series = store.workspace.series.first { $0.id == record.id }
                    HStack(alignment: .top) {
                        StatusBadge(status: record.status).frame(width: 110, alignment: .leading)
                        if let series {
                            ScanPreviewButton(series: series)
                        }
                        Text(record.preview.isEmpty ? "Mapping needed" : record.preview).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        if !record.preview.isEmpty, let series {
                            FilenameExplanationButton(record: record, series: series, schema: store.workspace.filenameSchema,
                                mapping: store.config.rules.first { $0.id == record.ruleID })
                        }
                        Spacer(minLength: 0)
                    }
                }
                if store.reviewCount > 0 { Text("Resolve or exclude \(store.reviewCount) series in Review before conversion.").foregroundStyle(.orange) }
                GroupBox("First-build checks") {
                    Text("BIDS naming and selected MRI metadata are checked here. The full BIDS validator is not run, events files are not generated, and images are not defaced. dcm2niix anonymizes its sidecars, but this app does not guarantee complete de-identification.").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
                if let report = store.conversionReport {
                    Button("Reveal conversion report") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: report)]) }
                }
            }.padding(30)
        }.textFieldStyle(.roundedBorder)
    }
    func studyRow(_ index: Int) -> some View {
        let study = store.workspace.studies[index]
        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack { Text(study.description).fontWeight(.medium); Text(study.date).foregroundStyle(.secondary); Spacer(); Text(study.patientID.isEmpty ? "Study UID: \(study.id)" : "DICOM PatientID: \(study.patientID)").font(.caption).textSelection(.enabled) }
                HStack {
                    Text("sub-")
                    TextField("Participant", text: Binding(get: { store.workspace.studies[index].participant },
                        set: { store.editStudyLabel(index, \.participant, $0) })).frame(width: 100)
                    Text("ses-")
                    TextField("Optional", text: Binding(get: { store.workspace.studies[index].session },
                        set: { store.editStudyLabel(index, \.session, $0) })).frame(width: 90)
                    Button("Next session") { suggestSession(index) }.disabled(!NativeRules.label(study.participant))
                    Spacer()
                    if let issue = NativeConversion.studyLabelIssues(store.workspace, store.assessments)[study.id] {
                        Text(issue).font(.caption).foregroundStyle(.orange)
                    }
                }
            }.padding(8)
        }
    }
    func suggestSession(_ index: Int) {
        let participant = store.workspace.studies[index].participant
        let directory = URL(fileURLWithPath: store.workspace.outputDirectory).appendingPathComponent("sub-" + participant)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var used = Set(names.filter { $0.hasPrefix("ses-") }.map { String($0.dropFirst(4)) })
        for (other, study) in store.workspace.studies.enumerated() where other != index && study.participant == participant { used.insert(study.session) }
        var next = 1
        while used.contains(String(format: "%02d", next)) { next += 1 }
        store.editStudyLabel(index, \.session, String(format: "%02d", next))
    }
}
