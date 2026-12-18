//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation

enum ReviewFixture {
    static let studyID = "1.2.826.0.1.3680043.10.543.100"

    static func workspace() -> ImportWorkspace {
        ImportWorkspace(studies: [StudyAssignment(id: studyID, date: "", description: "", patientID: "",
                                                  participant: "001", session: "01", labelsEdited: false)])
    }

    static func series(_ number: Int, _ name: String) -> DICOMSeries {
        var row = DICOMSeries(id: "test-\(number)", studyID: studyID, number: String(number), name: name,
                              headers: ["SeriesDescription": name, "ProtocolName": "SHARED_STUDY_PROTOCOL",
                                        "ImageType": "ORIGINAL\\PRIMARY\\M\\ND"],
                              warnings: [], decision: "rule", reason: "", volumeCount: 1, volumeEvidence: "Test fixture",
                              boldTiming: BOLDTimingEvidence(dimensions: [1, 1, 1, 1], headerTRSeconds: 2, metadata: ["RepetitionTime": .number(2)]))
        row.suggestion = NativeRules.guess(row)
        return row
    }

    static func anatomicalStudy() -> (ImportWorkspace, ProtocolConfiguration) {
        var study = workspace()
        var config = ProtocolConfiguration()
        for (index, name) in ["MPRAGE1", "MPRAGE2", "T2_AX3", "T2_AX4", "LOCALIZER"].enumerated() {
            let row = series(index + 1, name)
            study.series.append(row)
            config.rules.append(MappingRule(id: row.number, name: name, conditions: [MatchCondition(value: name)],
                                            action: name == "LOCALIZER" ? "exclude" : "include",
                                            output: BIDSAssignment(suffix: index < 2 ? "T1w" : "T2w", entities: ["run": "1"])))
        }
        return (study, config)
    }

    static func echoStudy() -> ImportWorkspace {
        var workspace = Self.workspace()
        workspace.series = (1...2).map { echo in
            var row = series(1, "rest BOLD")
            row.sourceSeriesID = row.id
            row.id += "-echo-\(echo)"
            row.headers["EchoNumbers"] = String(echo)
            row.headers["EchoTime"] = String(echo * 10)
            row.multiEchoIndex = echo
            return row
        }
        var rows = workspace.series
        rows[1].decision = "exclude"
        for original in workspace.series {
            var copy = original
            copy.id += "-repeat"
            copy.sourceSeriesID = "repeat"
            copy.number = "2"
            rows.append(copy)
        }
        workspace.series = rows
        var sources = Array(rows.prefix(2))
        for i in sources.indices {
            sources[i].id += "-blip"
            sources[i].sourceSeriesID = "reverse"
            sources[i].name = "rest BOLD rev blip"
            sources[i].headers["SeriesDescription"] = sources[i].name
            sources[i].headers["PhaseEncodingDirection"] = "j-"
            sources[i].decision = "rule"
            sources[i].suggestion = NativeRules.guess(sources[i])
        }
        for i in workspace.series.indices { workspace.series[i].headers["PhaseEncodingDirection"] = "j" }
        workspace.series += sources
        return workspace
    }

    static func overlappingBlips(addEchoEstimate: Bool) -> ImportWorkspace {
        var study = echoStudy()
        let me = Array(study.series.suffix(2)), target = study.series[0]
        var fast = me[0]
        fast.id = "fast-blip"
        fast.sourceSeriesID = fast.id
        fast.number = "3"
        fast.multiEchoIndex = nil
        fast.headers.removeValue(forKey: "EchoNumbers")
        fast.headers.removeValue(forKey: "EchoTime")
        study.series = [fast] + me + [target]
        study.autoAssociateBlips = false
        study.associations = [ScanAssociation(name: "Fast", sourceIDs: [fast.id], targetIDs: [target.id])]
        if addEchoEstimate {
            study.associations.append(ScanAssociation(name: "ME", sourceIDs: [me[0].id], targetIDs: [target.id]))
        }
        return study
    }

    static var echoRule: MappingRule {
        MappingRule(conditions: [MatchCondition(value: "rest BOLD")],
                    output: BIDSAssignment(datatype: "func", suffix: "bold", entities: ["echo": "*", "task": "*", "rec": "*"]))
    }

    static var blipRule: MappingRule {
        MappingRule(name: "Rest Blip (e1)", exportIDLabel: "Original blip",
                    conditions: [MatchCondition(value: "rest BOLD rev blip")],
                    output: BIDSAssignment(datatype: "fmap", suffix: "epi", entities: ["echo": "*", "dir": "*"]))
    }

    static func recordingStudy(in root: URL) throws -> (ImportWorkspace, ProtocolConfiguration) {
        var workspace = Self.workspace()
        let single = series(4, "rest BOLD")
        let echoes = (1...4).map { index in
            var row = series(6, "rest BOLD")
            row.id += "-echo-\(index)"
            row.sourceSeriesID = "multi"
            row.multiEchoIndex = index
            return row
        }
        workspace.series = [single] + echoes
        let rule = MappingRule(conditions: [MatchCondition(value: single.name)],
                               output: BIDSAssignment(datatype: "func", suffix: "bold", entities: ["task": "rest"]))
        let config = ProtocolConfiguration(rules: [rule], physiologyTiming: PhysioTiming(frequency: 50, start: 0))
        var recordings: [PhysioRecording] = []
        for family in [single.acquisitionID, "multi"] {
            for channel in ["cardiac", "respiratory"] {
                let name = family + "-" + channel + ".1D"
                let file = root.appendingPathComponent(name)
                try Data("1\n2\n".utf8).write(to: file)
                recordings.append(PhysioRecording(acquisitionID: family, channel: channel, file: file, originalName: name, sampleCount: 2))
            }
        }
        workspace.physiology = recordings
        return (workspace, config)
    }
}
