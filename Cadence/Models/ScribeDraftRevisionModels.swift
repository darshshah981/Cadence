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
