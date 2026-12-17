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

    @Test("A paired channel suggests an onset only within the same acquisition")
    func pairedChannel() throws {
        let target = try #require(fixture.targets.first)
        var peer = PhysioRecording(acquisitionID: target.recording.acquisitionID, channel: "respiratory",
                                   file: fixture.directory.appendingPathComponent("resp.1D"),
                                   originalName: "Resp_example_scan_0004_20260101_120000.1D", timing: PhysioTiming(start: -2.5))
        #expect(target.onsetSuggestion(PhysioTiming(), recordings: [peer]) == .init(seconds: -2.5, source: .pairedChannel("Respiratory")))
        #expect(target.settings(PhysioTiming()).start == nil)
        peer.acquisitionID = "other"
        #expect(target.onsetSuggestion(PhysioTiming(), recordings: [peer]) == nil)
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
    }
}
