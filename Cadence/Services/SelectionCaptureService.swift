import AppKit
import ApplicationServices
import OSLog

private let selectionLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Cadence",
    category: "SelectionCapture"
)

enum SelectionCaptureSource: String, Equatable, Sendable {
    case accessibility
    case currentApp
    case clipboard
}

struct SelectionCapture: Equatable, Sendable {
    let text: String
    let source: SelectionCaptureSource
    var applicationID: String? = nil
}

protocol AccessibilitySelectionReading {
    func selectedText() throws -> String?
    func scopedSelection() throws -> (text: String?, applicationID: String)
}

extension AccessibilitySelectionReading {
    func scopedSelection() throws -> (text: String?, applicationID: String) {
        throw SelectionCaptureError.unavailable
    }
}

protocol ClipboardTextReading {
    func clipboardText() throws -> String?
}

enum SelectionCaptureError: Error, Equatable {
    case unavailable
}

struct SystemAccessibilitySelectionReader: AccessibilitySelectionReading {
    func selectedText() throws -> String? {
        guard let application = NSWorkspace.shared.frontmostApplication else {
            throw SelectionCaptureError.unavailable
        }
        return try SystemComposeSelectedTextReader.dictionarySelection(in: application)
    }

    func scopedSelection() throws -> (text: String?, applicationID: String) {
        guard let application = NSWorkspace.shared.frontmostApplication,
              let id = application.bundleIdentifier, !id.isEmpty, id != Bundle.main.bundleIdentifier else {
            throw SelectionCaptureError.unavailable
        }
        return (try SystemComposeSelectedTextReader.dictionarySelection(in: application), id)
    }
}

struct SystemClipboardTextReader: ClipboardTextReading {
    private let namedBoard: NSPasteboard?

    init(pasteboard: NSPasteboard? = nil) { namedBoard = pasteboard }

    func clipboardText() throws -> String? {
        (namedBoard ?? .general).string(forType: .string)
    }
}

@MainActor
final class SelectionCaptureService {
    private let accessibilityReader: AccessibilitySelectionReading
    private let clipboardReader: ClipboardTextReading

    init(
        accessibilityReader: AccessibilitySelectionReading = SystemAccessibilitySelectionReader(),
        clipboardReader: ClipboardTextReading = SystemClipboardTextReader()
    ) {
        self.accessibilityReader = accessibilityReader
        self.clipboardReader = clipboardReader
    }

    /// The tray's default action is selection-only. A clipboard read always
    /// requires a separate, explicit command, even when Accessibility fails.
    func capture(from source: SelectionCaptureSource = .accessibility) throws -> SelectionCapture? {
        do {
            let value: String?
            switch source {
            case .accessibility: value = try accessibilityReader.selectedText()
            case .currentApp:
                let selection = try accessibilityReader.scopedSelection()
                guard !selection.applicationID.isEmpty else { throw SelectionCaptureError.unavailable }
                guard let text = Self.normalized(selection.text) else { return nil }
                return SelectionCapture(text: text, source: source, applicationID: selection.applicationID)
            case .clipboard: value = try clipboardReader.clipboardText()
            }
            guard let text = Self.normalized(value) else { return nil }
            return SelectionCapture(text: text, source: source)
        } catch {
            selectionLogger.error("Dictionary capture unavailable")
            throw SelectionCaptureError.unavailable
        }
    }

    private static func normalized(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum VocabularyTextAppender {
    static let maximumBytes = 512

    static func appending(_ term: String, to vocabulary: String, applicationID: String? = nil) -> String? {
        guard term.utf8.count <= maximumBytes else { return nil }
        let existing = vocabulary.allSatisfy(\.isWhitespace) ? "" : vocabulary
        return try? VocabularyEntry.adding(spelling: term, spoken: "", applicationID: applicationID, to: existing)
    }
}

enum DictionaryCaptureOutcome: String {
    case added
    case nothingSelected
    case failed

    var analyticsProperties: [String: AnalyticsValue] {
        ["outcome": .string(rawValue)]
    }
}
