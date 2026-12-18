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
        // Internal fields are omitted from the dcm2bids JSON.
        var ruleID: String
        var echo: String?
        var matchCriteria: [String: JSONValue]
        var namingCriteria: [String: JSONValue]
        enum CodingKeys: String, CodingKey {
            case id, datatype, suffix, criteria, custom_entities, sidecar_changes
            case sourceID = "_bidswiz_id"
        }
        var id: String?
        var sourceID: String?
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

        func encoded() throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return try encoder.encode(self)
        }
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
            guard condition.operation == "equals", let n = Int(value), Int(exactly: Double(n)) == n else { throw Engine.engineError("\(field) needs an exact integer for dcm2bids export.") }
            return (field == "EchoNumbers" ? "EchoNumber" : field, .number(Double(n)))
        case "EchoTime", "RepetitionTime", "FlipAngle":
            guard condition.operation == "equals", let n = Double(value), n.isFinite else { throw Engine.engineError("\(field) needs an exact numeric value for dcm2bids export.") }
            // Scale the decimal text before converting to binary floating point.
            var number = JSONValue.number(n)
            if field != "FlipAngle" {
                guard var milliseconds = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")) else {
                    throw Engine.engineError("Invalid timing value for \(field).")
                }
                var seconds = Decimal()
                guard NSDecimalMultiplyByPowerOf10(&seconds, &milliseconds, -3, .plain) == .noError,
                      let secondsValue = Double(NSDecimalNumber(decimal: seconds).stringValue) else {
                    throw Engine.engineError("Timing value outside the supported range for \(field).")
                }
                number = .number(secondsValue)
            }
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

    static func make(_ config: ProtocolConfiguration, workspace: ImportWorkspace, forHeuristic: Bool = false) throws -> Configuration {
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
        for i in reusable.series.indices { reusable.series[i].reviewedEcho = nil }
        var automatic: [ScanAssociation] = []
        if !forHeuristic, reusable.autoAssociateBlips != false,
           include.contains(where: { $0.output.datatype == "fmap" && $0.output.suffix == "epi" }),
           include.contains(where: { ["bold", "dwi", "sbref"].contains($0.output.suffix) }) {
            let reviewed = NativeRules.assess(reusable, config, checkImageMetadata: false)
            automatic = NativeConversion.associationEntries(reusable, config, reviewed, inReview: false).flatMap { entry in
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
        let plan = NativeRules.assess(reusable, config, checkImageMetadata: false)
        var descriptions: [Description] = []
        var groups: [String: [Int]] = [:]
        for rule in include {
            do {
                if rule.sparseBOLD == true && rule.output.suffix == "bold" {
                    throw Engine.engineError("The sparse BOLD timing check requires native BIDSwiz export.")
                }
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
                // Association metadata is regenerated by BIDSwiz from the current links.
                var sidecarOverrides = rule.sidecarOverrides
                for key in ["B0FieldIdentifier", "B0FieldSource", "IntendedFor"] { sidecarOverrides.removeValue(forKey: key) }
                guard sidecarOverrides.values.allSatisfy(supportedSidecarValue) else {
                    throw Engine.engineError("dcm2bids sidecar_changes needs scalar values or flat arrays of scalars.")
                }
                let matches = reusable.series.indices.filter { NativeRules.matches(rule, reusable.series[$0]) }
                if !forHeuristic && rule.conditions.contains(where: { $0.field == "EchoNumbers" }) &&
                    matches.contains(where: { reusable.series[$0].echoNumberFromFilename == true }) {
                    throw Engine.engineError("EchoNumber is absent from a matching sidecar. Use SeriesDescription with a wildcard echo label, or match its EchoTime.")
                }
                guard matches.allSatisfy({ plan[$0].matchedRuleIDs.count == 1 }) else {
                    throw Engine.engineError("Multiple rules match the same scan. Make the criteria distinct before exporting.")
                }
                var template = rule.output
                if GREFieldmaps.matches(template), template.entities["echo"] == "*" { template.entities.removeValue(forKey: "echo") }
                if template.entities["echo"] == "*", case .number(let echo) = base["EchoNumber"] {
                    template.entities["echo"] = String(Int(echo))
                }
                if let echo = template.entities["echo"], echo != "*", case .number(let n) = base["EchoNumber"], Int(echo) != Int(n) {
                    throw Engine.engineError("The filename echo disagrees with the EchoNumber criterion.")
                }
                let runtimeEcho = forHeuristic && (template.entities["echo"] == nil || template.entities["echo"] == "*")
                if runtimeEcho { template.entities.removeValue(forKey: "echo") }
                let samples = try matches.map { i -> BIDSAssignment in
                    let row = reusable.series[i]
                    guard var output = plan[i].output else { throw Engine.engineError("Complete the assignment for \(row.name).") }
                    // dcm2bids allocates its own repeated-run numbers.
                    output.entities["run"] = NativeRules.resolve(rule.output, for: row, schema: workspace.filenameSchema).entities["run"]
                    if !GREFieldmaps.matches(output), let echo = row.multiEchoIndex, output.entities["echo"].flatMap(Int.init) != echo {
                        throw Engine.engineError("The filename echo disagrees with \(row.name).")
                    }
                    if runtimeEcho { output.entities.removeValue(forKey: "echo") }
                    return output
                }
                if samples.isEmpty && template.entities.values.contains("*") {
                    throw Engine.engineError("Import a matching scan to resolve wildcard labels, or enter explicit labels.")
                }
                let matchedSeries = matches.map { reusable.series[$0] }
                let refinements = try distinguishingCriteria(rule, series: matchedSeries, outputs: samples,
                                                             associations: associationByScan, caseSensitive: sensitive)
                let variants = samples.isEmpty ? [template] : samples
                var rows: [Description] = []
                for (variant, output) in variants.enumerated() {
                    if let issue = NativeRules.problems(output, schema: workspace.filenameSchema).first { throw Engine.engineError(issue.title) }
                    let entities = NativeRules.filenameEntities(output)
                    let tokens = NativeRules.entityOrder.compactMap { key in entities[key].map { key + "-" + $0 } }
                    var criteria = base
                    if !samples.isEmpty { criteria.merge(refinements[variant]) { _, exact in exact } }
                    if let other = rows.firstIndex(where: { $0.criteria == criteria }) {
                        descriptionByScan[reusable.series[matches[variant]].id] = descriptions.count + other
                        guard rows[other].custom_entities == tokens else { throw Engine.engineError("The sidecar criteria cannot distinguish two different output names.") }
                        continue
                    }
                    var sidecar = sidecarOverrides
                    if output.datatype == "func", let task = entities["task"] {
                        sidecar["TaskName"] = .string(task)
                    }
                    if !samples.isEmpty { descriptionByScan[matchedSeries[variant].id] = descriptions.count + rows.count }
                    rows.append(Description(ruleID: rule.id, echo: runtimeEcho ? nil : output.entities["echo"], matchCriteria: base,
                        namingCriteria: samples.isEmpty ? [:] : refinements[variant], id: nil, datatype: output.datatype, suffix: output.suffix,
                        criteria: criteria, custom_entities: tokens, sidecar_changes: sidecar))
                }
                guard !rows.contains(where: { row in descriptions.contains { $0.criteria == row.criteria } }) else {
                    throw Engine.engineError("Another included description has identical sidecar criteria.")
                }
                groups[rule.id] = Array(descriptions.count..<(descriptions.count + rows.count))
                descriptions += rows
            } catch { throw Engine.engineError("“\(rule.name)” — " + error.localizedDescription) }
        }
        if !forHeuristic {
            try checkEchoRuns(reusable, plan: plan, descriptions: descriptions, byScan: descriptionByScan)
        }
        var links: [DescriptionLink] = []
        if !forHeuristic && !config.associationRules.isEmpty,
           let issue = NativeConversion.associationEntries(reusable, config, plan, inReview: false).compactMap(\.issue).first {
            throw Engine.engineError(issue)
        }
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
        let sourceIndices = Set(links.flatMap(\.source))
        guard targetIndices.isDisjoint(with: sourceIndices) else {
            throw Engine.engineError("dcm2bids writes targets before sources when resolving IntendedFor. A description used in both roles needs separate criteria.")
        }
        try assignDescriptionIDs(&descriptions, rules: include)
        // dcm2bids processes every description with a standard id first. Process
        // IntendedFor writers in its second pass, after all target paths exist.
        for index in sourceIndices {
            descriptions[index].sourceID = descriptions[index].id
            descriptions[index].id = nil
        }
        let identifiers = fieldmapIdentifiers(for: links, descriptions: descriptions, rules: include)
        for (link, name) in zip(links, identifiers) {
            let identifier = JSONValue.string(name)
            let ids = link.target.sorted().compactMap { descriptions[$0].id }.map(JSONValue.string)
            for j in link.source {
                append([identifier], key: "B0FieldIdentifier", to: &descriptions[j])
                append(ids, key: "IntendedFor", to: &descriptions[j])
            }
            for j in link.target { append([identifier], key: "B0FieldSource", to: &descriptions[j]) }
        }
        return Configuration(case_sensitive: sensitive, descriptions: descriptions)
    }

    private static func assignDescriptionIDs(_ descriptions: inout [Description], rules: [MappingRule]) throws {
        let labels = Dictionary(uniqueKeysWithValues: rules.map { ($0.id, $0.exportIDLabel ?? $0.name) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var occupied = Set<String>()
        var candidates: [(index: Int, base: String, rule: String, criteria: String)] = []
        for (index, row) in descriptions.enumerated() {
            // dcm2bids substitutes matching IDs even in ordinary sidecar_changes
            // such as TaskName. Keep literal metadata and description IDs disjoint.
            for value in row.sidecar_changes.values {
                let values: [JSONValue]
                if case .array(let array) = value { values = array } else { values = [value] }
                for case .string(let literal) in values { occupied.insert(literal) }
            }
            let base = readableID(labels[row.ruleID] ?? "", fallback: row.datatype + "_" + row.suffix.lowercased(),
                                  echoes: [row.echo])
            let criteria = String(decoding: try encoder.encode(row.criteria), as: UTF8.self)
            candidates.append((index, base, row.ruleID, criteria))
        }
        let bases = Set(candidates.map(\.base))
        // Give identical names a reproducible tie-breaker even when the import or rule order changes.
        for candidate in candidates.sorted(by: { ($0.base, $0.rule, $0.criteria) < ($1.base, $1.rule, $1.criteria) }) {
            descriptions[candidate.index].id = uniqueID(candidate.base, bases: bases, occupied: &occupied)
        }
    }

    private static func readableID(_ name: String, fallback: String, echoes: Set<String?>) -> String {
        var label = name.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX")).lowercased()
        if echoes.contains(where: { $0 != nil }) {
            // Review can initialize the rule name from an example image ending in "(e1)".
            label = label.replacingOccurrences(of: #"\s+\(e[0-9]+\)$"#, with: "", options: .regularExpression)
        }
        var base = label.replacingOccurrences(of: "[^a-z0-9]+", with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        if base.isEmpty { base = fallback }
        if echoes.count == 1, let echo = echoes.compactMap({ $0 }).first, !base.hasSuffix("_echo" + echo) {
            base += "_echo" + echo
        }
        return base
    }

    private static func uniqueID(_ base: String, bases: Set<String>, occupied: inout Set<String>) -> String {
        var id = base
        var number = 2
        while occupied.contains(id) || (id != base && bases.contains(id)) {
            id = base + "_" + String(number)
            number += 1
        }
        occupied.insert(id)
        return id
    }

    private static func fieldmapIdentifiers(for links: [DescriptionLink], descriptions: [Description],
                                            rules: [MappingRule]) -> [String] {
        let names = Dictionary(uniqueKeysWithValues: rules.map { ($0.id, $0.name) })
        let candidates = links.map { link in
            let sources = link.source.map { descriptions[$0] }
            let byRule = Dictionary(grouping: sources, by: \.ruleID)
            let parts = byRule.map { ruleID, rows in
                readableID(names[ruleID] ?? "", fallback: "fieldmap", echoes: Set(rows.map(\.echo)))
            }
            let base = Set(parts).sorted().joined(separator: "_and_")
            let sourceIDs = sources.compactMap(\.sourceID).sorted().joined(separator: "+")
            let targetIDs = link.target.compactMap { descriptions[$0].id }.sorted().joined(separator: "+")
            return (base: base, sources: sourceIDs, targets: targetIDs)
        }
        // dcm2bids expands literal sidecar values that coincide with a standard description id.
        var occupied = Set(descriptions.compactMap(\.id))
        let bases = Set(candidates.map(\.base))
        var result = Array(repeating: "", count: links.count)
        for index in candidates.indices.sorted(by: { candidates[$0] < candidates[$1] }) {
            result[index] = uniqueID(candidates[index].base, bases: bases, occupied: &occupied)
        }
        return result
    }

    /// Resolved filename wildcards need extra criteria only if matching scans have different
    /// outputs, or distinct automatic links in the same study.
    private static func distinguishingCriteria(_ rule: MappingRule, series: [DICOMSeries], outputs: [BIDSAssignment],
                                               associations: [String: String], caseSensitive: Bool) throws -> [[String: JSONValue]] {
        func distinguishes(_ groups: [[Int]]) -> Bool {
            groups.allSatisfy { group in
                guard let first = group.first else { return true }
                guard group.allSatisfy({ outputs[$0] == outputs[first] }) else { return false }
                return Dictionary(grouping: group, by: { series[$0].studyID }).values.allSatisfy { local in
                    Set(local.map { associations[series[$0].id] }).count == 1
                }
            }
        }
        // A static name derived from a numbered example must not claim a different echo on the next visit.
        if let first = outputs.first, first.entities["echo"] != nil,
           rule.output.entities["echo"] == nil || rule.output.entities["echo"] == "*",
           !rule.conditions.contains(where: { $0.field == "EchoNumbers" || $0.field == "EchoTime" }),
           distinguishes([Array(series.indices)]) {
            return try series.map { scan in
                let numbered = scan.echoNumberFromFilename != true && scan.headers["EchoNumbers"] != nil
                let field = numbered ? "EchoNumbers" : "EchoTime"
                guard let raw = scan.headers[field] else { throw Engine.engineError("A metadata-derived echo needs an EchoNumber or EchoTime in the sidecar.") }
                let (key, pattern) = try criterion(MatchCondition(field: field, value: raw))
                return [key: pattern]
            }
        }
        if distinguishes([Array(series.indices)]) {
            return Array(repeating: [:], count: series.count)
        }
        var fields: [String] = []
        for (entity, headers) in [("echo", ["EchoNumbers", "EchoTime"]), ("dir", ["PhaseEncodingDirection"]),
                                  ("part", ["ComplexImageComponent", "ImageType"]), ("task", ["TaskName"]),
                                  ("ce", ["ContrastBolusAgent"])] {
            if Set(outputs.map { $0.entities[entity] }).count > 1 { fields += headers }
        }
        // A broad description match can span several acquisition or blip families.
        fields.append("SeriesDescription")
        if rule.conditions.contains(where: { $0.field == "ProtocolName" }) { fields.append("ProtocolName") }

        func value(_ scan: DICOMSeries, _ field: String) -> String {
            if field == "EchoNumbers" && scan.echoNumberFromFilename == true { return "" }
            let raw = scan.headers[field] ?? ""
            if field == "EchoNumbers", let number = Int(raw) { return String(number) }
            if field == "EchoTime", let time = Double(raw) { return String(time) }
            return caseSensitive ? raw : raw.lowercased()
        }
        func separates(using keys: [String]) -> Bool {
            let groups = Dictionary(grouping: series.indices) { i in keys.map { value(series[i], $0) } }
            return distinguishes(Array(groups.values))
        }
        guard separates(using: fields) else {
            throw Engine.engineError("The sidecar criteria cannot distinguish the required output names or blip links. Add a distinguishing header condition in Match scans.")
        }
        // Prefer echo number over time, and the corresponding scanner field over a protocol-specific name.
        for field in fields.reversed() {
            let remaining = fields.filter { $0 != field }
            if separates(using: remaining) { fields = remaining }
        }
        return try series.map { scan in
            var criteria: [String: JSONValue] = [:]
            for field in fields {
                let raw = value(scan, field)
                if raw.isEmpty {
                    criteria[field == "EchoNumbers" ? "EchoNumber" : field] = .string("")
                } else {
                    let (key, pattern) = try criterion(MatchCondition(field: field, value: raw))
                    criteria[key] = pattern
                }
            }
            return criteria
        }
    }

    // dcm2bids numbers duplicates independently for each filename (including its echo).
    // With an incomplete repeat it can assign one acquisition two different run labels.
    private static func checkEchoRuns(_ workspace: ImportWorkspace, plan: [SeriesAssessment], descriptions: [Description],
                                      byScan: [String: Int]) throws {
        struct RunGroup: Hashable {
            var study: String
            var base: BIDSAssignment
        }
        var families: [RunGroup: [String: Set<String>]] = [:]
        for (series, record) in zip(workspace.series, plan) {
            guard let index = byScan[series.id], let echo = descriptions[index].echo, var base = record.output else { continue }
            base.entities.removeValue(forKey: "echo")
            base.entities["run"] = descriptions[index].custom_entities.first { $0.hasPrefix("run-") }.map { String($0.dropFirst(4)) }
            let group = RunGroup(study: series.studyID, base: base)
            families[group, default: [:]][series.acquisitionID, default: []].insert(echo)
        }
        if families.values.contains(where: { Set($0.values).count > 1 }) {
            throw Engine.engineError("Repeated acquisitions have different echo sets. dcm2bids numbers each echo separately and can assign the wrong run. Use distinct run labels or export the HeuDiConv heuristic.")
        }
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
