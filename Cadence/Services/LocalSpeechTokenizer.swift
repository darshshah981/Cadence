import Foundation
import NaturalLanguage
@preconcurrency import Tokenizers
@preconcurrency import WhisperKit

/// The library's generic loader can fall through to the Hub after a local
/// error. A cached model needs one local parse and no network-capable retry.
final class LocalSpeechTokenizer: WhisperTokenizer {
    private let vocabulary: any Tokenizer
    let specialTokens: SpecialTokens
    let allLanguageTokens: Set<Int>

    let sourceRevision: [Revision]

    struct Revision: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanos: Int

        init(_ url: URL) throws {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_size > 0 else { throw WhisperEngineError.contextInitializationFailed }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_ctimespec.tv_sec
            nanos = info.st_ctimespec.tv_nsec
        }
    }

    static func load(folder: URL, model: WhisperModelOption,
                     beforeParse: (() throws -> Void)? = nil) async throws -> LocalSpeechTokenizer {
        try Task.checkCancellation()
        let files = ["tokenizer.json", "tokenizer_config.json"].map { folder.appendingPathComponent($0) }
        let expected = try files.map(Revision.init)
        try beforeParse?()
        try Task.checkCancellation()
        let vocabulary = try await AutoTokenizer.from(modelFolder: folder)
        try Task.checkCancellation()
        guard try files.map(Revision.init) == expected else { throw SpeechModelSetupError(model: model) }
        return try LocalSpeechTokenizer(vocabulary, model: model, sourceRevision: expected)
    }

    private init(_ vocabulary: any Tokenizer, model: WhisperModelOption, sourceRevision: [Revision]) throws {
        self.sourceRevision = sourceRevision
        self.vocabulary = vocabulary
        func identifier(_ name: String) throws -> Int {
            let token = "<|\(name)|>"
            guard let id = vocabulary.convertTokenToId(token), vocabulary.convertIdToToken(id) == token else {
                throw SpeechModelSetupError(model: model)
            }
            return id
        }
        let end = try identifier("endoftext")
        let firstTime = try identifier("0.00")
        let multilingual = model.recognitionModel == .largeV3
        guard end == (multilingual ? 50257 : 50256), firstTime == (multilingual ? 50365 : 50363) else {
            throw SpeechModelSetupError(model: model)
        }
        // Some tokenizers map an unknown token to end-of-text. The English
        // vocabulary, for example, has fewer languages than Large v3.
        let languages = Set(Constants.languageCodes.compactMap { try? identifier($0) })
        let english = try identifier("en")
        guard languages.contains(english), languages.allSatisfy({ $0 > end && $0 < firstTime }),
              let space = vocabulary.encode(text: " ").first(where: { $0 < end }),
              vocabulary.decode(tokens: [space]) == " " else {
            throw SpeechModelSetupError(model: model)
        }
        allLanguageTokens = languages
        specialTokens = try SpecialTokens(
            endToken: end, englishToken: english,
            noSpeechToken: identifier(multilingual ? "nospeech" : "nocaptions"),
            noTimestampsToken: identifier("notimestamps"), specialTokenBegin: end,
            startOfPreviousToken: identifier("startofprev"),
            startOfTranscriptToken: identifier("startoftranscript"), timeTokenBegin: firstTime,
            transcribeToken: identifier("transcribe"), translateToken: identifier("translate"),
            whitespaceToken: space
        )
    }

    func encode(text: String) -> [Int] { vocabulary.encode(text: text) }
    func decode(tokens: [Int]) -> String { vocabulary.decode(tokens: tokens) }
    func convertTokenToId(_ token: String) -> Int? { vocabulary.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { vocabulary.convertIdToToken(id) }

    // Cadence currently requests segment timestamps. Keep token ownership
    // intact for a decoder requesting word alignment, including split UTF-8.
    func splitToWordTokens(tokenIds: [Int]) -> (words: [String], wordTokens: [[Int]]) {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(decode(tokens: tokenIds.filter { $0 < specialTokens.specialTokenBegin }))
        let unspaced = ["zh", "ja", "th", "lo", "my", "yue"].contains(recognizer.dominantLanguage?.rawValue ?? "")
        var words = [String]()
        var groups = [[Int]]()
        var pending = [Int]()
        for (index, id) in tokenIds.enumerated() {
            pending.append(id)
            let decoded = decode(tokens: pending)
            if decoded.hasSuffix("\u{FFFD}"), index + 1 < tokenIds.count,
               tokenIds[index + 1] < specialTokens.specialTokenBegin { continue }
            let separate = unspaced || id >= specialTokens.specialTokenBegin ||
                decoded.first?.isWhitespace == true ||
                decoded.trimmingCharacters(in: .whitespaces).first?.isPunctuation == true ||
                (groups.last?.last ?? Int.max) >= specialTokens.specialTokenBegin
            if separate || groups.isEmpty {
                groups.append(pending)
                words.append(decoded)
            } else {
                groups[groups.count - 1].append(contentsOf: pending)
                words[words.count - 1].append(decoded)
            }
            pending.removeAll(keepingCapacity: true)
        }
        return (words, groups)
    }
}
