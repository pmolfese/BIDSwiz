//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.


import Foundation

/// dcm2bids v3 descriptions match converted JSON sidecars. A native protocol
/// remains the editable master, including review decisions dcm2bids cannot store.
enum NativeDcm2BidsExport {
    struct Description: Encodable {
        // Used by the HeuDiConv exporter to restore the logical echo and recipe membership.
        var ruleID: String
        var echo: String?
        enum CodingKeys: String, CodingKey {
            case id, datatype, suffix, criteria, custom_entities, sidecar_changes
        }
        var id: String?
        var datatype: String
        var suffix: String
        var criteria: [String: JSONValue]
        var custom_entities: [String]
        var sidecar_changes: [String: JSONValue]
    }

    struct Configuration: Encodable {
        // Protocol names can contain glob characters. dcm2bids uses a glob to locate
        // siblings of the temporary sidecar, so use numeric UIDs for that basename.
        static let numericFilenameOptions = "-b y -ba y -z y -f %s_%j"
        var _bidswiz_usage = ExternalCommand.dcm2bids.example
        var dcm2niixOptions = numericFilenameOptions
        var case_sensitive: Bool
        var descriptions: [Description]
    }

    private static func literal(_ text: String) -> String {
        text.replacingOccurrences(of: "[", with: "[[]")
            .replacingOccurrences(of: "*", with: "[*]").replacingOccurrences(of: "?", with: "[?]")
    }

    private static func criterion(_ condition: MatchCondition) throws -> (String, JSONValue) {
        let value = condition.value, field = condition.field
        guard !value.isEmpty else { throw Engine.engineError("Enter a value for \(field).") }
        switch field {
        case "EchoNumbers", "SeriesNumber":
            guard condition.operation == "equals", let n = Int(value) else { throw Engine.engineError("\(field) needs an exact integer for dcm2bids export.") }
            return (field == "EchoNumbers" ? "EchoNumber" : field, .number(Double(n)))
        case "EchoTime", "RepetitionTime", "FlipAngle":
            guard condition.operation == "equals", let n = Double(value), n.isFinite else { throw Engine.engineError("\(field) needs an exact numeric value for dcm2bids export.") }
            let number = JSONValue.number(field == "FlipAngle" ? n : n / 1000)
            return (field, .object(["btwe": .array([number, number])]))
        case "ImageType":
            guard condition.operation == "equals" else { throw Engine.engineError("ImageType needs an exact component list for dcm2bids export.") }
            return (field, .array(value.components(separatedBy: "\\").map { .string(literal($0)) }))
        case "SeriesDescription", "ProtocolName", "Manufacturer", "Modality", "SequenceName", "MRAcquisitionType",
             "PhaseEncodingDirection", "TaskName", "ComplexImageComponent", "ContrastBolusAgent", "InPlanePhaseEncodingDirection":
            let pattern: String
            switch condition.operation {
            case "equals": pattern = literal(value)
            case "contains": pattern = "*" + literal(value) + "*"
            case "glob": pattern = value
            default: throw Engine.engineError("Unsupported match operator for \(field).")
            }
            return (field == "InPlanePhaseEncodingDirection" ? "InPlanePhaseEncodingDirectionDICOM" : field, .string(pattern))
        default: throw Engine.engineError("\(field) has no supported dcm2niix sidecar mapping.")
        }
    }

    static func make(_ config: ProtocolConfiguration, workspace: ImportWorkspace, exportAutomaticBlips: Bool = true) throws -> Configuration {
        let enabled = config.rules.filter { $0.blockedReasons.isEmpty }
        let include = enabled.filter { $0.action == "include" }
        guard !include.isEmpty else { throw Engine.engineError("Apply an include rule before exporting a dcm2bids protocol.") }
        let numeric = ["EchoNumbers", "SeriesNumber", "EchoTime", "RepetitionTime", "FlipAngle"]
        let modes = Set(include.flatMap(\.conditions).filter { !numeric.contains($0.field) }.map(\.caseSensitive))
        guard modes.count <= 1 else { throw Engine.engineError("dcm2bids uses one case-sensitivity setting for the entire file. Use a consistent setting on the text criteria before exporting.") }
        let sensitive = modes.first ?? true

        // Ignore per-import decisions and output-directory run reservations when exporting a reusable protocol.
        var reusable = workspace
        reusable.outputDirectory = ""
        var automatic: [ScanAssociation] = []
        if exportAutomaticBlips, reusable.autoAssociateBlips != false,
           include.contains(where: { $0.output.datatype == "fmap" && $0.output.suffix == "epi" }),
           include.contains(where: { ["bold", "dwi", "sbref"].contains($0.output.suffix) }) {
            let reviewed = NativeRules.assess(reusable, config)
            automatic = NativeConversion.associationEntries(reusable, config, reviewed).flatMap { entry in
                if case .automatic = entry.id { return entry.groups }
                return []
            }
        }
        var associationByScan: [String: String] = [:]
        for group in automatic {
            for id in group.sourceIDs + group.targetIDs { associationByScan[id] = group.id }
        }
        var descriptionByScan: [String: Int] = [:]
        for i in reusable.series.indices {
            reusable.series[i].override = nil
            reusable.series[i].filenameLabels = nil
            reusable.series[i].decision = "rule"
        }
        let plan = NativeRules.assess(reusable, config)
        var descriptions: [Description] = []
        var groups: [String: [Int]] = [:]
        for rule in include {
            do {
                guard rule.minimumVolumes == nil else { throw Engine.engineError("The minimum-volume check requires a NIfTI header and cannot be expressed in a dcm2bids description.") }
                guard !rule.conditions.isEmpty else { throw Engine.engineError("Add a matching criterion.") }
                var base: [String: JSONValue] = [:]
                let criteria = try rule.conditions.map(criterion)
                if rule.matchAnyCondition == true, criteria.count > 1 {
                    let field = criteria[0].0
                    guard criteria.allSatisfy({ $0.0 == field }) else {
                        throw Engine.engineError("This export supports OR alternatives on one header field. Use BIDSwiz format to keep an OR across different headers.")
                    }
                    guard !["EchoTime", "RepetitionTime", "FlipAngle"].contains(field) else {
                        throw Engine.engineError("This export cannot combine numeric range comparisons with OR. Save the BIDSwiz protocol to retain this rule.")
                    }
                    let alternatives = criteria.map { $0.1 }
                    base[field] = .object(["any": .array(alternatives)])
                } else {
                    for (field, value) in criteria {
                        if let previous = base[field], previous != value { throw Engine.engineError("dcm2bids accepts only one criterion per \(field).") }
                        base[field] = value
                    }
                }
                let matches = reusable.series.indices.filter { NativeRules.matches(rule, reusable.series[$0]) }
                guard matches.allSatisfy({ plan[$0].matchedRuleIDs.count == 1 }) else {
                    throw Engine.engineError("Multiple rules match the same scan. Make the criteria distinct before exporting.")
                }
                var template = rule.output
                if template.entities["echo"] == "*", case .number(let echo) = base["EchoNumber"] {
                    template.entities["echo"] = String(Int(echo))
                }
                if let echo = template.entities["echo"], echo != "*", case .number(let n) = base["EchoNumber"], Int(echo) != Int(n) {
                    throw Engine.engineError("The filename echo disagrees with the EchoNumber criterion.")
                }
                let samples = try matches.map { i -> BIDSAssignment in
                    let row = reusable.series[i]
                    guard var output = plan[i].output else { throw Engine.engineError("Complete the assignment for \(row.name).") }
                    // dcm2bids allocates its own repeated-run numbers.
                    output.entities["run"] = NativeRules.resolve(rule.output, for: row, schema: workspace.filenameSchema).entities["run"]
                    if let echo = row.multiEchoIndex, output.entities["echo"].flatMap(Int.init) != echo {
                        throw Engine.engineError("The filename echo disagrees with \(row.name).")
                    }
                    return output
                }
                // A broad naming rule can cover multiple distinct blip/run pairs.
                // Specialize on existing portable criteria when that happens within a study.
                let splitLinks = Dictionary(grouping: matches, by: { reusable.series[$0].studyID }).values.contains { indices in
                    Set(indices.map { associationByScan[reusable.series[$0].id] }).count > 1
                }
                let specialize = splitLinks || template.entities.values.contains("*") || samples.contains { $0 != template }
                if specialize && matches.isEmpty { throw Engine.engineError("Import a matching scan to resolve wildcard labels, or enter explicit labels.") }
                let variants = specialize ? samples : [template]
                var rows: [Description] = []
                for (variant, output) in variants.enumerated() {
                    if let issue = NativeRules.problems(output, schema: workspace.filenameSchema).first { throw Engine.engineError(issue.title) }
                    let entities = NativeRules.filenameEntities(output)
                    let tokens = NativeRules.entityOrder.compactMap { key in entities[key].map { key + "-" + $0 } }
                    var criteria = base
                    if specialize {
                        let row = reusable.series[matches[variant]]
                        // Narrow the description to observed scanner parameters, never to a participant, series UID or path.
                        for field in ["SeriesDescription", "ProtocolName", "EchoNumbers", "PhaseEncodingDirection", "ImageType", "TaskName", "ContrastBolusAgent"] {
                            if let value = row.headers[field], !value.isEmpty {
                                let (key, pattern) = try criterion(MatchCondition(field: field, value: value))
                                criteria[key] = pattern
                            } else if field == "EchoNumbers" {
                                // Distinguish a single-echo sidecar without EchoNumber from numbered echoes.
                                criteria["EchoNumber"] = .string("")
                            }
                        }
                        if row.multiEchoIndex != nil, row.headers["EchoNumbers"] == nil, row.headers["EchoTime"] != nil {
                            let (key, pattern) = try criterion(MatchCondition(field: "EchoTime", value: row.headers["EchoTime"]!))
                            criteria[key] = pattern
                        }
                    }
                    if let other = rows.firstIndex(where: { $0.criteria == criteria }) {
                        descriptionByScan[reusable.series[matches[variant]].id] = descriptions.count + other
                        guard rows[other].custom_entities == tokens else { throw Engine.engineError("The sidecar criteria cannot distinguish two different output names.") }
                        continue
                    }
                    guard rule.sidecarOverrides.values.allSatisfy(supportedSidecarValue) else {
                        throw Engine.engineError("dcm2bids sidecar_changes needs scalar values or flat arrays of scalars.")
                    }
                    var sidecar = rule.sidecarOverrides
                    if output.datatype == "func", let task = entities["task"], sidecar["TaskName"] == nil {
                        sidecar["TaskName"] = .string(task)
                    }
                    let scanIndices = specialize ? [matches[variant]] : matches
                    for i in scanIndices { descriptionByScan[reusable.series[i].id] = descriptions.count + rows.count }
                    rows.append(Description(ruleID: rule.id, echo: output.entities["echo"], id: nil, datatype: output.datatype, suffix: output.suffix,
                        criteria: criteria, custom_entities: tokens, sidecar_changes: sidecar))
                }
                guard !rows.contains(where: { row in descriptions.contains { $0.criteria == row.criteria } }) else {
                    throw Engine.engineError("Another included description has identical sidecar criteria.")
                }
                groups[rule.id] = Array(descriptions.count..<(descriptions.count + rows.count))
                descriptions += rows
            } catch { throw Engine.engineError("“\(rule.name)” — " + error.localizedDescription) }
        }
        var links: [DescriptionLink] = []
        for recipe in config.associationRules {
            let source = recipe.sourceRuleIDs.flatMap { groups[$0] ?? [] }
            let target = recipe.targetRuleIDs.flatMap { groups[$0] ?? [] }
            guard !source.isEmpty, !target.isEmpty, (recipe.sourceRuleIDs + recipe.targetRuleIDs).allSatisfy({ groups[$0] != nil }) else {
                throw Engine.engineError("“\(recipe.name)” references a missing or excluded mapping rule.")
            }
            links.append(DescriptionLink(source: Set(source), target: Set(target)))
        }
        links += try automaticLinks(automatic, workspace: reusable, descriptions: descriptions, byScan: descriptionByScan,
                                    associationByScan: associationByScan)
        let targetIndices = Set(links.flatMap(\.target))
        guard targetIndices.isDisjoint(with: links.flatMap(\.source)) else {
            throw Engine.engineError("dcm2bids writes targets before sources when resolving IntendedFor. A description used in both roles needs separate criteria.")
        }
        for index in targetIndices { descriptions[index].id = "bw-\(index + 1)" }
        for (i, link) in links.enumerated() {
            let identifier = JSONValue.string("bidswizB0\(i + 1)")
            let ids = link.target.sorted().compactMap { descriptions[$0].id }.map(JSONValue.string)
            for j in link.source {
                append([identifier], key: "B0FieldIdentifier", to: &descriptions[j])
                append(ids, key: "IntendedFor", to: &descriptions[j])
            }
            for j in link.target { append([identifier], key: "B0FieldSource", to: &descriptions[j]) }
        }
        return Configuration(case_sensitive: sensitive, descriptions: descriptions)
    }

    private struct DescriptionLink {
        var source: Set<Int>
        var target: Set<Int>
    }

    // dcm2bids expands a target description ID to every matching output in the
    // participant/session. Check that this represents the associations shown in review.
    private static func automaticLinks(_ groups: [ScanAssociation], workspace: ImportWorkspace, descriptions: [Description],
                                       byScan: [String: Int], associationByScan: [String: String]) throws -> [DescriptionLink] {
        var links: [DescriptionLink] = []
        for group in groups {
            var link = DescriptionLink(source: Set(group.sourceIDs.compactMap { byScan[$0] }),
                                       target: Set(group.targetIDs.compactMap { byScan[$0] }))
            guard !link.source.isEmpty, !link.target.isEmpty else { continue }
            guard link.source.allSatisfy({ descriptions[$0].datatype == "fmap" && descriptions[$0].suffix == "epi" }),
                  link.target.allSatisfy({ ["bold", "dwi", "sbref"].contains(descriptions[$0].suffix) }) else {
                throw Engine.engineError("The automatic blip association “\(group.name)” depends on a per-scan assignment. Apply its source and target mapping rules before exporting.")
            }
            // The same reusable mappings may be observed across several studies,
            // including studies missing one of the echoes.
            let overlaps = links.indices.filter { !links[$0].source.isDisjoint(with: link.source) || !links[$0].target.isDisjoint(with: link.target) }
            for i in overlaps.reversed() {
                let other = links.remove(at: i)
                link.source.formUnion(other.source)
                link.target.formUnion(other.target)
            }
            links.append(link)
        }
        for link in links {
            let endpoints = link.source.union(link.target)
            let scans = workspace.series.filter { byScan[$0.id].map(endpoints.contains) == true }
            for local in Dictionary(grouping: scans, by: \.studyID).values {
                let groups = Set(local.map { associationByScan[$0.id] })
                let localDescriptions = Set(local.compactMap { byScan[$0.id] })
                guard groups.count == 1, !groups.contains(nil),
                      !link.source.isDisjoint(with: localDescriptions), !link.target.isDisjoint(with: localDescriptions) else {
                    throw Engine.engineError("The exported criteria for “\(local[0].name)” also match scans with different blip associations. Refine the mapping criteria so dcm2bids can distinguish those scans.")
                }
            }
        }
        return links.sorted { $0.source.min()! < $1.source.min()! }
    }

    private static func supportedSidecarValue(_ value: JSONValue) -> Bool {
        func scalar(_ v: JSONValue) -> Bool {
            switch v { case .string, .number, .bool: true; default: false }
        }
        if case .array(let values) = value { return values.allSatisfy(scalar) }
        return scalar(value)
    }

    private static func append(_ items: [JSONValue], key: String, to row: inout Description) {
        var values: [JSONValue] = []
        if let original = row.sidecar_changes[key] {
            if case .array(let existing) = original { values = existing } else { values = [original] }
        }
        for item in items where !values.contains(item) { values.append(item) }
        row.sidecar_changes[key] = .array(values)
    }
}
