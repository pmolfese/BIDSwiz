// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

extension NativeEngineTests {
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
