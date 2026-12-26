import Foundation

/// UTF-16 offsets match Accessibility's CFRange contract. They are not Swift
/// character offsets and must never be used to slice a String directly.
struct ComposeSelectedTextRange: Equatable, Sendable {
    let location: Int
    let length: Int

    var isValid: Bool {
        location >= 0 && length >= 0 && !location.addingReportingOverflow(length).overflow
    }
}

struct ComposeContentSourceIdentity: Equatable, Sendable {
    let captureID: UUID
    let target: ScribeTargetIdentity
    let process: ApplicationProcessIdentity
    let verificationToken: String
    let recognitionSignature: TargetRecognitionSignature?
}

/// The insertion target remains owned by ScribeContextService. This value
/// identifies the one invocation from which content may be read; it cannot
/// activate an app, change focus, or select an insertion destination.
struct ComposeContentCaptureTarget: Equatable, Sendable {
    let action: ScribeContextActionBinding
    let source: ComposeContentSourceIdentity

    init(action: ScribeContextActionBinding, source: ComposeContentSourceIdentity) {
        self.action = action
        self.source = source
    }

    init(action: ScribeContextActionBinding, context: ScribeContextSnapshot) {
        self.action = action
        self.source = ComposeContentSourceIdentity(
            captureID: context.id,
            target: context.target,
            process: context.applicationTarget.process,
            verificationToken: context.verificationToken,
            recognitionSignature: context.recognitionSignature
        )
    }
}

struct ComposeContentCaptureBudget: Equatable, Sendable {
    var maximumUTF8Bytes = 8 * 1_024
    var timeoutMilliseconds = 200
    var attributeTimeoutMilliseconds = 20
    var maximumMetadataNodes = 8

    var isValid: Bool {
        (1...32 * 1_024).contains(maximumUTF8Bytes)
            && (1...1_000).contains(timeoutMilliseconds)
            && (1...50).contains(attributeTimeoutMilliseconds)
            && attributeTimeoutMilliseconds <= timeoutMilliseconds
            && (1...16).contains(maximumMetadataNodes)
    }
}

/// The reader must validate live process, focus, window, and secure metadata
/// before reading content, then repeat identity and selected-range checks.
struct ComposeSelectedTextRead: Equatable, Sendable {
    let identityBefore: ComposeContentSourceIdentity
    let identityAfter: ComposeContentSourceIdentity
    let rangeBefore: ComposeSelectedTextRange
    let rangeAfter: ComposeSelectedTextRange
    let text: String
}

enum ComposeContextCompleteness: Equatable, Sendable {
    /// Exact selected range only. This never claims the surrounding document
    /// or conversation is complete, and no silently truncated result is used.
    case completeSelectedRange
}

/// Ephemeral local content. There is intentionally no Codable conformance,
/// storage operation, provider conversion, or diagnostic serialization.
struct ComposeContextSnapshot: Equatable, Sendable {
    let id: UUID
    let target: ComposeContentCaptureTarget
    let selectedRange: ComposeSelectedTextRange
    let selectedText: String
    let capturedAt: Date
    let completeness: ComposeContextCompleteness
    let authorization: ScribeContextAccessAuthorization
}

enum ComposeContentCaptureFailure: Error, Equatable, Sendable {
    case policy(ScribeContextPolicyRejection)
    case invalidBudget
    case noSelection
    case unsupportedAttribute
    case unsupportedSurface
    case secureField
    case targetChanged
    case selectionChanged
    case contextTooLarge
    case invalidSelection
    case invalidContent
    case metadataBudgetExceeded
    case timedOut
    case cancelled
    case readFailed
}

enum ComposeContentCaptureOutcome: Equatable, Sendable {
    case captured(ComposeContextSnapshot)
    case unavailable(ComposeContentCaptureFailure)
}

enum ComposeSelectionRevalidationOutcome: Equatable, Sendable {
    case current
    case unavailable(ComposeContentCaptureFailure)
}

/// A one-time comparison in the local review popover. It has no representation
/// in a request, a compiled source, an insertion target or the history store.
struct ComposeReviewPreview: Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case nearby, filename, code, application

        var category: ScribeContextCaptureCategory {
            switch self {
            case .nearby: .surroundingText
            case .filename: .fileNames
            case .code: .codeIdentifiers
            case .application: .applicationMetadata
            }
        }
    }

    static let contextLimit = 80
    let kind: Kind
    let lines: [String]

    private init(_ kind: Kind, lines: [String]) {
        self.kind = kind
        self.lines = lines
    }

    static func adjacentRanges(
        selection: ComposeSelectedTextRange, total: Int
    ) -> (before: ComposeSelectedTextRange, after: ComposeSelectedTextRange)? {
        guard selection.isValid, selection.length > 0 else { return nil }
        let end = selection.location + selection.length
        guard end <= total else { return nil }
        let prior = min(contextLimit, selection.location)
        return (.init(location: selection.location - prior, length: prior),
                .init(location: end, length: min(contextLimit, total - end)))
    }

    static func nearby(before: String, after: String) -> Self? {
        guard before.utf16.count <= contextLimit, after.utf16.count <= contextLimit,
              !before.isEmpty || !after.isEmpty,
              isDisplayable(before, multiline: true), isDisplayable(after, multiline: true) else { return nil }
        return .init(.nearby, lines: [before, after])
    }

    static func application(name: String, bundleID: String) -> Self? {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.utf8.count <= 128, isDisplayable(name), !name.contains("/"),
              bundleID == ComposeTextEditApplicationIdentity.bundleIdentifier else { return nil }
        return .init(.application, lines: [name, bundleID])
    }

    /// TextEdit exposes a document URL on saved windows. Extract its final
    /// component in memory, without touching the file or creating a document ID.
    static func filename(localDocument: String) -> Self? {
        guard localDocument.utf8.count <= 4_096, localDocument.hasPrefix("file:///"),
              !localDocument.hasPrefix("file:////"), !localDocument.contains("?"),
              !localDocument.contains("#"), let path = localDocument.dropFirst(8).removingPercentEncoding,
              !path.isEmpty, isDisplayable(path), !path.contains("\\"),
              !localDocument.lowercased().contains("%2f") else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              let last = parts.last, last.utf8.count <= 255 else { return nil }
        let name = String(last)
        guard name == name.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return .init(.filename, lines: [name])
    }

    /// Show only distinctive identifier shapes from the already approved
    /// selection. Never interpret the result as code or a dictionary entry.
    static func identifiers(in selection: String) -> Self? {
        guard selection.utf8.count <= 8_192 else { return nil }
        var seen = Set<String>()
        var names: [String] = []
        for token in selection.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" }) {
            guard token.utf8.count <= 64, let first = token.first, first.isLetter || first == "_",
                  token.allSatisfy(\.isASCII), token.contains(where: \.isLetter) else { continue }
            let compound = zip(token, token.dropFirst()).contains { $0.isLowercase && $1.isUppercase }
            guard compound || token.contains("_") else { continue }
            if seen.insert(String(token)).inserted { names.append(String(token)) }
            if names.count == 12 { break }
        }
        return names.isEmpty ? nil : .init(.code, lines: names)
    }

    private static func isDisplayable(_ text: String, multiline: Bool = false) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            if multiline, ["\r", "\n", "\t"].contains(scalar) { return true }
            if multiline && (scalar == "\u{200c}" || scalar == "\u{200d}") { return true }
            return scalar != "\u{fffd}" && !scalar.properties.isBidiControl
                && !CharacterSet.controlCharacters.contains(scalar)
                && (multiline || !CharacterSet.newlines.contains(scalar))
        }
    }
}
