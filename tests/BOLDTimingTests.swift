// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

extension NativeEngineTests {
    static func boldTimingChecks(_ root: URL) throws {
        let fm = FileManager.default
        let fixture = try MRIImportFixture(root: root.appendingPathComponent("bold-timing"))
        let output = fixture.output
        let image = fixture.images.appendingPathComponent("1.2.3_4.5.6_image.nii")
        let json = image.deletingPathExtension().appendingPathExtension("json")
        let quiet = NativeProgress { _ in }
        let assignment = BIDSAssignment(datatype: "func", suffix: "bold", entities: ["task": "rest", "run": "1"])
        var config = ProtocolConfiguration(rules: [MappingRule(conditions: [MatchCondition(value: "rest")], output: assignment)])
        let fixed: [String: JSONValue] = ["RepetitionTime": .number(2)]
        let variable: [String: JSONValue] = ["VolumeTiming": .array([.number(0), .number(2.2), .number(4.7)]),
                                             "FrameAcquisitionDuration": .number(1.5)]
        func saveMetadata(_ timing: [String: JSONValue]) throws {
            try NativeConversion.writeJSON(timing.merging(["Modality": .string("MR"), "SeriesDescription": .string("rest")]) { _, v in v }, json)
        }
        func batch(_ version: String) throws -> EngineResponse {
            try NativeBatch.convert(input: fixture.input, participant: "01", session: "", output: output, config: config,
                                    version: version, converter: fixture.converter.path, cache: fixture.root.appendingPathComponent(UUID().uuidString), progress: quiet)
        }
        let normal = ImageFixture.timingImage(shape: [2, 3, 4, 3], interval: 2000, units: 16)
        try normal.write(to: image)
        try saveMetadata(fixed)
        let workspace = try fixture.importWorkspace()
        let cached = try workspace.series[0].cachedImageURL()
        let cachedJSON = cached.deletingPathExtension().appendingPathExtension("json")
        // A stale but valid import snapshot must not authorize writing changed timing.
        try NativeConversion.writeJSON(["RepetitionTime": JSONValue.number(777)], cachedJSON)
        do {
            _ = try NativeConversion.convert(workspace: workspace, config: config, progress: quiet)
            throw Engine.engineError("Published a stale snapshot")
        } catch { try check(error.localizedDescription.contains("777"), "Publication checks actual staged timing") }
        try ImageFixture.timingImage(shape: [2, 3, 4, 2]).write(to: image)
        let conflict = ["RepetitionTime": JSONValue.number(2), "VolumeTiming": .array([.number(0)])]
        try saveMetadata(conflict)
        do {
            _ = try batch("1.11.2")
            throw Engine.engineError("Batch accepted conflicting timing")
        } catch { try check(error.localizedDescription.contains("Both RepetitionTime and VolumeTiming"), "Batch returns timing conflict") }
        let remaining = try fm.contentsOfDirectory(atPath: output.path)
        try check(remaining.isEmpty, "Rejected timing leaves the destination empty")
        config.rules[0].sidecarOverrides = ["VolumeTiming": .null]
        let repaired = try batch("1.11.2")
        let result = try BOLDTimingEvidence.sidecar(at: output.appendingPathComponent(repaired.assessments![0].preview))
        try check(result["RepetitionTime"] == .number(2) && result["VolumeTiming"] == nil, "Null timing override removes the scanner key on disk")
        config.rules[0].sidecarOverrides = [:]
        try normal.write(to: image)
        let epi3D: [String: JSONValue] = ["MRAcquisitionType": .string("3D"), "RepetitionTimeExcitation": .number(0.05)]
        try saveMetadata(fixed.merging(epi3D) { _, v in v })
        let fixed3D = try batch("1.11.2")
        let fixedSidecar = try BOLDTimingEvidence.sidecar(at: output.appendingPathComponent(fixed3D.assessments![0].preview))
        try check(fixedSidecar["RepetitionTime"] == .number(2) && fixedSidecar["RepetitionTimeExcitation"] == .number(0.05),
                  "3D EPI preserves per-shot and per-volume TR and compares the volume TR to the 4D header")
        try saveMetadata(variable.merging(epi3D) { _, v in v })
        let valid = try batch("1.11.2")
        let saved = try BOLDTimingEvidence.sidecar(at: output.appendingPathComponent(valid.assessments![0].preview))
        try check(saved["VolumeTiming"] == variable["VolumeTiming"] && saved["RepetitionTime"] == nil && saved["RepetitionTimeExcitation"] == .number(0.05), "Batch publishes variable 3D EPI timing alongside its excitation TR")
    }
}
