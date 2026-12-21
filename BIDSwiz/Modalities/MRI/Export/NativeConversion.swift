//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation
import Darwin

struct AssociationEntry: Identifiable {
    enum ID: Hashable, Codable {
        case current(String), recipe(String), automatic(String), edited(String)

        var scope: String {
            switch self {
            case .current: "Current import"
            case .edited: "Manual"
            case .recipe: "Protocol recipe"
            case .automatic: "Automatic"
            }
        }
    }

    let id: ID
    let name: String
    var groups: [ScanAssociation]
    var issue: String?
    var awaitingRoles = false
    var sourceIDs: Set<String> { Set(groups.flatMap(\.sourceIDs)) }
    var targetIDs: Set<String> { Set(groups.flatMap(\.targetIDs)) }
}

enum NativeConversion {
    static let fm = FileManager.default
    static func associationEntries(_ workspace: ImportWorkspace, _ config: ProtocolConfiguration, _ records: [SeriesAssessment],
                                   inReview: Bool = true) -> [AssociationEntry] {
        let eligible = records.filter { $0.availableForAssociation(inReview: inReview) }
        let byID = Dictionary(uniqueKeysWithValues: workspace.series.map { ($0.id, $0) })
        let plan = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        var entries = workspace.associations.map { $0.orientedEntry(owner: .current($0.id), records: plan, scans: byID) }
        var invalidRecipeGroups: Set<String> = []
        for recipe in config.associationRules {
            var entry = AssociationEntry(id: .recipe(recipe.id), name: recipe.name, groups: [])
            for study in workspace.studies {
                let ids = Set(workspace.series.filter { $0.studyID == study.id }.map(\.id))
                let local = eligible.filter { ids.contains($0.id) }
                let sources = local.filter { !Set($0.matchedRuleIDs).isDisjoint(with: recipe.sourceRuleIDs) }
                let targets = local.filter { !Set($0.matchedRuleIDs).isDisjoint(with: recipe.targetRuleIDs) }
                if targets.isEmpty { continue }
                let validSources = !recipe.sourceRuleIDs.isEmpty && recipe.sourceRuleIDs.allSatisfy({ rule in
                    let scans = sources.filter { $0.matchedRuleIDs.contains(rule) }.compactMap { byID[$0.id] }
                    return scans.count == 1 || (Set(scans.map(\.acquisitionID)).count == 1 &&
                        Set(scans.compactMap(\.echoIndex)).count == scans.count)
                })
                let groupID = recipe.id + "/" + study.id
                if !validSources {
                    invalidRecipeGroups.insert(groupID)
                    entry.issue = "The recipe “\(recipe.name)” needs one source acquisition per source rule in each matching study. Check missing or repeated sources in Fieldmap associations."
                }
                let group = ScanAssociation(id: groupID, name: recipe.name, sourceIDs: sources.map(\.id), targetIDs: targets.map(\.id))
                entry.groups += group.orientedEntry(owner: entry.id, records: plan, scans: byID).groups
            }
            entries.append(entry)
        }
        if workspace.autoAssociateBlips != false {
            let existing = entries.flatMap(\.groups)
            let additions = existing.filter { $0.addedFromReview == true }
            let groups = NativeBlipAssociations.match(workspace, eligible: eligible, existing: existing.filter { $0.addedFromReview != true },
                                                     matchEchoes: config.matchBlipEchoes)
            for var group in groups where workspace.dismissedAutomaticAssociationIDs?.contains(group.id) != true {
                // Pin the requested pairs without stealing the blip from its other automatic targets.
                let pinned = additions.filter { Set($0.sourceIDs) == Set(group.sourceIDs) }.flatMap(\.targetIDs)
                let hidden = Set(pinned).union(workspace.dismissedAutomaticTargets?[group.id] ?? [])
                group.targetIDs.removeAll(where: hidden.contains)
                guard !group.targetIDs.isEmpty else { continue }
                entries.append(AssociationEntry(id: .automatic(group.id), name: group.name, groups: [group]))
            }
        }
        let edits = workspace.associationPairEdits ?? []
        var replacedByGroup: [AssociationEntry.ID: [String: Set<String>]] = [:]
        var replacedAutomaticTargets: Set<String> = []
        for edit in edits {
            if case .automatic = edit.owner {
                // The automatic group ID changes when switching the echo policy.
                replacedAutomaticTargets.insert(edit.originalTargetID)
            } else {
                replacedByGroup[edit.owner, default: [:]][edit.originalGroupID, default: []].insert(edit.originalTargetID)
            }
        }
        for index in entries.indices {
            let owner = entries[index].id
            entries[index].groups = entries[index].groups.compactMap { group in
                let targets: Set<String>
                if case .automatic = owner { targets = replacedAutomaticTargets }
                else { targets = replacedByGroup[owner]?[group.id] ?? [] }
                guard !targets.isDisjoint(with: group.targetIDs) else { return group }
                var remaining = group
                remaining.targetIDs.removeAll(where: targets.contains)
                return remaining.targetIDs.isEmpty ? nil : remaining
            }
            if case .recipe = owner, !entries[index].groups.contains(where: { invalidRecipeGroups.contains($0.id) }) {
                entries[index].issue = nil
            }
        }
        entries.removeAll { entry in
            if case .recipe = entry.id { return false } // Unmatched recipes remain manageable.
            return entry.groups.isEmpty
        }
        entries += edits.map { $0.replacement.orientedEntry(owner: .edited($0.id), records: plan, scans: byID) }
        guard let disconnected = workspace.disconnectedPairs, !disconnected.isEmpty else { return entries }
        return entries.compactMap { entry in
            var result = entry
            result.groups = entry.groups.compactMap { original in
                var group = original
                group.targetIDs.removeAll { target in
                    disconnected.contains(ScanPairKey(original.sourceIDs, target))
                }
                return group.targetIDs.isEmpty ? nil : group
            }
            if result.groups.isEmpty && !entry.groups.isEmpty { return nil }
            return result
        }
    }
    static func studyLabelIssues(_ workspace: ImportWorkspace, _ records: [SeriesAssessment]) -> [String: String] {
        let included = Set(records.filter { $0.status == "Included" }.map(\.id))
        let active = Set(workspace.series.filter { included.contains($0.id) }.map(\.studyID))
        let groups = workspace.studies.filter { active.contains($0.id) }
        var issues: [String: String] = [:]
        for id in active.subtracting(groups.map(\.id)) { issues[id] = "Missing study assignment for an included scan." }
        for group in Dictionary(grouping: groups, by: { [$0.participant, $0.session] }).values {
            for study in group {
                if !NativeRules.label(study.participant) || (!study.session.isEmpty && !NativeRules.label(study.session)) {
                    issues[study.id] = "Enter an alphanumeric participant label and an optional alphanumeric session label."
                } else if group.count > 1 {
                    issues[study.id] = "Two included studies have the same participant and session labels."
                }
            }
        }
        return issues
    }
    static func preflight(_ workspace: ImportWorkspace, _ config: ProtocolConfiguration, _ records: [SeriesAssessment],
                          defaceT1w: Bool = false) throws -> (URL, [ScanAssociation]) {
        guard !records.contains(where: { $0.status == "Needs review" }) else { throw Engine.engineError("Resolve or exclude every series marked Needs review before conversion.") }
        if let issue = NativePhysiology.issue(workspace, records, config.enabledPhysiologyTiming) { throw Engine.engineError(issue) }
        let included = Set(records.filter { $0.status == "Included" }.map(\.id))
        guard !included.isEmpty else { throw Engine.engineError("No included series to convert.") }
        let issues = studyLabelIssues(workspace, records)
        if let issue = issues.values.sorted().first { throw Engine.engineError(issue) }
        let output = URL(fileURLWithPath: NSString(string: workspace.outputDirectory).expandingTildeInPath).resolvingSymlinksInPath()
        var directory: ObjCBool = false
        guard !workspace.outputDirectory.isEmpty, fm.fileExists(atPath: output.path, isDirectory: &directory), directory.boolValue else { throw Engine.engineError("Choose an existing output directory.") }
        let descriptionURL = output.appendingPathComponent("dataset_description.json")
        if fm.fileExists(atPath: descriptionURL.path) {
            let description = try JSONSerialization.jsonObject(with: Data(contentsOf: descriptionURL)) as? [String: Any]
            let existing = description?["BIDSVersion"] as? String
            guard existing == workspace.targetBIDSVersion else {
                throw Engine.engineError("The destination declares BIDS \(existing ?? "version unknown"). Select that version in Settings or choose a new dataset directory.")
            }
        }
        for source in workspace.inputPaths ?? [] {
            if source == output.path || source.hasPrefix(output.path + "/") || output.path.hasPrefix(source + "/") {
                throw Engine.engineError("Choose an output directory separate from the DICOM inputs.")
            }
        }
        for record in records where included.contains(record.id) {
            guard !record.preview.isEmpty else { throw Engine.engineError("A study or BIDS assignment is incomplete.") }
            let stem = record.previewStem
            if defaceT1w, Defacer.applies(to: record.output) {
                let backup = Defacer.originals + stem
                var directory = output
                for component in backup.split(separator: "/").dropLast() {
                    directory.appendPathComponent(String(component))
                    if (try? fm.destinationOfSymbolicLink(atPath: directory.path)) != nil {
                        throw Engine.engineError("Private Defacer originals cannot be saved through a symbolic link.")
                    }
                }
                if [".nii", ".nii.gz", ".json"].contains(where: { fm.fileExists(atPath: output.appendingPathComponent(backup + $0).path) }) {
                    throw Engine.engineError("A private original already exists for " + stem + ". Choose a different run or destination.")
                }
            }
            if [".nii", ".nii.gz", ".json", ".bval", ".bvec"].contains(where: { fm.fileExists(atPath: output.appendingPathComponent(stem + $0).path) }) { throw Engine.engineError("An output appeared after planning. Refresh the output review to allocate a new run; nothing was overwritten.") }
        }
        return (output, try resolvedAssociations(workspace, config, records))
    }
    struct AssociationError: LocalizedError {
        let members: Set<String>
        let errorDescription: String?
    }
    static func resolvedAssociations(_ workspace: ImportWorkspace, _ config: ProtocolConfiguration, _ records: [SeriesAssessment]) throws -> [ScanAssociation] {
        let byID = Dictionary(uniqueKeysWithValues: workspace.series.map { ($0.id, $0) })
        let statuses = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.status) })
        var groups: [ScanAssociation] = []
        for entry in associationEntries(workspace, config, records, inReview: false) {
            if let issue = entry.issue {
                throw AssociationError(members: entry.sourceIDs.union(entry.targetIDs), errorDescription: issue)
            }
            for var group in entry.groups {
                let members = Set(group.sourceIDs + group.targetIDs)
                func issue(_ text: String) -> AssociationError {
                    AssociationError(members: members, errorDescription: "Association “\(group.name)”. " + text)
                }
                guard !group.sourceIDs.isEmpty, group.sourceIDs.allSatisfy({ statuses[$0] == "Included" }) else {
                    throw issue("A B0FieldIdentifier source is excluded, missing, or needs review.")
                }
                guard !group.targetIDs.isEmpty else { throw issue("IntendedFor needs a target.") }
                guard group.targetIDs.allSatisfy({ statuses[$0] != nil }) else {
                    throw issue("An IntendedFor target is missing from this import.")
                }
                group.targetIDs.removeAll { statuses[$0] == "Excluded" }
                if group.targetIDs.isEmpty { continue }
                guard group.targetIDs.allSatisfy({ statuses[$0] == "Included" }) else { throw issue("An IntendedFor target needs review.") }
                guard Set((group.sourceIDs + group.targetIDs).compactMap { byID[$0]?.studyID }).count == 1 else {
                    throw issue("Association sources and targets must belong to the same study.")
                }
                groups.append(group)
            }
        }
        return groups
    }
    static func converterFraction(_ text: String) -> Double? {
        NativeRules.captures("(?:Progress:\\s*|<filter-progress>\\s*)([0-9]+(?:\\.[0-9]+)?)", text).last.flatMap(Double.init).map { min(1, max(0, $0)) }
    }
    static func runConverter(_ executable: String, arguments: [String], timeout: TimeInterval = 3600, onLine: (String) -> Void) throws -> (Int32, String) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe; process.standardError = pipe
        try process.run()
        try pipe.fileHandleForWriting.close()
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            try? pipe.fileHandleForReading.close()
        }
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        let started = Date()
        let timeoutMessage = "dcm2niix exceeded the \(Int(timeout))-second time limit."
        var logTruncated = false
        var log = Data(), pending = Data(), buffer = [UInt8](repeating: 0, count: 65536), ended = false
        while !ended {
            try Task.checkCancellation()
            guard Date().timeIntervalSince(started) < timeout else { throw Engine.engineError(timeoutMessage) }
            var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLIN | POLLHUP), revents: 0)
            let ready = poll(&pollDescriptor, 1, 200)
            if ready < 0 { if errno == EINTR { continue }; throw Engine.engineError("Could not read dcm2niix output.") }
            if ready == 0 { continue }
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count == 0 { ended = true; break }
            if count < 0 { if errno == EINTR { continue }; throw Engine.engineError("Could not read dcm2niix output.") }
            log.append(contentsOf: buffer.prefix(count))
            if log.count > 8 * 1024 * 1024 {
                logTruncated = true
                log.removeFirst(log.count - 8 * 1024 * 1024)
            }
            pending.append(contentsOf: buffer.prefix(count))
            while let newline = pending.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                if newline != pending.startIndex { onLine(String(decoding: pending[..<newline], as: UTF8.self)) }
                pending.removeSubrange(...newline)
            }
            if pending.count > 65536 { pending = pending.suffix(65536) }
        }
        if !pending.isEmpty { onLine(String(decoding: pending, as: UTF8.self)) }
        // A converter may close stdout before exiting. Keep the same timeout.
        while process.isRunning {
            try Task.checkCancellation()
            guard Date().timeIntervalSince(started) < timeout else { throw Engine.engineError(timeoutMessage) }
            Thread.sleep(forTimeInterval: 0.05)
        }
        process.waitUntilExit()
        return (process.terminationStatus, (logTruncated ? "[Earlier converter output omitted; showing the last 8 MiB.]\n" : "") + String(decoding: log, as: UTF8.self))
    }
    static func writeJSON<T: Encodable>(_ value: T, _ url: URL) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value); data.append(10)
        try data.write(to: url, options: .atomic)
    }
    static func convert(workspace: ImportWorkspace, config: ProtocolConfiguration, cache: URL? = nil,
                        defaceT1w: Bool = false, progress: NativeProgress) throws -> EngineResponse {
        progress.report("Checking conversion plan", "Checking decisions, associations, and output names…", force: true)
        let records = NativeRules.assess(workspace, config)
        let (output, groups) = try preflight(workspace, config, records, defaceT1w: defaceT1w)
        let included = records.filter { $0.status == "Included" }
        let byID = Dictionary(uniqueKeysWithValues: workspace.series.map { ($0.id, $0) })
        let stage = try NativeTemporaryFiles.createStage(in: output, cache: cache)
        defer { NativeTemporaryFiles.finishStage(stage, cache: cache) }
        let publish = stage.appendingPathComponent("publish")
        try fm.createDirectory(at: publish, withIntermediateDirectories: true)
        var artifacts: [String: String] = [:], metadata: [String: [String: JSONValue]] = [:]
        var defacer: Defacer?
        var reviews = [Defacer.Review]()
        for (ordinal, record) in included.enumerated() {
            try Task.checkCancellation()
            let series = byID[record.id]!, assignment = record.output!
            let context = "Series \(ordinal + 1) of \(included.count) · \(series.number) \(series.name)"
            let image = try series.cachedImageURL()
            let count = try NativeNIfTIHeader.volumeCount(at: image)
            guard count == series.volumeCount else { throw Engine.engineError("Cached image dimensions changed. Reimport the scans.") }
            progress.report("Preparing BIDS files", context, ordinal, included.count, force: true)
            let ext = image.pathExtension == "gz" ? ".nii.gz" : ".nii"
            let scanner = try BOLDTimingEvidence.sidecar(at: image)
            let overrides = config.rules.first(where: { $0.id == record.ruleID })?.sidecarOverrides ?? [:]
            var meta = assignment.datatype == "func" && assignment.suffix == "bold"
                ? BOLDTimingEvidence.localMetadata(scanner, overrides: overrides)
                : scanner.merging(overrides) { _, new in new }
            if assignment.entities["echo"] != nil {
                guard case .number(let time) = meta["EchoTime"], time > 0 else { throw Engine.engineError("Echo-labeled images need a positive EchoTime in the sidecar.") }
            }
            if assignment.datatype == "func" {
                meta["TaskName"] = .string(assignment.entities["task"]!)
            }
            if assignment.datatype == "fmap", assignment.suffix == "epi" {
                let required = ["PhaseEncodingDirection", "TotalReadoutTime"]
                let missing = required.filter { meta[$0] == nil || meta[$0] == .null }
                if !missing.isEmpty { throw Engine.engineError("Fieldmap sidecar is missing " + missing.joined(separator: ", ") + ". Supply verified metadata in the rule's sidecar overrides.") }
            }
            let relative = record.previewStem, destination = publish.appendingPathComponent(relative)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let stagedImage = URL(fileURLWithPath: destination.path + ext)
            if defaceT1w, Defacer.applies(to: assignment) {
                progress.report("Defacing T1w image", context, ordinal, included.count, force: true)
                do {
                    let plugin = try defacer ?? Defacer()
                    defacer = plugin
                    reviews += try plugin.stage(image: image, relative: relative + ext, in: publish)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw Engine.engineError("Defacer stopped export of " + relative + ". " + error.localizedDescription)
                }
            } else {
                try fm.copyItem(at: image, to: stagedImage)
            }
            if GradientRole(assignment) != nil {
                try GradientFiles(image: image).copy(to: stagedImage)
            }
            artifacts[record.id] = relative + ext; metadata[record.id] = meta
            progress.report("Series converted", context, ordinal + 1, included.count, force: true)
        }
        progress.report("Writing associations", "Finalizing sidecars and conversion report…", included.count, included.count, force: true)
        let links = try FieldmapLinks(groups: groups, images: artifacts)
        for record in included {
            metadata[record.id]?.merge(links.generated[artifacts[record.id]!] ?? [:]) { _, selected in selected }
            try writeJSON(metadata[record.id]!, publish.appendingPathComponent(record.previewStem + ".json"))
        }
        let physio = try NativePhysiology.write(NativePhysiology.targets(workspace, records), defaultTiming: config.enabledPhysiologyTiming, to: publish)
        let detected = workspace.physiology?.count ?? 0
        let exported = physio.filter { $0.hasSuffix("_physio.tsv.gz") }.count
        let outputs = (Array(artifacts.values) + physio).sorted()
        struct Report: Encodable {
            let application = "BIDSwiz " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development")
            let configuration: ProtocolConfiguration
            let outputs: [String]
            let defacer: [Defacer.Review]?
            let detectedRecordingCount: Int
            let exportedRecordingCount: Int
            let excludedSeriesCount: Int
            let validator = "Not run"
            let dcm2niixLog: [String] = [] // Retained for conversion report compatibility.
        }
        let reportPath = "code/bidswiz/conversion-" + UUID().uuidString + ".json"
        let report = publish.appendingPathComponent(reportPath)
        try fm.createDirectory(at: report.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeJSON(Report(configuration: config, outputs: outputs, defacer: defaceT1w ? reviews : nil,
                             detectedRecordingCount: detected, exportedRecordingCount: exported, excludedSeriesCount: records.filter { $0.status == "Excluded" }.count), report)
        try Task.checkCancellation()
        // Independent BIDSwiz instances share this lock only during publication.
        let lock = open(output.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_EXLOCK)
        guard lock >= 0 else { throw Engine.engineError("Could not lock the output dataset: " + String(cString: strerror(errno))) }
        defer { close(lock) }
        _ = try preflight(workspace, config, records, defaceT1w: defaceT1w)
        // Check the staged image and final sidecar against the destination as it
        // exists under the publication lock, even if the import snapshot was valid.
        var stagedLinks: [String: FieldmapLinks.Metadata] = [:]
        for path in artifacts.values {
            let image = publish.appendingPathComponent(path)
            guard try image.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw Engine.engineError("Missing staged image for field-map link validation: " + path)
            }
            stagedLinks[path] = try BOLDTimingEvidence.sidecar(at: image)
        }
        let linkIssues = links.issues(local: stagedLinks, output: output.path)
        if let path = linkIssues.keys.sorted().first { throw Engine.engineError(path + ": " + linkIssues[path]!) }
        try GREFieldmaps.checkStaged(records: included, local: stagedLinks, output: output.path)
        var gradients = DatasetGradients()
        for record in included {
            guard let assignment = record.output, let role = GradientRole(assignment) else { continue }
            let stagedImage = publish.appendingPathComponent(artifacts[record.id]!)
            let volumes = try NativeNIfTIHeader.volumeCount(at: stagedImage)
            let local = GradientFiles(image: stagedImage).evidence(volumes: volumes)
            if local == .absent, case .valid = byID[record.id]?.gradients {
                throw Engine.engineError(record.preview + ": Gradient files disappeared after import. Reimport the study.")
            }
            let effective = try gradients.effective(local: local, stem: record.previewStem, output: output.path, volumes: volumes)
            if let issue = role.issue(effective)?.reviewed(by: byID[record.id]!, for: assignment), issue.blocking { throw Engine.engineError(record.preview + ": " + issue.title) }
        }
        var inheritance = InheritedBOLDTiming()
        for record in included where record.output?.datatype == "func" && record.output?.suffix == "bold" {
            let effective = try inheritance.effective(local: metadata[record.id]!, stem: record.previewStem, output: output.path)
            let evidence = try NativeNIfTIHeader.withHeader(at: publish.appendingPathComponent(artifacts[record.id]!)) { header, _ in
                header.timingEvidence(metadata: effective)
            }
            let sparse = config.rules.first(where: { $0.id == record.ruleID })?.sparseBOLD == true
            if let issue = evidence.issue(metadata: effective, version: workspace.targetBIDSVersion, sparse: sparse)?.reviewed(by: byID[record.id]!, for: record.output!), issue.blocking {
                throw Engine.engineError(record.preview + ": " + issue.title)
            }
        }
        if !fm.fileExists(atPath: output.appendingPathComponent("dataset_description.json").path) {
            try writeJSON(["Name": config.name, "BIDSVersion": workspace.targetBIDSVersion, "DatasetType": "raw"], publish.appendingPathComponent("dataset_description.json"))
        }
        let activeStudies = Set(included.compactMap { byID[$0.id]?.studyID })
        let subjects = Set(workspace.studies.filter { activeStudies.contains($0.id) }.map { "sub-" + $0.participant })
        let participants = try NativeParticipants.updated(in: output, adding: subjects)
        var created: [URL] = []
        var newDirectories: Set<URL> = []
        do {
            progress.report("Saving BIDS files", "Publishing checked files without overwriting existing output…", included.count, included.count, force: true)
            // atPath yields relative paths, avoiding /var vs /private/var URL
            // normalization differences on macOS temporary volumes.
            let iterator = fm.enumerator(atPath: publish.path)!
            while let relative = iterator.nextObject() as? String {
                let path = publish.appendingPathComponent(relative)
                guard try path.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                let destination = output.appendingPathComponent(relative)
                let parent = destination.deletingLastPathComponent()
                let resolved = parent.resolvingSymlinksInPath().path
                guard resolved == output.path || resolved.hasPrefix(output.path + "/") else { throw Engine.engineError("Output subdirectory points outside the selected dataset.") }
                var directory = parent
                while !fm.fileExists(atPath: directory.path), directory.path != output.path {
                    newDirectories.insert(directory)
                    directory.deleteLastPathComponent()
                }
                let permissions: [FileAttributeKey: Any]? = relative.hasPrefix(Defacer.originals) ? [.posixPermissions: 0o700] : nil
                try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: permissions)
                try fm.linkItem(at: path, to: destination)
                created.append(destination)
            }
            // Commit the mutable dataset table last, so a failed image export cannot add a subject row.
            try participants?.write(to: output.appendingPathComponent("participants.tsv"), options: .atomic)
        } catch {
            for path in created { try? fm.removeItem(at: path) }
            // Empty subject directories would otherwise become participants on a later export.
            for directory in newDirectories.sorted(by: { $0.path.count > $1.path.count }) { _ = rmdir(directory.path) }
            throw error
        }
        let defaceSummary = reviews.isEmpty ? "" : " Defaced T1w volumes · \(reviews.count). Review the PNGs and keep sourcedata/pre-deface private."
        let recordingSummary = detected > 0 ? " Exported \(exported) of \(detected) physiological recordings." : ""
        return EngineResponse(assessments: records, message: "Converted \(artifacts.count) series. \(records.filter { $0.status == "Excluded" }.count) excluded.\(defaceSummary)\(recordingSummary) BIDS validator has not been run.", files: outputs,
                              report: output.appendingPathComponent(reportPath).path,
                              defacerPreviews: reviews.isEmpty ? nil : reviews.map { output.appendingPathComponent($0.preview) })
    }
}
