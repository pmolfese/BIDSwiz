//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation

enum NativeBlipAssociations {
    // Scanner descriptions commonly use the target protocol plus "rev blip".
    // Retain geometry, acceleration, TR and other distinguishing tokens.
    private static func protocolKey(_ series: DICOMSeries) -> String {
        let name = series.headers["SeriesDescription"] ?? series.headers["ProtocolName"] ?? series.name
        return name.lowercased().replacingOccurrences(of: #"[^a-z0-9.]+"#, with: " ", options: .regularExpression)
            .split(separator: " ").filter { !["rev", "reverse", "blip", "blips", "ap", "pa", "lr", "rl", "si", "is"].contains($0) }
            .joined(separator: " ")
    }

    static func match(_ workspace: ImportWorkspace, records: [SeriesAssessment], existing: [ScanAssociation], matchEchoes: Bool) -> [ScanAssociation] {
        let included = Dictionary(uniqueKeysWithValues: records.filter { $0.status == "Included" }.map { ($0.id, $0) })
        let reserved = Set(existing.flatMap { $0.targetIDs + $0.sourceIDs })
        let available = workspace.series.filter { !reserved.contains($0.id) }
        let sources = available.filter { row in
            guard let output = included[row.id]?.output else { return false }
            return output.datatype == "fmap" && output.suffix == "epi"
        }
        func echo(_ row: DICOMSeries) -> Int? {
            guard matchEchoes else { return nil }
            return row.multiEchoIndex ?? included[row.id]?.output?.entities["echo"].flatMap(Int.init)
        }
        let families = Dictionary(grouping: sources) { row in
            row.acquisitionID + (echo(row).map { "/echo-\($0)" } ?? "")
        }
        var targets: [String: [String]] = [:]
        for target in available {
            guard let output = included[target.id]?.output, ["bold", "dwi", "sbref"].contains(output.suffix) else { continue }
            let key = protocolKey(target)
            guard !key.isEmpty else { continue }
            let candidates = families.filter { _, rows in
                rows.allSatisfy { source in
                    guard source.studyID == target.studyID, echo(source) == echo(target), protocolKey(source) == key else { return false }
                    if let s = source.headers["PhaseEncodingDirection"], let t = target.headers["PhaseEncodingDirection"] {
                        return ["i", "j", "k"].contains { (s == $0 && t == $0 + "-") || (t == $0 && s == $0 + "-") }
                    }
                    return NativeRules.has(#"\b(rev|reverse|blips?)\b"#, source.name.replacingOccurrences(of: "_", with: " "))
                }
            }
            if candidates.count == 1, let family = candidates.first?.key { targets[family, default: []].append(target.id) }
        }
        return targets.keys.sorted().map { family in
            let rows = families[family]!
            let name = (rows[0].headers["SeriesDescription"] ?? rows[0].name) + (echo(rows[0]).map { " · echo \($0)" } ?? "")
            return ScanAssociation(id: "auto/" + family, name: name,
                                   sourceIDs: rows.map(\.id), targetIDs: targets[family]!)
        }
    }
}
