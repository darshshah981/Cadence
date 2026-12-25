import CryptoKit
import Foundation

enum WritingEnvironmentID: String, CaseIterable, Codable, Identifiable, Sendable {
    case slack
    case claudeCode = "claude-code"
    case global

    var id: String { rawValue }
}

enum WritingBehaviorID: String, CaseIterable, Codable, Identifiable, Sendable {
    case formal
    case neutral
    case casual
    case precise

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .formal: return "Formal"
        case .neutral: return "Neutral"
        case .casual: return "Casual"
        case .precise: return "Precise"
        }
    }
}

struct WritingEnvironmentDefinition: Equatable, Sendable {
    let id: WritingEnvironmentID
    let displayName: String
    let definitionVersion: Int
    let defaultBehaviorID: WritingBehaviorID
    let supportedBehaviorIDs: [WritingBehaviorID]
    let behaviorInstructions: [WritingBehaviorID: String]

    func instructions(for behaviorID: WritingBehaviorID) -> String? {
        behaviorInstructions[behaviorID]
    }
}

struct WritingEnvironmentPreference: Codable, Equatable, Sendable {
    let environmentID: WritingEnvironmentID
    let isEnabled: Bool
    let selectedBehaviorID: WritingBehaviorID
    let definitionVersion: Int
}

struct WritingEnvironmentPreferenceLibrary: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let preferences: [WritingEnvironmentPreference]

    init(
        schemaVersion: Int = WritingEnvironmentPreferenceLibrary.currentSchemaVersion,
        preferences: [WritingEnvironmentPreference]
    ) {
        self.schemaVersion = schemaVersion
        self.preferences = preferences
    }
}

enum WritingEnvironmentPreferenceRejection: Equatable, Sendable {
    case malformed
    case futureSchema
}

enum WritingEnvironmentPreferenceLoadResult: Equatable, Sendable {
    case absent
    case valid([WritingEnvironmentPreference])
    case rejected(WritingEnvironmentPreferenceRejection)
}

enum WritingEnvironmentResolutionSource: Equatable, Sendable {
    case bundledDefault
    case rememberedPreference
    case adaptationDisabledFallback
    case environmentDisabledFallback
    case unknownEnvironmentFallback
    case invalidPreferenceFallback
}

struct ResolvedWritingEnvironment: Equatable, Sendable {
    let environmentID: WritingEnvironmentID
    let environmentDisplayName: String
    let behaviorID: WritingBehaviorID
    let behaviorDisplayName: String
    let definitionVersion: Int
    let compiledInstructions: String
    let resolutionSource: WritingEnvironmentResolutionSource

    var cue: String {
        "\(environmentDisplayName) · \(behaviorDisplayName)"
    }
}

/// The catalog holds reviewed constants. A live snapshot keeps only the
/// position of each node and a process-local comparison value for its ID.
/// Never serialize the observation or reuse it as a document identity.
struct TargetRecognitionSignature: Equatable, Sendable {
    static let maximumDepth = 6
    private static let comparisonKey = SymmetricKey(size: .bits256)
    let role: String?
    let subrole: String?
    let identifierAncestry: [String]
    private let observedPath: [Data?]?

    init(role: String?, subrole: String?, identifierAncestry: [String]) {
        self.role = role
        self.subrole = subrole
        self.identifierAncestry = identifierAncestry
        observedPath = nil
    }

    init?(observedRole: String?, subrole: String?, identifierPath: [String?]) {
        guard identifierPath.count <= Self.maximumDepth,
              identifierPath.allSatisfy({ ($0?.utf8.count ?? 0) <= 1_024 }) else { return nil }
        role = observedRole
        self.subrole = subrole
        identifierAncestry = []
        observedPath = identifierPath.map { $0.map(Self.fingerprint) }
    }

    private static func fingerprint(_ value: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: comparisonKey))
    }

    func agrees(withCatalogEntry entry: Self) -> Bool {
        guard entry.observedPath == nil, role == entry.role, subrole == entry.subrole else { return false }
        guard let observedPath else { return identifierAncestry == entry.identifierAncestry }
        return observedPath == entry.identifierAncestry.map { Optional(Self.fingerprint($0)) }
    }
}
