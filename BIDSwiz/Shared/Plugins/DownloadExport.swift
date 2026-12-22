// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import CryptoKit
import Foundation

/// Keep export history on this Mac without writing identifiers, input paths or
/// BIDS destinations into preferences or modifying the downloaded archives.
struct DownloadExport: Equatable {
    enum Status: String { case partial, converted }
    static let changed = Notification.Name("BIDSwiz.downloadsChanged")

    private let key: String
    var subset = false

    init(folder: URL, archives: [String]) {
        let identity = [folder.resolvingSymlinksInPath().standardizedFileURL.path] + archives.sorted()
        key = "xnat.export." + Self.digest(identity.joined(separator: "\0"))
    }

    private static func digest(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
    }

    func status(in defaults: UserDefaults = .standard) -> Status? {
        defaults.string(forKey: key).flatMap(Status.init)
    }

    func record(in defaults: UserDefaults = .standard) {
        guard status(in: defaults) != .converted else { return }
        let status: Status = subset ? .partial : .converted
        defaults.set(status.rawValue, forKey: key)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    // A shared index stays intact so Finder's Put Back can restore a session.
    // Hide only deliberately trashed folders, not other missing downloads.
    static func trashKey(_ folder: URL) -> String {
        "xnat.trashed." + digest(folder.resolvingSymlinksInPath().standardizedFileURL.path)
    }
}
