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
    static func validFilenameLabel(_ value: String, for key: String) -> Bool {
        if key == "run" { return value.utf8.allSatisfy { (48...57).contains($0) } && (Int(value) ?? 0) > 0 }
        return label(value) && (key != "part" || ["mag", "phase", "real", "imag"].contains(value))
    }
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
            type = "dwi"
            let gradientReference = diffusionBand(series) == "singleband" && series.reviewedGradients != .absent
            let reference = has(#"\b(sb[- ]?ref|single[- ]?band (ref|reference))\b"#, text)
            suffix = reference && !gradientReference ? "sbref" : "dwi"
            reason = gradientReference ? "Single-band diffusion acquisition with gradient files" : "DWI / DTI / diffusion naming"
            if gradientReference { entities["acq"] = "singleband" }
        } else if has("\\b(bold|fmrif?|rest|resting|t2starw?)(?=\\b|[0-9])|\\bt2\\*|\\bt2 star\\b", text) {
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
    private static func diffusionBand(_ series: DICOMSeries) -> String? {
        let text = [series.name, series.headers["SeriesDescription"], series.headers["ProtocolName"]].compactMap { $0 }
            .joined(separator: " ").replacingOccurrences(of: "_", with: " ")
        if has(#"\b(sbref|sb[- ]?ref|single[- ]?band)\b"#, text) { return "singleband" }
        if (Double(series.headers["MultibandAccelerationFactor"] ?? "") ?? 0) > 1 ||
            has(#"\b(multi[- ]?band|mb(?:[2-9]|[1-9][0-9]+)?(?:s[0-9]+)?)\b"#, text) { return "multiband" }
        return nil
    }

    // Resolve labels before allocating runs. Explicit study labels take precedence.
    private static func distinguishDiffusionBands(_ records: inout [SeriesAssessment], series: [DICOMSeries]) {
        let indices = records.indices.filter { records[$0].status != "Excluded" && records[$0].output?.datatype == "dwi" && records[$0].output?.suffix == "dwi" }
        for group in Dictionary(grouping: indices, by: { series[$0].studyID }).values {
            let singles = group.filter { diffusionBand(series[$0]) == "singleband" && series[$0].reviewedGradients != .absent }
            guard !singles.isEmpty else { continue }
            let multis = group.filter { diffusionBand(series[$0]) == "multiband" }
            for i in singles where records[i].output?.entities["acq"] == nil { records[i].output?.entities["acq"] = "singleband" }
            for i in multis where records[i].output?.entities["acq"] == nil { records[i].output?.entities["acq"] = "multiband" }
            let shared = Set(singles.compactMap { records[$0].output?.entities["acq"] }).intersection(multis.compactMap { records[$0].output?.entities["acq"] })
            for i in singles + multis where shared.contains(records[i].output?.entities["acq"] ?? "") {
                let issue = step("gradient-acq", "Single-band and multiband DWI use the same acquisition label.",
                                 "Use distinct acq labels for the two diffusion acquisitions.", "acq", "Edit acquisition label")
                records[i].reviewSteps?.append(issue)
                records[i].issues.append(issue.title)
                records[i].status = "Needs review"
            }
        }
    }

    static func identifyEchoes(_ series: inout [DICOMSeries]) {
        let families = Dictionary(grouping: series.indices, by: { series[$0].acquisitionID })
        for family in families.values {
            let echoes = Set(family.compactMap { series[$0].headers["EchoNumbers"].flatMap(Int.init) })
            let times = family.compactMap { series[$0].headers["EchoTime"].flatMap(Double.init) }
            let sortedTimes = Set(times).sorted()
            let inferFromTime = echoes.isEmpty && times.count == family.count && sortedTimes.count > 1
            for index in family {
                if inferFromTime, let time = series[index].headers["EchoTime"].flatMap(Double.init),
                   let rank = sortedTimes.firstIndex(of: time) {
                    series[index].multiEchoIndex = rank + 1
                } else if let echo = series[index].headers["EchoNumbers"].flatMap(Int.init), echo > 0,
                   echoes.count > 1 || echo > 1 || series[index].multiEchoIndex != nil {
                    series[index].multiEchoIndex = echo
                }
            }
        }
    }

    static func entityValues(_ series: DICOMSeries) -> [String: String] {
        let description = [series.headers["SeriesDescription"] ?? series.name, series.headers["ProtocolName"] ?? ""].joined(separator: " ")
        var values = series.suggestion?.output?.entities ?? [:]
        for key in entityOrder {
            let labels = Set(captures("(?:^|[^a-zA-Z0-9])" + key + "-([a-zA-Z0-9]+)(?=$|[^a-zA-Z0-9])", description))
            if labels.count == 1 { values[key] = labels.first }
        }
        if let task = series.headers["TaskName"], label(task) { values["task"] = task }
        if let agent = series.headers["ContrastBolusAgent"], label(agent) { values["ce"] = agent }
        if let echo = series.echoIndex { values["echo"] = String(echo) }
        if values["dir"] == nil, let pe = series.headers["PhaseEncodingDirection"], ["i","i-","j","j-","k","k-"].contains(pe) {
            values["dir"] = pe.replacingOccurrences(of: "-", with: "neg")
        }
        let parts = ["M": "mag", "MAGNITUDE": "mag", "P": "phase", "PHASE": "phase", "R": "real", "REAL": "real", "I": "imag", "IMAGINARY": "imag"]
        let components = (series.headers["ComplexImageComponent"] ?? series.headers["ImageType"] ?? "").uppercased().components(separatedBy: "\\")
        let detected = Set(components.compactMap { parts[$0] })
        if detected.count == 1, values["part"] == nil { values["part"] = detected.first }
        return values
    }

    static func automaticAssignment(_ series: DICOMSeries) -> BIDSAssignment {
        var output = series.suggestion?.output ?? BIDSAssignment(datatype: "", suffix: "")
        // Keep optional direction and component labels contextual across the included scans.
        output.entities.removeValue(forKey: "dir")
        for key in entityOrder where key != "part" && key != "dir" && output.entities[key] == nil {
            output.entities[key] = "*"
        }
        if output.datatype == "fmap", output.suffix == "epi" { output.entities["dir"] = "*" }
        return output
    }

    static func resolve(_ template: BIDSAssignment, for series: DICOMSeries, schema: NativeFilenameSchema?) -> BIDSAssignment {
        resolve(template, for: series, values: entityValues(series), schema: schema)
    }

    private static func resolve(_ template: BIDSAssignment, for series: DICOMSeries, values: [String: String], schema: NativeFilenameSchema?) -> BIDSAssignment {
        var output = template
        let rule = schema?.rule(for: output)
        for (key, value) in template.entities where value == "*" && entityOrder.contains(key) {
            // EPI field maps and diffusion scans encode echo in the acquisition label.
            let emittedKey = key == "echo" && output.encodesEchoInAcquisition ? "acq" : key
            output.entities[key] = rule?.entities[emittedKey] != nil ? values[key] : nil
        }
        if output.datatype == "fmap", output.suffix == "epi", output.entities["dir"] == nil {
            output.entities["dir"] = values["dir"]
        }
        if output.datatype != "fmap" || output.suffix == "epi",
           output.entities["part"] == nil, let component = values["part"], ["phase", "real", "imag"].contains(component) {
            output.entities["part"] = component
        }
        if !GREFieldmaps.matches(output), output.entities["echo"] == nil, let echo = series.echoIndex { output.entities["echo"] = String(echo) }
        return output
    }

    static func matches(_ condition: MatchCondition, _ series: DICOMSeries) -> Bool {
        guard !condition.value.isEmpty, var actual = series.headers[condition.field] else { return false }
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
        if rule.matchAnyCondition == true { return rule.conditions.contains { matches($0, series) } }
        return !rule.conditions.isEmpty && rule.conditions.allSatisfy { matches($0, series) }
    }
    static func equivalent(_ a: MappingRule, _ b: MappingRule) -> Bool {
        var first = a.output, second = b.output
        first.entities.removeValue(forKey: "run")
        second.entities.removeValue(forKey: "run")
        return a.action == b.action && first == second && a.minimumVolumes == b.minimumVolumes && a.sidecarOverrides == b.sidecarOverrides && (a.sparseBOLD == true) == (b.sparseBOLD == true)
    }
    static func step(_ id: String, _ title: String, _ instruction: String, _ target: String, _ action: String, blocking: Bool = true) -> ReviewStep {
        ReviewStep(id: id, title: title, instruction: instruction, target: target, action: action, blocking: blocking)
    }
    static func problems(_ output: BIDSAssignment, schema: NativeFilenameSchema?) -> [ReviewStep] {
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
        if output.datatype == "fmap", output.suffix == "epi", output.entities["dir"] == nil {
            result.append(step("missing-dir", "An EPI fieldmap needs a direction label.", "Use the verified phase-encoding direction or enter the protocol’s direction label.", "dir", "Enter direction"))
        }
        if output.datatype == "func" && (output.entities["task"] ?? "").isEmpty {
            result.append(step("missing-task", "Functional scans require a task label.", "Enter a task label such as rest or nback, then press Return to apply the rule.", "task", "Enter task label"))
        }
        if let schema, let rule = schema.rule(for: output) {
            for key in filenameEntities(output).keys.sorted() where entityOrder.contains(key) && rule.entities[key] == nil {
                result.append(step("schema-" + key, "BIDS does not allow \(key) on \(output.datatype)/\(output.suffix).",
                                   "Remove this entity from the assignment.", key, "Edit " + key))
            }
        } else if schema == nil {
            result.append(step("schema-unavailable", "The bundled BIDS filename schema could not be loaded.",
                               "Reopen BIDSwiz from the complete app bundle.", "evidence", "Inspect assignment"))
        } else if (ReviewGuidance.suffixes[output.datatype] ?? []).contains(output.suffix) {
            result.append(step("schema-suffix", "This BIDS version has no matching filename rule.", "Choose a supported suffix.", "suffix", "Edit suffix"))
        }
        return result
    }
    static func filenameEntities(_ output: BIDSAssignment) -> [String: String] {
        var entities = output.entities
        if output.encodesEchoInAcquisition, let echo = entities.removeValue(forKey: "echo") {
            entities["acq"] = (entities["acq"].map { $0 + "Echo" } ?? "echo") + echo
        }
        return entities
    }
    static func stem(_ study: StudyAssignment, _ output: BIDSAssignment, order: [String]) -> String {
        var name = "sub-" + study.participant, folder = name
        if !study.session.isEmpty { folder += "/ses-" + study.session; name += "_ses-" + study.session }
        let entities = filenameEntities(output)
        for entity in order { if let value = entities[entity], !value.isEmpty { name += "_\(entity)-\(value)" } }
        return folder + "/" + output.datatype + "/" + name + "_" + output.suffix
    }
    static func assess(_ workspace: ImportWorkspace, _ config: ProtocolConfiguration, checkImageMetadata: Bool = true) -> [SeriesAssessment] {
        let studies = Dictionary(uniqueKeysWithValues: workspace.studies.map { ($0.id, $0) })
        var records: [SeriesAssessment] = []
        let schema = workspace.filenameSchema
        let values = workspace.series.map(entityValues)
        for (index, series) in workspace.series.enumerated() {
            let rules = config.rules.filter { $0.blockedReasons.isEmpty && matches($0, series) }
            let conflict = rules.count > 1 && !rules.dropFirst().allSatisfy { equivalent(rules[0], $0) }
            let rule = conflict ? nil : rules.first
            let blocked = config.rules.contains { !$0.blockedReasons.isEmpty && matches($0, series) }
            let suggestion = series.suggestion?.output == nil ? nil : automaticAssignment(series)
            var template = series.override ?? rule?.output ?? (blocked || conflict ? nil : suggestion)
            if let labels = series.filenameLabels {
                template?.entities.merge(labels) { _, selected in selected }
            }
            var record = SeriesAssessment(id: series.id, status: "Needs review", issues: [], matchedRuleIDs: rules.map(\.id), preview: "", ruleID: rule?.id, ruleName: rule?.name, output: template.map { resolve($0, for: series, values: values[index], schema: schema) }, reviewSteps: [])
            var steps: [ReviewStep] = []
            if conflict && series.override == nil {
                steps.append(step("conflicting-rules", "Matching rules assign different outcomes.", "Edit the criteria so these rules no longer conflict: " + rules.map(\.name).joined(separator: ", ") + ". Run numbering resolves repeated scans, but cannot choose a datatype or rule for you.", "rules", "Review matching rules"))
            } else if let rule {
                record.status = rule.action == "exclude" ? "Excluded" : "Included"
                if let minimum = rule.minimumVolumes, (series.volumeCount ?? -1) < minimum {
                    steps.append(step("volume-evidence", series.volumeCount.map { "Below configured minimum: \($0) volumes; expected ≥ \(minimum)." } ?? "Volume count unknown; rule expects ≥ \(minimum).", "Inspect the header evidence, then Include if suitable or Exclude. Adjust Minimum volumes if the protocol expectation is wrong.", "evidence", "Inspect header evidence", blocking: series.decision != "include"))
                }
                if !series.warnings.isEmpty {
                    steps.append(step("header-warning", "The DICOM headers need inspection.", series.warnings.joined(separator: "\n") + "\nInspect, then Include if suitable or Exclude.", "evidence", "Inspect header evidence", blocking: series.decision != "include"))
                }
                if series.override == nil, rule.action == "include", let suggestion = series.suggestion?.output, !suggestion.suffix.isEmpty,
                   (suggestion.datatype != rule.output.datatype || suggestion.suffix != rule.output.suffix) {
                    steps.append(step("role-mismatch", "Header naming suggests \(suggestion.datatype)/\(suggestion.suffix), but the rule assigns \(rule.output.datatype)/\(rule.output.suffix).", "The matched rule determines the output. You can edit its assignment in Name files.", "datatype", "View rule assignment", blocking: false))
                }
            } else if record.output == nil {
                steps.append(step(blocked ? "blocked-rule" : "missing-rule", blocked ? "An imported rule needs repair." : "This series does not have a BIDS assignment yet.", blocked ? "Open Configuration Settings, repair the disabled rule and acknowledge the migration notes." : "Choose the datatype and suffix below, then press Return to apply the rule.", blocked ? "rules" : "next", blocked ? "Repair imported rules" : "Complete assignment"))
            }
            if rule == nil, series.override != nil || (!conflict && !blocked), record.output != nil {
                record.status = "Included"
                if !series.warnings.isEmpty && series.decision != "include" {
                    steps.append(step("header-warning", "Inspect the acquisition warnings.", series.warnings.joined(separator: "\n"), "evidence", "Inspect header evidence"))
                }
            }
            if let echo = series.echoIndex, let assigned = record.output?.entities["echo"], Int(assigned) != echo {
                steps.append(step("echo-index", "This image is echo \(echo).", "Use * for echo to resolve every matched image separately.", "echo", "Edit echo"))
            }
            if series.decision == "include", record.output != nil, !conflict { record.status = "Included" }
            if record.status == "Excluded" && series.decision != "include" { steps = [] }
            else if let output = record.output { steps += problems(output, schema: schema) }
            if let output = record.output { steps = steps.map { $0.reviewed(by: series, for: output) } }
            if steps.contains(where: \.blocking) { record.status = "Needs review" }
            if series.decision == "exclude" { record.status = "Excluded" }
            if record.status == "Excluded" { steps = [] }
            record.reviewSteps = steps; record.issues = steps.map(\.title)
            records.append(record)
        }
        distinguishDiffusionBands(&records, series: workspace.series)
        distinguishComponentsAndDirections(&records, series: workspace.series, values: values)
        for index in records.indices {
            let series = workspace.series[index]
            if let output = records[index].output, problems(output, schema: schema).isEmpty,
               let study = studies[series.studyID], label(study.participant), study.session.isEmpty || label(study.session) {
                records[index].preview = stem(study, output, order: schema?.entityOrder ?? entityOrder) + series.imageExtension
            }
        }
        GREFieldmaps.allocate(&records, workspace: workspace)
        allocateRuns(&records, workspace: workspace, includeRecordings: config.enabledPhysiologyTiming != nil)
        if checkImageMetadata {
            var gradients = DatasetGradients()
            for i in records.indices where records[i].status != "Excluded" {
                guard let role = GradientRole(records[i].output) else { continue }
                let series = workspace.series[i]
                let local = series.reviewedGradients
                let effective: GradientEvidence
                do {
                    effective = try gradients.effective(local: local, stem: records[i].previewStem, output: workspace.outputDirectory, volumes: series.volumeCount ?? 0)
                } catch { effective = .invalid(error.localizedDescription) }
                if let output = records[i].output, let issue = role.issue(effective)?.reviewed(by: series, for: output) {
                    records[i].reviewSteps?.append(issue)
                    records[i].issues.append(issue.title)
                    if issue.blocking { records[i].status = "Needs review" }
                }
            }

            var inheritance = InheritedBOLDTiming()
            for i in records.indices where records[i].status != "Excluded" && records[i].output?.datatype == "func" && records[i].output?.suffix == "bold" {
                let series = workspace.series[i]
                let rule = config.rules.first { $0.id == records[i].ruleID }
                let issue: ReviewStep?
                do {
                    let evidence: BOLDTimingEvidence
                    if let snapshot = series.boldTiming { evidence = snapshot }
                    else {
                        // Older import workspaces did not save typed timing or NIfTI units.
                        let image = try series.cachedImageURL()
                        let json = try BOLDTimingEvidence.sidecar(at: image)
                        evidence = try NativeNIfTIHeader.withHeader(at: image) { header, _ in header.timingEvidence(metadata: json) }
                    }
                    let local = BOLDTimingEvidence.localMetadata(evidence.metadata, overrides: rule?.sidecarOverrides ?? [:])
                    let effective = try inheritance.effective(local: local, stem: records[i].previewStem, output: workspace.outputDirectory)
                    issue = evidence.issue(metadata: effective, version: workspace.targetBIDSVersion, sparse: rule?.sparseBOLD == true)
                } catch {
                    issue = step("bold-evidence", "Could not check BOLD timing. " + error.localizedDescription,
                                 "Check the cached scan and destination sidecars, then refresh the review.", "evidence", "Inspect header evidence")
                }
                if let output = records[i].output, let issue = issue?.reviewed(by: series, for: output) {
                    records[i].reviewSteps?.append(issue)
                    records[i].issues.append(issue.title)
                    if issue.blocking { records[i].status = "Needs review" }
                }
            }
            GREFieldmaps.review(&records, workspace: workspace, config: config)
            FieldmapLinks.review(&records, workspace: workspace, config: config)
        }
        return records
    }
    private static func distinguishComponentsAndDirections(_ records: inout [SeriesAssessment], series: [DICOMSeries],
                                                           values: [[String: String]]) {
        struct Group: Hashable {
            var studyID: String
            var assignment: BIDSAssignment
        }
        let included = records.indices.filter { records[$0].status == "Included" && records[$0].output != nil }
        let groups = Dictionary(grouping: included) { index in
            var base = records[index].output!
            base.entities.removeValue(forKey: "part")
            base.entities.removeValue(forKey: "dir")
            // Use the same policy across all echoes of a multi-echo acquisition.
            if base.entities["echo"] != nil { base.entities["echo"] = "*" }
            return Group(studyID: series[index].studyID, assignment: base)
        }
        for (group, indices) in groups {
            let directions = Set(indices.compactMap { series[$0].headers["PhaseEncodingDirection"] ?? values[$0]["dir"] })
            let parts = Set(indices.compactMap { records[$0].output?.entities["part"] ?? values[$0]["part"] })
            for index in indices {
                if directions.count > 1, ["func", "dwi"].contains(group.assignment.datatype),
                   records[index].output?.entities["dir"] == nil {
                    records[index].output?.entities["dir"] = values[index]["dir"]
                }
                if parts.count > 1, group.assignment.datatype != "fmap" || group.assignment.suffix == "epi",
                   records[index].output?.entities["part"] == nil, values[index]["part"] == "mag" {
                    records[index].output?.entities["part"] = "mag"
                }
            }
        }
    }

    /// A recording uses the BOLD filename entities common to its echoes and parts.
    /// A less specific recording also matches images with additional entities.
    private struct RecordingScope: Hashable {
        let directory: String
        let labels: Set<Substring>

        init(_ path: String) {
            directory = (path as NSString).deletingLastPathComponent
            labels = Set((path as NSString).lastPathComponent.split(separator: "_").dropLast().filter {
                !$0.hasPrefix("echo-") && !$0.hasPrefix("part-") && !$0.hasPrefix("run-") && !$0.hasPrefix("recording-")
            })
        }

        func matches(_ other: Self) -> Bool {
            directory == other.directory && labels.isSubset(of: other.labels)
        }
    }

    private static func runPools(bases: [String], recordingScopes: Set<RecordingScope>) -> [Set<String>] {
        // Merge image groups whenever the same recording could describe both.
        // Groups connected by overlapping recordings share one set of reserved runs.
        var pools = bases.map { Set([$0]) }
        guard !recordingScopes.isEmpty else { return pools }
        let scopes = bases.map { ($0, RecordingScope($0)) }
        for scope in recordingScopes {
            let matches = Set(scopes.compactMap { scope.matches($0.1) ? $0.0 : nil })
            var merged = matches
            pools.removeAll { pool in
                guard !matches.isDisjoint(with: pool) else { return false }
                merged.formUnion(pool)
                return true
            }
            pools.append(merged)
        }
        return pools
    }

    private static func reservedRuns(in root: URL, bases: Set<String>, echoBases: Set<String>,
                                     recordingScopes: Set<RecordingScope>) -> Set<Int> {
        guard let base = bases.first else { return [] }
        var used = Set<Int>()
        let directory = (base as NSString).deletingLastPathComponent
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(directory).path)) ?? []
        let patterns = bases.map { base in
            let template = (base as NSString).lastPathComponent
            var pattern = NSRegularExpression.escapedPattern(for: template)
                .replacingOccurrences(of: "_echo-0_", with: "_echo-[0-9]+_")
            if let acquisition = template.split(separator: "_").first(where: { $0.hasPrefix("acq-") }),
               (acquisition.hasSuffix("Echo0") || acquisition == "acq-echo0"),
               echoBases.contains(base) {
                pattern = pattern.replacingOccurrences(of: String(acquisition) + "_", with: String(acquisition.dropLast()) + "[0-9]+_")
            }
            return "^" + pattern + "$"
        }
        for name in names {
            guard let ext = [".nii.gz", ".nii", ".json", ".bval", ".bvec"].first(where: name.hasSuffix) else { continue }
            let fileStem = String(name.dropLast(ext.count))
            let noRun = fileStem.replacingOccurrences(of: "_run-[0-9]+(?=_)", with: "", options: .regularExpression)
            let imageMatch = patterns.contains { noRun.range(of: $0, options: .regularExpression) != nil }
            if !imageMatch {
                guard !recordingScopes.isEmpty else { continue }
                let scope = RecordingScope(directory + "/" + noRun)
                guard recordingScopes.contains(where: { $0.matches(scope) }) else { continue }
            }
            used.insert(captures("_run-([0-9]+)(?=_)", fileStem).first.flatMap(Int.init) ?? 1)
        }
        return used
    }

    /// Reserve explicit run preferences, then allocate unused numbers in series
    /// order. Existing NIfTI, sidecar, and gradient files all reserve their run.
    private static func allocateRuns(_ records: inout [SeriesAssessment], workspace: ImportWorkspace, includeRecordings: Bool) {
        let order = workspace.filenameSchema?.entityOrder ?? entityOrder
        let byID = Dictionary(uniqueKeysWithValues: workspace.series.map { ($0.id, $0) })
        let studies = Dictionary(uniqueKeysWithValues: workspace.studies.map { ($0.id, $0) })
        let linked = includeRecordings ? Set((workspace.physiology ?? []).map(\.acquisitionID)) : []
        let manual = includeRecordings ? Set((workspace.physiology ?? []).filter { $0.manualAssignment == true }.map(\.acquisitionID)) : []
        var recordingScopes = Set<RecordingScope>()
        var groups: [String: [Int]] = [:]
        var echoBases = Set<String>()
        for i in records.indices where records[i].status == "Included" && !records[i].preview.isEmpty {
            guard var output = records[i].output, !GREFieldmaps.matches(output), let series = byID[records[i].id], let study = studies[series.studyID] else { continue }
            output.entities.removeValue(forKey: "run")
            // Echo siblings reserve one run together even if individual echoes were excluded.
            if output.entities["echo"] != nil { output.entities["echo"] = "0" }
            let base = stem(study, output, order: order)
            groups[base, default: []].append(i)
            if output.entities["echo"] != nil { echoBases.insert(base) }
            if (output.suffix == "bold" && linked.contains(series.acquisitionID)) || manual.contains(series.acquisitionID) {
                recordingScopes.insert(RecordingScope(base))
            }
        }
        let root = URL(fileURLWithPath: NSString(string: workspace.outputDirectory).expandingTildeInPath)
        for pool in runPools(bases: Array(groups.keys), recordingScopes: recordingScopes) {
            let indices = pool.flatMap { groups[$0]! }
            let ordered = indices.sorted {
                let a = byID[records[$0].id]!, b = byID[records[$1].id]!
                return (Int(a.number) ?? 0, a.id) < (Int(b.number) ?? 0, b.id)
            }
            let activeScopes = Set(pool.map(RecordingScope.init)).intersection(recordingScopes)
            var used = workspace.outputDirectory.isEmpty ? [] : reservedRuns(in: root, bases: pool,
                echoBases: echoBases, recordingScopes: activeScopes)
            let existing = !used.isEmpty
            let preferred = Set(ordered.compactMap { records[$0].output?.entities["run"].flatMap(Int.init) })
            let acquisitions = Dictionary(grouping: ordered) { index in
                let row = byID[records[index].id]!
                let entities = records[index].output?.entities
                return entities?["echo"] != nil || pool.count > 1
                    ? row.acquisitionID : row.id
            }
            for siblings in acquisitions.values.sorted(by: { lhs, rhs in
                let a = byID[records[lhs[0]].id]!, b = byID[records[rhs[0]].id]!
                return (Int(a.number) ?? 0, a.id) < (Int(b.number) ?? 0, b.id)
            }) {
                let images = siblings.map { index in
                    var output = records[index].output!
                    output.entities.removeValue(forKey: "run")
                    if let echo = output.entities["echo"].flatMap(Int.init) { output.entities["echo"] = String(echo) }
                    return output
                }
                let requestedRuns = Set(siblings.compactMap { records[$0].output?.entities["run"].flatMap(Int.init) })
                if Set(images).count != images.count || requestedRuns.count > 1 {
                    for index in siblings {
                        let issue = step("echo-family", "Conflicting names within this echo set.", "Use distinct echo or part labels and a common run number.", "echo", "Review echo assignment")
                        records[index].status = "Needs review"
                        records[index].issues.append(issue.title)
                        records[index].reviewSteps?.append(issue)
                    }
                    continue
                }
                guard acquisitions.count > 1 || existing || !preferred.isEmpty else { continue }
                let requested = requestedRuns.first
                var run = requested ?? 1
                if used.contains(run) || requested == nil && preferred.contains(run) {
                    run = requested.map { $0 < Int.max - 1 ? $0 + 1 : 1 } ?? 1
                    while used.contains(run) || preferred.contains(run) { run = run < Int.max - 1 ? run + 1 : 1 }
                }
                used.insert(run)
                for index in siblings {
                    var output = records[index].output!
                    output.entities["run"] = String(format: "%02ld", run)
                    records[index].output = output
                    let series = byID[records[index].id]!, study = studies[series.studyID]!
                    records[index].preview = stem(study, output, order: order) + series.imageExtension
                    records[index].issues.append("Assigned run-\(output.entities["run"]!) automatically.")
                }
            }
        }
    }
}
