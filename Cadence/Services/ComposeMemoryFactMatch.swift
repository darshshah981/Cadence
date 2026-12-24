import Foundation

/// Exact, conservative match for a user-requested fact correction. It tolerates
/// case, whitespace, and terminal punctuation but never chooses between facts.
enum ComposeMemoryFactMatch {
    static func key(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,!?"))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
    }

    /// Resolve against one authorized read. A shorter spoken phrase can only
    /// replace an isolated span, and only after checking every current fact.
    static func correction(old: String, new: String, facts: [String]) throws -> (index: Int, text: String) {
        let oldKey = key(old)
        let replacement = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !oldKey.isEmpty, !key(replacement).isEmpty,
              old.utf8.count <= 4_096, replacement.utf8.count <= 4_096 else {
            throw ComposePersistentMemoryRuntimeError.invalidFact
        }
        var result: (index: Int, text: String)?
        func offer(_ index: Int, _ text: String) throws {
            guard result == nil else { throw ComposePersistentMemoryRuntimeError.ambiguousFact }
            result = (index, text)
        }
        // Dictated sentence punctuation belongs to the command. For a
        // partial correction, retain the punctuation of the stored sentence.
        let needle = old.trimmingCharacters(in: .whitespacesAndNewlines)
        var phrase = replacement
        if let last = phrase.last, ".!?".contains(last) { phrase.removeLast() }
        phrase = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        for (index, fact) in facts.enumerated() {
            if key(fact) == oldKey {
                try offer(index, replacement)
                continue
            }
            guard !phrase.isEmpty else { continue }
            var cursor = fact.startIndex
            while cursor < fact.endIndex,
                  let range = fact.range(of: needle, options: .caseInsensitive, range: cursor..<fact.endIndex) {
                let start = range.lowerBound
                // Include overlapping matches. Never strip a leading decimal
                // point or other punctuation from a partial reference.
                cursor = fact.index(after: start)
                guard start == fact.startIndex || fact[fact.index(before: start)].isWhitespace else { continue }
                let end = range.upperBound
                if end < fact.endIndex, !fact[end].isWhitespace {
                    let next = fact.index(after: end)
                    guard ".,!?:;".contains(fact[end]), next == fact.endIndex || fact[next].isWhitespace else { continue }
                }
                try offer(index, String(fact[..<start]) + phrase + String(fact[end...]))
            }
        }
        guard let result else { throw ComposePersistentMemoryRuntimeError.factNotFound }
        guard result.text.utf8.count <= 4_096, !result.text.utf8.elementsEqual(facts[result.index].utf8)
        else { throw ComposePersistentMemoryRuntimeError.invalidFact }
        return result
    }
}
