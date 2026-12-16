//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation

struct MatchCondition: Codable, Identifiable, Equatable {
    var id: String { field + operation + value }
    var field = "SeriesDescription"
    var operation = "equals"
    var value = ""
    var caseSensitive = false
}

struct BIDSAssignment: Codable, Equatable {
    var datatype = "anat"
    var suffix = "T1w"
    var entities: [String: String] = [:]
}

struct MappingRule: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name = "New rule"
    var conditions: [MatchCondition] = []
    var action = "include"
    var output = BIDSAssignment()
    var minimumVolumes: Int?
    var sidecarOverrides: [String: JSONValue] = [:]
    var blockedReasons: [String] = []
}

struct AssociationRecipe: Codable, Identifiable {
    var id = UUID().uuidString
    var name: String
    var sourceRuleIDs: [String]
    var targetRuleIDs: [String]
}

struct ProtocolConfiguration: Codable {
    var schemaVersion = 1
    var name = "Untitled protocol"
    var defaultOutputDirectory = ""
    var rules: [MappingRule] = []
    var associationRules: [AssociationRecipe] = []
}

struct SourceFile: Codable {
    var path: String
    var size: Int64
    var modifiedNS: Int64
    var sopUID: String
}

struct DICOMSeries: Codable, Identifiable {
    var id: String
    var studyID: String
    var number: String
    var name: String
    var headers: [String: String]
    var files: [SourceFile]
    var warnings: [String]
    var decision: String
    var reason: String
    var frameCount: Int
    var volumeCount: Int?
    var volumeEvidence: String
    var override: BIDSAssignment?
    var suggestion: AssignmentSuggestion?
}

struct AssignmentSuggestion: Codable {
    var summary: String
    var reason: String
    var notes: [String]
    var output: BIDSAssignment?
    var recommendedAction: String?
}

struct JobProgress: Decodable {
    var stage: String
    var detail: String
    var completed: Int?
    var total: Int?
    var converterFraction: Double?
    var fraction: Double? {
        guard let completed, let total, total > 0 else { return nil }
        return min(1, max(0, Double(completed) / Double(total)))
    }
}

struct StudyAssignment: Codable, Identifiable {
    var id: String
    var date: String
    var description: String
    var patientID: String
    var participant: String
    var session: String
    var confirmed: Bool
}

struct ScanAssociation: Codable, Identifiable {
    var id = UUID().uuidString
    var name: String
    var sourceIDs: [String]
    var targetIDs: [String]
}

struct ImportWorkspace: Codable {
    var series: [DICOMSeries] = []
    var studies: [StudyAssignment] = []
    var associations: [ScanAssociation] = []
    var notices: [String] = []
    var outputDirectory = ""
}

struct SeriesAssessment: Codable, Identifiable {
    var id: String
    var status: String
    var issues: [String]
    var matchedRuleIDs: [String]
    var preview: String
    var ruleID: String?
    var ruleName: String?
    var output: BIDSAssignment?
    var reviewSteps: [ReviewStep]?
}

struct ReviewStep: Codable, Identifiable {
    var id: String
    var title: String
    var instruction: String
    var target: String
    var action: String
    var blocking: Bool
}

struct InspectorFocusRequest: Equatable {
    var id = UUID()
    var target: String
}

struct ReviewNavigation: Equatable {
    var id = UUID()
    var seriesID: String
    var target: String
}

struct EngineResponse: Decodable {
    var error: String?
    var workspace: ImportWorkspace?
    var config: ProtocolConfiguration?
    var assessments: [SeriesAssessment]?
    var notices: [String]?
    var message: String?
    var files: [String]?
    var report: String?
}

enum JSONValue: Codable, Equatable {
    case string(String), number(Double), bool(Bool), array([JSONValue]), object([String: JSONValue]), null
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
}

