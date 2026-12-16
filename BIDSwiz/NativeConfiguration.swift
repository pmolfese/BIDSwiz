//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation

enum NativeConfiguration {
    static func load(_ data: Data) throws -> EngineResponse {
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Engine.engineError("Configuration must be a JSON object.") }
        if object["schemaVersion"] as? Int == 1, var rules = object["rules"] as? [[String: Any]] {
            let extra = Set(object.keys).subtracting(["schemaVersion", "name", "defaultOutputDirectory", "rules", "associationRules"])
            guard extra.isEmpty else { throw Engine.engineError("Unrecognized configuration properties: " + extra.sorted().joined(separator: ", ")) }
            object["name"] = object["name"] ?? "Imported protocol"
            object["defaultOutputDirectory"] = object["defaultOutputDirectory"] ?? ""
            object["associationRules"] = object["associationRules"] ?? []
            var ids: Set<String> = []
            for i in rules.indices {
                guard let id = rules[i]["id"] as? String, !id.isEmpty, ids.insert(id).inserted else { throw Engine.engineError("Every mapping rule must have a unique nonempty id.") }
                guard let action = rules[i]["action"] as? String, ["include", "exclude"].contains(action), var conditions = rules[i]["conditions"] as? [[String: Any]], !conditions.isEmpty else { throw Engine.engineError("Every rule needs an include/exclude action and header conditions.") }
                for j in conditions.indices {
                    guard let field = conditions[j]["field"] as? String, NativeDICOM.indexedFields.contains(field), let operation = conditions[j]["operation"] as? String, ["equals", "contains", "glob"].contains(operation), conditions[j]["value"] is String else { throw Engine.engineError("Unsupported rule criterion; see README for supported fields and operators.") }
                    conditions[j]["caseSensitive"] = conditions[j]["caseSensitive"] ?? false
                }
                rules[i]["conditions"] = conditions
                rules[i]["name"] = rules[i]["name"] ?? id
                rules[i]["sidecarOverrides"] = rules[i]["sidecarOverrides"] ?? [:]
                rules[i]["blockedReasons"] = rules[i]["blockedReasons"] ?? []
                var output = rules[i]["output"] as? [String: Any] ?? ["datatype": "anat", "suffix": "T1w"]
                output["entities"] = output["entities"] ?? [:]; rules[i]["output"] = output
            }
            object["rules"] = rules
            let config = try JSONDecoder().decode(ProtocolConfiguration.self, from: JSONSerialization.data(withJSONObject: object))
            let recipeIDs = config.associationRules.map(\.id)
            guard Set(recipeIDs).count == recipeIDs.count, !recipeIDs.contains("") else { throw Engine.engineError("Association recipes need unique nonempty IDs.") }
            return EngineResponse(config: config, notices: [])
        }
        guard let descriptions = object["descriptions"] as? [[String: Any]] else { throw Engine.engineError("Expected a BIDSwiz v1 configuration or dcm2bids JSON with descriptions.") }
        var config = ProtocolConfiguration(name: "Imported dcm2bids protocol")
        var notices = ["Imported dcm2bids mappings. Matching now uses DICOM headers, not dcm2niix sidecars; review every rule."]
        let recognized: Set<String> = ["SeriesDescription", "ProtocolName", "Modality", "Manufacturer", "SequenceName", "MRAcquisitionType"]
        let top = Set(object.keys).subtracting(["descriptions", "case_sensitive", "search_method"]).sorted()
        for (index, description) in descriptions.enumerated() {
            var rule = MappingRule(name: description["id"] as? String ?? "Imported rule \(index + 1)", output: BIDSAssignment(datatype: description["datatype"] as? String ?? "", suffix: description["suffix"] as? String ?? ""))
            rule.blockedReasons = top.map { "Top-level option requires manual migration: " + $0 }
            if (object["search_method"] as? String ?? "fnmatch") != "fnmatch" { rule.blockedReasons.append("Only fnmatch criteria can be migrated; rewrite regular expressions.") }
            for (field, value) in (description["criteria"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) {
                if recognized.contains(field), let value = value as? String {
                    rule.conditions.append(MatchCondition(field: field, operation: "glob", value: value, caseSensitive: object["case_sensitive"] as? Bool ?? true))
                } else { rule.blockedReasons.append("Rewrite criterion \(field) against DICOM headers; sidecar values/units may differ.") }
            }
            let custom = (description["custom_entities"] as? [String])?.joined(separator: "_") ?? description["custom_entities"] as? String
            if let custom {
                for token in custom.split(separator: "_") {
                    let pieces = token.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                    if pieces.count == 2 { rule.output.entities[String(pieces[0])] = String(pieces[1]) }
                    else { rule.blockedReasons.append("Entity requires manual migration: " + token) }
                }
            } else if description["custom_entities"] != nil { rule.blockedReasons.append("Unsupported custom_entities format.") }
            if let changes = description["sidecar_changes"] as? [String: Any] {
                for (key, value) in changes {
                    if ["IntendedFor", "B0FieldIdentifier", "B0FieldSource"].contains(key) { rule.blockedReasons.append("Recreate \(key) in Associations before enabling this rule.") }
                    else { rule.sidecarOverrides[key] = try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])) }
                }
            } else if description["sidecar_changes"] != nil { rule.blockedReasons.append("sidecar_changes must be an object.") }
            for key in Set(description.keys).subtracting(["id", "datatype", "suffix", "criteria", "custom_entities", "sidecar_changes"]).sorted() { rule.blockedReasons.append("Unsupported description option: " + key) }
            if rule.conditions.isEmpty { rule.blockedReasons.append("Add at least one supported DICOM header criterion.") }
            config.rules.append(rule)
            notices += rule.blockedReasons.map { rule.name + ": " + $0 }
        }
        return EngineResponse(config: config, notices: notices)
    }
}
