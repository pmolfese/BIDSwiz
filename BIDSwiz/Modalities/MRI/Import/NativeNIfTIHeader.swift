//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.


// Adapted from afni_swift AFNIKit/NIfTI/NIfTI1.swift and Support/ByteOrder.swift.
import Foundation

struct NativeNIfTIHeader {
    let bytes: Data
    let little: Bool
    let dimensions: [Int]

    static func integer<T: FixedWidthInteger>(_ type: T.Type, in bytes: UnsafeRawBufferPointer,
                                               at offset: Int, little: Bool) -> T {
        let raw = bytes.loadUnaligned(fromByteOffset: offset, as: T.self)
        return little ? T(littleEndian: raw) : T(bigEndian: raw)
    }
    func short(_ offset: Int) -> Int {
        bytes.withUnsafeBytes { Int(Self.integer(Int16.self, in: $0, at: offset, little: little)) }
    }
    func float(_ offset: Int) -> Double {
        bytes.withUnsafeBytes { Double(Float(bitPattern: Self.integer(UInt32.self, in: $0, at: offset, little: little))) }
    }

    static func withHeader<T>(at url: URL, _ body: (Self, gzFile) throws -> T) throws -> T {
        guard let file = gzopen(url.path, "rb") else { throw Engine.engineError("Could not open the NIfTI image.") }
        defer { gzclose(file) }
        var data = Data(count: 348)
        guard data.withUnsafeMutableBytes({ gzread(file, $0.baseAddress, 348) }) == 348 else {
            throw Engine.engineError("Truncated NIfTI header in \(url.lastPathComponent).")
        }
        let size = data.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        let little = Int32(littleEndian: size) == 348
        guard little || Int32(bigEndian: size) == 348, data[344..<348].elementsEqual([110, 43, 49, 0]) else {
            throw Engine.engineError("Expected a single-file NIfTI-1 image.")
        }
        let dim = data.withUnsafeBytes { bytes in
            (0..<8).map { Int(integer(Int16.self, in: bytes, at: 40 + 2 * $0, little: little)) }
        }
        guard (1...7).contains(dim[0]), dim[1...dim[0]].allSatisfy({ $0 > 0 }) else {
            throw Engine.engineError("Invalid NIfTI dimensions.")
        }
        return try body(Self(bytes: data, little: little, dimensions: Array(dim[1...dim[0]])), file)
    }

    func timingEvidence(metadata: [String: JSONValue]) -> BOLDTimingEvidence {
        let scale: Double?
        switch bytes[123] & 0x38 {
        case 8: scale = 1
        case 16: scale = 0.001
        case 24: scale = 0.000001
        default: scale = nil
        }
        let interval = float(92)
        return BOLDTimingEvidence(dimensions: dimensions, headerTRSeconds: interval.isFinite ? scale.map { interval * $0 } : nil,
                                  metadata: metadata.filter { BOLDTimingEvidence.keys.contains($0.key) })
    }

    static func volumeCount(at url: URL) throws -> Int {
        try withHeader(at: url) { header, _ in header.dimensions.count >= 4 ? header.dimensions[3] : 1 }
    }
}
