// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import CryptoKit

/// The selected estimate membership, expressed in final dataset-relative image paths.
struct FieldmapLinks {
    static let keys: Set<String> = ["IntendedFor", "B0FieldIdentifier", "B0FieldSource"]
    typealias Metadata = [String: JSONValue]
    private(set) var generated: [String: Metadata] = [:]
    private var estimates: [String: Set<String>] = [:]

    init(groups: [ScanAssociation], images: [String: String]) throws {
        for group in groups {
            let sourcePaths = group.sourceIDs.compactMap { images[$0] }
            let targetPaths = group.targetIDs.compactMap { images[$0] }
            guard !sourcePaths.isEmpty, !targetPaths.isEmpty,
                  sourcePaths.count == group.sourceIDs.count, targetPaths.count == group.targetIDs.count else {
                throw Engine.engineError("The association “\(group.name)” needs included source and target images.")
            }
            // A reusable recipe can produce multiple independent estimates in one visit.
            let sources = Set(sourcePaths).sorted(), targets = Set(targetPaths).sorted()
            let identity = ([group.id] + sources).joined(separator: "\n")
            var identifier = "b0" + SHA256.hash(data: Data(identity.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
            if let session = sources[0].split(separator: "/").dropFirst().first, session.hasPrefix("ses-") {
                identifier += "_" + session
            }
            estimates[identifier] = Set(sources)
            for path in sources {
                append([identifier], key: "B0FieldIdentifier", path: path)
                append(targets.map { "bids::" + $0 }, key: "IntendedFor", path: path)
            }
            for path in targets { append([identifier], key: "B0FieldSource", path: path) }
        }
    }

    private mutating func append(_ strings: [String], key: String, path: String) {
        let existing: [JSONValue]
        if case .array(let values) = generated[path]?[key] { existing = values } else { existing = [] }
        generated[path, default: [:]][key] = .array(existing + strings.map(JSONValue.string).filter { !existing.contains($0) })
    }

    static func strings(_ key: String, in metadata: Metadata) throws -> [String] {
        guard let value = metadata[key] else { return [] }
        let items: [JSONValue]
        if case .array(let array) = value { items = array } else { items = [value] }
        let values = items.compactMap { item -> String? in
            guard case .string(let s) = item, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return s
        }
        guard !values.isEmpty, values.count == items.count else {
            throw Engine.engineError("\(key) needs a nonempty string or an array of nonempty strings.")
        }
        return values
    }

    struct Finding {
        let message: String
        struct Overlap {
            let providerImage: String
            let receivingImage: String
        }
        var overlap: Overlap?
    }

    private struct OutsideEstimate: LocalizedError {
        let identifier: String
        let otherImage: String
        var errorDescription: String? {
            "B0FieldIdentifier “\(identifier)” also belongs to \(otherImage), outside the selected estimate."
        }
    }

    func issues(local: [String: Metadata], output: String) -> [String: String] {
        findings(local: local, output: output).mapValues(\.message)
    }

    /// Check each participant independently. Only prospective images and claims on
    /// their managed estimates can block the export of an otherwise unrelated visit.
    func findings(local: [String: Metadata], output: String) -> [String: Finding] {
        let root = output.isEmpty ? nil : URL(fileURLWithPath: NSString(string: output).expandingTildeInPath)
        var dataset = FieldmapDataset(root: root, planned: local)
        let planned = Dictionary(local.keys.map { (FieldmapDataset.sidecar(for: $0), $0) }, uniquingKeysWith: { first, _ in first })
        var identifierProviders: [String: String] = [:]
        var issues: [String: Finding] = [:]
        func metadata(_ path: String) throws -> Metadata {
            try dataset.metadata(path) { key, file in
                if key == "B0FieldIdentifier" { identifierProviders[path] = file }
            }
        }
        func finding(_ error: Error) -> Finding {
            if let owner = error as? OutsideEstimate, let provider = identifierProviders[owner.otherImage],
               let source = planned[provider], estimates[owner.identifier]?.contains(source) == true {
                return Finding(message: owner.localizedDescription, overlap: .init(providerImage: source, receivingImage: owner.otherImage))
            }
            if let conflict = error as? FieldmapDataset.AmbiguousField {
                for provider in [conflict.first, conflict.second] {
                    if let source = planned[provider], source != conflict.path, generated[source]?[conflict.key] != nil {
                        return Finding(message: conflict.localizedDescription, overlap: .init(providerImage: source, receivingImage: conflict.path))
                    }
                }
            }
            return Finding(message: error.localizedDescription)
        }
        for (participant, paths) in Dictionary(grouping: local.keys, by: { String($0.split(separator: "/")[0]) }) {
            do {
                var effective: [String: Metadata] = [:]
                for path in paths {
                    do { effective[path] = try metadata(path) }
                    catch { issues[path] = finding(error) }
                }
                guard paths.contains(where: { generated[$0] != nil || effective[$0]?.isEmpty == false }) else { continue }
                let existing = try dataset.images(participant)
                let images = existing.union(paths)
                var owners: [String: Set<String>] = [:]
                for path in images.sorted() where issues[path] == nil {
                    if local[path] == nil { effective[path] = try metadata(path) }
                    do {
                        for id in try Self.strings("B0FieldIdentifier", in: effective[path]!) {
                            owners[id, default: []].insert(path)
                        }
                    } catch {
                        if local[path] != nil { issues[path] = finding(error) }
                    }
                }
                for path in paths.sorted() where issues[path] == nil {
                    let meta = effective[path]!
                    do {
                        try validate(path, metadata: meta, participant: participant, owners: owners, effective: effective)
                    } catch { issues[path] = finding(error) }
                }
            } catch {
                for path in paths where issues[path] == nil { issues[path] = finding(error) }
            }
        }
        return issues
    }

    private func validate(_ path: String, metadata meta: Metadata, participant: String,
                          owners: [String: Set<String>], effective: [String: Metadata]) throws {
        for key in generated[path]?.keys.sorted() ?? [] {
            let expected = try Self.strings(key, in: generated[path]!)
            let actual = try Self.strings(key, in: meta)
            guard Set(actual) == Set(expected) else {
                throw Engine.engineError("\(key) differs from the selected association. Expected " + expected.joined(separator: ", ") + ".")
            }
        }
        for id in try Self.strings("B0FieldSource", in: meta) where owners[id] == nil {
            throw Engine.engineError("B0FieldSource “\(id)” has no B0FieldIdentifier in \(participant).")
        }
        let identifiers = try Self.strings("B0FieldIdentifier", in: meta)
        for id in identifiers {
            if let expected = estimates[id], let extra = owners[id]?.subtracting(expected).sorted().first {
                throw OutsideEstimate(identifier: id, otherImage: extra)
            }
        }
        for value in try Self.strings("IntendedFor", in: meta) {
            let relative = value.hasPrefix("bids::") ? String(value.dropFirst(6)) : participant + "/" + value
            let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.first.map(String.init) == participant, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
                  effective[relative] != nil else {
                throw Engine.engineError("IntendedFor “\(value)” does not resolve to an image in \(participant). Check the final run and session filename.")
            }
            let references = try Self.strings("B0FieldSource", in: effective[relative] ?? [:])
            if !identifiers.isEmpty, !references.isEmpty, Set(identifiers).isDisjoint(with: references) {
                throw Engine.engineError("IntendedFor “\(value)” names a target whose B0FieldSource refers to a different estimate.")
            }
        }
    }
}

/// Resolve the requested field-map metadata at each ancestor, including sidecars
/// about to be published. Cache listings and decoded fields for this assessment.
struct FieldmapDataset {
    let keys: Set<String>
    let root: URL?
    private var directories: [String: [String]] = [:]
    private var decoded: [String: FieldmapLinks.Metadata] = [:]
    private var sidecarsByDirectory: [String: [String: [String]]] = [:]
    private var stagedNames: [String: [String]] = [:]

    init(root: URL?, planned: [String: FieldmapLinks.Metadata], keys: Set<String> = FieldmapLinks.keys) {
        self.keys = keys
        self.root = root
        for (path, metadata) in planned {
            let json = Self.sidecar(for: path)
            let filename = (json as NSString).lastPathComponent
            let dir = String(json.dropLast(filename.count))
            stagedNames[dir, default: []].append(filename)
            decoded[json] = metadata.filter { keys.contains($0.key) }
        }
    }

    private mutating func names(_ dir: String) throws -> [String] {
        if let names = directories[dir] { return names }
        var names: [String] = []
        if let root {
            do { names = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(dir).path) }
            catch let e as CocoaError where e.code == .fileNoSuchFile || e.code == .fileReadNoSuchFile { }
        }
        directories[dir] = names
        return names
    }

    mutating func images(_ participant: String) throws -> Set<String> {
        guard let root else { return [] }
        let base = participant + "/"
        let sessions = try names(base).filter { name in
            guard name.hasPrefix("ses-") else { return false }
            return try root.appendingPathComponent(base + name).resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        }
        var images = Set<String>()
        for folder in [base] + sessions.map({ base + $0 + "/" }) {
            for datatype in try names(folder) where ["anat", "func", "fmap", "dwi", "perf"].contains(datatype) {
                let dir = folder + datatype + "/"
                for name in try names(dir) where name.hasPrefix(participant + "_") && (name.hasSuffix(".nii") || name.hasSuffix(".nii.gz")) {
                    if try root.appendingPathComponent(dir + name).resolvingSymlinksInPath()
                        .resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                        images.insert(dir + name)
                    }
                }
            }
        }
        return images
    }

    struct AmbiguousField: LocalizedError {
        let key: String
        let path: String
        let first: String
        let second: String
        var errorDescription: String? { "Ambiguous inherited \(key) for \(path) in \(first) and \(second)." }
    }

    static func sidecar(for image: String) -> String {
        String(image.dropLast(image.hasSuffix(".nii.gz") ? 7 : 4)) + ".json"
    }

    mutating func metadata(_ path: String, onProvider: (String, String) -> Void = { _, _ in }) throws -> FieldmapLinks.Metadata {
        let parts = path.split(separator: "/")
        let stem = parts.last!.dropLast(path.hasSuffix(".nii.gz") ? 7 : 4)
        let labels = stem.split(separator: "_")
        let entities = Set(labels.dropLast())
        let suffix = labels.last! + ".json"
        var result: FieldmapLinks.Metadata = [:], dir = ""
        for part in parts {
            var level: FieldmapLinks.Metadata = [:], providers: [String: String] = [:]
            if sidecarsByDirectory[dir] == nil {
                let files = Set(try names(dir) + stagedNames[dir, default: []]).filter { $0.hasSuffix(".json") }
                sidecarsByDirectory[dir] = Dictionary(grouping: files.sorted()) { String($0.split(separator: "_").last!) }
            }
            for name in sidecarsByDirectory[dir]?[String(suffix)] ?? [] {
                guard Set(name.split(separator: "_").dropLast()).isSubset(of: entities) else { continue }
                let file = dir + name
                if decoded[file] == nil, let root {
                    do {
                        decoded[file] = try JSONDecoder().decode(FieldmapLinks.Metadata.self, from: Data(contentsOf: root.appendingPathComponent(file)))
                            .filter { keys.contains($0.key) }
                    } catch { throw Engine.engineError("Could not read field-map metadata from \(file). " + error.localizedDescription) }
                }
                for (key, value) in decoded[file] ?? [:] {
                    if let other = providers[key] {
                        throw AmbiguousField(key: key, path: path, first: other, second: file)
                    }
                    level[key] = value
                    providers[key] = file
                }
            }
            for (key, file) in providers { onProvider(key, file) }
            result.merge(level) { _, specific in specific }
            dir += part + "/"
        }
        return result
    }
}

extension FieldmapLinks {
    static func review(_ records: inout [SeriesAssessment], workspace: ImportWorkspace, config: ProtocolConfiguration) {
        let active = records.indices.filter { records[$0].status == "Included" && !records[$0].preview.isEmpty }
        guard !active.isEmpty else { return }
        func report(_ text: String, at i: Int, association: Bool = false, overlap: Finding.Overlap? = nil) {
            var step = NativeRules.step(association ? "fieldmap-association" : "fieldmap-links", text,
                                        association ? "Repair the source and target selections in Fieldmap associations."
                                        : "Check the source and target sidecars, rule overrides, and inherited dataset metadata.",
                                        association ? "associations" : "sidecars",
                                        association ? "Review fieldmap associations" : "Review sidecar overrides")
            if let overlap, let rename = active.first(where: { records[$0].preview == overlap.providerImage }) {
                let scan = workspace.series[rename]
                let task = records[rename].output?.datatype == "func" ? " Use task only when the performed task differs." : ""
                step.title = "The sidecar for series \(scan.number) also applies to \((overlap.receivingImage as NSString).lastPathComponent)."
                step.instruction = "Give distinct acquisitions distinct acq labels, such as fast and me. For repeats of the same acquisition, use run." + task
                step.target = "filenameLabels"
                step.action = "Edit series \(scan.number) filename labels"
                step.filenameSeriesID = scan.id
            }
            records[i].reviewSteps?.append(step)
            records[i].issues.append(text)
            records[i].status = "Needs review"
        }
        do {
            let images = Dictionary(uniqueKeysWithValues: active.map { (records[$0].id, records[$0].preview) })
            let groups = try NativeConversion.resolvedAssociations(workspace, config, records)
            let links = try FieldmapLinks(groups: groups, images: images)
            var local: [String: Metadata] = [:]
            for i in active {
                let row = workspace.series[i], record = records[i]
                do {
                    var fields = row.fieldmapMetadata ?? [:]
                    if row.fieldmapMetadata == nil, row.convertedImage != nil {
                        fields = try BOLDTimingEvidence.sidecar(at: row.cachedImageURL()).filter { keys.contains($0.key) }
                    }
                    if let rule = config.rules.first(where: { $0.id == record.ruleID }) {
                        fields.merge(rule.sidecarOverrides.filter { keys.contains($0.key) }) { _, override in override }
                    }
                    local[record.preview] = fields.merging(links.generated[record.preview] ?? [:]) { _, selected in selected }
                } catch { report(error.localizedDescription, at: i) }
            }
            let issues = links.findings(local: local, output: workspace.outputDirectory)
            for i in active {
                if let issue = issues[records[i].preview] { report(issue.message, at: i, overlap: issue.overlap) }
            }
        } catch let error as NativeConversion.AssociationError {
            let affected = active.filter { error.members.contains(records[$0].id) }
            for i in affected.isEmpty ? [active[0]] : affected { report(error.localizedDescription, at: i, association: true) }
        } catch { report(error.localizedDescription, at: active[0], association: true) }
    }
}
