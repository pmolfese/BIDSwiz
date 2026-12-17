//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation

enum NativeHeuDiConvExport {
    private struct Rule: Encodable {
        let description: NativeDcm2BidsExport.Description
        let ruleID: String
        let echo: String?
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
        let mappings = try NativeDcm2BidsExport.make(config, workspace: workspace, exportAutomaticBlips: false)
        let plan = Plan(name: config.name, version: workspace.targetBIDSVersion, sensitive: mappings.case_sensitive,
                        rules: mappings.descriptions.map { Rule(description: $0, ruleID: $0.ruleID, echo: $0.echo) },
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
