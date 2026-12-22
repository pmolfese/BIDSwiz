// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Testing

struct QuickLookSettingsTests {
    // Simulate the registry so tests never change the Mac's actual extensions.
    private final class Registry {
        var marker = " "
        var others = ""
        var legacy = "plugins:\n"
        var changes: [[String]] = []
        var acceptChanges = true

        var settings: NIfTIQuickLook {
            NIfTIQuickLook(identifier: "test.bidswiz.quicklook") { tool, arguments in
                if tool == "/usr/bin/qlmanage" { return self.legacy }
                #expect(tool == "/usr/bin/pluginkit")
                if arguments.first == "-e" {
                    self.changes.append(arguments)
                    if self.acceptChanges { self.marker = arguments[1] == "use" ? "+" : "-" }
                    return ""
                }
                #expect(arguments == ["-m", "-v", "-p", "com.apple.quicklook.preview"])
                return """
                \(self.marker)    test.bidswiz.quicklook(1.0)\tUUID\tdate\t/Applications/BIDSwiz.appex
                \(self.others)
                 (1 plug-in)
                """
            }
        }
    }

    @Test func defaultsOnAndRemembersExplicitOff() throws {
        let registry = Registry()
        let settings = registry.settings
        #expect(try settings.configure())
        #expect(try !settings.configure(enabled: false))
        #expect(try !settings.configure())
        #expect(registry.changes == [["-e", "use", "-i", "test.bidswiz.quicklook"],
                                     ["-e", "ignore", "-i", "test.bidswiz.quicklook"]])
    }

    @Test func defersToRegisteredPreviewerAndPreservesOverride() throws {
        let registry = Registry()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Another Viewer \(UUID()).appex")
        let contents = url.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let info: [String: Any] = [
            "CFBundleIdentifier": "example.viewer",
            "CFBundlePackageType": "XPC!",
            "NSExtension": ["NSExtensionAttributes": ["QLSupportedContentTypes": ["gov.nih.nifti-1-gzip"]]]
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let entry = "    example.viewer(1.0)\tUUID\tdate\t\(url.path)"
        registry.others = "+" + entry
        let settings = registry.settings
        #expect(try !settings.configure())
        #expect(try settings.configure(enabled: true))
        #expect(try settings.configure())
        #expect(registry.changes == [["-e", "ignore", "-i", "test.bidswiz.quicklook"],
                                     ["-e", "use", "-i", "test.bidswiz.quicklook"]])

        let disabled = Registry()
        disabled.others = "-" + entry
        #expect(try disabled.settings.configure())
        let automatic = Registry()
        automatic.others = entry
        #expect(try !automatic.settings.configure())
    }

    @Test func recognizesLegacyGeneratorsButNotGenericGzip() throws {
        let registry = Registry()
        registry.legacy += "  com.example.nifti -> /Library/QuickLook/Viewer.qlgenerator (2)"
        #expect(try !registry.settings.configure())
        #expect(!NIfTIQuickLook.isNIfTI("org.gnu.gnu-zip-archive"))
        #expect(!NIfTIQuickLook.isNIfTI("public.data"))
    }

    @Test func reportsMissingRegistrationAndUnappliedChanges() {
        let missing = NIfTIQuickLook(identifier: "test.missing") { _, args in
            #expect(args.first == "-m")
            return ""
        }
        #expect(throws: NIfTIQuickLook.Failure.unregistered) { try missing.configure() }
        let registry = Registry()
        registry.acceptChanges = false
        #expect(throws: NIfTIQuickLook.Failure.unchanged) { try registry.settings.configure() }
    }
}
