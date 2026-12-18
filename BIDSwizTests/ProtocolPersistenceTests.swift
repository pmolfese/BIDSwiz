// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Testing

@Suite("Protocol save, reload and migration")
struct ProtocolPersistenceTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    @Test("A saved BIDSwiz protocol reopens with its rules, echo policy and physiology timing")
    func nativeRoundTrip() throws {
        let (_, original) = ReviewFixture.anatomicalStudy()
        var config = original
        config.matchBlipEchoes = false
        config.exportPhysiology = false
        config.physiologyTiming = PhysioTiming(frequency: 75, start: 0)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Study protocol.bidswiz.json")
        try JSONEncoder().encode(config).write(to: file, options: .atomic)
        let loaded = try #require(NativeConfiguration.load(Data(contentsOf: file)).config)
        #expect(loaded.rules == config.rules)
        #expect(!loaded.matchBlipEchoes)
        #expect(loaded.enabledPhysiologyTiming == nil)
        #expect(loaded.recordingTiming.frequency == 75 && loaded.recordingTiming.start == 0)
    }

    @Test("A legacy protocol enables echo matching and estimates physiology timing from the scan")
    func legacyDefaults() throws {
        let data = Data(#"{"schemaVersion":1,"rules":[]}"#.utf8)
        let config = try #require(NativeConfiguration.load(data).config)
        #expect(config.matchBlipEchoes)
        let defaults = try #require(config.enabledPhysiologyTiming)
        let fixture = try PhysiologyFixture()
        let target = try #require(fixture.targets.first)
        let timing = target.settings(defaults)
        #expect(timing.frequency == 50)
        #expect(defaults.start == nil)
        #expect(timing.start == -2.5)
    }

    @Test("Same-header OR conditions survive dcm2bids migration")
    func sameHeaderAlternatives() throws {
        let (workspace, _) = ReviewFixture.anatomicalStudy()
        var rule = MappingRule(conditions: [MatchCondition(value: "MPRAGE1"), MatchCondition(value: "MPRAGE2")])
        rule.matchAnyCondition = true
        let external = try NativeDcm2BidsExport.make(ProtocolConfiguration(rules: [rule]), workspace: ImportWorkspace())
        #expect(external.descriptions.count == 1)
        let config = try #require(NativeConfiguration.load(external.encoded()).config)
        let migrated = try #require(config.rules.first)
        #expect(migrated.blockedReasons.isEmpty)
        #expect(workspace.series.filter { NativeRules.matches(migrated, $0) }.map(\.name) == ["MPRAGE1", "MPRAGE2"])

        rule.conditions[1] = MatchCondition(field: "Modality", value: "MR")
        #expect(throws: (any Error).self) {
            try NativeDcm2BidsExport.make(ProtocolConfiguration(rules: [rule]), workspace: workspace)
        }
    }

    @Test("Saving a standalone dcm2bids protocol preserves the echo criterion and readable usage")
    func externalRoundTrip() throws {
        let input = Data(#"{"descriptions":[{"datatype":"func","suffix":"bold","echo":3,"custom_entities":["task-rest","acq-me","echo"],"criteria":{"SeriesDescription":"rest*","EchoNumber":4}}]}"#.utf8)
        let config = try #require(NativeConfiguration.load(input).config)
        let external = try NativeDcm2BidsExport.make(config, workspace: ImportWorkspace())
        let row = try #require(external.descriptions.first)
        #expect(row.criteria["EchoNumber"] == .number(4))
        #expect(row.custom_entities == ["task-rest", "acq-me", "echo-4"])

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Study protocol.dcm2bids.json")
        try ExternalCommand.dcm2bids.save(external.encoded(), to: file, companion: nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [file.lastPathComponent])
        let data = try Data(contentsOf: file)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(ExternalCommand.dcm2bids.example))
        #expect(!text.contains(#"\/"#))
        let decoder = JSONDecoder()
        let expected = try decoder.decode(JSONValue.self, from: JSONEncoder().encode(external))
        #expect(try decoder.decode(JSONValue.self, from: data) == expected)
        let reopened = try #require(NativeConfiguration.load(data).config?.rules.first)
        #expect(reopened.blockedReasons.isEmpty)
    }

    @Test("Unsupported sidecar criteria block the migrated rule")
    func unsupportedCriterion() throws {
        let input = Data(#"{"descriptions":[{"datatype":"anat","suffix":"T1w","criteria":{"SeriesDescription":"MPRAGE*","EchoTime":3}}]}"#.utf8)
        let rule = try #require(NativeConfiguration.load(input).config?.rules.first)
        #expect(rule.blockedReasons.contains { $0.contains("EchoTime") })
    }
}
