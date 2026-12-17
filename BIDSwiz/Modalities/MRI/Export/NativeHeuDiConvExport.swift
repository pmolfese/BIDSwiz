//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation

enum NativeHeuDiConvExport {
    private struct Rule: Encodable {
        let ruleID: String
        let criteria: [String: JSONValue]
        let datatype: String
        let suffix: String
        let referenceEchoTimesMS: [String: Int]
        let allowEcho: Bool
        let echo: String?
        let variants: [Variant]
        let sidecar: [String: JSONValue]
    }
    private struct Variant: Encodable {
        let when: [String: JSONValue]
        let entities: [String: String]
    }
    private struct Plan: Encodable {
        let name: String
        let version: String
        let sensitive: Bool
        let rules: [Rule]
        let recipes: [AssociationRecipe]
        let matchBlipEchoes: Bool
        let autoBlips: Bool
        let order: [String]
    }

    static func make(_ config: ProtocolConfiguration, workspace: ImportWorkspace) throws -> String {
        let mappings = try NativeDcm2BidsExport.make(config, workspace: workspace, forHeuristic: true)
        let variants = Dictionary(grouping: mappings.descriptions, by: \.ruleID)
        let rules = config.rules.compactMap { rule -> Rule? in
            guard let rows = variants[rule.id], let first = rows.first else { return nil }
            let names = rows.map { row in
                let entities = Dictionary(uniqueKeysWithValues: row.custom_entities.map { token in
                    let pair = token.split(separator: "-", maxSplits: 1)
                    return (String(pair[0]), String(pair[1]))
                })
                return Variant(when: row.namingCriteria, entities: entities)
            }
            // Only use this fallback for rules observed exclusively on numbered echoes.
            // A later visit may contain a subset, so ranking its remaining times can shift the indices.
            let examples = workspace.series.filter { NativeRules.matches(rule, $0) }
            var reference: [String: Int] = [:]
            if examples.allSatisfy({ $0.multiEchoIndex != nil && $0.headers["EchoTime"] != nil }) {
                for (ms, scans) in Dictionary(grouping: examples, by: { $0.headers["EchoTime"]! }) {
                    let echoes = Set(scans.compactMap(\.multiEchoIndex))
                    if echoes.count == 1 { reference[ms] = echoes.first }
                }
            }
            return Rule(ruleID: rule.id, criteria: first.matchCriteria, datatype: first.datatype, suffix: first.suffix,
                        referenceEchoTimesMS: reference, allowEcho: workspace.filenameSchema?.rule(for: rule.output)?.entities["echo"] != nil,
                        echo: first.echo, variants: names, sidecar: rule.sidecarOverrides)
        }
        let plan = Plan(name: config.name, version: workspace.targetBIDSVersion, sensitive: mappings.case_sensitive,
                        rules: rules,
                        recipes: config.associationRules, matchBlipEchoes: config.matchBlipEchoes, autoBlips: workspace.autoAssociateBlips != false,
                        order: workspace.filenameSchema?.entityOrder ?? NativeRules.entityOrder)
        guard let url = Bundle.main.url(forResource: "heudiconv.py", withExtension: "template") else {
            throw Engine.engineError("The HeuDiConv template is missing from the app bundle.")
        }
        let template = try String(contentsOf: url, encoding: .utf8)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // JSON strings use double quotes. Escape apostrophes as JSON unicode escapes
        // so even quoted scanner text stays data inside the Python raw string.
        let json = String(decoding: try encoder.encode(plan), as: UTF8.self)
            .replacingOccurrences(of: "'", with: "\\u0027")
        return template.replacingOccurrences(of: "__BIDSWIZ_COMMAND__", with: ExternalCommand.heudiconv.example)
            .replacingOccurrences(of: "__BIDSWIZ_PLAN__", with: json)
    }
}
