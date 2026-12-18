// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Testing

@Suite("Physiology timing and assignment")
struct PhysiologyTimingAndAssignmentTests {
    private let fixture: PhysiologyFixture

    init() throws {
        fixture = try PhysiologyFixture()
    }

    @Test("The scanner report assigns a late waveform to its BOLD acquisition")
    func reportAssignment() throws {
        let targets = fixture.targets
        try #require(targets.count == 1)
        #expect(targets[0].recording.acquisitionID == fixture.workspace.series[0].acquisitionID)
        #expect(targets[0].stem.hasSuffix("task-rest_acq-fast_recording-cardiac_physio"))
    }

    @Test("Recordings can be assigned before Review is complete or to a manually selected non-BOLD run")
    func manualRunSelection() throws {
        let family = fixture.workspace.series[0].acquisitionID
        var plan = fixture.plan
        plan[0].status = "Needs review"
        let pending = PhysiologyReview(workspace: fixture.workspace, assessments: plan)
        #expect(pending.boldFamilies.contains(family))
        plan[0].output = BIDSAssignment(datatype: "dwi", suffix: "dwi")
        let other = PhysiologyReview(workspace: fixture.workspace, assessments: plan)
        #expect(other.boldFamilies.isEmpty && other.allFamilies.map(\.acquisitionID) == [family])
        let automatic = try #require(fixture.workspace.physiology?.first)
        #expect(!other.isLinked(automatic))
        fixture.workspace.physiology?[0].assign(to: family)
        let selected = PhysiologyReview(workspace: fixture.workspace, assessments: plan)
        #expect(selected.families.map(\.acquisitionID) == [family])
        let manual = try #require(fixture.workspace.physiology?.first)
        #expect(selected.isLinked(manual))
        plan[0].status = "Excluded"
        #expect(NativePhysiology.targets(fixture.workspace, plan).isEmpty)
        plan[0].status = "Included"
        plan[0].preview = "sub-001/dwi/sub-001_dwi.nii.gz"
        #expect(NativePhysiology.targets(fixture.workspace, plan).first?.stem == "sub-001/dwi/sub-001_recording-cardiac_physio")
        fixture.workspace.physiology?[0].assign(to: "")
        #expect(NativePhysiology.targets(fixture.workspace, plan).isEmpty)
    }

    @Test("A paired channel suggests an onset only within the same acquisition")
    func pairedChannel() throws {
        fixture.workspace.gePhysioOffset = ""
        let target = try #require(fixture.targets.first)
        var peer = PhysioRecording(acquisitionID: target.recording.acquisitionID, channel: "respiratory",
                                   file: fixture.directory.appendingPathComponent("resp.1D"),
                                   originalName: "Resp_example_scan_0004_20260101_120000.1D", timing: PhysioTiming(start: -2.5))
        #expect(target.onsetSuggestion(PhysioTiming(), recordings: [peer]) == .init(seconds: -2.5, source: .pairedChannel("Respiratory")))
        #expect(target.settings(PhysioTiming()).start == nil)
        peer.acquisitionID = "other"
        #expect(target.onsetSuggestion(PhysioTiming(), recordings: [peer]) == nil)
    }

    @Test("GE offsets apply to raw waveforms and give way to sidecars, protocol timing, and local overrides")
    func geTimingDefaults() throws {
        fixture.workspace.series[0].headers["RepetitionTime"] = "2000"
        let timing = PhysioTiming(frequency: 0.5)
        let target = try #require(fixture.targets.first)
        #expect(target.settings(timing).start == -2.5)
        #expect(target.onsetSuggestion(timing, recordings: [])?.source == .gePreference)
        #expect(target.recordingIssues(timing, duplicate: false).isEmpty)
        fixture.workspace.gePhysioOffset = "-1.25"
        let custom = try #require(fixture.targets.first)
        let output = fixture.directory.appendingPathComponent("export")
        let files = try NativePhysiology.write([custom], defaultTiming: timing, to: output)
        let json = try #require(files.first { $0.hasSuffix(".json") })
        let sidecar = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: output.appendingPathComponent(json)))
        #expect(sidecar["StartTime"] == .number(-1.25))
        let explicit = PhysioTiming(start: -0.1)
        #expect(custom.settings(explicit).start == -0.1)
        fixture.workspace.physiology?[0].applyOnset(0, trigger: nil)
        #expect(fixture.targets.first?.settings(explicit).start == 0)
        let index = try fixture.attachEyeRecording()
        let acquisition = fixture.workspace.series[0].acquisitionID
        fixture.workspace.physiology?[index].acquisitionID = acquisition
        let eye = try #require(fixture.targets.first { $0.recording.channel == "eye1" })
        #expect(eye.settings(timing).start == -0.4)
    }

    @Test("Physiology reports an unusable GE offset and accepts a corrected recording onset",
          arguments: ["", "nan", "abc", "-2.5", "10"])
    func invalidGEDefault(offset: String) throws {
        fixture.workspace.gePhysioOffset = offset
        let timing = PhysioTiming()
        let recording = try #require(fixture.workspace.physiology?.first)
        let review = PhysiologyReview(workspace: fixture.workspace, assessments: fixture.plan)
        let issue: NativePhysiology.RecordingIssue = NativePhysiology.GEOffset.seconds(offset) == nil ? .start : .outsideRun
        #expect(review.recordingIssues(recording, timing: timing) == [issue])
        #expect(review.blockers(fixture.workspace.series[0], linked: [recording], timing: timing).contains { $0.contains(issue.rawValue) })
        #expect(NativePhysiology.issue(fixture.workspace, fixture.plan, timing) != nil)
        #expect(throws: (any Error).self) {
            try NativePhysiology.write(fixture.targets, defaultTiming: timing, to: fixture.directory.appendingPathComponent("export"))
        }
        fixture.workspace.physiology?[0].applyOnset(0, trigger: nil)
        #expect(NativePhysiology.issue(fixture.workspace, fixture.plan, timing) == nil)
    }

    @Test("One-based trigger positions require an in-range sample and positive sampling rate", arguments: [
        (3, 50.0, Optional(-0.04)), (1, 50.0, 0.0), (0, 50.0, nil), (4, 50.0, nil), (2, 0.0, nil)
    ])
    func triggerPosition(sample: Int, frequency: Double, expected: Double?) throws {
        let target = try #require(fixture.targets.first)
        #expect(target.onsetAtTrigger(sample: sample, frequency: frequency) == expected)
    }

    @Test("A trigger survives reload and trimming, and clears on manual onset or reassignment")
    func appliedTrigger() throws {
        var recording = try #require(fixture.targets.first?.recording)
        let trigger = PhysioRecording.OnsetTrigger(sample: 3, frequency: 50)
        recording.applyOnset(-0.04, trigger: trigger)
        let restored = try JSONDecoder().decode(PhysioRecording.self, from: JSONEncoder().encode(recording))
        #expect(restored.onsetTrigger == trigger && restored.timing?.start == -0.04)
        recording = restored
        recording.timing?.trimFront = 1
        #expect(recording.onsetTrigger == trigger && recording.timing?.start == -0.04)
        recording.applyOnset(-2.5, trigger: nil)
        #expect(recording.onsetTrigger == nil && recording.timing?.start == -2.5)
        recording = restored
        recording.acquisitionID = "different run"
        #expect(recording.onsetTrigger == nil && recording.timing?.start == nil)
    }

    @Test("Negative or exhausted sample ranges are rejected", arguments: [(-1, 0), (2, 1), (0, Int.max)])
    func invalidTrim(front: Int, back: Int) {
        let timing = PhysioTiming(start: 0, trimFront: front, trimBack: back)
        #expect(NativePhysiology.issue(fixture.workspace, fixture.plan, timing) != nil)
    }

    @Test("An eye recording requires an explicit BOLD target and retains its own timebase")
    func eyeAssignment() throws {
        let index = try fixture.attachEyeRecording()
        let recording = try #require(fixture.workspace.physiology?[index])
        #expect(recording.acquisitionID.isEmpty)
        #expect(!fixture.targets.contains { $0.recording.id == recording.id })
        let id = fixture.workspace.series[0].acquisitionID
        fixture.workspace.physiology?[index].acquisitionID = id
        let target = try #require(fixture.targets.first { $0.recording.id == recording.id })
        #expect(target.stem.hasSuffix("task-rest_acq-fast_recording-eye1_physio"))
        let timing = target.settings(PhysioTiming(frequency: 50, start: 0))
        #expect(timing.frequency == 1000 && timing.start == -0.4)
    }

    @Test("Two acquisitions matching the same recording name require disambiguation")
    func ambiguousName() throws {
        var workspace = fixture.workspace
        var duplicate = workspace.series[0]
        duplicate.id += "-other"
        duplicate.sourceSeriesID = ReviewFixture.studyID + "/1.2.4"
        workspace.series.append(duplicate)
        var other = fixture.plan[0]
        other.id = duplicate.id
        other.preview = other.preview.replacingOccurrences(of: "_bold.", with: "_echo-2_bold.")
        let targets = NativePhysiology.targets(workspace, fixture.plan + [other])
        let target = try #require(targets.first)
        #expect(target.ambiguous)
        #expect(target.conflictingAcquisitionIDs.contains(duplicate.acquisitionID))
        let timing = PhysioTiming(start: 0)
        let plan = fixture.plan + [other]
        #expect(NativePhysiology.issue(workspace, plan, timing) != nil)
        workspace.physiology?[0].acceptedFilename = target.filenameOverride
        #expect(NativePhysiology.issue(workspace, plan, timing) == nil)
        let output = fixture.directory.appendingPathComponent("accepted")
        let files = try NativePhysiology.write(NativePhysiology.targets(workspace, plan), defaultTiming: timing, to: output)
        #expect(files.contains(target.stem + ".tsv.gz"))
    }
}
