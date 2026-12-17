//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation
import Testing

@Suite("GitHub release checks")
struct GitHubReleaseTests {
    private func check(tag: String, installed: String = "0.2.0", status: Int = 200,
                       headers: [String: String] = [:]) throws -> GitHubRelease.Update {
        let response = HTTPURLResponse(url: URL(string: "https://api.github.com")!, statusCode: status,
                                       httpVersion: nil, headerFields: headers)!
        let data = try JSONEncoder().encode(["tag_name": tag])
        return try GitHubRelease.update(installedVersion: installed, data: data, response: response)
    }

    @Test(arguments: ["v0.10.0", "0.2.1"])
    func opensExactRelease(tag: String) throws {
        let page = URL(string: "https://github.com/pmolfese/BIDSwiz/releases/tag/\(tag)")!
        #expect(try check(tag: tag) == .available(tag: tag, page: page))
    }

    @Test(arguments: ["v0.1.9", "0.2", "v0.2.0"])
    func currentOrAhead(tag: String) throws {
        #expect(try check(tag: tag) == .current)
    }

    @Test(arguments: ["latest", "v0..3", "v0.3.0-beta"])
    func rejectsUnexpectedTag(tag: String) {
        #expect(throws: GitHubRelease.CheckError.invalidVersion) { try check(tag: tag) }
    }

    @Test func unavailableRelease() {
        #expect(throws: GitHubRelease.CheckError.missingRelease) { try check(tag: "", status: 404) }
        #expect(throws: GitHubRelease.CheckError.rateLimited) {
            try check(tag: "", status: 403, headers: ["X-RateLimit-Remaining": "0"])
        }
        #expect(throws: GitHubRelease.CheckError.rateLimited) { try check(tag: "", status: 429) }
        #expect(throws: GitHubRelease.CheckError.unexpectedResponse) { try check(tag: "", status: 403) }
        #expect(throws: GitHubRelease.CheckError.unexpectedResponse) { try check(tag: "", status: 503) }
    }

    @Test(arguments: ["", "development"])
    func unreadableInstalledVersion(installed: String) {
        #expect(throws: GitHubRelease.CheckError.invalidVersion) {
            try check(tag: "v0.3.0", installed: installed)
        }
    }

    @Test(arguments: ["not JSON", #"{"name":"v0.3.0"}"#])
    func malformedReleaseResponse(body: String) throws {
        let response = try #require(HTTPURLResponse(url: URL(string: "https://api.github.com")!,
                                                    statusCode: 200, httpVersion: nil, headerFields: nil))
        #expect(throws: GitHubRelease.CheckError.unexpectedResponse) {
            try GitHubRelease.update(installedVersion: "0.2.0", data: Data(body.utf8), response: response)
        }
    }
}
