//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation

struct GitHubRelease: Decodable {
    let tag: String

    private enum CodingKeys: String, CodingKey {
        case tag = "tag_name"
    }

    enum Update: Equatable {
        case current
        case available(tag: String, page: URL)
    }

    enum CheckError: LocalizedError {
        case invalidVersion, missingRelease, rateLimited, unexpectedResponse

        var errorDescription: String? {
            switch self {
            case .invalidVersion: return "The installed version or GitHub release tag could not be read."
            case .missingRelease: return "GitHub couldn’t find a published BIDSwiz release."
            case .rateLimited: return "GitHub is limiting requests. Please try again later."
            case .unexpectedResponse: return "GitHub returned an unexpected response. Please try again later."
            }
        }
    }

    static func check(installedVersion: String) async throws -> Update {
        let endpoint = URL(string: "https://api.github.com/repos/pmolfese/BIDSwiz/releases/latest")!
        var request = URLRequest(url: endpoint, timeoutInterval: 15)
        request.setValue("BIDSwiz", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        return try update(installedVersion: installedVersion, data: data, response: response)
    }

    static func update(installedVersion: String, data: Data, response: URLResponse) throws -> Update {
        guard let http = response as? HTTPURLResponse else { throw CheckError.unexpectedResponse }
        switch http.statusCode {
        case 200: break
        case 404: throw CheckError.missingRelease
        case 429: throw CheckError.rateLimited
        case 403 where http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0": throw CheckError.rateLimited
        default: throw CheckError.unexpectedResponse
        }
        guard let release = try? JSONDecoder().decode(Self.self, from: data) else {
            throw CheckError.unexpectedResponse
        }
        let tag = release.tag
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let installed = try components(installedVersion)
        let latest = try components(version)
        guard installed.lexicographicallyPrecedes(latest) else { return .current }
        let releases = URL(string: "https://github.com/pmolfese/BIDSwiz/releases/tag")!
        return .available(tag: tag, page: releases.appendingPathComponent(tag))
    }

    private static func components(_ version: String) throws -> [UInt] {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { throw CheckError.invalidVersion }
        var numbers = [UInt](repeating: 0, count: 3)
        for (index, part) in parts.enumerated() {
            guard part.allSatisfy({ $0.isASCII && $0.isNumber }), let number = UInt(part) else {
                throw CheckError.invalidVersion
            }
            numbers[index] = number
        }
        return numbers
    }
}
