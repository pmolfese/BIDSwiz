// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import simd

/// Adapted from AFNIKit/Volume/Geometry.swift. All transforms here use RAS mm.
struct DefacerGrid {
    let size: SIMD3<Int>
    let voxelToRAS: simd_float4x4
    var count: Int { size.x * size.y * size.z }

    init(_ header: NativeNIfTIHeader) throws {
        let dims = header.dimensions
        guard dims.count >= 3, dims.dropFirst(4).allSatisfy({ $0 == 1 }) else {
            throw Engine.engineError("Expected a 3D T1w image or a series of 3D volumes.")
        }
        size = SIMD3(dims.prefix(3))
        guard size.x * size.y * size.z <= 128 * 1024 * 1024 else {
            throw Engine.engineError("This T1w volume exceeds the Defacer memory limit.")
        }
        func f(_ offset: Int) -> Float { Float(header.float(offset)) }
        var m: simd_float4x4
        if header.short(254) > 0 {
            m = simd_float4x4(rows: [SIMD4(f(280), f(284), f(288), f(292)),
                                     SIMD4(f(296), f(300), f(304), f(308)),
                                     SIMD4(f(312), f(316), f(320), f(324)), [0, 0, 0, 1]])
        } else if header.short(252) > 0 {
            var v = SIMD3(f(256), f(260), f(264))
            let a2 = 1 - length_squared(v)
            guard a2 >= -0.001, min(f(80), f(84), f(88)) > 0 else { throw Self.geometryError }
            if a2 < 1e-7 { v = normalize(v) }
            let q = simd_quatf(real: a2 < 1e-7 ? 0 : sqrt(a2), imag: v)
            m = simd_float4x4(q) * simd_float4x4(diagonal: [f(80), f(84), f(76) < 0 ? -f(88) : f(88), 1])
            m[3] = [f(268), f(272), f(276), 1]
        } else {
            throw Self.geometryError
        }
        let mm: Float
        switch header.bytes[123] & 7 {
        case 1: mm = 1000
        case 2: mm = 1
        case 3: mm = 0.001
        default: throw Self.geometryError
        }
        m = simd_float4x4(diagonal: [mm, mm, mm, 1]) * m
        guard (0..<4).allSatisfy({ simd_abs(m[$0]).max() < 1e6 }),
              abs(m.determinant) > 0.001, abs(m.determinant) < 1000 else { throw Self.geometryError }
        voxelToRAS = m
    }

    private static var geometryError: NSError {
        Engine.engineError("Defacer needs a valid spatial orientation (sform or qform) and spatial units.")
    }
}

struct DefacerImage {
    let header: NativeNIfTIHeader
    let grid: DefacerGrid
    let scalar: NativeNIfTIHeader.Scalar
    let slope: Double
    let intercept: Double
    var frames: Int { header.dimensions.count > 3 ? header.dimensions[3] : 1 }

    init(_ header: NativeNIfTIHeader, file: gzFile) throws {
        self.header = header
        grid = try DefacerGrid(header)
        let offset = header.float(108)
        guard let type = NativeNIfTIHeader.Scalar(rawValue: header.short(70)),
              header.short(72) == type.width * 8, let start = Int(exactly: offset),
              start >= 352, start <= Int32.max, gzseek(file, start, SEEK_SET) == start else {
            throw Engine.engineError("Unsupported NIfTI datatype or voxel offset.")
        }
        scalar = type
        slope = header.float(112) == 0 ? 1 : header.float(112)
        intercept = header.float(112) == 0 ? 0 : header.float(116)
        guard slope.isFinite, intercept.isFinite else { throw Engine.engineError("Invalid T1w intensity scaling.") }
    }

    func read(_ file: gzFile) throws -> Data {
        var bytes = Data(count: grid.count * scalar.width)
        let expected = bytes.count
        guard bytes.withUnsafeMutableBytes({ gzread(file, $0.baseAddress, UInt32(expected)) }) == expected else {
            throw Engine.engineError("Truncated NIfTI volume.")
        }
        return bytes
    }

    func intensities(_ bytes: Data) throws -> [Float] {
        try bytes.withUnsafeBytes { raw in
            var values = [Float](repeating: 0, count: grid.count)
            for i in values.indices {
                let value = scalar.value(in: raw, at: i * scalar.width, little: header.little)
                values[i] = Float(value * slope + intercept)
                guard values[i].isFinite else { throw Engine.engineError("Non-finite T1w intensity.") }
            }
            return values
        }
    }

    // Preserve geometry and acquisition fields. Drop free text and extensions.
    // With an intercept, raw zero may not mean zero. Store scaled floats instead.
    func outputHeader() -> Data {
        var data = header.bytes
        func put<T: FixedWidthInteger>(_ value: T, at offset: Int) {
            var bits = header.little ? value.littleEndian : value.bigEndian
            withUnsafeBytes(of: &bits) { data.replaceSubrange(offset..<(offset + $0.count), with: $0) }
        }
        for region in [4..<32, 148..<228, 328..<344] { data.resetBytes(in: region) }
        put(Float(352).bitPattern, at: 108)
        if intercept != 0 {
            put(Int16(16), at: 70)
            put(Int16(32), at: 72)
            put(Float(1).bitPattern, at: 112)
            put(UInt32(0), at: 116)
        }
        data.append(contentsOf: [0, 0, 0, 0])
        return data
    }

    func apply(mask: [UInt8], values: [Float], bytes: inout Data) {
        if intercept != 0 {
            bytes = Data(count: grid.count * 4)
            bytes.withUnsafeMutableBytes { raw in
                for i in values.indices where mask[i] == 0 {
                    let bits = values[i].bitPattern
                    raw.storeBytes(of: header.little ? bits.littleEndian : bits.bigEndian,
                                   toByteOffset: 4 * i, as: UInt32.self)
                }
            }
        } else {
            let width = scalar.width
            bytes.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                for i in mask.indices where mask[i] != 0 {
                    memset(raw.baseAddress! + i * width, 0, width)
                }
            }
        }
    }
}
