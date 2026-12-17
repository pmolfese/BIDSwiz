// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

enum GREFieldmaps {
    static let keys: Set<String> = ["EchoTime", "EchoTime1", "EchoTime2", "Units"]
    private static let direct: Set<String> = ["fieldmap", "magnitude"]
    private static let difference: Set<String> = ["phasediff", "magnitude1"]
    private static let separate: Set<String> = ["phase1", "phase2", "magnitude1", "magnitude2"]
    private static let suffixes = direct.union(difference).union(separate)

    static func matches(_ output: BIDSAssignment?) -> Bool {
        output?.datatype == "fmap" && suffixes.contains(output?.suffix ?? "")
    }

    // Numbered magnitudes are shared by the two phase methods. A direct map
    // has its own unnumbered magnitude and may coexist in the same directory.
    private struct Member {
        let path: String
        let suffix: String
        let isImage: Bool
        let pool: String
        let runLabel: String?
        var run: Int { runLabel.flatMap(Int.init) ?? 0 } // 0 means no run entity

        init?(_ path: String) {
            guard let ext = [".nii.gz", ".nii", ".json", ".bval", ".bvec"].first(where: path.hasSuffix) else { return nil }
            isImage = ext == ".nii.gz" || ext == ".nii"
            let stem = path.dropLast(ext.count)
            var tokens = stem.split(separator: "_")
            guard let role = tokens.popLast().map(String.init), suffixes.contains(role) else { return nil }
            self.path = path
            suffix = role
            runLabel = tokens.first(where: { $0.hasPrefix("run-") }).map { String($0.dropFirst(4)) }
            pool = tokens.filter { !$0.hasPrefix("run-") }.joined(separator: "_") + (direct.contains(role) ? "/direct" : "/phase")
        }
    }

    private static func required(_ roles: Set<String>) -> Set<String> {
        if !direct.isDisjoint(with: roles) { return direct }
        if roles.contains("phasediff") { return difference }
        return separate
    }

    private static func membershipIssue(_ roles: [String]) -> String? {
        let present = Set(roles)
        if present.count != roles.count || present.contains("phasediff") && !present.isDisjoint(with: ["phase1", "phase2"]) {
            return "Ambiguous GRE estimate. Give independent estimates distinct acq or run labels."
        }
        if present.isSubset(of: ["magnitude1", "magnitude2"]) {
            return "GRE magnitudes need a matching phasediff or both phase1 and phase2."
        }
        let missing = required(present).subtracting(present)
        return missing.isEmpty ? nil : "GRE estimate is missing " + missing.sorted().joined(separator: ", ") + "."
    }

    private static func existing(in directory: String, output: String) throws -> [Member] {
        guard !output.isEmpty else { return [] }
        let root = URL(fileURLWithPath: NSString(string: output).expandingTildeInPath)
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent(directory),
                includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { return [] }
        return try entries.compactMap { url in
            guard let member = Member(directory + "/" + url.lastPathComponent),
                  try url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }
            return member
        }
    }

    private static func report(_ message: String, at i: Int, records: inout [SeriesAssessment], metadata: Bool = false) {
        let step = NativeRules.step(metadata ? "gre-metadata" : "gre-members", message,
            metadata ? "Check the source sidecar, rule overrides and inherited values. Confirm units against the source image."
                     : "Check the selected suffixes and exclusions. Give all members of one estimate matching acquisition and run labels.",
            metadata ? "sidecars" : "override:run", metadata ? "Review sidecar overrides" : "Review scan assignment")
        records[i].status = "Needs review"
        records[i].issues.append(message)
        records[i].reviewSteps?.append(step)
    }

    /// Allocate complete estimates together. Never zip independent suffix lists
    /// by series order: a missing image would shift all subsequent companions.
    static func allocate(_ records: inout [SeriesAssessment], workspace: ImportWorkspace) {
        let indices = records.indices.filter { !records[$0].preview.isEmpty && matches(records[$0].output) }
        let studies = Dictionary(uniqueKeysWithValues: workspace.studies.map { ($0.id, $0) })
        let pools = Dictionary(grouping: indices) { Member(records[$0].preview)!.pool }
        for (pool, observed) in pools {
            let rows = observed.filter { records[$0].status == "Included" }
            guard !rows.isEmpty else { continue }
            let disk: [Member]
            do { disk = try existing(in: (records[rows[0]].preview as NSString).deletingLastPathComponent, output: workspace.outputDirectory).filter { $0.pool == pool } }
            catch { for i in rows { report(error.localizedDescription, at: i, records: &records) }; continue }
            let diskRuns = Dictionary(grouping: disk.filter(\.isImage), by: \.run)
            let requested = Dictionary(grouping: rows) { Member(records[$0].preview)!.run }
            var occupied = Set(disk.map { max(1, $0.run) })
            for run in requested.keys.sorted() {
                let bucket = requested[run]!
                var estimates = [bucket]
                let roles = bucket.map { records[$0].output!.suffix }
                // An excluded echo can still tell us these were independent
                // acquisitions. Do not move its surviving siblings to another map.
                let families = Set(bucket.map { workspace.series[$0].acquisitionID })
                let evidence = observed.filter { families.contains(workspace.series[$0].acquisitionID) && Member(records[$0].preview)!.run == run }
                let repeated = Dictionary(grouping: evidence) { records[$0].output!.suffix }.values.contains { indices in
                    Set(indices.map { workspace.series[$0].acquisitionID }).count > 1
                }
                if repeated || Set(roles).count != roles.count {
                    estimates = Array(Dictionary(grouping: bucket) { workspace.series[$0].acquisitionID }.values)
                    guard estimates.allSatisfy({ membershipIssue($0.map { records[$0].output!.suffix }) == nil }) else {
                        for i in bucket { report("Ambiguous repeated GRE images. Assign each estimate a distinct acq or run before pairing companions.", at: i, records: &records) }
                        continue
                    }
                }
                func firstSeries(_ indices: [Int]) -> (Int, String) {
                    indices.map { (Int(workspace.series[$0].number) ?? 0, workspace.series[$0].id) }.min(by: <)!
                }
                for members in estimates.sorted(by: { firstSeries($0) < firstSeries($1) }) {
                    let roles = members.map { records[$0].output!.suffix }
                    var label: String?
                    if membershipIssue(roles) != nil {
                        let candidates = diskRuns.filter { (run == 0 || $0.key == run) && membershipIssue(roles + $0.value.map(\.suffix)) == nil }
                        if candidates.count > 1 {
                            for i in members { report("Multiple existing GRE estimates match these companions. Select the intended run.", at: i, records: &records) }
                            continue
                        }
                        label = candidates.first?.value.first?.runLabel ?? (run == 0 ? nil : String(format: "%02ld", run))
                    } else if run > 0 || rows.count != members.count || !occupied.isEmpty {
                        var number = max(1, run)
                        while occupied.contains(number) || (number != run && requested[number] != nil) {
                            number = number < Int.max - 1 ? number + 1 : 1
                        }
                        occupied.insert(number)
                        label = String(format: "%02ld", number)
                    }
                    for i in members {
                        let series = workspace.series[i]
                        records[i].output!.entities["run"] = label
                        records[i].preview = NativeRules.stem(studies[series.studyID]!, records[i].output!,
                                            order: workspace.filenameSchema?.entityOrder ?? NativeRules.entityOrder) + series.imageExtension
                    }
                }
            }
        }
    }

    private struct Assessment {
        var members: [String]
        var issue: String?
        var metadataIssue = false
    }

    private static func assess(local: [String: FieldmapLinks.Metadata], output: String) -> [String: Assessment] {
        let planned = local.keys.compactMap(Member.init)
        let root = output.isEmpty ? nil : URL(fileURLWithPath: NSString(string: output).expandingTildeInPath)
        var dataset = FieldmapDataset(root: root, planned: local, keys: keys)
        var result: [String: Assessment] = [:]
        for (directory, rows) in Dictionary(grouping: planned, by: { ($0.path as NSString).deletingLastPathComponent }) {
            do {
                let disk = try existing(in: directory, output: output).filter(\.isImage)
                for (pool, poolRows) in Dictionary(grouping: rows, by: \.pool) {
                    for (run, group) in Dictionary(grouping: poolRows, by: \.run) {
                        let members = group + disk.filter { $0.pool == pool && $0.run == run }
                        let paths = Set(members.map(\.path)).sorted()
                        var assessment = Assessment(members: paths, issue: membershipIssue(members.map(\.suffix)))
                        if Set(members.map(\.runLabel)).count > 1 {
                            assessment.issue = "GRE companion filenames use different spellings for the same run."
                        }
                        if assessment.issue == nil {
                            do { try validate(members, dataset: &dataset) }
                            catch { assessment.issue = error.localizedDescription; assessment.metadataIssue = true }
                        }
                        for member in group { result[member.path] = assessment }
                    }
                }
            } catch { for member in rows { result[member.path] = Assessment(members: [member.path], issue: error.localizedDescription) } }
        }
        return result
    }

    private static func validate(_ members: [Member], dataset: inout FieldmapDataset) throws {
        let files = Dictionary(uniqueKeysWithValues: members.map { ($0.suffix, $0.path) })
        func time(_ key: String, _ meta: FieldmapLinks.Metadata, _ path: String) throws -> Double {
            guard case .number(let t) = meta[key], t.isFinite, t > 0 else {
                throw Engine.engineError("\((path as NSString).lastPathComponent) needs positive numeric \(key) in seconds.")
            }
            return t
        }
        if let path = files["fieldmap"] {
            let meta = try dataset.metadata(path)
            guard case .string(let unit) = meta["Units"], ["Hz", "rad/s", "T"].contains(unit) else {
                throw Engine.engineError("\((path as NSString).lastPathComponent) needs verified Units of Hz, rad/s or T.")
            }
        } else if let path = files["phasediff"] {
            let meta = try dataset.metadata(path)
            let t1 = try time("EchoTime1", meta, path), t2 = try time("EchoTime2", meta, path)
            guard t2 > t1 else { throw Engine.engineError("phasediff EchoTime2 must be later than EchoTime1.") }
            // Allow subtraction roundoff at the inclusive schema boundaries.
            let delta = t2 - t1, tolerance = min(1e-15, t2.ulp)
            guard delta >= 0.0001 - tolerance && delta <= 0.01 + tolerance else {
                throw Engine.engineError("phasediff EchoTime2 − EchoTime1 is \(delta) s. The allowed range is 0.0001 through 0.01 s.")
            }
        } else if let first = files["phase1"], let second = files["phase2"] {
            let t1 = try time("EchoTime", dataset.metadata(first), first)
            let t2 = try time("EchoTime", dataset.metadata(second), second)
            guard t2 > t1 else { throw Engine.engineError("phase2 EchoTime must be later than phase1 EchoTime.") }
        }
    }

    static func review(_ records: inout [SeriesAssessment], workspace: ImportWorkspace, config: ProtocolConfiguration) {
        let indices = records.indices.filter { records[$0].status == "Included" && matches(records[$0].output) && !records[$0].preview.isEmpty }
        var local: [String: FieldmapLinks.Metadata] = [:]
        for i in indices {
            let row = workspace.series[i]
            do {
                let scanner = try row.greMetadata ?? BOLDTimingEvidence.sidecar(at: row.cachedImageURL())
                let overrides = config.rules.first { $0.id == records[i].ruleID }?.sidecarOverrides ?? [:]
                local[records[i].preview] = scanner.merging(overrides) { _, new in new }
            } catch { report(error.localizedDescription, at: i, records: &records, metadata: true) }
        }
        let results = assess(local: local, output: workspace.outputDirectory)
        for i in indices {
            guard let result = results[records[i].preview] else { continue }
            records[i].greMembers = result.members
            if let issue = result.issue { report(issue, at: i, records: &records, metadata: result.metadataIssue) }
        }
    }

    static func checkStaged(records: [SeriesAssessment], local: [String: FieldmapLinks.Metadata], output: String) throws {
        let selected = records.filter { matches($0.output) }
        let paths = Set(selected.map(\.preview))
        let results = assess(local: local.filter { paths.contains($0.key) }, output: output)
        for record in selected {
            guard let result = results[record.preview], result.members == record.greMembers else {
                throw Engine.engineError("GRE companions changed after Review for \(record.preview). Refresh Review before exporting.")
            }
            if let issue = result.issue { throw Engine.engineError(record.preview + ": " + issue) }
        }
    }
}
