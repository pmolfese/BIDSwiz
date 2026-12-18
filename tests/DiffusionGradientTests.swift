// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

extension NativeEngineTests {
    static func functionalSeriesWithGradients(_ root: URL) throws {
        let fixture = try MRIImportFixture(root: root.appendingPathComponent("functional-gradients"))
        let names = ["FMRIF epi+ 2.8mm R=1x6 ME=1 TR=500", "DWI labeled series", "rest SBRef"]
        for (index, name) in names.enumerated() {
            let stem = fixture.stem(index)
            try ImageFixture.timingImage(shape: [2, 2, 2, 4], interval: 0.5)
                .write(to: fixture.images.appendingPathComponent(stem + ".nii"))
            let metadata: [String: JSONValue] = ["SeriesDescription": .string(name), "SeriesNumber": .number(Double(index)),
                                                "Modality": .string("MR"), "MultibandAccelerationFactor": .number(6),
                                                "RepetitionTime": .number(0.5)]
            try NativeConversion.writeJSON(metadata, fixture.images.appendingPathComponent(stem + ".json"))
            try fixture.gradientPair(fixture.images, stem: stem, values: MRIImportFixture.bval, vectors: MRIImportFixture.bvec)
        }
        var workspace = try fixture.importWorkspace()
        let bold = BIDSAssignment(datatype: "func", suffix: "bold", entities: ["task": "rest"])
        let config = ProtocolConfiguration(rules: names.prefix(2).map {
            MappingRule(name: $0, conditions: [MatchCondition(value: $0)], output: bold)
        })
        try check(workspace.series[0].suggestion?.output?.suffix == "bold", "Multiband fMRI with gradients suggests BOLD")
        let plan = NativeRules.assess(workspace, config)
        try check(plan.allSatisfy { $0.status == "Included" } && plan[2].output?.suffix == "sbref",
                  "Review includes functional assignments with incidental gradients")
        try check(plan[1].reviewSteps?.contains { $0.id == "role-mismatch" && !$0.blocking } == true,
                  "A BOLD rule takes precedence over a DWI suggestion")
        workspace.series[1].override = bold
        try check(NativeRules.assess(workspace, ProtocolConfiguration())[1].status == "Included",
                  "A per-series BOLD override takes precedence over a DWI suggestion")

        let result = try NativeBatch.convert(input: fixture.input, participant: "01", session: "", output: fixture.output,
                                             config: config, version: "1.11.2", converter: fixture.converter.path,
                                             cache: fixture.root.appendingPathComponent("batch"), progress: NativeProgress { _ in })
        let published = result.assessments?.filter { $0.status == "Included" } ?? []
        try check(published.count == 2, "Batch includes both BOLD rules")
        for record in published {
            let image = fixture.output.appendingPathComponent(record.preview)
            try check(record.preview.contains("/func/") && record.previewStem.hasSuffix("_bold") &&
                      FileManager.default.fileExists(atPath: image.path), "Batch publishes the assigned BOLD image")
            let files = GradientFiles(image: image)
            try check(files.bval == nil && files.bvec == nil, "BOLD export omits incidental gradient files")
        }
    }

    static func diffusionGradientChecks(_ root: URL) throws {
        let fm = FileManager.default
        let fixture = try MRIImportFixture(root: root.appendingPathComponent("diffusion-gradients"))
        let config = try fixture.prepareDiffusionSeries()
        let output = fixture.output
        let source = fixture.images
        let bval = MRIImportFixture.bval, bvec = MRIImportFixture.bvec
        let quiet = NativeProgress { _ in }
        func batch() throws -> EngineResponse {
            try NativeBatch.convert(input: fixture.input, participant: "01", session: "", output: output, config: config,
                                    version: "1.11.2", converter: fixture.converter.path, cache: fixture.root.appendingPathComponent(UUID().uuidString), progress: quiet)
        }
        let workspace = try fixture.importWorkspace()
        let series = workspace.series[1]
        let cached = try series.cachedImageURL().deletingLastPathComponent()
        try fixture.gradientPair(cached, stem: series.id, values: bval, vectors: nil)
        // Fresh import snapshot was good. Export must re-read actual staged bytes.
        try fails("An altered cached pair must fail before publication") {
            _ = try NativeConversion.convert(workspace: workspace, config: config, progress: quiet)
        }
        try fixture.gradientPair(source, stem: fixture.stem(2), values: "100 100 100 100", vectors: "1 1 1 1\n0 0 0 0\n0 0 0 0\n")
        do {
            _ = try batch()
            throw Engine.engineError("Batch accepted a high-b-only calibration")
        } catch { try check(error.localizedDescription.contains("below 100"), "Batch rejects a high-b-only fieldmap") }
        try fixture.gradientPair(source, stem: fixture.stem(2), values: bval, vectors: bvec)
        try fixture.gradientPair(source, stem: fixture.stem(1), values: bval, vectors: "0 0 0 1\n0 0 0 0\n0 0 0 0")
        do {
            _ = try batch()
            throw Engine.engineError("Batch accepted a high-b zero vector")
        } catch { try check(error.localizedDescription.contains("volume 3"), "Batch identifies the offending DWI volume") }
        let remaining = try fm.contentsOfDirectory(atPath: output.path)
        try check(remaining.isEmpty, "Invalid gradients do not publish partial files")
        try fixture.gradientPair(source, stem: fixture.stem(1), values: bval, vectors: bvec)
        let published = try batch().assessments!
        for i in [0, 1, 2] {
            let base = published[i].previewStem
            let actualValues = try Data(contentsOf: output.appendingPathComponent(base + ".bval"))
            let actualVectors = try Data(contentsOf: output.appendingPathComponent(base + ".bvec"))
            try check(actualValues == Data(bval.utf8) && actualVectors == Data(bvec.utf8), "Exact gradient bytes survive for \(base)")
        }
        // An inherited pair remains in place when the converter emits neither
        // file. Apply the closest matching table for each extension independently.
        try fixture.gradientPair(source, stem: fixture.stem(1), values: nil, vectors: nil)
        try fixture.gradientPair(output, stem: "acq-multiband_dwi", values: "0 0 0", vectors: bvec)
        try fixture.gradientPair(output.appendingPathComponent("sub-01"), stem: "sub-01_acq-multiband_dwi", values: bval, vectors: nil)
        let inherited = try batch().assessments![1]
        try check(inherited.status == "Included" &&
                  fm.fileExists(atPath: output.appendingPathComponent(inherited.preview).path) &&
                  !fm.fileExists(atPath: output.appendingPathComponent(inherited.previewStem + ".bval").path) &&
                  !fm.fileExists(atPath: output.appendingPathComponent(inherited.previewStem + ".bvec").path),
                  "Batch honors inherited gradient files without duplicating them")
        try check(published[0].output?.entities["acq"] == "singleband" && published[1].output?.entities["acq"] == "multiband" &&
                  !fm.fileExists(atPath: output.appendingPathComponent(published[3].previewStem + ".bvec").path),
                  "Batch agrees with Review for gradient-bearing and gradient-free references")
    }
}
