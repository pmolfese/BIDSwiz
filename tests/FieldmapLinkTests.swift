// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

extension NativeEngineTests {
    static func fieldmapLinkChecks(_ root: URL) throws {
        let fm = FileManager.default
        let work = root.appendingPathComponent("fieldmap-links")
        let fixture = try MRIImportFixture(root: work)
        let output = fixture.output
        let config = try fixture.prepareLinkedFieldmaps()
        let quiet = NativeProgress { _ in }
        func batch(_ session: String, _ protocolConfig: ProtocolConfiguration, _ destination: URL, version: String = "1.11.2") throws -> [SeriesAssessment] {
            try NativeBatch.convert(input: fixture.input, participant: "01", session: session, output: destination, config: protocolConfig,
                                    version: version, converter: fixture.converter.path, cache: work.appendingPathComponent(UUID().uuidString),
                                    progress: quiet).assessments!
        }
        var workspace = try fixture.importFieldmapVisit()
        let reviewed = NativeRules.assess(workspace, config)
        var manual = config
        manual.associationRules = []
        func reject(_ example: InvalidFieldmapLink) throws {
            do {
                _ = try batch("01", example.applying(to: config), output)
                throw Engine.engineError("Unexpected batch success")
            } catch { try check(error.localizedDescription.contains(example.diagnostic), "Batch returns the field-map finding: " + example.diagnostic) }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytesBefore = try encoder.encode(config)
        for example in InvalidFieldmapLink.cases(target: reviewed[2].preview) { try reject(example) }
        let empty = try fm.contentsOfDirectory(atPath: output.path)
        try check(empty.isEmpty, "Failed batch leaves the dataset empty for retry")

        func publishedID(_ rows: [SeriesAssessment], in destination: URL) throws -> String {
            let target = try BOLDTimingEvidence.sidecar(at: destination.appendingPathComponent(rows[2].preview))
            let ids = try FieldmapLinks.strings("B0FieldSource", in: target)
            try check(ids.count == 1, "A target of shared echoes references one estimate")
            for row in rows.prefix(2) {
                let actual = try BOLDTimingEvidence.sidecar(at: destination.appendingPathComponent(row.preview))
                try check(actual["B0FieldIdentifier"] == target["B0FieldSource"] &&
                          actual["IntendedFor"] == .array([.string("bids::" + rows[2].preview)]) &&
                          fm.fileExists(atPath: destination.appendingPathComponent(rows[2].preview).path),
                          "Each published blip echo names the selected target and estimate")
            }
            return ids[0]
        }
        let visit1 = try batch("01", config, output)
        let id1 = try publishedID(visit1, in: output)
        let id2 = try publishedID(batch("02", config, output), in: output)
        let repeatID = try publishedID(batch("01", config, output), in: output)
        try check(Set([id1, id2, repeatID]).count == 3 && id2.hasSuffix("_ses-02"),
                  "Independent visits and repeated estimates within the same visit have distinct IDs")
        let reread = try publishedID(visit1, in: output)
        try check(reread == id1, "An append preserves the earlier visit's exact links")
        let sessionless = work.appendingPathComponent("sessionless")
        try fm.createDirectory(at: sessionless, withIntermediateDirectories: true)
        let id0 = try publishedID(batch("", config, sessionless, version: "1.10.0"), in: sessionless)
        try check(!id0.contains("_ses-"), "Sessionless associations resolve without a session suffix")
        let bytesAfter = try encoder.encode(config)
        try check(bytesBefore == bytesAfter, "Retry, repeat and multiple visits preserve the reusable protocol")

        // A reference may resolve to an earlier visit in this participant, including
        // metadata inherited from a subject sidecar and the legacy relative path form.
        var inherited = manual
        inherited.rules[1].sidecarOverrides["B0FieldSource"] = .string(id1)
        let subject = output.appendingPathComponent("sub-01")
        let inheritedFile = subject.appendingPathComponent("ses-03_epi.json")
        let legacyTarget = String(visit1[2].preview.dropFirst("sub-01/".count))
        try NativeConversion.writeJSON(["IntendedFor": legacyTarget], inheritedFile)
        workspace.studies[0].session = "03"
        let third = try batch("03", inherited, output)
        let thirdMeta = try BOLDTimingEvidence.sidecar(at: output.appendingPathComponent(third[0].preview))
        try check(thirdMeta["IntendedFor"] == nil, "Batch uses inherited links without copying them to every echo")
        try fm.removeItem(at: inheritedFile)

        // Only the other participant owns this identifier.
        try fixture.existingImage("sub-02/fmap/sub-02_dir-PA_epi.nii", metadata: ["B0FieldIdentifier": .string("other-only")])
        try reject(InvalidFieldmapLink(rule: 1, key: "B0FieldSource", value: .string("other-only"), diagnostic: "no B0FieldIdentifier"))

        // Seed an independent input with the next planned identifier. Both
        // source echoes legitimately share it, but this third image must not.
        let future = NativeRules.assess(workspace, config)
        let images = Dictionary(uniqueKeysWithValues: future.map { ($0.id, $0.preview) })
        let groups = try NativeConversion.resolvedAssociations(workspace, config, future)
        let links = try FieldmapLinks(groups: groups, images: images)
        let sourcePath = future[0].preview
        let generatedID = try FieldmapLinks.strings("B0FieldIdentifier", in: links.generated[sourcePath]!)[0]
        let independent = output.appendingPathComponent(visit1[0].preview)
        let independentJSON = independent.deletingPathExtension().appendingPathExtension("json")
        let originalJSON = try Data(contentsOf: independentJSON)
        try NativeConversion.writeJSON(["B0FieldIdentifier": generatedID], independentJSON)
        do {
            _ = try batch("03", config, output)
            throw Engine.engineError("Unexpected batch success")
        } catch { try check(error.localizedDescription.contains("outside the selected estimate"), "Batch rejects ambiguous estimate membership") }
        try originalJSON.write(to: independentJSON)

        // Simulate cached metadata changing after Review took its import snapshot.
        let cached = try workspace.series[2].cachedImageURL()
        var stale = try BOLDTimingEvidence.sidecar(at: cached)
        stale["B0FieldSource"] = .string("lost-estimate")
        try NativeConversion.writeJSON(stale, cached.deletingPathExtension().appendingPathExtension("json"))
        let next = NativeRules.assess(workspace, manual)
        try check(next.allSatisfy { $0.status == "Included" }, "Cached evidence was valid at Review time")
        do {
            _ = try NativeConversion.convert(workspace: workspace, config: manual, progress: quiet)
            throw Engine.engineError("Unexpected successful publication")
        } catch { try check(error.localizedDescription.contains("lost-estimate"), "Locked publication checks the actual staged sidecar") }
        try check(next.allSatisfy { !fm.fileExists(atPath: output.appendingPathComponent($0.preview).path) },
                  "A staging-time failure publishes no new images")
    }
}
