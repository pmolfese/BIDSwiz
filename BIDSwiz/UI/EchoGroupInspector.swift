// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI

/// Edits are a patch on each image. Untouched mixed values and per-echo metadata survive Apply.
struct EchoGroupInspector: View {
    @ObservedObject var store: AppStore
    let group: ReviewScanRow
    @State private var target: String?
    @State private var decision: String?
    @State private var edits = [String: String]()
    private var records: [SeriesAssessment] { store.assessments.filter { group.ids.contains($0.id) } }

    private func common(_ values: [String]) -> String? {
        guard let first = values.first, values.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    var body: some View {
        let currentTarget = common(records.map { $0.output.map { $0.datatype + "/" + $0.suffix } ?? "" }) ?? ""
        let selectedTarget = target ?? currentTarget
        let parts = selectedTarget.split(separator: "/").map(String.init)
        let assignment = parts.count == 2 ? BIDSAssignment(datatype: parts[0], suffix: parts[1]) : nil
        let allowed = assignment.flatMap { store.workspace.filenameSchema?.rule(for: $0)?.entities }
        let fields = allowed.map { entities in NativeRules.entityOrder.filter { $0 != "echo" && entities[$0] != nil } }
            ?? store.filenameFields(for: Set(group.ids))
        let valid = fields.allSatisfy { key in
            guard let value = edits[key], !value.isEmpty else { return true }
            return NativeRules.validFilenameLabel(value, for: key)
        }
        let originalDecision = common(group.scans.map(\.decision)) ?? ""
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Series " + group.numbers + " · \(group.ids.count) echoes").font(.title2.bold())
                Text(AssociationPairings.scanName(group.scan)).foregroundStyle(.secondary)
                Picker("Decision", selection: Binding(get: { decision ?? originalDecision }, set: { decision = $0 })) {
                    if originalDecision.isEmpty { Text("Mixed decisions").tag("") }
                    Text("Follow rule").tag("rule"); Text("Include").tag("include"); Text("Exclude").tag("exclude")
                }
                Picker("BIDS target", selection: Binding(get: { selectedTarget }, set: { target = $0 })) {
                    if currentTarget.isEmpty { Text("Choose target").tag("") }
                    ForEach(ReviewGuidance.suffixes.keys.sorted(), id: \.self) { type in
                        ForEach(ReviewGuidance.suffixes[type] ?? [], id: \.self) { suffix in
                            Text(type + "/" + suffix).tag(type + "/" + suffix)
                        }
                    }
                }
                ForEach(fields, id: \.self) { key in
                    let shared = common(records.map { $0.output?.entities[key] ?? "" })
                    HStack {
                        Text(key).font(.system(.body, design: .monospaced)).frame(width: 44, alignment: .leading)
                        TextField(shared == nil ? "Mixed values" : "Unset " + key, text: Binding(get: { edits[key] ?? shared ?? "" }, set: { edits[key] = $0 }))
                            .accessibilityLabel("Group " + key)
                    }
                }
                if !valid { Text("Use alphanumeric labels, a positive run number, and a valid image part.").font(.caption).foregroundStyle(.orange) }
                Button("Apply to \(group.ids.count) echoes") {
                    let changingTarget = target != nil && selectedTarget != currentTarget
                    let members = Set(group.ids)
                    for i in store.workspace.series.indices where members.contains(store.workspace.series[i].id) {
                        var scan = store.workspace.series[i]
                        if let decision, !decision.isEmpty { scan.decision = decision }
                        var labels = scan.filenameLabels ?? [:]
                        if changingTarget, var assignment {
                            let ruleID = records.first { $0.id == scan.id }?.ruleID
                            let inherited = scan.override ?? store.config.rules.first { $0.id == ruleID }?.output ?? scan.suggestion?.output
                            assignment.entities = (inherited?.entities ?? [:]).filter { fields.contains($0.key) }
                            labels = labels.filter { fields.contains($0.key) }
                            scan.override = assignment
                        }
                        for key in fields {
                            if let text = edits[key] { labels[key] = text.isEmpty ? nil : text }
                        }
                        scan.filenameLabels = labels.isEmpty ? nil : labels
                        store.workspace.series[i] = scan
                    }
                    edits = [:]; target = nil; decision = nil
                    store.refresh()
                }.buttonStyle(.borderedProminent)
                    .disabled(!valid || (target == nil && decision == nil && edits.isEmpty))
                Divider()
                ForEach(group.scans) { scan in
                    HStack {
                        Text("Echo " + String(scan.echoIndex ?? 0))
                        if let te = scan.headers["EchoTime"] { Text("TE " + te + " ms").foregroundStyle(.secondary) }
                        Spacer()
                        StatusBadge(status: records.first { $0.id == scan.id }?.status ?? "Needs review")
                    }
                }
                let warnings = Set(records.flatMap { $0.reviewSteps?.filter(\.blocking).map(\.title) ?? [] }).sorted()
                ForEach(warnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
            }.textFieldStyle(.roundedBorder).padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
