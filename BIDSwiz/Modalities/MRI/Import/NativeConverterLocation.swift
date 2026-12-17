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
        let pathDirectories = environmentPath.split(separator: ":").filter { $0.hasPrefix("/") }.map(String.init)
        // Finder launches often receive only the system PATH.
        let searches = [
            ("dcm2niix", pathDirectories, "PATH"),
            ("dcm2niix", fallbackDirectories, "Standard installation location"),
            ("dcm2niix_afni", pathDirectories, "AFNI on PATH")
        ]
        for (name, directories, source) in searches {
            for directory in directories {
                let candidate = URL(fileURLWithPath: directory).appendingPathComponent(name).path
                if isExecutable(candidate) { return Self(path: candidate, source: source) }
            }
        }
        return Self(path: "", source: "Not found")
    }
}
