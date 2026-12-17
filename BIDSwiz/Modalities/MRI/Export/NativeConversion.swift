//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation
import CryptoKit
import Darwin

struct AssociationEntry: Identifiable {
    enum ID: Hashable {
        case current(String), recipe(String), automatic(String)

        var scope: String {
            switch self {
            case .current: "Current import"
            case .recipe: "Protocol recipe"
            case .automatic: "Automatic"
            }
        }
    }

    let id: ID
    let name: String
    var groups: [ScanAssociation]
    var issue: String?
    var sourceIDs: Set<String> { Set(groups.flatMap(\.sourceIDs)) }
    var targetIDs: Set<String> { Set(groups.flatMap(\.targetIDs)) }
}

enum NativeConversion {
    static let fm = FileManager.default
    static func associationEntries(_ workspace: ImportWorkspace, _ config: ProtocolConfiguration, _ records: [SeriesAssessment]) -> [AssociationEntry] {
        var entries = workspace.associations.map { AssociationEntry(id: .current($0.id), name: $0.name, groups: [$0]) }
        let byID = Dictionary(uniqueKeysWithValues: workspace.series.map { ($0.id, $0) })
        for recipe in config.associationRules {
            var entry = AssociationEntry(id: .recipe(recipe.id), name: recipe.name, groups: [])
            for study in workspace.studies {
                let ids = Set(workspace.series.filter { $0.studyID == study.id }.map(\.id))
                let local = records.filter { ids.contains($0.id) && $0.status == "Included" }
                let sources = local.filter { !Set($0.matchedRuleIDs).isDisjoint(with: recipe.sourceRuleIDs) }
                let targets = local.filter { !Set($0.matchedRuleIDs).isDisjoint(with: recipe.targetRuleIDs) }
                if targets.isEmpty { continue }
                let validSources = !recipe.sourceRuleIDs.isEmpty && recipe.sourceRuleIDs.allSatisfy({ rule in
                    let scans = sources.filter { $0.matchedRuleIDs.contains(rule) }.compactMap { byID[$0.id] }
                    return scans.count == 1 || (Set(scans.map(\.acquisitionID)).count == 1 &&
                        Set(scans.compactMap(\.multiEchoIndex)).count == scans.count)
                })
                if !validSources {
                    entry.issue = "The recipe “\(recipe.name)” needs one source acquisition per source rule in each matching study. Check missing or repeated sources in Fieldmap associations."
                }
                entry.groups.append(ScanAssociation(id: recipe.id + "/" + study.id, name: recipe.name, sourceIDs: sources.map(\.id), targetIDs: targets.map(\.id)))
            }
            entries.append(entry)
        }
        if workspace.autoAssociateBlips != false {
            let groups = NativeBlipAssociations.match(workspace, records: records, existing: entries.flatMap(\.groups),
                                                     matchEchoes: config.matchBlipEchoes)
            for group in groups where workspace.dismissedAutomaticAssociationIDs?.contains(group.id) != true {
                entries.append(AssociationEntry(id: .automatic(group.id), name: group.name, groups: [group]))
            }
        }
        return entries
    }
    static func resolvedAssociations(_ workspace: ImportWorkspace, _ config: ProtocolConfiguration, _ records: [SeriesAssessment]) throws -> [ScanAssociation] {
        let entries = associationEntries(workspace, config, records)
        if let issue = entries.compactMap(\.issue).first { throw Engine.engineError(issue) }
        return entries.flatMap(\.groups)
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
    static func preflight(_ workspace: ImportWorkspace, _ config: ProtocolConfiguration, _ records: [SeriesAssessment]) throws -> (URL, [ScanAssociation]) {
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
            if [".nii", ".nii.gz", ".json", ".bval", ".bvec"].contains(where: { fm.fileExists(atPath: output.appendingPathComponent(stem + $0).path) }) { throw Engine.engineError("An output appeared after planning. Refresh the output review to allocate a new run; nothing was overwritten.") }
        }
        var groups = try resolvedAssociations(workspace, config, records)
        let byID = Dictionary(uniqueKeysWithValues: workspace.series.map { ($0.id, $0) })
        for i in groups.indices {
            guard !groups[i].sourceIDs.isEmpty, !groups[i].targetIDs.isEmpty else { throw Engine.engineError("An association needs source and target scans.") }
            guard groups[i].sourceIDs.allSatisfy(included.contains) else { throw Engine.engineError("An association source is excluded or missing. Repair or remove the association.") }
            groups[i].targetIDs = groups[i].targetIDs.filter(included.contains)
            let all = groups[i].sourceIDs + groups[i].targetIDs
            guard Set(all.compactMap { byID[$0]?.studyID }).count == 1 else { throw Engine.engineError("Association sources and targets must belong to the same study.") }
        }
        return (output, groups)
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
            if log.count > 8 * 1024 * 1024 { log.removeFirst(log.count - 8 * 1024 * 1024) }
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
        return (process.terminationStatus, String(decoding: log, as: UTF8.self))
    }
    static func writeJSON<T: Encodable>(_ value: T, _ url: URL) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value); data.append(10)
        try data.write(to: url, options: .atomic)
    }
    static func convert(workspace: ImportWorkspace, config: ProtocolConfiguration, cache: URL? = nil, progress: NativeProgress) throws -> EngineResponse {
        progress.report("Checking conversion plan", "Checking decisions, associations, and output names…", force: true)
        let records = NativeRules.assess(workspace, config)
        let (output, groups) = try preflight(workspace, config, records)
        let included = records.filter { $0.status == "Included" }
        let byID = Dictionary(uniqueKeysWithValues: workspace.series.map { ($0.id, $0) })
        let stage = try NativeTemporaryFiles.createStage(in: output, cache: cache)
        defer { NativeTemporaryFiles.finishStage(stage, cache: cache) }
        let publish = stage.appendingPathComponent("publish")
        try fm.createDirectory(at: publish, withIntermediateDirectories: true)
        var artifacts: [String: String] = [:], metadata: [String: [String: JSONValue]] = [:]
        for (ordinal, record) in included.enumerated() {
            let series = byID[record.id]!, assignment = record.output!
            let context = "Series \(ordinal + 1) of \(included.count) · \(series.number) \(series.name)"
            let image = try series.cachedImageURL()
            let count = try NativeNIfTIHeader.volumeCount(at: image)
            guard count == series.volumeCount else { throw Engine.engineError("Cached image dimensions changed. Reimport the scans.") }
            progress.report("Preparing BIDS files", context, ordinal, included.count, force: true)
            let result = image.deletingLastPathComponent()
            let ext = image.pathExtension == "gz" ? ".nii.gz" : ".nii"
            let sourceStem = String(image.lastPathComponent.dropLast(ext.count))
            let sidecar = result.appendingPathComponent(sourceStem + ".json")
            guard fm.fileExists(atPath: sidecar.path) else { throw Engine.engineError("dcm2niix did not produce a JSON sidecar; no files were published.") }
            var meta = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: sidecar))
            if let rule = config.rules.first(where: { $0.id == record.ruleID }) { meta.merge(rule.sidecarOverrides) { _, new in new } }
            for key in ["B0FieldIdentifier", "B0FieldSource", "IntendedFor"] { meta.removeValue(forKey: key) }
            if assignment.entities["echo"] != nil {
                guard case .number(let time) = meta["EchoTime"], time > 0 else { throw Engine.engineError("Echo-labeled images need a positive EchoTime in the sidecar.") }
            }
            if assignment.datatype == "func" {
                meta["TaskName"] = .string(assignment.entities["task"]!)
                if assignment.suffix == "bold", meta["RepetitionTime"] == nil && meta["VolumeTiming"] == nil { throw Engine.engineError("BOLD sidecar lacks RepetitionTime or VolumeTiming.") }
            }
            if assignment.datatype == "fmap" {
                let required = ["epi": ["PhaseEncodingDirection", "TotalReadoutTime"], "phasediff": ["EchoTime1", "EchoTime2"], "phase1": ["EchoTime"], "phase2": ["EchoTime"], "fieldmap": ["Units"]][assignment.suffix] ?? []
                let missing = required.filter { meta[$0] == nil || meta[$0] == .null }
                if !missing.isEmpty { throw Engine.engineError("Fieldmap sidecar is missing " + missing.joined(separator: ", ") + ". Supply verified metadata in the rule's sidecar overrides.") }
            }
            let relative = record.previewStem, destination = publish.appendingPathComponent(relative)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: image, to: URL(fileURLWithPath: destination.path + ext))
            if assignment.datatype == "dwi", assignment.suffix == "dwi" {
                for gradientExtension in [".bval", ".bvec"] {
                    let gradient = result.appendingPathComponent(sourceStem + gradientExtension)
                    guard fm.fileExists(atPath: gradient.path) else { throw Engine.engineError("DWI series \(series.number) is missing \(gradientExtension) gradients.") }
                    try fm.copyItem(at: gradient, to: URL(fileURLWithPath: destination.path + gradientExtension))
                }
            }
            artifacts[record.id] = relative + ext; metadata[record.id] = meta
            progress.report("Series converted", context, ordinal + 1, included.count, force: true)
        }
        progress.report("Writing associations", "Finalizing sidecars and conversion report…", included.count, included.count, force: true)
        func append(_ values: [JSONValue], key: String, id: String) {
            if case .array(let previous) = metadata[id]?[key] { metadata[id]?[key] = .array(previous + values.filter { !previous.contains($0) }) }
            else { metadata[id]?[key] = .array(values) }
        }
        let sessions = Dictionary(uniqueKeysWithValues: workspace.studies.map { ($0.id, $0.session) })
        for group in groups where !group.targetIDs.isEmpty {
            let session = sessions[byID[group.targetIDs[0]]!.studyID]!
            let key = "b0" + SHA256.hash(data: Data(group.id.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
            let identifier = session.isEmpty ? key : key + "_ses-" + session
            for source in group.sourceIDs {
                append([.string(identifier)], key: "B0FieldIdentifier", id: source)
                append(group.targetIDs.map { .string("bids::" + artifacts[$0]!) }, key: "IntendedFor", id: source)
            }
            for target in group.targetIDs { append([.string(identifier)], key: "B0FieldSource", id: target) }
        }
        for record in included { try writeJSON(metadata[record.id]!, publish.appendingPathComponent(record.previewStem + ".json")) }
        let physio = try NativePhysiology.write(NativePhysiology.targets(workspace, records), defaultTiming: config.enabledPhysiologyTiming, to: publish)
        let detected = workspace.physiology?.count ?? 0
        let exported = physio.filter { $0.hasSuffix("_physio.tsv.gz") }.count
        let outputs = (Array(artifacts.values) + physio).sorted()
        struct Report: Encodable {
            let application = "BIDSwiz 0.2"
            let configuration: ProtocolConfiguration
            let outputs: [String]
            let detectedRecordingCount: Int
            let exportedRecordingCount: Int
            let excludedSeriesCount: Int
            let validator = "Not run"
            let dcm2niixLog: [String] = [] // Retained for conversion report compatibility.
        }
        let reportPath = "code/bidswiz/conversion-" + UUID().uuidString + ".json"
        let report = publish.appendingPathComponent(reportPath)
        try fm.createDirectory(at: report.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeJSON(Report(configuration: config, outputs: outputs, detectedRecordingCount: detected, exportedRecordingCount: exported, excludedSeriesCount: records.filter { $0.status == "Excluded" }.count), report)
        // Independent BIDSwiz instances share this lock only during publication.
        let lock = open(output.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_EXLOCK)
        guard lock >= 0 else { throw Engine.engineError("Could not lock the output dataset: " + String(cString: strerror(errno))) }
        defer { close(lock) }
        _ = try preflight(workspace, config, records)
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
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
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
        let recordingSummary = detected > 0 ? " Exported \(exported) of \(detected) physiological recordings." : ""
        return EngineResponse(assessments: records, message: "Converted \(artifacts.count) series. \(records.filter { $0.status == "Excluded" }.count) excluded.\(recordingSummary) BIDS validator has not been run.", files: outputs, report: output.appendingPathComponent(reportPath).path)
    }
}
