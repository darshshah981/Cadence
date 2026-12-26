import Foundation
import OSLog

private let scribeRecipientRestrictionLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Cadence",
    category: "ScribeRecipientRestrictionPolicy"
)

/// Delimiters are inspected once per message. UTF-16 offsets let callers
/// compare an entire quoted report with the ranges emitted by Foundation.
enum ScribeQuotedText {
    struct Span {
        let range: NSRange
        let contentStart: Int
        let contentEnd: Int
        let closed: Bool
    }

    static func spans(in text: String) -> [Span] {
        var result = [Span]()
        var open: (closer: Character, width: Int, start: Int)?
        var position = text.startIndex
        var offset = 0
        var escaped = false
        while position < text.endIndex {
            let start = position
            let character = text[position]
            position = text.index(after: position)
            if character == "`" {
                while position < text.endIndex, text[position] == "`" {
                    position = text.index(after: position)
                }
            }
            let width = text[start..<position].utf16.count
            defer { offset += width }
            if escaped { escaped = false; continue }
            if character == "\\" { escaped = true; continue }
            if character == "'" || character == "’" {
                let before = start > text.startIndex ? text[text.index(before: start)] : nil
                let after = position < text.endIndex ? text[position] : nil
                if before?.isLetter == true && after?.isLetter == true { continue }
                if open == nil && (before?.isLetter == true || before?.isNumber == true) { continue }
            }
            if let active = open {
                guard character == active.closer, width == active.width else { continue }
                result.append(.init(
                    range: NSRange(location: active.start, length: offset + width - active.start),
                    contentStart: active.start + active.width, contentEnd: offset, closed: true
                ))
                open = nil
                continue
            }
            let closer: Character
            switch character {
            case "\"", "'", "`": closer = character
            case "“": closer = "”"
            case "‘": closer = "’"
            case "«": closer = "»"
            default: continue
            }
            open = (closer, width, offset)
        }
        if let open {
            result.append(.init(range: NSRange(location: open.start, length: offset - open.start),
                                contentStart: open.start + open.width, contentEnd: offset, closed: false))
        }
        return result
    }

    static func removingQuotedText(from text: String) -> String {
        let quotes = spans(in: text)
        guard !quotes.isEmpty else { return text }
        var result = ""
        var position = text.startIndex
        for quote in quotes {
            guard let range = Range(quote.range, in: text) else { continue }
            result.append(contentsOf: text[position..<range.lowerBound])
            result.append(" ")
            position = range.upperBound
        }
        result.append(contentsOf: text[position...])
        return result
    }
}

/// Detects only clear, standalone recipient action restrictions. It deliberately
/// does not infer broader intent from unknown wording. Quoted search text and
/// explicit requests to remove a literal are excluded clause by clause.
enum ScribeRecipientRestrictionPolicy {
    static func extract(from speech: String) -> [ScribeRecipientRestriction] {
        var found: [ScribeRecipientRestriction] = []
        for clause in clauses(in: speech) {
            guard !isExplicitLiteralRemoval(clause) else { continue }
            let normalized = normalize(clause)
            for restriction in ScribeRecipientRestriction.allCases where !found.contains(restriction) {
                if isSourceRestriction(restriction, clause: normalized) {
                    found.append(restriction)
                }
            }
        }
        return found
    }

    static func validate(
        output: String,
        requirements: [ScribeRecipientRestriction]
    ) throws {
        guard !requirements.isEmpty else { return }
        let outputClauses = clauses(in: output).map(normalize)
        for requirement in requirements where !outputClauses.contains(where: { isOutputRestriction(requirement, clause: $0) }) {
            // Do not log text, request contents, or the generated output.
            scribeRecipientRestrictionLogger.debug("Recipient restriction omission detected")
            throw ScribeRecipientRestrictionValidationError.missing(requirement)
        }
    }

    private static func protectsBothFiles(_ clause: String) -> Bool {
        matches(#"^(?:please\s+)?(?:(?:do\s+not|don['’]t)\s+(?:edit|modify|change)\s+either\s+file|leave\s+both\s+files\s+(?:untouched|unchanged))$"#, in: clause)
            || hasImperativeActionPrefix(clause) && hasCoordinatedRestrictionSuffix(
                clause, primary: #"without\s+(?:editing|modifying|changing)\s+either\s+file"#
            )
    }

    // `noChanges` intentionally accepts only all-change equivalents. A code or
    // file-only promise is weaker and must not satisfy this broader restriction.
    private static func isSourceRestriction(_ restriction: ScribeRecipientRestriction, clause: String) -> Bool {
        switch restriction {
        case .noChanges:
            return matches(#"^(?:please\s+)?do\s+not\s+make\s+(?:any\s+)?changes$"#, in: clause)
                || hasImperativeActionPrefix(clause) && hasCoordinatedRestrictionSuffix(
                    clause, primary: #"without\s+making\s+(?:any\s+)?changes"#
                )
        case .noCodeChanges:
            return matches(#"^(?:please\s+)?do\s+not\s+(?:change|modify|edit)\s+code$"#, in: clause)
                || hasImperativeActionPrefix(clause) && hasCoordinatedRestrictionSuffix(
                    clause, primary: #"without\s+(?:changing|modifying|editing)\s+code"#
                )
        case .noEditsToEitherFile:
            return protectsBothFiles(clause)
        case .noFileEdits:
            return matches(#"^(?:please\s+)?do\s+not\s+(?:edit|modify|change)\s+(?:any\s+)?files$"#, in: clause)
                || matches(#"^(?:please\s+)?leave\s+files\s+untouched$"#, in: clause)
                || hasImperativeActionPrefix(clause) && hasCoordinatedRestrictionSuffix(
                    clause, primary: #"(?:without\s+(?:editing|modifying|changing)\s+files|leave\s+files\s+untouched)"#
                )
        case .noConfigurationChanges:
            return matches(#"^(?:please\s+)?do\s+not\s+(?:edit|modify|change)\s+(?:the\s+)?configuration$"#, in: clause)
                || hasImperativeActionPrefix(clause) && hasCoordinatedRestrictionSuffix(
                    clause, primary: #"(?:without\s+(?:editing|modifying|changing)\s+(?:the\s+)?configuration|do\s+not\s+(?:edit|modify|change)\s+(?:the\s+)?configuration)"#
                )
        }
    }

    private static func isOutputRestriction(_ restriction: ScribeRecipientRestriction, clause: String) -> Bool {
        switch restriction {
        case .noChanges:
            return matches(#"^(?:please\s+)?(?:do\s+not|don['’]t)\s+make\s+(?:any\s+)?changes$"#, in: clause)
                || matches(#"^(?:please\s+)?make\s+no\s+changes$"#, in: clause)
                || hasImperativeActionPrefix(clause) && hasCoordinatedRestrictionSuffix(
                    clause, primary: #"(?:make\s+no\s+changes|without\s+making\s+(?:any\s+)?changes)"#
                )
        case .noCodeChanges:
            return matches(#"^(?:please\s+)?(?:do\s+not|don['’]t)\s+(?:change|modify|edit)\s+code$"#, in: clause)
                || hasImperativeActionPrefix(clause) && hasCoordinatedRestrictionSuffix(
                    clause, primary: #"(?:with\s+no\s+code\s+changes|without\s+(?:changing|modifying|editing)\s+code)"#
                )
        case .noEditsToEitherFile:
            return protectsBothFiles(clause)
        case .noFileEdits:
            return matches(#"^(?:please\s+)?(?:do\s+not|don['’]t)\s+(?:edit|modify|change)\s+(?:any\s+)?files$"#, in: clause)
                || matches(#"^(?:please\s+)?leave\s+files\s+untouched$"#, in: clause)
                || hasImperativeActionPrefix(clause) && hasCoordinatedRestrictionSuffix(
                    clause, primary: #"(?:with\s+no\s+file\s+edits|without\s+(?:editing|modifying|changing)\s+files|leave\s+files\s+untouched)"#
                )
        case .noConfigurationChanges:
            return matches(#"^(?:please\s+)?(?:do\s+not|don['’]t)\s+(?:edit|modify|change)\s+(?:the\s+)?configuration$"#, in: clause)
                || hasImperativeActionPrefix(clause) && hasCoordinatedRestrictionSuffix(
                    clause, primary: #"(?:with\s+no\s+configuration\s+changes|without\s+(?:editing|modifying|changing)\s+(?:the\s+)?configuration|do\s+not\s+(?:edit|modify|change)\s+(?:the\s+)?configuration)"#
                )
        }
    }

    private static func hasImperativeActionPrefix(_ clause: String) -> Bool {
        // A direct coding-agent address is still an imperative. Keep this
        // bounded to the same recipient vocabulary as the source recognizer;
        // reported speech and completed-action claims must not satisfy it.
        matches(#"^(?:(?:codex|claude|(?:the\s+)?coding\s+agent),\s+)?(?:please\s+)?(?:(?:ask\s+(?:(?:the\s+)?(?:coding\s+)?(?:agent|assistant)|codex|claude)\s+to\s+|draft\s+(?:a\s+)?(?:short\s+)?request\s+to\s+)?(?:compare|inspect|investigate|explain|find|review|check|look\s+into))\b"#, in: clause)
    }

    /// Supports only conjunctions of other recognized restriction fragments;
    /// it does not attempt general natural-language coordination parsing.
    private static func hasCoordinatedRestrictionSuffix(_ clause: String, primary: String) -> Bool {
        let known = #"(?:without\s+making\s+(?:any\s+)?changes|without\s+(?:changing|modifying|editing)\s+code|without\s+(?:editing|modifying|changing)\s+files|make\s+no\s+changes|with\s+no\s+code\s+changes|with\s+no\s+file\s+edits|leave\s+files\s+untouched|without\s+(?:editing|modifying|changing)\s+(?:the\s+)?configuration|do\s+not\s+(?:edit|modify|change)\s+(?:the\s+)?configuration|with\s+no\s+configuration\s+changes)"#
        return matches("\\b(?:" + primary + ")(?:\\s+and\\s+" + known + ")*$", in: clause)
    }

    private static func clauses(in text: String) -> [String] {
        var result: [String] = []
        var clause = ""
        let characters = Array(ScribeQuotedText.removingQuotedText(from: text))
        for (index, character) in characters.enumerated() {
            if isClauseBoundary(character, next: index + 1 < characters.count ? characters[index + 1] : nil) {
                result.append(clause)
                clause = ""
            } else {
                clause.append(character)
            }
        }
        result.append(clause)
        return result
    }

    private static func isExplicitLiteralRemoval(_ clause: String) -> Bool {
        matches(#"\b(?:remove|delete)\b\s+(?:(?:the|this)\s+)?(?:literal|phrase|string|text)\b"#, in: normalize(clause))
    }

    private static func normalize(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isClauseBoundary(_ character: Character, next: Character?) -> Bool {
        if character == "!" || character == "?" || character.isNewline { return true }
        return character == "." && (next == nil || next?.isWhitespace == true)
    }

    private static func matches(_ pattern: String, in value: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) != nil
    }
}
