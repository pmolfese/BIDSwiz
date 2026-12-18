// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

struct ReviewScanRow: Identifiable {
    let id: String
    let scans: [DICOMSeries]
    let parent: String?
    var isGroup: Bool { scans.count > 1 }
    var scan: DICOMSeries { scans[0] }
    var ids: [String] { scans.map(\.id) }
    var numbers: String { scans.map(\.number).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ", ") }
}

struct ReviewOutline {
    let roots: [ReviewScanRow]
    let records: [String: SeriesAssessment]

    init(_ scans: [DICOMSeries], _ assessments: [SeriesAssessment]) {
        records = Dictionary(uniqueKeysWithValues: assessments.map { ($0.id, $0) })
        let families = Dictionary(grouping: scans) { AssociationPairings.Run.ID(study: $0.studyID, acquisition: $0.acquisitionID) }
        var seen = Set<String>()
        var rows: [ReviewScanRow] = []
        for scan in scans where !seen.contains(scan.id) {
            let siblings = families[.init(study: scan.studyID, acquisition: scan.acquisitionID)] ?? [scan]
            let echoes = siblings.compactMap(\.echoIndex)
            if siblings.count > 1, echoes.count == siblings.count, Set(echoes).count == siblings.count {
                let sorted = siblings.sorted { ($0.echoIndex ?? 0) < ($1.echoIndex ?? 0) }
                rows.append(.init(id: "echo-set:" + sorted[0].id, scans: sorted, parent: nil))
                seen.formUnion(sorted.map(\.id))
            } else {
                rows.append(.init(id: scan.id, scans: [scan], parent: nil))
            }
        }
        roots = rows
    }

    func isExpanded(_ row: ReviewScanRow, overrides: [String: Bool]) -> Bool {
        overrides[row.id] ?? row.ids.contains { records[$0]?.status == "Needs review" }
    }

    func visible(_ overrides: [String: Bool]) -> [ReviewScanRow] {
        roots.flatMap { row -> [ReviewScanRow] in
            guard row.isGroup, isExpanded(row, overrides: overrides) else { return [row] }
            return [row] + row.scans.map { ReviewScanRow(id: $0.id, scans: [$0], parent: row.id) }
        }
    }
}

struct ReviewConnection {
    let first: [DICOMSeries]
    let second: [DICOMSeries]
    let groupMembers: [DICOMSeries]
    let records: [String: SeriesAssessment]

    init(_ lhs: [String], _ rhs: [String], in workspace: ImportWorkspace, records assessments: [SeriesAssessment]) throws {
        let scans = Dictionary(uniqueKeysWithValues: workspace.series.map { ($0.id, $0) })
        first = lhs.compactMap { scans[$0] }
        second = rhs.compactMap { scans[$0] }
        let members = first + second
        guard !first.isEmpty, !second.isEmpty, members.count == lhs.count + rhs.count,
              Set(lhs).isDisjoint(with: rhs), Set(members.map(\.studyID)).count == 1 else {
            throw Engine.engineError("Choose two different rings in the same study.")
        }
        let families = Set(members.map(\.acquisitionID))
        groupMembers = workspace.series.filter { $0.studyID == members[0].studyID && families.contains($0.acquisitionID) }
        records = Dictionary(uniqueKeysWithValues: assessments.map { ($0.id, $0) })
    }

    var groupIssue: String? {
        let known = Set(groupMembers.compactMap(\.echoIndex))
        if Set(groupMembers.map(\.acquisitionID)).count == 1, known.count == groupMembers.count {
            return "These echoes already belong to one acquisition."
        }
        let roles = Set(groupMembers.compactMap { records[$0.id]?.output.map { $0.datatype + "/" + $0.suffix } })
        if roles.count > 1 { return "Echoes in one acquisition must have the same BIDS target." }
        if Set(groupMembers.compactMap { $0.headers["PhaseEncodingDirection"] }).count > 1 {
            return "Echoes in one acquisition must have the same phase-encoding direction."
        }
        return nil
    }

    func suggestedIndices() -> [String: Int] {
        // Keep known echo numbers. For unlabeled images use increasing echo time when available.
        let ordered = groupMembers.sorted {
            let l = Double($0.headers["EchoTime"] ?? "") ?? .infinity, r = Double($1.headers["EchoTime"] ?? "") ?? .infinity
            return l == r ? $0.number.localizedStandardCompare($1.number) == .orderedAscending : l < r
        }
        var used = Set<Int>(), result: [String: Int] = [:]
        for scan in ordered {
            if let echo = scan.echoIndex, echo > 0, used.insert(echo).inserted { result[scan.id] = echo }
        }
        var next = 1
        for scan in ordered where result[scan.id] == nil {
            while used.contains(next) { next += 1 }
            result[scan.id] = next
            used.insert(next)
        }
        return result
    }

    func group(_ workspace: inout ImportWorkspace, indices: [String: Int]) throws {
        if let groupIssue { throw Engine.engineError(groupIssue) }
        let members = Set(groupMembers.map(\.id))
        guard Set(indices.keys) == members, indices.values.allSatisfy({ $0 > 0 }), Set(indices.values).count == members.count else {
            throw Engine.engineError("Assign each image a different positive echo number.")
        }
        let families = Set(groupMembers.map(\.acquisitionID))
        let recorded = Set((workspace.physiology ?? []).map(\.acquisitionID)).intersection(families)
        guard recorded.count <= 1 else {
            throw Engine.engineError("These acquisitions have separate physiology assignments. Review those assignments before grouping the scans.")
        }
        // Anchor in an original acquisition so existing and subsequent physiology assignments stay resolvable on ungroup.
        let anchor = recorded.first ?? second[0].acquisitionID
        for i in workspace.series.indices {
            if let index = indices[workspace.series[i].id] {
                workspace.series[i].reviewedEcho = .init(acquisition: anchor, index: index)
            }
        }
    }

    func associations(matchEchoes: Bool) throws -> [ScanAssociation] {
        // A group ring represents its nonexcluded members. A single excluded row has no eligible endpoint.
        let left = first.filter { records[$0.id]?.status != "Excluded" }
        let right = second.filter { records[$0.id]?.status != "Excluded" }
        let scans = left + right
        guard !left.isEmpty, !right.isEmpty else { throw Engine.engineError("Choose nonexcluded scans.") }
        let proposed = ScanAssociation(name: AssociationPairings.scanName(left[0]), sourceIDs: left.map(\.id),
                                       targetIDs: right.map(\.id), addedFromReview: true)
        let direction = proposed.correctionDirection(records: records, scans: Dictionary(uniqueKeysWithValues: scans.map { ($0.id, $0) }))
        if direction == .shared {
            return [ScanAssociation(name: "Diffusion S" + left[0].number + " + S" + right[0].number,
                                    sourceIDs: scans.map(\.id), targetIDs: scans.map(\.id), addedFromReview: true)]
        }
        let sources = direction == .reverse ? right : left
        let targets = direction == .reverse ? left : right
        let name = AssociationPairings.scanName(sources[0])
        if matchEchoes, first.count > 1, second.count > 1 {
            let indices = Set(sources.compactMap(\.echoIndex))
            let runs = Dictionary(grouping: targets, by: \.acquisitionID)
            guard indices.count == sources.count, runs.values.allSatisfy({ run in
                let targetIndices = Set(run.compactMap(\.echoIndex))
                return targetIndices.count == run.count && targetIndices.isSubset(of: indices)
            }) else {
                throw Engine.engineError("These echo sets do not match one-to-one. Check the echo numbers in both acquisitions.")
            }
            return sources.compactMap { scan in
                let matches = targets.filter { $0.echoIndex == scan.echoIndex }.map(\.id)
                guard !matches.isEmpty else { return nil }
                return ScanAssociation(name: name, sourceIDs: [scan.id], targetIDs: matches, addedFromReview: true)
            }
        }
        return [ScanAssociation(name: name, sourceIDs: sources.map(\.id), targetIDs: targets.map(\.id), addedFromReview: true)]
    }
}

extension ImportWorkspace {
    mutating func addReviewAssociations(_ groups: [ScanAssociation], config: ProtocolConfiguration, records: [SeriesAssessment]) {
        // Reconnecting an explicitly broken pairing also restores a matching recipe or automatic link.
        for group in groups {
            for target in group.targetIDs {
                disconnectedPairs?.remove(ScanPairKey(group.sourceIDs, target))
            }
        }
        let entries = NativeConversion.associationEntries(self, config, records)
        for var group in groups {
            let sources = Set(group.sourceIDs)
            let confirmed = entries.filter { if case .automatic = $0.id { return false }; return true }
                .flatMap(\.groups).filter { Set($0.sourceIDs) == sources }.flatMap(\.targetIDs)
            group.targetIDs.removeAll(where: Set(confirmed).contains)
            guard !group.targetIDs.isEmpty else { continue }
            if let i = associations.firstIndex(where: { $0.addedFromReview == true && Set($0.sourceIDs) == sources && !sources.isSubset(of: $0.targetIDs) }) {
                associations[i].targetIDs = Array(Set(associations[i].targetIDs + group.targetIDs)).sorted()
            } else {
                // A pinned target and its automatic siblings still describe the same estimate.
                if let automatic = entries.first(where: { entry in
                    if case .automatic = entry.id { return entry.sourceIDs == sources }
                    return false
                })?.groups.first, !associations.contains(where: { $0.id == automatic.id }) {
                    group.id = automatic.id
                }
                associations.append(group)
            }
        }
    }
}

/// Keep the disconnect tied to the images, including when later classification reverses the arrow.
enum ScanPairKey: Hashable, Codable {
    case pair(String, String)
    case estimate([String], String)

    init(_ sources: [String], _ target: String) {
        let ids = Set(sources)
        if ids.count == 1, let source = ids.first {
            self = .pair(min(source, target), max(source, target))
        } else if ids.count == 2, ids.contains(target), let peer = ids.first(where: { $0 != target }) {
            self = .pair(min(peer, target), max(peer, target))
        } else {
            self = .estimate(ids.sorted(), target)
        }
    }
}

enum CorrectionDirection { case forward, reverse, shared, pending }

extension ScanAssociation {
    func correctionDirection(records: [String: SeriesAssessment], scans: [String: DICOMSeries]) -> CorrectionDirection {
        let ids = Set(sourceIDs + targetIDs)
        if ids.count == 2, ids.allSatisfy({ records[$0]?.output?.suffix == "dwi" }) {
            let pe = Set(ids.compactMap { scans[$0]?.headers["PhaseEncodingDirection"] })
            if ["i", "j", "k"].contains(where: { pe == [$0, $0 + "-"] }) { return .shared }
        }
        let left = sourceIDs.map { records[$0]?.output?.datatype == "fmap" }
        let right = targetIDs.map { records[$0]?.output?.datatype == "fmap" }
        if !left.isEmpty && left.allSatisfy({ $0 }) && !right.contains(true) { return .forward }
        if !right.isEmpty && right.allSatisfy({ $0 }) && !left.contains(true) { return .reverse }
        return .pending
    }

    func orientedEntry(owner: AssociationEntry.ID, records: [String: SeriesAssessment], scans: [String: DICOMSeries]) -> AssociationEntry {
        var group = self
        // A former DWI peer pair may subsequently acquire an fmap assignment.
        if sourceIDs.count == 2, Set(sourceIDs) == Set(targetIDs), addedFromReview == true {
            group.sourceIDs = [sourceIDs[0]]
            group.targetIDs = [sourceIDs[1]]
        }
        let direction = group.correctionDirection(records: records, scans: scans)
        var pending = false
        switch direction {
        case .reverse: swap(&group.sourceIDs, &group.targetIDs)
        case .shared where addedFromReview == true:
            let ids = Set(group.sourceIDs + group.targetIDs).sorted()
            group.sourceIDs = ids
            group.targetIDs = ids
        case .pending: pending = addedFromReview == true
        default: break
        }
        let issue = pending ? "Assign the fieldmap and target roles in Review to use this connection." : nil
        return AssociationEntry(id: owner, name: name, groups: [group], issue: issue, awaitingRoles: pending)
    }
}
