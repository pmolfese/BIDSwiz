//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Testing

@Suite("Review guidance")
struct ReviewGuidanceTests {
    @Test("Completing the task field guides a BOLD rule to Apply")
    func completedRule() {
        var rule = MappingRule(conditions: [MatchCondition(value: "fmri")], output: BIDSAssignment(datatype: "func", suffix: "bold"))
        #expect(ReviewGuidance.nextRuleField(rule, minimum: "") == "task")
        rule.output.entities["task"] = "rest"
        #expect(ReviewGuidance.nextRuleField(rule, minimum: "") == "applyRule", "An edited draft must guide to Apply, not back to an already completed field")
    }

    @Test("An incomplete rule guides the user to the field requiring attention")
    func incompleteRule() {
        var rule = MappingRule(conditions: [MatchCondition(value: "fmri")], output: BIDSAssignment(datatype: "fmap", suffix: ""))
        #expect(ReviewGuidance.nextRuleField(rule, minimum: "") == "suffix")
        rule.output = BIDSAssignment(datatype: "", suffix: "")
        #expect(ReviewGuidance.nextRuleField(rule, minimum: "") == "datatype")
        rule.output = BIDSAssignment(datatype: "anat", suffix: "T1w", entities: ["run": "zero"])
        #expect(ReviewGuidance.nextRuleField(rule, minimum: "") == "run")
        rule.output.entities = ["unsupported": "value"]
        #expect(ReviewGuidance.nextRuleField(rule, minimum: "") == "unsupported")
        rule.conditions[0].value = ""
        #expect(ReviewGuidance.nextRuleField(rule, minimum: "") == "condition-0")
    }

    @Test("Header values and menu titles follow the selected series")
    func selectedHeaders() {
        let series = DICOMSeries(id: "series", studyID: "study", number: "1", name: "fMRI", headers: ["ProtocolName": "scanner_protocol", "SeriesDescription": "REST_BOLD", "RepetitionTime": "500"], warnings: [], decision: "rule", reason: "", volumeEvidence: "Unknown")
        #expect(ReviewGuidance.headerValue("SeriesDescription", from: series) == "REST_BOLD")
        #expect(ReviewGuidance.headerValue("ProtocolName", from: series) == "scanner_protocol")
        #expect(ReviewGuidance.headerValue("EchoTime", from: series) == nil, "Missing headers must not reuse a previous match value")
        #expect(ReviewGuidance.headerMenuTitle("ProtocolName", from: series) == "ProtocolName — scanner_protocol")
        #expect(ReviewGuidance.headerMenuTitle("RepetitionTime", from: series) == "RepetitionTime — 500 ms")
        #expect(ReviewGuidance.headerMenuTitle("EchoTime", from: series) == "EchoTime — No value")
        #expect(ReviewGuidance.headerMenuTitle("EchoTime", from: nil) == "EchoTime")
    }
}
