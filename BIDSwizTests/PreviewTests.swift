//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation
import Testing

@Suite("NIfTI preview")
struct PreviewTests {
    enum Encoding: CaseIterable {
        case littleEndianGzip, bigEndianPlain
    }

    // Asymmetric dimensions and voxel sizes expose axis swaps and off-center planes.
    private func writeImage(to url: URL, encoding: Encoding, truncated: Bool = false) throws {
        let bigEndian = encoding == .bigEndianPlain
        // Only the first volume is present. Previewing a time series needs no later voxels.
        var image = ImageFixture.niftiHeader([3, 4, 5, 8], bigEndian: bigEndian)
        func field(_ value: UInt32, _ count: Int) -> Data {
            let bytes = ImageFixture.littleEndianBytes(value, count)
            return bigEndian ? Data(bytes.reversed()) : bytes
        }
        func put(_ offset: Int, _ value: UInt32, _ count: Int) {
            image.replaceSubrange(offset..<(offset + count), with: field(value, count))
        }
        put(70, 4, 2) // NIFTI_TYPE_INT16
        put(72, 16, 2)
        put(80, Float(2).bitPattern, 4)
        put(84, Float(3).bitPattern, 4)
        put(88, Float(4).bitPattern, 4)
        put(108, Float(352).bitPattern, 4)
        put(112, Float(-2).bitPattern, 4)
        for voxel in 0..<(truncated ? 1 : 60) {
            image.append(field(UInt32(voxel), 2))
        }
        if bigEndian {
            try image.write(to: url)
        } else {
            let file = try #require(gzopen(url.path, "wb"))
            let written = image.withUnsafeBytes { gzwrite(file, $0.baseAddress, UInt32($0.count)) }
            let status = gzclose(file)
            try #require(written == image.count && status == Z_OK)
        }
    }

    private func temporaryURL(_ encoding: Encoding) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(encoding == .bigEndianPlain ? "nii" : "nii.gz")
    }

    @Test("Center planes share a scaled voxel and preserve physical spacing", arguments: Encoding.allCases)
    func centerPlanes(_ encoding: Encoding) throws {
        let url = temporaryURL(encoding)
        defer { try? FileManager.default.removeItem(at: url) }
        try writeImage(to: url, encoding: encoding)
        let slices = try NativeScanPreview.slices(at: url)
        try #require(slices.map(\.width) == [4, 3, 3])
        try #require(slices.map(\.height) == [5, 5, 4])
        #expect(slices[0].aspect == 0.6)
        // Voxel (1, 2, 2) appears in all three planes.
        #expect(slices[0].pixels[10] == slices[1].pixels[7])
        #expect(slices[1].pixels[7] == slices[2].pixels[4])
        #expect(slices[2].pixels[0] > slices[2].pixels[1])
    }

    @Test("Truncated voxel data is rejected", arguments: Encoding.allCases)
    func truncatedData(_ encoding: Encoding) throws {
        let url = temporaryURL(encoding)
        defer { try? FileManager.default.removeItem(at: url) }
        try writeImage(to: url, encoding: encoding, truncated: true)
        #expect(throws: (any Error).self) { try NativeScanPreview.slices(at: url) }
    }
}
