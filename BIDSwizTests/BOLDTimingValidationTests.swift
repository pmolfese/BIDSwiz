// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Testing

@Suite("BOLD timing validation")
final class BOLDTimingValidationTests {
    typealias Metadata = [String: JSONValue]
    static let fixed: Metadata = ["RepetitionTime": .number(2)]
    static let onsets: JSONValue = .array([.number(0), .number(2.2), .number(4.7)])
    static let variable: Metadata = ["VolumeTiming": onsets, "FrameAcquisitionDuration": .number(1.5)]

    private let fixture: MRIImportFixture
    private let cached: URL
    private var workspace: ImportWorkspace
    private var config = ProtocolConfiguration(rules: [MappingRule(conditions: [MatchCondition(value: "rest")],
        output: BIDSAssignment(datatype: "func", suffix: "bold", entities: ["task": "rest", "run": "1"]))])

    init() throws {
        let fixture = try MRIImportFixture()
        self.fixture = fixture
        let image = fixture.images.appendingPathComponent("1.2.3_4.5.6_image.nii")
        try ImageFixture.timingImage(shape: [2, 3, 4, 3], interval: 2000, units: 16).write(to: image)
        try NativeConversion.writeJSON(["Modality": JSONValue.string("MR"), "SeriesDescription": .string("rest"),
                                        "RepetitionTime": .number(2)], image.deletingPathExtension().appendingPathExtension("json"))
        workspace = try fixture.importWorkspace()
        let row = try #require(workspace.series.first)
        cached = try row.cachedImageURL()
        // Legacy workspaces reload timing from the cached NIfTI and sidecar.
        workspace.series[0].boldTiming = nil
    }

    private func review(_ metadata: Metadata, issue expected: String? = nil, version: String = "1.11.2",
                        warning: Bool = false, sourceLocation: SourceLocation = #_sourceLocation) throws {
        try NativeConversion.writeJSON(metadata, cached.deletingPathExtension().appendingPathExtension("json"))
        workspace.bidsVersion = version
        let record = try #require(NativeRules.assess(workspace, config).first)
        let issue = record.reviewSteps?.first { $0.id.hasPrefix("bold-") }
        #expect(issue?.id == expected, sourceLocation: sourceLocation)
        let blocked = expected != nil && !warning
        #expect((issue?.blocking == true) == blocked, sourceLocation: sourceLocation)
        #expect(record.status == (blocked ? "Needs review" : "Included"), sourceLocation: sourceLocation)
    }

    @Test("Fixed and variable timing follow the selected BIDS version")
    func timingSchemes() throws {
        try review(Self.fixed)
        try review(Self.variable)
        let legacy: Metadata = ["VolumeTiming": Self.onsets, "AcquisitionDuration": .number(1)]
        try review(legacy, version: "1.10.0")
        try review(legacy, issue: "bold-legacy-duration", warning: true)
        try review(Self.variable, issue: "bold-missing-duration", version: "1.10.0")
        try review([:], issue: "bold-timing-scheme")
        try review(["MRAcquisitionType": .string("3D"), "RepetitionTimeExcitation": .number(0.05)], issue: "bold-timing-scheme")
    }

    @Test("RepetitionTime requires a positive number", arguments: [JSONValue.null, .string("2"), .number(-1)])
    func invalidTR(_ value: JSONValue) throws {
        try review(["RepetitionTime": value], issue: "bold-tr")
    }

    @Test("Volume onsets, duration and delay must agree with the timing scheme")
    func volumeTiming() throws {
        try review(["VolumeTiming": .array([.number(0)]), "FrameAcquisitionDuration": .number(1)], issue: "bold-volume-count")
        try review(["VolumeTiming": .array([.number(0), .number(2), .number(1)])], issue: "bold-volume-order")
        try review(["VolumeTiming": Self.onsets], issue: "bold-missing-duration")
        try review(Self.variable.merging(["DelayTime": .number(1)]) { _, new in new }, issue: "bold-delay-conflict")
        try review(["RepetitionTime": .number(2), "FrameAcquisitionDuration": .number(1)], issue: "bold-duration-conflict")
    }

    @Test("Sparse acquisitions and slice timing respect the slice axis and TR")
    func sparseAndSliceTiming() throws {
        config.rules[0].sparseBOLD = true
        try review(Self.fixed, issue: "bold-sparse")
        try review(["RepetitionTime": .number(2), "DelayTime": .number(0.5)])
        let slices: JSONValue = .array([.number(1), .number(0), .number(1)])
        try review(["RepetitionTime": .number(2), "SliceTiming": slices, "SliceEncodingDirection": .string("j-")])
        config.rules[0].sparseBOLD = nil
        try review(["RepetitionTime": .number(2), "SliceTiming": slices], issue: "bold-slice-count")
        try review(["RepetitionTime": .number(2), "SliceTiming": .array([.number(3), .number(0)]),
                    "SliceEncodingDirection": .string("i")], issue: "bold-slice-range")
    }

    @Test("Header dimensions, units and rule overrides are checked for BOLD")
    func headerEvidence() throws {
        config.rules[0].sidecarOverrides = ["RepetitionTime": .number(2000)]
        try review(Self.fixed, issue: "bold-tr-mismatch")
        config.rules[0].sidecarOverrides = [:]
        try ImageFixture.timingImage(shape: [2, 3, 4, 3], units: 0).write(to: cached)
        try review(Self.fixed, issue: "bold-header-tr")
        try ImageFixture.timingImage(shape: [2, 3, 4, 3], interval: 2_000_000, units: 24, bigEndian: true).write(to: cached)
        try review(Self.fixed)
        try ImageFixture.timingImage(shape: [2, 3, 4]).write(to: cached)
        try review(Self.fixed, issue: "bold-dimensions")
        workspace.series[0].decision = "include"
        try review(Self.fixed, issue: "bold-dimensions")
        config.rules[0].output.suffix = "sbref"
        try review([:])
    }

    @Test("Inherited timing can complete or conflict with a local sidecar")
    func inheritance() throws {
        try NativeConversion.writeJSON(Self.fixed, fixture.output.appendingPathComponent("task-rest_bold.json"))
        try review([:])
        try review(Self.variable, issue: "bold-timing-scheme")
    }
}
