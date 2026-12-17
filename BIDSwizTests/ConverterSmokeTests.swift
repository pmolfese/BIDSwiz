//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation
import Testing

@Suite("Real dcm2niix import")
struct ConverterSmokeTests {
    private static let converter = NativeConverterLocation.resolve(
        override: ProcessInfo.processInfo.environment["BIDSWIZ_DCM2NIIX"] ?? ""
    )

    @Test("Imports one synthetic MR series", .enabled(if: converter.isAvailable, "No executable dcm2niix was found or selected."))
    func importsSyntheticSeries() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let input = root.appendingPathComponent("input")
        try fm.createDirectory(at: input, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for slice in 0..<8 {
            try ImageFixture.dicom(slice: slice).write(to: input.appendingPathComponent("\(slice).dcm"))
        }
        let workspace = try NativeImport.index(paths: [input.path], cache: root.appendingPathComponent("cache").path,
                                               output: "", executable: Self.converter.path, progress: NativeProgress { _ in })
        try #require(workspace.series.count == 1)
        let series = workspace.series[0]
        #expect(series.volumeCount == 1)
        let sidecar = try BOLDTimingEvidence.sidecar(at: series.cachedImageURL())
        #expect(sidecar["SeriesDescription"] == .string("MPRAGE"))
        #expect(sidecar["EchoTime"] == .number(0.003))
    }
}
