// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

enum NativeBatch {
    static func convert(input: URL, participant: String, session: String, output: URL, config: ProtocolConfiguration,
                        version: String, gePhysioOffset: String = NativePhysiology.GEOffset.defaultText, converter: String, cache: URL,
                        defaceT1w: Bool = false, progress: NativeProgress) throws -> EngineResponse {
        guard NativeRules.label(participant), session.isEmpty || NativeRules.label(session) else {
            throw Engine.engineError("Participant and session labels must be alphanumeric.")
        }
        let source = input.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let destination = output.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        guard !source.starts(with: destination), !destination.starts(with: source) else { throw Engine.engineError("Choose a destination outside the DICOM input.") }
        var workspace = try NativeImport.index(paths: [input.path], cache: cache.path, output: output.path, executable: converter, progress: progress)
        guard workspace.studies.count == 1 else { throw Engine.engineError("Each batch row must contain exactly one MR study.") }
        workspace.gePhysioOffset = gePhysioOffset
        workspace.bidsVersion = version
        workspace.studies[0].participant = participant
        workspace.studies[0].session = session
        workspace.studies[0].labelsEdited = true
        for i in workspace.series.indices where !config.rules.contains(where: { NativeRules.matches($0, workspace.series[i]) }) {
            workspace.series[i].decision = "exclude"
        }
        let plan = NativeRules.assess(workspace, config)
        if let record = plan.first(where: { $0.status == "Needs review" }) {
            throw Engine.engineError("Series " + (workspace.series.first { $0.id == record.id }?.number ?? "") + " needs review. " + record.issues.joined(separator: " "))
        }
        try Task.checkCancellation()
        return try NativeConversion.convert(workspace: workspace, config: config, cache: cache, defaceT1w: defaceT1w, progress: progress)
    }
}
