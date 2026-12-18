// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Testing

@Suite("Review ring connections")
struct ReviewConnectionTests {
    @Test("Outline uses acquisition identity and opens the family containing a warning")
    func outline() throws {
        let study = ReviewFixture.echoStudy()
        var records = NativeRules.assess(study, ProtocolConfiguration())
        records[2].status = "Needs review"
        let outline = ReviewOutline(study.series, records)
        #expect(outline.roots.count == 3)
        #expect(outline.roots.allSatisfy { $0.ids.count == 2 })
        let run = try #require(outline.roots.first { $0.ids.contains(records[2].id) })
        #expect(outline.visible([:]).filter { $0.parent == run.id }.map(\.scan.echoIndex) == [1, 2])
        #expect(outline.visible([run.id: false]).allSatisfy { $0.parent != run.id })
    }

    @Test("Manual cross-UID nesting preserves provenance and survives reloading")
    func group() throws {
        var study = ReviewFixture.workspace()
        var first = ReviewFixture.series(8, "Rest BOLD"), second = ReviewFixture.series(9, "Rest BOLD")
        first.sourceSeriesID = "scannerA"; second.sourceSeriesID = "scannerB"
        first.headers["EchoTime"] = "28"; second.headers["EchoTime"] = "12"
        study.series = [first, second]
        let config = ProtocolConfiguration()
        let records = NativeRules.assess(study, config)
        let drop = try ReviewConnection([first.id], [second.id], in: study, records: records)
        #expect(throws: (any Error).self) { try drop.group(&study, indices: [first.id: 1, second.id: 1]) }
        try drop.group(&study, indices: drop.suggestedIndices())
        study = try JSONDecoder().decode(ImportWorkspace.self, from: JSONEncoder().encode(study))
        #expect(study.series.map(\.sourceSeriesID) == ["scannerA", "scannerB"])
        let grouped = NativeRules.assess(study, config)
        #expect(grouped.map { $0.output?.entities["echo"] } == ["2", "1"])
        #expect(ReviewOutline(study.series, grouped).roots.map(\.ids) == [[second.id, first.id]])
        #expect(grouped.allSatisfy { $0.status == "Included" })
    }

    @Test("Images in one scanner series can be grouped when their echo indices are missing")
    func incompleteEvidence() throws {
        var study = ReviewFixture.workspace()
        for n in 1...2 {
            var scan = ReviewFixture.series(n, "Rest BOLD")
            scan.sourceSeriesID = "same-series"
            study.series.append(scan)
        }
        let config = ProtocolConfiguration()
        let rows = NativeRules.assess(study, config)
        let ids = study.series.map(\.id)
        #expect(ReviewOutline(study.series, rows).roots.count == 2)
        let drop = try ReviewConnection([ids[0]], [ids[1]], in: study, records: rows)
        try drop.group(&study, indices: [ids[0]: 1, ids[1]: 2])
        #expect(ReviewOutline(study.series, NativeRules.assess(study, config)).roots.map(\.ids) == [ids])
    }

    @Test("Ring links pin a pair, preserve automatic siblings and share the estimate")
    func pin() throws {
        var study = ReviewFixture.echoStudy()
        let config = ProtocolConfiguration()
        let rows = study.series
        let records = NativeRules.assess(study, config)
        let drop = try ReviewConnection([rows[0].id], [rows[4].id], in: study, records: records)
        let groups = try drop.associations(matchEchoes: true)
        study.addReviewAssociations(groups, config: config, records: records)
        study.addReviewAssociations(groups, config: config, records: records)
        #expect(study.associations.count == 1)
        let board = AssociationPairings(study, config, records)
        #expect(board.runs.flatMap(\.pairs).count == 3)
        let resolved = try NativeConversion.resolvedAssociations(study, config, records)
        let links = try FieldmapLinks(groups: resolved, images: Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.preview) }))
        #expect(try FieldmapLinks.strings("B0FieldIdentifier", in: links.generated[records[4].preview] ?? [:]).count == 1)
        study.autoAssociateBlips = false
        #expect(AssociationPairings(study, config, records).runs.flatMap(\.pairs).map(\.target) == [rows[0].id])
    }

    @Test("A saved undirected link follows later fieldmap classification in either direction")
    func laterAssignment() throws {
        var study = ReviewFixture.workspace()
        let a = ReviewFixture.series(3, "Rest BOLD"), b = ReviewFixture.series(4, "Rest BOLD")
        study.series = [a, b]
        study.autoAssociateBlips = false
        let config = ProtocolConfiguration()
        let initial = NativeRules.assess(study, config)
        let drop = try ReviewConnection([a.id], [b.id], in: study, records: initial)
        study.addReviewAssociations(try drop.associations(matchEchoes: true), config: config, records: initial)
        let pending = AssociationPairings(study, config, initial)
        #expect(pending.entries.first?.awaitingRoles == true)
        #expect(throws: (any Error).self) { try NativeConversion.resolvedAssociations(study, config, initial) }
        for source in [1, 0] {
            let target = 1 - source
            study.series[source].override = BIDSAssignment(datatype: "fmap", suffix: "epi", entities: ["dir": "PA"])
            study.series[target].override = nil
            let records = NativeRules.assess(study, config)
            let resolved = try NativeConversion.resolvedAssociations(study, config, records)
            #expect(resolved.first?.sourceIDs == [study.series[source].id])
            #expect(resolved.first?.targetIDs == [study.series[target].id])
        }
    }

    @Test("Breaking a target persists across reassessment and echo expansion; reconnect is explicit")
    func disconnectOne() throws {
        var study = ReviewFixture.echoStudy()
        let config = ProtocolConfiguration()
        let plan = NativeRules.assess(study, config)
        let source = study.series[4].id, target = study.series[0].id
        let connect = try ReviewConnection([source], [target], in: study, records: plan).associations(matchEchoes: true)
        study.addReviewAssociations(connect, config: config, records: plan)
        study.disconnectedPairs = [ScanPairKey([source], target)]
        study = try JSONDecoder().decode(ImportWorkspace.self, from: JSONEncoder().encode(study))
        let remaining = AssociationPairings(study, config, NativeRules.assess(study, config)).runs.flatMap(\.pairs)
        #expect(remaining.count == 2)
        #expect(!remaining.contains { $0.target == target })
        study.addReviewAssociations(connect, config: config, records: plan)
        #expect(AssociationPairings(study, config, plan).runs.flatMap(\.pairs).count == 3)
    }

    @Test("Disconnecting a shared estimate preserves an independent link from one of its sources")
    func disconnectSharedEstimate() {
        var study = ReviewFixture.echoStudy()
        study.autoAssociateBlips = false
        let config = ProtocolConfiguration()
        let a = study.series[4].id, b = study.series[5].id, target = study.series[0].id
        study.associations = [ScanAssociation(name: "Shared", sourceIDs: [a, b], targetIDs: [target]),
                              ScanAssociation(name: "Separate", sourceIDs: [a], targetIDs: [target])]
        study.disconnectedPairs = [ScanPairKey([a, b], target)]
        let remaining = AssociationPairings(study, config, NativeRules.assess(study, config)).runs.flatMap(\.pairs)
        #expect(remaining.count == 1 && remaining.first?.sources == [a])
        #expect(ScanPairKey([a, b], a) == ScanPairKey([b, a], b))
    }

    @Test("Whole-set drops follow the echo policy; an individual drop keeps its scope")
    func setDrops() throws {
        let study = ReviewFixture.echoStudy(), config = ProtocolConfiguration()
        let rows = study.series, records = NativeRules.assess(study, config)
        let connection = try ReviewConnection(rows.suffix(2).map(\.id), [rows[2].id, rows[3].id], in: study, records: records)
        #expect(connection.groupIssue != nil)
        #expect(try connection.associations(matchEchoes: true).map(\.targetIDs) == [[rows[2].id], [rows[3].id]])
        #expect(try connection.associations(matchEchoes: false).first?.targetIDs.count == 2)
        let single = try ReviewConnection([rows[5].id], [rows[2].id], in: study, records: records)
        #expect(try single.associations(matchEchoes: true).first?.sourceIDs == [rows[5].id])
    }
}
