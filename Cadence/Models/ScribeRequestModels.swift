import Foundation

enum ScribeLiteralSource: String, Codable, Equatable, Sendable {
    case alreadyExact
    case vocabularyAlias
    case explicitGrammar
    case safeAutomaticPattern
}

struct ScribeSourceRange: Codable, Equatable, Sendable {
    let utf16Location: Int
    let utf16Length: Int
}

struct ScribeExactLiteral: Codable, Equatable, Identifiable, Sendable {
    let id: Int
    let value: String
    let source: ScribeLiteralSource
    let sourceRange: ScribeSourceRange?

    init(
        id: Int,
        value: String,
        source: ScribeLiteralSource,
        sourceRange: ScribeSourceRange? = nil
    ) {
        self.id = id
        self.value = value
        self.source = source
        self.sourceRange = sourceRange
    }
}

enum ScribeLiteralParseStatus: Equatable, Sendable {
    case clean
    case needsLocalRepair
}

struct NormalizedScribeTranscript: Equatable, Sendable {
    let text: String
    let exactLiterals: [ScribeExactLiteral]
    let parseStatus: ScribeLiteralParseStatus
}

struct ProviderSafeScribeInput: Equatable, Sendable {
    let systemMessage: String
    let userMessage: String
    /// A compiler-vetted local formatting result. Never produced by a remote
    /// provider compiler or inferred by the generator from prompt wording.
    let preparedDraft: String?

    init(systemMessage: String, userMessage: String, preparedDraft: String? = nil) {
        self.systemMessage = systemMessage
        self.userMessage = userMessage
        self.preparedDraft = preparedDraft
    }

    static let connectionValidation = ProviderSafeScribeInput(
        systemMessage: "Return only OK.",
        userMessage: "Cadence provider compatibility check."
    )
}

struct ScribeChatMessageWire: Encodable {
    let role: String
    let content: String
}

struct ScribeProviderRequest: Equatable, Identifiable, Sendable {
    let id: UUID
    let input: ProviderSafeScribeInput
    /// An opaque, per-attempt correlation value. It is generated locally and
    /// is never serialized into the provider payload.
    let resultBinding: ScribeProviderResultBinding?

    init(
        id: UUID,
        input: ProviderSafeScribeInput,
        resultBinding: ScribeProviderResultBinding? = nil
    ) {
        self.id = id
        self.input = input
        self.resultBinding = resultBinding
    }
}

/// Binds a provider completion to exactly one immutable Scribe attempt.  This
/// is deliberately transport-local: it prevents a stale/mock/provider result
/// from winning without adding app, target, transcript, or credential data to
/// egress.
struct ScribeProviderResultBinding: Equatable, Sendable {
    let requestID: UUID
    let actionRevision: Int
    let attemptRevision: Int
    let providerKind: ScribeProviderKind
    let modelID: String?
}

struct ScribeEgressDestination: Equatable, Sendable {
    let providerKind: ScribeProviderKind
    let recipientOrigin: String
    let disclosureVersion: Int
    let isRemote: Bool

    static let deepSeek = ScribeEgressDestination(
        providerKind: .deepSeek,
        recipientOrigin: "https://api.deepseek.com",
        disclosureVersion: ScribeProviderDisclosure.version(for: .deepSeek),
        isRemote: true
    )

    static let openAIDirect = ScribeEgressDestination(
        providerKind: .openAIDirect,
        recipientOrigin: "https://api.openai.com",
        disclosureVersion: ScribeProviderDisclosure.version(for: .openAIDirect),
        isRemote: true
    )

    static let openRouter = ScribeEgressDestination(
        providerKind: .openRouter,
        recipientOrigin: "https://openrouter.ai",
        disclosureVersion: ScribeProviderDisclosure.version(for: .openRouter),
        isRemote: true
    )

    static let legacyLocal = ScribeEgressDestination(
        providerKind: .legacyLocal,
        recipientOrigin: "local://this-mac",
        disclosureVersion: ScribeProviderDisclosure.version(for: .legacyLocal),
        isRemote: false
    )

    static func advanced(origin: String, disclosureVersion: Int) -> ScribeEgressDestination {
        ScribeEgressDestination(
            providerKind: .advanced,
            recipientOrigin: origin,
            disclosureVersion: disclosureVersion,
            isRemote: true
        )
    }
}

struct ScribeExplicitSelectionArtifact: Equatable, Sendable {
    let captureID: UUID
    let target: ScribeTargetIdentity
    let verificationToken: String
    let text: String
}

enum ScribeContextArtifact: Equatable, Sendable {
    case explicitSelection(ScribeExplicitSelectionArtifact)
}

struct ScribeContextAuthorization: Equatable, Sendable {
    let scope: ScribeContextScope
    let providerKind: ScribeProviderKind
    let recipientOrigin: String
    let disclosureVersion: Int
    let captureID: UUID
    let target: ScribeTargetIdentity
    let verificationToken: String
}
