// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import simd

/// AFNIKit's world-space pattern search, specialized for the nine-parameter
/// shift_rotate_scale fit in afni_refacer2. Only the shell is ever resampled.
struct DefacerRegistration {
    struct Fit {
        let templateToSubject: simd_float4x4
        let displayMaximum: Float
        let correlation: Float
    }
    private struct Sample {
        let ras: SIMD4<Float>
        let intensity: Float
        let weight: Float
    }
    private struct Pose {
        var shift = SIMD3<Float>.zero
        var angles = SIMD3<Float>.zero
        var logScale = SIMD3<Float>.zero

        func matrix(around center: SIMD3<Float>) -> simd_float4x4 {
            let rx = simd_quatf(angle: angles.x, axis: [1, 0, 0])
            let ry = simd_quatf(angle: angles.y, axis: [0, 1, 0])
            let rz = simd_quatf(angle: angles.z, axis: [0, 0, 1])
            var m = simd_float4x4(rz * ry * rx) * simd_float4x4(diagonal: SIMD4(exp(logScale), 1))
            m[3] = SIMD4(center + shift, 1) - m * SIMD4(center, 0)
            return m
        }

        mutating func move(_ axis: Int, _ step: Float) {
            if axis < 3 { shift[axis] += step }
            else if axis < 6 { angles[axis - 3] += step / 90 }
            else { logScale[axis - 6] += step / 90 }
        }
    }

    private let reference: DefacerGrid
    private let head: [Float]
    private let weights: [Float]
    private let coarse: [[Sample]]
    private let fine: [[Sample]]
    private let center: SIMD3<Float>

    init(grid: DefacerGrid, head: [Float], weights: [Float]) {
        // Group by spatial neighborhood once so each candidate can accumulate
        // weighted local Pearson correlations without a resampled volume.
        func lattice(step: Int, block: Int) -> [[Sample]] {
            let d = grid.size
            var blocks = [Int: [Sample]]()
            for z in stride(from: 0, to: d.z, by: step) {
                for y in stride(from: 0, to: d.y, by: step) {
                    for x in stride(from: 0, to: d.x, by: step) {
                        let i = x + d.x * (y + d.y * z)
                        guard weights[i] > 0 else { continue }
                        let key = x / block + d.x * (y / block + d.y * (z / block))
                        let p = grid.voxelToRAS * SIMD4(Float(x), Float(y), Float(z), 1)
                        blocks[key, default: []].append(Sample(ras: p, intensity: head[i], weight: weights[i]))
                    }
                }
            }
            return blocks.keys.sorted().compactMap { blocks[$0] }.filter { $0.count >= 32 }
        }
        reference = grid
        self.head = head
        self.weights = weights
        coarse = lattice(step: 3, block: grid.size.max())
        fine = lattice(step: 2, block: 14)
        center = Self.centroid(head, grid: grid, cap: 2000)
    }

    private static func centroid(_ values: [Float], grid: DefacerGrid, cap: Float) -> SIMD3<Float> {
        let d = grid.size
        let step = max(1, Int(cbrt(Double(grid.count) / 100_000)))
        var sum = SIMD4<Double>.zero
        for z in stride(from: 0, to: d.z, by: step) {
            for y in stride(from: 0, to: d.y, by: step) {
                for x in stride(from: 0, to: d.x, by: step) {
                    let v = values[x + d.x * (y + d.y * z)]
                    guard v > cap * 0.1 else { continue }
                    sum += SIMD4(Double(x), Double(y), Double(z), 1) * Double(min(cap, v))
                }
            }
        }
        let p = sum.w > 0 ? SIMD4<Float>(sum / sum.w) : SIMD4(SIMD3<Float>(d) * 0.5, 1)
        let ras = grid.voxelToRAS * p
        return SIMD3(ras.x, ras.y, ras.z)
    }

    // AFNIKit/Registration/Resampling.swift, trilinear interpolation.
    private static func sample(_ p: SIMD4<Float>, size d: SIMD3<Int>, values: [Float]) -> Float {
        guard d.min() >= 2, p.x >= 0, p.y >= 0, p.z >= 0, p.x <= Float(d.x - 1),
              p.y <= Float(d.y - 1), p.z <= Float(d.z - 1) else { return 0 }
        // At the final voxel use the last interval with interpolation weight 1.
        let x = min(Int(p.x), d.x - 2), y = min(Int(p.y), d.y - 2), z = min(Int(p.z), d.z - 2)
        let u = p.x - Float(x), v = p.y - Float(y), w = p.z - Float(z)
        let start = x + d.x * (y + d.y * z)
        func line(_ i: Int) -> Float { values[i] * (1 - u) + values[i + 1] * u }
        func plane(_ i: Int) -> Float { line(i) * (1 - v) + line(i + d.x) * v }
        return plane(start) * (1 - w) + plane(start + d.x * d.y) * w
    }

    /// Approximate 3dUnifize -GM for fitting only. Estimate the local white
    /// matter level on a coarse lattice, then interpolate gains in subject space.
    private static func normalized(_ raw: [Float], grid: DefacerGrid, cap: Float) throws -> [Float] {
        let d = grid.size
        let m = grid.voxelToRAS
        let spacing = SIMD3(length(m[0]), length(m[1]), length(m[2]))
        guard spacing.min() >= 0.1, spacing.max() <= 10 else { throw Engine.engineError("Unsupported voxel spacing for T1w alignment.") }
        let step = SIMD3<Int>(simd_max(round(10 / spacing), SIMD3(repeating: 1)))
        let size = (d &- 1) / step &+ 2
        guard size.x * size.y * size.z < 1_000_000 else { throw Engine.engineError("T1w field of view is too large for Defacer.") }
        let sampleStep = SIMD3<Int>(simd_max(round(2.5 / spacing), SIMD3(repeating: 1)))
        let radius: Float = 18.3
        var offsets = [SIMD3<Int>]()
        for z in -9...9 {
            for y in -9...9 {
                for x in -9...9 {
                    let delta = SIMD3(x, y, z) &* sampleStep
                    if length(spacing * SIMD3<Float>(delta)) <= radius { offsets.append(delta) }
                }
            }
        }
        var gain = [Float](repeating: 1000 / cap, count: size.x * size.y * size.z)
        var neighbors = [Float]()
        for z in 0..<size.z {
            try Task.checkCancellation()
            for y in 0..<size.y {
                for x in 0..<size.x {
                    let center = SIMD3(x, y, z) &* step
                    neighbors.removeAll(keepingCapacity: true)
                    for offset in offsets {
                        let i = center.x + offset.x, j = center.y + offset.y, k = center.z + offset.z
                        guard i >= 0, i < d.x, j >= 0, j < d.y, k >= 0, k < d.z else { continue }
                        let value = raw[i + d.x * (j + d.y * k)]
                        if value > 0.15 * cap { neighbors.append(value) }
                    }
                    guard neighbors.count >= 32 else { continue }
                    neighbors.sort()
                    let band = neighbors[(neighbors.count * 7 / 10)...(neighbors.count * 8 / 10)]
                    let white = band.reduce(0, +) / Float(band.count)
                    gain[x + size.x * (y + size.y * z)] = 1000 / max(cap * 0.25, white)
                }
            }
        }
        var scaled = [Float](repeating: 0, count: grid.count)
        let scale = SIMD4(1 / SIMD3<Float>(step), 1)
        for z in 0..<d.z {
            try Task.checkCancellation()
            for y in 0..<d.y {
                for x in 0..<d.x {
                    let i = x + d.x * (y + d.y * z)
                    guard raw[i] > 0 else { continue }
                    let p = SIMD4(Float(x), Float(y), Float(z), 1) * scale
                    scaled[i] = min(2000, raw[i] * sample(p, size: size, values: gain))
                }
            }
        }
        // Match the grey matter median to 666 while holding white at 1000.
        let samples = stride(from: 0, to: scaled.count, by: max(1, scaled.count / 100_000)).map { scaled[$0] }.sorted()
        let bright = samples.filter { $0 > 1000 }
        guard !bright.isEmpty else { return scaled }
        let upper = 1000 - 2 * (bright[bright.count / 2] - 1000)
        let gray = samples.filter { $0 >= 400 && $0 <= upper }
        guard !gray.isEmpty else { return scaled }
        let slope = min(2, 334 / (1000 - gray[gray.count / 2]))
        for i in scaled.indices where scaled[i] > 0 {
            scaled[i] = max(0, 1000 + slope * (scaled[i] - 1000))
        }
        return scaled
    }

    private static func intensityCap(_ raw: [Float]) throws -> Float {
        let sorted = stride(from: 0, to: raw.count, by: max(1, raw.count / 100_000)).map { raw[$0] }.sorted()
        let cap = sorted[sorted.count * 99 / 100]
        guard cap > 0, cap > sorted.first! else { throw Engine.engineError("Insufficient T1w intensity contrast for Defacer. Check the scan assignment.") }
        return cap
    }

    func fit(_ raw: [Float], grid: DefacerGrid) throws -> Fit {
        let high = try Self.intensityCap(raw)
        let values = try Self.normalized(raw, grid: grid, cap: high)
        // Robust intensity clipping for fitting only. Local Pearson removes
        // constant gain and offset within each neighborhood.
        let cap = try Self.intensityCap(values)
        let inverse = grid.voxelToRAS.inverse
        func score(_ pose: Pose, local: Bool) -> Float {
            let map = inverse * pose.matrix(around: center)
            var result = 0.0, total = 0.0
            for block in local ? fine : coarse {
                var stats = Correlation()
                for point in block {
                    let value = Self.sample(map * point.ras, size: grid.size, values: values)
                    stats.add(min(max(value, 0), cap), point.intensity, weight: point.weight)
                }
                total += stats.mass
                guard let r = stats.value else { continue }
                if !local { return Float(r) }
                // AFNIKit RegistrationCost.lpa, with template sample weights.
                let z = atanh(min(0.9999, max(-0.9999, r)))
                result += stats.mass * z * abs(z)
            }
            return total > 0 ? Float(abs(result) / total) : 0
        }

        let seed = Self.centroid(values, grid: grid, cap: cap) - center
        let seeds = [Pose(), Pose(shift: seed), Pose(shift: seed * 0.5)]
        var pose = seeds.max { score($0, local: false) < score($1, local: false) }!
        for (step, local) in [(Float(8), false), (4, false), (2, false), (2, true), (1, true), (0.5, true)] {
            var best = score(pose, local: local)
            for _ in 0..<16 {
                try Task.checkCancellation()
                var winner: Pose?
                for axis in 0..<9 {
                    for delta in [-step, step] {
                        var next = pose
                        next.move(axis, delta)
                        guard simd_abs(next.logScale).max() < 0.3, simd_abs(next.angles).max() < 0.7 else { continue }
                        let candidate = score(next, local: local)
                        if candidate > best + 1e-7 {
                            best = candidate
                            winner = next
                        }
                    }
                }
                guard let winner else { break }
                pose = winner
            }
        }
        guard simd_abs(pose.logScale).max() < 0.29, simd_abs(pose.angles).max() < 0.69 else {
            throw Engine.engineError("T1w alignment reached the scale or rotation limit. Check orientation and head coverage.")
        }
        let transform = pose.matrix(around: center)
        let correlation = try validate(templateToSubject: transform, grid: grid, values: values, cap: cap)
        return Fit(templateToSubject: transform, displayMaximum: high, correlation: correlation)
    }

    /// Evaluate the fit on a second lattice between the local search points.
    /// A single sharp voxel is a poor match for an averaged atlas. Apply the
    /// same ~3 mm FWHM Gaussian to both images in 2 mm template coordinates.
    /// Only the score uses these neighborhoods. Mask sampling stays nearest.
    func validate(templateToSubject: simd_float4x4, grid: DefacerGrid,
                  values: [Float], cap: Float) throws -> Float {
        let d = reference.size
        let map = grid.voxelToRAS.inverse * templateToSubject * reference.voxelToRAS
        let last = SIMD3<Float>(grid.size &- 1)
        // Exclude incomplete kernels rather than correlating out-of-grid zeros.
        let extent = simd_abs(map[0]) + simd_abs(map[1]) + simd_abs(map[2])
        let margin = SIMD3(extent.x, extent.y, extent.z)
        let spacing: Float = 2, fwhm: Float = 3
        let neighbor = exp(-4 * log(Float(2)) * spacing * spacing / (fwhm * fwhm))
        let kernel = [Float(1), neighbor, neighbor * neighbor, neighbor * neighbor * neighbor]
        var offsets = [(index: Int, delta: SIMD4<Float>, weight: Float)]()
        for z in -1...1 {
            for y in -1...1 {
                for x in -1...1 {
                    let delta = map * SIMD4(Float(x), Float(y), Float(z), 0)
                    offsets.append((x + d.x * (y + d.y * z), delta, kernel[abs(x) + abs(y) + abs(z)]))
                }
            }
        }

        var global = Correlation()
        var regions = [Correlation](repeating: Correlation(), count: 8)
        var covered = 0, count = 0
        for z in stride(from: 1, to: d.z - 1, by: 2) {
            try Task.checkCancellation()
            for y in stride(from: 1, to: d.y - 1, by: 2) {
                for x in stride(from: 1, to: d.x - 1, by: 2) {
                    let i = x + d.x * (y + d.y * z)
                    guard weights[i] > 0 else { continue }
                    count += 1
                    let p = map * SIMD4(Float(x), Float(y), Float(z), 1)
                    let xyz = SIMD3(p.x, p.y, p.z)
                    guard all(xyz .>= margin), all(xyz .<= last - margin) else { continue }
                    covered += 1
                    var base: Float = 0, subject: Float = 0
                    for offset in offsets {
                        base += offset.weight * head[i + offset.index]
                        let v = Self.sample(p + offset.delta, size: grid.size, values: values)
                        subject += offset.weight * min(max(v, 0), cap)
                    }
                    let region = (x >= d.x / 2 ? 1 : 0) + (y >= d.y / 2 ? 2 : 0) + (z >= d.z / 2 ? 4 : 0)
                    global.add(subject, base, weight: weights[i])
                    regions[region].add(subject, base, weight: weights[i])
                }
            }
        }
        guard count > 0, covered * 10 >= count * 9 else {
            throw Engine.engineError("The T1w field of view covers too little of the aligned template. Check for a cropped scan or incorrect orientation.")
        }
        let r = Float(global.value ?? 0)
        guard r >= 0.45 else {
            let score = String(format: "%.3f", r)
            throw Engine.engineError("Weak T1w alignment (correlation \(score)). Check the T1w assignment, contrast and orientation.")
        }
        guard regions.allSatisfy({ ($0.value ?? 0) > 0 }) else {
            throw Engine.engineError("T1w alignment is inconsistent across head regions. Check for motion, cropping or incorrect orientation.")
        }
        return r
    }

    private struct Correlation {
        var mass = 0.0
        private var sx = 0.0, sy = 0.0, xx = 0.0, xy = 0.0, yy = 0.0

        mutating func add(_ source: Float, _ base: Float, weight: Float) {
            let x = Double(source), y = Double(base), w = Double(weight)
            sx += w * x
            sy += w * y
            xx += w * x * x
            xy += w * x * y
            yy += w * y * y
            mass += w
        }

        var value: Double? {
            guard mass > 0 else { return nil }
            let ax = xx - sx * sx / mass, ay = yy - sy * sy / mass
            guard ax > 0, ay > 0 else { return nil }
            return (xy - sx * sy / mass) / sqrt(ax * ay)
        }
    }
}
