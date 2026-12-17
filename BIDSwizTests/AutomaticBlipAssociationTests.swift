// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Testing

@Suite("Automatic blip association")
struct AutomaticBlipAssociationTests {
    private let workspace = ReviewFixture.echoStudy()

    private func associations(_ study: ImportWorkspace, matchEchoes: Bool = true) throws -> [ScanAssociation] {
        let config = ProtocolConfiguration(matchBlipEchoes: matchEchoes)
        return try NativeConversion.resolvedAssociations(study, config, NativeRules.assess(study, config))
    }

    @Test("Each blip echo links only to matching included target echoes across runs")
    func matchingEchoes() throws {
        let groups = try associations(workspace)
        let rows = workspace.series
        #expect(groups.count == 2)
        let first = try #require(groups.first { $0.sourceIDs == [rows[4].id] })
        let second = try #require(groups.first { $0.sourceIDs == [rows[5].id] })
        #expect(Set(first.targetIDs) == [rows[0].id, rows[2].id])
        #expect(second.targetIDs == [rows[3].id])
    }

    @Test("A shared estimate links both blip echoes to all included targets")
    func sharedEstimate() throws {
        let groups = try associations(workspace, matchEchoes: false)
        try #require(groups.count == 1)
        let rows = workspace.series
        #expect(Set(groups[0].sourceIDs) == [rows[4].id, rows[5].id])
        #expect(Set(groups[0].targetIDs) == [rows[0].id, rows[2].id, rows[3].id])
    }

    @Test("Ambiguity affects only the competing echo unless the estimate is shared")
    func ambiguousSource() throws {
        var study = workspace
        var competing = study.series[4]
        competing.id += "-ambiguous"
        competing.sourceSeriesID = "another-reverse"
        study.series.append(competing)
        let groups = try associations(study)
        try #require(groups.count == 1)
        #expect(groups[0].sourceIDs == [study.series[5].id])
        #expect(groups[0].targetIDs == [study.series[3].id])
        #expect(try associations(study, matchEchoes: false).isEmpty)
    }

    @Test("Dismissing an echo preserves the other association and disabling automatic blips clears both")
    func dismissedAssociations() throws {
        var study = workspace
        let second = try #require(associations(study).first { $0.sourceIDs == [study.series[5].id] })
        study.dismissedAutomaticAssociationIDs = [second.id]
        #expect(try associations(study).map(\.sourceIDs) == [[study.series[4].id]])
        study.dismissedAutomaticAssociationIDs = nil
        study.autoAssociateBlips = false
        #expect(try associations(study).isEmpty)
    }
}
