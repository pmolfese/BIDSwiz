// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

extension DICOMSeries {
    // Workspaces imported before gradient checks can still use their cached files.
    var reviewedGradients: GradientEvidence {
        if let gradients { return gradients }
        guard let convertedImage else { return .absent }
        return GradientFiles(image: URL(fileURLWithPath: convertedImage)).evidence(volumes: volumeCount ?? 0)
    }
}

struct GradientFiles {
    var bval: URL?
    var bvec: URL?

    init(image: URL) {
        let nifti = image.pathExtension == "gz" ? image.deletingPathExtension() : image
        let stem = nifti.deletingPathExtension()
        let values = stem.appendingPathExtension("bval")
        let vectors = stem.appendingPathExtension("bvec")
        bval = FileManager.default.fileExists(atPath: values.path) ? values : nil
        bvec = FileManager.default.fileExists(atPath: vectors.path) ? vectors : nil
    }

    init() {}

    func evidence(volumes: Int) -> GradientEvidence {
        if bval == nil && bvec == nil { return .absent }
        guard let bval, let bvec else {
            return .invalid("Missing .\(bval == nil ? "bval" : "bvec") companion for the gradient table.")
        }
        do {
            let values = try rows(bval, expected: 1, volumes: volumes)[0]
            let vectors = try rows(bvec, expected: 3, volumes: volumes)
            for (i, b) in values.enumerated() {
                guard b >= 0 else { return .invalid("Negative b-value at volume \(i + 1).") }
                let norm = hypot(hypot(vectors[0][i], vectors[1][i]), vectors[2][i])
                if norm == 0 && b < 100 { continue }
                // Rounding each unit-vector component to three decimals can change
                // its norm by up to sqrt(3) * 0.0005.
                guard abs(norm - 1) <= 0.001 else {
                    return .invalid("The b-vector at volume \(i + 1) has norm \(norm) at b=\(b). Check the original gradient table.")
                }
            }
            return .valid(hasLowB: values.contains { $0 < 100 })
        } catch { return .invalid(error.localizedDescription) }
    }

    private func rows(_ file: URL, expected: Int, volumes: Int) throws -> [[Double]] {
        let text = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.count == expected else {
            throw Engine.engineError("\(file.lastPathComponent) needs \(expected) rows. Found \(lines.count).")
        }
        return try lines.enumerated().map { row, line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == volumes else {
                throw Engine.engineError("\(file.lastPathComponent) row \(row + 1) has \(fields.count) values for \(volumes) NIfTI volumes.")
            }
            return try fields.enumerated().map { i, field in
                guard let value = Double(field), value.isFinite,
                      field.utf8.allSatisfy({ "0123456789-+.eE".utf8.contains($0) }) else {
                    throw Engine.engineError("\(file.lastPathComponent) row \(row + 1), volume \(i + 1) needs a finite number.")
                }
                return value
            }
        }
    }

    func copy(to image: URL) throws {
        let stem = (image.pathExtension == "gz" ? image.deletingPathExtension() : image).deletingPathExtension()
        for file in [bval, bvec].compactMap({ $0 }) {
            try FileManager.default.copyItem(at: file, to: stem.appendingPathExtension(file.pathExtension))
        }
    }
}

enum GradientRole {
    case diffusion, reference, epi
    init?(_ output: BIDSAssignment?) {
        switch (output?.datatype, output?.suffix) {
        case ("dwi", "dwi"): self = .diffusion
        case ("dwi", "sbref"), ("func", "sbref"): self = .reference
        case ("fmap", "epi"): self = .epi
        default: return nil
        }
    }

    func issue(_ evidence: GradientEvidence) -> ReviewStep? {
        let message: String
        switch evidence {
        case .invalid(let error): message = error
        case .absent where self == .diffusion: message = "DWI needs a matching .bval and .bvec pair."
        case .valid where self == .reference:
            return NativeRules.step("gradient-reference", "This reference carries diffusion gradients.",
                                    "Assign dwi/dwi and distinguish the single-band acquisition with an acq label.", "suffix", "Review scan assignment")
        case .valid(false) where self == .epi: message = "An EPI fieldmap with gradients needs at least one b-value below 100 s/mm²."
        default: return nil
        }
        return NativeRules.step("gradients", message, "Check the gradient files against the image volume count and reimport corrected inputs, or inspect inherited gradients in the destination.",
                                "evidence", "Inspect gradient evidence")
    }
}

/// Each gradient extension inherits independently from the nearest applicable
/// directory. Files at the same level cannot both describe the planned image.
struct DatasetGradients {
    private var directories: [URL: [URL]] = [:]

    mutating func effective(local: GradientEvidence, stem: String, output: String, volumes: Int) throws -> GradientEvidence {
        if case .invalid = local { return local }
        guard !output.isEmpty, !stem.isEmpty else { return local }
        let components = stem.split(separator: "/")
        let name = components.last!.split(separator: "_")
        let entities = Set(name.dropLast())
        var dir = URL(fileURLWithPath: NSString(string: output).expandingTildeInPath)
        var inherited = GradientFiles()
        for level in components.indices {
            if level > 0 { dir.appendPathComponent(String(components[level - 1])) }
            if directories[dir] == nil {
                do {
                    directories[dir] = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                        .filter { $0.pathExtension == "bval" || $0.pathExtension == "bvec" }
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                    directories[dir] = []
                }
            }
            var seen = Set<String>()
            for file in directories[dir, default: []] {
                let tokens = file.deletingPathExtension().lastPathComponent.split(separator: "_")
                guard tokens.last == name.last, Set(tokens.dropLast()).isSubset(of: entities) else { continue }
                let ext = file.pathExtension
                guard seen.insert(ext).inserted, level < components.count - 1 || local == .absent else {
                    throw Engine.engineError("Ambiguous .\(ext) files for \(stem) in \(dir.lastPathComponent).")
                }
                if ext == "bval" { inherited.bval = file } else { inherited.bvec = file }
            }
        }
        return local == .absent ? inherited.evidence(volumes: volumes) : local
    }
}
