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
    enum Source: Sendable { case previous, transcript }

    struct Options: Equatable, Sendable {
        let versionID: UUID
        let hasPrevious: Bool
        let hasTranscript: Bool

        func allows(_ source: Source) -> Bool {
            source == .previous ? hasPrevious : hasTranscript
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
        self.versionID = versionID
        self.source = source
        let new = session.currentVersion.text
        let old: String
        switch source {
        case .previous:
            guard index > 0 else { return nil }
            old = session.versions[index - 1].text
        case .transcript:
            old = session.originalSpokenRequest
            guard !old.isEmpty, !old.utf8.elementsEqual(new.utf8) else { return nil }
        }
        // Bound the cost of computing a shortest edit script on the UI thread.
        // Large drafts still show both complete versions without highlights.
        guard let left = Self.tokens(old), let right = Self.tokens(new) else {
            previous = [.init(text: old, changed: false)]
            current = [.init(text: new, changed: false)]
            changes = []
            currentTokens = []
            highlightsChanges = false
            return
        }
        let diff = right.difference(from: left) { $0.utf8.elementsEqual($1.utf8) }
        var removed = Set<Int>(), added = Set<Int>()
        for change in diff {
            switch change {
            case .remove(let index, _, _): removed.insert(index)
            case .insert(let index, _, _): added.insert(index)
            }
        }
        previous = Self.runs(left, changes: removed)
        current = Self.runs(right, changes: added)
        highlightsChanges = true
        currentTokens = right
        changes = Self.alignedChanges(left, right, removed: removed, added: added)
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
        guard text.utf8.count <= 8192 else { return nil }
        var tokens: [String] = []
        var inWord = false
        for character in text {
            let word = character.isLetter || character.isNumber || character == "_"
            if word && inWord {
                tokens[tokens.count - 1].append(character)
            } else {
                guard tokens.count < 256 else { return nil }
                tokens.append(String(character))
            }
            inWord = word
        }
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
