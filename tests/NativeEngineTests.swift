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
    static func element(_ tag: UInt32, _ vr: String, _ value: Data) -> Data {
        var data = bytes(tag >> 16, 2) + bytes(tag & 0xffff, 2) + Data(vr.utf8)
        if ["OB", "OW"].contains(vr) { data += bytes(0, 2) + bytes(UInt32(value.count)) }
        else { data += bytes(UInt32(value.count), 2) }
        return data + value
    }
    static func text(_ value: String, ui: Bool = false) -> Data {
        var data = Data(value.utf8)
        if data.count % 2 != 0 { data.append(ui ? 0 : 32) }
        return data
    }
    static func fixture(number: Int = 1, slice: Int = 0, name: String = "MPRAGE") -> Data {
        let sop = "1.2.826.0.1.3680043.10.543.\(number).\(slice + 1)", sopClass = "1.2.840.10008.5.1.4.1.1.4"
        var meta = element(0x00020001, "OB", Data([0, 1]))
        meta += element(0x00020002, "UI", text(sopClass, ui: true))
        meta += element(0x00020003, "UI", text(sop, ui: true))
        meta += element(0x00020010, "UI", text("1.2.840.10008.1.2.1", ui: true))
        meta += element(0x00020012, "UI", text("1.2.826.0.1.3680043.10.543", ui: true))
        var data = Data(repeating: 0, count: 128) + Data("DICM".utf8) + element(0x00020000, "UL", bytes(UInt32(meta.count))) + meta
        let fields: [(UInt32, String, Data)] = [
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
        var dataset = Data()
        for (tag,vr,value) in fields.sorted(by: { $0.0 < $1.0 }) { dataset += element(tag,vr,value) }
        var pixels = Data()
        for value in 0..<256 { pixels += bytes(UInt32(value + slice), 2) }
        dataset += element(0x7fe00010,"OW",pixels)
        data += dataset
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
    static let studyID = "1.2.826.0.1.3680043.10.543.100"

    static func testWorkspace() -> ImportWorkspace {
        ImportWorkspace(studies: [StudyAssignment(id: studyID, date: "", description: "", patientID: "",
                                                  participant: "001", session: "01", labelsEdited: false)])
    }

    static func testSeries(_ number: Int, _ name: String) -> DICOMSeries {
        var row = DICOMSeries(id: "test-\(number)", studyID: studyID, number: String(number), name: name,
                              headers: ["SeriesDescription": name, "ProtocolName": "SHARED_STUDY_PROTOCOL",
                                        "ImageType": "ORIGINAL\\PRIMARY\\M\\ND"],
                              warnings: [], decision: "rule", reason: "", volumeCount: 1, volumeEvidence: "Test fixture")
        row.suggestion = NativeRules.guess(row)
        return row
    }

    static func main() async throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("bidswiz-native-tests-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try exportStagingCleanup(root)
        try converterDiscovery(root)
        try await bulkImport(root)
        try reviewEchoFamilies(root)
        try supplementaryRecordings(root)
        try multiEchoRecordings(root)
        try singleEchoAssociations(root)
        let inputs = root.appendingPathComponent("inputs"), output = root.appendingPathComponent("bids")
        try fm.createDirectory(at: inputs, withIntermediateDirectories: true)
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        let quiet = NativeProgress { _ in }
        var workspace = testWorkspace()
        workspace.outputDirectory = output.path
        for n in 1...5 {
            let name = n <= 2 ? "MPRAGE\(n)" : n <= 4 ? "T2_AX\(n)" : "LOCALIZER"
            let folder = inputs.appendingPathComponent("series\(n)"); try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for slice in 0..<8 { try fixture(number: n, slice: slice, name: name).write(to: folder.appendingPathComponent("\(slice).dcm")) }
            workspace.series.append(testSeries(n, name))
        }
        var updates: [JobProgress] = []
        let archives = try archiveChecks(root, inputs: inputs)
        var config = ProtocolConfiguration()
        for series in workspace.series {
            let type = Int(series.number)! <= 2 ? "T1w" : "T2w"
            config.rules.append(MappingRule(id: series.number, name: series.name, conditions: [MatchCondition(field: "SeriesDescription", value: series.name)], action: series.number == "5" ? "exclude" : "include", output: BIDSAssignment(suffix: type, entities: ["run": "1"])))
        }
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
        var alternatives = MappingRule(conditions: [MatchCondition(value: "MPRAGE1"), MatchCondition(value: "MPRAGE2")])
        try check(!workspace.series.contains { NativeRules.matches(alternatives, $0) }, "Legacy conditions combine with AND")
        alternatives.matchAnyCondition = true
        let anyConfig = ProtocolConfiguration(rules: [alternatives])
        let savedAny = try NativeConfiguration.load(JSONEncoder().encode(anyConfig)).config!
        try check(workspace.series.filter { NativeRules.matches(savedAny.rules[0], $0) }.count == 2, "OR survives native save and reload")
        let portable = try NativeDcm2BidsExport.make(anyConfig, workspace: ImportWorkspace())
        let reloaded = try NativeConfiguration.load(JSONEncoder().encode(portable)).config!
        try check(portable.descriptions.count == 1 && reloaded.rules[0].blockedReasons.isEmpty &&
                  workspace.series.filter { NativeRules.matches(reloaded.rules[0], $0) }.count == 2,
                  "Same-header alternatives export as a single dcm2bids any comparison and import again")
        alternatives.conditions[1] = MatchCondition(field: "Modality", value: "MR")
        try check(NativeRules.matches(alternatives, workspace.series[0]), "OR can span different header fields")
        try fails("External export must not silently turn a cross-header OR into AND") {
            _ = try NativeDcm2BidsExport.make(ProtocolConfiguration(rules: [alternatives]), workspace: workspace)
        }
        let oldProtocol = try NativeConfiguration.load(Data(#"{"schemaVersion":1,"rules":[]}"#.utf8)).config
        try check(oldProtocol?.matchBlipEchoes == true, "Older protocols default to matching corresponding echoes")
        let sharedProtocol = try NativeConfiguration.load(JSONEncoder().encode(ProtocolConfiguration(matchBlipEchoes: false))).config
        try check(sharedProtocol?.matchBlipEchoes == false, "The shared-estimate choice survives a configuration round trip")
        let dcmExport = try NativeDcm2BidsExport.make(recipeConfig, workspace: workspace)
        try check(dcmExport.descriptions.count == 4 && !dcmExport.case_sensitive, "Export includes positive reusable rules with the native case setting")
        try check(dcmExport.descriptions[0].sidecar_changes["IntendedFor"] == .array([.string(dcmExport.descriptions[2].id!)]) &&
                  dcmExport.descriptions[0].sidecar_changes["B0FieldIdentifier"] == dcmExport.descriptions[2].sidecar_changes["B0FieldSource"],
                  "Export links saved association source and target descriptions")
        try check(dcmExport.descriptions[0].id == nil && dcmExport.descriptions[0].sourceID == "mprage1" &&
                  dcmExport.descriptions[2].sourceID == nil, "IntendedFor writers retain readable config IDs and run after targets")
        let readableIDs = dcmExport.descriptions.compactMap { $0.id ?? $0.sourceID }
        try check(readableIDs.count == 4 && Set(readableIDs).count == 4 && readableIDs.contains("mprage1"),
                  "Each description has a unique readable ID derived from the rule label")
        var duplicateLabels = recipeConfig
        duplicateLabels.rules[0].name = "Résumé scan"
        duplicateLabels.rules[1].name = "RESUME scan"
        duplicateLabels.rules[2].name = "Resume scan 2"
        duplicateLabels.rules[3].sidecarOverrides = ["Example": .array([.string("resume_scan")])]
        let collisions = try NativeDcm2BidsExport.make(duplicateLabels, workspace: workspace)
        duplicateLabels.rules.reverse()
        let reorderedLabels = try NativeDcm2BidsExport.make(duplicateLabels, workspace: workspace)
        let names = Dictionary(uniqueKeysWithValues: collisions.descriptions.map { ($0.ruleID, ($0.id ?? $0.sourceID)!) })
        try check(names == Dictionary(uniqueKeysWithValues: reorderedLabels.descriptions.map { ($0.ruleID, ($0.id ?? $0.sourceID)!) }) &&
                  Set(names.values).count == 4 && !names.values.contains("resume_scan") && names.values.contains("resume_scan_2"),
                  "Normalized names stay unique and deterministic and cannot replace literal metadata")
        var timingRule = MappingRule(conditions: [MatchCondition(field: "EchoTime", value: "0.03")])
        timingRule.sidecarOverrides = ["B0FieldIdentifier": .string("old"), "IntendedFor": .string("old")]
        let timing = try NativeDcm2BidsExport.make(ProtocolConfiguration(rules: [timingRule]), workspace: ImportWorkspace())
        try check(timing.descriptions[0].criteria["EchoTime"] == .object(["btwe": .array([.number(0.00003), .number(0.00003)])]) &&
                  timing.descriptions[0].sidecar_changes.isEmpty,
                  "Exact sidecar timing comparisons preserve the decimal value and omit stale association overrides")
        let echoInput = Data(#"{"descriptions":[{"datatype":"func","suffix":"bold","echo":3,"custom_entities":["task-rest","acq-me","echo"],"criteria":{"SeriesDescription":"rest*","EchoNumber":4}}]}"#.utf8)
        let echoConfig = try NativeConfiguration.load(echoInput).config!
        let echoRow = try NativeDcm2BidsExport.make(echoConfig, workspace: ImportWorkspace()).descriptions[0]
        try check(echoRow.criteria["EchoNumber"] == .number(4) && echoRow.custom_entities == ["task-rest","acq-me","echo-4"],
                  "dcm2bids export resolves the fourth echo from its criterion")
        let external = try NativeDcm2BidsExport.make(echoConfig, workspace: ImportWorkspace())
        let externalData = try external.encoded()
        let readable = String(decoding: externalData, as: UTF8.self)
        let previousEncoding = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(external))
        let decoded = try JSONDecoder().decode(JSONValue.self, from: externalData)
        try check(readable.contains(ExternalCommand.dcm2bids.example) && !readable.contains(#"\/"#) && decoded == previousEncoding,
                  "The example command is directly copyable and literal path slashes preserve all JSON values")
        let roundTrip = try NativeConfiguration.load(externalData)
        try check(roundTrip.config?.rules[0].blockedReasons.isEmpty == true, "The embedded usage field is safe to reimport")
        let externalURL = root.appendingPathComponent("O'Brien protocol.dcm2bids.json")
        let scriptURL = externalURL.deletingPathExtension().appendingPathExtension("command.zsh")
        try ExternalCommand.dcm2bids.save(externalData, to: externalURL, companion: nil)
        try check(!fm.fileExists(atPath: scriptURL.path), "Saving just the configuration creates one file")
        try ExternalCommand.dcm2bids.save(externalData, to: externalURL, companion: .zsh)
        let shell = try String(contentsOf: scriptURL, encoding: .utf8)
        try check(shell.contains(#"'O'\''Brien protocol.dcm2bids.json'"#), "The optional script quotes the actual sibling filename")
        try Data("custom script".utf8).write(to: scriptURL)
        try fails("An edited companion must survive a second export") {
            try ExternalCommand.dcm2bids.save(Data(), to: externalURL, companion: .zsh)
        }
        let preservedConfig = try Data(contentsOf: externalURL)
        try check(preservedConfig == externalData, "A companion name conflict also preserves the configuration")
        try sessionCommand(root)
        var heudiWorkspace = workspace
        heudiWorkspace.autoAssociateBlips = false
        var quoted = recipeConfig
        quoted.name = "O'Brien's ''' protocol"
        let heuristic = try NativeHeuDiConvExport.make(quoted, workspace: heudiWorkspace)
        try check(heuristic.contains(ExternalCommand.heudiconv.example) && heuristic.contains(#"\u0027"#) &&
                  heuristic.contains(#""autoBlips" : false"#) && !heuristic.contains(workspace.outputDirectory),
                  "The standalone heuristic includes portable usage, escaped rule data and the selected blip setting")
        var volumeConfig = config
        volumeConfig.rules[0].minimumVolumes = 20
        try fails("Unsupported volume checks must be reported before writing a dcm2bids file") { _ = try NativeDcm2BidsExport.make(volumeConfig, workspace: workspace) }
        var blankSession = workspace
        blankSession.studies[0].session = ""
        _ = try NativeConversion.preflight(blankSession, config, NativeRules.assess(blankSession, config))
        try check(NativeConversion.studyLabelIssues(blankSession, records).isEmpty && !blankSession.studies[0].labelsEdited,
                  "Valid suggested labels and sessionless datasets can export immediately")
        blankSession.studies[0].participant = ""
        try check(!NativeConversion.studyLabelIssues(blankSession, records).isEmpty, "Empty participant blocks conversion")
        var duplicateStudy = workspace.studies[0]
        duplicateStudy.id += "-copy"
        blankSession = workspace
        blankSession.studies.append(duplicateStudy)
        blankSession.series[0].studyID = duplicateStudy.id
        try check(NativeConversion.studyLabelIssues(blankSession, records).count == 2, "Both duplicate study assignments are identified")
        let dcm2bids = Data(#"{"descriptions":[{"datatype":"anat","suffix":"T1w","criteria":{"SeriesDescription":"MPRAGE*","EchoTime":3}}]}"#.utf8)
        let migrated = try NativeConfiguration.load(dcm2bids)
        try check(migrated.config?.rules.first?.blockedReasons.isEmpty == false, "Unsupported sidecar criteria must remain disabled")
        try check(NativeConversion.converterFraction("Progress: 0.45") == 0.45 && NativeConversion.converterFraction("<filter-progress>0.8</filter-progress>") == 0.8, "Converter progress parsing")
        let preserved = try Data(contentsOf: occupied)
        try check(preserved == Data("preserve".utf8), "Existing file remains unchanged")
        let converter = NativeConverterLocation.resolve(override: ProcessInfo.processInfo.environment["BIDSWIZ_DCM2NIIX"] ?? "").path
        if fm.isExecutableFile(atPath: converter) {
            var bulk = try NativeImport.index(paths: [inputs.path], cache: root.appendingPathComponent("bulk-real").path,
                                              output: output.path, executable: converter, progress: NativeProgress { updates.append($0) })
            try check(bulk.series.allSatisfy { series in
                updates.contains { $0.stage == "Importing with dcm2niix" && $0.detail.contains("Writing series " + series.number + " · " + series.name) }
            }, "Real dcm2niix reports every synthetic series by number and description during conversion")
            for archive in archives {
                let cache = root.appendingPathComponent(UUID().uuidString)
                let imported = try NativeImport.index(paths: [archive.path], cache: cache.path,
                                                      output: output.path, executable: converter, progress: quiet)
                try check(imported.series.map(\.id) == bulk.series.map(\.id) &&
                          imported.series.map(\.volumeCount) == bulk.series.map(\.volumeCount),
                          "Real dcm2niix import from " + archive.lastPathComponent + " matches the folder")
                let remaining = try fm.contentsOfDirectory(atPath: cache.path)
                try check(remaining.count == 1, "Only the converted image cache survives archive import")
            }
            try check(bulk.series.count == 5 && bulk.studies.map(\.id) == workspace.studies.map(\.id), "Whole-folder dcm2niix import groups real outputs by study")
            try check(bulk.series.allSatisfy { $0.volumeCount == 1 && $0.headers["EchoTime"] == "3" && $0.headers["RepetitionTime"] == "2000" }, "Real NIfTI dimensions and rule timing units")
            try check(NativeRules.assess(bulk, config).map(\.status) == NativeRules.assess(workspace, config).map(\.status), "Converted sidecars match the expected rule assignments")
            let cached = try await NativeScanPreview.load(series: bulk.series[0])
            try check(cached.count == 3, "A converted MRI image has three center-plane previews")
            var broken = bulk
            broken.series[1].convertedImage = nil
            try fails("A missing cached image must require reimport") {
                _ = try NativeConversion.convert(workspace: broken, config: config, progress: quiet)
            }
            let afterFailure = try fm.subpathsOfDirectory(atPath: output.path)
            try check(!afterFailure.contains { $0.hasSuffix(".nii") || $0.hasSuffix(".nii.gz") }, "A later cache failure rolls back the whole export")
            bulk.outputDirectory = root.appendingPathComponent("bulk-real-output").path
            try fm.createDirectory(atPath: bulk.outputDirectory, withIntermediateDirectories: true)
            let bulkResult = try NativeConversion.convert(workspace: bulk, config: recipeConfig, progress: quiet)
            try check(bulkResult.files?.count == 4, "Real import exports four included images without rerunning dcm2niix")
            let bulkSource = bulkResult.assessments!.first { $0.ruleID == "1" }!
            let sourceSidecar = URL(fileURLWithPath: bulk.outputDirectory).appendingPathComponent(bulkSource.previewStem + ".json")
            let published = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: sourceSidecar))
            try check(published["IntendedFor"] != nil && published["StudyInstanceUID"] == nil, "Bulk export writes associations and retains anonymized metadata")
            let (_, version) = try NativeConversion.runConverter(converter, arguments: ["--version"], timeout: 10) { _ in }
            try check(version.contains("dcm2niiX") || version.contains("dcm2niix"), "Settings version query reads real dcm2niix output, including a nonzero version exit status")
            bulk.outputDirectory = output.path
            bulk.studies[0].participant = workspace.studies[0].participant
            let result = try NativeConversion.convert(workspace: bulk, config: recipeConfig, progress: NativeProgress { updates.append($0) })
            try check(result.files?.count == 4, "Actual dcm2niix conversion of repeated T1/T2 series")
            for name in result.files ?? [] {
                let nifti = output.appendingPathComponent(name)
                try check(fm.fileExists(atPath: nifti.path) && fm.fileExists(atPath: output.appendingPathComponent(String(name.dropLast(name.hasSuffix(".nii.gz") ? 7 : 4)) + ".json").path), "NIfTI and sidecar publication: " + name + " ; existing: " + ((try? fm.subpathsOfDirectory(atPath: output.path)) ?? []).joined(separator: ","))
            }
            let sourceRecord = result.assessments!.first { $0.id == bulk.series[0].id }!
            let targetRecord = result.assessments!.first { $0.id == bulk.series[2].id }!
            let sourceJSON = try JSONDecoder().decode([String:JSONValue].self, from: Data(contentsOf: output.appendingPathComponent(String(sourceRecord.preview.dropLast(7)) + ".json")))
            let targetJSON = try JSONDecoder().decode([String:JSONValue].self, from: Data(contentsOf: output.appendingPathComponent(String(targetRecord.preview.dropLast(7)) + ".json")))
            try check(sourceJSON["B0FieldIdentifier"] == targetJSON["B0FieldSource"], "Association identifiers agree")
            if case .array(let targets) = sourceJSON["IntendedFor"] {
                try check(targets.count == 1 && targets[0] == .string("bids::" + targetRecord.preview), "Association references use allocated run filenames")
            } else { throw Engine.engineError("Missing IntendedFor") }
            let later = NativeRules.assess(bulk,config)
            try check(later[0].preview.hasSuffix("run-04_T1w.nii.gz") && later[2].preview.hasSuffix("run-03_T2w.nii.gz"), "Subsequent imports advance beyond existing exports")
            try check(updates.contains { $0.stage == "Series converted" && $0.completed == 4 }, "Conversion progress completes")
        } else { print("SKIP: real conversion; set BIDSWIZ_DCM2NIIX to test it.") }
        print("Passed \(checks) native checks.")
    }

    static func archiveChecks(_ root: URL, inputs: URL) throws -> [URL] {
        let fm = FileManager.default, quiet = NativeProgress { _ in }
        func makeArchive(_ name: String, args: [String], paths: [String]) throws -> URL {
            let url = root.appendingPathComponent(name)
            let tar = Process()
            tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            tar.arguments = ["-cf", url.path, "--no-mac-metadata"] + args + ["-C", inputs.path] + paths
            try tar.run()
            tar.waitUntilExit()
            try check(tar.terminationStatus == 0, "Create fixture " + name)
            return url
        }
        let formats = [("inputs.zip", ["--format", "zip"]), ("inputs.tar", []), ("inputs.tgz", ["-z"])]
        let archives = try formats.map { try makeArchive($0.0, args: $0.1, paths: ["."]) }
        for archive in archives {
            let dest = root.appendingPathComponent(UUID().uuidString)
            var bytes: Int64 = 0, entries = 0
            try NativeArchive.extract(archive, into: dest, bytes: &bytes, entries: &entries, progress: quiet)
            var expectedBytes: Int64 = 0
            for n in 1...5 {
                for slice in 0..<8 {
                    let path = "series\(n)/\(slice).dcm"
                    let expected = try Data(contentsOf: inputs.appendingPathComponent(path))
                    let actual = try Data(contentsOf: dest.appendingPathComponent(path))
                    try check(actual == expected, "Archive preserves each DICOM byte for byte")
                    expectedBytes += Int64(expected.count)
                }
            }
            try check(bytes == expectedBytes && entries == 46, "Count directories, files and expanded bytes")
        }
        let alias = root.appendingPathComponent("inputs.tar.gz")
        try fm.linkItem(at: archives[2], to: alias)
        // Exercise escaped names and multiple reads from a single member at the exact budget.
        let named = inputs.appendingPathComponent("  café\t[1]\nscan.dcm")
        let payload = Data((0..<160_000).map { UInt8(truncatingIfNeeded: $0) })
        try payload.write(to: named)
        defer { try? fm.removeItem(at: named) }
        let namedArchive = try makeArchive("names.tar", args: [], paths: [named.lastPathComponent])
        let namedDest = root.appendingPathComponent(UUID().uuidString)
        var usedBytes = NativeArchive.byteLimit - Int64(payload.count), usedEntries = NativeArchive.entryLimit - 1
        try NativeArchive.extract(namedArchive, into: namedDest, bytes: &usedBytes, entries: &usedEntries, progress: quiet)
        let restored = try Data(contentsOf: namedDest.appendingPathComponent(named.lastPathComponent))
        try check(restored == payload && usedBytes == NativeArchive.byteLimit && usedEntries == NativeArchive.entryLimit,
                  "Escaped filenames, multi-chunk files, and limits at the inclusive boundary")
        let sample = root.appendingPathComponent("single.zip")
        let content = Data("scan".utf8)
        func reject(_ url: URL, usedBytes: Int64 = 0, usedEntries: Int = 0) throws {
            let dest = root.appendingPathComponent(UUID().uuidString)
            var bytes = usedBytes, entries = usedEntries
            try fails("Archive or limit must be rejected") {
                try NativeArchive.extract(url, into: dest, bytes: &bytes, entries: &entries, progress: quiet)
            }
            try check(!fm.fileExists(atPath: dest.path) && bytes == usedBytes && entries == usedEntries,
                      "A failed archive releases staging and preserves the selection's counters")
        }
        try zip("one.dcm", contents: content).write(to: sample)
        try reject(sample, usedBytes: NativeArchive.byteLimit - 3)
        try reject(sample, usedEntries: NativeArchive.entryLimit)
        for (name, mode) in [("../escape", UInt32(0o100600)), ("/absolute", 0o100600),
                             ("folder\\..\\escape", 0o100600), ("volume:name", 0o100600), ("link", 0o120777)] {
            try zip(name, contents: content, mode: mode).write(to: sample)
            try reject(sample)
        }
        var corrupt = zip("one.dcm", contents: content)
        corrupt[30 + "one.dcm".utf8.count] ^= 0xff
        try corrupt.write(to: sample)
        try reject(sample)
        let duplicate = try makeArchive("duplicate.tar", args: [], paths: ["series1/0.dcm", "series1/0.dcm"])
        try reject(duplicate)
        let metadata = inputs.appendingPathComponent("__MACOSX")
        try fm.createDirectory(at: metadata, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: metadata) }
        try content.write(to: metadata.appendingPathComponent("._hardlink"))
        try content.write(to: inputs.appendingPathComponent("hardlink"))
        let withMetadata = try makeArchive("metadata.zip", args: ["--format", "zip"], paths: ["hardlink", "__MACOSX/._hardlink"])
        try fm.removeItem(at: inputs.appendingPathComponent("hardlink"))
        try reject(withMetadata, usedEntries: NativeArchive.entryLimit - 1)
        try reject(withMetadata, usedBytes: NativeArchive.byteLimit - Int64(content.count))
        let linked = inputs.appendingPathComponent("hardlink")
        try fm.linkItem(at: inputs.appendingPathComponent("series1/0.dcm"), to: linked)
        defer { try? fm.removeItem(at: linked) }
        try reject(makeArchive("hardlink.tgz", args: ["-z"], paths: ["series1/0.dcm", "hardlink"]))
        let fifo = inputs.appendingPathComponent("fifo")
        guard mkfifo(fifo.path, 0o600) == 0 else { throw Engine.engineError("Cannot create test FIFO") }
        defer { try? fm.removeItem(at: fifo) }
        try reject(makeArchive("fifo.tar", args: [], paths: ["fifo"]))
        return archives + [alias]
    }

    static func exportStagingCleanup(_ root: URL) throws {
        let fm = FileManager.default
        let cache = root.appendingPathComponent(UUID().uuidString)
        let output = root.appendingPathComponent("removable-output")
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        let image = cache.appendingPathComponent("review.nii")
        try Data([1]).write(to: image)
        let stage = try NativeTemporaryFiles.createStage(in: output, cache: cache)
        let receipt = cache.appendingPathComponent(stage.lastPathComponent)
        let published = output.appendingPathComponent("published.nii")
        try Data([2]).write(to: published)
        let offline = root.appendingPathComponent("offline")
        try fm.moveItem(at: output, to: offline)
        NativeTemporaryFiles.releaseImport(cache)
        try check(!fm.fileExists(atPath: image.path) && fm.fileExists(atPath: receipt.path),
                  "An offline export keeps only its cleanup receipt")
        try fm.moveItem(at: offline, to: output)
        let foreign = output.appendingPathComponent(NativeTemporaryFiles.stagePrefix + UUID().uuidString)
        try fm.createDirectory(at: foreign, withIntermediateDirectories: false)
        try Data(output.path.utf8).write(to: cache.appendingPathComponent(foreign.lastPathComponent))
        NativeTemporaryFiles.releaseImport(cache)
        try check(!fm.fileExists(atPath: stage.path) && !fm.fileExists(atPath: cache.path) &&
                  fm.fileExists(atPath: published.path) && fm.fileExists(atPath: foreign.path),
                  "Reconnected export cleanup removes only the recorded, owned staging directory")
    }

    static func sessionCommand(_ root: URL) throws {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: "/usr/bin/python3") else { return }
        let directory = root.appendingPathComponent("runner with spaces")
        let scratch = directory.appendingPathComponent("temporary configs")
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        let stub = directory.appendingPathComponent("dcm2bids")
        try """
        #!/bin/sh
        while [ "$#" -gt 0 ]; do
          case "$1" in
            -s) [ "$2" = "$EXPECTED_SESSION" ] || exit 2 ;;
            -c) /bin/cp "$2" "$CAPTURE" || exit 3 ;;
          esac
          shift 2
        done
        exit "$CONVERTER_STATUS"
        """.write(to: stub, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let source = Data(#"{"descriptions":[{"sidecar_changes":{"B0FieldIdentifier":"first","B0FieldSource":["first","second"],"IntendedFor":["bold"]}}]}"#.utf8)
        let config = directory.appendingPathComponent("O'Brien.json")
        let capture = directory.appendingPathComponent("captured.json")
        for language in [ExternalCommand.ScriptLanguage.python, .zsh] {
            try ExternalCommand.dcm2bids.save(source, to: config, companion: language)
            for (argument, label, status) in [("", "", 0), ("01", "01", 0), ("ses-02", "02", 7)] {
                let runner = Process()
                let script = directory.appendingPathComponent("O'Brien.command." + language.rawValue)
                runner.executableURL = language == .python ? script : URL(fileURLWithPath: "/bin/zsh")
                runner.arguments = (language == .python ? [] : [script.path]) + ["inputs", "001", "outputs"] + (argument.isEmpty ? [] : [argument])
                runner.environment = ["PATH": directory.path + ":/usr/bin:/bin", "TMPDIR": scratch.path,
                                      "EXPECTED_SESSION": label, "CONVERTER_STATUS": String(status), "CAPTURE": capture.path]
                try runner.run()
                runner.waitUntilExit()
                try check(runner.terminationStatus == Int32(status), "The companion propagates the converter's exit status")
                let captured = try JSONDecoder().decode([String: [[String: [String: JSONValue]]]].self, from: Data(contentsOf: capture))
                let changes = captured["descriptions"]?.first?["sidecar_changes"]
                let suffix = label.isEmpty ? "" : "_ses-" + label
                try check(changes?["B0FieldIdentifier"] == .string("first" + suffix) &&
                          changes?["B0FieldSource"] == .array([.string("first" + suffix), .string("second" + suffix)]) &&
                          changes?["IntendedFor"] == .array([.string("bold")]), "Only correction identifiers receive the session suffix")
                let remaining = try fm.contentsOfDirectory(atPath: scratch.path)
                let original = try Data(contentsOf: config)
                try check(remaining.isEmpty && original == source, "The reusable config survives and temporary configs are removed")
            }
        }
        let heuristic = directory.appendingPathComponent("HeuDiConv protocol.py")
        try ExternalCommand.heudiconv.save(Data(), to: heuristic, companion: .python)
        let heudi = directory.appendingPathComponent("heudiconv")
        try """
        #!/usr/bin/env python3
        import json, os, sys
        with open(os.environ["CAPTURE"], "w") as output:
            json.dump(sys.argv[1:], output)
        """.write(to: heudi, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: heudi.path)
        let runner = Process()
        runner.executableURL = directory.appendingPathComponent("HeuDiConv protocol.heudiconv.command.py")
        runner.arguments = ["input folder", "001", "output folder", "ses-02"]
        runner.environment = ["PATH": directory.path + ":/usr/bin:/bin", "CAPTURE": capture.path]
        try runner.run()
        runner.waitUntilExit()
        let arguments = try JSONDecoder().decode([String].self, from: Data(contentsOf: capture))
        try check(runner.terminationStatus == 0 && arguments.count == 15 &&
            arguments.prefix(5) == ["--files", "input folder", "-s", "001", "-f"] &&
            URL(fileURLWithPath: arguments[5]).resolvingSymlinksInPath() == heuristic.resolvingSymlinksInPath() &&
            arguments.dropFirst(6) == ["-c", "dcm2niix", "-b", "notop", "--minmeta", "-o", "output folder", "-ss", "02"],
            "Executable Python launcher locates its sibling heuristic and preserves paths with spaces")
    }

    static func nifti(_ dimensions: [UInt32], bigEndian: Bool) -> Data {
        func field(_ value: UInt32, _ size: Int) -> Data {
            let data = bytes(value, size)
            return bigEndian ? Data(data.reversed()) : data
        }
        var data = Data(repeating: 0, count: 352)
        data.replaceSubrange(0..<4, with: field(348, 4))
        for (i, value) in ([UInt32(dimensions.count)] + dimensions).enumerated() {
            let offset = 40 + 2 * i
            data.replaceSubrange(offset..<offset + 2, with: field(value, 2))
        }
        data.replaceSubrange(344..<348, with: [110, 43, 49, 0])
        return data
    }

    static func bulkImport(_ root: URL) async throws {
        let fm = FileManager.default
        let fixtures = root.appendingPathComponent("converter fixtures")
        let output = root.appendingPathComponent("bulk dataset")
        for directory in [fixtures, output] { try fm.createDirectory(at: directory, withIntermediateDirectories: true) }
        // Asymmetric scalar data makes transposed or off-center planes visible in the test.
        for big in [false, true] {
            var image = nifti([3, 4, 5, 8], bigEndian: big)
            func put(_ offset: Int, _ value: UInt32, _ count: Int) {
                let field = bytes(value, count)
                image.replaceSubrange(offset..<offset + count, with: big ? Data(field.reversed()) : field)
            }
            put(70, 4, 2); put(72, 16, 2)
            put(80, Float(2).bitPattern, 4); put(84, Float(3).bitPattern, 4); put(88, Float(4).bitPattern, 4)
            put(108, Float(352).bitPattern, 4); put(112, Float(-2).bitPattern, 4)
            for voxel in 0..<60 {
                let field = bytes(UInt32(voxel), 2)
                image.append(big ? Data(field.reversed()) : field)
            }
            let path = root.appendingPathComponent(big ? "preview.nii" : "preview.nii.gz")
            if big { try image.write(to: path) }
            else {
                let file = gzopen(path.path, "wb")!
                _ = image.withUnsafeBytes { gzwrite(file, $0.baseAddress, UInt32($0.count)) }
                gzclose(file)
            }
            let slices = try NativeScanPreview.slices(at: path)
            try check(slices.map(\.width) == [4,3,3] && slices.map(\.height) == [5,5,4] &&
                      slices[0].aspect == 0.6, "Native XYZ center planes retain physical aspect for both encodings")
            // (1,2,2) appears in all three planes. Negative scaling reverses the stored intensity order.
            try check(slices[0].pixels[10] == slices[1].pixels[7] && slices[1].pixels[7] == slices[2].pixels[4] &&
                      slices[2].pixels[0] > slices[2].pixels[1], "All three planes meet at the same scaled voxel")
            try image.prefix(355).write(to: path)
            try fails("Truncated preview data must be reported") { _ = try NativeScanPreview.slices(at: path) }
        }
        let stem = "1.2.3_4.5.6_image"
        let diffusion = fixtures.appendingPathComponent(stem + ".nii")
        let header = nifti([8, 8, 2, 37], bigEndian: true)
        try header.write(to: diffusion)
        let json = #"{"Modality":"MR","SeriesNumber":1,"SeriesDescription":"DTI","EchoTime":0.0305,"ImageType":["ORIGINAL","PRIMARY"]}"#
        try Data(json.utf8).write(to: fixtures.appendingPathComponent(stem + ".json"))
        for ext in [".bval", ".bvec"] {
            try Data(ext.utf8).write(to: fixtures.appendingPathComponent(stem + ext))
        }
        // Split output from the same series, and a second study with the same series number.
        for other in [stem + "_e2", "1.2.4_4.5.7_image"] {
            let image = fixtures.appendingPathComponent(other + ".nii.gz")
            let gz = gzopen(image.path, "wb")!
            let data = nifti([2, 2, 2], bigEndian: false)
            _ = data.withUnsafeBytes { gzwrite(gz, $0.baseAddress, UInt32($0.count)) }
            gzclose(gz)
            try Data(json.utf8).write(to: fixtures.appendingPathComponent(other + ".json"))
        }
        let archive = root.appendingPathComponent("bulk.zip")
        try zip("input.dcm", contents: fixture()).write(to: archive)
        let fake = root.appendingPathComponent("bulk-converter")
        let inputArgument = root.appendingPathComponent("converter-input-path")
        let script = """
        #!/bin/sh
        while [ "$1" != "-o" ]; do shift; done
        echo "$3" > '\(inputArgument.path)'
        echo 'Found 3 DICOM file(s)'
        echo 'Progress: 0.5'
        echo "Convert 2 DICOM as $2/not-yet-written (8x8x2x37)"
        cp '\(fixtures.path)'/* "$2/"
        echo "Convert 1 DICOM as $2/\(stem) (8x8x2x37)"
        printf '<filter-progress>1</filter-progress>'
        """
        try script.write(to: fake, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let request = try Engine.request("index", values: ["paths": [archive.path], "outputDirectory": output.path,
            "cacheDirectory": root.appendingPathComponent("bulk-cache").path, "dcm2niixPath": fake.path])
        let dicoms = root.appendingPathComponent("original scans")
        let nested = dicoms.appendingPathComponent("series")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        let scan = nested.appendingPathComponent("slice.dcm")
        try fixture().write(to: scan)
        func converterInput(for paths: [String]) throws -> URL {
            _ = try NativeImport.index(paths: paths, cache: root.appendingPathComponent(UUID().uuidString).path,
                                       output: output.path, executable: fake.path, progress: NativeProgress { _ in })
            let path = try String(contentsOf: inputArgument, encoding: .utf8).trimmingCharacters(in: .newlines)
            return URL(fileURLWithPath: path).resolvingSymlinksInPath()
        }
        let direct = try converterInput(for: [dicoms.path])
        try check(direct == dicoms.resolvingSymlinksInPath(), "A single folder is passed to the converter in place")
        let deep = dicoms.appendingPathComponent("1/2/3/4/5/6/7/8/9/10")
        try fm.createDirectory(at: deep, withIntermediateDirectories: true)
        try fixture().write(to: deep.appendingPathComponent("deep.dcm"))
        let staged = try converterInput(for: [dicoms.path])
        try check(staged != direct && !fm.fileExists(atPath: staged.path), "Deeper inputs use a temporary selection and release it")
        var importUpdates: [JobProgress] = []
        var workspace = try Engine.run(request) { importUpdates.append($0) }.workspace!
        try check(importUpdates.contains { $0.detail == "Found 3 DICOM files · Identifying series…" } &&
                  importUpdates.contains { $0.detail == "Writing NIfTI · 2 DICOM files · 8 × 8 × 2 × 37" && $0.converterFraction == 0.5 },
                  "Converter discovery and dimensions provide meaningful status before a sidecar is readable")
        try check(importUpdates.contains { $0.detail == "Writing series 1 · DTI · 1 DICOM file" && $0.converterFraction == 1 },
                  "Percentage updates retain the latest series detail, including the final unterminated progress line")
        try check(workspace.studies.count == 2 && workspace.series.map(\.volumeCount) == [37, 1, 1], "Default import preserves split outputs and groups studies independently")
        try check(workspace.series[0].headers["ImageType"] == "ORIGINAL\\PRIMARY" && workspace.series[0].headers["EchoTime"] == "30.5", "Converted rule fields retain DICOM units and multivalue spelling")
        for index in workspace.series.indices where workspace.series[index].id != stem { workspace.series[index].decision = "exclude" }
        var config = ProtocolConfiguration()
        config.rules = [MappingRule(conditions: [MatchCondition(value: "DTI")], output: BIDSAssignment(datatype: "dwi", suffix: "dwi"), minimumVolumes: 38)]
        try check(NativeRules.assess(workspace, config)[0].status == "Needs review", "NIfTI time dimension enforces the rule minimum")
        config.rules[0].minimumVolumes = 37
        workspace.bidsVersion = "1.10.0"
        let result = try NativeConversion.convert(workspace: workspace, config: config, progress: NativeProgress { _ in })
        let record = result.assessments!.first!
        try check(result.files == [record.preview] && record.preview.hasSuffix(".nii"), "Only the included cached image is published, without a converter")
        let table = output.appendingPathComponent("participants.tsv")
        let activeStudy = workspace.studies.firstIndex { $0.id == workspace.series[0].studyID }!
        let subject = "sub-" + workspace.studies[activeStudy].participant
        let initialTable = try Data(contentsOf: table)
        try check(initialTable == Data("participant_id\n\(subject)\n".utf8), "First export writes only subjects with included scans")
        let customTable = Data("participant_id\tgroup\tnote\r\n\(subject)\tcontrol\t\"two\tcolumns in one cell\"".utf8)
        try customTable.write(to: table)
        var followUp = workspace
        followUp.studies[activeStudy].session = "02"
        _ = try NativeConversion.convert(workspace: followUp, config: config, progress: NativeProgress { _ in })
        let secondSession = try Data(contentsOf: table)
        try check(secondSession == customTable, "A second session preserves every original byte of the participant table")
        followUp.studies[activeStudy].participant = "new"
        _ = try NativeConversion.convert(workspace: followUp, config: config, progress: NativeProgress { _ in })
        let addedSubject = try Data(contentsOf: table)
        try check(addedSubject == customTable + Data("\r\nsub-new\tn/a\tn/a\r\n".utf8),
                  "A new participant appends a row using existing column order and line endings")
        try fm.removeItem(at: table)
        followUp.studies[activeStudy].participant = "third"
        _ = try NativeConversion.convert(workspace: followUp, config: config, progress: NativeProgress { _ in })
        let migrated = try String(contentsOf: table, encoding: .utf8)
        try check(Set(migrated.split(separator: "\n").map(String.init)) == ["participant_id", subject, "sub-new", "sub-third"],
                  "Creating the table in an older dataset includes its existing subject folders")
        let malformed = Data("group\tage\ncontrol\t30\n".utf8)
        try malformed.write(to: table)
        followUp.studies[activeStudy].participant = "fourth"
        try fails("An unreadable participant layout must stop publication") {
            _ = try NativeConversion.convert(workspace: followUp, config: config, progress: NativeProgress { _ in })
        }
        let afterFailure = try Data(contentsOf: table)
        try check(afterFailure == malformed && !fm.fileExists(atPath: output.appendingPathComponent("sub-fourth").path),
                  "Failed table validation preserves user data and publishes no scans")
        let concurrentOutput = root.appendingPathComponent("simultaneous exports")
        try fm.createDirectory(at: concurrentOutput, withIntermediateDirectories: false)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for subject in ["alpha", "beta"] {
                var run = workspace
                run.outputDirectory = concurrentOutput.path
                run.studies[activeStudy].participant = subject
                group.addTask { [run, config] in
                    _ = try NativeConversion.convert(workspace: run, config: config, progress: NativeProgress { _ in })
                }
            }
            try await group.waitForAll()
        }
        let simultaneous = try String(contentsOf: concurrentOutput.appendingPathComponent("participants.tsv"), encoding: .utf8)
        try check(simultaneous.split(separator: "\n").sorted() == ["participant_id", "sub-alpha", "sub-beta"],
                  "Simultaneous exports to a fresh dataset preserve both subject rows")
        let description = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: output.appendingPathComponent("dataset_description.json")))
        try check(description["BIDSVersion"] == "1.10.0", "Export declares the selected schema version")
        var mismatched = workspace
        mismatched.bidsVersion = "1.11.2"
        try fails("Refuse to mix schema versions in an existing dataset") {
            _ = try NativeConversion.preflight(mismatched, config, NativeRules.assess(mismatched, config))
        }
        let epi = BIDSAssignment(datatype: "fmap", suffix: "epi", entities: ["dir": "PA", "rec": "test"])
        try check(NativeRules.problems(epi, schema: workspace.filenameSchema).contains { $0.target == "rec" } &&
                  NativeRules.problems(epi, schema: mismatched.filenameSchema).isEmpty, "Filename checks use the selected version’s EPI entity table")
        let saved = try Data(contentsOf: output.appendingPathComponent(record.preview))
        try check(saved == header, "Published image is the reviewed NIfTI")
        for ext in [".bval", ".bvec"] {
            let gradient = try Data(contentsOf: output.appendingPathComponent(record.previewStem + ext))
            try check(gradient == Data(ext.utf8), "Matching gradient is retained")
        }
        let savedMeta = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: output.appendingPathComponent(record.previewStem + ".json")))
        try check(savedMeta["EchoTime"] == .number(0.0305), "Published sidecar preserves seconds")
        let invalid = root.appendingPathComponent("invalid.nii")
        for data in [header.prefix(20), nifti([1, 1, 1, 0], bigEndian: true)] {
            try data.write(to: invalid)
            try fails("Invalid NIfTI must fail import") { _ = try NativeNIfTIHeader.volumeCount(at: invalid) }
        }
    }

    static func reviewEchoFamilies(_ root: URL) throws {
        let fm = FileManager.default
        var workspace = testWorkspace()
        workspace.series = (1...2).map { echo in
            var row = testSeries(1, "rest BOLD")
            row.sourceSeriesID = row.id
            row.id += "-echo-\(echo)"
            row.headers["EchoNumbers"] = String(echo)
            row.headers["EchoTime"] = String(echo * 10)
            row.multiEchoIndex = echo
            return row
        }
        var rows = workspace.series
        rows[1].decision = "exclude"
        for original in workspace.series {
            var copy = original
            copy.id += "-repeat"
            copy.sourceSeriesID = "repeat"
            copy.number = "2"
            rows.append(copy)
        }
        workspace.series = rows
        let defaultPlan = NativeRules.assess(workspace, ProtocolConfiguration())
        try check(defaultPlan.map(\.status) == ["Included", "Excluded", "Included", "Included"], "Complete default assignments respect exclusions")
        try check(defaultPlan[0].preview.contains("run-01_echo-1") && defaultPlan[3].preview.contains("run-02_echo-2"), "A missing echo cannot shift another acquisition's run number")

        let rule = MappingRule(conditions: [MatchCondition(value: "rest BOLD")],
                               output: BIDSAssignment(datatype: "func", suffix: "bold", entities: ["echo": "*", "task": "*", "rec": "*"]))
        let configured = NativeRules.assess(workspace, ProtocolConfiguration(rules: [rule]))
        try check(configured.allSatisfy { $0.ruleID == rule.id && !$0.preview.contains("*") && $0.output?.entities["rec"] == nil },
                  "One wildcard rule covers the family and omits absent optional entities")
        var sources = Array(rows.prefix(2))
        for i in sources.indices {
            sources[i].id += "-blip"
            sources[i].sourceSeriesID = "reverse"
            sources[i].name = "rest BOLD rev blip"
            sources[i].headers["SeriesDescription"] = sources[i].name
            sources[i].headers["PhaseEncodingDirection"] = "j-"
            sources[i].decision = "rule"
            sources[i].suggestion = NativeRules.guess(sources[i])
        }
        for i in workspace.series.indices { workspace.series[i].headers["PhaseEncodingDirection"] = "j" }
        workspace.series += sources
        let records = NativeRules.assess(workspace, ProtocolConfiguration())
        let schema = workspace.filenameSchema!
        let reason = schema.reasons(record: records[0], series: workspace.series[0], rule: nil)
        try check(reason.map(\.token).contains("echo-1") && reason.map(\.token).contains("Omitted part-mag"),
                  "Filename explanation covers the actual echo and omitted magnitude label")
        let blipReasons = schema.reasons(record: records.last!, series: workspace.series.last!, rule: nil)
        try check(blipReasons.contains { $0.token == "acq-echo2" && $0.detail.contains("echo 2") },
                  "Filename explanation follows the emitted EPI acquisition label")
        let wildcardExport = try NativeDcm2BidsExport.make(ProtocolConfiguration(rules: [rule]), workspace: workspace)
        try check(wildcardExport.descriptions.count == 2 && wildcardExport.descriptions.allSatisfy {
            guard case .number(let echo) = $0.criteria["EchoNumber"] else { return false }
            return Set($0.criteria.keys) == ["SeriesDescription", "EchoNumber"] &&
                $0.custom_entities == ["task-rest", "echo-" + String(Int(echo))]
        }, "A wildcard rule exports separate reusable echo descriptions without per-import run numbers")
        let blipRule = MappingRule(name: "Rest Blip (e1)", exportIDLabel: "Original blip",
                                   conditions: [MatchCondition(value: "rest BOLD rev blip")],
                                   output: BIDSAssignment(datatype: "fmap", suffix: "epi", entities: ["echo": "*", "dir": "*"]))
        let protocolWithBlips = ProtocolConfiguration(rules: [rule, blipRule])
        var linkedWorkspace = workspace
        linkedWorkspace.series[1].decision = "rule"
        let blipExport = try NativeDcm2BidsExport.make(protocolWithBlips, workspace: linkedWorkspace)
        if FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") {
            let heuristic = try NativeHeuDiConvExport.make(protocolWithBlips, workspace: linkedWorkspace)
            let path = root.appendingPathComponent("echo heuristic.py")
            try heuristic.write(to: path, atomically: true, encoding: .utf8)
            let test = Process()
            test.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            test.arguments = ["tests/HeuristicEchoTests.py", path.path]
            try test.run()
            test.waitUntilExit()
            try check(test.terminationStatus == 0, "Generated heuristic matches just the rule fields and links new echoes and incomplete repeats")
        }
        let targetDescriptions = blipExport.descriptions.filter { $0.datatype == "func" }
        let blipDescriptions = blipExport.descriptions.filter { $0.datatype == "fmap" }
        var oneBlip = linkedWorkspace
        oneBlip.series = [sources[0]]
        oneBlip.series[0].headers.removeValue(forKey: "EchoNumbers")
        oneBlip.series[0].multiEchoIndex = nil
        var wildcardBlip = blipRule
        wildcardBlip.conditions = [MatchCondition(operation: "glob", value: "*rev blip")]
        wildcardBlip.output.entities["dir"] = "blip"
        let simple = try NativeDcm2BidsExport.make(ProtocolConfiguration(rules: [wildcardBlip]), workspace: oneBlip)
        try check(simple.descriptions.count == 1 && simple.descriptions[0].criteria == ["SeriesDescription": .string("*rev blip")] &&
                  simple.descriptions[0].custom_entities == ["dir-blip"],
                  "A resolved single-echo blip preserves the selected glob without incidental metadata or an empty echo criterion")
        var oneNumbered = oneBlip
        oneNumbered.series[0].multiEchoIndex = 2
        oneNumbered.series[0].headers["EchoNumbers"] = "2"
        let numbered = try NativeDcm2BidsExport.make(ProtocolConfiguration(rules: [wildcardBlip]), workspace: oneNumbered)
        try check(numbered.descriptions[0].criteria["EchoNumber"] == .number(2),
                  "One observed numbered echo cannot capture and mislabel every echo on a later visit")
        wildcardBlip.conditions.append(MatchCondition(field: "ProtocolName", value: "SHARED_STUDY_PROTOCOL"))
        let explicitProtocol = try NativeDcm2BidsExport.make(ProtocolConfiguration(rules: [wildcardBlip]), workspace: oneBlip)
        try check(explicitProtocol.descriptions[0].criteria["ProtocolName"] == .string("SHARED_STUDY_PROTOCOL"),
                  "An explicitly selected protocol remains part of the exported rule")
        var timed = linkedWorkspace
        for i in timed.series.indices {
            timed.series[i].echoNumberFromFilename = true
            timed.series[i].headers["EchoTime"] = String((timed.series[i].multiEchoIndex ?? 1) * 10)
        }
        let timedExport = try NativeDcm2BidsExport.make(protocolWithBlips, workspace: timed)
        try check(timedExport.descriptions.count == 4 && timedExport.descriptions.allSatisfy {
            Set($0.criteria.keys) == ["SeriesDescription", "EchoTime"]
        }, "Echoes inferred from filenames use sidecar echo times for portable matching")
        var renamed = linkedWorkspace
        for i in renamed.series.indices where renamed.series[i].sourceSeriesID == "reverse" {
            renamed.series[i].filenameLabels = ["dir": "blip"]
        }
        let renamedPlan = NativeRules.assess(renamed, protocolWithBlips)
        let renamedBlips = renamedPlan.suffix(2)
        try check(renamedBlips.allSatisfy { $0.preview.contains("_dir-blip_epi.") && $0.ruleID == blipRule.id } &&
                  Set(renamedBlips.compactMap { $0.output?.entities["echo"] }) == ["1", "2"],
                  "Editing the direction renames both fieldmaps and preserves their echo identities and matched rule")
        let info = schema.reasons(record: renamedPlan.last!, series: renamed.series.last!, rule: blipRule)
        try check(info.contains { $0.token == "dir-blip" && $0.detail.contains("Review") && $0.detail.contains("j-") },
                  "Filename info explains the edited label and the acquired direction")
        let renamedExport = try NativeDcm2BidsExport.make(protocolWithBlips, workspace: renamed)
        try check(renamedExport.descriptions.map(\.custom_entities) == blipExport.descriptions.map(\.custom_entities),
                  "One-time filename edits do not alter exported reusable rules")
        var missingEcho = linkedWorkspace
        missingEcho.series.removeAll { $0.sourceSeriesID == "repeat" && $0.multiEchoIndex == 2 }
        try fails("dcm2bids must report incomplete repeated echo sets before filename-based run numbering shifts them") {
            _ = try NativeDcm2BidsExport.make(protocolWithBlips, workspace: missingEcho)
        }
        let byEcho = Dictionary(uniqueKeysWithValues: targetDescriptions.map { ($0.echo!, $0) })
        try check(byEcho.count == 2 && blipDescriptions.count == 2 &&
                  blipDescriptions.allSatisfy { source in
                      guard let echo = source.echo, let target = byEcho[echo], let id = target.id else { return false }
                      return source.sidecar_changes["IntendedFor"] == .array([.string(id)]) &&
                          source.sidecar_changes["B0FieldIdentifier"] == target.sidecar_changes["B0FieldSource"]
                  } && blipDescriptions[0].sidecar_changes["B0FieldIdentifier"] != blipDescriptions[1].sidecar_changes["B0FieldIdentifier"],
                  "Automatic reverse echoes carry distinct estimates and reference only matching targets")
        try check(blipDescriptions.allSatisfy { row in
            guard let echo = row.echo else { return false }
            return row.sidecar_changes["B0FieldIdentifier"] == .array([.string("rest_blip_echo" + echo)]) &&
                row.sourceID == "original_blip_echo" + echo
        }, "Per-echo estimates use the current fieldmap rule name after a rename")
        var sharedEstimate = protocolWithBlips
        sharedEstimate.matchBlipEchoes = false
        let sharedExport = try NativeDcm2BidsExport.make(sharedEstimate, workspace: linkedWorkspace)
        try check(sharedExport.descriptions.allSatisfy { row in
            row.sidecar_changes[row.datatype == "fmap" ? "B0FieldIdentifier" : "B0FieldSource"] == .array([.string("rest_blip")])
        }, "A correction shared by several echoes has one fieldmap rule identifier on both sides")
        var colliding = protocolWithBlips
        colliding.rules[0].name = "Rest Blip"
        let collision = try NativeDcm2BidsExport.make(colliding, workspace: linkedWorkspace)
        try check(collision.descriptions.allSatisfy { row in
            guard let echo = row.echo else { return false }
            let base = "rest_blip_echo" + echo
            let key = row.datatype == "fmap" ? "B0FieldIdentifier" : "B0FieldSource"
            return row.sidecar_changes[key] == .array([.string(base + "_2")]) &&
                (row.datatype == "fmap" || row.id == base)
        }, "Fieldmap names that match a standard description ID stay literal in dcm2bids")
        linkedWorkspace.dismissedAutomaticAssociationIDs = ["auto/reverse/echo-2"]
        let dismissed = try NativeDcm2BidsExport.make(protocolWithBlips, workspace: linkedWorkspace)
        try check(dismissed.descriptions.filter { $0.echo == "2" }.allSatisfy { $0.id != nil && $0.sidecar_changes["IntendedFor"] == nil } &&
                  dismissed.descriptions.contains { $0.echo == "1" && $0.sidecar_changes["IntendedFor"] != nil },
                  "Dismissing one automatic echo preserves the other pairs")
        linkedWorkspace.dismissedAutomaticAssociationIDs = nil
        linkedWorkspace.autoAssociateBlips = false
        let disabled = try NativeDcm2BidsExport.make(protocolWithBlips, workspace: linkedWorkspace)
        try check(disabled.descriptions.allSatisfy { $0.sidecar_changes["B0FieldSource"] == nil && $0.sidecar_changes["B0FieldIdentifier"] == nil },
                  "Turning off automatic blips omits their B0 metadata")
        try fails("Indistinguishable linked and unlinked repeats cannot receive a common target description") {
            _ = try NativeDcm2BidsExport.make(protocolWithBlips, workspace: workspace)
        }
        let perEcho = try NativeConversion.resolvedAssociations(workspace, ProtocolConfiguration(), records)
        try check(perEcho.count == 2 && perEcho.map { $0.targetIDs.count }.sorted() == [1, 2], "Per-echo estimates handle repeated runs with a missing echo")
        let groups = try NativeConversion.resolvedAssociations(workspace, ProtocolConfiguration(matchBlipEchoes: false), records)
        try check(groups.count == 1 && groups[0].sourceIDs.count == 2 && groups[0].targetIDs.count == 3, "Auto-associate one reverse family with all eligible target echoes")
        try check(records.prefix(4).allSatisfy { !$0.preview.contains("_dir-") && !$0.preview.contains("_part-") } &&
                  records.suffix(2).allSatisfy { $0.preview.contains("_dir-jneg_epi.") && !$0.preview.contains("_part-") },
                  "Magnitude BOLD omits direction and component while EPI fieldmaps retain direction")

        var variants = workspace
        variants.series = [rows[0], rows[2]]
        for i in variants.series.indices {
            variants.series[i].multiEchoIndex = nil
            variants.series[i].headers["PhaseEncodingDirection"] = i == 0 ? "j" : "j-"
        }
        let directional = NativeRules.assess(variants, ProtocolConfiguration())
        try check(directional[0].preview.contains("_dir-j_bold.") && directional[1].preview.contains("_dir-jneg_bold."),
                  "Opposite directions distinguish otherwise identical BOLD acquisitions")
        variants.series[1].headers["PhaseEncodingDirection"] = "j"
        variants.series[1].headers["ComplexImageComponent"] = "PHASE"
        let paired = NativeRules.assess(variants, ProtocolConfiguration())
        try check(paired[0].preview.contains("_part-mag_bold.") && paired[1].preview.contains("_part-phase_bold.") &&
                  paired.allSatisfy { !$0.preview.contains("_dir-") }, "Both members of a complex pair are labeled")
        variants.series[1].decision = "exclude"
        try check(NativeRules.assess(variants, ProtocolConfiguration())[0].preview.hasSuffix("_task-rest_bold.nii.gz"),
                  "An excluded phase image does not lengthen the included magnitude name")
        variants.series[0].override = BIDSAssignment(datatype: "func", suffix: "bold",
                                                      entities: ["task": "rest", "acq": "fast", "part": "*", "dir": "AP"])
        try check(NativeRules.assess(variants, ProtocolConfiguration())[0].preview.contains("_acq-fast_dir-AP_part-mag_bold."),
                  "An explicit label or wildcard requests the entity even on a single scan")
        let dir = root.appendingPathComponent("echo-output")
        workspace.outputDirectory = dir.path
        let previous = records.last!.preview.replacingOccurrences(of: "acq-echo2", with: "acq-echo8").replacingOccurrences(of: "_epi.", with: "_run-01_epi.")
        let occupied = dir.appendingPathComponent(previous)
        try fm.createDirectory(at: occupied.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: occupied)
        let later = NativeRules.assess(workspace, ProtocolConfiguration())
        try check(later.suffix(2).allSatisfy { $0.preview.contains("_run-02_") && !$0.preview.contains("_echo-") }, "Existing fieldmap echoes reserve the run for the whole blip family")
        var secondSource = sources[0]
        secondSource.id += "-ambiguous"
        secondSource.sourceSeriesID = "another-reverse"
        workspace.series.append(secondSource)
        let ambiguous = NativeRules.assess(workspace, ProtocolConfiguration())
        let unresolved = try NativeConversion.resolvedAssociations(workspace, ProtocolConfiguration(), ambiguous)
        try check(unresolved.count == 1 && unresolved[0].sourceIDs == [sources[1].id],
                  "Ambiguity in echo one leaves only the unambiguous echo two association")
        let shared = try NativeConversion.resolvedAssociations(workspace, ProtocolConfiguration(matchBlipEchoes: false), ambiguous)
        try check(shared.isEmpty, "Two eligible reverse acquisitions require manual association for a shared estimate")
    }

    static func supplementaryRecordings(_ root: URL) throws {
        let fm = FileManager.default
        let source = root.appendingPathComponent("supplementary")
        let cache = root.appendingPathComponent("waveforms")
        let output = root.appendingPathComponent("recordings-bids")
        for directory in [source, cache, output] { try fm.createDirectory(at: directory, withIntermediateDirectories: true) }
        var workspace = testWorkspace()
        var row = testSeries(4, "rest BOLD")
        row.headers["RepetitionTime"] = "20"
        row.volumeCount = 3
        row.sourceSeriesID = studyID + "/1.2.3"
        row.suggestion = NativeRules.guess(row)
        workspace.series = [row]
        let rule = MappingRule(conditions: [MatchCondition(value: row.name)],
                               output: BIDSAssignment(datatype: "func", suffix: "bold", entities: ["task": "rest", "acq": "fast"]))
        let plan = NativeRules.assess(workspace, ProtocolConfiguration(rules: [rule]))
        let file = source.appendingPathComponent("ECG_example_scan_0004_20260101_120000.1D")
        try "1\n-2\n3\n".write(to: file, atomically: true, encoding: .utf8)
        try "Study Instance UID: \(studyID)\nSeries Instance UID: 1.2.3\n".write(to: source.appendingPathComponent("scan_0004_20260101_120009"), atomically: true, encoding: .utf8)
        try NativePhysiology.attach([file], cache: cache, workspace: &workspace)
        let targets = NativePhysiology.targets(workspace, plan)
        try check(targets.count == 1 && targets[0].stem.hasSuffix("task-rest_acq-fast_recording-cardiac_physio"),
                  "Late waveform drop uses the report UIDs and final label: \(workspace.physiology?.map(\.acquisitionID) ?? []), \(plan.map(\.preview)), \(targets.map(\.stem))")
        try fails("An unknown waveform offset must not silently become zero") {
            _ = try NativePhysiology.write(targets, defaultTiming: PhysioTiming(frequency: 50), to: output)
        }
        let target = targets[0]
        var paired = PhysioRecording(acquisitionID: row.acquisitionID, channel: "respiratory", file: source.appendingPathComponent("resp.1D"),
                                     originalName: "Resp_example_scan_0004_20260101_120000.1D", timing: PhysioTiming(start: -2.5))
        try check(target.onsetSuggestion(PhysioTiming(), recordings: [paired]) == .init(seconds: -2.5, source: .pairedChannel("Respiratory")) &&
                  target.settings(PhysioTiming()).start == nil, "A paired channel offers a draft without setting export timing")
        paired.acquisitionID = "other"
        try check(target.onsetSuggestion(PhysioTiming(), recordings: [paired]) == nil, "A different acquisition cannot suggest its onset")
        try check(target.onsetAtTrigger(sample: 3, frequency: 50) == -0.04 && target.onsetAtTrigger(sample: 1, frequency: 50) == 0 &&
                  target.onsetAtTrigger(sample: 0, frequency: 50) == nil && target.onsetAtTrigger(sample: 4, frequency: 50) == nil &&
                  target.onsetAtTrigger(sample: 2, frequency: 0) == nil, "A one-based trigger sample and a positive rate give an onset within the recording")
        var applied = target.recording
        let trigger = PhysioRecording.OnsetTrigger(sample: 3, frequency: 50)
        applied.applyOnset(-0.04, trigger: trigger)
        let restored = try JSONDecoder().decode(PhysioRecording.self, from: JSONEncoder().encode(applied))
        try check(restored.onsetTrigger == trigger && restored.timing?.start == -0.04, "Recording retains the applied trigger sample, rate and offset")
        applied.timing?.trimFront = 1
        try check(applied.onsetTrigger == trigger, "Trimming keeps the trigger relative to the original waveform")
        applied.applyOnset(-2.5, trigger: nil)
        try check(applied.onsetTrigger == nil && applied.timing?.start == -2.5, "Manual onset replaces a trigger calculation")
        applied = restored
        applied.acquisitionID = "different run"
        try check(applied.onsetTrigger == nil && applied.timing?.start == nil, "Reassigning a recording clears timing derived from the previous run's trigger")
        let files = try NativePhysiology.write(targets, defaultTiming: PhysioTiming(frequency: 50, start: -0.25), to: output)
        try check(files.count == 2, "Waveforms export as TSV.GZ plus JSON")
        let legacy = try NativeConfiguration.load(Data(#"{"schemaVersion":1,"rules":[]}"#.utf8)).config!
        let fresh = targets[0].settings(legacy.recordingTiming)
        try check(legacy.enabledPhysiologyTiming != nil && fresh.frequency == 50 && fresh.start == nil,
                  "An older protocol includes detected physiology and estimates rate from samples and scan duration")
        let disabled = ProtocolConfiguration(physiologyTiming: PhysioTiming(frequency: 75, start: 0), exportPhysiology: false)
        let reloaded = try NativeConfiguration.load(JSONEncoder().encode(disabled)).config!
        try check(reloaded.enabledPhysiologyTiming == nil && reloaded.recordingTiming.frequency == 75, "Explicit skip and saved timing survive a round trip")
        func unpack(_ url: URL) throws -> String {
            let (status, text) = try NativeConversion.runConverter("/usr/bin/gzip", arguments: ["-dc", url.path]) { _ in }
            guard status == 0 else { throw Engine.engineError("Could not read waveform fixture") }
            return text.trimmingCharacters(in: .newlines)
        }
        let trim = PhysioTiming(start: -0.25, trimFront: 1, trimBack: 1)
        let trimmed = try NativePhysiology.write(targets, defaultTiming: trim, to: output)
        let middle = try unpack(output.appendingPathComponent(trimmed[0]))
        let trimmedJSON = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: output.appendingPathComponent(trimmed[1])))
        try check(middle == "-2" && trimmedJSON["StartTime"] == .number(-0.23) && trimmedJSON["SamplingFrequency"] == .number(50),
                  "Front and back counts trim samples and only front trimming advances StartTime")
        for invalid in [PhysioTiming(start: 0, trimFront: -1), PhysioTiming(start: 0, trimFront: 2, trimBack: 1), PhysioTiming(start: 0, trimBack: Int.max)] {
            try check(NativePhysiology.issue(workspace, plan, invalid) != nil, "Reject negative and exhausted sample ranges before publication")
        }
        let eye = source.appendingPathComponent("task-rest_recording-eye1_physio.tsv.gz")
        guard let gz = gzopen(eye.path, "wb") else { throw Engine.engineError("Eye fixture failed") }
        _ = gzputs(gz, "10\t20\n30\t40\n"); gzclose(gz)
        let meta: [String: JSONValue] = ["PhysioType": .string("eyetrack"), "RecordedEye": .string("right"),
                                         "SamplingFrequency": .number(1000), "StartTime": .number(-0.4),
                                         "Columns": .array([.string("x_coordinate"), .string("y_coordinate")])]
        try NativeConversion.writeJSON(meta, eye.deletingPathExtension().deletingPathExtension().appendingPathExtension("json"))
        try NativePhysiology.attach([eye], cache: cache, workspace: &workspace)
        let i = workspace.physiology!.firstIndex { $0.channel == "eye1" }!
        try check(workspace.physiology![i].acquisitionID.isEmpty, "Eye recordings await an explicit BOLD target")
        workspace.physiology![i].acquisitionID = row.acquisitionID
        let eyeTargets = NativePhysiology.targets(workspace, plan).filter { $0.recording.channel == "eye1" }
        let eyeFiles = try NativePhysiology.write(eyeTargets, defaultTiming: PhysioTiming(frequency: 50), to: output)
        let eyeMeta = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: output.appendingPathComponent(eyeFiles[1])))
        try check(eyeMeta == meta && eyeFiles[0].contains("acq-fast_recording-eye1"), "Eye metadata and its own timebase survive reassignment")
        workspace.physiology![i].timing = PhysioTiming(trimFront: 1, trimBack: 0)
        let overrideTarget = NativePhysiology.targets(workspace, plan).filter { $0.recording.channel == "eye1" }
        let cutEye = try NativePhysiology.write(overrideTarget, defaultTiming: PhysioTiming(frequency: 50, start: 0, trimBack: 1), to: output)
        let eyeRow = try unpack(output.appendingPathComponent(cutEye[0]))
        let cutMeta = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: output.appendingPathComponent(cutEye[1])))
        try check(eyeRow == "30\t40" && cutMeta["StartTime"] == .number(-0.399) && cutMeta["SamplingFrequency"] == .number(1000),
                  "Trimming a multichannel BIDS table preserves columns, uses source timing and honors the recording override")
        var duplicate = row
        duplicate.id += "-other"; duplicate.sourceSeriesID = studyID + "/1.2.4"
        workspace.series.append(duplicate)
        let collision = NativePhysiology.targets(workspace, plan + [SeriesAssessment(id: duplicate.id, status: "Included", issues: [], matchedRuleIDs: [], preview: plan[0].preview.replacingOccurrences(of: "_bold.", with: "_echo-2_bold."), output: rule.output)])
        try check(collision.allSatisfy(\.ambiguous), "Two acquisitions cannot silently share an ambiguous waveform name")
    }

    static func singleEchoAssociations(_ root: URL) throws {
        var workspace = testWorkspace()
        var config = ProtocolConfiguration(physiologyTiming: PhysioTiming(frequency: 50, start: 0))
        for (i, name) in ["rest A", "rest B", "blip"].enumerated() {
            var row = testSeries(i + 1, name)
            row.sourceSeriesID = "acquisition-\(i)"
            let image = root.appendingPathComponent("single-\(i).nii")
            try nifti([1, 1, 1], bigEndian: false).write(to: image)
            row.convertedImage = image.path
            let sidecar: [String: JSONValue] = ["RepetitionTime": .number(2), "PhaseEncodingDirection": .string("j"),
                                               "TotalReadoutTime": .number(0.03)]
            try NativeConversion.writeJSON(sidecar, image.deletingPathExtension().appendingPathExtension("json"))
            let output = i == 2 ? BIDSAssignment(datatype: "fmap", suffix: "epi", entities: ["dir": "AP"])
                : BIDSAssignment(datatype: "func", suffix: "bold", entities: ["task": "rest"])
            config.rules.append(MappingRule(name: "Review \(name)", conditions: [MatchCondition(value: name)], output: output))
            workspace.series.append(row)
        }
        let channel = root.appendingPathComponent("single-cardiac.1D")
        try Data("1\n2\n".utf8).write(to: channel)
        workspace.physiology = [PhysioRecording(acquisitionID: "", channel: "cardiac", file: channel,
                                                originalName: channel.lastPathComponent, sampleCount: 2)]
        workspace.associations = [ScanAssociation(name: "Blip for second scan", sourceIDs: [workspace.series[2].id],
                                                  targetIDs: [workspace.series[1].id])]
        // Reassign the same recording. Its BIDS filename must follow the selected acquisition ID.
        for i in 0..<2 {
            let directory = root.appendingPathComponent("single-export-\(i)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            workspace.outputDirectory = directory.path
            workspace.physiology?[0].acquisitionID = workspace.series[i].acquisitionID
            let result = try NativeConversion.convert(workspace: workspace, config: config, progress: NativeProgress { _ in })
            let records = result.assessments!
            let selected = records.first { $0.id == workspace.series[i].id }!
            let waveform = String(selected.previewStem.dropLast("_bold".count)) + "_recording-cardiac_physio.tsv.gz"
            try check(result.files?.filter { $0.hasSuffix("_physio.tsv.gz") } == [waveform] &&
                      FileManager.default.fileExists(atPath: directory.appendingPathComponent(waveform).path) &&
                      selected.ruleName == config.rules[i].name && selected.output?.entities["run"] == (i == 0 ? "01" : "02"),
                      "A single-echo recording follows the selected series through actual BIDS export")
            let fieldmap = records.first { $0.id == workspace.series[2].id }!
            let metadata = try JSONDecoder().decode([String: JSONValue].self,
                from: Data(contentsOf: directory.appendingPathComponent(fieldmap.previewStem + ".json")))
            let targetImage = records.first { $0.id == workspace.series[1].id }!.preview
            try check(metadata["IntendedFor"] == .array([.string("bids::" + targetImage)]),
                      "The fieldmap association keeps its selected target when a physiology recording moves")
        }
    }

    static func multiEchoRecordings(_ root: URL) throws {
        var workspace = testWorkspace()
        let single = testSeries(4, "rest BOLD")
        let echoes = (1...4).map { index in
            var row = testSeries(6, "rest BOLD")
            row.id += "-echo-\(index)"
            row.sourceSeriesID = "multi"
            row.multiEchoIndex = index
            return row
        }
        workspace.series = [single] + echoes
        let rule = MappingRule(conditions: [MatchCondition(value: single.name)],
                               output: BIDSAssignment(datatype: "func", suffix: "bold", entities: ["task": "rest"]))
        let config = ProtocolConfiguration(rules: [rule], physiologyTiming: PhysioTiming(frequency: 50, start: 0))
        var recordings: [PhysioRecording] = []
        for family in [single.acquisitionID, "multi"] {
            for channel in ["cardiac", "respiratory"] {
                let name = family + "-" + channel + ".1D"
                let file = root.appendingPathComponent(name)
                try Data("1\n2\n".utf8).write(to: file)
                recordings.append(PhysioRecording(acquisitionID: family, channel: channel, file: file, originalName: name, sampleCount: 2))
            }
        }
        workspace.physiology = recordings
        let plan = NativeRules.assess(workspace, config)
        let resolved = NativePhysiology.targets(workspace, plan)
        try check(plan.first?.output?.entities["run"] == "01" && resolved.count == 4 &&
                  resolved.allSatisfy { !$0.ambiguous }, "Selected acquisitions automatically receive distinct BOLD and recording names")
        try check(plan.dropFirst().allSatisfy { $0.preview.contains("_run-02_echo-") } &&
                  NativePhysiology.issue(workspace, plan, config.enabledPhysiologyTiming) == nil,
                  "All four echoes use the same run and the physiology ambiguity clears")
        let files = try NativePhysiology.write(resolved, defaultTiming: config.recordingTiming, to: root.appendingPathComponent("multi-echo-physio"))
        try check(files.count == 8 && files.filter { $0.contains("_run-02_") }.count == 4 &&
                  !files.contains(where: { $0.contains("_echo-") }),
                  "Each run exports one cardiac pair and one respiratory pair regardless of echo count")
        let output = root.appendingPathComponent("existing-bold")
        workspace.outputDirectory = output.path
        let funcDir = output.appendingPathComponent("sub-001/ses-01/func")
        try FileManager.default.createDirectory(at: funcDir, withIntermediateDirectories: true)
        let existing = funcDir.appendingPathComponent("sub-001_ses-01_task-rest_acq-previous_run-1_echo-3_bold.json")
        try Data("{}".utf8).write(to: existing)
        let appended = NativeRules.assess(workspace, config)
        try check(appended.first?.output?.entities["run"] == "02" &&
                  appended.dropFirst().allSatisfy { $0.output?.entities["run"] == "03" },
                  "Run numbers also distinguish recordings from existing BOLD acquisitions with extra filename labels")
        workspace.outputDirectory = ""
        // The generic recording for one run would also match a more specific acquisition.
        workspace.physiology = recordings.filter { $0.acquisitionID == single.acquisitionID }
        for i in workspace.series.indices where workspace.series[i].acquisitionID == "multi" {
            workspace.series[i].filenameLabels = ["acq": "fast", "run": "1"]
        }
        let preferred = NativeRules.assess(workspace, config)
        try check(preferred.first?.output?.entities["run"] == "02" &&
                  preferred.dropFirst().allSatisfy { $0.preview.contains("_acq-fast_run-01_echo-") } &&
                  NativePhysiology.issue(workspace, preferred, config.enabledPhysiologyTiming) == nil,
                  "A recording assignment respects existing run preferences and avoids matching an unlinked acquisition")
        workspace.series[0].filenameLabels = ["acq": "slow"]
        let distinct = NativeRules.assess(workspace, config)
        try check(distinct.first?.output?.entities["run"] == nil &&
                  NativePhysiology.targets(workspace, distinct).allSatisfy { $0.stem.contains("_acq-slow_recording-") },
                  "Distinct Review acquisition labels identify the recording directly")
        workspace.series[0].filenameLabels = nil
        var disabled = config
        disabled.exportPhysiology = false
        try check(NativeRules.assess(workspace, disabled).first?.output?.entities["run"] == nil,
                  "Disabling waveform export restores ordinary image run allocation")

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
