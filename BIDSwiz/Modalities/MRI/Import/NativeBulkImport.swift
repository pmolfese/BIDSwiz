//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation
import Darwin

enum NativeBulkImport {
    static let indexedFields = ["ProtocolName", "SeriesDescription", "ImageType", "Modality", "Manufacturer", "SequenceName", "ScanningSequence", "SequenceVariant", "MRAcquisitionType", "EchoTime", "RepetitionTime", "FlipAngle", "EchoNumbers", "SeriesNumber", "Rows", "Columns", "InPlanePhaseEncodingDirection", "PhaseEncodingDirection", "ComplexImageComponent", "TaskName", "ContrastBolusAgent"]
    static let searchDepth = 9

    static func index(files: [URL], directFolder: URL?, paths: [String], cache: URL, output: String, executable: String,
                      notices: [String], progress: NativeProgress) throws -> ImportWorkspace {
        let fm = FileManager.default
        let staging = cache.appendingPathComponent(UUID().uuidString)
        defer { if directFolder == nil { try? fm.removeItem(at: staging) } }
        if directFolder == nil {
            try fm.createDirectory(at: staging, withIntermediateDirectories: false)
            let selection = Set(files.filter { $0.lastPathComponent.uppercased() != "DICOMDIR" }).sorted { $0.path < $1.path }
            for (index, file) in selection.enumerated() {
                try Task.checkCancellation()
                let staged = staging.appendingPathComponent("\(index).dcm")
                if link(file.path, staged.path) != 0 { try fm.copyItem(at: file, to: staged) }
                progress.report("Preparing DICOM import", file.lastPathComponent, index + 1, selection.count)
            }
        }
        let inputs = directFolder ?? staging
        let results = cache.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: results, withIntermediateDirectories: false)
        var keepResults = false
        defer { if !keepResults { try? fm.removeItem(at: results) } }

        let stage = "Importing with dcm2niix"
        var detail = "Scanning \(files.count.formatted()) input files…"
        var fraction: Double?
        progress.report(stage, detail, force: true)
        // Keep study identity in private cache filenames so sidecars can stay anonymized.
        let arguments = ["-g", "i", "--progress", "y", "-b", "y", "-ba", "y", "-z", "y",
                         "-d", String(searchDepth), "-f", "%k_%j_image", "-o", results.path, inputs.path]
        let (status, log) = try NativeConversion.runConverter(executable, arguments: arguments) { line in
            if let next = NativeConversion.converterFraction(line) {
                let first = fraction == nil
                fraction = next
                progress.report(stage, detail, fraction: fraction, force: first || next == 1)
            } else if let next = conversionDetail(line, results: results), next != detail {
                detail = next
                progress.report(stage, detail, fraction: fraction, force: true)
            }
        }
        guard status == 0 else {
            throw Engine.engineError("dcm2niix could not import the selection (exit \(status)).\n" + log.suffix(6000))
        }

        var workspace = ImportWorkspace(notices: notices, outputDirectory: output)
        workspace.inputPaths = paths.map {
            let url = URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath).resolvingSymlinksInPath()
            return url.path
        }
        let entries = try fm.contentsOfDirectory(at: results, includingPropertiesForKeys: nil)
        let images = entries.filter { $0.pathExtension == "nii" || $0.lastPathComponent.hasSuffix(".nii.gz") }
        var studies: [String: StudyAssignment] = [:]
        var stems = Set<String>()
        for (index, image) in images.sorted(by: { $0.path < $1.path }).enumerated() {
            try Task.checkCancellation()
            let stem = String(image.lastPathComponent.dropLast(image.pathExtension == "gz" ? 7 : 4))
            guard stems.insert(stem).inserted else { throw Engine.engineError("Ambiguous dcm2niix output for \(stem).") }
            let json = results.appendingPathComponent(stem + ".json")
            guard fm.fileExists(atPath: json.path) else { throw Engine.engineError("Missing dcm2niix sidecar for \(image.lastPathComponent).") }
            let meta = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: json))
            var headers = ruleHeaders(meta)
            guard headers["Modality"] == "MR" else { continue }
            let parts = stem.split(separator: "_", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty, parts[2].hasPrefix("image") else {
                throw Engine.engineError("Could not identify the study or series for \(image.lastPathComponent). Reimport the original DICOMs and check their study and series identifiers.")
            }
            let study = String(parts[0])
            let timing = try NativeNIfTIHeader.withHeader(at: image) { header, _ in header.timingEvidence(metadata: meta) }
            let volumes = timing.dimensions.count >= 4 ? timing.dimensions[3] : 1
            let suffix = String(parts[2].dropFirst("image".count)).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
            let description = headers["SeriesDescription"] ?? headers["ProtocolName"] ?? "Unnamed series"
            let filenameEcho = NativeRules.captures(#"(?:^|_)e([0-9]+)(?:_|$)"#, suffix).first.flatMap(Int.init)
            let inferredEcho = headers["EchoNumbers"] == nil ? filenameEcho : nil
            if let inferredEcho { headers["EchoNumbers"] = String(inferredEcho) }
            var row = DICOMSeries(id: stem, studyID: study, number: headers["SeriesNumber"] ?? "?",
                                  name: suffix.isEmpty ? description : "\(description) (\(suffix))",
                                  headers: headers, warnings: [], decision: "rule", reason: "",
                                  volumeCount: volumes, volumeEvidence: "NIfTI header volume count: \(volumes).",
                                  convertedImage: image.path, boldTiming: timing, sourceSeriesID: study + "/" + parts[1],
                                  multiEchoIndex: headers["EchoNumbers"].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil },
                                  echoNumberFromFilename: inferredEcho == nil ? nil : true)
            row.greMetadata = meta.filter { GREFieldmaps.keys.contains($0.key) }
            row.fieldmapMetadata = meta.filter { FieldmapLinks.keys.contains($0.key) }
            row.gradients = GradientFiles(image: image).evidence(volumes: volumes)
            if let factor = string(meta["MultibandAccelerationFactor"]) { row.headers["MultibandAccelerationFactor"] = factor }
            row.suggestion = NativeRules.guess(row)
            workspace.series.append(row)
            if studies[study] == nil {
                studies[study] = StudyAssignment(id: study, date: "", description: string(meta["StudyDescription"]) ?? "MR study",
                                                 patientID: "", participant: "", session: "01", labelsEdited: false)
            }
            progress.report("Reading converted images", row.name, index + 1, images.count)
        }
        if entries.contains(where: { $0.pathExtension == "json" && !stems.contains($0.deletingPathExtension().lastPathComponent) }) {
            throw Engine.engineError("dcm2niix wrote a sidecar without a matching NIfTI. Check the input and reimport.")
        }
        workspace.series.sort { ($0.studyID, Int($0.number) ?? 0, $0.id) < ($1.studyID, Int($1.number) ?? 0, $1.id) }
        workspace.studies = studies.values.sorted { $0.id < $1.id }
        workspace.notices += log.components(separatedBy: .newlines).filter { $0.hasPrefix("Warning:") }
        workspace.notices.append("Imported \(workspace.series.count) MR images with dcm2niix. Skipped \(images.count - workspace.series.count) images without MR modality.")
        NativeRules.identifyEchoes(&workspace.series)
        NativeImport.suggest(&workspace)
        keepResults = !workspace.series.isEmpty
        return workspace
    }

    private static func conversionDetail(_ line: String, results: URL) -> String? {
        if line.hasPrefix("Found "), let count = NativeRules.captures(#"^Found (\d+) DICOM file"#, line).first.flatMap(Int.init) {
            return "Found \(count.formatted()) DICOM \(count == 1 ? "file" : "files") · Identifying series…"
        }
        // dcm2niix announces each NIfTI as “Convert N DICOM as <stem> (XxYxZxT)”.
        guard line.hasPrefix("Convert ") else { return nil }
        let report = line.dropFirst("Convert ".count)
        guard let separator = report.range(of: " DICOM as "),
              let count = Int(report[..<separator.lowerBound]),
              let dimensions = line.range(of: #" \(\d+(?:x\d+)+\)\s*$"#, options: .regularExpression),
              separator.upperBound < dimensions.lowerBound else { return nil }
        let stem = URL(fileURLWithPath: String(line[separator.upperBound..<dimensions.lowerBound])).lastPathComponent
        let sidecar = results.appendingPathComponent(stem + ".json")
        let metadata = (try? Data(contentsOf: sidecar)).flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0) }
        var parts = [string(metadata?["SeriesNumber"]).map { "Writing series \($0)" } ?? "Writing NIfTI"]
        if let name = string(metadata?["SeriesDescription"]) ?? string(metadata?["ProtocolName"]), !name.isEmpty { parts.append(name) }
        if let echo = string(metadata?["EchoNumber"]) { parts.append("Echo " + echo) }
        parts.append(count == 1 ? "1 DICOM file" : "\(count.formatted()) DICOM files")
        if metadata == nil {
            let shape = line[dimensions].trimmingCharacters(in: CharacterSet(charactersIn: " ()").union(.whitespacesAndNewlines))
            parts.append(shape.replacingOccurrences(of: "x", with: " × "))
        }
        return parts.joined(separator: " · ")
    }

    // Keep the existing rule vocabulary and units. Missing DICOM fields stay unknown.
    private static func ruleHeaders(_ meta: [String: JSONValue]) -> [String: String] {
        var headers: [String: String] = [:]
        let aliases = ["EchoNumbers": "EchoNumber", "InPlanePhaseEncodingDirection": "InPlanePhaseEncodingDirectionDICOM"]
        for key in indexedFields {
            let value = meta[aliases[key] ?? key] ?? meta[key]
            if ["RepetitionTime", "EchoTime"].contains(key), case .number(let seconds) = value {
                headers[key] = NSDecimalNumber(string: String(seconds)).multiplying(byPowerOf10: 3).stringValue
            } else { headers[key] = string(value) }
        }
        return headers
    }

    private static func string(_ value: JSONValue?) -> String? {
        switch value {
        case .string(let text): return text
        case .number(let number): return NSDecimalNumber(string: String(number)).stringValue
        case .array(let items): return items.compactMap(string).joined(separator: "\\")
        default: return nil
        }
    }
}
