//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation
import CoreFoundation
import Darwin

final class NativeProgress {
    let callback: (JobProgress) -> Void
    private var lastTime = Date.distantPast
    private var lastStage = ""
    init(_ callback: @escaping (JobProgress) -> Void) { self.callback = callback }
    func report(_ stage: String, _ detail: String, _ completed: Int? = nil, _ total: Int? = nil, fraction: Double? = nil, force: Bool = false) {
        guard force || stage != lastStage || Date().timeIntervalSince(lastTime) > 0.12 else { return }
        lastStage = stage; lastTime = Date()
        callback(JobProgress(stage: stage, detail: detail, completed: completed, total: total, converterFraction: fraction))
    }
}

enum NativeDICOM {
    static let indexedFields = ["ProtocolName", "SeriesDescription", "ImageType", "Modality", "Manufacturer", "SequenceName", "ScanningSequence", "SequenceVariant", "MRAcquisitionType", "EchoTime", "RepetitionTime", "FlipAngle", "EchoNumbers", "SeriesNumber", "Rows", "Columns", "InPlanePhaseEncodingDirection"]
    static let extraFields = ["SpecificCharacterSet", "SOPInstanceUID", "StudyInstanceUID", "SeriesInstanceUID", "StudyDate", "StudyDescription", "PatientID", "TemporalPositionIdentifier", "NumberOfFrames"]
    struct Header { var values: [String: String]; var warnings: [String] }
    static func read(_ path: String) throws -> Header {
        let reader = try DICOMHeaderReader(path: path)
        let bytes = try reader.parse()
        func raw(_ key: String) -> Data? { bytes[key] }
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0"))
        let charset = raw("SpecificCharacterSet").flatMap { String(data: $0, encoding: .ascii) }?.trimmingCharacters(in: trim) ?? ""
        let encoding: String.Encoding
        switch charset {
        case "", "ISO_IR 6": encoding = .ascii
        case "ISO_IR 192": encoding = .utf8
        case "ISO_IR 100": encoding = .isoLatin1
        case "ISO_IR 101": encoding = .isoLatin2
        case "ISO 2022 IR 87", "ISO 2022 IR 6\\ISO 2022 IR 87": encoding = .iso2022JP
        case "GB18030": encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        default: encoding = .utf8
        }
        var result = Header(values: [:], warnings: reader.warnings)
        for key in indexedFields + extraFields {
            guard let bytes = raw(key) else { continue }
            if let string = String(data: bytes, encoding: encoding) {
                result.values[key] = string.trimmingCharacters(in: trim)
            } else {
                result.warnings.append("Could not decode \(key) using character set \(charset.isEmpty ? "ASCII" : charset). Its value was left unknown.")
            }
        }
        if !["", "ISO_IR 6", "ISO_IR 192", "ISO_IR 100", "ISO_IR 101", "ISO 2022 IR 87", "ISO 2022 IR 6\\ISO 2022 IR 87", "GB18030"].contains(charset) {
            result.warnings.append("Character set \(charset) requires review; only UTF-8-compatible values were read.")
        }
        return result
    }
    static func fingerprint(_ path: String, sop: String) throws -> SourceFile {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw Engine.engineError("Input is missing or is no longer a regular file: \(URL(fileURLWithPath: path).lastPathComponent)") }
        return SourceFile(path: path, size: Int64(info.st_size), modifiedNS: Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec), sopUID: sop)
    }
}

enum NativeImport {
    static let fm = FileManager.default
    static let archiveLimit: Int64 = 100 * 1024 * 1024 * 1024
    static func extract(_ source: URL, into destination: URL, bytes: inout Int64, entries: inout Int, progress: NativeProgress) throws {
        guard let archive = bw_archive_open(source.path) else { throw Engine.engineError("Could not open archive \(source.lastPathComponent). It may be corrupt, encrypted, or unsupported.") }
        defer { bw_archive_close(archive) }
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        var success = false
        defer { if !success { try? fm.removeItem(at: destination) } }
        while true {
            let status = bw_archive_next(archive)
            if status == 0 { break }
            guard status == 1, let pointer = bw_archive_name(archive) else { throw Engine.engineError(String(cString: bw_archive_error(archive))) }
            let name = String(cString: pointer).replacingOccurrences(of: "\\", with: "/")
            let parts = name.split(separator: "/", omittingEmptySubsequences: false)
            guard !name.hasPrefix("/"), !parts.contains(".."), !name.contains(":"), !name.isEmpty else { throw Engine.engineError("Unsafe archive member path.") }
            let size = bw_archive_size(archive)
            entries += 1
            guard size >= 0, size <= archiveLimit - bytes, entries <= 300_000 else { throw Engine.engineError("Archive exceeds the 100 GiB / 300,000 entry import limit.") }
            bytes += size
            let kind = bw_archive_kind(archive)
            guard kind == 1 || kind == 2 else { throw Engine.engineError("Archive contains a link or special file.") }
            if kind == 2 { continue }
            let output = destination.appendingPathComponent(name).standardizedFileURL
            guard output.path.hasPrefix(destination.standardizedFileURL.path + "/") else { throw Engine.engineError("Unsafe archive member path.") }
            try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard bw_archive_copy(archive, output.path, size) == 0 else { throw Engine.engineError(String(cString: bw_archive_error(archive))) }
            progress.report("Extracting archive", "\(source.lastPathComponent) · \(entries) entries")
        }
        success = true
    }
    static func index(paths: [String], cache: String, output: String, progress: NativeProgress) throws -> ImportWorkspace {
        progress.report("Discovering files", "Finding files in the selected inputs…")
        let cacheURL = URL(fileURLWithPath: cache)
        try fm.createDirectory(at: cacheURL, withIntermediateDirectories: true)
        var roots: [URL] = [], bytes: Int64 = 0, entries = 0
        for path in paths {
            let url = URL(fileURLWithPath: NSString(string: path).expandingTildeInPath).resolvingSymlinksInPath()
            guard fm.fileExists(atPath: url.path) else { throw Engine.engineError("Input no longer exists: \(url.lastPathComponent)") }
            if [".zip", ".tgz", ".tar.gz", ".tar"].contains(where: url.lastPathComponent.lowercased().hasSuffix) {
                let destination = cacheURL.appendingPathComponent(UUID().uuidString)
                progress.report("Extracting archive", url.lastPathComponent)
                try extract(url, into: destination, bytes: &bytes, entries: &entries, progress: progress)
                roots.append(destination)
            } else { roots.append(url) }
        }
        var files: [URL] = [], notices: [String] = []
        for root in roots {
            let values = try root.resourceValues(forKeys: [.isDirectoryKey])
            if values.isDirectory == true {
                let iterator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles], errorHandler: { url, _ in
                    notices.append("Could not access \(url.lastPathComponent). Check input permissions."); return true
                })
                while let url = iterator?.nextObject() as? URL {
                    if url.pathComponents.contains("__MACOSX") { continue }
                    let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    if info.isRegularFile == true && info.isSymbolicLink != true { files.append(url) }
                    progress.report("Discovering files", "Found \(files.count) files so far…")
                }
            } else { files.append(root) }
        }
        struct Evidence { var temporal: [String?] = []; var mosaics: [Bool] = []; var enhanced = false }
        var series: [String: DICOMSeries] = [:], studies: [String: StudyAssignment] = [:], evidence: [String: Evidence] = [:]
        var seen: Set<String> = [], skipped = 0, duplicates = 0
        var readFailures: [String: Int] = [:]
        progress.report("Reading DICOM headers", "0 of \(files.count) files · 0 MR series", 0, files.count, force: true)
        for (index, file) in files.enumerated() {
            defer { progress.report("Reading DICOM headers", "\(index + 1) of \(files.count) files · \(series.count) MR series", index + 1, files.count, force: index + 1 == files.count) }
            let header: NativeDICOM.Header
            do { header = try NativeDICOM.read(file.path) }
            catch {
                skipped += 1
                readFailures[error.localizedDescription, default: 0] += 1
                continue
            }
            guard header.values["Modality"] == "MR", let uid = header.values["SeriesInstanceUID"], let study = header.values["StudyInstanceUID"], let sop = header.values["SOPInstanceUID"], !uid.isEmpty, !study.isEmpty, !sop.isEmpty else { skipped += 1; continue }
            guard !seen.contains(sop) else { duplicates += 1; continue }
            seen.insert(sop)
            let key = study + "/" + uid
            let headers = header.values.filter { NativeDICOM.indexedFields.contains($0.key) }
            if series[key] == nil {
                series[key] = DICOMSeries(id: key, studyID: study, number: headers["SeriesNumber"] ?? "?", name: headers["SeriesDescription"] ?? headers["ProtocolName"] ?? "Unnamed series", headers: headers, files: [], warnings: [], decision: "rule", reason: "", frameCount: 0, volumeEvidence: "Unknown: file and frame counts do not establish the number of volumes.")
                evidence[key] = Evidence()
            }
            series[key]!.files.append(try NativeDICOM.fingerprint(file.path, sop: sop))
            let declaredFrames = header.values["NumberOfFrames"] ?? "1"
            let parsedFrames = Int(declaredFrames)
            let frames = (parsedFrames ?? 0) > 0 && (parsedFrames ?? Int.max) <= 1_000_000_000 ? parsedFrames! : 1
            let sum = series[key]!.frameCount.addingReportingOverflow(frames)
            if frames != parsedFrames || sum.overflow {
                let warning = "Invalid or excessive NumberOfFrames; inspect this acquisition before including it."
                if !series[key]!.warnings.contains(warning) { series[key]!.warnings.append(warning) }
            }
            if !sum.overflow { series[key]!.frameCount = sum.partialValue }
            evidence[key]!.enhanced = evidence[key]!.enhanced || frames > 1
            evidence[key]!.mosaics.append((headers["ImageType"] ?? "").contains("MOSAIC"))
            evidence[key]!.temporal.append(header.values["TemporalPositionIdentifier"])
            for warning in header.warnings where !series[key]!.warnings.contains(warning) { series[key]!.warnings.append(warning) }
            for field in NativeDICOM.indexedFields where !["EchoNumbers", "SeriesNumber"].contains(field) {
                if headers[field] != series[key]!.headers[field] {
                    let warning = "\(field) varies within this series; header matching requires review."
                    if !series[key]!.warnings.contains(warning) { series[key]!.warnings.append(warning) }
                }
            }
            if studies[study] == nil {
                studies[study] = StudyAssignment(id: study, date: header.values["StudyDate"] ?? "", description: header.values["StudyDescription"] ?? "Study", patientID: header.values["PatientID"] ?? "", participant: "", session: "01", confirmed: false)
            }
        }
        for key in series.keys {
            let observed = evidence[key]!
            if !observed.enhanced && observed.mosaics.allSatisfy({ $0 }) {
                series[key]!.volumeCount = series[key]!.files.count
                series[key]!.volumeEvidence = "Estimate: one Siemens MOSAIC DICOM instance per volume."
            } else if !observed.enhanced && observed.temporal.allSatisfy({ $0 != nil }) {
                series[key]!.volumeCount = Set(observed.temporal.compactMap { $0 }).count
                series[key]!.volumeEvidence = "Estimate: distinct DICOM TemporalPositionIdentifier values; slice completeness is not established."
            }
            series[key]!.suggestion = NativeRules.guess(series[key]!)
        }
        for reason in readFailures.keys.sorted() { notices.append("Skipped \(readFailures[reason]!) files: " + reason) }
        notices.append("Indexed \(series.count) MR series. Skipped \(skipped) non-MR/unreadable files; ignored \(duplicates) duplicate SOP instances.")
        if series.isEmpty { notices.append("No MR DICOM series found. This version accepts MR DICOM, not NIfTI or DICOMDIR-only exports.") }
        var workspace = ImportWorkspace(series: series.values.sorted { ($0.studyID, Int($0.number) ?? 0, $0.id) < ($1.studyID, Int($1.number) ?? 0, $1.id) }, studies: studies.values.sorted { ($0.date, $0.id) < ($1.date, $1.id) }, notices: notices, outputDirectory: output)
        suggest(&workspace)
        return workspace
    }
    static func suggest(_ workspace: inout ImportWorkspace) {
        let output = NSString(string: workspace.outputDirectory).expandingTildeInPath
        let contents = output.isEmpty ? [] : (try? fm.contentsOfDirectory(atPath: output)) ?? []
        var used = Set(contents.filter { $0.hasPrefix("sub-") }.map { String($0.dropFirst(4)) })
        used.formUnion(workspace.studies.filter { $0.confirmed }.map(\.participant))
        var next = 1
        for index in workspace.studies.indices where !workspace.studies[index].confirmed {
            while used.contains(String(format: "%03d", next)) { next += 1 }
            workspace.studies[index].participant = String(format: "%03d", next)
            workspace.studies[index].session = "01"
            used.insert(workspace.studies[index].participant); next += 1
        }
    }
}
