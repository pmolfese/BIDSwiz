//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation
import CryptoKit
import Darwin

enum NativeConversion {
    static let fm = FileManager.default
    static func resolvedAssociations(_ workspace: ImportWorkspace, _ config: ProtocolConfiguration, _ records: [SeriesAssessment]) throws -> [ScanAssociation] {
        var groups = workspace.associations
        for recipe in config.associationRules {
            for study in workspace.studies {
                let ids = Set(workspace.series.filter { $0.studyID == study.id }.map(\.id))
                let local = records.filter { ids.contains($0.id) && $0.status == "Included" }
                let sources = local.filter { !Set($0.matchedRuleIDs).isDisjoint(with: recipe.sourceRuleIDs) }
                let targets = local.filter { !Set($0.matchedRuleIDs).isDisjoint(with: recipe.targetRuleIDs) }
                if targets.isEmpty { continue }
                guard !recipe.sourceRuleIDs.isEmpty, recipe.sourceRuleIDs.allSatisfy({ rule in sources.filter { $0.matchedRuleIDs.contains(rule) }.count == 1 }) else {
                    throw Engine.engineError("Saved association needs exactly one included source per source rule in each study. Resolve missing/repeated sources in Associations.")
                }
                groups.append(ScanAssociation(id: recipe.id + "/" + study.id, name: recipe.name, sourceIDs: sources.map(\.id), targetIDs: targets.map(\.id)))
            }
        }
        return groups
    }
    static func preflight(_ workspace: ImportWorkspace, _ config: ProtocolConfiguration, _ records: [SeriesAssessment]) throws -> (URL, [ScanAssociation]) {
        guard !records.contains(where: { $0.status == "Needs review" }) else { throw Engine.engineError("Resolve or exclude every series marked Needs review before conversion.") }
        let included = Set(records.filter { $0.status == "Included" }.map(\.id))
        guard !included.isEmpty else { throw Engine.engineError("No included series to convert.") }
        let active = Set(workspace.series.filter { included.contains($0.id) }.map(\.studyID))
        var labels: Set<String> = []
        for study in workspace.studies where active.contains(study.id) {
            guard study.confirmed, NativeRules.label(study.participant), study.session.isEmpty || NativeRules.label(study.session) else { throw Engine.engineError("Confirm valid participant/session labels for each included study in Output.") }
            guard labels.insert(study.participant + "/" + study.session).inserted else { throw Engine.engineError("Two imported studies have the same participant/session assignment.") }
        }
        let output = URL(fileURLWithPath: NSString(string: workspace.outputDirectory).expandingTildeInPath).resolvingSymlinksInPath()
        var directory: ObjCBool = false
        guard !workspace.outputDirectory.isEmpty, fm.fileExists(atPath: output.path, isDirectory: &directory), directory.boolValue else { throw Engine.engineError("Choose an existing output directory.") }
        for series in workspace.series {
            for item in series.files {
                let parent = URL(fileURLWithPath: item.path).resolvingSymlinksInPath().deletingLastPathComponent().path
                if parent == output.path || parent.hasPrefix(output.path + "/") || output.path.hasPrefix(parent + "/") {
                    throw Engine.engineError("Choose an output directory separate from the DICOM input tree.")
                }
            }
        }
        for record in records where included.contains(record.id) {
            guard !record.preview.isEmpty else { throw Engine.engineError("A study or BIDS assignment is incomplete.") }
            let stem = String(record.preview.dropLast(7))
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
    static func runConverter(_ executable: String, arguments: [String], timeout: TimeInterval = 3600, onProgress: (Double) -> Void) throws -> (Int32, String) {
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
        var log = Data(), pending = "", buffer = [UInt8](repeating: 0, count: 65536), ended = false
        while !ended {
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
            pending += String(decoding: buffer.prefix(count), as: UTF8.self).replacingOccurrences(of: "\r", with: "\n")
            while let newline = pending.firstIndex(of: "\n") {
                let line = String(pending[..<newline]); pending.removeSubrange(...newline)
                if let fraction = converterFraction(line) { onProgress(fraction) }
            }
            if pending.count > 65536 { pending = String(pending.suffix(65536)) }
        }
        if let fraction = converterFraction(pending) { onProgress(fraction) }
        // A converter may close stdout before exiting. Keep the same timeout.
        while process.isRunning {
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
    static func convert(workspace: ImportWorkspace, config: ProtocolConfiguration, executable: String, progress: NativeProgress) throws -> EngineResponse {
        progress.report("Checking conversion plan", "Checking decisions, associations, and output names…", force: true)
        let records = NativeRules.assess(workspace, config)
        let (output, groups) = try preflight(workspace, config, records)
        let executable = NSString(string: executable).expandingTildeInPath
        guard NativeConverterLocation.isExecutable(executable) else { throw Engine.engineError("Choose an executable dcm2niix in BIDSwiz → Settings… (Command-comma).") }
        let stage = output.appendingPathComponent(".bidswiz-staging-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        let publish = stage.appendingPathComponent("publish")
        try fm.createDirectory(at: publish, withIntermediateDirectories: true)
        let included = records.filter { $0.status == "Included" }
        let byID = Dictionary(uniqueKeysWithValues: workspace.series.map { ($0.id, $0) })
        var artifacts: [String: String] = [:], metadata: [String: [String: JSONValue]] = [:], logs: [String] = []
        for (ordinal, record) in included.enumerated() {
            let series = byID[record.id]!, assignment = record.output!
            let context = "Series \(ordinal + 1) of \(included.count) · \(series.number) \(series.name)"
            let input = stage.appendingPathComponent("input-\(ordinal)"), result = stage.appendingPathComponent("result-\(ordinal)")
            try fm.createDirectory(at: input, withIntermediateDirectories: true)
            try fm.createDirectory(at: result, withIntermediateDirectories: true)
            progress.report("Preparing series", context, ordinal, included.count, force: true)
            for (index, item) in series.files.enumerated() {
                let fingerprint = try NativeDICOM.fingerprint(item.path, sop: item.sopUID)
                guard fingerprint.size == item.size, fingerprint.modifiedNS == item.modifiedNS else { throw Engine.engineError("Input changed since import. Reimport before converting.") }
                try fm.copyItem(at: URL(fileURLWithPath: item.path), to: input.appendingPathComponent(String(format: "%08d.dcm", index)))
                let after = try NativeDICOM.fingerprint(item.path, sop: item.sopUID)
                guard after.size == item.size, after.modifiedNS == item.modifiedNS else { throw Engine.engineError("Input changed during staging. Reimport before converting.") }
                progress.report("Preparing series", context + " · copying \(index + 1)/\(series.files.count) DICOM files", ordinal, included.count)
            }
            progress.report("Converting with dcm2niix", context, ordinal, included.count, force: true)
            let (status, log) = try runConverter(executable, arguments: ["--progress", "y", "-b", "y", "-ba", "y", "-z", "y", "-f", "converted", "-o", result.path, input.path]) { fraction in
                progress.report("Converting with dcm2niix", context, ordinal, included.count, fraction: fraction, force: fraction == 0 || fraction == 1)
            }
            logs.append("Series \(series.number):\n" + log)
            progress.report("Checking converted files", context, ordinal, included.count, force: true)
            let images = try fm.contentsOfDirectory(at: result, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasSuffix(".nii.gz") || $0.pathExtension == "nii" }
            guard status == 0, images.count == 1 else { throw Engine.engineError("Series \(series.number) produced \(images.count) NIfTI outputs (exit \(status)). This version requires one output per series. No converted files were published.\n" + log.suffix(6000)) }
            let image = images[0], ext = image.pathExtension == "gz" ? ".nii.gz" : ".nii"
            let sourceStem = String(image.lastPathComponent.dropLast(ext.count))
            let sidecar = result.appendingPathComponent(sourceStem + ".json")
            guard fm.fileExists(atPath: sidecar.path) else { throw Engine.engineError("dcm2niix did not produce a JSON sidecar; no files were published.") }
            var meta = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: sidecar))
            if let rule = config.rules.first(where: { $0.id == record.ruleID }) { meta.merge(rule.sidecarOverrides) { _, new in new } }
            for key in ["B0FieldIdentifier", "B0FieldSource", "IntendedFor"] { meta.removeValue(forKey: key) }
            if assignment.datatype == "func" {
                meta["TaskName"] = .string(assignment.entities["task"]!)
                if assignment.suffix == "bold", meta["RepetitionTime"] == nil && meta["VolumeTiming"] == nil { throw Engine.engineError("BOLD sidecar lacks RepetitionTime or VolumeTiming.") }
            }
            if assignment.datatype == "fmap" {
                let required = ["epi": ["PhaseEncodingDirection", "TotalReadoutTime"], "phasediff": ["EchoTime1", "EchoTime2"], "phase1": ["EchoTime"], "phase2": ["EchoTime"], "fieldmap": ["Units"]][assignment.suffix] ?? []
                let missing = required.filter { meta[$0] == nil || meta[$0] == .null }
                if !missing.isEmpty { throw Engine.engineError("Fieldmap sidecar is missing " + missing.joined(separator: ", ") + ". Supply verified metadata in the rule's sidecar overrides.") }
            }
            let relative = String(record.preview.dropLast(7)), destination = publish.appendingPathComponent(relative)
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
        for group in groups where !group.targetIDs.isEmpty {
            let identifier = "b0" + SHA256.hash(data: Data(group.id.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
            for source in group.sourceIDs {
                append([.string(identifier)], key: "B0FieldIdentifier", id: source)
                append(group.targetIDs.map { .string("bids::" + artifacts[$0]!) }, key: "IntendedFor", id: source)
            }
            for target in group.targetIDs { append([.string(identifier)], key: "B0FieldSource", id: target) }
        }
        for record in included { try writeJSON(metadata[record.id]!, publish.appendingPathComponent(String(record.preview.dropLast(7)) + ".json")) }
        if !fm.fileExists(atPath: output.appendingPathComponent("dataset_description.json").path) {
            try writeJSON(["Name": config.name, "BIDSVersion": "1.11.2", "DatasetType": "raw"], publish.appendingPathComponent("dataset_description.json"))
        }
        struct Report: Encodable {
            let application = "BIDSwiz 0.2"
            let configuration: ProtocolConfiguration
            let outputs: [String]
            let excludedSeriesCount: Int
            let validator = "Not run"
            let dcm2niixLog: [String]
        }
        let reportPath = "code/bidswiz/conversion-" + UUID().uuidString + ".json"
        let report = publish.appendingPathComponent(reportPath)
        try fm.createDirectory(at: report.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeJSON(Report(configuration: config, outputs: artifacts.values.sorted(), excludedSeriesCount: records.filter { $0.status == "Excluded" }.count, dcm2niixLog: logs), report)
        var created: [URL] = []
        do {
            progress.report("Saving BIDS files", "Publishing checked files without overwriting existing output…", included.count, included.count, force: true)
            // atPath yields relative paths, avoiding /var vs /private/var URL
            // normalization differences on macOS temporary volumes.
            let iterator = fm.enumerator(atPath: publish.path)!
            while let relative = iterator.nextObject() as? String {
                let path = publish.appendingPathComponent(relative)
                guard try path.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                let destination = output.appendingPathComponent(relative)
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard destination.deletingLastPathComponent().resolvingSymlinksInPath().path.hasPrefix(output.path + "/") || destination.deletingLastPathComponent() == output else { throw Engine.engineError("Output subdirectory points outside the selected dataset.") }
                try fm.linkItem(at: path, to: destination)
                created.append(destination)
            }
        } catch {
            for path in created { try? fm.removeItem(at: path) }
            throw error
        }
        return EngineResponse(assessments: records, message: "Converted \(artifacts.count) series. Excluded series were not passed to dcm2niix. BIDS validator has not been run.", files: artifacts.values.sorted(), report: output.appendingPathComponent(reportPath).path)
    }
}
