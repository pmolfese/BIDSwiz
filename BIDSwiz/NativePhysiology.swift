// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.

import Foundation

enum NativePhysiology {
    // Both GE waveform files carry a scan number and date. The clock in the report filename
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
            throw Engine.engineError(workspace.notices.dropFirst(noticeCount).first ?? "Choose GE ECG/Resp .1D files, a supplementary folder, or a BIDS _physio.tsv.gz recording with its JSON sidecar.")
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
            var recording = PhysioRecording(acquisitionID: acquisition, channel: channel, file: target,
                                           originalName: name, metadata: metadata)
            do { recording.sampleCount = try sampleCount(recording) }
            catch is CancellationError { throw CancellationError() }
            catch { workspace.notices.append("Check " + name + ". " + error.localizedDescription) }
            recordings.append(recording)
        }
        workspace.physiology = recordings.sorted { $0.originalName < $1.originalName }
    }

    struct Target {
        let recording: PhysioRecording
        let stem: String
        let ambiguous: Bool
        let duration: Double?

        var estimatedFrequency: Double? {
            guard let count = recording.sampleCount, count > 0, let duration else { return nil }
            let hz = Double(count) / duration
            guard hz.isFinite, hz > 0 else { return nil }
            // A recording can end a fraction of a TR early. Round near an integer clock rate.
            let nearest = hz.rounded()
            return nearest > 0 && abs(nearest - hz) / hz <= 0.005 ? nearest : hz
        }

        func settings(_ defaults: PhysioTiming) -> PhysioTiming {
            let local = recording.timing
            var metadataHz: Double?, metadataStart: Double?
            if case .number(let hz) = recording.metadata?["SamplingFrequency"] { metadataHz = hz }
            if case .number(let offset) = recording.metadata?["StartTime"] { metadataStart = offset }
            return PhysioTiming(frequency: local?.frequency ?? metadataHz ?? defaults.frequency ?? estimatedFrequency,
                                start: local?.start ?? metadataStart ?? defaults.start,
                                trimFront: local?.trimFront ?? defaults.trimFront ?? 0,
                                trimBack: local?.trimBack ?? defaults.trimBack ?? 0)
        }
    }

    static func targets(_ workspace: ImportWorkspace, _ records: [SeriesAssessment]) -> [Target] {
        let byID = Dictionary(uniqueKeysWithValues: workspace.series.map { ($0.id, $0) })
        var durations: [String: Set<Double?>] = [:]
        var runs: [String: Set<String>] = [:]
        for record in records where record.status == "Included" && record.output?.suffix == "bold" && !record.preview.isEmpty {
            guard let row = byID[record.id] else { continue }
            let family = row.acquisitionID
            var duration: Double?
            if let volumes = row.volumeCount, volumes > 0, let tr = row.headers["RepetitionTime"].flatMap(Double.init), tr.isFinite, tr > 0 {
                duration = Double(volumes) * tr / 1000
            }
            durations[family, default: []].insert(duration)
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
            let lengths = durations[recording.acquisitionID] ?? []
            return Target(recording: recording, stem: stem + "_recording-" + recording.channel + "_physio",
                          ambiguous: ambiguous, duration: lengths.count == 1 ? lengths.first ?? nil : nil)
        }
    }

    static func issue(_ workspace: ImportWorkspace, _ records: [SeriesAssessment], _ timing: PhysioTiming?) -> String? {
        guard let timing, let recordings = workspace.physiology, !recordings.isEmpty else { return nil }
        if recordings.contains(where: { $0.acquisitionID.isEmpty }) { return "Choose a BOLD acquisition for each recording in Physiology, or remove the unassigned recordings." }
        var stems = Set<String>()
        for target in targets(workspace, records) {
            if target.ambiguous { return "Use distinct acq or run labels in Review series for the BOLD acquisitions sharing a physiology filename." }
            if !stems.insert(target.stem).inserted { return "Two recordings share an output filename. Check their assignments in Physiology." }
            let settings = target.settings(timing)
            if !settings.valid { return "Enter the verified sampling frequency and start time for " + target.recording.originalName }
            if let count = target.recording.sampleCount, settings.keptSamples(count) == nil {
                return "Trim counts must be nonnegative and leave at least one sample in " + target.recording.originalName
            }
        }
        return nil
    }

    private static func tableRows(_ file: URL, columns: [JSONValue], keeping range: Range<Int>? = nil, to output: gzFile? = nil) throws -> Int {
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
            var segment = 0
            func writeSegment(to end: Int) throws {
                if let output, range?.contains(rows) == true, end > segment {
                    let size = end - segment
                    let written = buffer.withUnsafeBytes { gzwrite(output, $0.baseAddress!.advanced(by: segment), UInt32(size)) }
                    guard written == size else { throw Engine.engineError("Could not write trimmed physiology samples.") }
                }
                segment = end
            }
            for index in 0..<Int(count) {
                let byte = buffer[index]
                if byte == 10 {
                    try writeSegment(to: index + 1)
                    try finishRow()
                    continue
                }
                if rows == 0 && first.count <= header.utf8.count + 1 { first.append(byte) }
                if byte == 9 { fields += 1 } else if byte != 13 { hasData = true }
            }
            try writeSegment(to: Int(count))
        }
        if hasData || fields > 1 { try finishRow() }
        var status: Int32 = 0
        _ = gzerror(input, &status)
        guard rows > 0 && (status == Z_OK || status == Z_STREAM_END) else { throw error }
        return rows
    }

    private static func waveformRows(_ recording: PhysioRecording, keeping range: Range<Int>? = nil, to output: gzFile? = nil) throws -> Int {
        guard let source = fopen(recording.file.path, "r") else { throw Engine.engineError("Could not read " + recording.originalName) }
        defer { fclose(source) }
        var line: UnsafeMutablePointer<CChar>?
        var capacity = 0, samples = 0
        defer { free(line) }
        while getline(&line, &capacity, source) >= 0 {
            if samples.isMultiple(of: 4096) { try Task.checkCancellation() }
            let token = String(cString: line!).trimmingCharacters(in: .whitespacesAndNewlines)
            if token.isEmpty { continue }
            guard let value = Double(token), value.isFinite else { throw Engine.engineError("Invalid waveform sample in " + recording.originalName) }
            if let output, range?.contains(samples) == true, gzputs(output, token + "\n") < 0 {
                throw Engine.engineError("Could not write " + recording.originalName)
            }
            samples += 1
        }
        guard samples > 0, ferror(source) == 0 else { throw Engine.engineError("Incomplete waveform in " + recording.originalName) }
        return samples
    }

    private static func sampleCount(_ recording: PhysioRecording, keeping range: Range<Int>? = nil, to output: gzFile? = nil) throws -> Int {
        if let metadata = recording.metadata {
            guard case .array(let columns) = metadata["Columns"] else { throw Engine.engineError("Missing physiology column names.") }
            return try tableRows(recording.file, columns: columns, keeping: range, to: output)
        }
        return try waveformRows(recording, keeping: range, to: output)
    }

    static func write(_ targets: [Target], defaultTiming: PhysioTiming?, to stage: URL) throws -> [String] {
        guard let defaultTiming else { return [] }
        var files: [String] = []
        for target in targets {
            try Task.checkCancellation()
            let recording = target.recording
            guard !target.ambiguous else { throw Engine.engineError("Give the BOLD acquisitions distinct acq or run labels before exporting " + recording.originalName) }
            let timing = target.settings(defaultTiming)
            guard timing.valid, let hz = timing.frequency, let start = timing.start else {
                throw Engine.engineError("Enter the verified sampling frequency and start time for " + recording.originalName)
            }
            let destination = stage.appendingPathComponent(target.stem + ".tsv.gz")
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard !files.contains(target.stem + ".tsv.gz") else { throw Engine.engineError("Two recordings would use " + target.stem + ". Remove the duplicate or change its assigned run.") }
            let count = try recording.sampleCount ?? sampleCount(recording)
            guard let kept = timing.keptSamples(count) else {
                throw Engine.engineError("Trim counts must be nonnegative and leave at least one sample in " + recording.originalName)
            }
            let exportStart = start + Double(kept.lowerBound) / hz
            guard exportStart.isFinite else { throw Engine.engineError("Invalid trimmed start time for " + recording.originalName) }
            if recording.metadata != nil && kept.count == count {
                guard try sampleCount(recording) == count else { throw Engine.engineError("Sample count changed for " + recording.originalName) }
                try FileManager.default.copyItem(at: recording.file, to: destination)
            } else {
                guard let output = gzopen(destination.path, "wb") else { throw Engine.engineError("Could not stage physiology data.") }
                var closed = false
                defer { if !closed { gzclose(output) } }
                let observed = try sampleCount(recording, keeping: kept, to: output)
                let status = gzclose(output)
                closed = true
                guard observed == count, status == Z_OK else { throw Engine.engineError("Incomplete waveform in " + recording.originalName) }
            }
            var metadata = recording.metadata ?? ["Columns": .array([.string(recording.channel)])]
            metadata["SamplingFrequency"] = .number(hz)
            metadata["StartTime"] = .number(exportStart)
            try NativeConversion.writeJSON(metadata, stage.appendingPathComponent(target.stem + ".json"))
            files += [target.stem + ".tsv.gz", target.stem + ".json"]
        }
        return files
    }
}
