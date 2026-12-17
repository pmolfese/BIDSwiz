// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Testing

@Suite("Run allocation")
struct RunAllocationTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    @Test("T1 and T2 repetitions receive independent runs in series order")
    func independentRuns() {
        let (workspace, config) = ReviewFixture.anatomicalStudy()
        let plan = NativeRules.assess(workspace, config)
        #expect(plan.map(\.status) == ["Included", "Included", "Included", "Included", "Excluded"])
        let suffixes = ["run-01_T1w.nii.gz", "run-02_T1w.nii.gz", "run-01_T2w.nii.gz", "run-02_T2w.nii.gz"]
        for (row, suffix) in zip(plan, suffixes) { #expect(row.preview.hasSuffix(suffix)) }
        #expect(config.rules.allSatisfy { $0.output.entities["run"] == "1" })
    }

    @Test("An unpadded existing run is reserved with or without an explicit run preference", arguments: [true, false])
    func occupiedRun(explicit: Bool) throws {
        var (workspace, config) = ReviewFixture.anatomicalStudy()
        if !explicit {
            for i in config.rules.indices { config.rules[i].output.entities.removeValue(forKey: "run") }
        }
        workspace.outputDirectory = root.path
        let occupied = root.appendingPathComponent("sub-001/ses-01/anat/sub-001_ses-01_run-1_T1w.json")
        try FileManager.default.createDirectory(at: occupied.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("{}".utf8).write(to: occupied)
        let plan = NativeRules.assess(workspace, config)
        #expect(plan[0].preview.hasSuffix("run-02_T1w.nii.gz"))
        #expect(plan[1].preview.hasSuffix("run-03_T1w.nii.gz"))
        var reordered = workspace
        reordered.series.reverse()
        let reversed = Dictionary(uniqueKeysWithValues: NativeRules.assess(reordered, config).map { ($0.id, $0.preview) })
        #expect(plan.allSatisfy { reversed[$0.id] == $0.preview })
        workspace.series[1].decision = "exclude"
        #expect(NativeRules.assess(workspace, config)[1].status == "Excluded")
    }

    @Test("Waveform assignments reserve one run per acquisition across echoes")
    func recordingRuns() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var (workspace, config) = try ReviewFixture.recordingStudy(in: root)
        let plan = NativeRules.assess(workspace, config)
        let targets = NativePhysiology.targets(workspace, plan)
        #expect(plan[0].output?.entities["run"] == "01")
        #expect(targets.count == 4 && targets.allSatisfy { !$0.ambiguous })
        #expect(plan.dropFirst().allSatisfy { $0.preview.contains("_run-02_echo-") })
        #expect(NativePhysiology.issue(workspace, plan, config.enabledPhysiologyTiming) == nil)

        workspace.outputDirectory = root.path
        let existing = root.appendingPathComponent("sub-001/ses-01/func/sub-001_ses-01_task-rest_acq-previous_run-1_echo-3_bold.json")
        try FileManager.default.createDirectory(at: existing.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: existing)
        let appended = NativeRules.assess(workspace, config)
        #expect(appended[0].output?.entities["run"] == "02")
        #expect(appended.dropFirst().allSatisfy { $0.output?.entities["run"] == "03" })
    }

    @Test("Explicit acquisition labels and physiology settings determine when a run is needed")
    func recordingLabels() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var (workspace, config) = try ReviewFixture.recordingStudy(in: root)
        let single = workspace.series[0].acquisitionID
        workspace.physiology = workspace.physiology?.filter { $0.acquisitionID == single }
        for i in workspace.series.indices where workspace.series[i].acquisitionID == "multi" {
            workspace.series[i].filenameLabels = ["acq": "fast", "run": "1"]
        }
        let preferred = NativeRules.assess(workspace, config)
        #expect(preferred[0].output?.entities["run"] == "02")
        #expect(preferred.dropFirst().allSatisfy { $0.preview.contains("_acq-fast_run-01_echo-") })
        #expect(NativePhysiology.issue(workspace, preferred, config.enabledPhysiologyTiming) == nil)
        workspace.series[0].filenameLabels = ["acq": "slow"]
        let distinct = NativeRules.assess(workspace, config)
        #expect(distinct[0].output?.entities["run"] == nil)
        #expect(NativePhysiology.targets(workspace, distinct).allSatisfy { $0.stem.contains("_acq-slow_recording-") })
        workspace.series[0].filenameLabels = nil
        config.exportPhysiology = false
        #expect(NativeRules.assess(workspace, config)[0].output?.entities["run"] == nil)
    }
}
