//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation
import Darwin

enum NativeRules {
    static let entityOrder = ["task", "acq", "ce", "rec", "dir", "run", "echo", "part"]
    static func has(_ pattern: String, _ text: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
    static func captures(_ pattern: String, _ text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: $0.numberOfRanges > 1 ? 1 : 0), in: text).map { String(text[$0]) }
        }
    }
    static func label(_ value: String) -> Bool { has("^[A-Za-z0-9]+$", value) }
    static func guess(_ series: DICOMSeries) -> AssignmentSuggestion? {
        let raw = (series.headers["ProtocolName"] ?? "") + " " + (series.headers["SeriesDescription"] ?? series.name)
        let text = raw.lowercased().replacingOccurrences(of: "[^a-z0-9*]+", with: " ", options: .regularExpression)
        var entities: [String: String] = [:], notes: [String] = []
        let directions = Set(captures("\\b(ap|pa|lr|rl|si|is)(?=\\b|[0-9])", text))
        if directions.count == 1 {
            entities["dir"] = directions.first!.uppercased()
            notes.append("dir is a filename label only; PhaseEncodingDirection must come from verified metadata.")
        }
        let fieldmap = has("\\b(fmap|fieldmap|field map|field mapping|blips?|topup|pepolar)\\b", text)
        let reverseEPI = !directions.isEmpty && has("\\b(se epi|spin echo|ep2d se)\\b", text)
        var type = "", suffix = "", reason = ""
        if fieldmap || reverseEPI {
            type = "fmap"; reason = "Fieldmap, blip, TOPUP, or spin-echo EPI naming"
            if has("\\b(phasediff|phase diff|phase difference)\\b", text) { suffix = "phasediff" }
            else if let match = captures("\\b(phase[12]|magnitude[12]?)\\b", text).first { suffix = match }
            else if reverseEPI || has("\\b(blips?|topup|pepolar|epi)\\b", text) { suffix = "epi" }
            else { notes.append("Choose the fieldmap subtype; a generic GRE/fieldmap label does not establish it.") }
            notes.append("Review source/target associations and required fieldmap metadata.")
        } else if has("\\b(dwi|dti|diff|diffusion)(?=\\b|[0-9])", text) {
            if has("\\b(adc|fa|trace|tracew|tensor)\\b", text) || (series.headers["ImageType"] ?? "").contains("DERIVED") {
                return AssignmentSuggestion(summary: "Derived diffusion image — review for exclusion", reason: "Diffusion naming with derived-image evidence.", notes: ["Inspect the image type before excluding vendor-derived maps from raw BIDS."], recommendedAction: "exclude")
            }
            type = "dwi"; suffix = text.contains("sbref") ? "sbref" : "dwi"; reason = "DWI / DTI / diffusion naming"
        } else if has("\\b(bold|fmri|rest|resting|t2starw?)(?=\\b|[0-9])|\\bt2\\*|\\bt2 star\\b", text) {
            type = "func"; suffix = text.contains("sbref") ? "sbref" : "bold"; reason = "BOLD / fMRI / resting-state or T2* naming"
            if let task = captures("\\btask[ _-]+([A-Za-z0-9]+)", raw).first { entities["task"] = task }
            else if has("\\b(rest|resting)\\b", text) { entities["task"] = "rest" }
            else { notes.append("Set a task label before including this functional scan.") }
            if has("t2star|t2\\*|t2 star", text) { notes.append("T2* contrast alone does not establish fMRI. Confirm BOLD, or choose anatomical T2starw manually.") }
        } else if has("\\bflair\\b", text) { type = "anat"; suffix = "FLAIR"; reason = "FLAIR naming" }
        else if has("\\bt2w?\\b", text) { type = "anat"; suffix = "T2w"; reason = "T2 / T2w naming" }
        else if has("mprage|spgr|\\bt1w?\\b", text) { type = "anat"; suffix = "T1w"; reason = "MPRAGE / SPGR / T1 / T1w naming" }
        guard !type.isEmpty else { return nil }
        return AssignmentSuggestion(summary: type + "/" + (suffix.isEmpty ? "choose subtype" : suffix), reason: reason + " in ProtocolName or SeriesDescription: " + raw.trimmingCharacters(in: .whitespaces), notes: notes, output: BIDSAssignment(datatype: type, suffix: suffix, entities: entities))
    }
    static func matches(_ condition: MatchCondition, _ series: DICOMSeries) -> Bool {
        guard var actual = series.headers[condition.field] else { return false }
        var expected = condition.value
        if !condition.caseSensitive { actual = actual.lowercased(); expected = expected.lowercased() }
        switch condition.operation {
        case "equals": return actual == expected
        case "contains": return actual.contains(expected)
        case "glob": return fnmatch(expected, actual, FNM_NOESCAPE) == 0
        default: return false
        }
    }
    static func matches(_ rule: MappingRule, _ series: DICOMSeries) -> Bool {
        !rule.conditions.isEmpty && rule.conditions.allSatisfy { matches($0, series) }
    }
    static func equivalent(_ a: MappingRule, _ b: MappingRule) -> Bool {
        var first = a.output, second = b.output
        first.entities.removeValue(forKey: "run")
        second.entities.removeValue(forKey: "run")
        return a.action == b.action && first == second && a.minimumVolumes == b.minimumVolumes && a.sidecarOverrides == b.sidecarOverrides
    }
    static func step(_ id: String, _ title: String, _ instruction: String, _ target: String, _ action: String, blocking: Bool = true) -> ReviewStep {
        ReviewStep(id: id, title: title, instruction: instruction, target: target, action: action, blocking: blocking)
    }
    static func problems(_ output: BIDSAssignment) -> [ReviewStep] {
        var result: [ReviewStep] = []
        if !(ReviewGuidance.suffixes[output.datatype] ?? []).contains(output.suffix) {
            let target = ReviewGuidance.suffixes[output.datatype] == nil ? "datatype" : "suffix"
            result.append(step("mapping-type", "Choose a supported datatype and suffix.", "Choose the scan type and suffix in the assignment, then apply the rule.", target, "Choose " + target))
        }
        for key in output.entities.keys.sorted() {
            let value = output.entities[key]!
            if !entityOrder.contains(key) || !label(value) {
                result.append(step("entity-" + key, "Invalid entity \(key): labels must be alphanumeric.", "Use letters and numbers only, or remove this unsupported entity. Then apply the assignment.", key, "Edit " + key))
            } else if ["run", "echo"].contains(key) && (!has("^[0-9]+$", value) || (Int(value) ?? 0) < 1 || (Int(value) ?? Int.max) == Int.max) {
                result.append(step("entity-" + key, "\(key) must be a positive integer.", "Enter a positive integer, then apply the assignment.", key, "Edit " + key))
            } else if key == "part" && !["mag", "phase", "real", "imag"].contains(value) {
                result.append(step("entity-part", "part must be mag, phase, real, or imag.", "Correct part, then apply the assignment.", key, "Edit part"))
            }
        }
        if output.datatype == "func" && (output.entities["task"] ?? "").isEmpty {
            result.append(step("missing-task", "Functional scans require a task label.", "Enter a task label such as rest or nback, then click Apply rule. Include records your decision but cannot supply this label.", "task", "Enter task label"))
        }
        return result
    }
    static func stem(_ study: StudyAssignment, _ output: BIDSAssignment) -> String {
        var name = "sub-" + study.participant, folder = name
        if !study.session.isEmpty { folder += "/ses-" + study.session; name += "_ses-" + study.session }
        for entity in entityOrder { if let value = output.entities[entity], !value.isEmpty { name += "_\(entity)-\(value)" } }
        return folder + "/" + output.datatype + "/" + name + "_" + output.suffix
    }
    static func assess(_ workspace: ImportWorkspace, _ config: ProtocolConfiguration) -> [SeriesAssessment] {
        let studies = Dictionary(uniqueKeysWithValues: workspace.studies.map { ($0.id, $0) })
        var records: [SeriesAssessment] = []
        for series in workspace.series {
            let rules = config.rules.filter { $0.blockedReasons.isEmpty && matches($0, series) }
            let conflict = rules.count > 1 && !rules.dropFirst().allSatisfy { equivalent(rules[0], $0) }
            let rule = conflict ? nil : rules.first
            var record = SeriesAssessment(id: series.id, status: "Needs review", issues: [], matchedRuleIDs: rules.map(\.id), preview: "", ruleID: rule?.id, ruleName: rule?.name, output: series.override ?? rule?.output, reviewSteps: [])
            var steps: [ReviewStep] = []
            if conflict {
                steps.append(step("conflicting-rules", "Matching rules assign different outcomes.", "Edit the criteria so these rules no longer conflict: " + rules.map(\.name).joined(separator: ", ") + ". Run numbering resolves repeated scans, but cannot choose a datatype or rule for you.", "rules", "Review matching rules"))
            } else if let rule {
                record.status = rule.action == "exclude" ? "Excluded" : "Included"
                if let minimum = rule.minimumVolumes, (series.volumeCount ?? -1) < minimum {
                    steps.append(step("volume-evidence", series.volumeCount.map { "Below configured minimum: \($0) estimated volumes; expected ≥ \(minimum)." } ?? "Volume count unknown; rule expects ≥ \(minimum).", "Inspect the header evidence, then Include if suitable or Exclude. Adjust Minimum volumes if the protocol expectation is wrong.", "evidence", "Inspect header evidence", blocking: series.decision != "include"))
                }
                if !series.warnings.isEmpty {
                    steps.append(step("header-warning", "The DICOM headers need inspection.", series.warnings.joined(separator: "\n") + "\nInspect, then Include if suitable or Exclude.", "evidence", "Inspect header evidence", blocking: series.decision != "include"))
                }
                if series.override == nil, rule.action == "include", let suggestion = series.suggestion?.output, !suggestion.suffix.isEmpty,
                   (suggestion.datatype != rule.output.datatype || suggestion.suffix != rule.output.suffix) {
                    steps.append(step("role-mismatch", "Header naming suggests \(suggestion.datatype)/\(suggestion.suffix), but the rule assigns \(rule.output.datatype)/\(rule.output.suffix).", "Check this rule's header criteria and assignment. A ProtocolName shared across the study can match unrelated scans; use SeriesDescription to distinguish them. Include acknowledges the current assignment if it is intentional.", "rules", "Review rule assignment", blocking: series.decision != "include"))
                }
            } else if record.output == nil {
                let blocked = config.rules.contains { !$0.blockedReasons.isEmpty && matches($0, series) }
                steps.append(step(blocked ? "blocked-rule" : "missing-rule", blocked ? "An imported rule needs repair." : "This series does not have a BIDS assignment yet.", blocked ? "Open Configuration Settings, repair the disabled rule and acknowledge the migration notes." : "Complete the proposed rule below and click Apply rule. Include marks the acquisition; applying a rule supplies its BIDS name.", blocked ? "rules" : "next", blocked ? "Repair imported rules" : "Complete assignment"))
            }
            if series.decision == "include", record.output != nil, !conflict { record.status = "Included" }
            if record.status == "Excluded" && series.decision != "include" { steps = [] }
            else if let output = record.output { steps += problems(output) }
            if steps.contains(where: \.blocking) { record.status = "Needs review" }
            if series.decision == "exclude" { record.status = "Excluded" }
            if record.status == "Excluded" { steps = [] }
            record.reviewSteps = steps; record.issues = steps.map(\.title)
            if let output = record.output, problems(output).isEmpty, let study = studies[series.studyID], label(study.participant), study.session.isEmpty || label(study.session) {
                record.preview = stem(study, output) + ".nii.gz"
            }
            records.append(record)
        }
        allocateRuns(&records, workspace: workspace)
        return records
    }
    /// Reserve explicit run preferences, then allocate unused numbers in series
    /// order. Existing NIfTI, sidecar, and gradient files all reserve their run.
    static func allocateRuns(_ records: inout [SeriesAssessment], workspace: ImportWorkspace) {
        let byID = Dictionary(uniqueKeysWithValues: workspace.series.map { ($0.id, $0) })
        let studies = Dictionary(uniqueKeysWithValues: workspace.studies.map { ($0.id, $0) })
        var groups: [String: [Int]] = [:]
        for i in records.indices where records[i].status == "Included" && !records[i].preview.isEmpty {
            guard var output = records[i].output, let series = byID[records[i].id], let study = studies[series.studyID] else { continue }
            output.entities.removeValue(forKey: "run")
            groups[stem(study, output), default: []].append(i)
        }
        let root = URL(fileURLWithPath: NSString(string: workspace.outputDirectory).expandingTildeInPath)
        for (base, indices) in groups {
            let ordered = indices.sorted {
                let a = byID[records[$0].id]!, b = byID[records[$1].id]!
                return (Int(a.number) ?? 0, a.id) < (Int(b.number) ?? 0, b.id)
            }
            let location = root.appendingPathComponent(base)
            var used: Set<Int> = [], existing = false
            if !workspace.outputDirectory.isEmpty {
                for name in (try? FileManager.default.contentsOfDirectory(atPath: location.deletingLastPathComponent().path)) ?? [] {
                    guard let ext = [".nii.gz", ".nii", ".json", ".bval", ".bvec"].first(where: name.hasSuffix) else { continue }
                    let fileStem = String(name.dropLast(ext.count))
                    let noRun = fileStem.replacingOccurrences(of: "_run-[0-9]+(?=_)", with: "", options: .regularExpression)
                    guard noRun == location.lastPathComponent else { continue }
                    existing = true
                    if let value = captures("_run-([0-9]+)(?=_)", fileStem).first.flatMap(Int.init) { used.insert(value) }
                    else { used.insert(1) } // Reserve the unnumbered acquisition as the first run.
                }
            }
            let preferred = Set(ordered.compactMap { records[$0].output?.entities["run"].flatMap(Int.init) })
            guard ordered.count > 1 || existing || !preferred.isEmpty else { continue }
            for index in ordered {
                var output = records[index].output!
                let requested = output.entities["run"].flatMap(Int.init)
                var run = requested ?? 1
                if used.contains(run) || requested == nil && preferred.contains(run) {
                    run = requested.map { $0 < Int.max - 1 ? $0 + 1 : 1 } ?? 1
                    while used.contains(run) || preferred.contains(run) { run = run < Int.max - 1 ? run + 1 : 1 }
                }
                used.insert(run)
                output.entities["run"] = String(format: "%02ld", run)
                records[index].output = output
                let series = byID[records[index].id]!, study = studies[series.studyID]!
                records[index].preview = stem(study, output) + ".nii.gz"
                records[index].issues.append("Assigned run-\(output.entities["run"]!) automatically; existing files are preserved.")
            }
        }
    }
}
