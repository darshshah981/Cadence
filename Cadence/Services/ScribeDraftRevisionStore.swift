import Foundation

/// Local, in-memory revision history for an already-reviewed Compose draft.
/// This type neither captures context nor sends text to a provider. A caller
/// must separately obtain consent and dispatch authority before completing a
/// revision with generated text.
@MainActor
final class ScribeDraftRevisionStore {
    private let maximumVersionsPerSession: Int
    private var sessions: [UUID: ScribeDraftRevisionSession] = [:]
    private var pending: [UUID: ScribeDraftRevisionToken] = [:]

    init(maximumVersionsPerSession: Int = 8) {
        precondition(maximumVersionsPerSession >= 2)
        self.maximumVersionsPerSession = maximumVersionsPerSession
    }

    func start(
        origin: ScribeDraftRevisionOrigin,
        originalSpokenRequest: String,
        initialDraft: String,
        transcriptOnly: Bool = false
    ) -> ScribeDraftRevisionSession {
        let version = ScribeDraftVersion(
            id: UUID(), ordinal: 0, text: initialDraft,
            source: transcriptOnly ? .originalTranscript : .originalGeneration, revisionInstruction: nil
        )
        let session = ScribeDraftRevisionSession(
            id: UUID(), origin: origin, originalSpokenRequest: originalSpokenRequest,
            versions: [version], currentVersionIndex: 0
        )
        sessions[session.id] = session
        return session
    }

    func session(id: UUID, origin: ScribeDraftRevisionOrigin) throws -> ScribeDraftRevisionSession {
        let session = try session(id: id)
        guard session.origin == origin else { throw ScribeDraftRevisionError.originMismatch }
        return session
    }

    func beginRevision(
        sessionID: UUID,
        origin: ScribeDraftRevisionOrigin,
        baseVersionID: UUID,
        revisionUtterance: String
    ) throws -> ScribeDraftRevisionToken {
        let session = try self.session(id: sessionID, origin: origin)
        guard session.currentVersion.id == baseVersionID else {
            throw ScribeDraftRevisionError.wrongBaseVersion
        }
        guard !revisionUtterance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ScribeDraftRevisionError.emptyInstruction
        }
        let token = ScribeDraftRevisionToken(
            id: UUID(), sessionID: sessionID, baseVersionID: baseVersionID, origin: origin,
            instruction: .init(id: UUID(), utterance: revisionUtterance)
        )
        pending[token.id] = token
        return token
    }

    func completeRevision(
        _ token: ScribeDraftRevisionToken,
        refinedDraft: String
    ) throws -> ScribeDraftRevisionSession {
        guard pending.removeValue(forKey: token.id) == token else {
            throw ScribeDraftRevisionError.unknownRevision
        }
        let session = try self.session(id: token.sessionID)
        guard session.origin == token.origin else { throw ScribeDraftRevisionError.originMismatch }
        guard session.currentVersion.id == token.baseVersionID else {
            throw ScribeDraftRevisionError.staleCompletion
        }

        return append(to: session, text: refinedDraft, source: .voiceRefinement, instruction: token.instruction)
    }

    func edit(_ text: String, in session: ScribeDraftRevisionSession, baseVersionID: UUID) throws -> ScribeDraftRevisionSession {
        let current = try self.session(id: session.id, origin: session.origin)
        guard current.currentVersion.id == baseVersionID else { throw ScribeDraftRevisionError.staleCompletion }
        let validated = try ScribeOutputPolicy.validatedManualEdit(text)
        guard !validated.utf8.elementsEqual(current.currentVersion.text.utf8) else { return current }
        return append(to: current, text: validated, source: .manualEdit, instruction: nil)
    }

    private func append(to session: ScribeDraftRevisionSession, text: String, source: ScribeDraftRevisionSource,
                        instruction: ScribeDraftRevisionInstruction?) -> ScribeDraftRevisionSession {
        var versions = Array(session.versions.prefix(session.currentVersionIndex + 1))
        var overrides = session.currentVersion.overriddenDefaults
        if let instruction {
            let parsed = ScribeWritingDirectionParser.parse(instruction.utterance)
            overrides.formUnion(ComposePreferenceResolver.overriddenFields(parsed.request.writingDirections))
        }
        versions.append(.init(
            // A new branch after Undo must not inherit a discarded draft's spoken number.
            id: UUID(), ordinal: session.versions.last!.ordinal + 1, text: text,
            source: source, revisionInstruction: instruction, overriddenDefaults: overrides
        ))
        if versions.count > maximumVersionsPerSession {
            versions.removeFirst(versions.count - maximumVersionsPerSession)
        }
        let updated = ScribeDraftRevisionSession(
            id: session.id, origin: session.origin, originalSpokenRequest: session.originalSpokenRequest,
            versions: versions, currentVersionIndex: versions.count - 1
        )
        sessions[updated.id] = updated
        return updated
    }

    /// Cancellation and failed generation discard only the pending token. The
    /// current accepted draft remains unchanged for review and recovery.
    func discardRevision(_ token: ScribeDraftRevisionToken) throws -> ScribeDraftRevisionSession {
        guard pending.removeValue(forKey: token.id) == token else {
            throw ScribeDraftRevisionError.unknownRevision
        }
        let session = try self.session(id: token.sessionID)
        guard session.origin == token.origin else { throw ScribeDraftRevisionError.originMismatch }
        return session
    }

    func cancelRevision(_ token: ScribeDraftRevisionToken) throws -> ScribeDraftRevisionSession {
        try discardRevision(token)
    }

    func failRevision(_ token: ScribeDraftRevisionToken) throws -> ScribeDraftRevisionSession {
        try discardRevision(token)
    }

    func undo(sessionID: UUID, origin: ScribeDraftRevisionOrigin) throws -> ScribeDraftRevisionSession {
        let session = try self.session(id: sessionID, origin: origin)
        guard let previous = session.navigation.previous else { return session }
        return try restore(sessionID: sessionID, origin: origin, from: session.currentVersion.id, to: previous)
    }

    /// Check both ends. A new branch can have the same base but a different next version.
    func restore(sessionID: UUID, origin: ScribeDraftRevisionOrigin, from base: UUID,
                 to destination: UUID) throws -> ScribeDraftRevisionSession {
        let session = try self.session(id: sessionID, origin: origin)
        let navigation = session.navigation
        guard navigation.current == base,
              destination == navigation.previous || destination == navigation.next else {
            throw ScribeDraftRevisionError.staleCompletion
        }
        let delta = destination == navigation.previous ? -1 : 1
        let updated = ScribeDraftRevisionSession(
            id: session.id, origin: session.origin, originalSpokenRequest: session.originalSpokenRequest,
            versions: session.versions, currentVersionIndex: session.currentVersionIndex + delta
        )
        sessions[updated.id] = updated
        return updated
    }

    private func session(id: UUID) throws -> ScribeDraftRevisionSession {
        guard let session = sessions[id] else { throw ScribeDraftRevisionError.unknownSession }
        return session
    }
}
