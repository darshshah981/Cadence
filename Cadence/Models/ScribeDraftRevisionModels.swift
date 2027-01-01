import Foundation

/// Immutable lineage for a reviewable Compose draft. This binds a local draft
/// session to the action, captured target, and provider configuration that
/// produced it; it does not authorize any additional provider egress.
struct ScribeDraftRevisionOrigin: Equatable, Sendable {
    let actionID: UUID
    let captureID: UUID
    let target: ScribeTargetIdentity
    let providerActionIdentity: ScribeProviderActionIdentity?
}

/// The exact two messages a person can approve once. No capture, original
/// request, credentials or revision history are exposed to the view.
struct ScribeCloudRefinementPreview: Equatable, Identifiable, Sendable {
    let id: UUID
    let modelID: String
    let input: ProviderSafeScribeInput
}

/// Only the classification crosses into the two review views. Do not infer
/// a rewrite from the provider being enabled or the draft merely existing.
enum ScribeDraftLabel: Equatable, Sendable {
    case polished, yourWords, edited

    var title: String {
        switch self {
        case .polished: "Polished"
        case .yourWords: "Your words"
        case .edited: "Edited by you"
        }
    }

    var symbol: String {
        switch self {
        case .polished: "sparkles"
        case .yourWords: "quote.bubble"
        case .edited: "pencil"
        }
    }

    static func resolve(
        source: ScribeDraftRevisionSource?, spoken: String?, written: String, wordsOnly: Bool
    ) -> Self? {
        guard !written.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if source == .manualEdit { return .edited }
        if wordsOnly || source == .originalTranscript { return .yourWords }
        guard let spoken, !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return HUDWritingCue.result(spoken: spoken, written: written) == .polished ? .polished : .yourWords
    }
}

enum ScribeDraftRevisionSource: Equatable, Sendable {
    case originalTranscript
    case originalGeneration
    case voiceRefinement
    case manualEdit
}

/// A revision utterance is deliberately distinct from the original spoken
/// writing request. It is local session metadata until a later explicit
/// refinement-dispatch policy authorizes its use.
struct ScribeDraftRevisionInstruction: Equatable, Sendable {
    let id: UUID
    let utterance: String
}

struct ScribeDraftVersion: Equatable, Identifiable, Sendable {
    let id: UUID
    let ordinal: Int
    let text: String
    let source: ScribeDraftRevisionSource
    let revisionInstruction: ScribeDraftRevisionInstruction?
    // Store only the fields superseded on this branch. This survives eviction
    // of an older edit without replaying discarded words into later prompts.
    var overriddenDefaults: Set<ComposeWritingPreferenceField> = []
}

struct ScribeDraftRevisionToken: Equatable, Identifiable, Sendable {
    let id: UUID
    let sessionID: UUID
    let baseVersionID: UUID
    let origin: ScribeDraftRevisionOrigin
    let instruction: ScribeDraftRevisionInstruction
}

struct ScribeDraftRevisionSession: Equatable, Identifiable, Sendable {
    let id: UUID
    let origin: ScribeDraftRevisionOrigin
    let originalSpokenRequest: String
    let versions: [ScribeDraftVersion]
    let currentVersionIndex: Int

    var currentVersion: ScribeDraftVersion { versions[currentVersionIndex] }

    /// Never interpret an evicted or discarded ordinal as a position in the retained list.
    func earlierVersion(number: Int) -> ScribeDraftVersion? {
        versions.prefix(currentVersionIndex).first { $0.ordinal + 1 == number }
    }

    struct Navigation: Equatable, Sendable {
        let current: UUID
        let previous: UUID?
        let next: UUID?
    }

    var navigation: Navigation {
        let index = currentVersionIndex
        return Navigation(current: currentVersion.id,
                          previous: index > 0 ? versions[index - 1].id : nil,
                          next: index + 1 < versions.count ? versions[index + 1].id : nil)
    }
}

enum ScribeDraftRevisionError: Error, Equatable, Sendable {
    case unknownSession
    case originMismatch
    case wrongBaseVersion
    case unknownRevision
    case staleCompletion
    case emptyInstruction
}

/// A transient projection of the draft and its selected reference. Neither side
/// grants insertion authority. Copy and Insert still use the reviewed result.
struct ScribeDraftComparison: Equatable, Sendable {
    enum Source: Hashable, Sendable { case previous, transcript, revision(UUID) }

    struct Reference: Equatable, Identifiable, Sendable {
        let id: UUID
        let number: Int
        let source: ScribeDraftRevisionSource
    }

    struct Options: Equatable, Sendable {
        let versionID: UUID
        let hasPrevious: Bool
        let hasTranscript: Bool
        let olderDrafts: [Reference]

        func allows(_ source: Source) -> Bool {
            switch source {
            case .previous: hasPrevious
            case .transcript: hasTranscript
            case .revision(let id): olderDrafts.contains { $0.id == id }
            }
        }
    }

    let source: Source

    struct Run: Equatable, Sendable {
        var text: String
        let changed: Bool
    }

    let versionID: UUID
    let previous: [Run]
    let current: [Run]
    let highlightsChanges: Bool
    let figureChoices: [ScribeFigureRestoration.Choice]
    var canRestoreFigures: Bool { !figureChoices.isEmpty }

    func restoringFigures(selection: Set<Int>? = nil) -> String? {
        guard canRestoreFigures else { return nil }
        return ScribeFigureRestoration.previous(shorterOpening: false).proposal(
            previous: previous.map(\.text).joined(), current: current.map(\.text).joined(), selection: selection
        )?.text
    }

    struct Change: Equatable, Identifiable, Sendable {
        let id: Int
        let range: Range<Int>
        let earlier: String
        let now: String
        let context: String
    }

    private let currentTokens: [String]
    let changes: [Change]

    /// Rebuild in token order. Repeated words and canonically equivalent
    /// spellings never require a text search or a UTF-16 offset conversion.
    func restoring(_ selection: Set<Int>) -> String? {
        guard !selection.isEmpty, selection.allSatisfy(changes.indices.contains) else { return nil }
        var tokens = currentTokens
        for change in changes.reversed() where selection.contains(change.id) {
            tokens.replaceSubrange(change.range, with: [change.earlier])
        }
        return tokens.joined()
    }

    init?(session: ScribeDraftRevisionSession, versionID: UUID, source: Source = .previous) {
        let index = session.currentVersionIndex
        guard session.versions.indices.contains(index),
              session.currentVersion.id == versionID else { return nil }
        let new = session.currentVersion.text
        let old: String
        switch source {
        case .previous:
            guard index > 0 else { return nil }
            old = session.versions[index - 1].text
        case .revision(let id):
            guard let reference = session.versions.prefix(index).dropLast().first(where: { $0.id == id })
            else { return nil }
            old = reference.text
        case .transcript:
            old = session.originalSpokenRequest
            guard !old.isEmpty, !old.utf8.elementsEqual(new.utf8) else { return nil }
        }
        self.init(versionID: versionID, source: source, earlier: old, current: new)
    }

    init(dictationID: UUID, recognized: String, formatted: String) {
        self.init(versionID: dictationID, source: .transcript, earlier: recognized, current: formatted)
    }

    private init(versionID: UUID, source: Source, earlier old: String, current new: String) {
        self.versionID = versionID
        self.source = source
        if source != .transcript, old.utf8.count <= 8192, new.utf8.count <= 8192,
           old.contains(where: \.isNumber), new.contains(where: \.isNumber),
           let proposal = ScribeFigureRestoration.previous(shorterOpening: false).proposal(previous: old, current: new) {
            figureChoices = proposal.choices
        } else {
            figureChoices = []
        }
        // Keep interactive costs bounded even for completely unrelated versions.
        guard let left = Self.tokens(old), let right = Self.tokens(new),
              let edits = Self.edits(left, right) else {
            previous = [.init(text: old, changed: false)]
            current = [.init(text: new, changed: false)]
            changes = []
            currentTokens = []
            highlightsChanges = false
            return
        }
        previous = Self.runs(left, changes: edits.removed)
        current = Self.runs(right, changes: edits.added)
        highlightsChanges = true
        currentTokens = right
        changes = Self.alignedChanges(left, right, removed: edits.removed, added: edits.added)
    }

    private struct Edits {
        var removed = Set<Int>()
        var added = Set<Int>()
    }

    private static func edits(_ left: [String], _ right: [String]) -> Edits? {
        if max(left.count, right.count) > 256 {
            return sparseEdits(left, right)
        }
        var edits = Edits()
        for change in right.difference(from: left, by: { $0.utf8.elementsEqual($1.utf8) }) {
            switch change {
            case .remove(let index, _, _): edits.removed.insert(index)
            case .insert(let index, _, _): edits.added.insert(index)
            }
        }
        return edits
    }

    /// Bounded Myers search for small edits far apart in a long document.
    /// Retain only the furthest path on each diagonal (old index minus new
    /// index). A distance cap bounds path storage, and a separate comparison
    /// budget limits scanning repeated passages. Never return a partial diff.
    private static func sparseEdits(_ left: [String], _ right: [String]) -> Edits? {
        struct Path {
            var old = 0
            var new = 0
            var edits = Edits()
        }
        let limit = 48
        guard abs(left.count - right.count) <= limit else { return nil }
        var remaining = 32_768
        var frontier: [Int: Path] = [:]
        for distance in 0...limit {
            var next: [Int: Path] = [:]
            for diagonal in stride(from: -distance, through: distance, by: 2) {
                var path: Path
                if distance == 0 {
                    path = Path()
                } else {
                    let deletion = frontier[diagonal - 1].flatMap { $0.old < left.count ? $0 : nil }
                    let insertion = frontier[diagonal + 1].flatMap { $0.new < right.count ? $0 : nil }
                    if let down = insertion, down.old > (deletion?.old ?? -1) {
                        path = down
                        path.edits.added.insert(path.new)
                        path.new += 1
                    } else if let across = deletion {
                        path = across
                        path.edits.removed.insert(path.old)
                        path.old += 1
                    } else { continue }
                }
                while path.old < left.count, path.new < right.count {
                    guard remaining > 0 else { return nil }
                    remaining -= 1
                    guard left[path.old].utf8.elementsEqual(right[path.new].utf8) else { break }
                    path.old += 1
                    path.new += 1
                }
                if path.old == left.count, path.new == right.count { return path.edits }
                next[diagonal] = path
            }
            frontier = next
        }
        return nil
    }

    private static func alignedChanges(_ left: [String], _ right: [String],
                                       removed: Set<Int>, added: Set<Int>) -> [Change] {
        // Unchanged tokens align the two sides, including pure insertions and
        // deletions. Group adjacent edits separated only by punctuation or
        // space so, for example, both halves of a changed decimal travel together.
        let anchors = zip(left.indices.filter { !removed.contains($0) } + [left.count],
                          right.indices.filter { !added.contains($0) } + [right.count])
        var oldStart = 0, newStart = 0
        var spans: [(old: Range<Int>, new: Range<Int>)] = []
        for (old, new) in anchors {
            if oldStart < old || newStart < new {
                if let last = spans.last,
                   !right[last.new.upperBound..<newStart].contains(where: { token in
                       token.contains { $0.isLetter || $0.isNumber || $0.isNewline }
                   }) {
                    spans[spans.count - 1] = (last.old.lowerBound..<old, last.new.lowerBound..<new)
                } else {
                    spans.append((oldStart..<old, newStart..<new))
                }
            }
            oldStart = old + 1
            newStart = new + 1
        }
        return spans.enumerated().map { index, span in
            let prefix = right[..<span.new.lowerBound].suffix(6).joined().suffix(24)
            let suffix = right[span.new.upperBound...].prefix(6).joined().prefix(24)
            return Change(id: index, range: span.new, earlier: left[span.old].joined(),
                          now: right[span.new].joined(), context: "\(prefix)▸\(suffix)")
        }
    }

    private static func tokens(_ text: String) -> [String]? {
        guard text.utf8.count <= 32_768 else { return nil }
        var tokens: [String] = []
        var inWord = false
        for character in text {
            let word = character.isLetter || character.isNumber || character == "_"
            if word && inWord {
                tokens[tokens.count - 1].append(character)
            } else {
                guard tokens.count < 8192 else { return nil }
                tokens.append(String(character))
            }
            inWord = word
        }
        guard !tokens.contains(where: { $0.utf8.count > 8192 }) else { return nil }
        return tokens
    }

    private static func runs(_ tokens: [String], changes: Set<Int>) -> [Run] {
        var runs: [Run] = []
        for (offset, token) in tokens.enumerated() {
            let changed = changes.contains(offset)
            if runs.last?.changed == changed {
                runs[runs.count - 1].text += token
            } else {
                runs.append(.init(text: token, changed: changed))
            }
        }
        return runs
    }
}
