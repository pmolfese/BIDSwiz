// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

extension NativeEngineTests {
    static func greFieldmapChecks(_ root: URL) throws {
        let work = root.appendingPathComponent("gre")
        let fm = FileManager.default, quiet = NativeProgress { _ in }
        let fixture = try MRIImportFixture(root: work)
        let output = fixture.output
        var config = try fixture.prepareGREFieldmaps()
        var workspace = try fixture.importFieldmapVisit()
        func batch(_ c: ProtocolConfiguration, version: String = "1.11.2", into dir: URL) throws -> [SeriesAssessment] {
            try NativeBatch.convert(input: fixture.input, participant: "01", session: "01", output: dir, config: c,
                                    version: version, converter: fixture.converter.path, cache: work.appendingPathComponent(UUID().uuidString),
                                    progress: quiet).assessments!
        }
        for example in InvalidGRECase.cases {
            do {
                _ = try batch(example.applying(to: config), into: output)
                throw Engine.engineError("Unexpected batch success")
            } catch { try check(error.localizedDescription.contains(example.diagnostic), "Batch reports GRE finding " + example.diagnostic) }
        }
        let remains = try fm.contentsOfDirectory(atPath: output.path)
        try check(remains.isEmpty, "Invalid GRE exports leave no dataset files")

        // Link exactly the estimate inputs selected by the recipe.
        config.associationRules = [AssociationRecipe(name: "Second estimate", sourceRuleIDs: [config.rules[3].id],
                                                       targetRuleIDs: [config.rules[9].id])]
        for (version, unit) in [("1.10.0", "rad/s"), ("1.11.2", "T")] {
            var c = config
            c.rules[9].sidecarOverrides["Units"] = .string(unit)
            workspace.bidsVersion = version
            let plan = NativeRules.assess(workspace, c)
            let dest = work.appendingPathComponent(version)
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            let saved = try batch(c, version: version, into: dest)
            try check(saved.map(\.preview) == plan.map(\.preview) && saved.allSatisfy { fm.fileExists(atPath: dest.appendingPathComponent($0.preview).path) },
                      "Batch publishes exactly the reviewed GRE sets")
            let source = try BOLDTimingEvidence.sidecar(at: dest.appendingPathComponent(saved[3].preview))
            let target = try BOLDTimingEvidence.sidecar(at: dest.appendingPathComponent(saved[9].preview))
            let other = try BOLDTimingEvidence.sidecar(at: dest.appendingPathComponent(saved[0].preview))
            try check(source["B0FieldIdentifier"] == target["B0FieldSource"] && source["B0FieldIdentifier"] != nil &&
                      other["B0FieldIdentifier"] == nil && target["Units"] == .string(unit),
                      "Published links and direct-map units belong to the selected GRE inputs")
        }

        // Finish an existing set using its exact run spelling, read inherited
        // metadata, and require a run selection when two archived estimates fit.
        let existing = try fixture.preparePartialGRE(config, workspace: workspace)
        var partial = existing.config
        let appendReview = existing.workspace
        let inherited = existing.sidecar
        partial.rules[0].output.entities["run"] = "3"
        let destPlan = NativeRules.assess(appendReview, partial)
        try NativeConversion.writeJSON(["Units": "mT"], inherited)
        do {
            _ = try batch(partial, into: output)
            throw Engine.engineError("Unexpected batch success")
        } catch { try check(error.localizedDescription.contains("Hz, rad/s or T"), "Batch checks inherited metadata on an existing companion") }
        try NativeConversion.writeJSON(["Units": "Hz"], inherited)
        let hidden = work.appendingPathComponent("removed-companion.nii")
        let change = NativeProgress { update in
            if update.stage == "Writing associations" { try? fm.moveItem(at: existing.maps[0], to: hidden) }
        }
        do {
            _ = try NativeConversion.convert(workspace: appendReview, config: partial, progress: change)
            throw Engine.engineError("Unexpected successful append")
        } catch { try check(error.localizedDescription.contains("companions changed after Review"), "Publication catches a removed destination companion") }
        try fm.moveItem(at: hidden, to: existing.maps[0])
        let appended = try batch(partial, into: output)
        try check(appended.last!.preview == destPlan.last!.preview && fm.fileExists(atPath: existing.maps[1].path),
                  "Batch appends only to the chosen existing estimate")

        // Review cached good scanner facts; publication must inspect actual staged JSON.
        workspace.outputDirectory = work.appendingPathComponent("staging").path
        try fm.createDirectory(atPath: workspace.outputDirectory, withIntermediateDirectories: true)
        let image = try workspace.series[0].cachedImageURL()
        var altered = try BOLDTimingEvidence.sidecar(at: image)
        altered["EchoTime2"] = .number(0.001)
        try NativeConversion.writeJSON(altered, image.deletingPathExtension().appendingPathExtension("json"))
        try check(NativeRules.assess(workspace, config)[0].status == "Included", "Review uses compact GRE evidence from import")
        do {
            _ = try NativeConversion.convert(workspace: workspace, config: config, progress: quiet)
            throw Engine.engineError("Unexpected native success")
        } catch { try check(error.localizedDescription.contains("later than EchoTime1"), "Locked publication rechecks actual staged GRE echo times") }
        let staged = try fm.contentsOfDirectory(atPath: workspace.outputDirectory)
        try check(staged.isEmpty, "Late GRE failure publishes no partial set")
    }
}
