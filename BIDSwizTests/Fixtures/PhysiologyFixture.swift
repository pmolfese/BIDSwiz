// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

final class PhysiologyFixture {
    let directory: URL
    private let source: URL
    private let cache: URL
    var workspace: ImportWorkspace
    let plan: [SeriesAssessment]
    var targets: [NativePhysiology.Target] { NativePhysiology.targets(workspace, plan) }

    init(in parent: URL = FileManager.default.temporaryDirectory) throws {
        directory = parent.appendingPathComponent(UUID().uuidString)
        source = directory.appendingPathComponent("supplementary")
        cache = directory.appendingPathComponent("waveforms")
        for folder in [source, cache] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        workspace = ReviewFixture.workspace()
        var row = ReviewFixture.series(4, "rest BOLD")
        row.headers["RepetitionTime"] = "20"
        row.volumeCount = 3
        row.sourceSeriesID = ReviewFixture.studyID + "/1.2.3"
        row.suggestion = NativeRules.guess(row)
        workspace.series = [row]
        let rule = MappingRule(conditions: [MatchCondition(value: row.name)],
                               output: BIDSAssignment(datatype: "func", suffix: "bold", entities: ["task": "rest", "acq": "fast"]))
        plan = NativeRules.assess(workspace, ProtocolConfiguration(rules: [rule]))
        let file = source.appendingPathComponent("ECG_example_scan_0004_20260101_120000.1D")
        try "1\n-2\n3\n".write(to: file, atomically: true, encoding: .utf8)
        let report = source.appendingPathComponent("scan_0004_20260101_120009")
        try "Study Instance UID: \(ReviewFixture.studyID)\nSeries Instance UID: 1.2.3\n".write(to: report, atomically: true, encoding: .utf8)
        try NativePhysiology.attach([file], cache: cache, workspace: &workspace)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    static let eyeMetadata: [String: JSONValue] = [
        "PhysioType": .string("eyetrack"), "RecordedEye": .string("right"),
        "SamplingFrequency": .number(1000), "StartTime": .number(-0.4),
        "Columns": .array([.string("x_coordinate"), .string("y_coordinate")])
    ]

    func attachEyeRecording() throws -> Int {
        let eye = source.appendingPathComponent("task-rest_recording-eye1_physio.tsv.gz")
        guard let gz = gzopen(eye.path, "wb") else { throw Engine.engineError("Cannot create eye recording fixture") }
        let written = gzputs(gz, "10\t20\n30\t40\n")
        let status = gzclose(gz)
        guard written > 0, status == Z_OK else { throw Engine.engineError("Cannot write eye recording fixture") }
        try NativeConversion.writeJSON(Self.eyeMetadata, eye.deletingPathExtension().deletingPathExtension().appendingPathExtension("json"))
        try NativePhysiology.attach([eye], cache: cache, workspace: &workspace)
        guard let index = workspace.physiology?.firstIndex(where: { $0.channel == "eye1" }) else {
            throw Engine.engineError("Eye recording missing after attach")
        }
        return index
    }
}
