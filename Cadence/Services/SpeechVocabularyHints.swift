import CoreML
import Foundation
import os
@preconcurrency import WhisperKit

/// A small, read-only index for Base English and Large v3 Turbo. It can help finish a spelling
/// the model has started. It cannot seed the transcript or append a surname.
/// WhisperKit still owns sampling, no-speech detection, fallback and timestamps.
struct SpeechVocabularyHints: LogitsFiltering, Sendable {
    struct Piece {
        let id: Int
        let text: String
    }

    private struct Step: Sendable {
        let prefix: [Int]
        let next: Int
        let bonus: Float
    }

    private let index: [Int: [Step]]
    private let end: Int
    private let silence: Int
    private let logitsCount: Int

    /// Specializing Core ML for the Neural Engine creates a fresh pipeline.
    /// Reuse only immutable token IDs and scores for the same checked files.
    /// No tokenizer, model, audio, user entries or history live in this slot.
    struct Cache: Sendable {
        private struct Entry: Sendable {
            let source: [LocalSpeechTokenizer.Revision]
            let hints: SpeechVocabularyHints
        }

        private let slot = OSAllocatedUnfairLock<Entry?>(initialState: nil)

        func value(for source: [LocalSpeechTokenizer.Revision], build: () -> SpeechVocabularyHints) -> SpeechVocabularyHints {
            guard source.count == 2 else { return build() }
            if let prior = slot.withLock({ $0 }), prior.source == source { return prior.hints }
            // Never hold a lock across tokenizer work.
            let hints = build()
            slot.withLock { $0 = Entry(source: source, hints: hints) }
            return hints
        }
    }

    private static let cache = Cache()

    static func forSpokenModel(
        _ model: WhisperModelOption, tokenizer: any WhisperTokenizer, logits: Int
    ) -> Self? {
        // The multilingual tokenizer has different stop and silence IDs.
        // Never apply an English-only continuation table to a Turbo turn.
        let special = tokenizer.specialTokens
        switch (model, logits, special.endToken, special.noSpeechToken) {
        case (.baseEnglish, 51_864, 50_256, 50_361), (.largeV3, 51_866, 50_257, 50_363): break
        default: return nil
        }
        guard let local = tokenizer as? LocalSpeechTokenizer else { return Self(tokenizer: tokenizer) }
        return cache.value(for: local.sourceRevision) { Self(tokenizer: local) }
    }

    init(tokenizer: any WhisperTokenizer, vocabulary: CurrentSpeechVocabulary = .shared) {
        let special = tokenizer.specialTokens
        var decoded: [Int: String] = [:]
        self.init(terms: vocabulary.terms, end: special.endToken, silence: special.noSpeechToken) { word in
            tokenizer.encode(text: " " + word).compactMap { id in
                guard id >= 0, id < special.specialTokenBegin else { return nil }
                let text = decoded[id] ?? tokenizer.decode(tokens: [id])
                decoded[id] = text
                return Piece(id: id, text: text)
            }
        }
    }

    init(terms: [CurrentSpeechVocabulary.Term], end: Int, silence: Int, encode: (String) -> [Piece]) {
        self.end = end
        self.silence = silence
        logitsCount = end == 50_257 ? 51_866 : 51_864
        var table: [[Int]: [Int: Float]] = [:]
        for term in terms where term.name.count >= 3 {
            let pieces = encode(term.name)
            guard (2...15).contains(pieces.count), pieces.allSatisfy({ (0..<end).contains($0.id) }) else {
                continue
            }
            var prefix: [Int] = []
            var letters = 0
            var words = 0
            for i in 1..<pieces.count {
                let prior = pieces[i - 1]
                prefix.append(prior.id)
                letters += prior.text.filter(\.isLetter).count
                if i == 1 || prior.text.first?.isWhitespace == true { words += 1 }
                let next = pieces[i]
                guard letters >= 2, next.text.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
                let newWord = next.text.first?.isWhitespace == true
                // Wait for evidence of both the first name and the start of
                // the surname. A partial first name is weak evidence.
                let person = term.category == "People"
                if person && (words < 2 || newWord) { continue }
                if newWord && letters < 3 { continue }
                let bonus: Float = person ? 3 : newWord ? 0.8 : (letters >= 4 ? 2 : 1.2)
                let previous = table[prefix]?[next.id] ?? 0
                table[prefix, default: [:]][next.id] = max(previous, bonus)
            }
        }
        var index: [Int: [Step]] = [:]
        for (prefix, continuations) in table where continuations.count <= 4 {
            guard let last = prefix.last else { continue }
            for (next, bonus) in continuations {
                index[last, default: []].append(Step(prefix: prefix, next: next, bonus: bonus))
            }
        }
        self.index = index.mapValues { $0.sorted { $0.prefix.count > $1.prefix.count } }
    }

    func filterLogits(_ logits: MLMultiArray, withTokens tokens: [Int]) -> MLMultiArray {
        guard let last = tokens.last, let candidates = index[last],
              logits.count == logitsCount, (0..<logits.count).contains(end), (0..<logits.count).contains(silence)
        else { return logits }
        var matchedLength = 0
        for step in candidates {
            if step.prefix.count < matchedLength { break }
            guard tokens.suffix(step.prefix.count).elementsEqual(step.prefix) else { continue }
            matchedLength = step.prefix.count
            let score = logits[step.next].floatValue
            // A spelling never overrides a stronger stop or silence signal.
            guard score.isFinite, score > logits[end].floatValue, score > logits[silence].floatValue else { continue }
            logits[step.next] = NSNumber(value: score + step.bonus)
        }
        return logits
    }
}
