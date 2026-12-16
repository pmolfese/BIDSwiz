//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation

@main struct NativeEngineTests {
    static var checks = 0
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw NSError(domain: "Tests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
        checks += 1
    }
    static func fails(_ message: String, _ body: () throws -> Void) throws {
        do { try body() } catch { checks += 1; return }
        throw NSError(domain: "Tests", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    static func bytes(_ value: UInt32, _ count: Int = 4) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }
    static func element(_ tag: UInt32, _ vr: String, _ value: Data, implicit: Bool = false, bigEndian: Bool = false) -> Data {
        func encode(_ value: UInt32, _ count: Int = 4) -> Data { let d = bytes(value,count); return bigEndian ? Data(d.reversed()) : d }
        var data = encode(tag >> 16, 2) + encode(tag & 0xffff, 2)
        if implicit { data += encode(UInt32(value.count)) }
        else {
            data += Data(vr.utf8)
            if ["OB", "OW", "SQ", "UN", "UT"].contains(vr) { data += encode(0, 2) + encode(UInt32(value.count)) }
            else { data += encode(UInt32(value.count), 2) }
        }
        return data + (bigEndian && vr == "US" ? Data(value.reversed()) : value)
    }
    static func text(_ value: String, ui: Bool = false) -> Data {
        var data = Data(value.utf8)
        if data.count % 2 != 0 { data.append(ui ? 0 : 32) }
        return data
    }
    static func fixture(number: Int = 1, slice: Int = 0, name: String = "MPRAGE", syntax: String = "1.2.840.10008.1.2.1", nested: Bool = false, frames: String? = nil) -> Data {
        let sop = "1.2.826.0.1.3680043.10.543.\(number).\(slice + 1)", sopClass = "1.2.840.10008.5.1.4.1.1.4"
        let implicit = syntax == "1.2.840.10008.1.2"
        let bigEndian = syntax == "1.2.840.10008.1.2.2"
        var meta = element(0x00020001, "OB", Data([0, 1]))
        meta += element(0x00020002, "UI", text(sopClass, ui: true))
        meta += element(0x00020003, "UI", text(sop, ui: true))
        meta += element(0x00020010, "UI", text(syntax, ui: true))
        meta += element(0x00020012, "UI", text("1.2.826.0.1.3680043.10.543", ui: true))
        var data = Data(repeating: 0, count: 128) + Data("DICM".utf8) + element(0x00020000, "UL", bytes(UInt32(meta.count))) + meta
        var fields: [(UInt32, String, Data)] = [
            (0x00080005,"CS",text("ISO_IR 192")), (0x00080008,"CS",text("ORIGINAL\\PRIMARY\\M\\ND")),
            (0x00080016,"UI",text(sopClass,ui:true)), (0x00080018,"UI",text(sop,ui:true)),
            (0x00080020,"DA",text("20260101")), (0x00080030,"TM",text("120000")),
            (0x00080060,"CS",text("MR")), (0x00080070,"LO",text("Siemens")),
            (0x00081030,"LO",text("SYNTHETIC TEST")), (0x0008103e,"LO",text(name)),
            (0x00100010,"PN",text("SYNTHETIC^TEST")), (0x00100020,"LO",text("SYNTHETIC")),
            (0x00180020,"CS",text("GR")), (0x00180021,"CS",text("SP")), (0x00180023,"CS",text("3D")),
            (0x00180050,"DS",text("1")), (0x00180080,"DS",text("2000")), (0x00180081,"DS",text("3")),
            (0x00180086,"IS",text("1")), (0x00180088,"DS",text("1")),
            (0x00181030,"LO",text("SHARED_STUDY_PROTOCOL")), (0x00181314,"DS",text("9")),
            (0x0020000d,"UI",text("1.2.826.0.1.3680043.10.543.100",ui:true)),
            (0x0020000e,"UI",text("1.2.826.0.1.3680043.10.543.100.\(number)",ui:true)),
            (0x00200011,"IS",text(String(number))), (0x00200012,"IS",text("1")), (0x00200013,"IS",text(String(slice+1))),
            (0x00200032,"DS",text("0\\0\\\(slice)")), (0x00200037,"DS",text("1\\0\\0\\0\\1\\0")),
            (0x00280002,"US",bytes(1,2)), (0x00280004,"CS",text("MONOCHROME2")),
            (0x00280010,"US",bytes(16,2)), (0x00280011,"US",bytes(16,2)),
            (0x00280030,"DS",text("1\\1")), (0x00280100,"US",bytes(16,2)),
            (0x00280101,"US",bytes(16,2)), (0x00280102,"US",bytes(15,2)), (0x00280103,"US",bytes(0,2))
        ]
        if let frames { fields.append((0x00280008,"IS",text(frames))) }
        if nested {
            func mark(_ tag: UInt32, _ length: UInt32) -> Data {
                func enc(_ x: UInt32, _ n: Int) -> Data { let d = bytes(x,n); return bigEndian ? Data(d.reversed()) : d }
                return enc(tag >> 16,2) + enc(tag & 0xffff,2) + enc(length,4)
            }
            let child = element(0x0008103e,"LO",text("WRONG NESTED NAME"),implicit:implicit,bigEndian:bigEndian)
            fields.append((0x00081110, "SQ", mark(0xfffee000, UInt32.max) + child + mark(0xfffee00d,0)))
        }
        var dataset = Data()
        for (tag,vr,value) in fields.sorted(by: { $0.0 < $1.0 }) { dataset += element(tag,vr,value,implicit:implicit,bigEndian:bigEndian) }
        var pixels = Data()
        for value in 0..<256 { pixels += bytes(UInt32(value + slice), 2) }
        dataset += element(0x7fe00010,"OW",pixels,implicit:implicit,bigEndian:bigEndian)
        if syntax == "1.2.840.10008.1.2.1.99" {
            var stream = z_stream()
            precondition(deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK)
            defer { deflateEnd(&stream) }
            var compressed = [UInt8](repeating: 0, count: dataset.count * 2 + 256)
            dataset.withUnsafeMutableBytes { raw in
                stream.next_in = raw.bindMemory(to: UInt8.self).baseAddress; stream.avail_in = uInt(raw.count)
                compressed.withUnsafeMutableBufferPointer { out in
                    stream.next_out = out.baseAddress; stream.avail_out = uInt(out.count)
                    precondition(deflate(&stream, Z_FINISH) == Z_STREAM_END)
                }
            }
            data += Data(compressed.prefix(Int(stream.total_out)))
        } else { data += dataset }
        return data
    }
    static func zip(_ name: String, contents: Data, mode: UInt32 = 0o100600) -> Data {
        var crc: UInt32 = 0xffffffff
        for byte in contents { crc ^= UInt32(byte); for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xedb88320 : 0) } }
        crc ^= 0xffffffff
        let nameData = Data(name.utf8), length = UInt32(contents.count)
        func pack(_ fields: [(UInt32, Int)]) -> Data { fields.reduce(into: Data()) { $0 += bytes($1.0, $1.1) } }
        var local = pack([(0x04034b50,4),(20,2),(0,2),(0,2),(0,4),(crc,4),(length,4),(length,4),(UInt32(nameData.count),2),(0,2)])
        local += nameData; local += contents
        let offset = UInt32(local.count)
        var central = pack([(0x02014b50,4),(0x0314,2),(20,2),(0,2),(0,2),(0,4),(crc,4),(length,4),(length,4),(UInt32(nameData.count),2),(0,2),(0,2),(0,2),(0,2),(mode << 16,4),(0,4)])
        central += nameData; local += central
        local += pack([(0x06054b50,4),(0,2),(0,2),(1,2),(1,2),(UInt32(central.count),4),(offset,4),(0,2)])
        return local
    }
    static func main() throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("bidswiz-native-tests-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try converterDiscovery(root)
        let inputs = root.appendingPathComponent("inputs"), output = root.appendingPathComponent("bids")
        try fm.createDirectory(at: inputs, withIntermediateDirectories: true)
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        let quiet = NativeProgress { _ in }
        for (name, syntax) in [("explicit", "1.2.840.10008.1.2.1"), ("implicit", "1.2.840.10008.1.2"), ("jpeg", "1.2.840.10008.1.2.4.50"), ("big-endian", "1.2.840.10008.1.2.2"), ("deflated", "1.2.840.10008.1.2.1.99")] {
            let file = root.appendingPathComponent(name + ".dcm")
            try fixture(name: "T2_é", syntax: syntax, nested: true).write(to: file)
            let header = try NativeDICOM.read(file.path)
            try check(header.values["SeriesDescription"] == "T2_é", "Top-level UTF-8 header must survive \(name) encoding")
            try check(header.values["Rows"] == "16" && header.values["ImageType"] == "ORIGINAL\\PRIMARY\\M\\ND", "Numeric and multivalue headers")
        }
        for syntax in ["1.2.840.10008.1.2", "1.2.840.10008.1.2.1", "1.2.840.10008.1.2.2"] {
            let encoded = fixture(syntax: syntax)
            let metaLength = (0..<4).reduce(UInt32(0)) { $0 | UInt32(encoded[140 + $1]) << ($1 * 8) }
            let bare = root.appendingPathComponent("bare.dcm")
            try encoded.dropFirst(144 + Int(metaLength)).write(to: bare)
            let header = try NativeDICOM.read(bare.path)
            try check(header.values["Rows"] == "16" && header.values["SeriesDescription"] == "MPRAGE", "Bare dataset detection for " + syntax)
        }
        let shortPixels = root.appendingPathComponent("short-pixels.dcm")
        try fixture().dropLast(128).write(to: shortPixels)
        let shortHeader = try NativeDICOM.read(shortPixels.path)
        try check(shortHeader.warnings.contains { $0.contains("truncated") }, "Truncated pixel length must produce actionable header warning")
        let brokenDeflate = root.appendingPathComponent("broken-deflate.dcm")
        let compressed = fixture(syntax: "1.2.840.10008.1.2.1.99")
        try compressed.prefix(300).write(to: brokenDeflate)
        try fails("Truncated deflated header must fail") { _ = try NativeDICOM.read(brokenDeflate.path) }
        for syntax in ["9.9.9"] {
            let file = root.appendingPathComponent("unsupported.dcm"); try fixture(syntax: syntax).write(to: file)
            try fails("Unsupported syntax must not be indexed") { _ = try NativeDICOM.read(file.path) }
        }
        let raw = root.appendingPathComponent("raw.dcm"); try Data([8,0,0,0,4,0,0,0]).write(to: raw)
        try fails("Raw datasets must be reported as unsupported") { _ = try NativeDICOM.read(raw.path) }
        let truncated = root.appendingPathComponent("truncated.dcm"); try fixture().prefix(200).write(to: truncated)
        try fails("Truncated metadata must fail") { _ = try NativeDICOM.read(truncated.path) }
        for n in 1...5 {
            let name = n <= 2 ? "MPRAGE\(n)" : n <= 4 ? "T2_AX\(n)" : "LOCALIZER"
            let folder = inputs.appendingPathComponent("series\(n)"); try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for slice in 0..<8 { try fixture(number: n, slice: slice, name: name).write(to: folder.appendingPathComponent("\(slice).dcm")) }
        }
        try fm.copyItem(at: inputs.appendingPathComponent("series1/0.dcm"), to: inputs.appendingPathComponent("duplicate.dcm"))
        var updates: [JobProgress] = []
        var workspace = try NativeImport.index(paths: [inputs.path], cache: root.appendingPathComponent("cache").path, output: output.path, progress: NativeProgress { updates.append($0) })
        try check(workspace.series.count == 5 && workspace.series.allSatisfy { $0.files.count == 8 && $0.volumeCount == nil }, "Series grouping, SOP deduplication and honest volume evidence")
        try check(updates.contains { $0.stage == "Reading DICOM headers" && $0.completed == 41 && $0.total == 41 }, "Header progress must reach total")
        let invalidFrames = root.appendingPathComponent("invalid-frames.dcm")
        try fixture(frames: "-5").write(to: invalidFrames)
        let invalidWorkspace = try NativeImport.index(paths: [invalidFrames.path], cache: root.appendingPathComponent("invalid-cache").path, output: output.path, progress: quiet)
        try check(invalidWorkspace.series.first?.warnings.contains { $0.contains("NumberOfFrames") } == true, "Invalid frame counts must require review")
        let tgz = root.appendingPathComponent("inputs.tgz")
        let tar = Process(); tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", tgz.path, "-C", inputs.path, "series1"]
        try tar.run(); tar.waitUntilExit()
        try check(tar.terminationStatus == 0, "Create synthetic tgz fixture")
        let tarred = try NativeImport.index(paths: [tgz.path], cache: root.appendingPathComponent("tar-cache").path, output: output.path, progress: quiet)
        try check(tarred.series.count == 1 && tarred.series[0].files.count == 8, "TGZ import preserves series membership")
        let archive = root.appendingPathComponent("input.zip"); try zip("one.dcm", contents: fixture()).write(to: archive)
        let zipped = try NativeImport.index(paths: [archive.path], cache: root.appendingPathComponent("zip-cache").path, output: output.path, progress: quiet)
        try check(zipped.series.count == 1, "ZIP indexing")
        for (name,mode) in [("../escape.dcm",UInt32(0o100600)), ("link.dcm",UInt32(0o120777))] {
            try zip(name, contents: Data("target".utf8), mode: mode).write(to: archive)
            try fails("Unsafe ZIP must be rejected") { _ = try NativeImport.index(paths: [archive.path], cache: root.appendingPathComponent(UUID().uuidString).path, output: output.path, progress: quiet) }
        }
        var config = ProtocolConfiguration()
        for series in workspace.series {
            let type = Int(series.number)! <= 2 ? "T1w" : "T2w"
            config.rules.append(MappingRule(id: series.number, name: series.name, conditions: [MatchCondition(field: "SeriesDescription", value: series.name)], action: series.number == "5" ? "exclude" : "include", output: BIDSAssignment(suffix: type, entities: ["run": "1"])))
        }
        workspace.studies[0].confirmed = true
        var records = NativeRules.assess(workspace, config)
        try check(records.filter { $0.status == "Included" }.count == 4, "Duplicated explicit runs should not block export")
        try check(records[0].preview.hasSuffix("run-01_T1w.nii.gz") && records[1].preview.hasSuffix("run-02_T1w.nii.gz") && records[2].preview.hasSuffix("run-01_T2w.nii.gz") && records[3].preview.hasSuffix("run-02_T2w.nii.gz"), "Independent T1/T2 runs in series order")
        try check(config.rules.allSatisfy { $0.output.entities["run"] == "1" }, "Automatic runs must not mutate reusable rules")
        var duplicate = config.rules[0]; duplicate.id = "equivalent"; config.rules.append(duplicate)
        try check(NativeRules.assess(workspace,config)[0].status == "Included", "Equivalent rules need not block")
        config.rules[config.rules.count-1].output.entities["run"] = "2"
        try check(NativeRules.assess(workspace,config)[0].status == "Included", "Run-only rule differences are handled by automatic allocation")
        config.rules[config.rules.count-1].output.suffix = "T2w"
        try check(NativeRules.assess(workspace,config)[0].status == "Needs review", "Genuinely conflicting assignments still require review")
        config.rules.removeLast()
        for (name, type, suffix) in [("fMRI250v_AP2x4","func","bold"), ("MPRAGE240_15x15","anat","T1w"), ("T2_AX_ACPC","anat","T2w"), ("DTI64","dwi","dwi"), ("blip_PA","fmap","epi")] {
            var series = workspace.series[0]; series.name = name; series.headers["SeriesDescription"] = name
            let guess = NativeRules.guess(series)
            try check(guess?.output?.datatype == type && guess?.output?.suffix == suffix, "Guess \(name)")
        }
        var broad = config; broad.rules = [MappingRule(conditions: [MatchCondition(field: "ProtocolName", value: "SHARED_STUDY_PROTOCOL")])]
        try check(NativeRules.assess(workspace,broad)[2].status == "Needs review", "Broad T1 mapping should flag T2 naming")
        let occupied = output.appendingPathComponent(records[0].preview.replacingOccurrences(of: "run-01", with: "run-1").replacingOccurrences(of: ".nii.gz", with: ".json"))
        try fm.createDirectory(at: occupied.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("preserve".utf8).write(to: occupied)
        records = NativeRules.assess(workspace,config)
        try check(records[0].preview.hasSuffix("run-02_T1w.nii.gz") && records[1].preview.hasSuffix("run-03_T1w.nii.gz"), "Existing unpadded run must reserve same numerical run")
        var bareRuns = config
        for i in bareRuns.rules.indices { bareRuns.rules[i].output.entities.removeValue(forKey: "run") }
        try check(NativeRules.assess(workspace,bareRuns)[0].preview.hasSuffix("run-02_T1w.nii.gz"), "Blank run automatically skips existing run")
        var excluded = workspace; excluded.series[1].decision = "exclude"
        try check(NativeRules.assess(excluded,bareRuns)[1].status == "Excluded", "Exclusions take precedence over allocation")
        var stable = workspace; stable.series.reverse()
        let reordered = Dictionary(uniqueKeysWithValues: NativeRules.assess(stable,config).map { ($0.id,$0.preview) })
        try check(records.allSatisfy { reordered[$0.id] == $0.preview }, "Input enumeration order cannot change run ordering")
        var associated = workspace
        associated.associations = [ScanAssociation(name: "Synthetic B0 linkage", sourceIDs: [workspace.series[0].id], targetIDs: [workspace.series[2].id,workspace.series[4].id])]
        let (_, associations) = try NativeConversion.preflight(associated,config,records)
        try check(associations[0].targetIDs == [workspace.series[2].id], "Excluded association targets are omitted")
        associated.series[0].decision = "exclude"
        try fails("Excluded B0 source must require repair") { _ = try NativeConversion.preflight(associated,config,NativeRules.assess(associated,config)) }
        var recipeConfig = config
        recipeConfig.associationRules = [AssociationRecipe(name: "Synthetic recipe", sourceRuleIDs: ["1"], targetRuleIDs: ["3"])]
        let recipes = try NativeConversion.resolvedAssociations(workspace,recipeConfig,records)
        try check(recipes.count == 1, "Saved association recipes resolve within study")
        let response = try Engine.run(Engine.request("assess", values: ["workspace": Engine.object(workspace), "config": Engine.object(config)]))
        try check(response.assessments?.map(\.preview) == records.map(\.preview), "In-process engine dispatch matches the tested conversion plan")
        let nativeData = try JSONEncoder().encode(config)
        let imported = try NativeConfiguration.load(nativeData)
        try check(imported.config?.rules == config.rules, "Configuration roundtrip")
        let dcm2bids = Data(#"{"descriptions":[{"datatype":"anat","suffix":"T1w","criteria":{"SeriesDescription":"MPRAGE*","EchoTime":3}}]}"#.utf8)
        let migrated = try NativeConfiguration.load(dcm2bids)
        try check(migrated.config?.rules.first?.blockedReasons.isEmpty == false, "Unsupported sidecar criteria must remain disabled")
        try check(NativeConversion.converterFraction("Progress: 0.45") == 0.45 && NativeConversion.converterFraction("<filter-progress>0.8</filter-progress>") == 0.8, "Converter progress parsing")
        // A shell fake records only staged files; a failed later series must not
        // publish any earlier outputs. This checks the actual process boundary.
        let fake = root.appendingPathComponent("fake-converter"), marker = root.appendingPathComponent("staged-counts")
        let script = """
        #!/bin/sh
        output=""
        while [ "$#" -gt 0 ]; do
          if [ "$1" = "-o" ]; then shift; output="$1"; fi
          last="$1"; shift
        done
        find "$last" -type f | wc -l >> '\(marker.path)'
        count=$(wc -l < '\(marker.path)')
        printf 'Progress: 0.5\\n'
        if [ "$count" -gt 1 ]; then exit 7; fi
        printf 'synthetic-placeholder' > "$output/converted.nii"
        printf '{}' > "$output/converted.json"
        exit 0
        """

        try script.write(to: fake, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        try fails("Converter failure must fail batch") { _ = try NativeConversion.convert(workspace: workspace, config: config, executable: fake.path, progress: quiet) }
        let counts = try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        try check(counts.split(whereSeparator: \.isWhitespace).map(String.init) == ["8","8"], "Only the included series' DICOM files reach dcm2niix")
        let afterFailure = try fm.subpathsOfDirectory(atPath: output.path)
        try check(!afterFailure.contains { $0.hasSuffix(".nii") || $0.hasSuffix(".nii.gz") }, "Later series failure cannot publish earlier converted outputs")
        var changed = workspace; changed.series[0].files[0].size += 1
        try fails("Changed input must fail before converter runs") { _ = try NativeConversion.convert(workspace: changed, config: config, executable: fake.path, progress: quiet) }
        let preserved = try Data(contentsOf: occupied)
        try check(preserved == Data("preserve".utf8), "Existing file remains unchanged")
        let converter = NativeConverterLocation.resolve(override: ProcessInfo.processInfo.environment["BIDSWIZ_DCM2NIIX"] ?? "").path
        if fm.isExecutableFile(atPath: converter) {
            let (_, version) = try NativeConversion.runConverter(converter, arguments: ["--version"], timeout: 10) { _ in }
            try check(version.contains("dcm2niiX") || version.contains("dcm2niix"), "Settings version query reads real dcm2niix output, including a nonzero version exit status")
            let result = try NativeConversion.convert(workspace: workspace, config: recipeConfig, executable: converter, progress: NativeProgress { updates.append($0) })
            try check(result.files?.count == 4, "Actual dcm2niix conversion of repeated T1/T2 series")
            for name in result.files ?? [] {
                let nifti = output.appendingPathComponent(name)
                try check(fm.fileExists(atPath: nifti.path) && fm.fileExists(atPath: output.appendingPathComponent(String(name.dropLast(name.hasSuffix(".nii.gz") ? 7 : 4)) + ".json").path), "NIfTI and sidecar publication: " + name + " ; existing: " + ((try? fm.subpathsOfDirectory(atPath: output.path)) ?? []).joined(separator: ","))
            }
            let sourceRecord = result.assessments!.first { $0.id == workspace.series[0].id }!
            let targetRecord = result.assessments!.first { $0.id == workspace.series[2].id }!
            let sourceJSON = try JSONDecoder().decode([String:JSONValue].self, from: Data(contentsOf: output.appendingPathComponent(String(sourceRecord.preview.dropLast(7)) + ".json")))
            let targetJSON = try JSONDecoder().decode([String:JSONValue].self, from: Data(contentsOf: output.appendingPathComponent(String(targetRecord.preview.dropLast(7)) + ".json")))
            try check(sourceJSON["B0FieldIdentifier"] == targetJSON["B0FieldSource"], "Association identifiers agree")
            if case .array(let targets) = sourceJSON["IntendedFor"] {
                try check(targets.count == 1 && targets[0] == .string("bids::" + targetRecord.preview), "Association references use allocated run filenames")
            } else { throw Engine.engineError("Missing IntendedFor") }
            let later = NativeRules.assess(workspace,config)
            try check(later[0].preview.hasSuffix("run-04_T1w.nii.gz") && later[2].preview.hasSuffix("run-03_T2w.nii.gz"), "Subsequent imports advance beyond existing exports")
            try check(updates.contains { $0.stage == "Series converted" && $0.completed == 4 }, "Conversion progress completes")
        } else { print("SKIP: real conversion; set BIDSWIZ_DCM2NIIX to test it.") }
        print("Passed \(checks) native checks.")
    }

    static func converterDiscovery(_ root: URL) throws {
        let fm = FileManager.default
        let first = root.appendingPathComponent("first bin"), second = root.appendingPathComponent("second"), fallback = root.appendingPathComponent("fallback")
        for directory in [first, second, fallback] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let executable = directory.appendingPathComponent("dcm2niix")
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        }
        let path = first.path + ":" + second.path
        let automatic = NativeConverterLocation.resolve(environmentPath: path, fallbackDirectories: [fallback.path])
        try check(automatic.path == first.appendingPathComponent("dcm2niix").path && automatic.source == "PATH", "PATH order takes precedence over fallback installations, including paths with spaces")
        let custom = second.appendingPathComponent("dcm2niix").path
        try check(NativeConverterLocation.resolve(override: custom, environmentPath: path).path == custom, "Explicit executable overrides PATH")
        let missing = NativeConverterLocation.resolve(override: root.appendingPathComponent("missing").path, environmentPath: path)
        try check(!missing.isAvailable && !missing.path.isEmpty, "Missing explicit executable never silently falls back")
        try check(!NativeConverterLocation.resolve(override: first.path).isAvailable, "A searchable directory is not an executable file")
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: first.appendingPathComponent("dcm2niix").path)
        try check(NativeConverterLocation.resolve(environmentPath: path, fallbackDirectories: []).path == custom, "Non-executable PATH candidates are skipped")
        let finder = NativeConverterLocation.resolve(environmentPath: "/usr/bin:/bin", fallbackDirectories: [fallback.path])
        try check(finder.path == fallback.appendingPathComponent("dcm2niix").path && finder.source == "Standard installation location", "Finder launch can use a standard installation fallback")
        let absent = NativeConverterLocation.resolve(environmentPath: "", fallbackDirectories: [])
        try check(absent.path.isEmpty && !absent.isAvailable, "Empty discovery produces an actionable missing state")
        try check(!NativeConverterLocation.resolve(environmentPath: ":.:relative:", fallbackDirectories: []).isAvailable, "Discovery does not execute from an unspecified current directory")
        // Selecting another installation and resetting to automatic must affect the next resolution.
        let suite = "BIDSwiz.ConverterTests." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(custom, forKey: NativeConverterLocation.preferenceKey)
        try check(NativeConverterLocation.resolve(override: preferences.string(forKey: NativeConverterLocation.preferenceKey) ?? "", environmentPath: "", fallbackDirectories: []).path == custom, "Saved executable survives a fresh preference read")
        preferences.set("", forKey: NativeConverterLocation.preferenceKey)
        try check(NativeConverterLocation.resolve(override: preferences.string(forKey: NativeConverterLocation.preferenceKey) ?? "", environmentPath: second.path, fallbackDirectories: []).source == "PATH", "Reset restores automatic PATH discovery")
    }
}
