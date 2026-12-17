//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation

@main struct ReviewGuidanceTests {
    static func main() throws {
        var rule = MappingRule(conditions: [MatchCondition(value: "fmri")], output: BIDSAssignment(datatype: "func", suffix: "bold"))
        precondition(ReviewGuidance.nextRuleField(rule, minimum: "") == "task")
        rule.output.entities["task"] = "rest"
        precondition(ReviewGuidance.nextRuleField(rule, minimum: "") == "applyRule", "An edited draft must guide to Apply, not back to an already completed field")
        rule.output = BIDSAssignment(datatype: "fmap", suffix: "")
        precondition(ReviewGuidance.nextRuleField(rule, minimum: "") == "suffix")
        rule.output = BIDSAssignment(datatype: "", suffix: "")
        precondition(ReviewGuidance.nextRuleField(rule, minimum: "") == "datatype")
        rule.output = BIDSAssignment(datatype: "anat", suffix: "T1w", entities: ["run": "zero"])
        precondition(ReviewGuidance.nextRuleField(rule, minimum: "") == "run")
        rule.output.entities = ["unsupported": "value"]
        precondition(ReviewGuidance.nextRuleField(rule, minimum: "") == "unsupported")
        rule.conditions[0].value = ""
        precondition(ReviewGuidance.nextRuleField(rule, minimum: "") == "condition-0")
        let series = DICOMSeries(id: "series", studyID: "study", number: "1", name: "fMRI", headers: ["ProtocolName": "scanner_protocol", "SeriesDescription": "REST_BOLD", "RepetitionTime": "500"], warnings: [], decision: "rule", reason: "", volumeEvidence: "Unknown")
        precondition(ReviewGuidance.headerValue("SeriesDescription", from: series) == "REST_BOLD")
        precondition(ReviewGuidance.headerValue("ProtocolName", from: series) == "scanner_protocol")
        precondition(ReviewGuidance.headerValue("EchoTime", from: series) == nil, "Missing headers must not reuse a previous match value")
        precondition(ReviewGuidance.headerMenuTitle("ProtocolName", from: series) == "ProtocolName — scanner_protocol")
        precondition(ReviewGuidance.headerMenuTitle("RepetitionTime", from: series) == "RepetitionTime — 500 ms")
        precondition(ReviewGuidance.headerMenuTitle("EchoTime", from: series) == "EchoTime — No value")
        precondition(ReviewGuidance.headerMenuTitle("EchoTime", from: nil) == "EchoTime")
        print("Passed review-field routing and selected-series header lookup checks.")
    }
}
