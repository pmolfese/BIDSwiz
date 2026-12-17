//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation

/// Pure field routing shared by rule and one-series assignment editors.
enum ReviewGuidance {
    static let entities = ["task", "acq", "dir", "run", "echo", "part", "rec", "ce"]
    static let suffixes = ["anat": ["T1w", "T2w", "T2starw", "FLAIR", "PDw"], "func": ["bold", "sbref"], "dwi": ["dwi", "sbref"], "fmap": ["epi", "phasediff", "phase1", "phase2", "magnitude1", "magnitude2", "magnitude", "fieldmap"]]
    static func firstMissingField(_ output: BIDSAssignment, allowAutomatic: Bool = false) -> String? {
        guard let allowed = suffixes[output.datatype] else { return "datatype" }
        guard allowed.contains(output.suffix) else { return "suffix" }
        if output.datatype == "fmap", output.suffix == "epi", (output.entities["dir"] ?? "").isEmpty { return "dir" }
        if output.datatype == "func", (output.entities["task"] ?? "").isEmpty { return "task" }
        for key in entities + output.entities.keys.filter({ !entities.contains($0) }).sorted() {
            guard let value = output.entities[key] else { continue }
            if allowAutomatic && value == "*" && entities.contains(key) { continue }
            if !entities.contains(key) || value.range(of: "^[A-Za-z0-9]+$", options: .regularExpression) == nil { return key }
            if ["run", "echo"].contains(key), value.range(of: "^[0-9]+$", options: .regularExpression) == nil || (Int(value) ?? 0) < 1 { return key }
            if key == "part", !["mag", "phase", "real", "imag"].contains(value) { return key }
        }
        return nil
    }
    static func nextRuleField(_ rule: MappingRule, minimum: String) -> String {
        if let index = rule.conditions.firstIndex(where: { $0.field.isEmpty || $0.value.isEmpty }) { return "condition-\(index)" }
        if rule.conditions.isEmpty { return "addCondition" }
        if rule.action == "include", let field = firstMissingField(rule.output, allowAutomatic: true) { return field }
        if rule.action == "include", !minimum.isEmpty && (Int(minimum) ?? 0) < 1 { return "minimum" }
        if !rule.blockedReasons.isEmpty { return "migration" }
        return "applyRule"
    }
    static func headerValue(_ field: String, from series: DICOMSeries?) -> String? {
        series?.headers[field]
    }

    static func headerMenuTitle(_ field: String, from series: DICOMSeries?) -> String {
        guard let series else { return field }
        guard let value = headerValue(field, from: series), !value.isEmpty else { return "\(field) — No value" }
        let unit = ["EchoTime", "RepetitionTime"].contains(field) ? " ms" : ""
        return "\(field) — \(value)\(unit)"
    }
}
