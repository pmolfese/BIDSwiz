// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Testing

@Suite("GRE fieldmap validation")
final class GREFieldmapValidationTests {
    private let fixture: MRIImportFixture
    private var workspace: ImportWorkspace
    private var config: ProtocolConfiguration

    init() throws {
        let fixture = try MRIImportFixture()
        self.fixture = fixture
        config = try fixture.prepareGREFieldmaps()
        workspace = try fixture.importFieldmapVisit()
        try #require(workspace.series.count == 11)
    }

    @Test("Review identifies invalid metadata and incomplete GRE estimates", arguments: InvalidGRECase.cases)
    func invalidEstimate(_ example: InvalidGRECase) {
        let rows = NativeRules.assess(workspace, example.applying(to: config))
        #expect(rows.contains { $0.status == "Needs review" && $0.issues.contains { $0.contains(example.diagnostic) } })
    }

    @Test("Explicit run labels resolve repeated estimates across separate series UIDs")
    func separateSeries() {
        for i in workspace.series.indices { workspace.series[i].sourceSeriesID = workspace.series[i].id }
        #expect(NativeRules.assess(workspace, config)[0].status == "Needs review")
        for i in 0..<5 { workspace.series[i].filenameLabels = ["run": i < 2 ? "7" : "9"] }
        let plan = NativeRules.assess(workspace, config)
        #expect(plan.prefix(5).allSatisfy { $0.status == "Included" })
        #expect(plan[0].greMembers?.count == 2)
        #expect(plan[3].greMembers?.count == 3)
        #expect(plan[3].preview.contains("_run-09_"))
    }

    @Test("Review groups GRE companions and accepts the echo-time boundaries", arguments: ["1.10.0", "1.11.2"])
    func validEstimates(_ version: String) {
        config.associationRules = [AssociationRecipe(name: "Second estimate", sourceRuleIDs: [config.rules[3].id],
                                                     targetRuleIDs: [config.rules[9].id])]
        config.rules[9].sidecarOverrides["Units"] = .string(version == "1.10.0" ? "rad/s" : "T")
        workspace.bidsVersion = version
        let plan = NativeRules.assess(workspace, config)
        #expect(plan.allSatisfy { $0.status == "Included" && $0.greMembers != nil })
        #expect(plan[0].greMembers == plan[0...1].map(\.preview).sorted())
        #expect(plan[3].greMembers == plan[2...4].map(\.preview).sorted())
        #expect(plan[0].preview.contains("run-01"))
        #expect(plan[3].preview.contains("run-02"))
        #expect(!plan.contains { $0.preview.contains("Echo") || $0.preview.contains("_echo-") })
    }

    @Test("Appending to an existing estimate requires its run and respects inherited units")
    func appendToSelectedRun() throws {
        let existing = try fixture.preparePartialGRE(config, workspace: workspace)
        let ambiguous = try #require(NativeRules.assess(existing.workspace, existing.config).last)
        #expect(ambiguous.issues.contains { $0.contains("Multiple existing GRE") })
        var selected = existing.config
        selected.rules[0].output.entities["run"] = "3"
        let row = try #require(NativeRules.assess(existing.workspace, selected).last)
        #expect(row.status == "Included")
        #expect(row.preview.contains("_run-3_"))
        #expect(row.greMembers?.count == 2)
    }
}
