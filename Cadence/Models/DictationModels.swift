import AppKit
import Carbon
import Foundation
import IOKit.hidsystem

enum DictationSessionState: Equatable {
    case idle
    case listening
    case finalizing
    case inserting
    case error(String)
}

enum DictationTriggerMode: String, CaseIterable, Identifiable, Sendable {
    case holdToTalk
    case tapToStartStop

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .holdToTalk:
            return "Press to Dictate"
        case .tapToStartStop:
            return "Toggle Recording"
        }
    }

    var shortDescription: String {
        switch self {
        case .holdToTalk:
            return "Press and hold to record, release to finish."
        case .tapToStartStop:
            return "Press once to start, then press the shortcut again to stop."
        }
    }

    var showsLockIndicator: Bool {
        self == .tapToStartStop
    }
}

struct DoublePressLatch: Equatable, Sendable {
    let maxInterval: TimeInterval
    private(set) var previousTapTime: TimeInterval?

    init(maxInterval: TimeInterval = 0.38) {
        self.maxInterval = maxInterval
    }

    mutating func registerTap(at time: TimeInterval) -> Bool {
        if let previousTapTime {
            let interval = time - previousTapTime
            if interval >= 0, interval <= maxInterval {
                self.previousTapTime = nil
                return true
            }
        }
        previousTapTime = time
        return false
    }

    mutating func reset() {
        previousTapTime = nil
    }
}

enum DictationQuickTapDecision: Equatable, Sendable {
    case none
    case startToggleRecording
    case stopToggleRecording
}

struct DictationQuickTapGesture: Equatable, Sendable {
    private var latch = DoublePressLatch()

    mutating func register(
        state: DictationSessionState,
        activeTriggerMode: DictationTriggerMode?,
        at time: TimeInterval
    ) -> DictationQuickTapDecision {
        if state == .listening, activeTriggerMode == .tapToStartStop {
            latch.reset()
            return .stopToggleRecording
        }

        guard state == .idle || isError(state) else {
            latch.reset()
            return .none
        }

        guard latch.registerTap(at: time) else { return .none }
        latch.reset()
        return .startToggleRecording
    }

    mutating func reset() {
        latch.reset()
    }

    private func isError(_ state: DictationSessionState) -> Bool {
        if case .error = state { return true }
        return false
    }
}

struct AudioChunk: Sendable {
    var isPreroll = false
    let samples: [Float]
    let frameCount: Int
    let sampleRate: Double
}

enum WhisperModelOption: String, CaseIterable, Identifiable, Sendable {
    case tinyEnglish
    case baseEnglish
    case smallEnglish
    case mediumEnglish
    case largeV3

    var id: String { rawValue }

    // The legacy Medium preference has always used the Small payload.
    var recognitionModel: Self { self == .mediumEnglish ? .smallEnglish : self }

    var displayName: String {
        switch self {
        case .tinyEnglish:
            return "Tiny English"
        case .baseEnglish:
            return "Base English"
        case .smallEnglish:
            return "Small English"
        case .mediumEnglish:
            return "Medium English"
        case .largeV3:
            return "Large v3 Turbo"
        }
    }

    var shortLabel: String {
        switch self {
        case .tinyEnglish:
            return "tiny.en"
        case .baseEnglish:
            return "base.en"
        case .smallEnglish:
            return "small.en"
        case .mediumEnglish:
            return "medium.en"
        case .largeV3:
            return "large-v3"
        }
    }

    var approximateSize: String {
        switch self {
        case .tinyEnglish:
            return "~75 MB"
        case .baseEnglish:
            return "~140 MB"
        case .smallEnglish:
            return "~460 MB"
        case .mediumEnglish:
            return "~1.5 GB"
        case .largeV3:
            return "~626 MB"
        }
    }

    var qualityDescriptor: String {
        switch self {
        case .tinyEnglish:
            return "Fastest"
        case .baseEnglish:
            return "Balanced"
        case .smallEnglish:
            return "Precise"
        case .mediumEnglish:
            return "High"
        case .largeV3:
            return "High accuracy"
        }
    }
}

enum WhisperDecodingMode: String, CaseIterable, Identifiable, Sendable {
    case greedy
    case beamSearch

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .greedy:
            return "Greedy"
        case .beamSearch:
            return "Beam Search"
        }
    }

    var shortLabel: String {
        switch self {
        case .greedy:
            return "greedy"
        case .beamSearch:
            return "beam"
        }
    }

    // Retain the existing coarse analytics values. A quality choice only
    // changes the decoder's search effort, never the user's selected model.
    var qualityEventValue: String { self == .beamSearch ? "mostAccurate" : "fast" }

    var productLabel: String {
        switch self {
        case .greedy:
            return "Fast"
        case .beamSearch:
            return "Accurate"
        }
    }
}

enum FillerWordPolicy: String, CaseIterable, Identifiable, Sendable {
    case preserve
    case remove

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .preserve:
            return "Literal"
        case .remove:
            return "Cleaned"
        }
    }

    var description: String {
        switch self {
        case .preserve:
            return "Keep conversational fillers such as um and uh."
        case .remove:
            return "Remove unambiguous fillers such as um and uh."
        }
    }
}

enum SpeechPauseBehavior: String, CaseIterable, Identifiable, Sendable {
    case wait, prepare, preview

    var id: Self { self }

    var title: String {
        switch self {
        case .wait: return "Wait until I finish"
        case .prepare: return "Prepare quietly"
        case .preview: return "Show previews"
        }
    }
}

struct TranscriptionConfiguration: Equatable, Sendable {
    var model: WhisperModelOption = .baseEnglish
    var decodingMode: WhisperDecodingMode = .greedy
    var fillerWordPolicy: FillerWordPolicy = .preserve
    var keepContext: Bool = true
    var trimSilence: Bool = true
    var normalizeAudio: Bool = true
    var livePreviewEnabled: Bool = false
    // Independent from permission to put an unfinished transcript on screen.
    var prepareLargeSpeechDuringPauses = false

    var speechPauseBehavior: SpeechPauseBehavior {
        get {
            if livePreviewEnabled { return .preview }
            return model == .largeV3 && prepareLargeSpeechDuringPauses ? .prepare : .wait
        }
        set {
            livePreviewEnabled = newValue == .preview
            prepareLargeSpeechDuringPauses = newValue == .prepare
        }
    }

    var canPrepareLargeSpeech: Bool {
        model == .largeV3 && trimSilence && speechPauseBehavior != .wait
    }

    var tapStopsOnNextKeyPress: Bool = false
    var appAwarePolishingEnabled: Bool = true
    var resolveSpokenCorrections = false
    var pressEnterCommandEnabled: Bool = false
    var pressEnterCommandPhrase: String = DictationCommandPhrase.defaultValue
    var vocabularyText: String = ""
    var currentVocabularyEnabled = true

    var summary: String {
        "\(model.shortLabel) • \(decodingMode.shortLabel) • " +
        fillerWordPolicy.rawValue + " • " +
        (keepContext ? "context" : "isolated") + " • " +
        (trimSilence ? "trim" : "raw") + " • " +
        (normalizeAudio ? "normalize" : "natural")
    }
}

enum DictationCommandPhrase {
    static let defaultValue = "press enter"
    static let maximumLength = 48

    static func sanitizedForStorage(_ phrase: String) -> String {
        let singleLine = phrase
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        return String(singleLine.prefix(maximumLength))
    }

    static func normalizedWords(_ phrase: String) -> [Substring] {
        phrase.split(whereSeparator: \.isWhitespace)
    }
}

struct DictationCommandInterpretation: Equatable, Sendable {
    let text: String
    let shouldPressReturn: Bool
}

enum DictationCommandInterpreter {
    private static let literalCue = #"""
    (?x)\b(?:
        (?:not|never|don['’]t|do\s+not|cannot|can['’]t|shouldn['’]t|avoid)
            (?:\s+(?:to|ever|actually|accidentally|just|yet|please|also|automatically)){0,3}
        |(?:the\s+)?(?:words?|phrase|shortcut|command|trigger)(?:\s+is)?
        |(?:say|type|write|spell|dictate|quote|literally)
        |(?:how|why|when|where)\s+(?:do|can|would|should)\s+(?:i|we|you)
    )$
    """#

    static func interpret(
        _ text: String,
        pressEnterEnabled: Bool,
        commandPhrase: String = DictationCommandPhrase.defaultValue
    ) -> DictationCommandInterpretation {
        let phraseWords = DictationCommandPhrase.normalizedWords(commandPhrase)
        let escapedPhrase = phraseWords
            .map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: #"\s+"#)
        let trailingCommandPattern =
            #"(?:[\s,;:—-]+|^)"# + escapedPhrase + #"[\s.!?]*$"#

        guard pressEnterEnabled,
              !phraseWords.isEmpty,
              let commandRange = text.range(
                of: trailingCommandPattern,
                options: [.regularExpression, .caseInsensitive]
              ) else {
            return DictationCommandInterpretation(
                text: text,
                shouldPressReturn: false
            )
        }

        let command = NSRange(commandRange, in: text)
        guard !SpokenLiteralSpans.ranges(in: text).contains(where: {
            NSIntersectionRange($0, command).length > 0
        }) else { return .init(text: text, shouldPressReturn: false) }
        let payload = String(text[..<commandRange.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // A terminal phrase can be the object of a warning or an example.
        // Limit the check to the immediately preceding clause so earlier
        // negative statements don't cancel a separate explicit command.
        let tail = String(payload.suffix(128))
        if text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
            || tail.range(of: literalCue, options: [.regularExpression, .caseInsensitive]) != nil {
            return DictationCommandInterpretation(text: text, shouldPressReturn: false)
        }
        return DictationCommandInterpretation(text: payload, shouldPressReturn: true)
    }
}

struct DictationTargetApplication: Equatable, Sendable {
    let bundleIdentifier: String
    let displayName: String

    init(bundleIdentifier: String, displayName: String) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
    }

    init?(runningApplication application: NSRunningApplication?) {
        guard let application,
              let bundleIdentifier = application.bundleIdentifier,
              !bundleIdentifier.isEmpty else {
            return nil
        }

        self.bundleIdentifier = bundleIdentifier
        self.displayName = application.localizedName ?? bundleIdentifier
    }
}

enum TerminalApplication {
    static let bundleIdentifiers: Set<String> = [
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "dev.warp.warp-stable",
        "com.github.wez.wezterm",
        "com.mitchellh.ghostty"
    ]

    static func matches(bundleIdentifier: String) -> Bool {
        bundleIdentifiers.contains(bundleIdentifier.lowercased())
    }
}

enum AppAwarePolishProfile: String, Sendable {
    case general
    case messaging
    case writing
    case code
}

struct AppAwarePolishResult: Equatable, Sendable {
    let text: String
    let insertionSuffix: String
    let profile: AppAwarePolishProfile

    var insertionText: String {
        text.isEmpty ? "" : text + insertionSuffix
    }
}

struct AppAwareTextPolisher {
    static func apply(
        to text: String,
        configuration: TranscriptionConfiguration,
        targetApplication: DictationTargetApplication?
    ) -> AppAwarePolishResult {
        let profile = Self.profile(for: targetApplication)
        let baseText = hasCleanSpacing(text) ? text :
            SpokenLiteralSpans.transformProse(in: text, cleanInlineWhitespace)
                .trimmingCharacters(in: .whitespacesAndNewlines)

        guard configuration.appAwarePolishingEnabled else {
            return AppAwarePolishResult(
                text: baseText,
                insertionSuffix: baseText.isEmpty ? "" : " ",
                profile: .general
            )
        }

        switch profile {
        case .messaging, .code:
            return AppAwarePolishResult(text: baseText, insertionSuffix: "", profile: profile)
        case .writing:
            let polishedText = addSentencePunctuationIfNeeded(to: baseText)
            return AppAwarePolishResult(text: polishedText, insertionSuffix: polishedText.isEmpty ? "" : " ", profile: profile)
        case .general:
            return AppAwarePolishResult(text: baseText, insertionSuffix: baseText.isEmpty ? "" : " ", profile: profile)
        }
    }

    static func profile(for targetApplication: DictationTargetApplication?) -> AppAwarePolishProfile {
        guard let targetApplication else { return .general }
        let bundleIdentifier = targetApplication.bundleIdentifier.lowercased()

        if matches(bundleIdentifier, exact: codeBundleIdentifiers, fragments: codeBundleFragments) {
            return .code
        }

        if matches(bundleIdentifier, exact: messagingBundleIdentifiers, fragments: messagingBundleFragments) {
            return .messaging
        }

        if matches(bundleIdentifier, exact: writingBundleIdentifiers, fragments: writingBundleFragments) {
            return .writing
        }

        return .general
    }

    private static let messagingBundleIdentifiers: Set<String> = [
        "com.apple.mobilesms",
        "com.tinyspeck.slackmacgap",
        "com.hnc.discord",
        "com.microsoft.teams",
        "com.microsoft.teams2",
        "net.whatsapp.whatsapp",
        "org.whispersystems.signal-desktop",
        "ru.keepcoder.telegram",
        "com.facebook.archon"
    ]

    private static let messagingBundleFragments = [
        "slack",
        "discord",
        "teams",
        "whatsapp",
        "telegram",
        "signal",
        "messenger"
    ]

    private static let writingBundleIdentifiers: Set<String> = [
        "com.apple.mail",
        "com.microsoft.outlook",
        "com.microsoft.word",
        "com.apple.notes",
        "com.apple.textedit",
        "com.apple.iwork.pages",
        "com.ulyssesapp.mac",
        "net.shinyfrog.bear"
    ]

    private static let writingBundleFragments = [
        "mail",
        "outlook",
        "word",
        "pages",
        "notes",
        "textedit",
        "ulysses",
        "bear",
        "obsidian",
        "notion"
    ]

    private static let codeBundleIdentifiers: Set<String> = Set([
        "com.apple.dt.xcode",
        "com.microsoft.vscode",
        "com.todesktop.230313mzl4w4u92",
        "com.sublimetext.4",
        "com.panic.nova"
    ]).union(TerminalApplication.bundleIdentifiers)

    private static let codeBundleFragments = [
        "xcode",
        "vscode",
        "cursor",
        "terminal",
        "iterm",
        "warp",
        "wezterm",
        "ghostty",
        "sublime",
        "jetbrains",
        "intellij",
        "pycharm",
        "webstorm",
        "zed",
        "nova",
        "bbedit"
    ]

    private static func matches(_ bundleIdentifier: String, exact: Set<String>, fragments: [String]) -> Bool {
        exact.contains(bundleIdentifier) || fragments.contains { bundleIdentifier.contains($0) }
    }

    // Speech normally arrives with single spaces. Unless a shortcut or
    // another edit changed that, cleaning cannot modify even a literal span.
    private static func hasCleanSpacing(_ text: String) -> Bool {
        var previousSpace = true
        for scalar in text.unicodeScalars {
            if scalar == " " {
                if previousSpace { return false }
                previousSpace = true
            } else {
                if scalar.value < 32 || (scalar.value > 127 && CharacterSet.whitespacesAndNewlines.contains(scalar)) {
                    return false
                }
                previousSpace = false
            }
        }
        return !previousSpace
    }

    private static func cleanInlineWhitespace(in text: String) -> String {
        text
            .components(separatedBy: .newlines)
            .map { line in
                line
                    .replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
            }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func addSentencePunctuationIfNeeded(to text: String) -> String {
        guard !text.contains("\n") else { return text }
        guard text.split(maxSplits: 3, whereSeparator: \.isWhitespace).count >= 4 else { return text }
        guard let lastScalar = text.unicodeScalars.last else { return text }

        let terminalPunctuation = CharacterSet(charactersIn: ".!?;:)]}\"'")
        if terminalPunctuation.contains(lastScalar) {
            return text
        }

        if CharacterSet.letters.union(.decimalDigits).contains(lastScalar) {
            return text + "."
        }

        return text
    }
}

struct AudioCaptureSessionMetrics: Sendable {
    let duration: TimeInterval
    let frameCount: Int
    let sampleRate: Double
    let speechDetected: Bool
    let speechFrameCount: Int
    let peakLevel: Double
    var firstAudioUptime: UInt64?
    var firstSignalUptime: UInt64?

    /// Report an exactly flat input separately from a quiet room. Never
    /// infer a device fault from a low level or a recognition failure.
    func hasNoInputSignal(interrupted: Bool) -> Bool {
        !interrupted && !speechDetected && peakLevel == 0 && duration >= Self.shortPress
    }

    private static let shortPress: TimeInterval = 0.8

    /// A quick release can be intentional. Never drop a short spoken word
    /// or hide a device interruption merely because the capture was brief.
    func isSilentTap(interrupted: Bool) -> Bool {
        !speechDetected && !interrupted && duration < Self.shortPress
    }
}

/// Offsets refer to cleaned transcript text. No parallel copy of the transcript
/// or audio is retained. Times bound decoder input or a region separated
/// by a confirmed pause. They are never individual word timestamps.
struct TranscriptAudioWindow: Codable, Equatable, Sendable {
    enum CodingKeys: String, CodingKey {
        case startUTF8, endUTF8, startTime, endTime
    }

    let startUTF8: Int
    let endUTF8: Int
    let startTime: TimeInterval
    let endTime: TimeInterval

    struct AlignedWord {
        let text: String
        let start: Double
        let end: Double
        let probability: Float
    }

    // WhisperKit alignment is an estimate. Refine a saved recording only
    // inside a known decoder window, between sentences where both words
    // are reliable and the centre of the gap is measurably quiet. Keep
    // the original window if text or ordering cannot be proved.
    static func separatedByPauses(
        text: String, start: Double, end: Double, words: [AlignedWord], audio: [Float]
    ) -> [(text: String, seek: Double?)] {
        let original: [(text: String, seek: Double?)] = [(text, start)]
        let rate = 16_000.0
        guard words.count > 1, start >= 0, end <= Double(audio.count) / rate, end > start,
              words.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines).utf8
                .elementsEqual(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        else { return original }

        var pieces = [(text: String, seek: Double?)]()
        var seek = start
        var part = ""
        var previous: AlignedWord?
        for word in words {
            guard word.start >= (previous?.end ?? start), word.end > word.start, word.end <= end,
                  !word.text.isEmpty else { return original }
            if let before = previous, word.start - before.end >= 2,
               (0.5...1).contains(before.probability), (0.5...1).contains(word.probability),
               let last = before.text.last, ".!?。！？".contains(last), word.text.first?.isWhitespace == true {
                let middle = (before.end + word.start) / 2
                let frame = Int((middle * rate).rounded())
                let centre = audio[(frame - 5_600)..<(frame + 5_600)]
                // Hold at least one second of context on either side. A
                // short burst must not disappear into a low average level.
                if centre.allSatisfy({ abs($0) < 0.015 }),
                   centre.reduce(0.0, { $0 + Double($1) * Double($1) }) < 0.003 * 0.003 * Double(centre.count) {
                    pieces.append((part, seek))
                    seek = middle
                    part = ""
                }
            }
            part.append(word.text)
            previous = word
        }
        guard !pieces.isEmpty else { return original }
        pieces.append((part, seek))
        return pieces
    }

    static func index(
        chunks: [(text: String, seek: Double?)], cleaned: String,
        leadingFrames: Int, processedFrames: Int, sampleRate: Double
    ) -> [Self]? {
        guard chunks.count > 1, leadingFrames >= 0, processedFrames > 0,
              sampleRate.isFinite, sampleRate > 0 else { return nil }
        let offset = Double(leadingFrames) / sampleRate
        let duration = Double(processedFrames) / sampleRate
        var output = [Self]()
        var rebuilt = ""
        var cursor = 0
        for i in chunks.indices {
            let next = i + 1
            let limit = next < chunks.count ? chunks[next].seek : duration
            guard let start = chunks[i].seek, let end = limit, start.isFinite, end.isFinite,
                  start >= 0, end > start, end <= duration else { return nil }
            let text = chunks[i].text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if !rebuilt.isEmpty { rebuilt.append(" "); cursor += 1 }
            let upper = cursor + text.utf8.count
            output.append(Self(startUTF8: cursor, endUTF8: upper, startTime: offset + start, endTime: offset + end))
            rebuilt.append(text)
            cursor = upper
        }
        guard output.count > 1, rebuilt.utf8.elementsEqual(cleaned.utf8) else { return nil }
        return output
    }
}

struct FinalTranscript: Sendable, Equatable {
    let rawText: String
    let cleanedText: String
    let duration: TimeInterval
    var reusedPreview = false
    var audioWindows: [TranscriptAudioWindow]? = nil
}

struct PreviewTranscript: Sendable, Equatable {
    let confirmedText: String
    let unconfirmedText: String

    // This value is read for every level update but changes only at a pause.
    let composedText: String

    let isExcerpt: Bool
    // Multiple requests can share one exact decoder input. A cached answer
    // remains displayable but cannot confirm its own words.
    let hypothesisID: UUID?

    init(confirmedText: String, unconfirmedText: String, isExcerpt: Bool = false, hypothesisID: UUID? = nil) {
        self.isExcerpt = isExcerpt
        self.hypothesisID = hypothesisID
        self.confirmedText = confirmedText
        self.unconfirmedText = unconfirmedText
        composedText = confirmedText.isEmpty ? unconfirmedText :
            (unconfirmedText.isEmpty ? confirmedText : confirmedText + " " + unconfirmedText)
    }

    /// Compare the entire byte prefix, including repeated words. A tab,
    /// nonbreaking space or line break also separates words. Punctuation
    /// introduced by formatting remains a change to the last visible token.
    func retainedPrefix(in final: String) -> Bool? {
        guard !isExcerpt, !confirmedText.isEmpty else { return nil }
        let bytes = final.utf8
        guard bytes.starts(with: confirmedText.utf8) else { return false }
        let end = bytes.index(bytes.startIndex, offsetBy: confirmedText.utf8.count)
        if end == bytes.endIndex { return true }
        guard let boundary = String.Index(end, within: final) else { return false }
        return final[boundary].isWhitespace
    }

    /// Display agreement only. Each new hypothesis replaces the whole previous
    /// one, including any formerly stable words that the decoder has revised.
    func updating(with text: String, hypothesisID: UUID? = nil) -> Self {
        let unconfirmed = Self(confirmedText: "", unconfirmedText: text, hypothesisID: hypothesisID)
        guard !isExcerpt else { return unconfirmed }
        if let hypothesisID, self.hypothesisID == hypothesisID {
            return composedText.utf8.elementsEqual(text.utf8) ? self : unconfirmed
        }
        let previous = composedText.split(separator: " ", omittingEmptySubsequences: false)
        let latest = text.split(separator: " ", omittingEmptySubsequences: false)
        var shared = 0
        for (old, new) in zip(previous, latest) {
            guard !new.isEmpty, old.utf8.elementsEqual(new.utf8) else { break }
            shared += 1
        }
        guard shared > 0 else { return unconfirmed }
        let prefix = latest.prefix(shared).joined(separator: " ")
        let tail = latest.dropFirst(shared).joined(separator: " ")
        if tail.isEmpty && shared < latest.count { return unconfirmed }
        return Self(confirmedText: prefix, unconfirmedText: tail, hypothesisID: hypothesisID)
    }
}

/// Deliberately separate from Codable history, exports and provider context.
struct DictationOriginal {
    static let lifetime: Duration = .seconds(120)
    let itemID: UUID
    let deadline: ContinuousClock.Instant
    private let words: String
    private let formatted: String
    private var preparedComparison: ScribeDraftComparison?

    init?(recognized: String?, item: TranscriptHistoryItem, now: ContinuousClock.Instant = .now) {
        guard !item.isComposeResult,
              let words = recognized?.trimmingCharacters(in: .whitespacesAndNewlines),
              !words.isEmpty, !words.utf8.elementsEqual(item.text.utf8) else { return nil }
        formatted = item.text
        self.words = words
        itemID = item.id
        deadline = now + Self.lifetime
    }

    func read(for id: UUID, now: ContinuousClock.Instant = .now) -> String? {
        guard id == itemID, now < deadline else { return nil }
        return words
    }

    private func matches(_ item: TranscriptHistoryItem, now: ContinuousClock.Instant) -> Bool {
        !item.isComposeResult && read(for: item.id, now: now) != nil
            && item.text.utf8.elementsEqual(formatted.utf8)
    }

    mutating func prepareComparison(for item: TranscriptHistoryItem, now: ContinuousClock.Instant = .now) {
        guard preparedComparison == nil, matches(item, now: now) else { return }
        preparedComparison = .init(dictationID: itemID, recognized: words, formatted: formatted)
    }

    func comparison(for item: TranscriptHistoryItem, now: ContinuousClock.Instant = .now) -> ScribeDraftComparison? {
        matches(item, now: now) ? preparedComparison : nil
    }

    func restoredText(for item: TranscriptHistoryItem, selection: Set<Int>,
                      now: ContinuousClock.Instant = .now) -> String? {
        guard let text = comparison(for: item, now: now)?.restoring(selection),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}

/// Historical delivery information only. Copy always uses the unchanged text.
enum DictationDeliveryNotice: String, Codable, Sendable {
    case interrupted, notInserted, checkEditor, clipboardOnly, returnSkipped
    case eventsPosted, cursorAdvanced

    // Offered recovery can copy a selected suffix, never repost it automatically.
    var offersRemainder: Bool { self == .checkEditor || self == .eventsPosted || self == .returnSkipped }
    var needsCopyReview: Bool { self == .interrupted || offersRemainder }
    var needsAttention: Bool { self == .notInserted || needsCopyReview }

    var title: String {
        switch self {
        case .interrupted: return "Recording interrupted · Review partial transcript"
        case .notInserted: return "Not inserted · Review before copying"
        case .eventsPosted: return "Keys sent · Cursor position unavailable"
        case .cursorAdvanced: return "Typing finished · Text not verified"
        case .checkEditor: return "Insertion uncertain · Check before pasting"
        case .clipboardOnly: return "Copied to clipboard only"
        case .returnSkipped: return "Return skipped · Check the original field"
        }
    }
}

/// A failed continuation check proves that the suffix was never posted.
/// The preceding key events may or may not have reached the editor.
struct DictationUnsentText: Equatable, Sendable {
    let precedingContext: String
    let remainder: String
    let postedUTF16: Int

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.postedUTF16 == rhs.postedUTF16
            && lhs.precedingContext.utf8.elementsEqual(rhs.precedingContext.utf8)
            && lhs.remainder.utf8.elementsEqual(rhs.remainder.utf8)
    }

    init?(text: String, postedUTF16: Int?) {
        guard let count = postedUTF16, count > 0, count < text.utf16.count,
              let cut = String.Index(text.utf16.index(text.utf16.startIndex, offsetBy: count), within: text),
              text.indices.contains(cut) else { return nil }
        let tail = text[cut...]
        self.postedUTF16 = count
        precedingContext = String(text[..<cut].suffix(36))
        remainder = String(tail)
    }
}

struct TranscriptHistoryItem: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let text: String
    let createdAt: Date
    let analyticsSessionID: String?
    /// Present only when `text` is the final Compose result. Optionality keeps
    /// history written by earlier Cadence builds backward-compatible.
    let composeOriginalText: String?
    // Preserve unknown status values when opening history from a newer build.
    // Decoding an unfamiliar enum case must never invalidate the entire list.
    private var deliveryNoticeCode: String?
    var stoppedAfterUTF16: Int?
    var unsentText: DictationUnsentText? {
        guard deliveryNotice == .checkEditor else { return nil }
        return DictationUnsentText(text: text, postedUTF16: stoppedAfterUTF16)
    }
    var deliveryNotice: DictationDeliveryNotice? {
        get { deliveryNoticeCode.flatMap(DictationDeliveryNotice.init(rawValue:)) }
        set { deliveryNoticeCode = newValue?.rawValue }
    }

    init(
        id: UUID = UUID(),
        text: String,
        createdAt: Date = .now,
        analyticsSessionID: String? = nil,
        composeOriginalText: String? = nil
    ) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.analyticsSessionID = analyticsSessionID
        self.composeOriginalText = composeOriginalText
    }

    var copyActionTitle: String {
        if isComposeResult { return "Copy composed text" }
        return deliveryNotice == .interrupted ? "Copy partial transcript" : "Copy transcript"
    }

    var isComposeResult: Bool {
        composeOriginalText != nil
    }
}

/// One in-memory undo slot. A token from a stale menu cannot undo a newer
/// addition, even if someone has recreated exactly the same dictionary.
struct VocabularyChange {
    let id = UUID()
    private let before: String
    private let after: String
    let spelling: String
    let applicationID: String?

    init(before: String, after: String, applicationID: String?, movedSpelling: String? = nil) {
        self.before = before
        self.after = after
        self.applicationID = applicationID
        let line = after.suffix(from: after.lastIndex(where: \.isNewline).map { after.index(after: $0) } ?? after.startIndex)
        let prefix = applicationID.map { "[app=\($0)] " } ?? ""
        spelling = movedSpelling ?? String(line.dropFirst(prefix.count))
    }

    func restoring(_ displayedID: UUID, current: String) -> String? {
        guard id == displayedID, after.utf8.elementsEqual(current.utf8) else { return nil }
        return before
    }
}

struct VocabularyEntry: Equatable, Sendable {
    let canonical: String
    let aliases: [String]

    var applicationID: String? = nil

    static func parseList(from text: String, bundleIdentifier: String? = nil) -> [VocabularyEntry] {
        text
            .split(whereSeparator: \.isNewline)
            .compactMap { rawLine in
                var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                var scope: String?
                // A partial or invalid scope must never turn into a global alias.
                if line.hasPrefix("["), line.dropFirst().drop(while: { $0.isWhitespace })
                    .prefix(while: { $0.isLetter }).lowercased() == "app" {
                    guard line.prefix(5).lowercased() == "[app=",
                          let end = line.firstIndex(of: "]"),
                          let bundleIdentifier, !bundleIdentifier.isEmpty,
                          String(line[line.index(line.startIndex, offsetBy: 5)..<end]) == bundleIdentifier
                    else { return nil }
                    scope = bundleIdentifier
                    line = String(line[line.index(after: end)...]).trimmingCharacters(in: .whitespaces)
                }
                guard !line.isEmpty else { return nil }
                let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines)
                }

                guard let canonical = parts.first, !canonical.isEmpty else {
                    return nil
                }

                let aliases = parts.count > 1
                    ? parts[1]
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    : []

                return VocabularyEntry(canonical: canonical, aliases: aliases, applicationID: scope)
            }
    }

    enum AdditionError: LocalizedError {
        case invalidSpelling, invalidAlias, invalidScope, duplicate, conflict(String)
        var errorDescription: String? {
            switch self {
            case .invalidSpelling: return "Enter a single spelling without a colon or app prefix."
            case .invalidAlias: return "Enter one spoken form without commas or line breaks."
            case .invalidScope: return "Choose an app with a valid identifier."
            case .duplicate: return "This spelling is already saved for that destination."
            case .conflict(let name): return "That wording already maps to “\(name)”. Edit the existing line below."
            }
        }
    }

    /// Encode exactly one entry in the existing user-editable format. Scoped
    /// overrides may differ from global ones, but peers must agree.
    static func adding(spelling: String, spoken: String, applicationID: String?, to existing: String) throws -> String {
        let name = spelling.trimmingCharacters(in: .whitespacesAndNewlines)
        let alias = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains(":"), !name.contains(where: \.isNewline),
              !name.hasPrefix("[") else { throw AdditionError.invalidSpelling }
        guard !alias.contains(","), !alias.contains(where: \.isNewline) else { throw AdditionError.invalidAlias }
        if let applicationID, !validApplicationID(applicationID) { throw AdditionError.invalidScope }
        let aliases = alias.isEmpty || alias.lowercased() == name.lowercased() ? [] : [alias]
        try validateDestination(name: name, aliases: aliases, applicationID: applicationID, existing: existing)
        let scope = applicationID.map { "[app=\($0)] " } ?? ""
        let line = scope + name + (aliases.isEmpty ? "" : ": " + alias)
        let separator = existing.isEmpty || existing.last?.isNewline == true ? "" : "\n"
        return existing + separator + line
    }

    fileprivate static func validApplicationID(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-")
        }
    }

    fileprivate static func validateDestination(name: String, aliases: [String], applicationID: String?,
                                                existing: String) throws {
        let keys = Set(([name] + aliases).map { $0.lowercased() })
        var known = Set<String>()
        for entry in parseList(from: existing, bundleIdentifier: applicationID) where entry.applicationID == applicationID {
            let words = Set(([entry.canonical] + entry.aliases).map { $0.lowercased() })
            guard !keys.isDisjoint(with: words) else { continue }
            guard name.utf8.elementsEqual(entry.canonical.utf8) else { throw AdditionError.conflict(entry.canonical) }
            known.formUnion(words)
        }
        guard !keys.isSubset(of: known) else { throw AdditionError.duplicate }
    }

    static func promptHint(from text: String) -> String {
        parseList(from: text)
            .flatMap { [$0.canonical] + $0.aliases }
            .joined(separator: ", ")
    }
}

/// A scope edit is pinned to the exact source bytes. Only the prefix on
/// the selected line changes. Preserve alias spelling, whitespace and CRLF.
struct VocabularyScopeRule: Identifiable {
    let id: Int
    let entry: VocabularyEntry
    let spelling: String
    private let source: String
    private let prefix: Range<String.Index>

    enum EditError: LocalizedError {
        case stale, unchanged
        var errorDescription: String? {
            switch self {
            case .stale: return "The dictionary changed. Choose the spelling again."
            case .unchanged: return "Choose a different destination."
            }
        }
    }

    static func rules(in text: String) -> [Self] {
        text.split(whereSeparator: \.isNewline).enumerated().compactMap { index, line in
            let trimmed = line.drop(while: \.isWhitespace)
            guard !trimmed.isEmpty else { return nil }
            var scope: String?
            var body = trimmed
            if trimmed.first == "[" {
                guard trimmed.prefix(5).lowercased() == "[app=", let end = trimmed.firstIndex(of: "]") else { return nil }
                let identifier = String(trimmed.dropFirst(5).prefix(while: { $0 != "]" }))
                guard VocabularyEntry.validApplicationID(identifier) else { return nil }
                scope = identifier
                body = trimmed[trimmed.index(after: end)...].drop(while: \.isWhitespace)
            }
            guard body.first != "[",
                  let entry = VocabularyEntry.parseList(from: String(line), bundleIdentifier: scope).first,
                  entry.applicationID == scope else { return nil }
            return Self(id: index, entry: entry, spelling: String(body), source: text,
                        prefix: trimmed.startIndex..<body.startIndex)
        }
    }

    func moving(to destination: String?, current: String) throws -> String {
        guard current.utf8.elementsEqual(source.utf8) else { throw EditError.stale }
        guard destination != entry.applicationID else { throw EditError.unchanged }
        if let destination, !VocabularyEntry.validApplicationID(destination) {
            throw VocabularyEntry.AdditionError.invalidScope
        }
        try VocabularyEntry.validateDestination(name: entry.canonical, aliases: entry.aliases,
                                                applicationID: destination, existing: source)
        let replacement = destination.map { "[app=\($0)] " } ?? ""
        return source.replacingCharacters(in: prefix, with: replacement)
    }
}

struct VocabularyPostProcessor {
    typealias Editor = @Sendable (String) -> String

    static func apply(
        to text: String, configuration: TranscriptionConfiguration, bundleIdentifier: String? = nil
    ) -> String {
        guard let edit = proseEditor(configuration: configuration, bundleIdentifier: bundleIdentifier) else { return text }
        return SpokenLiteralSpans.transformProse(in: text, edit)
    }

    static func proseEditor(
        configuration: TranscriptionConfiguration, bundleIdentifier: String? = nil
    ) -> Editor? {
        let entries = VocabularyEntry.parseList(from: configuration.vocabularyText, bundleIdentifier: bundleIdentifier)
        let current = configuration.currentVocabularyEnabled ? CurrentSpeechVocabulary.shared : nil
        guard current != nil || !entries.isEmpty || configuration.fillerWordPolicy == .remove else { return nil }
        let vocabulary = VocabularyMatcher(entries)
        let fillerPolicy = configuration.fillerWordPolicy
        return { prose in
            vocabulary.replace(in: applyFillerWordPolicy(to: prose, policy: fillerPolicy), current: current)
        }
    }

    struct VocabularyMatcher: Sendable {
        private let expression: NSRegularExpression?
        private let names: [String: Set<String>]

        init(_ entries: [VocabularyEntry]) {
            var global: [String: Set<String>] = [:]
            var scoped: [String: Set<String>] = [:]
            for entry in entries {
                for word in [entry.canonical] + entry.aliases {
                    let key = word.lowercased()
                    if entry.applicationID == nil { global[key, default: []].insert(entry.canonical) }
                    else { scoped[key, default: []].insert(entry.canonical) }
                }
            }
            global.merge(scoped) { _, local in local }
            names = global
            // Include ambiguous phrases so a shorter alias cannot rewrite part of one.
            let alternatives = global.keys.sorted { $0.utf16.count > $1.utf16.count }
                .map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
            let boundary = #"[\p{L}\p{M}\p{N}_]"#
            expression = alternatives.isEmpty ? nil : try? NSRegularExpression(
                pattern: "(?<!\(boundary))(?:\(alternatives))(?!\(boundary))", options: [.caseInsensitive]
            )
        }

        func forEachReplacement(in text: String, within region: NSRange,
                                _ visit: (Range<String.Index>, String) -> Void) {
            guard let expression else { return }
            for match in expression.matches(in: text, range: region) {
                guard let range = Range(match.range, in: text),
                      let choices = names[text[range].lowercased()],
                      choices.count == 1, let name = choices.first else { continue }
                visit(range, name)
            }
        }

        func replace(in text: String, current: CurrentSpeechVocabulary? = nil) -> String {
            guard let expression else { return current?.format(text) ?? text }
            // Match personal forms against the original words. Neither a
            // saved replacement nor an ambiguous personal alias can be
            // reinterpreted by the built-in vocabulary, even in a longer name.
            let matches = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
            guard !matches.isEmpty else { return current?.format(text) ?? text }
            var ranges: [NSRange] = []
            var replacements: [NSRange: String] = [:]
            for match in matches {
                guard let range = Range(match.range, in: text) else { continue }
                ranges.append(match.range)
                if let choices = names[text[range].lowercased()], choices.count == 1 {
                    replacements[match.range] = choices.first
                }
            }
            return SpokenLiteralSpans.transformProse(
                in: text, protectedRanges: ranges, replacements: replacements
            ) { part in current?.format(part) ?? part }
        }
    }

    private static func applyFillerWordPolicy(to text: String, policy: FillerWordPolicy) -> String {
        guard policy == .remove else { return text }

        // "I mean" between facts can reverse a date or amount. Only remove
        // it as a comma-delimited lead-in. Likewise keep "Do you know …".
        let pattern = #"(?i)(?<![\p{L}\p{N}_])(?:um|uh|erm|ah)(?![\p{L}\p{N}_])\s*,?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let stripped = regex.stringByReplacingMatches(
            in: text,
            options: [],
            range: NSRange(text.startIndex..., in: text),
            withTemplate: ""
        )

        return stripped
            .replacingOccurrences(of: #"(?i)^\s*(?:i mean|you know)\s*,\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "(^|\\s)[,]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: ",\\s*([,.!?;:])", with: "$1", options: .regularExpression)
            .replacingOccurrences(
                of: ",\\s+(?=(?:a|an|the|this|that|these|those|i|you|we|they|he|she|it)\\b)",
                with: " ",
                options: .regularExpression
            )
            .replacingOccurrences(of: "\\s+([,.;:!?])", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: ",\\s*,+", with: ", ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum HUDVisualState: Equatable {
    case idle
    case recording(triggerMode: DictationTriggerMode, showsHint: Bool)
    case scribeRecording
    case preparingModel
    case transcribing
    case scribeTranscribing
    case scribed
    case inserting
    case copying
    case copied
    case keysSent
    case returnSent
    case success
    case cancelled
    case error(message: String)

    var representsCapture: Bool {
        switch self {
        case .recording, .scribeRecording: true
        default: false
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .idle:
            return "Cadence is ready"
        case .recording(let triggerMode, _):
            return triggerMode == .tapToStartStop ? "Continuous dictation is listening" : "Dictation is listening"
        case .scribeRecording:
            return "Compose is listening"
        case .preparingModel:
            return "Preparing the speech model"
        case .transcribing:
            return "Transcribing dictation"
        case .scribeTranscribing:
            return "Transcribing for Compose"
        case .scribed:
            return "Compose draft ready"
        case .inserting:
            return "Inserting dictation"
        case .copying:
            return "Copying dictation"
        case .copied:
            return "Dictation copied"
        case .keysSent:
            return "Keystrokes sent. Cursor position unavailable."
        case .returnSent:
            return "Return key sent. Submission unconfirmed."
        case .success:
            return "Dictation finished"
        case .cancelled:
            return "Dictation cancelled"
        case .error(let message):
            return message
        }
    }

    var accessibilityHint: String? {
        switch self {
        case .recording(.tapToStartStop, _):
            return "Press the Dictation shortcut again to finish."
        case .recording(.holdToTalk, _):
            return "Release the shortcut to finish dictating."
        case .scribeRecording:
            return "Press the Compose shortcut again when you finish speaking."
        default:
            return nil
        }
    }
}

enum HUDMetrics {
    static let idleHitSize = NSSize(width: 44, height: 44)
    static let idleMarkSize = NSSize(width: 44, height: 38)
    static let screenInset: CGFloat = 16
    static let panelHeight: CGFloat = 44
    static let expandedTraySize = NSSize(width: 240, height: panelHeight)
    static let pillHeight: CGFloat = 38
    static let compactWidth: CGFloat = 280
    static let holdHintWidth: CGFloat = 360
    static let statusWidth: CGFloat = 340
    static let subtitleSize = NSSize(width: 320, height: 36)
    static let subtitleGap: CGFloat = 8
    static let waveformWidth: CGFloat = 112
    static let waveformHeight: CGFloat = 28
    static let waveformBarWidth: CGFloat = 3
    static let waveformBarGap: CGFloat = 3
    // Deliberately subordinate to the 38 pt listening pill, but close enough
    // in height to read as a companion surface instead of a tiny badge.
    static let lockIndicatorSize = NSSize(width: 32, height: 32)
    static let lockIndicatorGap: CGFloat = 5
}

enum HUDContentSizing {
    static let preparingStatusText = "Preparing…"
    static let horizontalPadding: CGFloat = 12
    static let iconSize: CGFloat = 16
    static let iconNameGap: CGFloat = 4
    // Reserve a separate slot on the activity side of the name. Finishing
    // without edits must not move the app icon or resize the listening pill.
    static let writingCueSize: CGFloat = 12
    static let writingCueExtent = writingCueSize + iconNameGap
    static let contentGap: CGFloat = 8
    static let applicationNameCharacterLimit = 14
    static let applicationNameMinimumWidth: CGFloat = 28
    static let applicationNameMaximumWidth: CGFloat = 84
    static let statusTextMaximumWidth: CGFloat = 120

    /// One symbol and a short label share a fixed slot. Only the longest
    /// labels use the condensed system face, so the destination never shifts.
    struct Feedback: Equatable {
        let label: String
        let symbol: String
        var condensed = false
        var needsReview = false
    }

    static let feedbackSymbolWidth: CGFloat = 13
    static let feedbackGap: CGFloat = 5

    static func feedback(for message: String) -> Feedback {
        switch message {
        case "No speech",
             "No voice detected — try again",
             "Nothing was captured. Check your microphone and try again.":
            return Feedback(label: "No speech", symbol: "waveform")
        case "Getting speech recognition ready…":
            return Feedback(label: "Getting ready", symbol: "hourglass")
        case "Microphone access is needed":
            return Feedback(label: "Mic access", symbol: "mic")
        case CadenceError.audioInputUnavailable.localizedDescription:
            return Feedback(label: "No mic signal", symbol: "mic.slash", needsReview: true)
        case "Couldn’t copy that — try again":
            return Feedback(label: "Copy failed", symbol: "doc.on.doc", needsReview: true)
        case "The destination changed — try again":
            return Feedback(label: "App changed", symbol: "macwindow.on.rectangle")
        case "Cadence needs permission to continue":
            return Feedback(label: "Permission", symbol: "key")
        case CadenceError.insertionInterrupted.localizedDescription, "Check insertion":
            return Feedback(label: "Check editor", symbol: "text.magnifyingglass", needsReview: true)
        case CadenceError.returnSkipped.localizedDescription:
            return Feedback(label: "Return skipped", symbol: "return")
        case CadenceError.selectionMoved.localizedDescription:
            return Feedback(label: "Not inserted", symbol: "character.cursor.ibeam")
        case CadenceError.clipboardChanged.localizedDescription:
            return Feedback(label: "Clipboard changed", symbol: "clipboard", condensed: true)
        case CadenceError.partialDictation.localizedDescription, "Audio was interrupted — record again":
            return Feedback(label: "Audio interrupted", symbol: "waveform.slash", condensed: true, needsReview: true)
        case CadenceError.fieldVerificationFailed.localizedDescription:
            return Feedback(label: "Check field", symbol: "cursorarrow.click")
        case CadenceError.secureDictationTarget.localizedDescription:
            return Feedback(label: "Secure field", symbol: "lock")
        case "Draft not inserted":
            return Feedback(label: "Not inserted", symbol: "doc.text")
        default:
            return Feedback(label: "Try again", symbol: "arrow.clockwise")
        }
    }

    static func compactErrorText(for message: String) -> String {
        feedback(for: message).label
    }

    static func applicationNameWidth(_ name: String) -> CGFloat {
        if name.count > applicationNameCharacterLimit {
            return applicationNameMaximumWidth
        }
        let capped = String(name.prefix(applicationNameCharacterLimit))
        return min(
            applicationNameMaximumWidth,
            max(applicationNameMinimumWidth, measuredWidth(capped, size: 10, weight: .medium))
        )
    }

    private static let holdHintWidth = measuredWidth("Release to stop", size: 11, weight: .medium)

    static func width(for presentation: HUDPresentation, nameWidth: CGFloat) -> CGFloat {
        if presentation.visualState == .idle {
            return presentation.isExpanded ? HUDMetrics.expandedTraySize.width : HUDMetrics.idleHitSize.width
        }
        // All processing, feedback and completion states retain the recording
        // footprint. Only the hold-to-talk instruction needs additional room.
        let destination = iconSize + iconNameGap + nameWidth + writingCueExtent
        let active = horizontalPadding * 2 + destination + contentGap + HUDMetrics.waveformWidth
        if case .recording(triggerMode: .holdToTalk, showsHint: true) = presentation.visualState {
            return ceil(active + contentGap + holdHintWidth)
        }
        return ceil(active)
    }

    private static func measuredWidth(
        _ text: String,
        size: CGFloat,
        weight: NSFont.Weight
    ) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}

struct HUDMotionTuning: Equatable, Sendable {
    static let `default` = HUDMotionTuning(
        pillResponse: 0.34,
        micFadeOutDuration: 0.12,
        appCueFadeInDuration: 0.18,
        waveformFadeInDuration: 0.24
    )

    var pillResponse: TimeInterval
    var micFadeOutDuration: TimeInterval
    var appCueFadeInDuration: TimeInterval
    var waveformFadeInDuration: TimeInterval
}

/// A short, display-only envelope. Retain numbers for the meter, never the
/// microphone buffer. The recognizer and its speech gate keep their own input.
struct HUDWaveformEnvelope: Equatable, Sendable {
    let levels: [Double]
    let duration: TimeInterval
    let liveLevel: Double

    init?(chunk: AudioChunk, level: Double) {
        guard !chunk.isPreroll, !chunk.samples.isEmpty, chunk.sampleRate.isFinite,
              chunk.sampleRate > 0, level.isFinite else { return nil }
        let span = Double(chunk.samples.count) / chunk.sampleRate
        guard span.isFinite, span > 0, span <= 0.25 else { return nil }
        // A tap on a 48 kHz Mac can cover 100 ms even when we request a
        // smaller buffer. Extract its changes in energy before discarding it.
        let count = max(1, min(chunk.samples.count, Int((span * 120).rounded())))
        var powers = [Double]()
        powers.reserveCapacity(count)
        var total = 0.0
        for window in 0..<count {
            let start = window * chunk.samples.count / count
            let end = (window + 1) * chunk.samples.count / count
            var power = 0.0
            for index in start..<end {
                let value = Double(chunk.samples[index])
                if value.isFinite { power += value * value }
            }
            total += power
            powers.append(power / Double(end - start))
        }
        let mean = total / Double(chunk.samples.count)
        let gain = mean > 0 ? max(0, min(1, level)) : 0
        // Keep the user's sensitivity and the existing immediate attack. A
        // fourth root puts sub-window power on the meter's amplitude scale.
        levels = mean > 0 ? powers.map { min(1, gain * sqrt(sqrt($0 / mean))) } : powers
        duration = span
        liveLevel = gain
    }
}

/// The front bar responds to the newest tap immediately. Time flows through
/// the other fifteen bars on the display clock, independent of callback size.
/// There is only one active interval, so delayed callbacks never queue a replay.
struct HUDWaveformHistory {
    private struct Point {
        var time: TimeInterval
        let level: Double
    }

    private static let spacing: TimeInterval = 0.05
    private var points = [Point]()
    private var duration: TimeInterval = 0
    private var elapsed: TimeInterval = 0
    private var liveLevel = 0.0
    private(set) var isActive = false

    mutating func receive(_ envelope: HUDWaveformEnvelope) {
        // Move the origin to this tap to keep precision even in a long session.
        // The extra point at the left edge supports interpolation.
        let shift = duration
        if shift > 0 {
            let cutoff = shift - 16 * Self.spacing
            points.removeFirst(points.prefix { $0.time < cutoff }.count)
            for i in points.indices { points[i].time -= shift }
        }
        duration = envelope.duration
        elapsed = 0
        liveLevel = envelope.liveLevel
        let step = duration / Double(envelope.levels.count)
        for (i, level) in envelope.levels.enumerated() {
            points.append(Point(time: Double(i + 1) * step, level: level))
        }
        // Also bound the history for unusually small hardware callbacks.
        if points.count > 160 { points.removeFirst(points.count - 160) }
        isActive = points.contains { $0.level > 0 }
    }

    mutating func advance(by delta: TimeInterval) {
        guard isActive, delta.isFinite, delta > 0 else { return }
        elapsed += delta
        // A stalled device must never leave the last utterance moving.
        if elapsed >= duration + 0.12 { self = Self() }
    }

    var bars: [Double] {
        var values = [Double](repeating: 0, count: 16)
        guard isActive else { return values }
        let now = min(elapsed, duration)
        var next = 0
        for bar in 0..<15 {
            let time = now - Double(15 - bar) * Self.spacing
            while next < points.count && points[next].time < time { next += 1 }
            guard next < points.count else { break }
            let right = points[next]
            let left = next > 0 ? points[next - 1] : Point(time: right.time - 1.0 / 120, level: 0)
            let t = max(0, min(1, (time - left.time) / max(0.000_001, right.time - left.time)))
            values[bar] = left.level + (right.level - left.level) * t
        }
        values[15] = liveLevel
        return values
    }
}

enum HUDMotion {
    static let waveformAttackRate = -log(0.6) * 60
    // Settle promptly after speech, while keeping a slightly softer fall than rise.
    static let waveformReleaseRate = -log(0.72) * 60
    static let stableTolerance = 0.001
    static let activationSweepDuration: TimeInterval = 0.42
    static let foregroundTravelDistance: CGFloat = 10

    private static let waveformCharacter = [
        0.76, 1.00, 0.68, 0.91, 0.61, 0.84, 0.72, 0.96,
        0.65, 0.88, 0.74, 0.98, 0.63, 0.82, 0.70, 0.93
    ]
    private static let waveformResponseCharacter = [
        0.86, 1.08, 0.92, 1.16, 0.81, 1.02, 0.89, 1.12,
        0.84, 1.05, 0.94, 1.14, 0.79, 1.00, 0.88, 1.10
    ]

    static func smoothProgress(elapsed: TimeInterval, duration: TimeInterval) -> Double {
        guard duration > 0 else { return 1 }
        let progress = max(0, min(1, elapsed / duration))
        // Smootherstep keeps both velocity and acceleration continuous at the
        // endpoints, which prevents a visible catch as a width morph starts or
        // settles into a newly measured pill size.
        return progress * progress * progress
            * (progress * (progress * 6 - 15) + 10)
    }

    static func interpolateWidth(from: CGFloat, to: CGFloat, progress: Double) -> CGFloat {
        let progress = CGFloat(max(0, min(1, progress)))
        return from + (to - from) * progress
    }

    static func activationSweepLevels(progress: Double, target: [Double]) -> [Double] {
        let progress = max(0, min(1, progress))
        let count = target.count
        guard count > 0 else { return [] }

        // Begin with a fully formed crest on the first bar. Starting the
        // Gaussian offscreen exposed only its thin tail before the pulse grew.
        let center = progress * Double(max(0, count - 1))
        let settle = smoothProgress(
            elapsed: max(0, progress - 0.82),
            duration: 0.18
        )
        let pulseStrength = 0.92 * (1 - settle)

        return target.enumerated().map { index, targetLevel in
            let distance = (Double(index) - center) / 1.18
            let primary = exp(-0.5 * distance * distance)
            let trailingDistance = (Double(index) - center + 2.15) / 0.92
            let trailingCrest = exp(-0.5 * trailingDistance * trailingDistance) * 0.28
            let character = waveformCharacter[index % waveformCharacter.count]
            let pulse = max(primary * character, trailingCrest) * pulseStrength
            return max(0, min(1, targetLevel * settle + pulse))
        }
    }

    static func characterizedWaveformLevels(_ levels: [Double]) -> [Double] {
        guard !levels.isEmpty else { return [] }
        return levels.enumerated().map { index, level in
            let left = levels[max(0, index - 1)]
            let right = levels[min(levels.count - 1, index + 1)]
            let localEnergy = max(0, min(1, level * 0.68 + left * 0.19 + right * 0.13))
            let character = waveformCharacter[index % waveformCharacter.count]
            return max(0, min(1, localEnergy * character))
        }
    }

    static func waveformResponseScale(forBar index: Int) -> Double {
        waveformResponseCharacter[index % waveformResponseCharacter.count]
    }

    static func incomingOpacity(
        for presentation: HUDPresentation,
        hasPreviousPresentation: Bool,
        elapsed: TimeInterval,
        duration: TimeInterval
    ) -> Double {
        guard hasPreviousPresentation else { return 1 }
        // The collapsed mic is the HUD's resting affordance. Keeping it fully
        // visible during the return transition avoids a final-frame cross-fade
        // race that can otherwise leave the icon transparent after collapse.
        if presentation.visualState == .idle, !presentation.isExpanded {
            return 1
        }
        return smoothProgress(elapsed: elapsed, duration: duration)
    }

    static func collapsingContentOpacity(
        elapsed: TimeInterval,
        pillResponse: TimeInterval
    ) -> Double {
        let duration = min(0.14, pillResponse * 0.42)
        return 1 - smoothProgress(elapsed: elapsed, duration: duration)
    }
}

/// The two lines travel as one strip, clipped to the activity slot. Their
/// baselines stay apart even when both are visible on the same display tick.
enum HUDStatusContentTransition {
    static func offsets(elapsed: TimeInterval, retiringMeter: Bool) -> (outgoing: CGFloat, incoming: CGFloat) {
        let spacing: CGFloat = retiringMeter ? 22 : 18
        let outgoing = -spacing * CGFloat(incomingOpacity(elapsed: elapsed))
        return (outgoing, outgoing + spacing)
    }

    static func outgoingOpacity(elapsed: TimeInterval) -> Double {
        1 - incomingOpacity(elapsed: elapsed)
    }

    static func incomingOpacity(elapsed: TimeInterval) -> Double {
        let t = min(1, max(0, elapsed / HUDActiveContentTransition.duration))
        // A short line change needs less acceleration than opening the pill.
        return t * t * (3 - 2 * t)
    }

    static func checkmarkScale(elapsed: TimeInterval) -> Double {
        0.9 + 0.1 * incomingOpacity(elapsed: elapsed)
    }
}

enum HUDActiveContentTransition {
    static let duration: TimeInterval = 0.18

    static func outgoingOpacity(elapsed: TimeInterval) -> Double {
        // Keep the old content visible while its replacement arrives. Separate
        // fade-out/fade-in schedules left both nearly invisible mid-transition.
        1 - incomingOpacity(elapsed: elapsed)
    }

    static func incomingOpacity(elapsed: TimeInterval) -> Double {
        HUDMotion.smoothProgress(
            elapsed: elapsed,
            duration: duration
        )
    }

    static func isActive(_ presentation: HUDPresentation) -> Bool {
        presentation.visualState != .idle
    }

    static func shouldDefer(
        current: HUDPresentation,
        requested: HUDPresentation,
        isReplacementAnimating: Bool
    ) -> Bool {
        guard isReplacementAnimating,
              current != requested,
              isActive(current),
              isActive(requested) else {
            return false
        }
        // A new recording is direct user feedback and must never wait behind a
        // processing label. Processing/terminal updates may coalesce while the
        // current short replacement completes.
        return !requested.visualState.representsCapture
    }
}

enum HUDApplicationCueTransition {
    static func usesStableStatusContainer(
        current: HUDVisualState,
        previous: HUDVisualState?
    ) -> Bool {
        // A stopped recording leaves only a settling meter in the same slot.
        // Keep its destination in place as the first status arrives, too.
        isStatus(current) && previous != .idle
    }

    static func keepsCueStable(
        from previous: HUDVisualState,
        to current: HUDVisualState
    ) -> Bool {
        usesStableStatusContainer(current: current, previous: previous)
    }

    private static func isStatus(_ state: HUDVisualState) -> Bool {
        switch state {
        case .idle, .recording, .scribeRecording:
            return false
        case .preparingModel, .transcribing, .scribeTranscribing, .scribed,
             .inserting, .copying,
             .copied, .keysSent, .returnSent, .success, .cancelled, .error:
            return true
        }
    }
}

enum HUDTerminalTiming {
    static func displayMilliseconds(for visualState: HUDVisualState) -> Int {
        guard case .error(let message) = visualState else { return 900 }
        return min(6_000, max(1_500, 650 + message.count * 55))
    }
}

struct HUDCornerRadii: Equatable {
    let topLeading: CGFloat
    let bottomLeading: CGFloat
    let bottomTrailing: CGFloat
    let topTrailing: CGFloat
}

enum HUDPosition: String, CaseIterable, Equatable {
    case bottomCenter
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    static var allCases: [HUDPosition] {
        [.topLeft, .topRight, .bottomLeft, .bottomCenter, .bottomRight]
    }

    var accessibilityName: String {
        switch self {
        case .bottomCenter: "Bottom center"
        case .bottomRight: "Bottom right"
        case .topLeft: "Top left"
        case .topRight: "Top right"
        case .bottomLeft: "Bottom left"
        }
    }

    var cornerRadii: HUDCornerRadii {
        let radius: CGFloat = 22
        return HUDCornerRadii(
            topLeading: radius,
            bottomLeading: radius,
            bottomTrailing: radius,
            topTrailing: radius
        )
    }

    func visibleMarkFrame(in panelFrame: NSRect) -> NSRect {
        let markSize = HUDMetrics.idleMarkSize
        let origin = NSPoint(
            x: panelFrame.midX - markSize.width / 2,
            y: panelFrame.midY - markSize.height / 2
        )
        return NSRect(origin: origin, size: markSize)
    }

    func origin(screenFrame: NSRect, visibleFrame: NSRect, hudSize: NSSize) -> NSPoint {
        let inset = HUDMetrics.screenInset
        switch self {
        case .bottomCenter:
            return NSPoint(
                x: screenFrame.midX - hudSize.width / 2,
                y: visibleFrame.minY + inset
            )
        case .bottomRight:
            return NSPoint(x: visibleFrame.maxX - hudSize.width - inset, y: visibleFrame.minY + inset)
        case .topLeft:
            return NSPoint(x: visibleFrame.minX + inset, y: visibleFrame.maxY - hudSize.height - inset)
        case .topRight:
            return NSPoint(x: visibleFrame.maxX - hudSize.width - inset, y: visibleFrame.maxY - hudSize.height - inset)
        case .bottomLeft:
            return NSPoint(x: visibleFrame.minX + inset, y: visibleFrame.minY + inset)
        }
    }

    static func nearest(to point: NSPoint, screenFrame: NSRect, visibleFrame: NSRect, hudSize: NSSize) -> HUDPosition {
        var best = HUDPosition.bottomRight
        var bestDistance = CGFloat.infinity
        for position in HUDPosition.allCases {
            let origin = position.origin(screenFrame: screenFrame, visibleFrame: visibleFrame, hudSize: hudSize)
            let center = NSPoint(x: origin.x + hudSize.width / 2, y: origin.y + hudSize.height / 2)
            let dx = point.x - center.x
            let dy = point.y - center.y
            let distance = sqrt(dx * dx + dy * dy)
            if distance < bestDistance {
                bestDistance = distance
                best = position
            }
        }
        return best
    }
}

/// One recording's first live waveform draw. It has no callback into the UI,
/// no audio and no identity that could be reused by another recording.
final class LiveWaveformDrawing: Equatable, @unchecked Sendable {
    private let lock = NSLock()
    private var firstDraw: UInt64?

    static func == (lhs: LiveWaveformDrawing, rhs: LiveWaveformDrawing) -> Bool { lhs === rhs }

    func record(at uptime: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        lock.withLock {
            if firstDraw == nil { firstDraw = uptime }
        }
    }

    func elapsed(since signal: UInt64?) -> UInt64? {
        lock.withLock {
            guard let signal, let firstDraw, firstDraw >= signal else { return nil }
            return firstDraw - signal
        }
    }
}

/// Content-free capture identity shared by the status item, bar and notch.
/// Only a live source may produce one. A pending request is not a recording.
enum RecordingIndicator: Equatable, Sendable {
    case dictation, compose, revision, memoryCommand, transcriptOnly
    case ending, microphoneCheck
    case meeting(MeetingCaptureSource)

    static func supplemental(ending: Bool, checking: Bool, microphone: Bool, systemAudio: Bool) -> Self? {
        if ending { return .ending }
        if checking { return .microphoneCheck }
        switch (microphone, systemAudio) {
        case (true, true): return .meeting(.microphoneAndSystemAudio)
        case (true, false): return .meeting(.microphone)
        case (false, true): return .meeting(.systemAudio)
        case (false, false): return nil
        }
    }

    var title: String {
        switch self {
        case .dictation: return "Recording dictation"
        case .compose: return "Recording Compose"
        case .revision: return "Recording revision"
        case .memoryCommand: return "Recording memory command"
        case .transcriptOnly: return "Recording words only"
        case .ending: return "Recording ending"
        case .microphoneCheck: return "Checking microphone"
        case .meeting(.microphone): return "Recording meeting · Microphone"
        case .meeting(.systemAudio): return "Recording meeting · System audio"
        case .meeting(.microphoneAndSystemAudio): return "Recording meeting · Microphone and system audio"
        }
    }

    var barTitle: String? {
        switch self {
        case .ending: return "Recording ending"
        case .microphoneCheck: return "Checking mic"
        case .meeting(.microphone): return "Recording · Mic"
        case .meeting(.systemAudio): return "Recording · System"
        case .meeting(.microphoneAndSystemAudio): return "Recording · Mic + System"
        default: return nil
        }
    }

    var controlHint: String? {
        switch self {
        case .ending: return "Stop or cancel the ending in the Cadence menu."
        case .microphoneCheck: return "Stop the microphone check in Cadence."
        case .meeting: return "Pause or stop the meeting in the Cadence menu."
        case .revision: return "Stop and refine, or cancel the revision."
        default: return nil
        }
    }
}

/// A possibility while speaking and an observed change after formatting are
/// distinct. Neither the audio nor another copy of the transcript is retained.
enum HUDWritingCue: Equatable, Sendable {
    case cleanupEnabled
    case composing
    case polished

    var explanation: String {
        switch self {
        case .cleanupEnabled: "Cleanup is on. Cadence may adjust spelling, punctuation or wording."
        case .composing: "Compose will draft text for review."
        case .polished: "Cadence polished the recognized text."
        }
    }

    static func dictation(_ configuration: TranscriptionConfiguration, hasShortcuts: Bool) -> Self? {
        configuration.appAwarePolishingEnabled || configuration.resolveSpokenCorrections
            || configuration.fillerWordPolicy == .remove || !configuration.vocabularyText.isEmpty
            || configuration.currentVocabularyEnabled || hasShortcuts ? .cleanupEnabled : nil
    }

    static func result(spoken: String, written: String) -> Self? {
        guard spoken != written else { return nil }
        let result = written.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty, result != spoken.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return nil
        }
        return .polished
    }
}

struct HUDState: Equatable {
    let visualState: HUDVisualState
    let subtitle: String
    let level: Double
    let waveformLevels: [Double]
    let isVisible: Bool
    let showsSubtitle: Bool
    var dictationPreview: PreviewTranscript? = nil
    var waveformDrawing: LiveWaveformDrawing? = nil
    var waveformEnvelope: HUDWaveformEnvelope? = nil
    var recordingIndicator: RecordingIndicator? = nil
    var writingCue: HUDWritingCue? = nil

    var showsControls: Bool {
        return false
    }

    static let idle = HUDState(
        visualState: .transcribing,
        subtitle: "",
        level: 0,
        waveformLevels: Array(repeating: 0, count: 16),
        isVisible: false,
        showsSubtitle: false
    )

    static let logoIdle = HUDState(
        visualState: .idle,
        subtitle: "",
        level: 0,
        waveformLevels: Array(repeating: 0, count: 16),
        isVisible: true,
        showsSubtitle: false
    )
}

enum HUDHideDuration: String, CaseIterable, Sendable {
    case tenMinutes
    case oneHour
    case untilNextSession

    var seconds: TimeInterval? {
        switch self {
        case .tenMinutes: return 600
        case .oneHour: return 3600
        case .untilNextSession: return nil
        }
    }

    var displayName: String {
        switch self {
        case .tenMinutes: "Hide for 10 minutes"
        case .oneHour: "Hide for 1 hour"
        case .untilNextSession: "Hide until next session"
        }
    }
}

enum HotkeyAction: String, CaseIterable, Identifiable, Sendable {
    case holdToTalk
    case tapToStartStop
    case scribe

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .holdToTalk:
            return "Press to Dictate"
        case .tapToStartStop:
            return "Toggle Recording"
        case .scribe:
            return "Compose"
        }
    }

    var shortDescription: String {
        switch self {
        case .holdToTalk:
            return "Hold to dictate, or double-press the same shortcut to lock recording. Function (fn) is the default."
        case .tapToStartStop:
            return "Press once to start, then press the shortcut again to stop. Use 2 or more keys total."
        case .scribe:
            return "Open Compose to draft, respond, or edit. Use 2 or more keys total."
        }
    }

    var dictationTriggerMode: DictationTriggerMode? {
        switch self {
        case .holdToTalk:
            return .holdToTalk
        case .tapToStartStop:
            return .tapToStartStop
        case .scribe:
            return nil
        }
    }

    func supports(_ shortcut: HotkeyConfiguration) -> Bool {
        switch self {
        case .holdToTalk:
            return shortcut.componentCount <= 2
        case .tapToStartStop:
            return shortcut.componentCount >= 2
        case .scribe:
            return shortcut.componentCount >= 2
        }
    }

    var shortcutRuleDescription: String {
        switch self {
        case .holdToTalk:
            return "Use at most 2 keys total."
        case .tapToStartStop:
            return "Use at least 2 keys total."
        case .scribe:
            return "Use at least 2 keys total."
        }
    }
}

struct HotkeyConfiguration: Equatable, Sendable {
    static let modifierOnlyKeyCode = UInt32.max

    var keyCode: UInt32
    var carbonModifiers: UInt32
    var keyDisplay: String
    var sidedModifierKeyCodes: Set<UInt16> = []

    var displayName: String {
        let modifiers = modifierDisplayName
        guard !isModifierOnly else {
            return modifiers.isEmpty ? "Shortcut" : modifiers
        }
        return modifiers.isEmpty ? keyDisplay : "\(modifiers) + \(keyDisplay)"
    }

    var symbolDisplayName: String {
        let parts = symbolParts
        return parts.isEmpty ? "Shortcut" : parts.joined(separator: " ")
    }

    var symbolParts: [String] {
        var parts = modifierSymbolParts
        if !isModifierOnly && !keyDisplay.isEmpty { parts.append(Self.symbolKeyName(for: keyDisplay)) }
        return parts
    }

    var requiresSpecificModifierSides: Bool {
        !sidedModifierKeyCodes.isEmpty
    }

    private var modifierDisplayName: String {
        if !sidedModifierKeyCodes.isEmpty {
            var parts = sidedModifierKeyCodes
                .sorted { Self.modifierSortOrder(for: $0) < Self.modifierSortOrder(for: $1) }
                .map(Self.sidedModifierDisplayName)
            if carbonModifiers & UInt32(kEventKeyModifierFnMask) != 0 { parts.insert("Fn", at: 0) }
            return parts.joined(separator: " + ")
        }

        return Self.modifierDisplayName(for: carbonModifiers)
    }

    private var modifierSymbolParts: [String] {
        if !sidedModifierKeyCodes.isEmpty {
            var parts = sidedModifierKeyCodes
                .sorted { Self.modifierSortOrder(for: $0) < Self.modifierSortOrder(for: $1) }
                .map(Self.sidedModifierSymbolName)
            if carbonModifiers & UInt32(kEventKeyModifierFnMask) != 0 { parts.insert("fn", at: 0) }
            return parts
        }

        var parts: [String] = []
        if carbonModifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
        if carbonModifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
        if carbonModifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
        if carbonModifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }
        if carbonModifiers & UInt32(kEventKeyModifierFnMask) != 0 { parts.append("fn") }
        return parts
    }

    var isEmpty: Bool {
        keyDisplay.isEmpty && carbonModifiers == 0
    }

    var isModifierOnly: Bool {
        keyCode == Self.modifierOnlyKeyCode
    }

    var componentCount: Int {
        carbonModifiers.nonzeroBitCount + (isModifierOnly ? 0 : 1)
    }

    func conflicts(with other: HotkeyConfiguration) -> Bool {
        keyCode == other.keyCode &&
            carbonModifiers == other.carbonModifiers &&
            sidedModifierKeyCodes == other.sidedModifierKeyCodes
    }

    func matches(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, activeModifierKeyCodes: Set<UInt16>) -> Bool {
        guard !isModifierOnly, self.keyCode == UInt32(keyCode) else { return false }
        guard Self.carbonModifiers(for: modifiers) == carbonModifiers else { return false }
        guard !requiresSpecificModifierSides else {
            return sidedModifierKeyCodes.isSubset(of: activeModifierKeyCodes)
        }
        return true
    }

    func matches(modifiers: NSEvent.ModifierFlags, activeModifierKeyCodes: Set<UInt16>) -> Bool {
        let carbon = Self.carbonModifiers(for: modifiers)
        guard isModifierOnly, carbon == carbonModifiers, carbon != 0 else { return false }
        guard !requiresSpecificModifierSides else {
            return sidedModifierKeyCodes.isSubset(of: activeModifierKeyCodes)
        }
        return true
    }

    static let defaultHoldToTalk = HotkeyConfiguration(
        keyCode: modifierOnlyKeyCode,
        carbonModifiers: UInt32(kEventKeyModifierFnMask),
        keyDisplay: ""
    )

    static let defaultTapToStartStop = HotkeyConfiguration(
        keyCode: 49,
        carbonModifiers: UInt32(controlKey),
        keyDisplay: "Space",
        sidedModifierKeyCodes: [59]
    )

    static let defaultScribe = HotkeyConfiguration(
        keyCode: modifierOnlyKeyCode,
        carbonModifiers: UInt32(kEventKeyModifierFnMask) | UInt32(controlKey),
        keyDisplay: "",
        sidedModifierKeyCodes: [59]
    )

    static func from(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String?) -> HotkeyConfiguration {
        from(
            keyCode: keyCode,
            modifiers: modifiers,
            characters: characters,
            sidedModifierKeyCodes: []
        )
    }

    static func from(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        characters: String?,
        sidedModifierKeyCodes: Set<UInt16>
    ) -> HotkeyConfiguration {
        HotkeyConfiguration(
            keyCode: UInt32(keyCode),
            carbonModifiers: carbonModifiers(for: modifiers),
            keyDisplay: keyDisplay(for: keyCode, characters: characters),
            sidedModifierKeyCodes: sanitizedSidedModifierKeyCodes(sidedModifierKeyCodes, modifiers: modifiers)
        )
    }

    static func modifierOnly(modifiers: NSEvent.ModifierFlags) -> HotkeyConfiguration {
        modifierOnly(modifiers: modifiers, sidedModifierKeyCodes: [])
    }

    static func modifierOnly(
        modifiers: NSEvent.ModifierFlags,
        sidedModifierKeyCodes: Set<UInt16>
    ) -> HotkeyConfiguration {
        HotkeyConfiguration(
            keyCode: modifierOnlyKeyCode,
            carbonModifiers: carbonModifiers(for: modifiers),
            keyDisplay: "",
            sidedModifierKeyCodes: sanitizedSidedModifierKeyCodes(sidedModifierKeyCodes, modifiers: modifiers)
        )
    }

    static func carbonModifiers(for modifiers: NSEvent.ModifierFlags) -> UInt32 {
        var carbon: UInt32 = 0
        if modifiers.contains(.command) { carbon |= UInt32(cmdKey) }
        if modifiers.contains(.option) { carbon |= UInt32(optionKey) }
        if modifiers.contains(.control) { carbon |= UInt32(controlKey) }
        if modifiers.contains(.shift) { carbon |= UInt32(shiftKey) }
        if modifiers.contains(.function) { carbon |= UInt32(kEventKeyModifierFnMask) }
        return carbon
    }

    static func modifierDisplayName(for carbonModifiers: UInt32) -> String {
        var parts: [String] = []
        if carbonModifiers & UInt32(controlKey) != 0 { parts.append("Control") }
        if carbonModifiers & UInt32(optionKey) != 0 { parts.append("Option") }
        if carbonModifiers & UInt32(shiftKey) != 0 { parts.append("Shift") }
        if carbonModifiers & UInt32(cmdKey) != 0 { parts.append("Command") }
        if carbonModifiers & UInt32(kEventKeyModifierFnMask) != 0 { parts.append("Fn") }
        return parts.joined(separator: " + ")
    }

    static func symbolModifierDisplayName(for carbonModifiers: UInt32) -> String {
        var parts: [String] = []
        if carbonModifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
        if carbonModifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
        if carbonModifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
        if carbonModifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }
        if carbonModifiers & UInt32(kEventKeyModifierFnMask) != 0 { parts.append("fn") }
        return parts.joined(separator: " ")
    }

    static func symbolModifierDisplayName(for sidedModifierKeyCodes: Set<UInt16>, fallback carbonModifiers: UInt32) -> String {
        guard !sidedModifierKeyCodes.isEmpty else {
            return symbolModifierDisplayName(for: carbonModifiers)
        }

        var parts = sidedModifierKeyCodes
            .sorted { modifierSortOrder(for: $0) < modifierSortOrder(for: $1) }
            .map(sidedModifierSymbolName)
        if carbonModifiers & UInt32(kEventKeyModifierFnMask) != 0 { parts.insert("fn", at: 0) }
        return parts.joined(separator: " ")
    }

    static func updatedActiveModifierKeyCodes(
        _ activeModifierKeyCodes: Set<UInt16>,
        with event: NSEvent
    ) -> Set<UInt16> {
        updatedActiveModifierKeyCodes(activeModifierKeyCodes, flags: event.modifierFlags,
                                      changedKeyCode: event.keyCode)
    }

    // AppKit can deliver only the second edge of a chord across a focus change.
    // Prefer the current event's physical side bits. On keyboards that only
    // supply aggregate flags, retain the observed side for that family alone.
    private static let modifierSides: [(flag: NSEvent.ModifierFlags, left: UInt16, right: UInt16,
                                        leftMask: UInt, rightMask: UInt)] = [
        (.command, 55, 54, UInt(NX_DEVICELCMDKEYMASK), UInt(NX_DEVICERCMDKEYMASK)),
        (.option, 58, 61, UInt(NX_DEVICELALTKEYMASK), UInt(NX_DEVICERALTKEYMASK)),
        (.control, 59, 62, UInt(NX_DEVICELCTLKEYMASK), UInt(NX_DEVICERCTLKEYMASK)),
        (.shift, 56, 60, UInt(NX_DEVICELSHIFTKEYMASK), UInt(NX_DEVICERSHIFTKEYMASK))
    ]

    static func updatedActiveModifierKeyCodes(
        _ previous: Set<UInt16>, flags: NSEvent.ModifierFlags, changedKeyCode: UInt16?
    ) -> Set<UInt16> {
        var result = Set<UInt16>()
        for side in modifierSides where flags.contains(side.flag) {
            let left = flags.rawValue & side.leftMask != 0
            let right = flags.rawValue & side.rightMask != 0
            if left || right {
                if left { result.insert(side.left) }
                if right { result.insert(side.right) }
            } else {
                if previous.contains(side.left) || changedKeyCode == side.left { result.insert(side.left) }
                if previous.contains(side.right) || changedKeyCode == side.right { result.insert(side.right) }
            }
        }
        return result
    }

    static func activeSidedModifierKeyCodes(
        from activeModifierKeyCodes: Set<UInt16>,
        modifiers: NSEvent.ModifierFlags
    ) -> Set<UInt16> {
        sanitizedSidedModifierKeyCodes(activeModifierKeyCodes, modifiers: modifiers)
    }

    static func sidedModifierKeyCodes(from encoded: String?) -> Set<UInt16> {
        guard let encoded, !encoded.isEmpty else { return [] }
        return Set(encoded.split(separator: ",").compactMap { UInt16($0) })
    }

    static func encodedSidedModifierKeyCodes(_ keyCodes: Set<UInt16>) -> String {
        keyCodes.sorted().map(String.init).joined(separator: ",")
    }

    private static func sanitizedSidedModifierKeyCodes(
        _ keyCodes: Set<UInt16>,
        modifiers: NSEvent.ModifierFlags
    ) -> Set<UInt16> {
        let flags = modifiers.intersection([.command, .option, .control, .shift, .function])
        return Set(keyCodes.filter { keyCode in
            guard isSidedModifierKey(keyCode) else { return false }
            return flags.contains(modifierFlag(forSidedKeyCode: keyCode))
        })
    }

    private static func isSidedModifierKey(_ keyCode: UInt16) -> Bool {
        switch keyCode {
        case 54, 55, 56, 58, 59, 60, 61, 62:
            return true
        default:
            return false
        }
    }

    private static func modifierFlag(forSidedKeyCode keyCode: UInt16) -> NSEvent.ModifierFlags {
        modifierFlag(forKeyCode: keyCode) ?? []
    }

    static func modifierFlag(forKeyCode keyCode: UInt16) -> NSEvent.ModifierFlags? {
        switch keyCode {
        case 54, 55:
            return .command
        case 56, 60:
            return .shift
        case 58, 61:
            return .option
        case 59, 62:
            return .control
        case 63:
            return .function
        default:
            return nil
        }
    }

    private static func sidedModifierDisplayName(for keyCode: UInt16) -> String {
        switch keyCode {
        case 54:
            return "Right Command"
        case 55:
            return "Left Command"
        case 56:
            return "Left Shift"
        case 58:
            return "Left Option"
        case 59:
            return "Left Control"
        case 60:
            return "Right Shift"
        case 61:
            return "Right Option"
        case 62:
            return "Right Control"
        default:
            return "Modifier"
        }
    }

    private static func sidedModifierSymbolName(for keyCode: UInt16) -> String {
        switch keyCode {
        case 54:
            return "R⌘"
        case 55:
            return "L⌘"
        case 56:
            return "L⇧"
        case 58:
            return "L⌥"
        case 59:
            return "L⌃"
        case 60:
            return "R⇧"
        case 61:
            return "R⌥"
        case 62:
            return "R⌃"
        default:
            return "Mod"
        }
    }

    private static func modifierSortOrder(for keyCode: UInt16) -> Int {
        switch keyCode {
        case 59:
            return 10
        case 62:
            return 11
        case 58:
            return 20
        case 61:
            return 21
        case 56:
            return 30
        case 60:
            return 31
        case 55:
            return 40
        case 54:
            return 41
        default:
            return 100 + Int(keyCode)
        }
    }

    private static func keyDisplay(for keyCode: UInt16, characters: String?) -> String {
        if let characters {
            let trimmed = characters.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return prettyKeyName(for: trimmed)
            }
        }

        switch keyCode {
        case 36:
            return "Return"
        case 48:
            return "Tab"
        case 49:
            return "Space"
        case 51:
            return "Delete"
        case 53:
            return "Escape"
        case 123:
            return "Left Arrow"
        case 124:
            return "Right Arrow"
        case 125:
            return "Down Arrow"
        case 126:
            return "Up Arrow"
        default:
            return "Key \(keyCode)"
        }
    }

    private static func prettyKeyName(for text: String) -> String {
        switch text {
        case " ":
            return "Space"
        case "\r":
            return "Return"
        case "\t":
            return "Tab"
        case String(Character(UnicodeScalar(NSDeleteCharacter)!)):
            return "Delete"
        case String(Character(UnicodeScalar(NSEnterCharacter)!)):
            return "Enter"
        case String(Character(UnicodeScalar(0x1B)!)):
            return "Escape"
        default:
            return text.count == 1 ? text.uppercased() : text.capitalized
        }
    }

    private static func symbolKeyName(for text: String) -> String {
        switch text {
        case "Space":
            return "SPACE"
        case "Return":
            return "RETURN"
        case "Tab":
            return "TAB"
        case "Delete":
            return "DELETE"
        case "Escape":
            return "ESC"
        case "Left Arrow":
            return "←"
        case "Right Arrow":
            return "→"
        case "Down Arrow":
            return "↓"
        case "Up Arrow":
            return "↑"
        default:
            return text.uppercased()
        }
    }
}

struct HotkeyBinding: Equatable, Sendable, Identifiable {
    let action: HotkeyAction
    var isEnabled: Bool
    var shortcut: HotkeyConfiguration

    var id: String { action.rawValue }

    var displayName: String {
        shortcut.displayName
    }

    static let defaultHoldToTalk = HotkeyBinding(
        action: .holdToTalk,
        isEnabled: true,
        shortcut: .defaultHoldToTalk
    )

    static let defaultTapToStartStop = HotkeyBinding(
        action: .tapToStartStop,
        isEnabled: true,
        shortcut: .defaultTapToStartStop
    )

    static let defaultScribe = HotkeyBinding(
        action: .scribe,
        isEnabled: true,
        shortcut: .defaultScribe
    )
}

struct PermissionsSnapshot: Equatable {
    let microphoneGranted: Bool
    let accessibilityGranted: Bool
    let inputMonitoringGranted: Bool
    var screenRecordingGranted: Bool = false

    var allRequiredGranted: Bool {
        microphoneGranted && accessibilityGranted && inputMonitoringGranted
    }

    var missingRequiredPermissionNames: [String] {
        var names: [String] = []
        if !microphoneGranted {
            names.append("Microphone")
        }
        if !accessibilityGranted {
            names.append("Accessibility")
        }
        if !inputMonitoringGranted {
            names.append("Input Monitoring")
        }
        return names
    }

    var scribePermissionMessage: String? {
        let names = missingRequiredPermissionNames
        guard !names.isEmpty else { return nil }

        let list: String
        switch names.count {
        case 1:
            list = names[0]
        case 2:
            list = names.joined(separator: " and ")
        default:
            list = names.dropLast().joined(separator: ", ") + ", and " + names.last!
        }
        return "Allow \(list) access before using Compose."
    }
}

/// Reserve an attempt before touching the clipboard. Any reentrant copy or
/// archive replacement invalidates both the completion and its delayed expiry.
struct TranscriptCopyFeedback {
    enum Status: Equatable {
        case idle, copied, failed

        func title(_ action: String) -> String {
            switch self {
            case .idle: action
            case .copied: "Copied"
            case .failed: "Retry copy"
            }
        }

        var symbol: String {
            switch self {
            case .idle: "doc.on.doc"
            case .copied: "checkmark"
            case .failed: "arrow.clockwise"
            }
        }
    }

    private var itemID: UUID?
    private var generation: UUID?
    private var result: Status = .idle

    var isActive: Bool { generation != nil }
    func status(for id: UUID) -> Status { id == itemID ? result : .idle }

    mutating func begin(_ id: UUID) -> UUID {
        let token = UUID()
        itemID = id
        generation = token
        result = .idle
        return token
    }

    mutating func finish(_ token: UUID, copied: Bool) -> Bool {
        guard generation == token, result == .idle else { return false }
        result = copied ? .copied : .failed
        return true
    }

    mutating func expire(_ token: UUID) {
        guard generation == token else { return }
        self = TranscriptCopyFeedback()
    }
}

/// Core dictation setup is ordered; meeting-only access is requested contextually.
enum CorePermission: String, CaseIterable, Identifiable, Sendable {
    case microphone, accessibility, inputMonitoring
    var id: String { rawValue }
    var title: String {
        switch self {
        case .microphone: return "Microphone"
        case .accessibility: return "Accessibility"
        case .inputMonitoring: return "Input Monitoring"
        }
    }
    var purpose: String {
        switch self {
        case .microphone: return "Let Cadence hear you when you start a recording."
        case .accessibility: return "Let Cadence insert your words into the app you are using."
        case .inputMonitoring: return "Let your dictation shortcut work while another app is active."
        }
    }
    func isGranted(in snapshot: PermissionsSnapshot) -> Bool {
        switch self {
        case .microphone: return snapshot.microphoneGranted
        case .accessibility: return snapshot.accessibilityGranted
        case .inputMonitoring: return snapshot.inputMonitoringGranted
        }
    }
}

struct PermissionSetupProgress: Equatable {
    enum Phase: Equatable { case idle, requesting, waiting, notDetected, openFailed }
    private(set) var active: CorePermission?
    private(set) var phase: Phase = .idle

    func next(in snapshot: PermissionsSnapshot) -> CorePermission? {
        if let active, !active.isGranted(in: snapshot) { return active }
        return CorePermission.allCases.first { !$0.isGranted(in: snapshot) }
    }

    mutating func begin(_ permission: CorePermission, snapshot: PermissionsSnapshot) -> Bool {
        guard phase != .requesting, !permission.isGranted(in: snapshot) else { return false }
        active = permission
        phase = .requesting
        return true
    }

    mutating func waiting(opened: Bool = true) { phase = opened ? .waiting : .openFailed }
    mutating func notDetected() { if active != nil { phase = .notDetected } }
    mutating func reconcile(_ snapshot: PermissionsSnapshot) {
        guard let active, active.isGranted(in: snapshot) else { return }
        self.active = nil
        phase = .idle
    }
}
