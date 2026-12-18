// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Testing

@Suite("Rule matching")
struct RuleMatchingTests {
    @Test("Equivalent rules and run preferences agree, conflicting suffixes require review")
    func overlappingRules() {
        let (workspace, original) = ReviewFixture.anatomicalStudy()
        var config = original
        var duplicate = config.rules[0]
        duplicate.id = "equivalent"
        config.rules.append(duplicate)
        let last = config.rules.count - 1
        #expect(NativeRules.assess(workspace, config)[0].status == "Included")
        config.rules[last].output.entities["run"] = "2"
        #expect(NativeRules.assess(workspace, config)[0].status == "Included")
        config.rules[last].output.suffix = "T2w"
        #expect(NativeRules.assess(workspace, config)[0].status == "Needs review")
        var overridden = workspace
        overridden.series[0].override = BIDSAssignment(datatype: "anat", suffix: "FLAIR")
        let selected = NativeRules.assess(overridden, config)[0]
        #expect(selected.status == "Included" && selected.output?.suffix == "FLAIR")
    }

    @Test("Matching defaults to AND and preserves OR across save and reload")
    func alternativeConditions() throws {
        let (workspace, _) = ReviewFixture.anatomicalStudy()
        var rule = MappingRule(conditions: [MatchCondition(value: "MPRAGE1"), MatchCondition(value: "MPRAGE2")])
        #expect(!workspace.series.contains { NativeRules.matches(rule, $0) })
        rule.matchAnyCondition = true
        let data = try JSONEncoder().encode(ProtocolConfiguration(rules: [rule]))
        let saved = try #require(NativeConfiguration.load(data).config?.rules.first)
        #expect(workspace.series.filter { NativeRules.matches(saved, $0) }.map(\.name) == ["MPRAGE1", "MPRAGE2"])
        rule.conditions[1] = MatchCondition(field: "ProtocolName", value: "SHARED_STUDY_PROTOCOL")
        #expect(NativeRules.matches(rule, workspace.series[2]))
    }

    @Test("Scanner descriptions suggest the expected datatype and suffix", arguments: [
        ("fMRI250v_AP2x4", "func", "bold"), ("MPRAGE240_15x15", "anat", "T1w"), ("T2_AX_ACPC", "anat", "T2w"),
        ("DTI64", "dwi", "dwi"), ("blip_PA", "fmap", "epi")
    ])
    func suggestedAssignment(name: String, datatype: String, suffix: String) {
        let guess = NativeRules.guess(ReviewFixture.series(1, name))
        #expect(guess?.output?.datatype == datatype)
        #expect(guess?.output?.suffix == suffix)
    }

    @Test("A broad T1 mapping includes a T2-named acquisition with an advisory")
    func broadMapping() {
        let (workspace, _) = ReviewFixture.anatomicalStudy()
        let config = ProtocolConfiguration(rules: [MappingRule(conditions: [
            MatchCondition(field: "ProtocolName", value: "SHARED_STUDY_PROTOCOL")
        ])])
        let record = NativeRules.assess(workspace, config)[2]
        #expect(record.status == "Included")
        #expect(record.output?.suffix == "T1w")
        #expect(record.reviewSteps?.contains { $0.id == "role-mismatch" && !$0.blocking } == true)
    }
}
