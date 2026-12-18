//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.


import Foundation

struct NativeFilenameSchema: Decodable {
    struct Rule: Decodable {
        let suffixes: [String]
        let entities: [String: String]
    }
    let bidsVersion: String
    let entityOrder: [String]
    let entityNames: [String: String]
    let suffixNames: [String: String]
    let rules: [String: [Rule]]

    static let preferenceKey = "bidsVersion"
    static let versions = ["1.11.2", "1.10.0"]
    static let defaultVersion = versions[0]
    private final class BundleMarker {}
    static let bundled: [String: Self] = Dictionary(uniqueKeysWithValues: versions.compactMap { version in
        guard let url = Bundle(for: BundleMarker.self).url(forResource: "bids-mri-" + version, withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let schema = try? JSONDecoder().decode(Self.self, from: data), schema.bidsVersion == version else { return nil }
        return (version, schema)
    })

    func rule(for output: BIDSAssignment) -> Rule? {
        rules[output.datatype]?.first { $0.suffixes.contains(output.suffix) }
    }

    struct Reason: Identifiable {
        let token: String
        let detail: String
        var id: String { token }
    }

    func reasons(record: SeriesAssessment, series: DICOMSeries, rule mapping: MappingRule?) -> [Reason] {
        guard let output = record.output, !record.preview.isEmpty, let fileRule = rule(for: output) else { return [] }
        let stem = URL(fileURLWithPath: record.previewStem).lastPathComponent
        let template = series.override ?? mapping?.output
        let source = series.override != nil ? "the override for this scan" : mapping.map { "the protocol rule “\($0.name)”" } ?? "the scanner metadata"
        let suffix = suffixNames[output.suffix] ?? output.suffix
        let tokens = stem.split(separator: "_").map(String.init)
        var reasons = tokens.dropLast().map { token -> Reason in
            let pair = token.split(separator: "-", maxSplits: 1).map(String.init)
            let key = pair.first ?? "", value = pair.last ?? ""
            let edited = series.filenameLabels?[key]
            let requested = edited ?? template?.entities[key]
            let origin = edited == nil ? source : "your filename edit in Review"
            let detail: String
            switch key {
            case "sub": detail = "Participant label assigned to this study."
            case "ses": detail = "Matches the session folder chosen for this study."
            case "acq" where output.encodesEchoInAcquisition && output.entities["echo"] != nil:
                let base = output.entities["acq"].map { "The acquisition label “\($0)” comes from \(origin). " } ?? ""
                detail = base + "BIDSwiz includes echo \(output.entities["echo"]!) in the single acquisition label “\(value)” because this filename pattern has no separate echo entity."
            case "run" where requested.flatMap(Int.init) != Int(value):
                detail = "BIDSwiz assigned this run number to distinguish a repeat or reserve an unused output name."
            case "dir" where series.headers["PhaseEncodingDirection"] != nil:
                let originText = requested != nil && requested != "*" ? "Set by \(origin)." : "Inferred from scanner metadata."
                detail = "\(originText) The scanner sidecar records PhaseEncodingDirection as \(series.headers["PhaseEncodingDirection"]!)."
            case _ where requested != nil && requested != "*": detail = "Set by \(origin)."
            case "echo":
                detail = "Identifies echo \(value) of this acquisition." + (series.headers["EchoTime"].map { " Echo time is \($0) ms." } ?? "")
            case "dir" where output.datatype == "fmap" && output.suffix == "epi":
                detail = "The PEpolar EPI naming convention includes the phase-encoding direction."
            case "part": detail = "Identifies the image component reported by the scanner."
            case "dir": detail = "Direction label inferred from the scanner metadata."
            default: detail = requested == "*" ? "The wildcard in \(source) resolves from this scan’s metadata." : "Inferred from this scan’s metadata."
            }
            let label = entityNames[key] ?? key
            let required = fileRule.entities[key] == "required" ? " (required)" : ""
            return Reason(token: token, detail: "\(label)\(required). \(detail)")
        }
        reasons.append(Reason(token: output.suffix, detail: "\(suffix) in the \(output.datatype) folder, assigned from \(source)."))
        let values = NativeRules.entityValues(series)
        if fileRule.entities["part"] != nil, output.entities["part"] == nil, values["part"] == "mag" {
            reasons.append(Reason(token: "Omitted part-mag", detail: "Magnitude is the only included component for this assignment."))
        }
        if fileRule.entities["dir"] != nil, output.entities["dir"] == nil, let direction = values["dir"] {
            reasons.append(Reason(token: "Omitted dir-\(direction)", detail: "The direction label is optional and adds no distinction among these included scans."))
        }
        return reasons
    }
}

extension ImportWorkspace {
    var targetBIDSVersion: String { bidsVersion ?? NativeFilenameSchema.defaultVersion }
    var filenameSchema: NativeFilenameSchema? { NativeFilenameSchema.bundled[targetBIDSVersion] }
}
