import Foundation

enum OnboardingStep: String, CaseIterable, Codable, Identifiable, Sendable {
    case welcome
    case privacy
    case permissions
    case microphone
    case dictation
    case scribe
    case personalization
    case ready

    var id: String { rawValue }

    static func availableSteps(scribeEnabled: Bool) -> [OnboardingStep] {
        scribeEnabled ? allCases : allCases.filter { $0 != .scribe }
    }
}

struct OnboardingProgress: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1
    static let fresh = OnboardingProgress(stepIndex: 0, isComplete: false, wasSkipped: false)

    let schemaVersion: Int
    var stepIndex: Int
    var isComplete: Bool
    var wasSkipped: Bool

    init(
        schemaVersion: Int = currentSchemaVersion,
        stepIndex: Int,
        isComplete: Bool,
        wasSkipped: Bool
    ) {
        self.schemaVersion = schemaVersion
        self.stepIndex = stepIndex
        self.isComplete = isComplete
        self.wasSkipped = wasSkipped
    }

    var currentStep: OnboardingStep {
        let boundedIndex = min(max(stepIndex, 0), OnboardingStep.allCases.count - 1)
        return OnboardingStep.allCases[boundedIndex]
    }
}

/// Guide the user through the bindings they actually have, including a
/// toggled-only configuration or a previously disabled Compose shortcut.
struct OnboardingShortcut: Equatable {
    let title: String
    let keys: String
    let spokenKeys: String
    let directions: String

    private static func enabled(_ binding: HotkeyBinding) -> Bool {
        binding.isEnabled && !binding.shortcut.isEmpty
    }

    static func dictation(hold: HotkeyBinding, toggle: HotkeyBinding) -> [Self] {
        var rows = [Self]()
        if enabled(hold) {
            var instructions = "Hold the shortcut while you speak, then release to insert."
            if hold.shortcut.isModifierOnly {
                instructions += " Press it twice to keep recording hands-free, then once to finish."
            }
            rows.append(.init(title: "Hold to dictate", keys: hold.shortcut.symbolDisplayName,
                              spokenKeys: hold.shortcut.displayName, directions: instructions))
        }
        if enabled(toggle) {
            rows.append(.init(title: "Toggle recording", keys: toggle.shortcut.symbolDisplayName,
                              spokenKeys: toggle.shortcut.displayName,
                              directions: "Press once to record and again to finish."))
        }
        if rows.isEmpty {
            rows.append(.init(title: "Dictation shortcuts", keys: "Off", spokenKeys: "Off",
                              directions: "Turn on a shortcut in Settings → Dictation → Start & Stop."))
        }
        return rows
    }

    static func compose(_ binding: HotkeyBinding) -> Self {
        guard enabled(binding) else {
            return .init(title: "Compose shortcut", keys: "Off", spokenKeys: "Off",
                         directions: "You can turn this shortcut on in Settings → Compose.")
        }
        return .init(title: "Open Compose", keys: binding.shortcut.symbolDisplayName,
                     spokenKeys: binding.shortcut.displayName,
                     directions: "Dictate what you want to write, then review the draft before inserting it.")
    }
}
