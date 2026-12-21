// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Testing
import simd

@Suite("T1w Defacer")
struct DefacerTests {
    private let fm = FileManager.default

    private func volumes(_ url: URL) throws -> (DefacerGrid, [Float]) {
        try NativeNIfTIHeader.withHeader(at: url) { header, file in
            let image = try DefacerImage(header, file: file)
            return (image.grid, try image.intensities(image.read(file)))
        }
    }

    @Test("Export keeps the scanner files private, leaves T2w alone and masks only the T1w grid")
    func export() throws {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let output = root.appendingPathComponent("bids")
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let input = root.appendingPathComponent("scan.nii.gz")
        try fm.copyItem(at: Defacer.reference("head"), to: input)
        let sidecar = Data(#"{"SeriesDescription":"input"}"#.utf8)
        try sidecar.write(to: BOLDTimingEvidence.sidecarURL(input))
        let original = try Data(contentsOf: input)
        var workspace = ReviewFixture.workspace()
        workspace.outputDirectory = output.path
        var config = ProtocolConfiguration()
        for (i, name) in ["T1w", "T2w"].enumerated() {
            var row = ReviewFixture.series(i + 1, name)
            row.convertedImage = input.path
            workspace.series.append(row)
            config.rules.append(MappingRule(conditions: [MatchCondition(value: name)], output: BIDSAssignment(suffix: name),
                                            sidecarOverrides: ["SeriesDescription": .string("override")]))
        }
        let request = try Engine.request("convert", values: ["workspace": Engine.object(workspace), "config": Engine.object(config), "defaceT1w": true])
        let response = try Engine.run(request)
        let paths = try #require(response.files)
        let t1 = try #require(paths.first { $0.hasSuffix("_T1w.nii.gz") })
        let t2 = try #require(paths.first { $0.hasSuffix("_T2w.nii.gz") })
        let result = output.appendingPathComponent(t1)
        let backup = output.appendingPathComponent("sourcedata/pre-deface/" + t1)
        #expect(try Data(contentsOf: input) == original)
        #expect(try Data(contentsOf: backup) == original)
        #expect(try Data(contentsOf: BOLDTimingEvidence.sidecarURL(backup)) == sidecar)
        #expect(try BOLDTimingEvidence.sidecar(at: result)["SeriesDescription"] == .string("override"))
        #expect(try Data(contentsOf: output.appendingPathComponent(t2)) == original)
        #expect(!fm.fileExists(atPath: output.appendingPathComponent(Defacer.originals + t2).path))
        #expect(fm.fileExists(atPath: backup.path + ".vol-1.png"))
        #expect(response.defacerPreviews?.first?.lastPathComponent == backup.lastPathComponent + ".vol-1.png")
        let attributes = try fm.attributesOfItem(atPath: backup.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let report = try String(contentsOfFile: #require(response.report), encoding: .utf8)
        #expect(report.contains("voxelsZeroed"))
        let (beforeGrid, before) = try volumes(input)
        let (afterGrid, after) = try volumes(result)
        #expect(beforeGrid.voxelToRAS == afterGrid.voxelToRAS)
        #expect(beforeGrid.size == afterGrid.size)
        let (shell, mask) = try volumes(Defacer.reference("mask"))
        let d = beforeGrid.size
        var removed = 0, mismatched = 0, upperFace = 0
        for i in before.indices {
            // The fixture is already in template space. Its origin differs
            // from the 1 mm shell by (0, 50, 120) voxels.
            let x = 2 * (i % d.x), y = 50 + 2 * (i / d.x % d.y), z = 120 + 2 * (i / (d.x * d.y))
            let j = x + shell.size.x * (y + shell.size.y * z)
            if after[i] != (mask[j] == 0 ? before[i] : 0) { mismatched += 1 }
            if before[i] != after[i] {
                removed += 1
                if z >= 168 { upperFace += 1 }
            }
        }
        #expect(mismatched == 0)
        #expect(removed > 20_000)
        #expect(upperFace > 1_000) // Regression for the shallow July 1 shell.
    }

    @Test("Opt-in, failed registration and private filename conflicts")
    func failure() throws {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let output = root.appendingPathComponent("bids")
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let input = root.appendingPathComponent("scan.nii")
        let data = ImageFixture.timingImage(shape: [10, 10, 10])
        try data.write(to: input)
        try Data("{}".utf8).write(to: BOLDTimingEvidence.sidecarURL(input))
        var workspace = ReviewFixture.workspace()
        workspace.outputDirectory = output.path
        var row = ReviewFixture.series(1, "MPRAGE")
        row.convertedImage = input.path
        workspace.series = [row]
        let config = ProtocolConfiguration(rules: [MappingRule(conditions: [MatchCondition(value: row.name)])])
        let plan = NativeRules.assess(workspace, config)
        let path = try #require(plan.first?.preview)
        let quiet = NativeProgress { _ in }
        #expect(throws: (any Error).self) {
            try NativeConversion.convert(workspace: workspace, config: config, defaceT1w: true, progress: quiet)
        }
        #expect(try fm.contentsOfDirectory(atPath: output.path).isEmpty)
        let backup = output.appendingPathComponent(Defacer.originals + path)
        try fm.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("reserved".utf8).write(to: backup)
        #expect(throws: (any Error).self) { try NativeConversion.preflight(workspace, config, plan, defaceT1w: true) }
        _ = try NativeConversion.convert(workspace: workspace, config: config, progress: quiet)
        #expect(try Data(contentsOf: output.appendingPathComponent(path)) == data)
        #expect(try Data(contentsOf: backup) == Data("reserved".utf8))
    }

    @Test("Translated two-volume scans retain both frames and the original grid")
    func translatedSeries() throws {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let input = root.appendingPathComponent("input.nii")
        let publish = root.appendingPathComponent("stage")
        let reference = try NativeNIfTIHeader.withHeader(at: Defacer.reference("head")) { header, file in
            let image = try DefacerImage(header, file: file)
            return (image.outputHeader(), try image.read(file))
        }
        var header = reference.0
        header[40] = 4
        header[48] = 2
        for offset in [268, 292] {
            header.replaceSubrange(offset..<offset + 4, with: ImageFixture.littleEndianBytes(Float(-16).bitPattern))
        }
        try (header + reference.1 + reference.1).write(to: input)
        try Data("{}".utf8).write(to: BOLDTimingEvidence.sidecarURL(input))
        let reviews = try Defacer().stage(image: input, relative: "out.nii", in: publish)
        #expect(reviews.map(\.volume) == [1, 2])
        #expect(reviews.allSatisfy { $0.correlation > 0.95 && $0.voxelsZeroed > 20_000 })
        let result = try Data(contentsOf: publish.appendingPathComponent("out.nii"))
        #expect(result.prefix(352) == header)
        #expect(result.count == 352 + reference.1.count * 2)
        let first = result.dropFirst(352).prefix(reference.1.count)
        #expect(first != reference.1)
        #expect(first == result.suffix(reference.1.count))
    }

    @Test("Fit checks tolerate fine texture but reject incorrect regional alignment and cropping")
    func validation() throws {
        let url = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".nii")
        defer { try? fm.removeItem(at: url) }
        var data = ImageFixture.timingImage(shape: [33, 33, 33])
        data[252] = 1
        for offset in [80, 84, 88] {
            data.replaceSubrange(offset..<offset + 4, with: ImageFixture.littleEndianBytes(Float(2).bitPattern))
        }
        try data.write(to: url)
        let grid = try NativeNIfTIHeader.withHeader(at: url) { header, _ in try DefacerGrid(header) }
        var head = [Float](), textured = [Float](), damaged = [Float]()
        for i in 0..<grid.count {
            let x = i % 33, y = i / 33 % 33, z = i / (33 * 33)
            let base = Float(1000 + 10 * (x + y + z - 48))
            head.append(base)
            // On the original 6 mm lattice, alternating intensities dominate
            // the comparison even though the anatomy is aligned exactly.
            textured.append(base + ((x + y + z).isMultiple(of: 2) ? 450 : -450))
            damaged.append(x < 16 && y < 16 && z < 16 ? 1400 - base : base)
        }
        let registration = DefacerRegistration(grid: grid, head: head, weights: Array(repeating: 1, count: grid.count))
        func validate(_ values: [Float], shift: Float = 0) throws -> Float {
            var transform = matrix_identity_float4x4
            transform[3].x = shift
            return try registration.validate(templateToSubject: transform, grid: grid, values: values, cap: 2000)
        }
        #expect(try validate(textured) > 0.95)
        #expect(throws: (any Error).self) { try validate(head, shift: 20) }
        #expect(throws: (any Error).self) { try validate(damaged) }
        #expect(throws: (any Error).self) { try validate(Array(head.reversed())) }
    }

    @Test("Big-endian qform, negative qfac and nonzero intercept")
    func orientation() throws {
        let url = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".nii")
        defer { try? fm.removeItem(at: url) }
        var data = ImageFixture.timingImage(shape: [2, 2, 2], bigEndian: true)
        data[253] = 1
        for (offset, value) in [(76, Float(-1)), (88, 3), (112, 2), (116, 4), (268, 8)] {
            data.replaceSubrange(offset..<offset + 4, with: ImageFixture.littleEndianBytes(value.bitPattern).reversed())
        }
        try data.write(to: url)
        let output = try NativeNIfTIHeader.withHeader(at: url) { header, file in
            let image = try DefacerImage(header, file: file)
            #expect(image.grid.voxelToRAS * SIMD4<Float>(1, 1, 1, 1) == SIMD4<Float>(9, 1, -3, 1))
            var bytes = try image.read(file)
            image.apply(mask: [1,0,0,0,0,0,0,0], values: try image.intensities(bytes), bytes: &bytes)
            return image.outputHeader() + bytes
        }
        try output.write(to: url)
        #expect(try volumes(url).1 == [0,6,6,6,6,6,6,6])
    }
}
