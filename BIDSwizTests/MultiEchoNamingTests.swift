// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Testing

@Suite("Multi-echo naming")
struct MultiEchoNamingTests {
    private let workspace = ReviewFixture.echoStudy()

    @Test("An excluded echo keeps the next acquisition's run number stable")
    func excludedEcho() {
        let rows = NativeRules.assess(workspace, ProtocolConfiguration())
        #expect(rows.prefix(4).map(\.status) == ["Included", "Excluded", "Included", "Included"])
        #expect(rows[0].preview.contains("run-01_echo-1"))
        #expect(rows[3].preview.contains("run-02_echo-2"))
        #expect(rows.prefix(4).allSatisfy { !$0.preview.contains("_dir-") && !$0.preview.contains("_part-") })
        #expect(rows.suffix(2).allSatisfy { $0.preview.contains("_dir-jneg_epi.") && !$0.preview.contains("_part-") })
    }

    @Test("One wildcard rule resolves the echo family and omits missing optional entities")
    func wildcardEntities() {
        let rule = ReviewFixture.echoRule
        let bold = NativeRules.assess(workspace, ProtocolConfiguration(rules: [rule])).prefix(4)
        #expect(bold.allSatisfy { $0.ruleID == rule.id && !$0.preview.contains("*") && $0.output?.entities["rec"] == nil })
    }

    @Test("Filename explanations retain echo identity and the acquired direction after an edit")
    func filenameReasons() throws {
        var study = workspace
        let schema = try #require(study.filenameSchema)
        let original = NativeRules.assess(study, ProtocolConfiguration())
        let tokens = schema.reasons(record: original[0], series: study.series[0], rule: nil).map(\.token)
        #expect(tokens.contains("echo-1") && tokens.contains("Omitted part-mag"))
        let last = study.series.count - 1
        let reasons = schema.reasons(record: original[last], series: study.series[last], rule: nil)
        #expect(reasons.contains { $0.token == "acq-echo2" && $0.detail.contains("echo 2") })

        let blip = ReviewFixture.blipRule
        for i in study.series.indices where study.series[i].sourceSeriesID == "reverse" {
            study.series[i].filenameLabels = ["dir": "blip", "acq": "me"]
        }
        let renamed = NativeRules.assess(study, ProtocolConfiguration(rules: [ReviewFixture.echoRule, blip]))
        #expect(renamed.suffix(2).allSatisfy { $0.preview.contains("_dir-blip_epi.") && $0.ruleID == blip.id })
        #expect(Set(renamed.suffix(2).compactMap { $0.output?.entities["echo"] }) == ["1", "2"])
        let edited = schema.reasons(record: renamed[last], series: study.series[last], rule: blip)
        #expect(edited.contains { $0.token == "acq-meEcho2" && $0.detail.contains("single acquisition label") })
        #expect(edited.contains { $0.token == "dir-blip" && $0.detail.contains("Review") && $0.detail.contains("j-") })
    }

    @Test("Direction and part labels distinguish included scans and respect explicit requests")
    func componentLabels() {
        var study = workspace
        study.series = [workspace.series[0], workspace.series[2]]
        for i in study.series.indices { study.series[i].multiEchoIndex = nil }
        study.series[1].headers["PhaseEncodingDirection"] = "j-"
        let direction = NativeRules.assess(study, ProtocolConfiguration())
        #expect(direction[0].preview.contains("_dir-j_bold.") && direction[1].preview.contains("_dir-jneg_bold."))
        study.series[1].headers["PhaseEncodingDirection"] = "j"
        study.series[1].headers["ComplexImageComponent"] = "PHASE"
        let parts = NativeRules.assess(study, ProtocolConfiguration())
        #expect(parts[0].preview.contains("_part-mag_bold.") && parts[1].preview.contains("_part-phase_bold."))
        #expect(parts.allSatisfy { !$0.preview.contains("_dir-") })
        study.series[1].decision = "exclude"
        #expect(NativeRules.assess(study, ProtocolConfiguration())[0].preview.hasSuffix("_task-rest_bold.nii.gz"))
        study.series[0].override = BIDSAssignment(datatype: "func", suffix: "bold",
                                                  entities: ["task": "rest", "acq": "fast", "part": "*", "dir": "AP"])
        #expect(NativeRules.assess(study, ProtocolConfiguration())[0].preview.contains("_acq-fast_dir-AP_part-mag_bold."))
    }

    @Test("An existing fieldmap echo reserves its run for the whole blip family")
    func existingFieldmapEcho() throws {
        var study = workspace
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let image = directory.appendingPathComponent("sub-001/ses-01/fmap/sub-001_ses-01_acq-echo8_dir-jneg_run-01_epi.nii.gz")
        try FileManager.default.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data().write(to: image)
        study.outputDirectory = directory.path
        let rows = NativeRules.assess(study, ProtocolConfiguration())
        #expect(rows.suffix(2).allSatisfy { $0.preview.contains("_run-02_") && !$0.preview.contains("_echo-") })
    }
}
