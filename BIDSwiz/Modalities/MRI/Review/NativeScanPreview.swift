//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.


// Adapted from afni_swift's NIfTI-1 scalar decoding, scaling and x-fastest voxel indexing.
import Foundation

struct NativeSlice {
    let width: Int
    let height: Int
    let aspect: Double
    let pixels: Data
}

enum NativeScanPreview {
    static func load(series: DICOMSeries) async throws -> [NativeSlice] {
        try slices(at: series.cachedImageURL())
    }

    private enum Scalar: Int {
        case uint8 = 2, int16 = 4, int32 = 8, float32 = 16, float64 = 64
        case int8 = 256, uint16 = 512, uint32 = 768, int64 = 1024, uint64 = 1280
        var width: Int {
            switch self {
            case .uint8, .int8: 1
            case .uint16, .int16: 2
            case .uint32, .int32, .float32: 4
            case .uint64, .int64, .float64: 8
            }
        }
        func value(in bytes: UnsafeRawBufferPointer, at offset: Int, little: Bool) -> Double {
            func read<T: FixedWidthInteger>(_ type: T.Type) -> T {
                NativeNIfTIHeader.integer(type, in: bytes, at: offset, little: little)
            }
            switch self {
            case .uint8: return Double(bytes[offset])
            case .int8: return Double(Int8(bitPattern: bytes[offset]))
            case .uint16: return Double(read(UInt16.self))
            case .int16: return Double(read(Int16.self))
            case .uint32: return Double(read(UInt32.self))
            case .int32: return Double(read(Int32.self))
            case .uint64: return Double(read(UInt64.self))
            case .int64: return Double(read(Int64.self))
            case .float32: return Double(Float(bitPattern: read(UInt32.self)))
            case .float64: return Double(bitPattern: read(UInt64.self))
            }
        }
    }

    static func slices(at url: URL) throws -> [NativeSlice] {
        try NativeNIfTIHeader.withHeader(at: url) { header, file in
            guard let scalar = Scalar(rawValue: header.short(70)), header.short(72) == scalar.width * 8 else {
                throw Engine.engineError("This NIfTI voxel datatype is unsupported for preview.")
            }
            let offset = header.float(108)
            guard offset.isFinite, offset >= 352, offset <= Double(Int32.max), offset.rounded(.down) == offset,
                  gzseek(file, Int(offset), SEEK_SET) == Int(offset) else { throw Engine.engineError("Invalid NIfTI voxel offset.") }
            let dims = header.dimensions + [1, 1]
            let nx = dims[0], ny = dims[1], nz = dims[2]
            let strides = [1, nx, nx * ny]
            let middle = [nx / 2, ny / 2, nz / 2]
            let spacing = (0..<3).map { axis in
                let size = abs(header.float(80 + 4 * axis))
                return size.isFinite && size > 0 ? size : 1
            }
            let slope = header.float(112), intercept = header.float(116)
            // Keep at most three thumbnail planes, even for a long compressed time series.
            struct Sample { let voxel: Int; let pixel: Int }
            var samples: [Sample] = []
            var planes: [(Int, Int, Double, Range<Int>)] = []
            for (axis, horizontal, vertical) in [(0, 1, 2), (1, 0, 2), (2, 0, 1)] {
                let width = min(256, dims[horizontal]), height = min(256, dims[vertical])
                let first = samples.count
                let aspect = Double(dims[horizontal]) * spacing[horizontal] / (Double(dims[vertical]) * spacing[vertical])
                planes.append((width, height, aspect, first..<(first + width * height)))
                for row in 0..<height {
                    let y = (height - 1 - row) * (dims[vertical] - 1) / max(1, height - 1)
                    for column in 0..<width {
                        let x = column * (dims[horizontal] - 1) / max(1, width - 1)
                        let voxel = middle[axis] * strides[axis] + x * strides[horizontal] + y * strides[vertical]
                        samples.append(Sample(voxel: voxel, pixel: samples.count))
                    }
                }
            }
            samples.sort { $0.voxel < $1.voxel }
            var values = Array(repeating: 0.0, count: samples.count)
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            var firstVoxel = 0, sample = 0
            let volume = nx * ny * nz
            while sample < samples.count {
                try Task.checkCancellation()
                let count = min(buffer.count / scalar.width, volume - firstVoxel)
                let bytes = count * scalar.width
                guard gzread(file, &buffer, UInt32(bytes)) == bytes else { throw Engine.engineError("Truncated NIfTI voxel data.") }
                buffer.withUnsafeBytes { block in
                    while sample < samples.count && samples[sample].voxel < firstVoxel + count {
                        let target = samples[sample]
                        let raw = scalar.value(in: block, at: (target.voxel - firstVoxel) * scalar.width, little: header.little)
                        values[target.pixel] = slope.isFinite && slope != 0 ? raw * slope + intercept : raw
                        sample += 1
                    }
                }
                firstVoxel += count
            }
            let sorted = values.filter(\.isFinite).sorted()
            guard let minValue = sorted.first, let maxValue = sorted.last else { throw Engine.engineError("No finite voxel values in these slices.") }
            var low = sorted[(sorted.count - 1) / 100], high = sorted[(sorted.count - 1) * 99 / 100]
            if low == high { low = minValue; high = maxValue }
            return planes.map { width, height, aspect, range in
                let pixels = values[range].map { value -> UInt8 in
                    guard value.isFinite, high > low else { return 0 }
                    let level = (value - low) / (high - low)
                    return level.isFinite ? UInt8(255 * min(1, max(0, level))) : 0
                }
                return NativeSlice(width: width, height: height, aspect: aspect, pixels: Data(pixels))
            }
        }
    }
}
