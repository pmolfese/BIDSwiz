// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Testing

@Suite("Diffusion gradient validation")
final class DiffusionGradientValidationTests {
    private let fixture: MRIImportFixture
    private let config: ProtocolConfiguration
    private var workspace: ImportWorkspace

    init() throws {
        let fixture = try MRIImportFixture()
        self.fixture = fixture
        config = try fixture.prepareDiffusionSeries()
        workspace = try fixture.importWorkspace()
        try #require(workspace.series.count == 4)
    }

    @Test("Import evidence distinguishes single-band DWI, multiband DWI and references")
    func automaticAssignments() {
        let rows = NativeRules.assess(workspace, ProtocolConfiguration())
        #expect(rows.allSatisfy { $0.status == "Included" })
        #expect(rows[0].preview.contains("acq-singleband_dwi"))
        #expect(rows[1].preview.contains("acq-multiband_dwi"))
        #expect(rows[3].output?.suffix == "sbref")
    }

    @Test("Explicit assignments preserve distinct band labels and flag incompatible edits")
    func assignments() {
        workspace.series[0].decision = "include"
        workspace.series[0].override = BIDSAssignment(datatype: "dwi", suffix: "sbref")
        let blocked = NativeRules.assess(workspace, config)[0]
        #expect(blocked.status == "Needs review")
        #expect(blocked.reviewSteps?.contains { $0.id == "gradient-reference" } == true)
        workspace.series[0].override = nil
        workspace.series[0].filenameLabels = ["acq": "studySB"]
        workspace.series[1].filenameLabels = ["acq": "studyMB"]
        #expect(NativeRules.assess(workspace, config)[1].preview.contains("acq-studyMB"))
        workspace.series[0].filenameLabels = ["acq": "studyMB"]
        #expect(NativeRules.assess(workspace, config)[0].reviewSteps?.contains { $0.id == "gradient-acq" } == true)
    }

    struct InvalidPair: CustomTestStringConvertible {
        let testDescription: String
        let values: String?
        let vectors: String?
        let diagnostic: String

        init(_ name: String, values: String? = MRIImportFixture.bval, vectors: String? = MRIImportFixture.bvec, _ diagnostic: String) {
            testDescription = name
            self.values = values
            self.vectors = vectors
            self.diagnostic = diagnostic
        }
    }

    @Test("Review identifies invalid cached gradient tables", arguments: [
        InvalidPair("Filename tokens", values: ".bval", vectors: ".bvec", "values for 4"),
        InvalidPair("Transposed vectors", vectors: "0 0 0\n0 0 0\n1 0 0\n0 1 0", "needs 3 rows"),
        InvalidPair("Too few b-values", values: "0 0 1000", "3 values for 4"),
        InvalidPair("Short second vector row", vectors: "0 0 1 1\n0 0 0\n0 0 0 0", "row 2"),
        InvalidPair("Negative b-value", values: "0 -1 1000 1000", "Negative b-value at volume 2"),
        InvalidPair("Infinite b-value", values: "0 inf 1000 1000", "volume 2 needs a finite number"),
        InvalidPair("NaN vector", vectors: "0 0 NaN 1\n0 0 0 0\n0 0 0 0", "volume 3 needs a finite number"),
        InvalidPair("Zero high-b vector", vectors: "0 0 0 1\n0 0 0 0\n0 0 0 0", "volume 3 has norm"),
        InvalidPair("Non-unit vector", vectors: "0 0 .7 1\n0 0 0 0\n0 0 0 0", "volume 3 has norm"),
        InvalidPair("Missing companion", vectors: nil, "Missing .bvec")
    ])
    func invalidGradients(_ pair: InvalidPair) throws {
        try replaceCachedPair(values: pair.values, vectors: pair.vectors)
        let record = NativeRules.assess(workspace, config)[1]
        #expect(record.status == "Needs review")
        #expect(record.issues.contains { $0.contains(pair.diagnostic) })
    }

    private func replaceCachedPair(values: String?, vectors: String?) throws {
        workspace.series[1].gradients = nil // Older workspaces rely on the files in the cache.
        let row = workspace.series[1]
        let directory = try row.cachedImageURL().deletingLastPathComponent()
        try fixture.gradientPair(directory, stem: row.id, values: values, vectors: vectors)
    }

    @Test("Inherited gradients match acquisition labels and the NIfTI volume count")
    func inheritedGradients() throws {
        try replaceCachedPair(values: nil, vectors: nil)
        let stem = "acq-multiband_dwi"
        try fixture.gradientPair(fixture.output, stem: stem, values: MRIImportFixture.bval, vectors: MRIImportFixture.bvec)
        #expect(NativeRules.assess(workspace, config)[1].status == "Included")
        try fixture.gradientPair(fixture.output, stem: stem, values: "0 1", vectors: MRIImportFixture.bvec)
        #expect(NativeRules.assess(workspace, config)[1].status == "Needs review")
    }
}
