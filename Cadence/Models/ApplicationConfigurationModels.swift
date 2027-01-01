import Foundation

enum ScribeEnvironmentFamilyID: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case general
    case messaging
    case coding

    var id: String { rawValue }
}

struct ScribePresetID: RawRepresentable, Codable, Equatable, Hashable, Sendable {
    let rawValue: String

    init(_ input: String) throws {
        let normalized = input.precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty,
              normalized.utf8.count <= 128,
              !normalized.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw ApplicationConfigurationValidationError.invalidPreset
        }
        rawValue = normalized
    }

    init?(rawValue: String) {
        guard let value = try? ScribePresetID(rawValue) else { return nil }
        self = value
    }
}

enum ScribePresetSelection: Codable, Equatable, Sendable {
    case familyDefault
    case explicit(ScribePresetID)
}

struct ScribeCustomGuidance: RawRepresentable, Codable, Equatable, Sendable {
    static let maximumUTF8Bytes = 2_000

    let rawValue: String

    init(_ input: String) throws {
        let normalized = input.precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.utf8.count <= Self.maximumUTF8Bytes else {
            throw ApplicationConfigurationValidationError.guidanceTooLarge
        }
        let invalidControl = normalized.unicodeScalars.contains {
            ($0.value < 0x20 && $0.value != 0x0A && $0.value != 0x0D && $0.value != 0x09)
                || $0.value == 0x7F
        }
        guard !invalidControl else {
            throw ApplicationConfigurationValidationError.invalidGuidance
        }
        rawValue = normalized
    }

    init?(rawValue: String) {
        guard let value = try? ScribeCustomGuidance(rawValue) else { return nil }
        self = value
    }
}

enum ApplicationConfigurationValidationError: Error, Equatable, Sendable {
    case invalidReference
    case invalidPreset
    case incompatiblePreset
    case invalidGuidance
    case guidanceTooLarge
    case invalidRevision
}

struct ApplicationConfiguration: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let application: ApplicationReference
    let isEnabled: Bool
    let familyID: ScribeEnvironmentFamilyID
    let presetSelection: ScribePresetSelection
    let customGuidance: ScribeCustomGuidance?
    let promptOverride: ScribeCustomGuidance?
    let revision: Int

    init(
        id: UUID = UUID(),
        application: ApplicationReference,
        isEnabled: Bool,
        familyID: ScribeEnvironmentFamilyID,
        presetSelection: ScribePresetSelection,
        customGuidance: ScribeCustomGuidance?,
        promptOverride: ScribeCustomGuidance? = nil,
        revision: Int
    ) throws {
        self.id = id
        self.application = application
        self.isEnabled = isEnabled
        self.familyID = familyID
        self.presetSelection = presetSelection
        self.customGuidance = customGuidance?.rawValue.isEmpty == true ? nil : customGuidance
        self.promptOverride = promptOverride?.rawValue.isEmpty == true ? nil : promptOverride
        self.revision = revision
    }

    func normalized() -> ApplicationConfiguration {
        try! ApplicationConfiguration(
            id: id,
            application: application.normalized(),
            isEnabled: isEnabled,
            familyID: familyID,
            presetSelection: presetSelection,
            customGuidance: customGuidance,
            promptOverride: promptOverride,
            revision: revision
        )
    }
}

struct ApplicationConfigurationLibrary: Codable, Equatable, Sendable {
    let revision: Int
    let configurations: [ApplicationConfiguration]

    func normalized() -> ApplicationConfigurationLibrary {
        ApplicationConfigurationLibrary(
            revision: revision,
            configurations: configurations
                .map { $0.normalized() }
                .sorted { $0.id.uuidString < $1.id.uuidString }
        )
    }

    func semanticallyEquals(_ other: ApplicationConfigurationLibrary) -> Bool {
        normalized() == other.normalized()
    }
}

struct ApplicationConfigurationEnvelope: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let library: ApplicationConfigurationLibrary

    init(
        schemaVersion: Int = ApplicationConfigurationEnvelope.currentSchemaVersion,
        library: ApplicationConfigurationLibrary
    ) {
        self.schemaVersion = schemaVersion
        self.library = library
    }
}

enum ApplicationConfigurationRejection: Equatable, Sendable {
    case malformed
    case futureSchema
    case duplicateConfigurationID
    case duplicateApplicationReference
    case invalidConfiguration
}

enum ApplicationConfigurationLoadResult: Equatable, Sendable {
    case absent
    case valid(ApplicationConfigurationLibrary)
    case rejected(ApplicationConfigurationRejection)
}

enum SafeScribeGuidanceResolution: Equatable, Sendable {
    case generalNeutral
}

struct ResolvedScribeGuidance: Equatable, Sendable {
    let familyID: ScribeEnvironmentFamilyID
    let familyDefinitionVersion: Int
    let presetID: ScribePresetID
    let presetDefinitionVersion: Int
    let compiledPresetInstructions: String
    let customGuidance: ScribeCustomGuidance?
    let resolutionSource: ScribeGuidanceResolutionSource
    let preservesExactLiterals: Bool
    let literalCapabilities: Set<ScribeLiteralCapability>

    var providerSafeValue: ProviderSafeScribeGuidance {
        ProviderSafeScribeGuidance(
            compiledPresetInstructions: compiledPresetInstructions,
            customGuidance: customGuidance?.rawValue,
            preservesExactLiterals: preservesExactLiterals,
            automaticTechnicalLiteralNormalization: literalCapabilities
                .contains(.automaticTechnicalLiteralNormalization)
        )
    }
}

enum ScribeLiteralCapability: String, Codable, Equatable, Hashable, Sendable {
    case automaticTechnicalLiteralNormalization
}

struct ProviderSafeScribeGuidance: Codable, Equatable, Sendable {
    let compiledPresetInstructions: String
    let customGuidance: String?
    let preservesExactLiterals: Bool
    let automaticTechnicalLiteralNormalization: Bool
}

enum ScribeGuidanceResolutionSource: Equatable, Sendable {
    case bundledDefault
    case configuredApplication
    case disabledApplicationFallback
    case adaptationDisabledFallback
    case missingApplicationFallback
    case ambiguousApplicationFallback
    case invalidConfigurationFallback
}

/// Static education only; ApplicationPromptProjection owns effective instructions.
struct WritingStylePresentation: Equatable, Sendable {
    let description: String
    let before: String
    let after: String

    static func forFamily(_ family: ScribeEnvironmentFamilyID) -> Self {
        switch family {
        case .general:
            Self(
                description: "Turn rough speech into clear sentences. Keep your meaning and details.",
                before: "the report is ready um I will send it after lunch",
                after: "The report is ready. I will send it after lunch."
            )
        case .messaging:
            Self(
                description: "Write a short message for the recipient. Keep names, dates and commitments.",
                before: "I am running ten minutes late can we start at two ten",
                after: "I’m running ten minutes late. Can we start at 2:10?"
            )
        case .coding:
            Self(
                description: "Write a prompt for a coding assistant. Keep file names and limits. A request to review stays a review.",
                before: "review the retry logic in NetworkClient.swift um do not change the code",
                after: "Review the retry logic in NetworkClient.swift. Do not change the code."
            )
        }
    }
}

/// Describe the two independent writing paths using the same app identity as
/// the recording. Never put a user's prompt text into a list or a log.
struct AppWritingSummary: Equatable, Sendable {
    let dictation: String
    let compose: String
    var shared: String? = nil

    /// Some installations expose Codex as ChatGPT. Keep the actual app
    /// name and its familiar alias without changing saved or runtime identity.
    static func displayName(_ name: String, bundleIdentifier: String) -> String {
        guard bundleIdentifier == "com.openai.codex", name == "ChatGPT" else { return name }
        return "ChatGPT (Codex)"
    }

    static func dictation(for bundleIdentifier: String, cleanup: Bool) -> String {
        guard cleanup else { return "Final space · app cleanup off" }
        let target = DictationTargetApplication(bundleIdentifier: bundleIdentifier, displayName: "")
        switch AppAwareTextPolisher.profile(for: target) {
        case .messaging, .code: return "No space at the end"
        case .writing: return "Adds sentence punctuation and a space"
        case .general: return "Adds a final space"
        }
    }

    static func style(for family: ScribeEnvironmentFamilyID, presetID: String? = nil) -> String {
        switch presetID {
        case "messaging.formal": return "Formal messages"
        case "messaging.casual": return "Casual messages"
        case "coding.concise": return "Short coding prompts"
        case "coding.structured": return "Structured coding prompts"
        default:
            switch family {
            case .messaging: return "Conversational messages"
            case .coding: return "Coding prompts"
            case .general: return "Clear prose"
            }
        }
    }

    static func defaults(_ global: ComposeGlobalWritingDefaults, textEdit: ComposeTextEditWritingDefaults? = nil) -> String? {
        let tone = textEdit?.tone ?? .automatic
        let choices = ComposeStyleChoices(
            tone: tone != .automatic ? tone : (global.isEnabled ? global.tone : .automatic),
            preferConcise: textEdit?.preferConcise == true || (global.isEnabled && global.preferConcise)
        )
        return choices.values.isEmpty ? nil : choices.summary
    }

    init(
        bundleIdentifier: String, cleanup: Bool, guidance: ResolvedScribeGuidance,
        global: ComposeGlobalWritingDefaults, textEdit: ComposeTextEditWritingDefaults? = nil,
        hasOverride: Bool = false, scoped: AppWritingCounts = .init()
    ) {
        let spellings = scoped.spellings[bundleIdentifier, default: 0]
        let shortcuts = scoped.shortcuts[bundleIdentifier, default: 0]
        let punctuation = Self.dictation(for: bundleIdentifier, cleanup: cleanup)
        dictation = spellings == 0 ? punctuation : punctuation
            + (spellings == 1 ? " · 1 app spelling" : " · \(spellings) app spellings")
        if shortcuts > 0 {
            shared = shortcuts == 1 ? "1 app shortcut" : "\(shortcuts) app shortcuts"
        }
        let style = Self.style(for: guidance.familyID, presetID: guidance.presetID.rawValue)
        let defaults = Self.defaults(global, textEdit: textEdit)
        switch guidance.resolutionSource {
        case .configuredApplication:
            if hasOverride { compose = "Custom instructions" }
            else if guidance.customGuidance != nil { compose = style + " + your instructions" }
            else { compose = style }
        case .disabledApplicationFallback:
            compose = (defaults ?? "Clear prose") + " · app rule off"
        case .adaptationDisabledFallback:
            compose = (defaults ?? "Clear prose") + " · app rules off"
        case .bundledDefault:
            if bundleIdentifier == CertifiedApplicationGuidanceCatalog.releaseOne.claudeDesktopBundleIdentifier {
                compose = style + (defaults.map { " · " + $0 } ?? "") + " · coding prompts in recognized Claude Code editors"
            } else if let defaults {
                let source = textEdit?.values.isEmpty == false ? "TextEdit" : "your defaults"
                compose = style + " · " + defaults + " (" + source + ")"
            } else { compose = style + " · built-in" }
        case .missingApplicationFallback, .ambiguousApplicationFallback, .invalidConfigurationFallback:
            compose = (defaults ?? "Clear prose") + " · app rule unavailable"
        }
    }
}

/// Preparing counts once per settings change keeps the installed-app picker
/// independent of the size of the dictionary. No expansion text leaves the editor.
struct AppWritingCounts: Equatable {
    private(set) var spellings = [String: Int]()
    private(set) var shortcuts = [String: Int]()

    init(vocabulary: String = "", activeShortcuts: [PersonalShortcut] = []) {
        if vocabulary.contains("[") {
            for rule in VocabularyScopeRule.rules(in: vocabulary) {
                if let id = rule.entry.applicationID { spellings[id, default: 0] += 1 }
            }
        }
        for shortcut in activeShortcuts where shortcut.isEnabled && shortcut.isValid {
            if case let .application(id) = shortcut.scope { shortcuts[id, default: 0] += 1 }
        }
    }

    func hasCustomizations(for id: String) -> Bool {
        spellings[id] != nil || shortcuts[id] != nil
    }
}

/// Keeps extra notes separate from the optional full-prompt replacement.
/// Only an explicit reset clears both. Switching back to a saved family also
/// restores its exact preset variant until the user requests a reset.
struct AppInstructionDraft: Equatable {
    private let original: ApplicationConfiguration
    private var reset = false
    private var replacement: String?
    var familyID: ScribeEnvironmentFamilyID
    var notes: String

    init(_ configuration: ApplicationConfiguration) {
        original = configuration
        familyID = configuration.familyID
        notes = configuration.customGuidance?.rawValue ?? ""
        replacement = configuration.promptOverride?.rawValue
    }

    var preset: ScribePresetSelection {
        !reset && familyID == original.familyID ? original.presetSelection : .familyDefault
    }

    private var standard: String {
        if !reset && familyID == original.familyID {
            return ApplicationPromptProjection.presetInstructions(for: original)
        }
        let catalog = ScribeGuidanceCatalog.releaseOne
        guard let family = catalog.family(familyID) else { return "" }
        return catalog.preset(family.defaultPresetID, in: familyID)?.compiledInstructions ?? ""
    }

    var fullText: String {
        get { replacement ?? standard }
        set { replacement = newValue == standard ? nil : newValue }
    }

    var replacesPreset: Bool {
        replacement?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    var isCustomized: Bool {
        replacesPreset || !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var exampleNote: String {
        switch familyID {
        case .general: "For example, keep my paragraphs short."
        case .messaging: "For example, skip the greeting and use one short paragraph."
        case .coding: "For example, put file names in backticks and list constraints first."
        }
    }

    mutating func restorePreset() {
        reset = true
        replacement = nil
        notes = ""
    }

    func validated() throws -> (notes: ScribeCustomGuidance?, replacement: ScribeCustomGuidance?) {
        let extra = try ScribeCustomGuidance(notes)
        let override = try replacement.map { try ScribeCustomGuidance($0) }
        return (extra.rawValue.isEmpty ? nil : extra, override?.rawValue.isEmpty == false ? override : nil)
    }
}
