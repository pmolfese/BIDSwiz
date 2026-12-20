// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

enum XNATDownloads {
    static let folderKey = "xnat.downloadFolder"
    static let keepKey = "xnat.keepDICOMZIPs"

    static func directory(_ path: String) -> URL {
        path.isEmpty ? URL.downloadsDirectory.appending(path: "BIDSwiz", directoryHint: .isDirectory)
                     : URL(fileURLWithPath: path, isDirectory: true)
    }

    static func prepare(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    // Publish only complete, verified downloads. A fresh directory for every
    // import avoids both overwrites and identifiers in Finder.
    static func save(_ archives: URL, in folder: URL) throws {
        let fm = FileManager.default
        try prepare(folder)
        let id = UUID().uuidString
        let partial = folder.appendingPathComponent(".\(id).partial", isDirectory: true)
        try fm.createDirectory(at: partial, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var published = false
        defer { if !published { try? fm.removeItem(at: partial) } }
        for file in try fm.contentsOfDirectory(at: archives, includingPropertiesForKeys: nil) {
            try Task.checkCancellation()
            try fm.copyItem(at: file, to: partial.appendingPathComponent(file.lastPathComponent))
        }
        try Task.checkCancellation()
        let stamp = Date().ISO8601Format().replacingOccurrences(of: ":", with: "")
        try fm.moveItem(at: partial, to: folder.appendingPathComponent("XNAT-\(stamp)-\(id.prefix(8))", isDirectory: true))
        published = true
    }
}
