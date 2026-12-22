// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import UniformTypeIdentifiers

/// Store the preference in PlugInKit itself. Declining a preview after Finder
/// picked us could leave the user without a preview from their other provider.
struct NIfTIQuickLook {
    enum Failure: LocalizedError {
        case unregistered, unavailable, unchanged

        var errorDescription: String? {
            switch self {
            case .unregistered: "macOS hasn’t registered the BIDSwiz Quick Look extension yet. Try reopening BIDSwiz."
            case .unavailable: "Couldn’t check Quick Look extensions on this Mac."
            case .unchanged: "macOS didn’t apply the change. Check Quick Look in System Settings."
            }
        }
    }

    struct Provider {
        let identifier: String
        let enabled: Bool?
        let url: URL

        // pluginkit -m -v prints an election marker, identifier(version), UUID,
        // registration timestamp and path. The last three fields are tab separated.
        init?(_ line: Substring) {
            let fields = line.split(separator: "\t", maxSplits: 3)
            guard fields.count == 4, fields[3].hasPrefix("/"),
                  let version = fields[0].firstIndex(of: "(") else { return nil }
            var name = fields[0][..<version].trimmingCharacters(in: .whitespaces)
            switch name.first {
            case "+", "!": enabled = true
            case "-", "=": enabled = false
            default: enabled = nil
            }
            if let first = name.first, "+!-=?".contains(first) { name.removeFirst() }
            identifier = name.trimmingCharacters(in: .whitespaces)
            url = URL(fileURLWithPath: String(fields[3]))
        }

        var supportsNIfTI: Bool {
            guard enabled != false,
                  let info = Bundle(url: url)?.infoDictionary,
                  let point = info["NSExtension"] as? [String: Any],
                  let attributes = point["NSExtensionAttributes"] as? [String: Any],
                  let types = attributes["QLSupportedContentTypes"] as? [String] else { return false }
            return types.contains(where: NIfTIQuickLook.isNIfTI)
        }
    }

    static func isNIfTI(_ identifier: String) -> Bool {
        let id = identifier.lowercased()
        if id.contains("nifti") || id.hasSuffix(".nii") || id.hasSuffix(".nii.gz") { return true }
        // Other apps can register a different UTI for the same filename extension.
        let extensions = UTType(id)?.tags[.filenameExtension] ?? []
        return extensions.contains { ["nii", "nii.gz"].contains($0.lowercased()) }
    }

    static func hasLegacyProvider(_ listing: String) -> Bool {
        listing.split(whereSeparator: \.isNewline).contains { line in
            guard let separator = line.range(of: " -> ") else { return false }
            return isNIfTI(line[..<separator.lowerBound].trimmingCharacters(in: .whitespaces))
        }
    }

    let identifier: String
    var run: (String, [String]) throws -> String = command

    private func providers() throws -> [Provider] {
        let listing = try run("/usr/bin/pluginkit", ["-m", "-v", "-p", "com.apple.quicklook.preview"])
        return listing.split(whereSeparator: \.isNewline).compactMap(Provider.init)
    }

    /// An explicit user election (including one in System Settings) always wins.
    func configure(enabled requested: Bool? = nil) throws -> Bool {
        let registered = try providers()
        guard let own = registered.first(where: { $0.identifier == identifier }) else {
            throw Failure.unregistered
        }
        if let enabled = own.enabled, requested == nil || requested == enabled { return enabled }

        let enabled: Bool
        if let requested {
            enabled = requested
        } else if registered.contains(where: { $0.identifier != identifier && $0.supportsNIfTI }) {
            enabled = false
        } else {
            let legacy = try run("/usr/bin/qlmanage", ["-m", "plugins"])
            enabled = !Self.hasLegacyProvider(legacy)
        }
        _ = try run("/usr/bin/pluginkit", ["-e", enabled ? "use" : "ignore", "-i", identifier])
        guard try providers().first(where: { $0.identifier == identifier })?.enabled == enabled else {
            throw Failure.unchanged
        }
        return enabled
    }

    private static func command(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure.unavailable }
        return String(decoding: data, as: UTF8.self)
    }
}
