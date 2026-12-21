//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation

enum Engine {
    static func request(_ command: String, values: [String: Any]) throws -> Data {
        var object = values; object["command"] = command
        return try JSONSerialization.data(withJSONObject: object)
    }
    static func object<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }
    static func run(_ input: Data, onProgress: @escaping (JobProgress) -> Void = { _ in }) throws -> EngineResponse {
        guard let request = try JSONSerialization.jsonObject(with: input) as? [String: Any], let command = request["command"] as? String else { throw engineError("Missing engine command.") }
        func decode<T: Decodable>(_ key: String) throws -> T {
            guard let value = request[key] else { throw engineError("Missing " + key) }
            return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: value))
        }
        let progress = NativeProgress(onProgress)
        switch command {
        case "index":
            guard let paths = request["paths"] as? [String], let cache = request["cacheDirectory"] as? String else { throw engineError("Missing import paths.") }
            return EngineResponse(workspace: try NativeImport.index(paths: paths, cache: cache, output: request["outputDirectory"] as? String ?? "", executable: request["dcm2niixPath"] as? String ?? "", progress: progress))
        case "attachPhysio":
            var workspace: ImportWorkspace = try decode("workspace")
            guard let paths = request["paths"] as? [String], let cache = request["cacheDirectory"] as? String else { throw engineError("Missing recording selection.") }
            try NativePhysiology.attach(paths.map { URL(fileURLWithPath: $0) }, cache: URL(fileURLWithPath: cache), workspace: &workspace)
            return EngineResponse(workspace: workspace)
        case "assess": return EngineResponse(assessments: NativeRules.assess(try decode("workspace"), try decode("config")))
        case "suggest":
            var workspace: ImportWorkspace = try decode("workspace"); NativeImport.suggest(&workspace)
            return EngineResponse(workspace: workspace)
        case "importConfig":
            guard let value = request["data"] else { throw engineError("Missing configuration.") }
            return try NativeConfiguration.load(JSONSerialization.data(withJSONObject: value))
        case "convert":
            let cache = (request["cacheDirectory"] as? String).map { URL(fileURLWithPath: $0, isDirectory: true) }
            return try NativeConversion.convert(workspace: decode("workspace"), config: decode("config"), cache: cache,
                                                defaceT1w: request["defaceT1w"] as? Bool ?? false, progress: progress)
        default: throw engineError("Unknown engine command.")
        }
    }
    static func engineError(_ message: String) -> NSError {
        NSError(domain: "BIDSwiz", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
