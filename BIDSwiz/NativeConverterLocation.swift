//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation

struct NativeConverterLocation {
    // Retain the existing preference key so previously selected executables still work.
    static let preferenceKey = "dcm2niix"
    let path: String
    let source: String
    var isAvailable: Bool { Self.isExecutable(path) }

    static func isExecutable(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &directory)
            && !directory.boolValue && FileManager.default.isExecutableFile(atPath: path)
    }

    static func resolve(override: String = "", environmentPath: String = ProcessInfo.processInfo.environment["PATH"] ?? "",
                        fallbackDirectories: [String] = ["/opt/homebrew/bin", "/usr/local/bin"]) -> Self {
        if !override.isEmpty {
            // A missing explicit choice must be repaired, never silently replaced by another installation.
            return Self(path: NSString(string: override).expandingTildeInPath, source: "Selected executable")
        }
        for directory in environmentPath.split(separator: ":").map(String.init) where directory.hasPrefix("/") {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent("dcm2niix").path
            if isExecutable(candidate) { return Self(path: candidate, source: "PATH") }
        }
        // Finder launches often receive only the system PATH.
        for directory in fallbackDirectories {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent("dcm2niix").path
            if isExecutable(candidate) { return Self(path: candidate, source: "Standard installation location") }
        }
        return Self(path: "", source: "Not found")
    }
}
