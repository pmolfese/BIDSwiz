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

    @Test("Failed import preserves diagnostics and removes partial output")
    func failedImportDiagnostics() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let executable = root.appendingPathComponent("converter")
        let message = "FIRST DIAGNOSTIC\n" + String(repeating: "details\n", count: 1200) + "LAST DIAGNOSTIC"
        try ("#!/bin/sh\ncat <<'REPORT'\n" + message + "\nREPORT\nexit 8\n")
            .write(to: executable, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let cache = root.appendingPathComponent("cache")
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        do {
            _ = try NativeBulkImport.index(files: [], directFolder: root, paths: [root.path],
                cache: cache, output: "", executable: executable.path,
                notices: [], progress: NativeProgress { _ in })
            Issue.record("Expected failed import")
        } catch {
            #expect(error.localizedDescription.contains("exit 8"))
            #expect(error.localizedDescription.contains(message))
        }
        #expect(try fm.contentsOfDirectory(atPath: cache.path).isEmpty)
    }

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
