//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation
import Testing

@Suite("dcm2niix discovery")
final class ConverterDiscoveryTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    private func install(_ name: String = "dcm2niix", in directory: URL, mode: Int = 0o755) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(name)
        try Data().write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
        return file
    }

    @Test("The first dcm2niix on PATH wins over Homebrew")
    func pathOrder() throws {
        let first = root.appendingPathComponent("first bin")
        let second = root.appendingPathComponent("second")
        let brew = root.appendingPathComponent("brew")
        let expected = try install(in: first)
        try install(in: second)
        try install(in: brew)

        let found = NativeConverterLocation.resolve(environmentPath: first.path + ":" + second.path, fallbackDirectories: [brew.path])
        #expect(found.path == expected.path)
        #expect(found.source == "PATH")
    }

    @Test("A later dcm2niix on PATH wins over an earlier AFNI or non-executable copy")
    func laterPathMatch() throws {
        let early = root.appendingPathComponent("early")
        let late = root.appendingPathComponent("late")
        try install("dcm2niix_afni", in: early)
        try install(in: early, mode: 0o644)
        let expected = try install(in: late)

        let found = NativeConverterLocation.resolve(environmentPath: early.path + ":" + late.path, fallbackDirectories: [])
        #expect(found.path == expected.path)
    }

    @Test("Homebrew wins over AFNI on PATH")
    func homebrewFallback() throws {
        let afni = root.appendingPathComponent("afni")
        let brew = root.appendingPathComponent("brew")
        try install("dcm2niix_afni", in: afni)
        let expected = try install(in: brew)

        let found = NativeConverterLocation.resolve(environmentPath: afni.path, fallbackDirectories: [brew.path])
        #expect(found.path == expected.path)
        #expect(found.source == "Standard installation location")
    }

    @Test("AFNI on PATH supplies the final fallback")
    func afniFallback() throws {
        let expected = try install("dcm2niix_afni", in: root)
        let found = NativeConverterLocation.resolve(environmentPath: root.path, fallbackDirectories: [])
        #expect(found.path == expected.path)
        #expect(found.source == "AFNI on PATH")
        #expect(found.isAvailable)
    }

    @Test("A missing selected executable requires a new selection")
    func missingOverride() throws {
        try install(in: root)
        let missing = root.appendingPathComponent("missing").path
        let found = NativeConverterLocation.resolve(override: missing, environmentPath: root.path, fallbackDirectories: [])
        #expect(found.path == missing)
        #expect(!found.isAvailable)
    }

    @Test("Saving and clearing a selection switches between custom and automatic discovery")
    func savedOverride() throws {
        let suite = "BIDSwiz.ConverterTests." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let automatic = try install(in: root)
        let custom = try install(in: root.appendingPathComponent("custom"))
        func resolvePreference() -> NativeConverterLocation {
            let override = preferences.string(forKey: NativeConverterLocation.preferenceKey) ?? ""
            return NativeConverterLocation.resolve(override: override, environmentPath: root.path, fallbackDirectories: [])
        }

        preferences.set(custom.path, forKey: NativeConverterLocation.preferenceKey)
        #expect(resolvePreference().path == custom.path)
        preferences.set("", forKey: NativeConverterLocation.preferenceKey)
        #expect(resolvePreference().path == automatic.path)
    }

    @Test("Directories named dcm2niix are skipped")
    func directoryCandidate() throws {
        let directory = root.appendingPathComponent("dcm2niix")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let found = NativeConverterLocation.resolve(environmentPath: root.path, fallbackDirectories: [])
        #expect(found.path.isEmpty)
        #expect(!found.isAvailable)
    }

    @Test("Empty and relative PATH entries yield no converter", arguments: ["", ":.:relative:"])
    func unusablePath(_ path: String) {
        let found = NativeConverterLocation.resolve(environmentPath: path, fallbackDirectories: [])
        #expect(found.path.isEmpty)
        #expect(!found.isAvailable)
    }
}
