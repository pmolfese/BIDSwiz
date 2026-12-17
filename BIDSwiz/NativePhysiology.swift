// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.

import Foundation

enum NativePhysiology {
    // Both FMRIF files carry a scan number and date. The clock in the report filename
    // can differ from the clock in the waveform filename, so use the report's UIDs.
    static func isWaveform(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "1d" && NativeRules.has(#"^(ECG|Resp)_.+_scan_[0-9]+_[0-9]{8}_[0-9]{6}\.1D$"#, url.lastPathComponent)
    }

    static func isTable(_ url: URL) -> Bool { url.lastPathComponent.hasSuffix("_physio.tsv.gz") }

    static func attach(_ urls: [URL], cache: URL, workspace: inout ImportWorkspace) throws {
        var inputs = Set<URL>()
        let fm = FileManager.default
        for url in urls {
            let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if info.isSymbolicLink == true { continue }
            if info.isDirectory == true {
                inputs.formUnion(try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]))
            } else {
                let table = url.deletingPathExtension().appendingPathExtension("tsv.gz")
                inputs.insert(url.pathExtension == "json" && isTable(table) ? table : url)
                if isWaveform(url) {
                    let siblings = try fm.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
                    inputs.formUnion(siblings.filter { $0.lastPathComponent.hasPrefix("scan_") })
                }
            }
        }
        let safe = inputs.filter {
            let info = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return info?.isRegularFile == true && info?.isSymbolicLink != true
        }
        let before = workspace.physiology?.count ?? 0
        let noticeCount = workspace.notices.count
        try discover(files: Array(safe), cache: cache, workspace: &workspace)
        guard (workspace.physiology?.count ?? 0) > before else {
            throw Engine.engineError(workspace.notices.dropFirst(noticeCount).first ?? "Choose FMRIF ECG/Resp .1D files or a BIDS _physio.tsv.gz with its JSON sidecar.")
        }
    }

    static func discover(files: [URL], cache: URL, workspace: inout ImportWorkspace) throws {
        let known = Set(workspace.series.map(\.acquisitionID))
        let reports = Dictionary(grouping: files.filter { $0.lastPathComponent.lowercased().hasPrefix("scan_") && NativeRules.has(#"^scan_[0-9]+_[0-9]{8}_[0-9]{6}$"#, $0.lastPathComponent) },
                                 by: { $0.deletingLastPathComponent().standardizedFileURL.path })
        var recordings = workspace.physiology ?? []
        for file in files where isWaveform(file) || isTable(file) {
            try Task.checkCancellation()
            let name = file.lastPathComponent
            let folder = file.deletingLastPathComponent()
            let acquisition: String, channel: String
            var metadata: [String: JSONValue]?
            var timing: PhysioTiming?
            if isTable(file) {
                let json = file.deletingPathExtension().deletingPathExtension().appendingPathExtension("json")
                guard (try? json.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map({ $0.isRegularFile == true && $0.isSymbolicLink != true }) == true,
                      let meta = try? JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: json)),
                      case .number(let hz) = meta["SamplingFrequency"], hz.isFinite, hz > 0,
                      case .number(let start) = meta["StartTime"], start.isFinite,
                      case .array(let columns) = meta["Columns"], !columns.isEmpty,
                      columns.allSatisfy({ if case .string(let c) = $0 { return !c.isEmpty }; return false }) else {
                    workspace.notices.append("Skipped " + name + ". Its sibling JSON needs SamplingFrequency, StartTime and Columns.")
                    continue
                }
                timing = PhysioTiming(frequency: hz, start: start)
                metadata = meta
                channel = NativeRules.captures(#"(?:^|_)recording-([A-Za-z0-9]+)_physio\."#, name).first ??
                    (meta["PhysioType"] == .string("eyetrack") ? "eye1" : "physio")
                acquisition = ""
            } else {
                let key = NativeRules.captures(#"_(scan_[0-9]+_[0-9]{8})_[0-9]{6}\.1D$"#, name)[0].lowercased() + "_"
                let candidates = (reports[folder.standardizedFileURL.path] ?? []).filter { $0.lastPathComponent.lowercased().hasPrefix(key) }
                var matched: String?
                if candidates.count == 1, (try? candidates[0].resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max <= 1_048_576,
                   let report = try? String(contentsOf: candidates[0], encoding: .utf8) {
                    func uid(_ field: String) -> String? {
                        let values = NativeRules.captures("(?m)^" + field + #":[ \t]*([0-9]+(?:\.[0-9]+)+)[ \t\r]*$"#, report)
                        return values.count == 1 ? values[0] : nil
                    }
                    if let study = uid("Study Instance UID"), let series = uid("Series Instance UID"), known.contains(study + "/" + series) {
                        matched = study + "/" + series
                    }
                }
                acquisition = matched ?? ""
                channel = name.lowercased().hasPrefix("ecg_") ? "cardiac" : "respiratory"
            }
            let target = cache.appendingPathComponent(UUID().uuidString + (metadata == nil ? ".1D" : ".tsv.gz"))
            try FileManager.default.copyItem(at: file, to: target)
            recordings.append(PhysioRecording(acquisitionID: acquisition, channel: channel, file: target,
                                              originalName: name, timing: timing, metadata: metadata))
        }
        workspace.physiology = recordings.sorted { $0.originalName < $1.originalName }
    }

    struct Target {
        let recording: PhysioRecording
        let stem: String
        let ambiguous: Bool
    }

    static func targets(_ workspace: ImportWorkspace, _ records: [SeriesAssessment]) -> [Target] {
        let byID = Dictionary(uniqueKeysWithValues: workspace.series.map { ($0.id, $0.acquisitionID) })
        var runs: [String: Set<String>] = [:]
        for record in records where record.status == "Included" && record.output?.suffix == "bold" && !record.preview.isEmpty {
            guard let family = byID[record.id] else { continue }
            let stem = String(record.previewStem.dropLast("_bold".count))
                .replacingOccurrences(of: "_(?:echo|part)-[A-Za-z0-9]+(?=_|$)", with: "", options: .regularExpression)
            runs[family, default: []].insert(stem)
        }
        return (workspace.physiology ?? []).compactMap { recording in
            guard let stems = runs[recording.acquisitionID], let stem = stems.sorted().first else { return nil }
            // BIDS inheritance can also attach a less-specific recording to a second acquisition.
            let labels = Set(URL(fileURLWithPath: stem).lastPathComponent.split(separator: "_"))
            let directory = (stem as NSString).deletingLastPathComponent
            let ambiguous = stems.count != 1 || runs.contains { family, names in
                family != recording.acquisitionID && names.contains {
                    ($0 as NSString).deletingLastPathComponent == directory &&
                    labels.isSubset(of: Set(URL(fileURLWithPath: $0).lastPathComponent.split(separator: "_")))
                }
            }
            return Target(recording: recording, stem: stem + "_recording-" + recording.channel + "_physio", ambiguous: ambiguous)
        }
    }

    static func issue(_ workspace: ImportWorkspace, _ records: [SeriesAssessment], _ timing: PhysioTiming?) -> String? {
        guard let timing, let recordings = workspace.physiology, !recordings.isEmpty else { return nil }
        if recordings.contains(where: { $0.acquisitionID.isEmpty }) { return "Choose a BOLD acquisition for each recording in Physiology, or remove the unassigned recordings." }
        var stems = Set<String>()
        for target in targets(workspace, records) {
            if target.ambiguous { return "Use distinct acq or run labels in Review series for the BOLD acquisitions sharing a physiology filename." }
            if !stems.insert(target.stem).inserted { return "Two recordings share an output filename. Check their assignments in Physiology." }
            if !(target.recording.timing ?? timing).valid { return "Enter the verified sampling frequency and start time for " + target.recording.originalName }
        }
        return nil
    }

    private static func checkTable(_ file: URL, columns: [JSONValue]) throws {
        let error = Engine.engineError("The physiology table must be gzip-compressed and have one headerless TSV column for each entry in Columns.")
        guard let input = gzopen(file.path, "rb") else { throw error }
        defer { gzclose(input) }
        guard gzdirect(input) == 0 else { throw error }
        let header = columns.compactMap { if case .string(let value) = $0 { return value }; return nil }.joined(separator: "\t")
        var buffer = [UInt8](repeating: 0, count: 65536), first = Data()
        var rows = 0, fields = 1, hasData = false
        func finishRow() throws {
            guard hasData, fields == columns.count else { throw error }
            if rows == 0 && String(decoding: first, as: UTF8.self).trimmingCharacters(in: .newlines) == header { throw error }
            rows += 1; fields = 1; hasData = false
        }
        while true {
            try Task.checkCancellation()
            let count = gzread(input, &buffer, UInt32(buffer.count))
            guard count >= 0 else { throw error }
            if count == 0 { break }
            for byte in buffer.prefix(Int(count)) {
                if byte == 10 { try finishRow(); continue }
                if rows == 0 && first.count <= header.utf8.count + 1 { first.append(byte) }
                if byte == 9 { fields += 1 } else if byte != 13 { hasData = true }
            }
        }
        if hasData || fields > 1 { try finishRow() }
        var status: Int32 = 0
        _ = gzerror(input, &status)
        guard rows > 0 && (status == Z_OK || status == Z_STREAM_END) else { throw error }
    }

    static func write(_ targets: [Target], defaultTiming: PhysioTiming?, to stage: URL) throws -> [String] {
        guard let defaultTiming else { return [] }
        var files: [String] = []
        for target in targets {
            try Task.checkCancellation()
            let recording = target.recording
            guard !target.ambiguous else { throw Engine.engineError("Give the BOLD acquisitions distinct acq or run labels before exporting " + recording.originalName) }
            let timing = recording.timing ?? defaultTiming
            guard timing.valid, let hz = timing.frequency, let start = timing.start else {
                throw Engine.engineError("Enter the verified sampling frequency and start time for " + recording.originalName)
            }
            let destination = stage.appendingPathComponent(target.stem + ".tsv.gz")
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard !files.contains(target.stem + ".tsv.gz") else { throw Engine.engineError("Two recordings would use " + target.stem + ". Remove the duplicate or change its assigned run.") }
            if var metadata = recording.metadata {
                guard case .array(let columns) = metadata["Columns"] else { throw Engine.engineError("Missing physiology column names.") }
                try checkTable(recording.file, columns: columns)
                metadata["SamplingFrequency"] = .number(hz)
                metadata["StartTime"] = .number(start)
                try FileManager.default.copyItem(at: recording.file, to: destination)
                try NativeConversion.writeJSON(metadata, stage.appendingPathComponent(target.stem + ".json"))
                files += [target.stem + ".tsv.gz", target.stem + ".json"]
                continue
            }
            guard let source = fopen(recording.file.path, "r") else { throw Engine.engineError("Could not read " + recording.originalName) }
            defer { fclose(source) }
            guard let output = gzopen(destination.path, "wb") else { throw Engine.engineError("Could not stage physiology data.") }
            var closed = false
            defer { if !closed { gzclose(output) } }
            var line: UnsafeMutablePointer<CChar>?
            var capacity = 0, samples = 0
            defer { free(line) }
            while getline(&line, &capacity, source) >= 0 {
                if samples.isMultiple(of: 4096) { try Task.checkCancellation() }
                let token = String(cString: line!).trimmingCharacters(in: .whitespacesAndNewlines)
                if token.isEmpty { continue }
                guard let value = Double(token), value.isFinite, gzputs(output, token + "\n") >= 0 else {
                    throw Engine.engineError("Invalid waveform sample or write failure in " + recording.originalName)
                }
                samples += 1
            }
            let status = gzclose(output)
            closed = true
            guard samples > 0, ferror(source) == 0, status == Z_OK else { throw Engine.engineError("Incomplete waveform in " + recording.originalName) }
            let json: [String: JSONValue] = ["SamplingFrequency": .number(hz), "StartTime": .number(start),
                                            "Columns": .array([.string(recording.channel)])]
            try NativeConversion.writeJSON(json, stage.appendingPathComponent(target.stem + ".json"))
            files += [target.stem + ".tsv.gz", target.stem + ".json"]
        }
        return files
    }
}
