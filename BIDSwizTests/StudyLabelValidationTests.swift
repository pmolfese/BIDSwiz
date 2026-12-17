// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Testing

@Suite("Participant and session label validation")
struct StudyLabelValidationTests {
    @Test("A suggested participant label passes preflight with an empty session")
    func optionalSession() throws {
        var (workspace, config) = ReviewFixture.anatomicalStudy()
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: output) }
        workspace.outputDirectory = output.path
        workspace.studies[0].session = ""

        let records = NativeRules.assess(workspace, config)
        #expect(!workspace.studies[0].labelsEdited)
        #expect(NativeConversion.studyLabelIssues(workspace, records).isEmpty)
        _ = try NativeConversion.preflight(workspace, config, records)
    }

    @Test("An empty participant label flags the included study")
    func missingParticipant() {
        var (workspace, config) = ReviewFixture.anatomicalStudy()
        workspace.studies[0].participant = ""
        workspace.studies[0].session = ""

        let issues = NativeConversion.studyLabelIssues(workspace, NativeRules.assess(workspace, config))
        #expect(Set(issues.keys) == [workspace.studies[0].id])
    }

    @Test("Matching participant and session labels flag both included studies")
    func duplicateAssignments() {
        var (workspace, config) = ReviewFixture.anatomicalStudy()
        var duplicate = workspace.studies[0]
        duplicate.id += "-copy"
        workspace.studies.append(duplicate)
        workspace.series[0].studyID = duplicate.id

        let issues = NativeConversion.studyLabelIssues(workspace, NativeRules.assess(workspace, config))
        #expect(Set(issues.keys) == [workspace.studies[0].id, duplicate.id])
    }
}
