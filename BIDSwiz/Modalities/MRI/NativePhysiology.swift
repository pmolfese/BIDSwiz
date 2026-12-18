// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.

import Foundation

enum NativePhysiology {
    enum GEOffset {
        static let preferenceKey = "gePhysiologyStartOffsetSeconds"
        static let defaultText = "-2.5"

        static func seconds(_ text: String) -> Double? {
            guard let value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)), value.isFinite else { return nil }
            return value
        }
    }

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

    enum RecordingIssue: String, CaseIterable {
        case duplicate = "Duplicate recording filename"
        case rate = "Sampling rate needed"
        case start = "Start offset needed"
        case outsideRun = "GE offset places recording outside run"
        case trim = "Invalid trim counts"

        func message(for target: Target) -> String {
            let name = target.recording.originalName
            switch self {
            case .duplicate: return "Two recordings would write " + (target.stem as NSString).lastPathComponent + ".tsv.gz. Reassign or remove the duplicate."
            case .rate: return "Enter a verified sampling rate in Hz for " + name + "."
            case .start: return "Enter the start offset in seconds for " + name + ", relative to the first saved BOLD volume."
            case .outsideRun:
                return "The GE default offset of " + (target.geOffset.map { String($0) } ?? "") + " s puts all retained samples of " + name + " outside its assigned run. Check the assignment and sampling rate, or enter the recording’s start offset."
            case .trim: return "Trim counts must be nonnegative and leave at least one sample in " + name + "."
            }
        }
    }

    struct OnsetSuggestion: Equatable {
        enum Source: Equatable { case sidecar, protocolDefault, gePreference, pairedChannel(String) }
        let seconds: Double
        let source: Source
    }

    struct Target {
        let recording: PhysioRecording
        let stem: String
        let inconsistentLabels: Bool
        let conflictingAcquisitionIDs: Set<String>
        var ambiguous: Bool { inconsistentLabels || !conflictingAcquisitionIDs.isEmpty }
        let duration: Double?
        let geOffset: Double?

        var filenameOverride: PhysioRecording.FilenameOverride {
            .init(stem: stem, conflictingAcquisitionIDs: conflictingAcquisitionIDs, inconsistentLabels: inconsistentLabels)
        }
        var needsFilenameReview: Bool { ambiguous && recording.acceptedFilename != filenameOverride }

        private var sidecarStart: Double? {
            guard case .number(let value) = recording.metadata?["StartTime"], value.isFinite else { return nil }
            return value
        }

        func onsetSuggestion(_ defaults: PhysioTiming, recordings: [PhysioRecording]) -> OnsetSuggestion? {
            if let seconds = sidecarStart { return OnsetSuggestion(seconds: seconds, source: .sidecar) }
            if let seconds = defaults.start, seconds.isFinite { return OnsetSuggestion(seconds: seconds, source: .protocolDefault) }
            if let geOffset { return OnsetSuggestion(seconds: geOffset, source: .gePreference) }
            // GE channel files from the same capture differ only in the ECG/Resp prefix.
            // Their filename timestamp identifies the pair, not the time of the first sample.
            func capture(_ name: String) -> Substring? {
                guard NativePhysiology.isWaveform(URL(fileURLWithPath: name)) else { return nil }
                return name.split(separator: "_", maxSplits: 1).last
            }
            guard !recording.acquisitionID.isEmpty, let key = capture(recording.originalName) else { return nil }
            let peers = recordings.filter {
                $0.acquisitionID == recording.acquisitionID && $0.channel != recording.channel && capture($0.originalName) == key
            }
            guard peers.count == 1, let peer = peers.first, let seconds = peer.timing?.start, seconds.isFinite else { return nil }
            return OnsetSuggestion(seconds: seconds, source: .pairedChannel(peer.channel.capitalized))
        }

        func onsetAtTrigger(sample: Int, frequency: Double) -> Double? {
            guard sample >= 1, sample <= recording.sampleCount ?? Int.max,
                  frequency.isFinite, frequency > 0 else { return nil }
            let seconds = Double(1 - sample) / frequency
            return seconds.isFinite ? seconds : nil
        }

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
            var metadataHz: Double?
            if case .number(let hz) = recording.metadata?["SamplingFrequency"] { metadataHz = hz }
            return PhysioTiming(frequency: local?.frequency ?? metadataHz ?? defaults.frequency ?? estimatedFrequency,
                                start: local?.start ?? sidecarStart ?? defaults.start ?? geOffset,
                                trimFront: local?.trimFront ?? defaults.trimFront ?? 0,
                                trimBack: local?.trimBack ?? defaults.trimBack ?? 0)
        }

        // Test sample positions after trimming. A recording may legitimately cover only part of the run.
        func geOffsetMissesRun(_ defaults: PhysioTiming, timing: PhysioTiming, kept: Range<Int>) -> Bool {
            guard recording.timing?.start == nil, sidecarStart == nil, defaults.start == nil, let geOffset,
                  let hz = timing.frequency, hz.isFinite, hz > 0 else { return false }
            let lastSample = geOffset + Double(kept.upperBound - 1) / hz
            let firstSample = geOffset + Double(kept.lowerBound) / hz
            return lastSample < 0 || duration.map { firstSample >= $0 } == true
        }

        func recordingIssues(_ defaults: PhysioTiming, duplicate: Bool) -> [RecordingIssue] {
            var issues: [RecordingIssue] = duplicate ? [.duplicate] : []
            let timing = settings(defaults)
            if !(timing.frequency.map { $0.isFinite && $0 > 0 } ?? false) {
                issues.append(.rate)
            }
            if timing.start?.isFinite != true {
                issues.append(.start)
            }
            if let count = recording.sampleCount {
                if let kept = timing.keptSamples(count) {
                    if geOffsetMissesRun(defaults, timing: timing, kept: kept) { issues.append(.outsideRun) }
                } else { issues.append(.trim) }
            }
            return issues
        }
    }

    static func targets(_ workspace: ImportWorkspace, _ records: [SeriesAssessment]) -> [Target] {
        let byID = Dictionary(uniqueKeysWithValues: workspace.series.map { ($0.id, $0) })
        var durations: [String: Set<Double?>] = [:]
        var runs: [String: Set<String>] = [:]
        let manual = Set((workspace.physiology ?? []).filter { $0.manualAssignment == true }.map(\.acquisitionID))
        let included = records.filter { $0.status == "Included" && !$0.preview.isEmpty }
        let bold = Set(included.filter { $0.output?.suffix == "bold" }.compactMap { byID[$0.id]?.acquisitionID })
        // Check neighboring image names when a manual recording is exported outside BOLD.
        let manualDirectories = Set(included.compactMap { record -> String? in
            guard let row = byID[record.id], manual.contains(row.acquisitionID), !bold.contains(row.acquisitionID) else { return nil }
            return (record.preview as NSString).deletingLastPathComponent
        })
        for record in included {
            guard let row = byID[record.id], let suffix = record.output?.suffix else { continue }
            if suffix != "bold" && (bold.contains(row.acquisitionID) || !manualDirectories.contains((record.preview as NSString).deletingLastPathComponent)) { continue }
            let family = row.acquisitionID
            var duration: Double?
            if let volumes = row.volumeCount, volumes > 0, let tr = row.headers["RepetitionTime"].flatMap(Double.init), tr.isFinite, tr > 0 {
                duration = Double(volumes) * tr / 1000
            }
            durations[family, default: []].insert(duration)
            var stem = String(record.previewStem.dropLast(suffix.count + 1))
                .replacingOccurrences(of: "_(?:echo|part)-[A-Za-z0-9]+(?=_|$)", with: "", options: .regularExpression)
            if let output = record.output, output.encodesEchoInAcquisition, output.entities["echo"] != nil,
               let encoded = NativeRules.filenameEntities(output)["acq"] {
                stem = stem.replacingOccurrences(of: "_acq-" + encoded + "(?=_|$)",
                    with: output.entities["acq"].map { "_acq-" + $0 } ?? "", options: .regularExpression)
            }
            runs[family, default: []].insert(stem)
        }
        let geOffset = GEOffset.seconds(workspace.gePhysioOffset ?? GEOffset.defaultText)
        return (workspace.physiology ?? []).compactMap { recording in
            guard recording.manualAssignment == true || bold.contains(recording.acquisitionID),
                  let stems = runs[recording.acquisitionID], let stem = stems.sorted().first else { return nil }
            // BIDS inheritance can also attach a less-specific recording to a second acquisition.
            let labels = Set(URL(fileURLWithPath: stem).lastPathComponent.split(separator: "_"))
            let directory = (stem as NSString).deletingLastPathComponent
            let conflicts = runs.compactMap { family, names -> String? in
                let matches = family != recording.acquisitionID && names.contains {
                    ($0 as NSString).deletingLastPathComponent == directory &&
                    labels.isSubset(of: Set(URL(fileURLWithPath: $0).lastPathComponent.split(separator: "_")))
                }
                return matches ? family : nil
            }
            let lengths = durations[recording.acquisitionID] ?? []
            return Target(recording: recording, stem: stem + "_recording-" + recording.channel + "_physio",
                          inconsistentLabels: stems.count != 1, conflictingAcquisitionIDs: Set(conflicts),
                          duration: lengths.count == 1 ? lengths.first ?? nil : nil,
                          geOffset: recording.metadata == nil && isWaveform(URL(fileURLWithPath: recording.originalName)) ? geOffset : nil)
        }
    }

    static func issue(_ workspace: ImportWorkspace, _ records: [SeriesAssessment], _ timing: PhysioTiming?) -> String? {
        guard let timing, let recordings = workspace.physiology, !recordings.isEmpty else { return nil }
        if recordings.contains(where: { $0.acquisitionID.isEmpty }) { return "Choose an acquisition for each recording in Physiology, or remove the unassigned recordings." }
        var stems = Set<String>()
        for target in targets(workspace, records) {
            if target.needsFilenameReview && target.inconsistentLabels { return "The echoes or parts linked to " + target.recording.originalName + " have different BOLD labels. Review this acquisition in Physiology." }
            if target.needsFilenameReview && !target.conflictingAcquisitionIDs.isEmpty {
                let ids = target.conflictingAcquisitionIDs.union([target.recording.acquisitionID])
                var seen = Set<String>()
                let names = workspace.series.filter { ids.contains($0.acquisitionID) && seen.insert($0.acquisitionID).inserted }.map { "Series " + $0.number }
                return names.formatted(.list(type: .and)) + " match the same physiology filename. Set their run numbers or acquisition labels in Physiology."
            }
            if let issue = target.recordingIssues(timing, duplicate: !stems.insert(target.stem).inserted).first { return issue.message(for: target) }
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
            guard !target.needsFilenameReview else { throw Engine.engineError("Give the BOLD acquisitions distinct acq or run labels before exporting " + recording.originalName) }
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
            if target.geOffsetMissesRun(defaultTiming, timing: timing, kept: kept) {
                throw Engine.engineError(RecordingIssue.outsideRun.message(for: target))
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
