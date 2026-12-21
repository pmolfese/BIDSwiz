// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import simd
import CoreGraphics
import ImageIO

struct Defacer {
    static let preferenceKey = "defaceT1w"
    static let originals = "sourcedata/pre-deface/"
    static func applies(to output: BIDSAssignment?) -> Bool {
        output?.datatype == "anat" && output?.suffix == "T1w"
    }

    struct Review: Encodable {
        let image: String
        let original: String
        let preview: String
        let method = "BIDSwiz native affine, AFNI symmetric shell 2.1 (corrected)"
        let volume: Int
        let correlation: Float
        let voxelsZeroed: Int
    }

    private let registration: DefacerRegistration
    private let shell: DefacerGrid
    private let mask: [UInt8]
    private final class BundleMarker {}

    static func reference(_ name: String) throws -> URL {
        guard let url = Bundle(for: BundleMarker.self).url(forResource: "defacer-" + name, withExtension: "nii.gz") else {
            throw Engine.engineError("Cannot find the bundled Defacer reference. Reinstall BIDSwiz.")
        }
        return url
    }

    init() throws {
        func load(_ name: String) throws -> (DefacerImage, Data) {
            try NativeNIfTIHeader.withHeader(at: Self.reference(name)) { header, file in
                let image = try DefacerImage(header, file: file)
                return (image, try image.read(file))
            }
        }
        let (head, anatomy) = try load("head")
        let (weight, weights) = try load("weight")
        let (face, binary) = try load("mask")
        guard head.grid.size == SIMD3(97, 115, 97), head.grid.size == weight.grid.size,
              head.grid.voxelToRAS == weight.grid.voxelToRAS, face.scalar == .uint8,
              face.grid.size == SIMD3(193, 379, 363) else {
            throw Engine.engineError("Invalid Defacer reference data.")
        }
        registration = try DefacerRegistration(grid: head.grid, head: head.intensities(anatomy),
                                               weights: weight.intensities(weights))
        shell = face.grid
        mask = Array(binary)
    }

    /// AFNIKit's pull convention. Invert the fitted template-to-subject
    /// transform to look up the nearest shell voxel at each native voxel.
    private func mappedMask(grid: DefacerGrid, fit: DefacerRegistration.Fit, values: [Float]) throws -> ([UInt8], Int) {
        let map = shell.voxelToRAS.inverse * fit.templateToSubject.inverse * grid.voxelToRAS
        let d = grid.size
        var result = [UInt8](repeating: 0, count: grid.count)
        var changed = 0, removed = 0.0, total = 0.0
        for z in 0..<d.z {
            try Task.checkCancellation()
            for y in 0..<d.y {
                let row = map * SIMD4(0, Float(y), Float(z), 1)
                for x in 0..<d.x {
                    let i = x + d.x * (y + d.y * z)
                    let intensity = abs(Double(values[i]))
                    total += intensity
                    guard let j = Self.nearest(row + map[0] * Float(x), size: shell.size), mask[j] != 0 else { continue }
                    result[i] = 1
                    if intensity > 0 { changed += 1 }
                    removed += intensity
                }
            }
        }
        guard removed > total * 0.001, removed < total * 0.45 else {
            throw Engine.engineError("Implausible face mask overlap. Check head coverage and orientation.")
        }
        return (result, changed)
    }

    private static func nearest(_ point: SIMD4<Float>, size d: SIMD3<Int>) -> Int? {
        let p = SIMD3(point.x, point.y, point.z) + 0.5
        guard all(p .>= 0), all(p .< SIMD3<Float>(d)) else { return nil }
        return Int(p.x) + d.x * (Int(p.y) + d.y * Int(p.z))
    }

    /// Write only into the export transaction. Retain the exact converter files
    /// privately and use that snapshot as the input for every frame.
    func stage(image: URL, relative: String, in publish: URL) throws -> [Review] {
        let original = Self.originals + relative
        let source = publish.appendingPathComponent(original)
        let fm = FileManager.default
        try fm.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        for (from, to) in [(image, source), (BOLDTimingEvidence.sidecarURL(image), BOLDTimingEvidence.sidecarURL(source))] {
            let info = try from.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else {
                throw Engine.engineError("Expected regular T1w image and sidecar files.")
            }
            try fm.copyItem(at: from, to: to)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: to.path)
        }
        let output = publish.appendingPathComponent(relative)
        return try NativeNIfTIHeader.withHeader(at: source) { header, file in
            let volume = try DefacerImage(header, file: file)
            guard let dest = gzopen(output.path, output.pathExtension == "gz" ? "wb" : "wbT") else {
                throw Engine.engineError("Cannot create defaced image.")
            }
            var closed = false
            defer { if !closed { gzclose(dest) } }
            func write(_ data: Data) throws {
                guard data.withUnsafeBytes({ gzwrite(dest, $0.baseAddress, UInt32($0.count)) }) == data.count else {
                    throw Engine.engineError("Cannot write defaced image.")
                }
            }
            try write(volume.outputHeader())
            var reviews = [Review]()
            for frame in 1...volume.frames {
                try Task.checkCancellation()
                var bytes = try volume.read(file)
                let values = try volume.intensities(bytes)
                let fit = try registration.fit(values, grid: volume.grid)
                let (mask, changed) = try mappedMask(grid: volume.grid, fit: fit, values: values)
                let preview = original + ".vol-\(frame).png"
                try Self.preview(values, mask: mask, grid: volume.grid, fit: fit, to: publish.appendingPathComponent(preview))
                volume.apply(mask: mask, values: values, bytes: &bytes)
                try write(bytes)
                reviews.append(Review(image: relative, original: original, preview: preview, volume: frame,
                                      correlation: fit.correlation, voxelsZeroed: changed))
            }
            var extra: UInt8 = 0
            guard gzread(file, &extra, 1) == 0, gzeof(file) != 0 else {
                throw Engine.engineError("Unexpected or damaged T1w voxel data.")
            }
            closed = true
            guard gzclose(dest) == Z_OK else { throw Engine.engineError("Cannot finish defaced image.") }
            return reviews
        }
    }

    /// Sample both rows from the subject grid. Top shows the mask over the
    /// original, bottom the result. This PNG must stay with the private files.
    private static func preview(_ values: [Float], mask: [UInt8], grid: DefacerGrid,
                                fit: DefacerRegistration.Fit, to url: URL) throws {
        let side = 224, width = 4 * side, height = 2 * side
        let map = grid.voxelToRAS.inverse * fit.templateToSubject
        let high = fit.displayMaximum
        var pixels = [UInt8](repeating: 0, count: width * height * 3)
        for y in 0..<side {
            for x in 0..<side {
                let u = Float(x - side / 2), v = Float(side / 2 - y)
                let planes: [SIMD4<Float>] = [[0, u, v, 1], [u, 62, v, 1], [u, v, -20, 1], [u, v, 5, 1]]
                for (column, point) in planes.enumerated() {
                    guard let i = nearest(map * point, size: grid.size) else { continue }
                    let gray = UInt8(min(255, max(0, 220 * values[i] / high)))
                    let j = 3 * (y * width + column * side + x)
                    if mask[i] != 0 {
                        pixels[j] = 85 + gray / 2
                        pixels[j + 1] = gray / 2
                        pixels[j + 2] = gray / 3
                    } else {
                        for c in 0..<3 {
                            pixels[j + c] = gray
                            pixels[j + c + 3 * width * side] = gray
                        }
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24,
                                  bytesPerRow: width * 3, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw Engine.engineError("Cannot create Defacer preview.")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw Engine.engineError("Cannot write Defacer preview.") }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
