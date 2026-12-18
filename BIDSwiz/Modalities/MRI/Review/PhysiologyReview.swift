// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

struct PhysiologyReview {
    let families: [DICOMSeries]
    let allFamilies: [DICOMSeries]
    let boldFamilies: Set<String>
    let members: [String: [DICOMSeries]]
    let assessments: [String: SeriesAssessment]
    let recordings: [PhysioRecording]
    let targets: [String: NativePhysiology.Target]
    let stemCounts: [String: Int]
    let peers: [String: Set<String>]

    init(workspace: ImportWorkspace, assessments: [SeriesAssessment]) {
        let byID = Dictionary(uniqueKeysWithValues: assessments.map { ($0.id, $0) })
        self.assessments = byID
        recordings = workspace.physiology ?? []
        let manual = Set(recordings.filter { $0.manualAssignment == true }.map(\.acquisitionID))
        let grouped = Dictionary(grouping: workspace.series, by: \.acquisitionID)
        var seen = Set<String>()
        let ids = workspace.series.map(\.acquisitionID).filter { seen.insert($0).inserted }
        var bold = Set<String>()
        var members: [String: [DICOMSeries]] = [:]
        var all: [DICOMSeries] = []
        for id in ids {
            let rows = grouped[id]!
            let boldRows = rows.filter { byID[$0.id]?.output?.suffix == "bold" && byID[$0.id]?.status != "Excluded" }
            let candidates = boldRows.isEmpty ? rows : boldRows
            let representative = candidates.first { byID[$0.id]?.status == "Included" } ?? candidates[0]
            all.append(representative)
            if !boldRows.isEmpty { bold.insert(id) }
            if !boldRows.isEmpty || manual.contains(id) { members[id] = candidates }
        }
        allFamilies = all
        families = all.filter { members[$0.acquisitionID] != nil }
        boldFamilies = bold
        self.members = members
        let planned = NativePhysiology.targets(workspace, assessments)
        targets = Dictionary(uniqueKeysWithValues: planned.map { ($0.recording.id, $0) })
        stemCounts = Dictionary(grouping: planned, by: \.stem).mapValues(\.count)
        var peers: [String: Set<String>] = [:]
        for target in planned where target.needsFilenameReview {
            let id = target.recording.acquisitionID
            peers[id, default: []].formUnion(target.conflictingAcquisitionIDs)
            for other in target.conflictingAcquisitionIDs { peers[other, default: []].insert(id) }
        }
        self.peers = peers
    }

    func isLinked(_ recording: PhysioRecording) -> Bool {
        members[recording.acquisitionID] != nil && (recording.manualAssignment == true || boldFamilies.contains(recording.acquisitionID))
    }

    func namingIssue(_ row: DICOMSeries) -> String? {
        let others = conflictingFamilies(row)
        if !others.isEmpty {
            let series = ([row] + others).map { "Series " + $0.number }.formatted(.list(type: .and))
            return series + " match the same physiology filename because it omits echo numbers. Give each acquisition a different run number (for example, 1 and 2), or use acquisition labels that describe their scan settings."
        }
        if targets.values.contains(where: { $0.recording.acquisitionID == row.acquisitionID && $0.needsFilenameReview && $0.inconsistentLabels }) {
            return "The images in this acquisition have different BOLD labels. Use a common run number and acquisition label across its echoes. Check the remaining filename fields in Review series if the names still differ."
        }
        return nil
    }

    func conflictingFamilies(_ row: DICOMSeries) -> [DICOMSeries] {
        families.filter { peers[row.acquisitionID]?.contains($0.acquisitionID) == true }
    }

    func recordingIssues(_ recording: PhysioRecording, timing: PhysioTiming?) -> [NativePhysiology.RecordingIssue] {
        guard let timing, let target = targets[recording.id] else { return [] }
        return target.recordingIssues(timing, duplicate: stemCounts[target.stem, default: 0] > 1)
    }

    func blockers(_ row: DICOMSeries, linked: [PhysioRecording], timing: PhysioTiming?) -> [String] {
        guard let timing else { return [] }
        var reasons: [String] = []
        let peers = conflictingFamilies(row)
        if !peers.isEmpty {
            reasons.append("Filename also matches " + peers.map { "Series " + $0.number }.formatted(.list(type: .and)))
        }
        if linked.contains(where: { targets[$0.id]?.needsFilenameReview == true && targets[$0.id]?.inconsistentLabels == true }) { reasons.append("Echo or part labels disagree") }
        for issue in NativePhysiology.RecordingIssue.allCases {
            let channels = linked.filter { recordingIssues($0, timing: timing).contains(issue) }.map { $0.channel.capitalized }
            if !channels.isEmpty { reasons.append(issue.rawValue + " · " + channels.formatted(.list(type: .and))) }
        }
        return reasons
    }
}
