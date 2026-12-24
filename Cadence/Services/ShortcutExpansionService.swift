import Foundation

/// Protect occurrences, not values. A shortcut can be used in prose and
/// quoted as an example in the same recording. All ranges refer to the
/// current input before any replacements, in Foundation UTF-16 coordinates.
enum SpokenLiteralSpans {
    private static let spans = try! NSRegularExpression(pattern: #"""
        (?ix)
          \x{60}{3} [\s\S]*? (?:\x{60}{3}|\z)
        | \x{60} [^\x{60}]* (?:\x{60}|\z)
        | " (?: [^"\\] | \\. )* (?: " | \\? \z )
        | “ [^”]* (?:”|\z) | « [^»]* (?:»|\z)
        | ‘ [\s\S]*? (?: ’ (?![\p{L}\p{N}]) | \z )
        | (?<![\p{L}\p{N}]) ' [\s\S]*? (?: ' (?![\p{L}\p{N}]) | \z )
        | \b literal \b [\s\S]*? (?:\b end \s+ literal \b | \z)
        | \b (?:
             (?:the\s+)?exact\s+(?:words?|phrase|sentence)
           | (?:write|type|say|spell|dictate|include|print|repeat|insert)\s+(?:the\s+)?(?:words?|phrase|text|sentence)
           | (?:the\s+)?(?:shortcut|trigger|command)\s+(?:is|called|named)
           | (?:do\s+not|don['’]t|never)\s+(?:use|expand|run|trigger|insert|execute)
           | verbatim | literally | quote
          ) \b [\s\S]*
        | (?<![\p{L}\p{N}_]) (?: [a-z][a-z0-9+.-]*:// | www\. | --(?=\w) | [~.]?/) [^\s<>"“”\x{60}]+
        | (?<![\p{L}\p{N}_.+%-]) [\p{L}\p{N}_.+%-]+ @ [\p{L}\p{N}_.-]+
        | (?<![\p{L}\p{N}_-]) [\p{L}\p{N}_-]+ (?: / | \.(?=[\p{L}\p{N}]) ) [^\s<>"“”\x{60}]+
        """#)

    static func ranges(in text: String) -> [NSRange] {
        spans.matches(in: text, range: NSRange(text.startIndex..., in: text)).map(\.range)
    }

    /// Transform plain fragments independently. Keep boundary spacing when
    /// the transform trims a fragment, including adjacent emoji and quotes.
    static func transformProse(
        in text: String, protectedRanges: [NSRange]? = nil, replacements: [NSRange: String] = [:],
        _ transform: (String) -> String
    ) -> String {
        let protected = protectedRanges ?? ranges(in: text)
        guard !protected.isEmpty else { return transform(text) }
        var output = ""
        var cursor = text.startIndex
        func appendProse(_ part: Substring) {
            guard !part.isEmpty else { return }
            let edited = transform(String(part))
            if edited == part { output.append(contentsOf: part); return }
            if part.first?.isWhitespace == true, !output.isEmpty, edited.first?.isWhitespace != true {
                output.append(part.first!.isNewline ? "\n" : " ")
            }
            output.append(edited)
            if part.last?.isWhitespace == true, !edited.isEmpty, edited.last?.isWhitespace != true {
                output.append(part.last!.isNewline ? "\n" : " ")
            }
        }
        for match in protected {
            guard let range = Range(match, in: text) else { return text }
            appendProse(text[cursor..<range.lowerBound])
            if let replacement = replacements[match] { output += replacement }
            else { output.append(contentsOf: text[range]) }
            cursor = range.upperBound
        }
        appendProse(text[cursor...])
        return output
    }
}

enum ShortcutExpansionService {
    private struct Candidate {
        let range: NSRange
        let shortcut: PersonalShortcut
        let scopePriority: Int
    }

    static func expand(
        _ text: String,
        bundleIdentifier: String?,
        shortcuts: [PersonalShortcut],
        protectedValues: [String] = [],
        editProse: ((String) -> String)? = nil
    ) -> String {
        expand(text, matcher: Matcher(shortcuts: shortcuts, bundleIdentifier: bundleIdentifier),
               protectedValues: protectedValues, editProse: editProse)
    }

    struct Matcher: Sendable {
        fileprivate let entries: [(PersonalShortcut, NSRegularExpression, Int)]

        init(shortcuts: [PersonalShortcut], bundleIdentifier: String?, cancellable: Bool = false) {
            var compiled: [(PersonalShortcut, NSRegularExpression, Int)] = []
            for shortcut in shortcuts {
                if cancellable && Task.isCancelled { break }
                guard shortcut.isEnabled, shortcut.isValid else { continue }
                let scopePriority: Int
                switch shortcut.scope {
                case .global: scopePriority = 0
                case let .application(required):
                    guard required == bundleIdentifier else { continue }
                    scopePriority = 1
                }
                let trigger = shortcut.trigger.trimmingCharacters(in: .whitespacesAndNewlines)
                let pattern = "(?<![\\p{L}\\p{N}_])\(NSRegularExpression.escapedPattern(for: trigger))(?![\\p{L}\\p{N}_])"
                guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                    continue
                }
                compiled.append((shortcut, expression, scopePriority))
            }
            entries = compiled
        }
    }

    static func expand(
        _ text: String, matcher: Matcher, protectedValues: [String] = [],
        editProse: ((String) -> String)? = nil
    ) -> String {
        guard !matcher.entries.isEmpty || editProse != nil else { return text }
        let (protectedRanges, selected) = matches(in: text, matcher: matcher, protectedValues: protectedValues)
        if let editProse {
            // All matches refer to the original utterance. Merge overlapping
            // literal ranges before editing the gaps, never the templates.
            var protected: [NSRange] = []
            for range in protectedRanges.sorted(by: { $0.location < $1.location }) {
                if let last = protected.last, range.location < NSMaxRange(last) {
                    protected[protected.count - 1] = NSUnionRange(last, range)
                } else { protected.append(range) }
            }
            let replacements = Dictionary(uniqueKeysWithValues: selected.map { ($0.range, $0.shortcut.template) })
            let ranges = (protected + replacements.keys).sorted { $0.location < $1.location }
            return SpokenLiteralSpans.transformProse(
                in: text, protectedRanges: ranges, replacements: replacements, editProse
            )
        }
        var result = text
        for candidate in selected.reversed() {
            guard let range = Range(candidate.range, in: result) else { continue }
            result.replaceSubrange(range, with: candidate.shortcut.template)
        }
        return result
    }

    /// A caption may protect a trigger but must never display its payload.
    /// Match the same occurrences as insertion, keeping their original bytes.
    static func caption(_ text: String, matcher: Matcher, editProse: (String) -> String) -> String {
        let (literals, selected) = matches(in: text, matcher: matcher, protectedValues: [])
        let ranges = (literals + selected.map(\.range)).sorted { $0.location < $1.location }
        return SpokenLiteralSpans.transformProse(in: text, protectedRanges: ranges, editProse)
    }

    private static func matches(in text: String, matcher: Matcher,
                                protectedValues: [String]) -> ([NSRange], [Candidate]) {
        let protectedRanges = SpokenLiteralSpans.ranges(in: text) + protectedValues.flatMap { value -> [NSRange] in
            guard !value.isEmpty else { return [] }
            let pattern = NSRegularExpression.escapedPattern(for: value)
            guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
            return expression.matches(
                in: text,
                range: NSRange(text.startIndex..., in: text)
            ).map(\.range)
        }
        let candidates = matcher.entries
            .flatMap { entry -> [Candidate] in
                let (shortcut, expression, scopePriority) = entry
                return expression.matches(
                    in: text,
                    range: NSRange(text.startIndex..., in: text)
                ).filter { match in
                    protectedRanges.allSatisfy {
                        NSIntersectionRange($0, match.range).length == 0
                    }
                }.map {
                    Candidate(range: $0.range, shortcut: shortcut, scopePriority: scopePriority)
                }
            }
            .sorted { lhs, rhs in
                if lhs.range.location != rhs.range.location {
                    return lhs.range.location < rhs.range.location
                }
                if lhs.range.length != rhs.range.length {
                    return lhs.range.length > rhs.range.length
                }
                if lhs.scopePriority != rhs.scopePriority {
                    return lhs.scopePriority > rhs.scopePriority
                }
                return lhs.shortcut.id.uuidString < rhs.shortcut.id.uuidString
            }

        var selected: [Candidate] = []
        var coveredUntil = 0
        for candidate in candidates {
            guard candidate.range.location >= coveredUntil else { continue }
            selected.append(candidate)
            coveredUntil = NSMaxRange(candidate.range)
        }

        return (protectedRanges, selected)
    }
}
