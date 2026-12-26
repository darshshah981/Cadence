import Foundation

enum PersonalShortcutScope: Codable, Equatable, Sendable {
    case global
    case application(String)
}

struct PersonalShortcut: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var trigger: String
    var template: String
    var isEnabled: Bool
    var scope: PersonalShortcutScope

    init(
        id: UUID = UUID(),
        trigger: String,
        template: String,
        isEnabled: Bool = true,
        scope: PersonalShortcutScope = .global
    ) {
        self.id = id
        self.trigger = trigger
        self.template = template
        self.isEnabled = isEnabled
        self.scope = scope
    }

    var applicationLabel: String {
        switch scope {
        case .global: return "All apps"
        case .application(let bundle): return "Only in \(bundle)"
        }
    }

    // Swift String equality treats canonically equivalent spellings as
    // identical. A shortcut may deliberately expand to either byte sequence.
    func matchesEditSource(_ other: Self) -> Bool {
        guard id == other.id, isEnabled == other.isEnabled,
              trigger.utf8.elementsEqual(other.trigger.utf8),
              template.utf8.elementsEqual(other.template.utf8) else { return false }
        switch (scope, other.scope) {
        case (.global, .global): return true
        case (.application(let a), .application(let b)): return a.utf8.elementsEqual(b.utf8)
        default: return false
        }
    }

    var isValid: Bool {
        !trigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum WritingTone: String, CaseIterable, Codable, Identifiable, Sendable {
    case natural
    case professional
    case casual
    case direct

    var id: String { rawValue }
    var displayName: String { rawValue.capitalized }
}

enum WritingLength: String, CaseIterable, Codable, Identifiable, Sendable {
    case concise
    case balanced
    case detailed

    var id: String { rawValue }
    var displayName: String { rawValue.capitalized }
}

enum WritingPunctuation: String, CaseIterable, Codable, Identifiable, Sendable {
    case natural
    case minimal
    case literal

    var id: String { rawValue }
    var displayName: String { rawValue.capitalized }
}

enum WritingFormatting: String, CaseIterable, Codable, Identifiable, Sendable {
    case automatic
    case plainText
    case structured

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .automatic: return "Automatic"
        case .plainText: return "Plain text"
        case .structured: return "Structured"
        }
    }
}

struct WritingStyleProfile: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    var appBundleIdentifier: String?
    var tone: WritingTone
    var length: WritingLength
    var punctuation: WritingPunctuation
    var formatting: WritingFormatting
    var preservesCodeLiterals: Bool
    var isEnabled: Bool

    init(
        id: UUID = UUID(),
        name: String,
        appBundleIdentifier: String? = nil,
        tone: WritingTone = .natural,
        length: WritingLength = .balanced,
        punctuation: WritingPunctuation = .natural,
        formatting: WritingFormatting = .automatic,
        preservesCodeLiterals: Bool = false,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.appBundleIdentifier = appBundleIdentifier
        self.tone = tone
        self.length = length
        self.punctuation = punctuation
        self.formatting = formatting
        self.preservesCodeLiterals = preservesCodeLiterals
        self.isEnabled = isEnabled
    }
}

struct PersonalizationLibrary: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1
    static let empty = PersonalizationLibrary(shortcuts: [], styleProfiles: [])

    let schemaVersion: Int
    var shortcuts: [PersonalShortcut]
    var styleProfiles: [WritingStyleProfile]

    /// Editing wording or availability never changes the destination. An
    /// old editor cannot recreate an entry that has since been removed.
    func editingShortcut(_ draft: PersonalShortcut, replacing original: PersonalShortcut?) -> Self? {
        guard draft.isValid else { return nil }
        let indices = shortcuts.indices.filter { shortcuts[$0].id == draft.id }
        var next = self
        if let original {
            guard indices.count == 1, let index = indices.first,
                  shortcuts[index].matchesEditSource(original) else { return nil }
            var edited = draft
            edited.scope = original.scope
            next.shortcuts[index] = edited
        } else {
            guard indices.isEmpty else { return nil }
            next.shortcuts.append(draft)
        }
        return next
    }

    func editingProfile(_ draft: WritingStyleProfile, replacing original: WritingStyleProfile?) -> Self? {
        guard !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var next = self
        let indices = styleProfiles.indices.filter { styleProfiles[$0].id == draft.id }
        if let original {
            guard indices.count == 1, let index = indices.first, styleProfiles[index] == original else { return nil }
            var edited = draft
            edited.appBundleIdentifier = styleProfiles[index].appBundleIdentifier
            next.styleProfiles[index] = edited
        } else {
            guard indices.isEmpty else { return nil }
            next.styleProfiles.append(draft)
        }
        return next
    }

    init(
        schemaVersion: Int = currentSchemaVersion,
        shortcuts: [PersonalShortcut],
        styleProfiles: [WritingStyleProfile]
    ) {
        self.schemaVersion = schemaVersion
        self.shortcuts = shortcuts
        self.styleProfiles = styleProfiles
    }
}
