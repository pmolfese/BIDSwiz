// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

extension MRIImportFixture {
    func prepareLinkedFieldmaps() throws -> ProtocolConfiguration {
        let epi = BIDSAssignment(datatype: "fmap", suffix: "epi", entities: ["dir": "PA", "run": "1"])
        let bold = BIDSAssignment(datatype: "func", suffix: "bold", entities: ["task": "rest", "run": "1"])
        let config = ProtocolConfiguration(rules: [
            MappingRule(id: "blip", conditions: [MatchCondition(value: "TOPUP")], output: epi),
            MappingRule(id: "rest", conditions: [MatchCondition(value: "rest")], output: bold)
        ], associationRules: [AssociationRecipe(id: "shared", name: "Shared estimate", sourceRuleIDs: ["blip"], targetRuleIDs: ["rest"])])
        let stems = ["1.2_3.1_image_e1", "1.2_3.1_image_e2", "1.2_3.2_image"]
        for (i, stem) in stems.enumerated() {
            let isBlip = i < 2
            try ImageFixture.timingImage(shape: isBlip ? [1, 1, 1] : [1, 1, 1, 2]).write(to: images.appendingPathComponent(stem + ".nii"))
            let meta: FieldmapLinks.Metadata = ["Modality": .string("MR"), "SeriesDescription": .string(isBlip ? "TOPUP" : "rest"),
                "SeriesNumber": .number(isBlip ? 1 : 2), "PhaseEncodingDirection": .string(isBlip ? "j-" : "j"),
                "TotalReadoutTime": .number(0.04), "RepetitionTime": .number(2), "EchoTime": .number(Double(i + 1) * 0.01)]
            try NativeConversion.writeJSON(meta, images.appendingPathComponent(stem + ".json"))
        }
        return config
    }

    func prepareGREFieldmaps() throws -> ProtocolConfiguration {
        let roles = [["phasediff", "magnitude1"], ["magnitude2", "phasediff", "magnitude1"],
                     ["phase1", "phase2", "magnitude1", "magnitude2"], ["fieldmap", "magnitude"]]
        var config = ProtocolConfiguration()
        for (estimate, suffixes) in roles.enumerated() {
            for (i, suffix) in suffixes.enumerated() {
                let description = "GRE \(estimate) \(suffix)"
                let acquisition = ["repeated", "repeated", "separate", "direct"][estimate]
                let template = BIDSAssignment(datatype: "fmap", suffix: suffix, entities: ["acq": acquisition, "echo": "*"])
                config.rules.append(MappingRule(name: description, conditions: [MatchCondition(value: description)], output: template))
                let file = images.appendingPathComponent("1.2_3.\(estimate)_image_\(i)")
                try ImageFixture.timingImage(shape: [2, 2, 2]).write(to: file.appendingPathExtension("nii"))
                let echo = suffix.hasSuffix("2") ? 2 : 1
                var meta: [String: JSONValue] = ["Modality": .string("MR"), "SeriesDescription": .string(description),
                    "SeriesNumber": .number(Double(estimate + 1)), "EchoNumber": .number(Double(echo))]
                switch suffix {
                case "phasediff":
                    meta["EchoTime1"] = .number(0.004)
                    meta["EchoTime2"] = .number(estimate == 0 ? 0.0041 : 0.014)
                case "phase1", "phase2": meta["EchoTime"] = .number(0.004 * Double(echo))
                case "fieldmap": meta["Units"] = .string("Hz")
                default: break
                }
                try NativeConversion.writeJSON(meta, file.appendingPathExtension("json"))
            }
        }
        return config
    }

    func importFieldmapVisit() throws -> ImportWorkspace {
        var workspace = try importWorkspace()
        workspace.studies[0].participant = "01"
        workspace.studies[0].session = "01"
        return workspace
    }

    @discardableResult
    func existingImage(_ relativePath: String, metadata: FieldmapLinks.Metadata = [:]) throws -> URL {
        let image = output.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ImageFixture.timingImage(shape: [1, 1, 1]).write(to: image)
        if !metadata.isEmpty {
            try NativeConversion.writeJSON(metadata, image.deletingPathExtension().appendingPathExtension("json"))
        }
        return image
    }

    func preparePartialGRE(_ config: ProtocolConfiguration, workspace: ImportWorkspace) throws
        -> (workspace: ImportWorkspace, config: ProtocolConfiguration, maps: [URL], sidecar: URL) {
        var partial = config
        partial.associationRules = []
        partial.rules = partial.rules.filter { $0.name == "GRE 3 magnitude" }
        var review = workspace
        for i in review.series.indices where review.series[i].headers["SeriesDescription"] != "GRE 3 magnitude" {
            review.series[i].decision = "exclude"
        }
        let maps = try [3, 4].map { run in
            try existingImage("sub-01/ses-01/fmap/sub-01_ses-01_acq-direct_run-\(run)_fieldmap.nii")
        }
        let sidecar = output.appendingPathComponent("acq-direct_fieldmap.json")
        try NativeConversion.writeJSON(["Units": "Hz"], sidecar)
        return (review, partial, maps, sidecar)
    }
}

struct InvalidFieldmapLink {
    let rule: Int
    let key: String
    let value: JSONValue
    let diagnostic: String

    static func cases(target: String) -> [Self] {
        [
            Self(rule: 0, key: "IntendedFor", value: .string("bids::sub-01/ses-01/func/missing.nii.gz"), diagnostic: "does not resolve"),
            Self(rule: 0, key: "IntendedFor", value: .string("bids::sub-02/ses-01/func/other.nii"), diagnostic: "does not resolve"),
            Self(rule: 0, key: "IntendedFor", value: .string("../" + target), diagnostic: "does not resolve"),
            Self(rule: 0, key: "B0FieldIdentifier", value: .array([.string("ok"), .number(2)]), diagnostic: "array of nonempty strings"),
            Self(rule: 1, key: "B0FieldSource", value: .array([]), diagnostic: "array of nonempty strings"),
            Self(rule: 1, key: "B0FieldSource", value: .string("unknown"), diagnostic: "no B0FieldIdentifier")
        ]
    }

    func applying(to config: ProtocolConfiguration) -> ProtocolConfiguration {
        var invalid = config
        invalid.associationRules = []
        invalid.rules[rule].sidecarOverrides[key] = value
        return invalid
    }
}

struct InvalidGRECase: CustomStringConvertible {
    enum Change {
        case metadata(String, String, JSONValue)
        case exclude([String])
    }
    let change: Change
    let diagnostic: String
    var description: String { "\(change) → \(diagnostic)" }

    func applying(to config: ProtocolConfiguration) -> ProtocolConfiguration {
        var invalid = config
        switch change {
        case let .metadata(name, key, value):
            let index = invalid.rules.firstIndex { $0.name == name }!
            invalid.rules[index].sidecarOverrides[key] = value
        case let .exclude(names):
            for i in invalid.rules.indices where names.contains(invalid.rules[i].name) { invalid.rules[i].action = "exclude" }
        }
        return invalid
    }

    static let cases = [
        Self(change: .metadata("GRE 0 phasediff", "EchoTime2", .number(0.002)), diagnostic: "later than EchoTime1"),
        Self(change: .metadata("GRE 0 phasediff", "EchoTime1", .string("0.004")), diagnostic: "positive numeric EchoTime1"),
        Self(change: .metadata("GRE 0 phasediff", "EchoTime1", .number(0)), diagnostic: "positive numeric EchoTime1"),
        Self(change: .metadata("GRE 0 phasediff", "EchoTime2", .number(0.00409)), diagnostic: "allowed range"),
        Self(change: .metadata("GRE 0 phasediff", "EchoTime2", .number(0.015)), diagnostic: "allowed range"),
        Self(change: .metadata("GRE 2 phase2", "EchoTime", .number(0.003)), diagnostic: "later than phase1"),
        Self(change: .metadata("GRE 2 phase1", "EchoTime", .null), diagnostic: "positive numeric EchoTime"),
        Self(change: .metadata("GRE 3 fieldmap", "Units", .string("rad")), diagnostic: "Hz, rad/s or T"),
        Self(change: .exclude(["GRE 2 magnitude2"]), diagnostic: "missing magnitude2"),
        Self(change: .exclude(["GRE 2 phase1"]), diagnostic: "missing phase1"),
        Self(change: .exclude(["GRE 3 magnitude"]), diagnostic: "missing magnitude"),
        Self(change: .exclude(["GRE 0 magnitude1"]), diagnostic: "Ambiguous repeated GRE"),
        Self(change: .exclude(["GRE 1 phasediff", "GRE 1 magnitude1"]), diagnostic: "Ambiguous repeated GRE"),
        Self(change: .exclude(["GRE 1 phasediff", "GRE 1 magnitude1", "GRE 1 magnitude2", "GRE 0 magnitude1"]), diagnostic: "missing magnitude1")
    ]
}
