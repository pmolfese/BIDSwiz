// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

struct AssociationPair: Identifiable {
    struct ID: Hashable {
        let owner: AssociationEntry.ID
        let group: String
        let target: String
    }
    let id: ID
    let name: String
    let sources: [String]
    var target: String { id.target }
}

/// One row per target. Multiple sources that form a single estimate stay together.
struct AssociationPairings {
    struct Run: Identifiable {
        struct ID: Hashable {
            let study: String
            let acquisition: String
        }
        let id: ID
        let title: String
        let pairs: [AssociationPair]
    }

    let series: [String: DICOMSeries]
    let records: [String: SeriesAssessment]
    let eligible: [DICOMSeries]
    let entries: [AssociationEntry]
    let runs: [Run]

    init(_ workspace: ImportWorkspace, _ config: ProtocolConfiguration, _ assessments: [SeriesAssessment]) {
        let scans = Dictionary(uniqueKeysWithValues: workspace.series.map { ($0.id, $0) })
        let plan = Dictionary(uniqueKeysWithValues: assessments.map { ($0.id, $0) })
        series = scans
        records = plan
        eligible = workspace.series.filter { plan[$0.id]?.availableForAssociation(inReview: true) == true }
        entries = NativeConversion.associationEntries(workspace, config, assessments)
        var grouped: [Run.ID: [AssociationPair]] = [:]
        for entry in entries {
            for group in entry.groups {
                for target in group.targetIDs {
                    let scan = scans[target]
                    let key = Run.ID(study: scan?.studyID ?? group.sourceIDs.compactMap { scans[$0]?.studyID }.first ?? "",
                                     acquisition: scan?.acquisitionID ?? target)
                    grouped[key, default: []].append(AssociationPair(id: .init(owner: entry.id, group: group.id, target: target),
                                                                     name: entry.name, sources: group.sourceIDs.sorted()))
                }
            }
        }
        let studies = Dictionary(uniqueKeysWithValues: workspace.studies.map { ($0.id, $0) })
        runs = grouped.map { key, pairs in
            let sorted = pairs.sorted { lhs, rhs in
                let l = Self.echo(scans[lhs.target], plan[lhs.target]) ?? 0
                let r = Self.echo(scans[rhs.target], plan[rhs.target]) ?? 0
                return (l, lhs.target, lhs.id.group) < (r, rhs.target, rhs.id.group)
            }
            let target = sorted[0].target
            let scan = scans[target]
            let context = studies[key.study].map { study in
                ["sub-" + study.participant, study.session.isEmpty ? "" : "ses-" + study.session, study.date]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
            } ?? key.study
            let label = Self.runNumber(plan[target]).map { "Run " + $0 } ?? "Series " + (scan?.number ?? "missing")
            let title = [label, scan.map(Self.scanName) ?? "Missing target", context].filter { !$0.isEmpty }.joined(separator: " · ")
            return Run(id: key, title: title, pairs: sorted)
        }.sorted { lhs, rhs in
            let lt = scans[lhs.pairs[0].target], rt = scans[rhs.pairs[0].target]
            if lhs.id.study != rhs.id.study { return lhs.id.study < rhs.id.study }
            let order = (lt?.number ?? "").localizedStandardCompare(rt?.number ?? "")
            return order == .orderedSame ? lhs.id.acquisition < rhs.id.acquisition : order == .orderedAscending
        }
    }

    static func runNumber(_ record: SeriesAssessment?) -> String? {
        record?.output?.entities["run"].flatMap { Int($0) == nil ? nil : $0 }
    }

    static func scanName(_ scan: DICOMSeries) -> String { scan.headers["SeriesDescription"] ?? scan.name }

    static func echo(_ scan: DICOMSeries?, _ record: SeriesAssessment?) -> Int? {
        scan?.echoIndex ?? record?.output?.entities["echo"].flatMap(Int.init) ?? scan?.headers["EchoNumbers"].flatMap(Int.init)
    }

    func echo(_ id: String) -> Int? { Self.echo(series[id], records[id]) }

    func scanLabel(_ ids: [String]) -> String {
        let scans = ids.compactMap { series[$0] }
        guard let scan = scans.first else { return "Missing source or target" }
        let acquisitions = Set(scans.map(\.acquisitionID))
        if acquisitions.count > 1 { return "\(acquisitions.count) source acquisitions" }
        return "S\(scan.number) · " + Self.scanName(scan)
    }

    func echoLabel(_ ids: [String]) -> String {
        let values = Set(ids.compactMap(echo)).sorted()
        if values.isEmpty { return ids.count > 1 ? "\(ids.count) images" : "—" }
        return values.map(String.init).joined(separator: ", ")
    }

    func breakMembers(of pair: AssociationPair) -> [AssociationPair] {
        guard pair.sources.contains(pair.target) else { return [pair] }
        return runs.flatMap(\.pairs).filter { $0.id.owner == pair.id.owner && $0.id.group == pair.id.group && $0.sources.contains($0.target) }
    }

    func validation(_ pair: AssociationPair, sources: [String], target: String) -> String? {
        let members = sources + [target]
        guard !sources.isEmpty, members.allSatisfy({ records[$0]?.availableForAssociation(inReview: true) == true }),
              Set(members.compactMap { series[$0]?.studyID }).count == 1 else { return "Choose included scans from one study." }
        if sources.contains(target) { return "Choose different source and target scans." }
        if runs.contains(where: { run in run.pairs.contains { $0.id != pair.id && $0.target == target && $0.sources == sources.sorted() } }) {
            return "This pairing already exists."
        }
        return nil
    }
}

extension ImportWorkspace {
    @discardableResult
    mutating func savePair(_ pair: AssociationPair, sources: [String], target: String) -> AssociationEntry.ID {
        let group = ScanAssociation(id: pair.id.group, name: pair.name, sourceIDs: sources.sorted(), targetIDs: [target])
        var edits = associationPairEdits ?? []
        let editID: String
        if case .edited(let id) = pair.id.owner, let index = edits.firstIndex(where: { $0.id == id }) {
            editID = id
            edits[index].replacement = group
        } else {
            let edit = AssociationPairEdit(owner: pair.id.owner, originalGroupID: pair.id.group,
                                           originalTargetID: pair.target, replacement: group)
            editID = edit.id
            edits.append(edit)
        }
        associationPairEdits = edits
        return .edited(editID)
    }
}
