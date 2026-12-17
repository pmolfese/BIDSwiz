// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.

import AppKit
import XCTest

final class AppUpdateCheckerTests: XCTestCase {
    @MainActor private final class ReleaseFixture {
        let page = URL(string: "https://github.com/pmolfese/BIDSwiz/releases/tag/v0.3.0")!
        var result: Result<GitHubRelease.Update, Error> = .success(.current)
        var response = NSApplication.ModalResponse.alertSecondButtonReturn
        var requests = 0
        var alerts: [NSAlert] = []
        var opened: [URL] = []

        func makeChecker() -> AppUpdateChecker {
            AppUpdateChecker(checkRelease: { _ in
                self.requests += 1
                return try self.result.get()
            }, presentAlert: { alert in
                self.alerts.append(alert)
                return self.response
            }, openPage: { self.opened.append($0) })
        }
    }

    @MainActor func testLaunchChecksRespectSavedPreferenceAndOnlyAnnounceNewReleases() async throws {
        let suite = "BIDSwizTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fixture = ReleaseFixture()
        let checker = fixture.makeChecker()
        fixture.result = .success(.available(tag: "v0.3.0", page: fixture.page))

        await checker.checkOnLaunch(defaults: defaults)
        XCTAssertEqual(fixture.requests, 0)
        XCTAssertTrue(fixture.alerts.isEmpty)

        defaults.set(true, forKey: AppUpdateChecker.launchPreferenceKey)
        await checker.checkOnLaunch(defaults: defaults)
        XCTAssertEqual(fixture.requests, 1)
        let alert = try XCTUnwrap(fixture.alerts.first)
        XCTAssertTrue(alert.messageText.contains("v0.3.0"))
        XCTAssertEqual(alert.buttons.map(\.title), ["Open Release Page", "Later"])
        XCTAssertTrue(fixture.opened.isEmpty, "Choosing Later should dismiss the update.")

        fixture.result = .success(.current)
        await checker.checkOnLaunch(defaults: defaults)
        fixture.result = .failure(URLError(.notConnectedToInternet))
        await checker.checkOnLaunch(defaults: defaults)
        XCTAssertEqual(fixture.requests, 3)
        XCTAssertEqual(fixture.alerts.count, 1)

        defaults.set(false, forKey: AppUpdateChecker.launchPreferenceKey)
        await checker.checkOnLaunch(defaults: defaults)
        XCTAssertEqual(fixture.requests, 3)
    }

    @MainActor func testManualCheckReportsFailureAndCanRetry() async {
        let fixture = ReleaseFixture()
        let checker = fixture.makeChecker()
        fixture.result = .failure(GitHubRelease.CheckError.rateLimited)
        await checker.checkForUpdates()
        XCTAssertEqual(fixture.alerts.last?.alertStyle, .warning)
        XCTAssertEqual(fixture.alerts.last?.informativeText, GitHubRelease.CheckError.rateLimited.localizedDescription)
        XCTAssertFalse(checker.checkingForUpdates)

        fixture.result = .success(.current)
        await checker.checkForUpdates()
        XCTAssertEqual(fixture.requests, 2)
        XCTAssertEqual(fixture.alerts.count, 2)
        XCTAssertEqual(fixture.alerts.last?.messageText, "BIDSwiz is up to date")
        XCTAssertTrue(fixture.opened.isEmpty)
    }

    @MainActor func testOpenReleasePageOpensTheOfferedVersion() async {
        let fixture = ReleaseFixture()
        fixture.result = .success(.available(tag: "v0.3.0", page: fixture.page))
        fixture.response = .alertFirstButtonReturn
        await fixture.makeChecker().checkForUpdates()
        XCTAssertEqual(fixture.alerts.count, 1)
        XCTAssertEqual(fixture.opened, [fixture.page])
    }

    @MainActor func testManualCheckDuringLaunchCheckDoesNotStartAnotherRequest() async throws {
        weak var activeChecker: AppUpdateChecker?
        var requests = 0
        let checker = AppUpdateChecker(checkRelease: { _ in
            requests += 1
            if requests == 1 {
                let active = try XCTUnwrap(activeChecker)
                XCTAssertTrue(active.checkingForUpdates)
                await active.checkForUpdates()
                XCTAssertTrue(active.checkingForUpdates)
            }
            return .current
        }, presentAlert: { _ in
            XCTFail("An overlapping menu check should not produce another alert.")
            return .alertFirstButtonReturn
        }, openPage: { _ in XCTFail("No update was available.") })
        activeChecker = checker
        await checker.checkForUpdates(automatically: true)
        XCTAssertEqual(requests, 1)
        XCTAssertFalse(checker.checkingForUpdates)
    }
}
