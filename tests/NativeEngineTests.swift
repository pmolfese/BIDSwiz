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
    static func main() async throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("bidswiz-native-tests-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try exportStagingCleanup(root)
        try await bulkImport(root)
        try boldTimingChecks(root)
        try diffusionGradientChecks(root)
        try functionalSeriesWithGradients(root)
        try fieldmapLinkChecks(root)
        try greFieldmapChecks(root)
        try heuristicEchoes(root)
        try supplementaryRecordings(root)
        try multiEchoRecordings(root)
        try singleEchoAssociations(root)
        let output = root.appendingPathComponent("bids")
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        let quiet = NativeProgress { _ in }
        var (workspace, config) = ReviewFixture.anatomicalStudy()
        workspace.outputDirectory = output.path
        var updates: [JobProgress] = []
        var records = NativeRules.assess(workspace, config)
        let occupied = output.appendingPathComponent(records[0].preview.replacingOccurrences(of: "run-01", with: "run-1").replacingOccurrences(of: ".nii.gz", with: ".json"))
        try fm.createDirectory(at: occupied.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("preserve".utf8).write(to: occupied)
        records = NativeRules.assess(workspace,config)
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
        let dcmExport = try NativeDcm2BidsExport.make(recipeConfig, workspace: workspace)
        let externalData = try dcmExport.encoded()
        let externalURL = root.appendingPathComponent("O'Brien protocol.dcm2bids.json")
        let scriptURL = externalURL.deletingPathExtension().appendingPathExtension("command.zsh")
        try ExternalCommand.dcm2bids.save(externalData, to: externalURL, companion: nil)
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
        try check(NativeConversion.converterFraction("Progress: 0.45") == 0.45 && NativeConversion.converterFraction("<filter-progress>0.8</filter-progress>") == 0.8, "Converter progress parsing")
        let preserved = try Data(contentsOf: occupied)
        try check(preserved == Data("preserve".utf8), "Existing file remains unchanged")
        let converter = NativeConverterLocation.resolve(override: ProcessInfo.processInfo.environment["BIDSWIZ_DCM2NIIX"] ?? "").path
        if fm.isExecutableFile(atPath: converter) {
            let fixture = try ArchiveFixture(in: root)
            try fixture.writeStudy(workspace)
            var bulk = try NativeImport.index(paths: [fixture.inputs.path], cache: root.appendingPathComponent("bulk-real").path,
                                              output: output.path, executable: converter, progress: NativeProgress { updates.append($0) })
            try check(bulk.series.allSatisfy { series in
                updates.contains { $0.stage == "Importing with dcm2niix" && $0.detail.contains("Writing series " + series.number + " · " + series.name) }
            }, "Real dcm2niix reports every synthetic series by number and description during conversion")
            var archives = try ArchiveFixture.Format.allCases.map { try fixture.makeArchive($0) }
            let alias = fixture.root.appendingPathComponent("inputs.tar.gz")
            try fm.linkItem(at: fixture.root.appendingPathComponent("inputs.tgz"), to: alias)
            archives.append(alias)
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

    static func bulkImport(_ root: URL) async throws {
        let fm = FileManager.default
        let fixtures = root.appendingPathComponent("converter fixtures")
        let output = root.appendingPathComponent("bulk dataset")
        for directory in [fixtures, output] { try fm.createDirectory(at: directory, withIntermediateDirectories: true) }
        let stem = "1.2.3_4.5.6_image"
        let diffusion = fixtures.appendingPathComponent(stem + ".nii")
        let header = ImageFixture.timingImage(shape: [8, 8, 2, 37], bigEndian: true)
        try header.write(to: diffusion)
        let json = #"{"Modality":"MR","SeriesNumber":1,"SeriesDescription":"DTI","EchoTime":0.0305,"ImageType":["ORIGINAL","PRIMARY"]}"#
        try Data(json.utf8).write(to: fixtures.appendingPathComponent(stem + ".json"))
        let zeros = Array(repeating: "0", count: 37).joined(separator: " ")
        let bvals = (["0"] + Array(repeating: "1000", count: 36)).joined(separator: " ") + "\n"
        let x = (["0"] + Array(repeating: "1", count: 36)).joined(separator: " ")
        let gradients = [".bval": Data(bvals.utf8), ".bvec": Data([x, zeros, zeros, ""].joined(separator: "\n").utf8)]
        for (ext, data) in gradients { try data.write(to: fixtures.appendingPathComponent(stem + ext)) }
        // Split output from the same series, and a second study with the same series number.
        for other in [stem + "_e2", "1.2.4_4.5.7_image"] {
            let image = fixtures.appendingPathComponent(other + ".nii.gz")
            let gz = gzopen(image.path, "wb")!
            let data = ImageFixture.niftiHeader([2, 2, 2], bigEndian: false)
            _ = data.withUnsafeBytes { gzwrite(gz, $0.baseAddress, UInt32($0.count)) }
            gzclose(gz)
            try Data(json.utf8).write(to: fixtures.appendingPathComponent(other + ".json"))
        }
        let archive = root.appendingPathComponent("bulk.zip")
        try ArchiveFixture.zip("input.dcm", contents: ImageFixture.dicom()).write(to: archive)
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
        try ImageFixture.dicom().write(to: scan)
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
        try ImageFixture.dicom().write(to: deep.appendingPathComponent("deep.dcm"))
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
            try check(gradient == gradients[ext], "All 37 gradient columns are retained byte-for-byte")
        }
        let savedMeta = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: output.appendingPathComponent(record.previewStem + ".json")))
        try check(savedMeta["EchoTime"] == .number(0.0305), "Published sidecar preserves seconds")
        let invalid = root.appendingPathComponent("invalid.nii")
        for data in [header.prefix(20), ImageFixture.niftiHeader([1, 1, 1, 0], bigEndian: true)] {
            try data.write(to: invalid)
            try fails("Invalid NIfTI must fail import") { _ = try NativeNIfTIHeader.volumeCount(at: invalid) }
        }
    }

    static func heuristicEchoes(_ root: URL) throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") else { return }
        var linkedWorkspace = ReviewFixture.echoStudy()
        linkedWorkspace.series[1].decision = "rule"
        let protocolWithBlips = ProtocolConfiguration(rules: [ReviewFixture.echoRule, ReviewFixture.blipRule])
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

    static func supplementaryRecordings(_ root: URL) throws {
        let fixture = try PhysiologyFixture(in: root)
        let targets = fixture.targets
        let output = root.appendingPathComponent("recordings-bids")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try fails("The GE default places this short waveform entirely before the run") {
            _ = try NativePhysiology.write(targets, defaultTiming: PhysioTiming(frequency: 50), to: output)
        }
        let files = try NativePhysiology.write(targets, defaultTiming: PhysioTiming(frequency: 50, start: -0.25), to: output)
        try check(files.count == 2, "Waveforms export as TSV.GZ plus JSON")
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
        let i = try fixture.attachEyeRecording()
        fixture.workspace.physiology![i].acquisitionID = fixture.workspace.series[0].acquisitionID
        let eyeTargets = fixture.targets.filter { $0.recording.channel == "eye1" }
        let eyeFiles = try NativePhysiology.write(eyeTargets, defaultTiming: PhysioTiming(frequency: 50), to: output)
        let eyeMeta = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: output.appendingPathComponent(eyeFiles[1])))
        try check(eyeMeta == PhysiologyFixture.eyeMetadata && eyeFiles[0].contains("acq-fast_recording-eye1"), "Eye metadata and its own timebase survive reassignment")
        fixture.workspace.physiology![i].timing = PhysioTiming(trimFront: 1, trimBack: 0)
        let overrideTarget = fixture.targets.filter { $0.recording.channel == "eye1" }
        let cutEye = try NativePhysiology.write(overrideTarget, defaultTiming: PhysioTiming(frequency: 50, start: 0, trimBack: 1), to: output)
        let eyeRow = try unpack(output.appendingPathComponent(cutEye[0]))
        let cutMeta = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: output.appendingPathComponent(cutEye[1])))
        try check(eyeRow == "30\t40" && cutMeta["StartTime"] == .number(-0.399) && cutMeta["SamplingFrequency"] == .number(1000),
                  "Trimming a multichannel BIDS table preserves columns, uses source timing and honors the recording override")
    }

    static func singleEchoAssociations(_ root: URL) throws {
        var workspace = ReviewFixture.workspace()
        var config = ProtocolConfiguration(physiologyTiming: PhysioTiming(frequency: 50, start: 0))
        for (i, name) in ["rest A", "rest B", "blip"].enumerated() {
            var row = ReviewFixture.series(i + 1, name)
            row.sourceSeriesID = "acquisition-\(i)"
            let image = root.appendingPathComponent("single-\(i).nii")
            try ImageFixture.timingImage(shape: i == 2 ? [1, 1, 1] : [1, 1, 1, 1]).write(to: image)
            row.boldTiming = nil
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

        let manualOutput = root.appendingPathComponent("manual-physio-export")
        try FileManager.default.createDirectory(at: manualOutput, withIntermediateDirectories: true)
        workspace.outputDirectory = manualOutput.path
        workspace.physiology?[0].assign(to: workspace.series[2].acquisitionID)
        let sidecar = try workspace.series[0].cachedImageURL().deletingPathExtension().appendingPathExtension("json")
        try NativeConversion.writeJSON(["RepetitionTime": JSONValue.number(1)], sidecar)
        let pending = NativeRules.assess(workspace, config)[0]
        guard let warning = pending.reviewSteps?.first(where: { $0.id == "bold-tr-mismatch" }), let assignment = pending.output else {
            throw Engine.engineError("Expected the BOLD timing warning before accepting it")
        }
        workspace.series[0].setWarning(warning, for: assignment, accepted: true)
        let restored = try JSONDecoder().decode(ImportWorkspace.self, from: JSONEncoder().encode(workspace))
        let result = try NativeConversion.convert(workspace: restored, config: config, progress: NativeProgress { _ in })
        let waveform = "sub-001/ses-01/fmap/sub-001_ses-01_dir-AP_recording-cardiac_physio.tsv.gz"
        try check(result.files?.contains(waveform) == true && FileManager.default.fileExists(atPath: manualOutput.appendingPathComponent(waveform).path),
                  "Manual assignment exports the recording beside the selected non-BOLD run")
        workspace.series[0].setWarning(warning, for: assignment, accepted: false)
        try check(NativeRules.assess(workspace, config)[0].status == "Needs review", "Undo restores the BOLD timing warning")
    }

    static func multiEchoRecordings(_ root: URL) throws {
        let (workspace, config) = try ReviewFixture.recordingStudy(in: root)
        let plan = NativeRules.assess(workspace, config)
        let resolved = NativePhysiology.targets(workspace, plan)
        let files = try NativePhysiology.write(resolved, defaultTiming: config.recordingTiming, to: root.appendingPathComponent("multi-echo-physio"))
        try check(files.count == 8 && files.filter { $0.contains("_run-02_") }.count == 4 &&
                  !files.contains(where: { $0.contains("_echo-") }),
                  "Each run exports one cardiac pair and one respiratory pair regardless of echo count")
    }
}
