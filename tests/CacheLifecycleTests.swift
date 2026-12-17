//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import AppKit

@MainActor enum CacheLifecycleTests {
    private static let fm = FileManager.default

    static func child() throws {
        let args = CommandLine.arguments, root = URL(fileURLWithPath: args[2]), mode = args[1]
        let jobs = AppJobs(cache: NativeCacheSession(root: root.appendingPathComponent("Imports")))
        let app = NSApplication.shared, delegate = QuitDelegate(jobs: jobs)
        app.setActivationPolicy(.prohibited)
        app.delegate = delegate
        var cache: ImportCache?
        if mode != "idle" {
            let current = try ImportCache(session: jobs.cache)
            cache = current
            try fm.createDirectory(at: current.directory, withIntermediateDirectories: true)
            try Data([1]).write(to: current.directory.appendingPathComponent("review.nii"))
            let stage = try NativeTemporaryFiles.createStage(in: root.appendingPathComponent("output"), cache: current.directory)
            try Data([2]).write(to: stage.appendingPathComponent("partial.nii"))
            try current.directory.path.write(to: root.appendingPathComponent(mode + ".cache"), atomically: true, encoding: .utf8)
        }
        if mode == "busy" {
            let id = UUID()
            jobs.register(id) {
                // Termination must allow an active worker to unwind first.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    precondition(fm.fileExists(atPath: cache!.directory.appendingPathComponent("review.nii").path))
                    try! Data().write(to: root.appendingPathComponent("worker-finished"))
                    jobs.finished(id)
                }
            }
        }
        DispatchQueue.main.async {
            try! Data().write(to: root.appendingPathComponent(mode + ".ready"))
            Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { timer in
                if FileManager.default.fileExists(atPath: root.appendingPathComponent(mode + ".quit").path) {
                    timer.invalidate()
                    app.terminate(nil)
                }
            }
        }
        withExtendedLifetime((cache, delegate)) { app.run() }
    }

    static func run() throws {
        let root = fm.temporaryDirectory.appendingPathComponent("bidswiz-quit-" + UUID().uuidString)
        let imports = root.appendingPathComponent("Imports"), output = root.appendingPathComponent("output")
        try fm.createDirectory(at: imports, withIntermediateDirectories: true)
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let published = output.appendingPathComponent("published.nii")
        try Data([3]).write(to: published)
        let unrelated = imports.appendingPathComponent("unrelated")
        try Data().write(to: unrelated)
        try fm.createSymbolicLink(at: imports.appendingPathComponent(UUID().uuidString), withDestinationURL: output)

        func wait(_ predicate: () -> Bool) {
            let end = Date().addingTimeInterval(15)
            while !predicate(), Date() < end { Thread.sleep(forTimeInterval: 0.02) }
            precondition(predicate(), "Timed out waiting for cache lifecycle probe")
        }
        func start(_ mode: String) throws -> Process {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            p.arguments = [mode, root.path]
            try p.run()
            wait { fm.fileExists(atPath: root.appendingPathComponent(mode + ".ready").path) }
            return p
        }
        func quit(_ p: Process, _ mode: String) throws {
            try Data().write(to: root.appendingPathComponent(mode + ".quit"))
            wait { !p.isRunning }
            precondition(p.terminationStatus == 0)
        }
        func review(_ mode: String) throws -> URL {
            let path = try String(contentsOf: root.appendingPathComponent(mode + ".cache"), encoding: .utf8)
            return URL(fileURLWithPath: path).appendingPathComponent("review.nii")
        }
        let hold = try start("hold"), busy = try start("busy")
        let heldReview = try review("hold"), busyReview = try review("busy")
        try quit(busy, "busy")
        precondition(fm.fileExists(atPath: root.appendingPathComponent("worker-finished").path))
        precondition(!fm.fileExists(atPath: busyReview.path) && fm.fileExists(atPath: heldReview.path))
        kill(hold.processIdentifier, SIGKILL)
        hold.waitUntilExit()
        precondition(hold.terminationReason == .uncaughtSignal && fm.fileExists(atPath: heldReview.path))
        let idle = try start("idle")
        let stages = try fm.contentsOfDirectory(at: output, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix(NativeTemporaryFiles.stagePrefix) }
        precondition(stages.count == 1 && fm.fileExists(atPath: stages[0].appendingPathComponent("partial.nii").path))
        precondition(fm.fileExists(atPath: heldReview.path))
        try quit(idle, "idle")
        precondition(!fm.fileExists(atPath: heldReview.path) && !fm.fileExists(atPath: stages[0].path))
        precondition(fm.fileExists(atPath: published.path) && fm.fileExists(atPath: unrelated.path))
        print("Passed clean quit, in-flight job, concurrent instance, crash retention, and relaunch cleanup checks.")
    }
}
