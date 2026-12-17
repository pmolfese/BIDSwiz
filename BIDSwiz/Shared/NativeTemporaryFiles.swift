//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Darwin
import Foundation

/// A shared directory lock identifies live app instances. The last clean quitter
/// takes the exclusive lock before reclaiming UUID directories from earlier runs.
final class NativeCacheSession {
    static let imports = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("BIDSwiz/Imports", isDirectory: true)
    let root: URL
    private var lock: Int32 = -1

    init(root: URL = imports) {
        self.root = root
        do { try acquire() }
        catch { NSLog("BIDSwiz import cache: %@", error.localizedDescription) }
    }

    func acquire() throws {
        guard lock < 0 else { return }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        lock = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_SHLOCK)
        guard lock >= 0 else { throw Engine.engineError("Cannot open the import cache: " + String(cString: strerror(errno))) }
    }

    func cleanQuit(maySweep: () -> Bool) {
        guard lock >= 0 else { return }
        defer { close(lock); lock = -1 }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { return }
        do {
            let candidates = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            guard maySweep() else { return }
            for child in candidates where UUID(uuidString: child.lastPathComponent) != nil {
                NativeTemporaryFiles.releaseImport(child)
            }
        } catch { NSLog("BIDSwiz cache cleanup: %@", error.localizedDescription) }
    }

    deinit { if lock >= 0 { close(lock) } }
}

enum NativeTemporaryFiles {
    static let stagePrefix = ".bidswiz-staging-"
    private static let owner = ".bidswiz-cache-owner"
    private static let fm = FileManager.default

    /// Keep staging on the destination filesystem for exclusive hard-link publication.
    /// Only the app's private cache holds the receipt, never the published dataset.
    static func createStage(in output: URL, cache: URL?) throws -> URL {
        let stage = output.appendingPathComponent(stagePrefix + UUID().uuidString, isDirectory: true)
        let receipt = cache?.appendingPathComponent(stage.lastPathComponent)
        if let receipt { try Data(output.path.utf8).write(to: receipt, options: .withoutOverwriting) }
        guard mkdir(stage.path, 0o700) == 0 else {
            if let receipt { try? fm.removeItem(at: receipt) }
            throw Engine.engineError("Cannot create export staging in the output directory: " + String(cString: strerror(errno)))
        }
        do {
            if let cache {
                try Data(cache.lastPathComponent.utf8).write(to: stage.appendingPathComponent(owner))
            }
        } catch {
            finishStage(stage, cache: cache)
            throw error
        }
        return stage
    }

    static func finishStage(_ stage: URL, cache: URL?) {
        do {
            try fm.removeItem(at: stage)
            if let cache { try fm.removeItem(at: cache.appendingPathComponent(stage.lastPathComponent)) }
        } catch { NSLog("BIDSwiz export staging cleanup: %@", error.localizedDescription) }
    }

    static func releaseImport(_ directory: URL) {
        do {
            let details = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard details.isDirectory == true, details.isSymbolicLink != true else { return }
            let contents = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            var pending = Set<URL>()
            for receipt in contents where receipt.lastPathComponent.hasPrefix(stagePrefix) {
                do { try removeRecordedStage(receipt, cache: directory) }
                catch {
                    pending.insert(receipt)
                    NSLog("BIDSwiz staging cleanup deferred: %@", error.localizedDescription)
                }
            }
            if pending.isEmpty {
                try fm.removeItem(at: directory)
            } else {
                // Keep only the small receipts if an output volume is offline.
                for item in contents where !pending.contains(item) { try fm.removeItem(at: item) }
            }
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            // A released import may also have been observed by the normal-quit sweep.
        } catch { NSLog("BIDSwiz import cleanup: %@", error.localizedDescription) }
    }

    private static func removeRecordedStage(_ receipt: URL, cache: URL) throws {
        let name = receipt.lastPathComponent
        guard UUID(uuidString: String(name.dropFirst(stagePrefix.count))) != nil else { return }
        let info = try receipt.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { return }
        let path = try String(contentsOf: receipt, encoding: .utf8)
        guard path.hasPrefix("/") else { return }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        guard try output.checkResourceIsReachable() else { throw CocoaError(.fileReadNoSuchFile) }
        let stage = output.appendingPathComponent(name)
        var st = stat()
        if lstat(stage.path, &st) != 0 {
            if errno == ENOENT { return }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return }
        let marker = stage.appendingPathComponent(owner)
        guard let markerInfo = try? marker.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              markerInfo.isRegularFile == true, markerInfo.isSymbolicLink != true,
              try String(contentsOf: marker, encoding: .utf8) == cache.lastPathComponent else { return }
        try fm.removeItem(at: stage)
    }
}
