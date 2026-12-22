//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import AppKit

@MainActor final class AppJobs {
    static let shared = AppJobs()
    let cache: NativeCacheSession
    private var active: [UUID: () -> Void] = [:]
    private var resumeQuit: (() -> Void)?
    private(set) var quitting = false

    init(cache: NativeCacheSession = NativeCacheSession()) { self.cache = cache }

    func register(_ id: UUID, onQuit: @escaping () -> Void) { active[id] = onQuit }

    func finished(_ id: UUID) {
        active[id] = nil
        if active.isEmpty, let reply = resumeQuit {
            resumeQuit = nil
            reply()
        }
    }

    func requestQuit(reply: @escaping () -> Void) -> NSApplication.TerminateReply {
        quitting = true
        guard !active.isEmpty else { return .terminateNow }
        resumeQuit = reply
        for onQuit in active.values { onQuit() }
        return .terminateLater
    }
}

@MainActor final class QuitDelegate: NSObject, NSApplicationDelegate {
    let updateChecker = AppUpdateChecker()
    // Initialize the shared cache lock even on a launch with no imports.
    let jobs: AppJobs
    override init() { jobs = .shared; super.init() }
    init(jobs: AppJobs) { self.jobs = jobs; super.init() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { await QuickLookSettings.shared.refresh() }
        Task { await updateChecker.checkOnLaunch() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        jobs.requestQuit { sender.reply(toApplicationShouldTerminate: true) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        jobs.cache.cleanQuit {
            // Older builds do not hold the cache lock. Protect their active imports too.
            guard let id = Bundle.main.bundleIdentifier else { return true }
            return NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .allSatisfy { $0.processIdentifier == getpid() || $0.isTerminated }
        }
    }
}
