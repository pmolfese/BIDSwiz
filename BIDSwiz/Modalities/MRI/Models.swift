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

struct BIDSAssignment: Codable, Hashable {
    var datatype = "anat"
    var suffix = "T1w"
    var entities: [String: String] = [:]
    var encodesEchoInAcquisition: Bool { datatype == "dwi" || (datatype == "fmap" && suffix == "epi") }
}

struct MappingRule: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name = "New rule"
    /// Original rule label used for reusable dcm2bids references across display-name edits.
    var exportIDLabel: String?
    var conditions: [MatchCondition] = []
    /// Older protocols omit this flag and match all conditions.
    var matchAnyCondition: Bool?
    var action = "include"
    var output = BIDSAssignment()
    var minimumVolumes: Int?
    var sparseBOLD: Bool?
    var sidecarOverrides: [String: JSONValue] = [:]
    var blockedReasons: [String] = []
}

struct AssociationRecipe: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    var sourceRuleIDs: [String]
    var targetRuleIDs: [String]
}

struct PhysioTiming: Codable {
    var frequency: Double?
    var start: Double?
    var trimFront: Int?
    var trimBack: Int?

    func keptSamples(_ count: Int) -> Range<Int>? {
        let front = trimFront ?? 0, back = trimBack ?? 0
        guard front >= 0, back >= 0, back < count, front < count - back else { return nil }
        return front..<(count - back)
    }

    var valid: Bool { frequency.map { $0.isFinite && $0 > 0 } == true && start?.isFinite == true }
}

struct PhysioRecording: Codable, Identifiable {
    struct OnsetTrigger: Codable, Equatable {
        let sample: Int
        let frequency: Double
    }

    struct FilenameOverride: Codable, Equatable {
        let stem: String
        let conflictingAcquisitionIDs: Set<String>
        let inconsistentLabels: Bool
    }
    var acceptedFilename: FilenameOverride?

    var acquisitionID: String {
        didSet {
            if acquisitionID != oldValue {
                acceptedFilename = nil
                manualAssignment = nil
                if onsetTrigger != nil { timing?.start = nil }
            }
        }
    }
    // Older imports contain scanner matches only. A manual choice can also target a non-BOLD run.
    private(set) var manualAssignment: Bool?
    mutating func assign(to acquisition: String) {
        acquisitionID = acquisition
        manualAssignment = acquisition.isEmpty ? nil : true
    }

    let channel: String
    let file: URL
    let originalName: String
    var timing: PhysioTiming? {
        didSet {
            if timing?.start != oldValue?.start { onsetTrigger = nil }
        }
    }
    var metadata: [String: JSONValue]?
    var sampleCount: Int?
    private(set) var onsetTrigger: OnsetTrigger? = nil
    var id: String { file.lastPathComponent }

    mutating func applyOnset(_ seconds: Double?, trigger: OnsetTrigger?) {
        var settings = timing ?? PhysioTiming()
        settings.start = seconds
        timing = settings
        onsetTrigger = trigger
    }
}

struct ProtocolConfiguration: Codable {
    var schemaVersion = 1
    var name = "Untitled protocol"
    var defaultOutputDirectory = ""
    var rules: [MappingRule] = []
    var associationRules: [AssociationRecipe] = []
    var physiologyTiming: PhysioTiming?
    var exportPhysiology: Bool?
    var recordingTiming: PhysioTiming { physiologyTiming ?? PhysioTiming() }
    var enabledPhysiologyTiming: PhysioTiming? { exportPhysiology == false ? nil : recordingTiming }
    var matchBlipEchoes = true
}

/// Compact import evidence used by Review. Timing metadata stays in BIDS units.
struct BOLDTimingEvidence: Codable {
    let dimensions: [Int]
    let headerTRSeconds: Double?
    let metadata: [String: JSONValue]
}

/// Result of checking the converter's gradient pair against the imported NIfTI.
enum GradientEvidence: Codable, Equatable {
    case absent
    case invalid(String)
    case valid(hasLowB: Bool)
}

struct DICOMSeries: Codable, Identifiable {
    var id: String
    var studyID: String
    var number: String
    var name: String
    var headers: [String: String]
    var warnings: [String]
    var decision: String
    var reason: String
    var volumeCount: Int?
    var volumeEvidence: String
    var override: BIDSAssignment?
    var acceptedWarnings: [String: String]?

    func accepts(_ step: ReviewStep, for output: BIDSAssignment) -> Bool {
        acceptedWarnings?[step.warningKey(for: output)] == step.title
    }

    mutating func setWarning(_ step: ReviewStep, for output: BIDSAssignment, accepted: Bool) {
        var warnings = acceptedWarnings ?? [:]
        warnings[step.warningKey(for: output)] = accepted ? step.title : nil
        acceptedWarnings = warnings.isEmpty ? nil : warnings
    }
    var filenameLabels: [String: String]?
    var suggestion: AssignmentSuggestion?
    /// NIfTI produced by dcm2niix at import. Older workspaces may lack the cache path.
    var convertedImage: String?
    var boldTiming: BOLDTimingEvidence?
    var greMetadata: [String: JSONValue]?
    var fieldmapMetadata: [String: JSONValue]?
    var gradients: GradientEvidence?
    var sourceSeriesID: String?
    var multiEchoIndex: Int?
    var echoNumberFromFilename: Bool?
    struct ReviewedEcho: Codable {
        let acquisition: String
        let index: Int
    }
    var reviewedEcho: ReviewedEcho?
    var acquisitionID: String { reviewedEcho?.acquisition ?? sourceSeriesID ?? id }
    var echoIndex: Int? { reviewedEcho?.index ?? multiEchoIndex }

    func cachedImageURL() throws -> URL {
        guard let convertedImage, !convertedImage.isEmpty else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "Missing reviewed image. Reimport the DICOM folder."])
        }
        return URL(fileURLWithPath: convertedImage)
    }

    var imageExtension: String { convertedImage?.hasSuffix(".nii") == true ? ".nii" : ".nii.gz" }

    var volumeDisplay: String {
        guard let volumeCount else { return "Unknown" }
        return String(volumeCount)
    }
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
    var labelsEdited: Bool
    enum CodingKeys: String, CodingKey {
        case id, date, description, patientID, participant, session
        case labelsEdited = "confirmed"  // Previous workspace payloads used this key.
    }
}

struct ScanAssociation: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    var sourceIDs: [String]
    var targetIDs: [String]
    var addedFromReview: Bool?
}

/// A local replacement for one target of an estimate. Other targets still share
/// the original estimate, including when its sources comprise multiple echoes.
struct AssociationPairEdit: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var owner: AssociationEntry.ID
    var originalGroupID: String
    var originalTargetID: String
    var replacement: ScanAssociation
}

struct ImportWorkspace: Codable {
    /// Snapshot of the Mac preference for review and export. An empty string requests manual timing.
    var gePhysioOffset: String?
    var physiology: [PhysioRecording]?
    var bidsVersion: String?
    var series: [DICOMSeries] = []
    var studies: [StudyAssignment] = []
    var associations: [ScanAssociation] = []
    var notices: [String] = []
    var outputDirectory = ""
    /// Original input paths for bulk imports, whose rows refer to cached images.
    var inputPaths: [String]?
    var autoAssociateBlips: Bool?
    var dismissedAutomaticAssociationIDs: Set<String>?
    var dismissedAutomaticTargets: [String: Set<String>]?
    var associationPairEdits: [AssociationPairEdit]?
    var disconnectedPairs: Set<ScanPairKey>?
}

struct SeriesAssessment: Codable, Identifiable {
    var id: String
    var status: String
    var issues: [String]
    var matchedRuleIDs: [String]
    /// A missing task label blocks export, but the scan’s correction role is already known in Review.
    func availableForAssociation(inReview: Bool) -> Bool {
        if status == "Included" { return true }
        guard status == "Needs review", let blocking = reviewSteps?.filter(\.blocking), !blocking.isEmpty else { return false }
        return blocking.allSatisfy { step in
            switch step.id {
            case "fieldmap-association", "fieldmap-links": return true
            case "missing-task": return inReview && output?.datatype == "func"
            default: return false
            }
        }
    }
    var greMembers: [String]?
    var previewStem: String { String(preview.dropLast(preview.hasSuffix(".nii.gz") ? 7 : 4)) }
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
    var filenameSeriesID: String?

    var allowsOverride: Bool {
        ["role-mismatch", "gradient-reference", "header-warning", "volume-evidence", "echo-index"].contains(id) ||
            (id.hasPrefix("bold-") && id != "bold-evidence")
    }

    func warningKey(for output: BIDSAssignment) -> String { output.datatype + "/" + output.suffix + "/" + id }

    func reviewed(by series: DICOMSeries, for output: BIDSAssignment) -> Self {
        var step = self
        if allowsOverride && series.accepts(self, for: output) { step.blocking = false }
        return step
    }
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
    var defacerPreviews: [URL]?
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

