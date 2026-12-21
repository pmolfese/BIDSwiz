// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

extension BOLDTimingEvidence {
    static let keys: Set<String> = ["RepetitionTime", "VolumeTiming", "SliceTiming", "SliceEncodingDirection",
                                    "DelayTime", "FrameAcquisitionDuration", "AcquisitionDuration"]

    static func sidecarURL(_ image: URL) -> URL {
        let nifti = image.pathExtension == "gz" ? image.deletingPathExtension() : image
        return nifti.deletingPathExtension().appendingPathExtension("json")
    }

    static func sidecar(at image: URL) throws -> [String: JSONValue] {
        let json = sidecarURL(image)
        return try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: json))
    }

    // In a native BOLD timing override, null removes the scanner's local key.
    // A value inherited from a higher directory will still apply.
    static func localMetadata(_ source: [String: JSONValue], overrides: [String: JSONValue]) -> [String: JSONValue] {
        var local = source
        for (key, value) in overrides {
            local[key] = keys.contains(key) && value == .null ? nil : value
        }
        return local
    }

    private static func number(_ value: JSONValue?) -> Double? {
        guard case .number(let n) = value, n.isFinite else { return nil }
        return n
    }

    private static func times(_ value: JSONValue?, count: Int) -> [Double]? {
        guard case .array(let array) = value, array.count == count else { return nil }
        let numbers = array.compactMap(number)
        return numbers.count == count && numbers.allSatisfy { $0 >= 0 } ? numbers : nil
    }

    func issue(metadata m: [String: JSONValue], version: String, sparse: Bool) -> ReviewStep? {
        func issue(_ key: String, _ message: String, header: Bool = false, blocking: Bool = true) -> ReviewStep {
            NativeRules.step("bold-" + key, message,
                             header ? "Check the image assignment and reimport if the converted header is incorrect."
                                    : "Check the scanner sidecar, matching rule overrides and applicable dataset sidecars. Enter verified BIDS timing in seconds.",
                             header ? "evidence" : "sidecars", header ? "Inspect header evidence" : "Review sidecar overrides", blocking: blocking)
        }
        guard dimensions.count == 4 else {
            return issue("dimensions", "BOLD requires 4 dimensions. This image has \(dimensions.count).", header: true)
        }
        let fixed = m["RepetitionTime"] != nil
        guard fixed != (m["VolumeTiming"] != nil) else {
            return issue("timing-scheme", fixed ? "Both RepetitionTime and VolumeTiming are present. Choose one timing scheme."
                                                : "BOLD needs RepetitionTime or VolumeTiming.")
        }
        let legacy = version == "1.10.0"
        let duration = legacy ? "AcquisitionDuration" : "FrameAcquisitionDuration"
        var tr: Double?
        if fixed {
            guard let value = Self.number(m["RepetitionTime"]), value > 0 else {
                return issue("tr", "RepetitionTime must be a positive number in seconds.")
            }
            guard let headerTRSeconds, headerTRSeconds > 0 else {
                return issue("header-tr", "The NIfTI header needs a positive time interval and temporal units in seconds, milliseconds or microseconds.", header: true)
            }
            guard abs(headerTRSeconds - value) < 0.001 else {
                return issue("tr-mismatch", "RepetitionTime is \(value) s. The NIfTI header gives \(headerTRSeconds) s.")
            }
            tr = value
            if m[duration] != nil { return issue("duration-conflict", "\(duration) cannot accompany RepetitionTime in BIDS \(version).") }
            if let delay = m["DelayTime"], !(Self.number(delay).map { $0 >= 0 } ?? false) {
                return issue("delay", "DelayTime must be a nonnegative number in seconds.")
            }
            if sparse && m["SliceTiming"] == nil && m["DelayTime"] == nil {
                return issue("sparse", "This sparse BOLD run needs DelayTime or SliceTiming.")
            }
        } else {
            let volumes = dimensions[3]
            guard let onsets = Self.times(m["VolumeTiming"], count: volumes) else {
                return issue("volume-count", "VolumeTiming needs \(volumes) nonnegative numeric onsets, one per saved BOLD volume.")
            }
            if zip(onsets, onsets.dropFirst()).contains(where: { $0 > $1 }) {
                return issue("volume-order", "VolumeTiming decreases between volumes.")
            }
            if m["DelayTime"] != nil { return issue("delay-conflict", "DelayTime cannot accompany VolumeTiming.") }
            if m["SliceTiming"] == nil {
                if sparse { return issue("sparse", "Sparse BOLD with VolumeTiming needs SliceTiming.") }
                if m[duration] == nil && m["AcquisitionDuration"] == nil {
                    return issue("missing-duration", "VolumeTiming needs SliceTiming or \(duration) in BIDS \(version).")
                }
            }
        }
        for key in legacy ? ["AcquisitionDuration"] : ["FrameAcquisitionDuration", "AcquisitionDuration"] {
            if let value = m[key], !(Self.number(value).map { $0 > 0 } ?? false) {
                return issue("duration", "\(key) must be a positive number in seconds.")
            }
        }
        if let slices = m["SliceTiming"] {
            var axis = 2
            if let direction = m["SliceEncodingDirection"] {
                guard case .string(let code) = direction, let index = ["i", "i-", "j", "j-", "k", "k-"].firstIndex(of: code) else {
                    return issue("slice-axis", "SliceEncodingDirection needs a valid NIfTI slice axis.")
                }
                if !legacy { axis = index / 2 }
            }
            guard let values = Self.times(slices, count: dimensions[axis]) else {
                return issue("slice-count", "SliceTiming needs \(dimensions[axis]) nonnegative numeric times for the slice axis.")
            }
            if let tr, values.contains(where: { $0 > tr }) {
                return issue("slice-range", "SliceTiming contains a time greater than RepetitionTime (\(tr) s).")
            }
        }
        if !legacy && !fixed && m["FrameAcquisitionDuration"] == nil && m["AcquisitionDuration"] != nil {
            return issue("legacy-duration", "AcquisitionDuration is deprecated for volume timing in BIDS \(version). Verify its meaning before using FrameAcquisitionDuration.", blocking: false)
        }
        return nil
    }
}

/// Resolve only BOLD sidecars on the planned path. Cache directory listings and
/// decoded timing fields for one assessment (or one locked publication).
struct InheritedBOLDTiming {
    private var files: [URL: [URL]] = [:]
    private var timing: [URL: [String: JSONValue]] = [:]

    mutating func effective(local: [String: JSONValue], stem: String, output: String) throws -> [String: JSONValue] {
        guard !output.isEmpty, !stem.isEmpty else { return local }
        let root = URL(fileURLWithPath: NSString(string: output).expandingTildeInPath)
        let path = stem.split(separator: "/")
        let entities = Set(path.last!.split(separator: "_").dropLast())
        var dir = root
        var metadata: [String: JSONValue] = [:]
        for level in path.indices {
            if level > 0 { dir.appendPathComponent(String(path[level - 1])) }
            if files[dir] == nil {
                do {
                    files[dir] = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                        .filter { $0.lastPathComponent == "bold.json" || $0.lastPathComponent.hasSuffix("_bold.json") }
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                    files[dir] = []
                }
            }
            let matches = files[dir, default: []].filter {
                Set($0.deletingPathExtension().lastPathComponent.split(separator: "_").dropLast()).isSubset(of: entities)
            }
            if matches.count > 1 || (level == path.count - 1 && !matches.isEmpty) {
                let names = matches.map(\.lastPathComponent).sorted().joined(separator: ", ")
                throw Engine.engineError("Ambiguous BOLD sidecars for \(stem) in \(dir.lastPathComponent): \(names). Review the destination metadata.")
            }
            if let file = matches.first {
                if timing[file] == nil {
                    let data = try Data(contentsOf: file)
                    timing[file] = try JSONDecoder().decode([String: JSONValue].self, from: data).filter { BOLDTimingEvidence.keys.contains($0.key) }
                }
                metadata.merge(timing[file, default: [:]]) { _, lower in lower }
            }
        }
        return metadata.merging(local) { _, specific in specific }
    }
}
