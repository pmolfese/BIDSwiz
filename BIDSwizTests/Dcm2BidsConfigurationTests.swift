// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Testing

@Suite("dcm2bids configuration generation")
struct Dcm2BidsConfigurationTests {
    private func anatomicalRecipe() -> (ImportWorkspace, ProtocolConfiguration) {
        var (workspace, config) = ReviewFixture.anatomicalStudy()
        config.associationRules = [AssociationRecipe(name: "Synthetic recipe", sourceRuleIDs: ["1"], targetRuleIDs: ["3"])]
        return (workspace, config)
    }

    private let echoProtocol = ProtocolConfiguration(rules: [ReviewFixture.echoRule, ReviewFixture.blipRule])
    private var linkedStudy: ImportWorkspace {
        var study = ReviewFixture.echoStudy()
        study.series[1].decision = "rule"
        return study
    }

    @Test("Included rules get readable IDs and the saved association links its descriptions")
    func associationRecipe() throws {
        let (workspace, config) = anatomicalRecipe()
        let exported = try NativeDcm2BidsExport.make(config, workspace: workspace)
        #expect(!exported.case_sensitive)
        let rows = exported.descriptions
        #expect(rows.map(\.ruleID) == ["1", "2", "3", "4"])
        let ids = rows.compactMap { $0.id ?? $0.sourceID }
        #expect(ids.count == 4 && Set(ids).count == 4)
        let source = try #require(rows.first { $0.ruleID == "1" })
        let target = try #require(rows.first { $0.ruleID == "3" })
        #expect(source.id == nil && source.sourceID == "mprage1")
        #expect(target.sourceID == nil)
        let targetID = try #require(target.id)
        let identifier = try #require(source.sidecar_changes["B0FieldIdentifier"])
        #expect(source.sidecar_changes["IntendedFor"] == .array([.string(targetID)]))
        #expect(target.sidecar_changes["B0FieldSource"] == identifier)
    }

    @Test("ID collisions resolve consistently across rule order and preserve literal metadata")
    func normalizedIDs() throws {
        var (workspace, config) = anatomicalRecipe()
        config.rules[0].name = "Résumé scan"
        config.rules[1].name = "RESUME scan"
        config.rules[2].name = "Resume scan 2"
        config.rules[3].sidecarOverrides = ["Example": .array([.string("resume_scan")])]
        func ids(_ config: ProtocolConfiguration) throws -> [String: String] {
            let rows = try NativeDcm2BidsExport.make(config, workspace: workspace).descriptions
            var ids: [String: String] = [:]
            for row in rows {
                ids[row.ruleID] = row.id ?? row.sourceID
            }
            return ids
        }
        let names = try ids(config)
        config.rules.reverse()
        #expect(try ids(config) == names)
        #expect(Set(names.values).count == 4)
        #expect(!names.values.contains("resume_scan") && names.values.contains("resume_scan_2"))
    }

    @Test("Exact echo time keeps its precision and stale link overrides are omitted")
    func exactTiming() throws {
        var rule = MappingRule(conditions: [MatchCondition(field: "EchoTime", value: "0.03")])
        rule.sidecarOverrides = ["B0FieldIdentifier": .string("old"), "IntendedFor": .string("old")]
        let config = try NativeDcm2BidsExport.make(ProtocolConfiguration(rules: [rule]), workspace: ImportWorkspace())
        let row = try #require(config.descriptions.first)
        #expect(row.criteria["EchoTime"] == .object(["btwe": .array([.number(0.00003), .number(0.00003)])]))
        #expect(row.sidecar_changes.isEmpty)
    }

    @Test("Minimum volume requirements cannot be represented")
    func minimumVolumes() {
        var (workspace, config) = ReviewFixture.anatomicalStudy()
        config.rules[0].minimumVolumes = 20
        #expect(throws: (any Error).self) { try NativeDcm2BidsExport.make(config, workspace: workspace) }
    }

    @Test("A wildcard rule generates reusable descriptions for both echoes")
    func wildcardEchoes() throws {
        let config = ProtocolConfiguration(rules: [ReviewFixture.echoRule])
        let rows = try NativeDcm2BidsExport.make(config, workspace: ReviewFixture.echoStudy()).descriptions
        #expect(rows.count == 2)
        for row in rows {
            let echo = try #require(row.echo)
            #expect(Set(row.criteria.keys) == ["SeriesDescription", "EchoNumber"])
            let number = try #require(Double(echo))
            #expect(row.criteria["EchoNumber"] == .number(number))
            #expect(row.custom_entities == ["task-rest", "echo-" + echo])
        }
    }

    @Test("A blip glob retains only explicit fields and an observed echo number")
    func blipCriteria() throws {
        var study = linkedStudy
        study.series = [study.series[4]]
        study.series[0].headers.removeValue(forKey: "EchoNumbers")
        study.series[0].multiEchoIndex = nil
        var rule = ReviewFixture.blipRule
        rule.conditions = [MatchCondition(operation: "glob", value: "*rev blip")]
        rule.output.entities["dir"] = "blip"
        func description() throws -> NativeDcm2BidsExport.Description {
            let rows = try NativeDcm2BidsExport.make(ProtocolConfiguration(rules: [rule]), workspace: study).descriptions
            #expect(rows.count == 1)
            return try #require(rows.first)
        }
        let simple = try description()
        #expect(simple.criteria == ["SeriesDescription": .string("*rev blip")])
        #expect(simple.custom_entities == ["dir-blip"])
        var numbered = study
        numbered.series[0].multiEchoIndex = 2
        numbered.series[0].headers["EchoNumbers"] = "2"
        let rows = try NativeDcm2BidsExport.make(ProtocolConfiguration(rules: [rule]), workspace: numbered).descriptions
        #expect(rows.first?.criteria["EchoNumber"] == .number(2))
        rule.conditions.append(MatchCondition(field: "ProtocolName", value: "SHARED_STUDY_PROTOCOL"))
        #expect(try description().criteria["ProtocolName"] == .string("SHARED_STUDY_PROTOCOL"))
    }

    @Test("Filename-derived echoes use sidecar echo times as portable criteria")
    func inferredEchoes() throws {
        var study = linkedStudy
        for i in study.series.indices {
            study.series[i].echoNumberFromFilename = true
            study.series[i].headers["EchoTime"] = String((study.series[i].multiEchoIndex ?? 1) * 10)
        }
        let rows = try NativeDcm2BidsExport.make(echoProtocol, workspace: study).descriptions
        #expect(rows.count == 4)
        for row in rows { #expect(Set(row.criteria.keys) == ["SeriesDescription", "EchoTime"]) }
    }

    @Test("One-time filename edits leave the reusable naming rules intact")
    func filenameEdits() throws {
        var study = linkedStudy
        let original = try NativeDcm2BidsExport.make(echoProtocol, workspace: study)
        for i in study.series.indices where study.series[i].sourceSeriesID == "reverse" {
            study.series[i].filenameLabels = ["dir": "blip"]
        }
        let edited = try NativeDcm2BidsExport.make(echoProtocol, workspace: study)
        #expect(edited.descriptions.map(\.custom_entities) == original.descriptions.map(\.custom_entities))
    }

    @Test("Incomplete repeated echoes and indistinguishable linked repeats are rejected")
    func ambiguousRepeats() {
        var missing = linkedStudy
        missing.series.removeAll { $0.sourceSeriesID == "repeat" && $0.multiEchoIndex == 2 }
        #expect(throws: (any Error).self) { try NativeDcm2BidsExport.make(echoProtocol, workspace: missing) }
        #expect(throws: (any Error).self) { try NativeDcm2BidsExport.make(echoProtocol, workspace: ReviewFixture.echoStudy()) }
    }

    @Test("Each reverse echo links only its matching target and uses the renamed fieldmap rule")
    func perEchoLinks() throws {
        let rows = try NativeDcm2BidsExport.make(echoProtocol, workspace: linkedStudy).descriptions
        #expect(rows.count == 4)
        for echo in ["1", "2"] {
            let source = try #require(rows.first { $0.datatype == "fmap" && $0.echo == echo })
            let target = try #require(rows.first { $0.datatype == "func" && $0.echo == echo })
            let id = try #require(target.id)
            let identifier = JSONValue.array([.string("rest_blip_echo" + echo)])
            #expect(source.sidecar_changes["IntendedFor"] == .array([.string(id)]))
            #expect(source.sourceID == "original_blip_echo" + echo)
            #expect(source.sidecar_changes["B0FieldIdentifier"] == identifier)
            #expect(target.sidecar_changes["B0FieldSource"] == identifier)
        }
    }

    @Test("A shared estimate uses one fieldmap identifier for all echoes")
    func sharedEstimate() throws {
        var config = echoProtocol
        config.matchBlipEchoes = false
        let rows = try NativeDcm2BidsExport.make(config, workspace: linkedStudy).descriptions
        try #require(!rows.isEmpty)
        for row in rows {
            let key = row.datatype == "fmap" ? "B0FieldIdentifier" : "B0FieldSource"
            #expect(row.sidecar_changes[key] == .array([.string("rest_blip")]))
        }
    }

    @Test("Fieldmap identifiers stay distinct from colliding description IDs")
    func fieldmapIDCollision() throws {
        var config = echoProtocol
        config.rules[0].name = "Rest Blip"
        let rows = try NativeDcm2BidsExport.make(config, workspace: linkedStudy).descriptions
        #expect(rows.count == 4)
        for row in rows {
            let echo = try #require(row.echo)
            let base = "rest_blip_echo" + echo
            let key = row.datatype == "fmap" ? "B0FieldIdentifier" : "B0FieldSource"
            #expect(row.sidecar_changes[key] == .array([.string(base + "_2")]))
            if row.datatype != "fmap" { #expect(row.id == base) }
        }
    }

    @Test("Dismissing one automatic pair preserves the other, and disabling blips removes both")
    func automaticBlipSettings() throws {
        var study = linkedStudy
        study.dismissedAutomaticAssociationIDs = ["auto/reverse/echo-2"]
        let dismissed = try NativeDcm2BidsExport.make(echoProtocol, workspace: study).descriptions
        #expect(dismissed.filter { $0.echo == "2" }.allSatisfy { $0.id != nil && $0.sidecar_changes["IntendedFor"] == nil })
        #expect(dismissed.contains { $0.echo == "1" && $0.sidecar_changes["IntendedFor"] != nil })
        study.dismissedAutomaticAssociationIDs = nil
        study.autoAssociateBlips = false
        let disabled = try NativeDcm2BidsExport.make(echoProtocol, workspace: study).descriptions
        for row in disabled {
            #expect(row.sidecar_changes["B0FieldSource"] == nil && row.sidecar_changes["B0FieldIdentifier"] == nil)
        }
    }
}
