//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation

final class NativeProgress {
    let callback: (JobProgress) -> Void
    private var lastTime = Date.distantPast
    private var lastStage = ""
    init(_ callback: @escaping (JobProgress) -> Void) { self.callback = callback }
    func report(_ stage: String, _ detail: String, _ completed: Int? = nil, _ total: Int? = nil, fraction: Double? = nil, force: Bool = false) {
        guard force || stage != lastStage || Date().timeIntervalSince(lastTime) > 0.12 else { return }
        lastStage = stage; lastTime = Date()
        callback(JobProgress(stage: stage, detail: detail, completed: completed, total: total, converterFraction: fraction))
    }
}

enum NativeImport {
    static let fm = FileManager.default
    static func index(paths: [String], cache: String, output: String, executable: String, progress: NativeProgress) throws -> ImportWorkspace {
        progress.report("Discovering files", "Finding files in the selected inputs…")
        let cacheURL = URL(fileURLWithPath: cache)
        try fm.createDirectory(at: cacheURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !NativeConverterLocation.isExecutable(executable) {
            throw Engine.engineError("Choose a dcm2niix executable in BIDSwiz → Settings… before importing.")
        }
        var roots: [URL] = [], bytes: Int64 = 0, entries = 0
        var extracted: [URL] = []
        defer { for directory in extracted { try? fm.removeItem(at: directory) } }
        for path in paths {
            try Task.checkCancellation()
            let url = URL(fileURLWithPath: NSString(string: path).expandingTildeInPath).resolvingSymlinksInPath()
            guard fm.fileExists(atPath: url.path) else { throw Engine.engineError("Input no longer exists: \(url.lastPathComponent)") }
            if [".zip", ".tgz", ".tar.gz", ".tar"].contains(where: url.lastPathComponent.lowercased().hasSuffix) {
                let destination = cacheURL.appendingPathComponent(UUID().uuidString)
                progress.report("Extracting archive", url.lastPathComponent)
                try NativeArchive.extract(url, into: destination, bytes: &bytes, entries: &entries, progress: progress)
                extracted.append(destination)
                roots.append(destination)
            } else { roots.append(url) }
        }
        var files: [URL] = [], notices: [String] = []
        var directFolder: URL?
        for root in roots {
            let values = try root.resourceValues(forKeys: [.isDirectoryKey])
            if values.isDirectory == true {
                // dcm2niix accepts one directory. Use it directly when its own recursive
                // scan covers exactly the selected tree, including on external volumes.
                let cacheInsideRoot = cacheURL.resolvingSymlinksInPath().pathComponents.starts(with: root.pathComponents)
                if roots.count == 1, !cacheInsideRoot {
                    directFolder = root
                }
                let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isHiddenKey]
                guard let iterator = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { url, _ in
                    directFolder = nil
                    notices.append("Could not access \(url.lastPathComponent). Check input permissions."); return true
                }) else { throw Engine.engineError("Could not read input folder \(root.lastPathComponent).") }
                while let url = iterator.nextObject() as? URL {
                    try Task.checkCancellation()
                    if url.lastPathComponent.hasPrefix(".") {
                        iterator.skipDescendants()
                        continue
                    }
                    let info = try url.resourceValues(forKeys: keys)
                    if info.isSymbolicLink == true || info.isHidden == true || url.pathComponents.contains("__MACOSX") {
                        directFolder = nil
                        iterator.skipDescendants()
                        continue
                    }
                    if info.isRegularFile == true {
                        files.append(url)
                        // A root-level file is level 1. dcm2niix can descend nine directories.
                        if iterator.level > NativeBulkImport.searchDepth + 1 || url.pathExtension.lowercased() == "par" {
                            directFolder = nil
                        }
                    }
                    progress.report("Discovering files", "Found \(files.count) files so far…")
                }
            } else { files.append(root) }
        }
        var workspace = try NativeBulkImport.index(files: files, directFolder: directFolder, paths: paths, cache: cacheURL, output: output,
                                          executable: executable, notices: notices, progress: progress)
        try NativePhysiology.discover(files: files, cache: cacheURL, workspace: &workspace)
        return workspace
    }
    static func suggest(_ workspace: inout ImportWorkspace) {
        let output = NSString(string: workspace.outputDirectory).expandingTildeInPath
        let contents = output.isEmpty ? [] : (try? fm.contentsOfDirectory(atPath: output)) ?? []
        var used = Set(contents.filter { $0.hasPrefix("sub-") }.map { String($0.dropFirst(4)) })
        used.formUnion(workspace.studies.filter { $0.labelsEdited }.map(\.participant))
        var next = 1
        for index in workspace.studies.indices where !workspace.studies[index].labelsEdited {
            while used.contains(String(format: "%03d", next)) { next += 1 }
            workspace.studies[index].participant = String(format: "%03d", next)
            workspace.studies[index].session = "01"
            used.insert(workspace.studies[index].participant); next += 1
        }
    }
}
