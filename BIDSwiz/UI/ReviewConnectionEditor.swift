// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI

struct ReviewDrop: Identifiable {
    let id = UUID()
    let destination: String
    let connection: ReviewConnection
}

struct ReviewConnectionEditor: View {
    @ObservedObject var store: AppStore
    let drop: ReviewDrop
    let close: () -> Void
    let saved: (Bool) -> Void
    @State private var grouping = false
    @State private var links: [ScanAssociation]?
    @State private var indices: [String: String] = [:]
    @State private var repairs: [DICOMSeries] = []
    @State private var labels: [String: String] = [:]
    @State private var issue: String?
    private var connection: ReviewConnection { drop.connection }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(grouping ? "Group echoes" : links == nil ? "Connect scans" : "Associate scans").font(.headline)
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
            }
            if grouping {
                Text("Confirm the echo number for each image.").font(.caption)
                ScrollView {
                    ForEach(connection.groupMembers) { scan in
                        HStack {
                            Text(scanTitle(scan)).lineLimit(2)
                            Spacer()
                            TextField("Echo", text: Binding(get: { indices[scan.id] ?? "" }, set: { indices[scan.id] = $0 }))
                                .frame(width: 42).accessibilityLabel("Echo number for series " + scan.number)
                        }
                    }
                }.frame(height: min(210, CGFloat(connection.groupMembers.count) * 36))
                Button("Group as one acquisition") {
                    var workspace = store.workspace
                    do {
                        try connection.group(&workspace, indices: indices.compactMapValues(Int.init))
                        close()
                        store.workspace = workspace
                        store.refresh()
                        saved(false)
                    } catch { issue = error.localizedDescription }
                }.buttonStyle(.borderedProminent)
            } else if let links {
                let pending = links.contains { group in
                    group.correctionDirection(records: connection.records, scans: Dictionary(uniqueKeysWithValues: (connection.first + connection.second).map { ($0.id, $0) })) == .pending
                }
                if pending { Text("Direction will appear when a fieldmap is assigned.").font(.callout) }
                HStack {
                    Text(pending ? "Linked scans" : "Correction source").frame(maxWidth: .infinity, alignment: .leading)
                    Text(pending ? "Linked scans" : "Target").frame(maxWidth: .infinity, alignment: .leading)
                }.font(.caption).foregroundStyle(.secondary)
                HStack(alignment: .top) {
                    Text(summary(links.flatMap(\.sourceIDs))).frame(maxWidth: .infinity, alignment: .leading)
                    Text(summary(links.flatMap(\.targetIDs))).frame(maxWidth: .infinity, alignment: .leading)
                }.font(.callout)
                ForEach(repairs) { scan in
                    Text("The sidecar for series " + scan.number + " also applies to another acquisition.").font(.callout)
                    TextField("Acquisition label (e.g. fast)", text: Binding(get: { labels[scan.id] ?? "" }, set: { labels[scan.id] = $0 }))
                        .accessibilityLabel("Acquisition label for series " + scan.number)
                    if let preview = filenamePreview(scan) {
                        Text(preview).font(.system(.caption, design: .monospaced))
                    }
                }
                Button(repairs.isEmpty ? "Save association" : "Apply label and save") { assess(links, commit: true) }
                    .buttonStyle(.borderedProminent)
                    .disabled(repairs.contains { !NativeRules.validFilenameLabel(labels[$0.id] ?? "", for: "acq") })
            } else {
                let left = connection.first.map(\.id), right = connection.second.map(\.id)
                let gesture = ScanAssociation(name: "", sourceIDs: left, targetIDs: right)
                let direction = gesture.correctionDirection(records: connection.records, scans: Dictionary(uniqueKeysWithValues: (connection.first + connection.second).map { ($0.id, $0) }))
                Text(direction == .reverse ? summary(right) + " → " + summary(left) :
                     summary(left) + (direction == .shared ? " ↔ " : direction == .pending ? " — " : " → ") + summary(right)).font(.callout)
                Button("Associate…") {
                    do {
                        let proposed = try connection.associations(matchEchoes: store.config.matchBlipEchoes)
                        links = proposed
                        assess(proposed, commit: false)
                    } catch { issue = error.localizedDescription }
                }
                Button("Group echoes…") {
                    if let reason = connection.groupIssue { issue = reason; return }
                    issue = nil
                    indices = connection.suggestedIndices().mapValues(String.init)
                    grouping = true
                }
            }
            if let issue { Text(issue).font(.caption).foregroundStyle(.orange) }
        }.padding(14).frame(width: 340).textFieldStyle(.roundedBorder)
    }

    private func filenamePreview(_ scan: DICOMSeries) -> String? {
        guard let label = labels[scan.id], NativeRules.validFilenameLabel(label, for: "acq"),
              var output = store.assessments.first(where: { $0.id == scan.id })?.output,
              let study = store.workspace.studies.first(where: { $0.id == scan.studyID }) else { return nil }
        output.entities["acq"] = label
        let stem = NativeRules.stem(study, output, order: store.workspace.filenameSchema?.entityOrder ?? NativeRules.entityOrder)
        return (stem as NSString).lastPathComponent + scan.imageExtension
    }

    private func scanTitle(_ scan: DICOMSeries) -> String {
        let time = scan.headers["EchoTime"].map { " · TE " + $0 + " ms" } ?? ""
        return "S" + scan.number + " · " + scan.name + time
    }

    private func summary(_ ids: [String]) -> String {
        let selected = (connection.first + connection.second).filter { ids.contains($0.id) }
        guard let scan = selected.first else { return "Missing scan" }
        if selected.count > 1 { return selected.map { "S" + $0.number }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ", ") + " (\(selected.count) images)" }
        return "S" + scan.number + " · " + (scan.echoIndex.map { "echo \($0)" } ?? AssociationPairings.scanName(scan))
    }

    private func assess(_ groups: [ScanAssociation], commit: Bool) {
        var candidate = store.workspace
        candidate.addReviewAssociations(groups, config: store.config, records: store.assessments)
        for scan in repairs {
            guard let label = labels[scan.id], NativeRules.validFilenameLabel(label, for: "acq") else { continue }
            for i in candidate.series.indices where candidate.series[i].studyID == scan.studyID && candidate.series[i].acquisitionID == scan.acquisitionID {
                var fields = candidate.series[i].filenameLabels ?? [:]
                fields["acq"] = label
                candidate.series[i].filenameLabels = fields
            }
        }
        let plan = NativeRules.assess(candidate, store.config)
        let involved = Set(groups.flatMap { $0.sourceIDs + $0.targetIDs })
        var families = Set<String>()
        var needs: [DICOMSeries] = []
        for record in plan {
            for step in record.reviewSteps ?? [] {
                if let id = step.filenameSeriesID, involved.contains(record.id) || involved.contains(id),
                   let scan = candidate.series.first(where: { $0.id == id }), families.insert(scan.acquisitionID).inserted {
                    needs.append(scan)
                }
            }
        }
        if !needs.isEmpty {
            // Retain previous inputs when fixing one filename reveals another overlapping sidecar.
            for scan in needs where !repairs.contains(where: { $0.id == scan.id }) { repairs.append(scan) }
            issue = commit ? "The filenames still overlap. Choose a distinct acquisition label." : nil
        } else if commit {
            close()
            store.changeAssociations("Save Association") { store.workspace = candidate }
            store.assessments = plan
            saved(true)
        }
    }
}
