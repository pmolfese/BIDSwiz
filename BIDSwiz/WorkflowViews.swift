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
    var included: [DICOMSeries] { store.workspace.series.filter { series in store.assessments.contains { $0.id == series.id && $0.status == "Included" } } }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Associations").font(.largeTitle.bold())
                Text("Connect B0 distortion-correction sources to the scans they correct. Reverse phase-encoded scans belong here too.").foregroundStyle(.secondary)
                Text("This version writes B0FieldIdentifier, B0FieldSource, and IntendedFor. SBRef pairing and multipart DWI relationships will follow.").font(.caption).foregroundStyle(.secondary)
                HStack { TextField("Association name", text: $name); Toggle("Save as protocol recipe", isOn: $reusable) }
                HStack(alignment: .top, spacing: 20) {
                    selection("Correction sources", selection: $sources)
                    Image(systemName: "arrow.right").padding(.top, 80)
                    selection("Target scans", selection: $targets)
                }
                HStack {
                    Text(reusable ? "Recipe: match these rules again within each study. Each source rule must resolve to one included series." : "One-time association: only the selected series in this import.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Add association") { add() }.buttonStyle(.borderedProminent).disabled(sources.isEmpty || targets.isEmpty)
                }
                Divider()
                Text("Protocol recipes").font(.headline)
                if store.config.associationRules.isEmpty { Text("No saved recipes").foregroundStyle(.secondary) }
                ForEach(store.config.associationRules) { recipe in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(recipe.name).fontWeight(.medium)
                            Text(ruleNames(recipe.sourceRuleIDs) + " → " + ruleNames(recipe.targetRuleIDs)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove") { store.config.associationRules.removeAll { $0.id == recipe.id }; store.dirty = true }
                    }.padding(12).background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
                }
                Text("Current import only").font(.headline)
                if store.workspace.associations.isEmpty { Text("No one-time associations").foregroundStyle(.secondary) }
                ForEach(store.workspace.associations) { group in
                    HStack {
                        VStack(alignment: .leading) { Text(group.name); Text("\(group.sourceIDs.count) sources → \(group.targetIDs.count) targets").font(.caption).foregroundStyle(.secondary) }
                        Spacer(); Button("Remove") { store.workspace.associations.removeAll { $0.id == group.id } }
                    }
                }
                Text("Excluding a source requires repairing its association. Excluded targets are omitted from generated references. Physical phase-encoding metadata comes from dcm2niix; AP/PA labels never determine it.").font(.caption).foregroundStyle(.secondary)
            }.padding(30)
        }.textFieldStyle(.roundedBorder)
    }
    func selection(_ title: String, selection: Binding<Set<String>>) -> some View {
        GroupBox(title) {
            VStack(alignment: .leading, spacing: 10) {
                if included.isEmpty { Text("Include and map scans in Review first.").foregroundStyle(.secondary) }
                ForEach(included) { series in
                    Toggle(isOn: Binding(get: { selection.wrappedValue.contains(series.id) }, set: { selected in
                        if selected { selection.wrappedValue.insert(series.id) } else { selection.wrappedValue.remove(series.id) }
                    })) {
                        VStack(alignment: .leading) {
                            Text("\(series.number) · \(series.name)")
                            Text(store.workspace.studies.first { $0.id == series.studyID }.map { "sub-\($0.participant) · \($0.date)" } ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }.padding(10).frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
        }.frame(maxWidth: .infinity)
    }
    func ruleNames(_ ids: [String]) -> String { ids.map { id in store.config.rules.first { $0.id == id }?.name ?? "Missing rule" }.joined(separator: ", ") }
    func add() {
        let selected = included.filter { sources.union(targets).contains($0.id) }
        guard Set(selected.map(\.studyID)).count == 1 else { store.error = "Select sources and targets from a single study to define this association."; return }
        if reusable {
            let sourceRules = Set(store.assessments.filter { sources.contains($0.id) }.compactMap(\.ruleID))
            let targetRules = Set(store.assessments.filter { targets.contains($0.id) }.compactMap(\.ruleID))
            guard sourceRules.count == sources.count, !targetRules.isEmpty, targets.allSatisfy({ id in store.assessments.first { $0.id == id }?.ruleID != nil }) else {
                store.error = "Reusable associations require a matched rule for each scan and a distinct rule for each source. Narrow the source rules, or use a one-time association."; return
            }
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
                Text("Review output").font(.largeTitle.bold())
                ConverterSummaryView()
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("BIDS dataset directory").font(.headline)
                        Text(store.workspace.outputDirectory.isEmpty ? "Choose a destination" : store.workspace.outputDirectory).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer(); Button("Choose folder…") { store.chooseOutput() }
                }
                Text("Study assignments").font(.title3.bold())
                Text("Labels below are suggestions, not inferred identities. Confirm the participant and session for every study. Enter labels without sub- or ses-; leave session empty to omit it.").foregroundStyle(.secondary)
                ForEach(store.workspace.studies.indices, id: \.self) { index in
                    studyRow(index)
                }
                Divider()
                HStack { Text("Planned NIfTI files").font(.title3.bold()); Spacer(); Text("\(store.includedCount) included · \(store.excludedCount) excluded").foregroundStyle(.secondary) }
                Text("Repeated assignments receive unused run numbers automatically. Each image also receives a JSON sidecar; DWI retains bval/bvec files. Actual converter outputs are checked before publication. Existing files are never overwritten.").font(.caption).foregroundStyle(.secondary)
                ForEach(store.assessments.filter { $0.status != "Excluded" }) { record in
                    HStack(alignment: .top) {
                        StatusBadge(status: record.status).frame(width: 110, alignment: .leading)
                        Text(record.preview.isEmpty ? "Mapping needed" : record.preview).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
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
                HStack { Text(study.description).fontWeight(.medium); Text(study.date).foregroundStyle(.secondary); Spacer(); Text("DICOM PatientID: \(study.patientID)").font(.caption).textSelection(.enabled) }
                HStack {
                    Text("sub-")
                    TextField("Participant", text: $store.workspace.studies[index].participant).frame(width: 100)
                        .onChange(of: store.workspace.studies[index].participant) { store.workspace.studies[index].confirmed = false }
                    Text("ses-")
                    TextField("Optional", text: $store.workspace.studies[index].session).frame(width: 90)
                        .onChange(of: store.workspace.studies[index].session) { store.workspace.studies[index].confirmed = false }
                    Button("Next session") { suggestSession(index) }
                    Spacer()
                    Button(study.confirmed ? "Confirmed ✓" : "Confirm assignment") { store.workspace.studies[index].confirmed = true; store.refresh() }
                        .disabled(study.participant.isEmpty || store.workspace.outputDirectory.isEmpty)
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
        store.workspace.studies[index].session = String(format: "%02d", next)
        store.workspace.studies[index].confirmed = false
    }
}
