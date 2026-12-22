// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

extension XNATDownloadedSessions {
    /// The browser can read older or hand-edited indexes. Trash accepts only
    /// BIDSwiz's own folder layout, and never follows links or moves extra files.
    static func moveToTrash(_ selected: [XNATDownloadedSession], in folder: URL,
                            defaults: UserDefaults = .standard,
                            move: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        let fm = FileManager.default
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        let listing = try list(in: root, defaults: defaults)
        let changed = Engine.engineError("A selected download changed or contains unexpected files. Refresh and check the folder in Finder.")
        func contents(_ directory: URL) throws -> Set<String> {
            guard try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else { throw changed }
            var names = Set(try fm.contentsOfDirectory(atPath: directory.path))
            if names.remove(".DS_Store") != nil { try checkFile(directory.appendingPathComponent(".DS_Store")) }
            return names
        }
        func checkFile(_ url: URL) throws {
            guard try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular else { throw changed }
        }

        var groups: [URL: Set<URL>] = [:]
        var targets: [URL] = []
        for session in selected {
            let directory = session.folder.standardizedFileURL
            let parent = directory.deletingLastPathComponent()
            let flat = parent.path == root.path
            let download = flat ? directory : parent
            guard download.deletingLastPathComponent().path == root.path,
                  download.lastPathComponent.wholeMatch(of: #/XNAT-[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{6}Z-[A-Fa-f0-9]{8}/#) != nil,
                  let current = listing.sessions.first(where: { $0.id == session.id }),
                  current.export == session.export, current.scans.map(\.archive) == session.scans.map(\.archive)
            else { throw changed }
            let archives: URL
            if flat {
                archives = directory
                targets.append(directory)
            } else {
                guard directory.lastPathComponent.wholeMatch(of: #/session-[0-9]{3,}/#) != nil,
                      try contents(directory) == ["DICOM"] else { throw changed }
                archives = directory.appendingPathComponent("DICOM")
                groups[download, default: []].insert(directory)
            }
            let files = try contents(archives)
            let expected = Set(session.scans.map(\.archive))
            guard !files.isEmpty else { throw changed }
            for name in files {
                guard name.wholeMatch(of: #/scan-[0-9]{3,}\.zip/#) != nil,
                      expected.contains(flat ? name : "DICOM/" + name) else { throw changed }
                try checkFile(archives.appendingPathComponent(name))
            }
        }

        // When every session is selected the index goes to Trash with the ZIPs.
        // Otherwise leave the index and all sibling sessions untouched.
        for (download, directories) in groups {
            let names = try contents(download)
            try checkFile(download.appendingPathComponent("index.json"))
            if names == Set(directories.map(\.lastPathComponent)).union(["index.json"]) {
                targets.append(download)
            } else {
                targets.append(contentsOf: directories)
            }
        }
        for target in targets {
            try move(target)
            if target.deletingLastPathComponent().path != root.path {
                defaults.set(true, forKey: DownloadExport.trashKey(target))
            }
        }
    }
}
