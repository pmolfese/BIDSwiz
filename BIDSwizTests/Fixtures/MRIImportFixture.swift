// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

final class MRIImportFixture {
    let root: URL
    let input: URL
    let images: URL
    let output: URL
    let converter: URL

    init(root: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)) throws {
        self.root = root
        input = root.appendingPathComponent("dicoms")
        images = root.appendingPathComponent("fixtures")
        output = root.appendingPathComponent("dataset")
        converter = root.appendingPathComponent("converter")
        let fm = FileManager.default
        for dir in [input, images, output] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        try ImageFixture.dicom().write(to: input.appendingPathComponent("input.dcm"))
        try """
        #!/bin/sh
        while [ "$1" != "-o" ]; do shift; done
        cp "$(dirname "$0")"/fixtures/* "$2/"
        """.write(to: converter, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: converter.path)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func importWorkspace() throws -> ImportWorkspace {
        try NativeImport.index(paths: [input.path], cache: root.appendingPathComponent("review").path,
                               output: output.path, executable: converter.path, progress: NativeProgress { _ in })
    }
}

extension MRIImportFixture {
    static let bval = "0 50 1e3 1000  \r\n"
    static let bvec = "0\t0\t0.707\t-1\r\n0 0 -0.707 0\r\n0 0 0 0\r\n"

    func gradientPair(_ dir: URL, stem: String, values: String?, vectors: String?) throws {
        for (ext, content) in [("bval", values), ("bvec", vectors)] {
            let file = dir.appendingPathComponent(stem + "." + ext)
            if let content { try Data(content.utf8).write(to: file) }
            else if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        }
    }
    func stem(_ i: Int) -> String { "1.2.3_4.5.\(i)_image" }

    func prepareDiffusionSeries() throws -> ProtocolConfiguration {
        let dwi = BIDSAssignment(datatype: "dwi", suffix: "dwi", entities: ["run": "1"])
        let epi = BIDSAssignment(datatype: "fmap", suffix: "epi", entities: ["dir": "PA", "run": "1"])
        let sbref = BIDSAssignment(datatype: "dwi", suffix: "sbref")
        let names = ["DWI_SBRef", "DWI", "TOPUP PA", "DTI single-band reference"]
        let config = ProtocolConfiguration(rules: Swift.zip(names, [dwi, dwi, epi, sbref]).map { name, target in
            MappingRule(name: name, conditions: [MatchCondition(value: name)], output: target)
        })
        for (i, name) in names.enumerated() {
            let count: UInt32 = i == 3 ? 1 : 4
            let image = images.appendingPathComponent(stem(i) + ".nii")
            try ImageFixture.timingImage(shape: [2, 2, 2, count], bigEndian: i == 1).write(to: image)
            var meta: [String: JSONValue] = ["Modality": .string("MR"), "SeriesDescription": .string(name), "SeriesNumber": .number(Double(i))]
            if i == 1 { meta["MultibandAccelerationFactor"] = .number(3) }
            if i == 2 { meta.merge(["PhaseEncodingDirection": .string("j-"), "TotalReadoutTime": .number(0.04)]) { _, v in v } }
            try NativeConversion.writeJSON(meta, images.appendingPathComponent(stem(i) + ".json"))
            if i != 3 { try gradientPair(images, stem: stem(i), values: Self.bval, vectors: Self.bvec) }
        }
        return config
    }
}
