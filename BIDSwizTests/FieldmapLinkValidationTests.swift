// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Testing

@Suite("Fieldmap link validation")
final class FieldmapLinkValidationTests {
    private let fixture: MRIImportFixture
    private var workspace: ImportWorkspace
    private var config: ProtocolConfiguration

    init() throws {
        let fixture = try MRIImportFixture()
        self.fixture = fixture
        config = try fixture.prepareLinkedFieldmaps()
        workspace = try fixture.importFieldmapVisit()
        try #require(workspace.series.count == 3)
    }

    @Test("Review accepts two echoes sharing an estimate and flags malformed or dangling links")
    func linkMetadata() throws {
        let reviewed = NativeRules.assess(workspace, config)
        try #require(reviewed.allSatisfy { $0.status == "Included" })
        for example in InvalidFieldmapLink.cases(target: reviewed[2].preview) {
            let rows = NativeRules.assess(workspace, example.applying(to: config))
            #expect(rows.contains { $0.status == "Needs review" && $0.issues.contains { $0.contains(example.diagnostic) } },
                    "Expected \(example.diagnostic) for \(example.key) = \(example.value)")
        }
    }

    @Test("A stale selected target routes its source to Fieldmap associations")
    func staleSelection() {
        config.associationRules = []
        workspace.associations = [ScanAssociation(name: "Broken selection", sourceIDs: [workspace.series[0].id], targetIDs: ["missing"])]
        let source = NativeRules.assess(workspace, config)[0]
        #expect(source.status == "Needs review")
        #expect(source.availableForAssociation)
        #expect(source.reviewSteps?.contains { $0.target == "associations" } == true)
    }

    @Test("Inherited links resolve legacy relative paths across visits within a participant")
    func inheritedLinks() throws {
        let previousTarget = "ses-01/func/sub-01_ses-01_task-rest_bold.nii"
        try fixture.existingImage("sub-01/" + previousTarget)
        try fixture.existingImage("sub-01/ses-01/fmap/sub-01_ses-01_dir-PA_epi.nii",
                                  metadata: ["B0FieldIdentifier": .string("first-visit")])
        workspace.studies[0].session = "03"
        config.associationRules = []
        config.rules[1].sidecarOverrides["B0FieldSource"] = .string("first-visit")
        let inherited = fixture.output.appendingPathComponent("sub-01/ses-03_epi.json")
        try NativeConversion.writeJSON(["IntendedFor": previousTarget], inherited)
        #expect(NativeRules.assess(workspace, config).allSatisfy { $0.status == "Included" })
        try NativeConversion.writeJSON(["IntendedFor": "bids::sub-01/missing.nii"], inherited)
        #expect(NativeRules.assess(workspace, config)[0].issues.contains { $0.contains("does not resolve") })
    }

    @Test("Another participant cannot supply the field identifier")
    func participantScope() throws {
        try fixture.existingImage("sub-02/fmap/sub-02_dir-PA_epi.nii", metadata: ["B0FieldIdentifier": .string("other-only")])
        config.associationRules = []
        config.rules[1].sidecarOverrides["B0FieldSource"] = .string("other-only")
        let target = NativeRules.assess(workspace, config)[2]
        #expect(target.status == "Needs review")
        #expect(target.issues.contains { $0.contains("no B0FieldIdentifier") })
    }

    private func plannedLinks() throws -> (links: FieldmapLinks, source: String, images: [String: String]) {
        let plan = NativeRules.assess(workspace, config)
        let images = Dictionary(uniqueKeysWithValues: plan.map { ($0.id, $0.preview) })
        let groups = try NativeConversion.resolvedAssociations(workspace, config, plan)
        return (try FieldmapLinks(groups: groups, images: images), plan[0].preview, images)
    }

    @Test("An independent image cannot claim the identifier of a shared estimate")
    func conflictingOwner() throws {
        let plan = try plannedLinks()
        let metadata = try #require(plan.links.generated[plan.source])
        let identifier = try #require(FieldmapLinks.strings("B0FieldIdentifier", in: metadata).first)
        try fixture.existingImage("sub-01/ses-02/fmap/sub-01_ses-02_dir-PA_epi.nii",
                                  metadata: ["B0FieldIdentifier": .string(identifier)])
        #expect(NativeRules.assess(workspace, config)[0].issues.contains { $0.contains("outside the selected estimate") })
    }

    @Test("An existing target URI must agree with the selected run and estimate")
    func wrongTarget() throws {
        let plan = try plannedLinks()
        let previous = "sub-01/ses-01/func/sub-01_ses-01_task-rest_run-12_bold.nii"
        try fixture.existingImage(previous, metadata: ["B0FieldSource": .string("earlier-estimate")])
        var local = plan.links.generated
        local[plan.source]?["IntendedFor"] = .string("bids::" + previous)
        #expect(plan.links.issues(local: local, output: fixture.output.path)[plan.source]?.contains("differs from the selected association") == true)
        let manual = try FieldmapLinks(groups: [], images: plan.images)
        #expect(manual.issues(local: local, output: fixture.output.path)[plan.source]?.contains("different estimate") == true)
    }

    @Test("A PEpolar image can use its own estimates when every B0FieldSource resolves")
    func selfCorrection() throws {
        let plan = try plannedLinks()
        let manual = try FieldmapLinks(groups: [], images: plan.images)
        let ids: JSONValue = .array([.string("shared"), .string("second")])
        var meta: FieldmapLinks.Metadata = ["B0FieldIdentifier": ids, "B0FieldSource": ids, "IntendedFor": .string("bids::" + plan.source)]
        #expect(manual.issues(local: [plan.source: meta], output: fixture.output.path).isEmpty)
        meta["B0FieldSource"] = .array([.string("shared"), .string("missing")])
        #expect(manual.issues(local: [plan.source: meta], output: fixture.output.path)[plan.source]?.contains("missing") == true)
    }
}
