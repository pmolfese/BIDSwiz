// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Testing
import Foundation

@Suite("Automatic blip association")
struct AutomaticBlipAssociationTests {
    private let workspace = ReviewFixture.echoStudy()

    private func associations(_ study: ImportWorkspace, matchEchoes: Bool = true) throws -> [ScanAssociation] {
        let config = ProtocolConfiguration(matchBlipEchoes: matchEchoes)
        return try NativeConversion.resolvedAssociations(study, config, NativeRules.assess(study, config))
    }

    @Test("Fast-TR and four-echo runs get their own blips before task naming and at export", arguments: [true, false])
    func mixedProtocols(matchEchoes: Bool) throws {
        var study = ReviewFixture.workspace()
        let fast = "FMRIF epi+ 2.8mm R=1x6 ME=1 TR=500"
        let multi = "FMRIF epi+ 2.8mm R=2x3 ME=4 TR=2000"
        func scan(_ number: Int, _ description: String, blip: Bool, echo: Int? = nil) -> DICOMSeries {
            var row = ReviewFixture.series(number, description + (blip ? " rev blip" : ""))
            row.headers["PhaseEncodingDirection"] = blip ? "j-" : "j"
            if let echo {
                row.sourceSeriesID = row.id
                row.id += "-e" + String(echo)
                row.multiEchoIndex = echo
            }
            return row
        }
        let fastBlip = scan(3, fast, blip: true), fastRun = scan(4, fast, blip: false)
        let multiBlips = (1...4).map { scan(5, multi, blip: true, echo: $0) }
        let multiRun = (1...4).map { scan(6, multi, blip: false, echo: $0) }
        study.series = [fastBlip, fastRun] + multiBlips + multiRun
        let config = ProtocolConfiguration(matchBlipEchoes: matchEchoes)
        var expected = [fastRun.id: Set([fastBlip.id])]
        for (source, target) in zip(multiBlips, multiRun) {
            expected[target.id] = matchEchoes ? [source.id] : Set(multiBlips.map(\.id))
        }

        let initial = NativeRules.assess(study, config)
        let board = AssociationPairings(study, config, initial)
        let pairs = board.runs.flatMap(\.pairs)
        #expect(board.runs.count == 2)
        #expect(pairs.count == expected.count)
        for (target, sources) in expected {
            let pair = try #require(pairs.first { $0.target == target })
            #expect(Set(pair.sources) == sources)
            #expect(board.records[target]?.reviewSteps?.filter(\.blocking).map(\.id) == ["missing-task"])
        }
        #expect(try NativeConversion.resolvedAssociations(study, config, initial).isEmpty)
        #expect(throws: (any Error).self) { try NativeConversion.preflight(study, config, initial) }

        for i in study.series.indices {
            let series = study.series[i]
            study.series[i].filenameLabels = ["acq": series.echoIndex == nil ? "fast" : "me"]
            if expected[series.id] != nil { study.series[i].filenameLabels?["task"] = "rest" }
        }
        let named = NativeRules.assess(study, config)
        #expect(named.allSatisfy { $0.status == "Included" })
        let groups = try NativeConversion.resolvedAssociations(study, config, named)
        for (target, sources) in expected {
            let matches = groups.filter { $0.targetIDs.contains(target) }
            try #require(matches.count == 1)
            #expect(Set(matches[0].sourceIDs) == sources)
        }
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

    @Test("Editing one target of a shared estimate survives serialization and preserves the sibling runs")
    func editSharedEstimate() throws {
        var study = workspace
        let config = ProtocolConfiguration(matchBlipEchoes: false)
        let records = NativeRules.assess(study, config)
        let board = AssociationPairings(study, config, records)
        let target = study.series[2].id
        let pair = try #require(board.runs.flatMap(\.pairs).first { $0.target == target })
        #expect(board.runs.count == 2)
        #expect(pair.sources.count == 2)
        study.savePair(pair, sources: [study.series[4].id], target: target)
        study = try JSONDecoder().decode(ImportWorkspace.self, from: JSONEncoder().encode(study))
        let groups = try associations(study, matchEchoes: false)
        let siblings = try #require(groups.first { $0.sourceIDs.count == 2 })
        #expect(Set(siblings.targetIDs) == [study.series[0].id, study.series[3].id])
        let manual = try #require(groups.first { $0.sourceIDs.count == 1 })
        #expect(manual.sourceIDs == [study.series[4].id] && manual.targetIDs == [target])
        let links = try FieldmapLinks(groups: groups, images: Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.preview) }))
        let targetImage = try #require(records.first { $0.id == target }?.preview)
        #expect(try FieldmapLinks.strings("B0FieldSource", in: links.generated[targetImage] ?? [:]).count == 1)

        let updated = AssociationPairings(study, config, records)
        let edited = try #require(updated.runs.flatMap(\.pairs).first { $0.target == target })
        #expect(updated.validation(edited, sources: siblings.sourceIDs, target: siblings.targetIDs[0]) != nil)
        study.savePair(edited, sources: [study.series[5].id], target: study.series[0].id)
        #expect(study.associationPairEdits?.count == 1)
        #expect(try associations(study, matchEchoes: false).allSatisfy { !$0.targetIDs.contains(target) })
        study.autoAssociateBlips = false
        #expect(try associations(study, matchEchoes: false).count == 1)
        study.autoAssociateBlips = true
        study.associationPairEdits = nil
        #expect(try associations(study, matchEchoes: false).count == 1)
        #expect(try associations(study, matchEchoes: false)[0].targetIDs.contains(target))
    }

    @Test("A recipe edit affects only the selected target in this import")
    func editRecipeTarget() throws {
        var study = workspace
        let sourceRule = ReviewFixture.blipRule, targetRule = ReviewFixture.echoRule
        let protocolConfig = ProtocolConfiguration(rules: [sourceRule, targetRule],
            associationRules: [AssociationRecipe(name: "Shared fieldmap", sourceRuleIDs: [sourceRule.id],
                                                  targetRuleIDs: [targetRule.id])])
        let records = NativeRules.assess(study, protocolConfig)
        let pair = try #require(AssociationPairings(study, protocolConfig, records).runs.flatMap(\.pairs).first)
        study.savePair(pair, sources: [study.series[4].id], target: pair.target)
        let entries = NativeConversion.associationEntries(study, protocolConfig, records)
        let recipe = try #require(entries.first { $0.id == pair.id.owner })
        #expect(!recipe.targetIDs.contains(pair.target))
        #expect(recipe.targetIDs.count == 2)
        #expect(entries.contains { $0.id.scope == "Manual" && $0.targetIDs == [pair.target] })
    }
    @Test("Replacing missing recipe sources repairs this import while leaving the recipe editable")
    func repairRecipe() throws {
        var study = workspace
        let source = ReviewFixture.blipRule, target = ReviewFixture.echoRule
        let recipe = AssociationRecipe(name: "Missing source", sourceRuleIDs: ["missing"], targetRuleIDs: [target.id])
        let config = ProtocolConfiguration(rules: [source, target], associationRules: [recipe])
        let records = NativeRules.assess(study, config)
        let board = AssociationPairings(study, config, records)
        let pairs = board.runs.flatMap(\.pairs)
        #expect(board.entries.contains { $0.issue != nil })
        try #require(pairs.count == 3)
        for pair in pairs {
            study.savePair(pair, sources: [study.series[4].id], target: pair.target)
        }
        let entries = NativeConversion.associationEntries(study, config, records)
        #expect(entries.contains { $0.id == .recipe(recipe.id) && $0.groups.isEmpty && $0.issue == nil })
        #expect(try NativeConversion.resolvedAssociations(study, config, NativeRules.assess(study, config)).count == 3)
    }

}
