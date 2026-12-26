import Foundation

enum MeetingCaptureSource: String, CaseIterable, Identifiable, Codable, Sendable {
    case systemAudio
    case microphone
    case microphoneAndSystemAudio

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .systemAudio:
            return "System Audio"
        case .microphone:
            return "Microphone"
        case .microphoneAndSystemAudio:
            return "Mic + System"
        }
    }

    var shortDescription: String {
        switch self {
        case .systemAudio:
            return "Capture computer audio only."
        case .microphone:
            return "Capture your microphone only."
        case .microphoneAndSystemAudio:
            return "Capture your voice and computer audio."
        }
    }

    var requiresMicrophone: Bool {
        self == .microphone || self == .microphoneAndSystemAudio
    }

    var requiresScreenRecording: Bool {
        self == .systemAudio || self == .microphoneAndSystemAudio
    }

    /// Only the inputs selected for this segment may block or revoke it.
    /// Check them again after every suspended preparation step.
    func missingPermission(in snapshot: PermissionsSnapshot) -> MeetingInputPermissionError? {
        if requiresMicrophone && !snapshot.microphoneGranted { return .microphone }
        if requiresScreenRecording && !snapshot.screenRecordingGranted { return .systemAudio }
        return nil
    }
}

enum MeetingInputPermissionError: LocalizedError, Equatable {
    case microphone, systemAudio

    var errorDescription: String? {
        switch self {
        case .microphone: "Microphone access is required for this meeting. Check Microphone in Privacy & Security."
        case .systemAudio: SystemAudioCaptureError.screenRecordingPermissionRequired.localizedDescription
        }
    }
}

enum MeetingCapturePhase: String, Equatable, Sendable {
    case starting
    case recording
    case finalizing

    var displayName: String {
        switch self {
        case .starting:
            return "Starting"
        case .recording:
            return "Recording"
        case .finalizing:
            return "Transcribing"
        }
    }
}

struct MeetingCaptureSessionSummary: Equatable, Sendable {
    var noteID: UUID
    var noteTitle: String
    var source: MeetingCaptureSource
    var phase: MeetingCapturePhase
    var startedAt: Date?
    var capturedFrameCount: Int
    var level: Double

    func isTargeting(noteID: UUID) -> Bool {
        self.noteID == noteID
    }
}

enum MeetingTranscriptState: String, Codable, Equatable, Sendable {
    case empty
    case liveDraft
    case finalizing
    case final
    case finalizationFailed

    var displayName: String {
        switch self {
        case .empty:
            return "No transcript"
        case .liveDraft:
            return "Live draft"
        case .finalizing:
            return "Finalizing"
        case .final:
            return "Final transcript"
        case .finalizationFailed:
            return "Final pass failed"
        }
    }
}

enum TranscriptSegmentOrigin: String, Codable, Equatable, Sendable {
    case liveDraft
    case final
}

enum MeetingRecordingState: String, Codable, Equatable, Sendable {
    case recording
    case recorded
    case finalizing
    case final
    case finalizationFailed
}

struct MeetingFinalPassChallenge: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case failure
        case materialChange
    }

    let recordingID: UUID
    let kind: Kind
    let draftPeek: String?
    let allowsRevertToDraft: Bool

    var id: UUID { recordingID }
}

struct MeetingAudioRecordingMetadata: Codable, Equatable, Identifiable, Sendable {
    enum CodingKeys: String, CodingKey {
        case id, fileName, source, createdAt, duration, frameCount, sampleRate, speechDetected, speechFrameCount
        case peakLevel, state, hasAudioWriteGap, keptLiveDraft, sourceIsUnknown
    }

    var id: UUID
    var fileName: String
    var source: MeetingCaptureSource
    var createdAt: Date
    var duration: TimeInterval
    var frameCount: Int
    var sampleRate: Double
    var speechDetected: Bool
    var speechFrameCount: Int
    var peakLevel: Double
    var state: MeetingRecordingState?
    // Absent for legacy recordings. A known write gap makes a full
    // replacement unsafe even if the prefix remains readable.
    var hasAudioWriteGap: Bool?
    // Older archives use .recorded for both interrupted work and an
    // intentional revert. Only an explicit decision sets this marker.
    var keptLiveDraft: Bool?
    // The legacy schema requires a source, but filenames carry no source evidence.
    var sourceIsUnknown: Bool?
    var isKeptDraft: Bool { effectiveState == .recorded && keptLiveDraft == true }

    var effectiveState: MeetingRecordingState {
        state ?? .final
    }

    init(
        id: UUID,
        fileName: String,
        source: MeetingCaptureSource,
        createdAt: Date = Date(),
        duration: TimeInterval = 0,
        frameCount: Int = 0,
        sampleRate: Double = 16_000,
        speechDetected: Bool = false,
        speechFrameCount: Int = 0,
        peakLevel: Double = 0,
        state: MeetingRecordingState? = nil
    ) {
        self.id = id
        self.fileName = fileName
        self.source = source
        self.createdAt = createdAt
        self.duration = duration
        self.frameCount = frameCount
        self.sampleRate = sampleRate
        self.speechDetected = speechDetected
        self.speechFrameCount = speechFrameCount
        self.peakLevel = peakLevel
        self.state = state
    }
}

/// Describes a saved meeting-audio file discovered on disk that no meeting note
/// references — the result of a launch-time audio-directory sweep. Cadence never
/// auto-deletes these; it relinks them to their note when possible and otherwise
/// surfaces them for a user keep/discard choice.
struct OrphanedMeetingRecording: Identifiable, Equatable, Sendable {
    let recordingID: UUID
    let noteID: UUID
    let fileName: String

    var id: UUID { recordingID }
}

enum OrphanRecordingAcknowledgements {
    static func load(_ storedIDs: [String]?) -> Set<UUID> {
        Set(storedIDs?.compactMap(UUID.init(uuidString:)) ?? [])
    }

    static func reconcile(_ acknowledgedIDs: Set<UUID>, detectedOrphans: [OrphanedMeetingRecording]) -> Set<UUID> {
        acknowledgedIDs.intersection(detectedOrphans.map(\.id))
    }
}

enum MeetingRecordingRecovery {
    /// Relinks orphans whose note still exists by appending a `recording`-state
    /// ledger entry (so launch recovery marks the note `finalizationFailed` with
    /// an actionable message). Returns the updated notes plus the orphans that
    /// could not be relinked because their note is absent.
    static func relink(_ notes: [MeetingNote], orphans: [OrphanedMeetingRecording]) -> (notes: [MeetingNote], unrecoverable: [OrphanedMeetingRecording]) {
        var updatedNotes = notes
        var unrecoverable = [OrphanedMeetingRecording]()

        for orphan in orphans {
            guard let index = updatedNotes.firstIndex(where: { $0.id == orphan.noteID }) else {
                unrecoverable.append(orphan)
                continue
            }
            var recordings = updatedNotes[index].effectiveAudioRecordings
            if recordings.contains(where: { $0.id == orphan.recordingID }) { continue }
            var recording = MeetingAudioRecordingMetadata(
                id: orphan.recordingID,
                fileName: orphan.fileName,
                source: .systemAudio,
                state: .recording
            )
            recording.sourceIsUnknown = true
            recordings.append(recording)
            updatedNotes[index].audioRecordings = recordings
        }

        return (updatedNotes, unrecoverable)
    }
}

/// The confirmation owns the reviewed note and recording. Revalidate both
/// when applying a choice, even if the view has refreshed in the meantime.
struct MeetingTranscriptDecision {
    let snapshot: MeetingNote
    let recordingID: UUID
    let keepLive: Bool

    func resolved(current: MeetingNote, summarize: (MeetingNote) -> MeetingSummary) -> MeetingNote? {
        guard current == snapshot else { return nil }
        var note = current
        let matches = note.effectiveAudioRecordings.indices.filter { note.effectiveAudioRecordings[$0].id == recordingID }
        guard matches.count == 1, let recordingIndex = matches.first,
              [.final, .finalizationFailed].contains(note.effectiveAudioRecordings[recordingIndex].effectiveState),
              note.retainedLiveDraftText(for: recordingID) != nil,
              note.transcriptSegments.contains(where: { $0.recordingID == recordingID && $0.effectiveOrigin == .final })
        else { return nil }
        if keepLive {
            note.revertFinalPass(for: recordingID)
            guard note.retainedLiveDraftByRecording?[recordingID.uuidString] == nil else {
                return nil
            }
        } else {
            note.acceptFinalPass(for: recordingID)
            note.audioRecordings?[recordingIndex].state = .final
            note.audioRecordings?[recordingIndex].keptLiveDraft = nil
        }
        note.transcriptState = note.effectiveTranscriptState
        if note.transcriptState != .finalizationFailed && note.transcriptState != .finalizing {
            note.transcriptStatusMessage = nil
        }
        if note.summary != nil { note.summary = summarize(note) }
        return note
    }
}

struct MeetingNote: Codable, Equatable, Identifiable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var id: UUID
    var title: String
    var userNotes: String
    var transcriptSegments: [TranscriptSegment]
    var summary: MeetingSummary?
    var calendarEventID: String?
    var createdAt: Date
    var updatedAt: Date
    var transcriptState: MeetingTranscriptState?
    var transcriptStatusMessage: String?
    var audioRecordings: [MeetingAudioRecordingMetadata]?
    var retainedLiveDraftByRecording: [String: [TranscriptSegment]]?
    var speakers: [MeetingSpeakerIdentity]?

    init(
        schemaVersion: Int = MeetingNote.currentSchemaVersion,
        id: UUID = UUID(),
        title: String = "Untitled Meeting",
        userNotes: String = "",
        transcriptSegments: [TranscriptSegment] = [],
        summary: MeetingSummary? = nil,
        calendarEventID: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        transcriptState: MeetingTranscriptState? = nil,
        transcriptStatusMessage: String? = nil,
        audioRecordings: [MeetingAudioRecordingMetadata]? = nil,
        retainedLiveDraftByRecording: [String: [TranscriptSegment]]? = nil,
        speakers: [MeetingSpeakerIdentity]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.title = title
        self.userNotes = userNotes
        self.transcriptSegments = transcriptSegments
        self.summary = summary
        self.calendarEventID = calendarEventID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.transcriptState = transcriptState
        self.transcriptStatusMessage = transcriptStatusMessage
        self.audioRecordings = audioRecordings
        self.retainedLiveDraftByRecording = retainedLiveDraftByRecording
        self.speakers = speakers
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case title
        case userNotes
        case transcriptSegments
        case summary
        case calendarEventID
        case createdAt
        case updatedAt
        case transcriptState
        case transcriptStatusMessage
        case audioRecordings
        case retainedLiveDraftByRecording
        case speakers
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let now = Date()
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.title = try container.decodeIfPresent(String.self, forKey: .title) ?? "Untitled Meeting"
        self.userNotes = try container.decodeIfPresent(String.self, forKey: .userNotes) ?? ""
        self.transcriptSegments = try container.decodeIfPresent([TranscriptSegment].self, forKey: .transcriptSegments) ?? []
        self.summary = try container.decodeIfPresent(MeetingSummary.self, forKey: .summary)
        self.calendarEventID = try container.decodeIfPresent(String.self, forKey: .calendarEventID)
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? now
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        self.transcriptState = try container.decodeIfPresent(MeetingTranscriptState.self, forKey: .transcriptState)
        self.transcriptStatusMessage = try container.decodeIfPresent(String.self, forKey: .transcriptStatusMessage)
        self.audioRecordings = try container.decodeIfPresent([MeetingAudioRecordingMetadata].self, forKey: .audioRecordings)
        self.retainedLiveDraftByRecording = try container.decodeIfPresent([String: [TranscriptSegment]].self, forKey: .retainedLiveDraftByRecording)
        self.speakers = try container.decodeIfPresent([MeetingSpeakerIdentity].self, forKey: .speakers)
    }

    var displayTitle: String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !usesDefaultTitle {
            return trimmedTitle
        }

        return suggestedTitle ?? "Untitled Meeting"
    }

    var previewText: String {
        let trimmedNotes = userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNotes.isEmpty {
            return trimmedNotes
        }

        if let transcriptText = transcriptSegments.first(where: { !Self.isTranscriptionProblemText($0.text) })?.text.trimmingCharacters(in: .whitespacesAndNewlines),
           !transcriptText.isEmpty {
            return transcriptText
        }

        return "No notes yet"
    }

    var isBlankDraft: Bool {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmedTitle.isEmpty || displayTitle == "Untitled Meeting") &&
            userNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            transcriptSegments.isEmpty &&
            summary == nil &&
            calendarEventID == nil &&
            effectiveAudioRecordings.isEmpty
    }

    var effectiveTranscriptState: MeetingTranscriptState {
        let recordings = effectiveAudioRecordings
        if !recordings.isEmpty {
            return Self.rollupTranscriptState(
                recordings: recordings,
                hasTranscript: !transcriptSegments.isEmpty,
                storedState: transcriptState
            )
        }
        return transcriptState ?? (transcriptSegments.isEmpty ? .empty : .final)
    }

    var effectiveAudioRecordings: [MeetingAudioRecordingMetadata] {
        audioRecordings ?? []
    }

    static func rollupTranscriptState(
        recordings: [MeetingAudioRecordingMetadata],
        hasTranscript: Bool,
        storedState: MeetingTranscriptState? = nil
    ) -> MeetingTranscriptState {
        let states = recordings.map(\.effectiveState)
        if states.contains(.recording) {
            return .liveDraft
        }
        if states.contains(.finalizing) {
            return .finalizing
        }
        if states.contains(.finalizationFailed) {
            return .finalizationFailed
        }
        if recordings.contains(where: { $0.effectiveState == .recorded && !$0.isKeptDraft }) {
            return storedState == .liveDraft ? .liveDraft : .finalizing
        }
        if recordings.contains(where: { $0.isKeptDraft }) { return .liveDraft }
        return hasTranscript ? .final : .empty
    }

    var usesDefaultTitle: Bool {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedTitle.isEmpty ||
            trimmedTitle == "Untitled Meeting" ||
            Self.isTranscriptionProblemText(trimmedTitle)
    }

    var suggestedTitle: String? {
        let sourceText = [
            userNotes,
            transcriptSegments.first(where: { !Self.isTranscriptionProblemText($0.text) })?.text ?? "",
            summary?.overview ?? ""
        ]
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first { !$0.isEmpty && !Self.isTranscriptionProblemText($0) }

        guard let sourceText else { return nil }
        let firstLine = sourceText.components(separatedBy: .newlines).first ?? sourceText
        let firstSentence = firstLine.components(separatedBy: ". ").first ?? firstLine
        let cleaned = firstSentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        if cleaned.count <= 64 {
            return cleaned
        }

        let index = cleaned.index(cleaned.startIndex, offsetBy: 61)
        return cleaned[..<index].trimmingCharacters(in: .whitespacesAndNewlines) + "..."
    }

    private static func isTranscriptionProblemText(_ text: String) -> Bool {
        let normalized = text
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.contains("whisper did not return any transcript text") ||
            normalized.contains("meeting transcription took too long") ||
            normalized.contains("no speech audio was captured") ||
            normalized.hasSuffix("has no meeting content yet.")
    }

    mutating func replaceLiveDraftSegments(
        recordingID: UUID,
        with finalSegments: [TranscriptSegment]
    ) {
        transcriptSegments.removeAll { segment in
            segment.recordingID == recordingID &&
                segment.effectiveOrigin == .liveDraft
        }
        transcriptSegments.append(contentsOf: finalSegments)
        transcriptState = finalSegments.isEmpty ? .empty : .final
        transcriptStatusMessage = nil
        updatedAt = Date()
    }

    /// Replaces every segment belonging to the given recording (any origin) with
    /// `segments`. Used by final-pass retry so re-running a pass never duplicates
    /// output — it wholesale-replaces that recording's segments each time.
    mutating func replaceSegmentsForRecording(
        recordingID: UUID,
        with segments: [TranscriptSegment]
    ) {
        let insertionIndex = transcriptSegments.firstIndex { $0.recordingID == recordingID }
        transcriptSegments.removeAll { $0.recordingID == recordingID }
        transcriptSegments.insert(contentsOf: segments, at: min(insertionIndex ?? transcriptSegments.endIndex, transcriptSegments.endIndex))
        transcriptState = segments.isEmpty ? .empty : .final
        transcriptStatusMessage = nil
        updatedAt = Date()
    }

    /// Captures the recording's current live-draft segments so a final pass can
    /// be reverted. Called before final segments replace the draft.
    mutating func retainLiveDraftSnapshot(for recordingID: UUID) {
        let key = recordingID.uuidString
        let draftSegments = transcriptSegments.filter {
            $0.recordingID == recordingID && $0.effectiveOrigin == .liveDraft
        }
        if draftSegments.isEmpty {
            retainedLiveDraftByRecording?.removeValue(forKey: key)
        } else {
            if retainedLiveDraftByRecording == nil { retainedLiveDraftByRecording = [:] }
            retainedLiveDraftByRecording?[key] = draftSegments
        }
    }

    func retainedLiveDraftText(for recordingID: UUID) -> String? {
        guard let segments = retainedLiveDraftByRecording?[recordingID.uuidString],
              !segments.isEmpty else { return nil }
        return segments.map(\.text).joined(separator: " ")
    }

    var finalPassChallenges: [MeetingFinalPassChallenge] {
        let challengedRecordings = effectiveAudioRecordings.filter { recording in
            recording.effectiveState == .finalizationFailed ||
                retainedLiveDraftByRecording?[recording.id.uuidString] != nil
        }
        guard !challengedRecordings.isEmpty else { return [] }

        let challengedRecordingIDs = Set(challengedRecordings.map(\.id))
        let visibleDraftTextByRecording = Dictionary(
            grouping: transcriptSegments.filter {
                $0.effectiveOrigin == .liveDraft &&
                    $0.recordingID.map(challengedRecordingIDs.contains) == true
            },
            by: \TranscriptSegment.recordingID
        )
        .compactMapValues { segments -> String? in
            guard segments.first?.recordingID != nil else { return nil }
            let text = segments.map(\.text).joined(separator: " ")
            return text.isEmpty ? nil : text
        }

        return challengedRecordings.compactMap { recording in
            guard recording.effectiveState != .finalizing else { return nil }
            let retainedDraft = retainedLiveDraftText(for: recording.id)
            let draftPeek = retainedDraft ?? visibleDraftTextByRecording[recording.id]

            if recording.effectiveState == .finalizationFailed {
                return MeetingFinalPassChallenge(
                    recordingID: recording.id,
                    kind: .failure,
                    draftPeek: draftPeek,
                    allowsRevertToDraft: retainedDraft != nil
                )
            }
            if retainedDraft != nil {
                return MeetingFinalPassChallenge(
                    recordingID: recording.id,
                    kind: .materialChange,
                    draftPeek: draftPeek,
                    allowsRevertToDraft: true
                )
            }
            return nil
        }
    }

    static func isMaterialFinalPassChange(liveDraftText: String, finalText: String) -> Bool {
        normalizedTranscriptText(liveDraftText) != normalizedTranscriptText(finalText)
    }

    private static func normalizedTranscriptText(_ text: String) -> String {
        let boundaryPreserving = String(text.lowercased().unicodeScalars.map { scalar in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        })
        return boundaryPreserving
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// Applies a successful final pass, retaining the prior live draft only when
    /// the final text differs from it — so an unchanged final pass shows no
    /// lineage chrome. Idempotent (delegates to `replaceSegmentsForRecording`).
    @discardableResult
    mutating func applyFinalSegments(_ segments: [TranscriptSegment], forRecording recordingID: UUID) -> Bool {
        // Validate the complete batch before touching the live draft or its
        // retained snapshot. A retry may never import another recording.
        let ids = Set(segments.map(\.id))
        let recordings = effectiveAudioRecordings.filter { $0.id == recordingID }
        guard recordings.count <= 1, recordings.first?.hasAudioWriteGap != true,
              !segments.isEmpty, ids.count == segments.count,
              zip(segments, segments.dropFirst()).allSatisfy({ $0.0.startTime <= $0.1.startTime }),
              segments.allSatisfy({
                  $0.recordingID == recordingID && $0.effectiveOrigin == .final &&
                  $0.startTime.isFinite && $0.endTime.isFinite && $0.startTime >= 0 &&
                  $0.endTime > $0.startTime && $0.endTime < Double(Int32.max) &&
                  ($0.captureSource == nil || recordings.first == nil || $0.captureSource == recordings.first?.source) &&
                  !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              }),
              !transcriptSegments.contains(where: { $0.recordingID != recordingID && ids.contains($0.id) })
        else { return false }
        // Retrying a final pass must not strip manual attribution. Transfer
        // only an exact turn boundary, never a name inferred from its words.
        var replacement = segments
        for named in transcriptSegments where named.recordingID == recordingID &&
            named.effectiveOrigin == .final && named.speakerID != nil {
            let targets = replacement.indices.filter {
                replacement[$0].startTime == named.startTime && replacement[$0].endTime == named.endTime
            }
            guard targets.count == 1, let target = targets.first,
                  replacement[target].speakerID == nil || replacement[target].speakerID == named.speakerID else { return false }
            replacement[target].speakerID = named.speakerID
        }
        let key = recordingID.uuidString
        let visibleDraftText = transcriptSegments
            .filter { $0.recordingID == recordingID && $0.effectiveOrigin == .liveDraft }
            .map(\.text)
            .joined(separator: " ")
        if retainedLiveDraftByRecording?[key] == nil {
            retainLiveDraftSnapshot(for: recordingID)
        }
        let draftText = retainedLiveDraftText(for: recordingID) ?? visibleDraftText
        replaceSegmentsForRecording(recordingID: recordingID, with: replacement)

        let finalText = segments.map(\.text).joined(separator: " ")
        // A single final block cannot represent several named turns. Never
        // silently discard a user's attributions just because the words match.
        let hasNamedTurns = retainedLiveDraftByRecording?[key]?.contains { $0.speakerID != nil } == true
        if !hasNamedTurns && (draftText.isEmpty || !Self.isMaterialFinalPassChange(liveDraftText: draftText, finalText: finalText)) {
            retainedLiveDraftByRecording?.removeValue(forKey: key)
            if retainedLiveDraftByRecording?.isEmpty ?? true { retainedLiveDraftByRecording = nil }
        }
        return true
    }

    /// Restores the retained live-draft segments for `recordingID`, discarding
    /// that recording's final segments.
    mutating func revertFinalPass(for recordingID: UUID) {
        let key = recordingID.uuidString
        guard let draft = retainedLiveDraftByRecording?[key], !draft.isEmpty,
              draft.allSatisfy({ $0.recordingID == recordingID && $0.effectiveOrigin == .liveDraft }),
              Set(draft.map(\.id)).count == draft.count else { return }
        let restoredIDs = Set(draft.map(\.id))
        guard !transcriptSegments.contains(where: {
            $0.recordingID == recordingID ? $0.effectiveOrigin != .final : restoredIDs.contains($0.id)
        }) else { return }
        let insertionIndex = transcriptSegments.firstIndex { $0.recordingID == recordingID }
        let matches = effectiveAudioRecordings.indices.filter { effectiveAudioRecordings[$0].id == recordingID }
        guard matches.count <= 1 else { return }
        if let index = matches.first {
            audioRecordings?[index].state = .recorded
            audioRecordings?[index].keptLiveDraft = true
        }
        transcriptSegments.removeAll {
            $0.recordingID == recordingID && $0.effectiveOrigin == .final
        }
        transcriptSegments.insert(contentsOf: draft, at: min(insertionIndex ?? transcriptSegments.endIndex, transcriptSegments.endIndex))
        transcriptState = .liveDraft
        transcriptStatusMessage = nil
        retainedLiveDraftByRecording?.removeValue(forKey: key)
        if retainedLiveDraftByRecording?.isEmpty ?? true { retainedLiveDraftByRecording = nil }
        updatedAt = Date()
    }

    /// Accepts the final pass for `recordingID`, clearing the retained draft.
    mutating func acceptFinalPass(for recordingID: UUID) {
        let key = recordingID.uuidString
        guard retainedLiveDraftByRecording?.removeValue(forKey: key) != nil else { return }
        if retainedLiveDraftByRecording?.isEmpty ?? true { retainedLiveDraftByRecording = nil }
        updatedAt = Date()
    }

    // MARK: - Speaker ledger

    var effectiveSpeakers: [MeetingSpeakerIdentity] {
        speakers ?? []
    }

    /// Resolves a segment's display label: the user-assigned Speaker name if
    /// present, otherwise the capture-source proxy label, otherwise "Speaker".
    func resolvedSpeakerLabel(for segment: TranscriptSegment) -> String {
        if let speakerID = segment.speakerID,
           let speaker = effectiveSpeakers.first(where: { $0.id == speakerID }) {
            return speaker.displayName
        }
        return segment.speakerDisplayName ?? "Speaker"
    }

    mutating func renameSpeaker(id: UUID, to displayName: String) {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains(where: \.isNewline),
              effectiveSpeakers.filter({ $0.id == id }).count == 1,
              let index = effectiveSpeakers.firstIndex(where: { $0.id == id }) else { return }
        speakers?[index].displayName = name
        updatedAt = Date()
    }

    /// Merges `sourceID` into `targetID`: all turns referencing `sourceID` are
    /// re-pointed to `targetID`, and `sourceID` is removed from the ledger.
    mutating func mergeSpeakers(from sourceID: UUID, into targetID: UUID) {
        guard sourceID != targetID else { return }
        let speakerIDs = Set(effectiveSpeakers.map(\.id))
        guard speakerIDs.count == effectiveSpeakers.count,
              speakerIDs.contains(sourceID), speakerIDs.contains(targetID) else { return }
        for index in transcriptSegments.indices where transcriptSegments[index].speakerID == sourceID {
            transcriptSegments[index].speakerID = targetID
        }
        if let drafts = retainedLiveDraftByRecording {
            for (key, var turns) in drafts where turns.contains(where: { $0.speakerID == sourceID }) {
                for index in turns.indices where turns[index].speakerID == sourceID {
                    turns[index].speakerID = targetID
                }
                retainedLiveDraftByRecording?[key] = turns
            }
        }
        speakers?.removeAll { $0.id == sourceID }
        updatedAt = Date()
    }

    /// Splits a speaker: creates a new Speaker and re-points the given turns to
    /// it. Returns the new speaker's id, or nil if no turns were provided.
    @discardableResult
    mutating func splitSpeaker(from sourceID: UUID, named displayName: String, turnSegmentIDs: [UUID]) -> UUID? {
        guard effectiveSpeakers.filter({ $0.id == sourceID }).count == 1 else { return nil }
        return assignNewSpeaker(named: displayName, turnSegmentIDs: turnSegmentIDs, expectedSpeaker: sourceID)
    }

    /// Assigns the given turns to a newly named meeting-local Speaker. This is
    /// used when a transcript row only has a capture-source proxy label.
    @discardableResult
    mutating func assignSpeaker(named displayName: String, turnSegmentIDs: [UUID]) -> UUID? {
        return assignNewSpeaker(named: displayName, turnSegmentIDs: turnSegmentIDs)
    }

    @discardableResult
    private mutating func assignNewSpeaker(named displayName: String, turnSegmentIDs: [UUID],
                                           expectedSpeaker: UUID? = nil) -> UUID? {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let turnIDSet = Set(turnSegmentIDs)
        let selected = transcriptSegments.filter { turnIDSet.contains($0.id) }
        guard !name.isEmpty, !name.contains(where: \.isNewline), !turnIDSet.isEmpty,
              turnIDSet.count == turnSegmentIDs.count, selected.count == turnIDSet.count,
              Set(selected.map(\.id)) == turnIDSet,
              selected.allSatisfy({ $0.speakerID == expectedSpeaker }) else { return nil }
        let newSpeaker = MeetingSpeakerIdentity(displayName: name)
        if speakers == nil { speakers = [] }
        speakers?.append(newSpeaker)
        for index in transcriptSegments.indices where turnIDSet.contains(transcriptSegments[index].id) {
            transcriptSegments[index].speakerID = newSpeaker.id
        }
        updatedAt = Date()
        return newSpeaker.id
    }

    /// Returns a recovered copy of this note after a launch-time discovery pass,
    /// translating an interrupted capture (a recording still marked `recording`)
    /// or an interrupted final pass into a calm, actionable `finalizationFailed`
    /// state. Audio and live-draft transcript are never discarded here.
    func recoveredAfterInterruptedCapture(usableRecordingIDs: Set<UUID>? = nil) -> MeetingNote {
        var recovered = self
        let interruptedStates: Set<MeetingRecordingState> = [.recording, .recorded, .finalizing, .finalizationFailed]
        if let usableRecordingIDs {
            let unavailableInterruptedIDs = Set(
                recovered.effectiveAudioRecordings.compactMap { recording in
                    !recording.isKeptDraft && interruptedStates.contains(recording.effectiveState) && !usableRecordingIDs.contains(recording.id)
                        ? recording.id
                        : nil
                }
            )
            if !unavailableInterruptedIDs.isEmpty {
                recovered.audioRecordings?.removeAll { unavailableInterruptedIDs.contains($0.id) }
                let hasUsableInterruptedRecording = recovered.effectiveAudioRecordings.contains {
                    !$0.isKeptDraft && interruptedStates.contains($0.effectiveState) && usableRecordingIDs.contains($0.id)
                }
                if !hasUsableInterruptedRecording {
                    if recovered.transcriptSegments.isEmpty {
                        recovered.transcriptState = .empty
                    } else if recovered.transcriptSegments.allSatisfy({ $0.effectiveOrigin == .final }) {
                        recovered.transcriptState = .final
                    } else {
                        recovered.transcriptState = .liveDraft
                    }
                    recovered.transcriptStatusMessage = recovered.transcriptSegments.isEmpty
                        ? "Recording was interrupted before audio could be saved."
                        : "The saved recording is unavailable. Your existing transcript is still available."
                    return recovered
                }
            }
        }

        let recordings = recovered.effectiveAudioRecordings
        if recordings.contains(where: { $0.isKeptDraft }),
           recordings.allSatisfy({ $0.isKeptDraft || $0.effectiveState == .final }) {
            recovered.transcriptState = .liveDraft
            recovered.transcriptStatusMessage = nil
            return recovered
        }
        let hasRecordingInProgress = recordings.contains { $0.effectiveState == .recording }
        let interruptedMidCaptureMessage = "Recording was interrupted. Your audio and draft transcript are saved — run the final transcript when ready."

        switch recovered.effectiveTranscriptState {
        case .liveDraft, .finalizing:
            if recordings.isEmpty {
                recovered.transcriptState = recovered.transcriptSegments.isEmpty ? .empty : .liveDraft
                recovered.transcriptStatusMessage = nil
            } else if hasRecordingInProgress {
                recovered.transcriptState = .finalizationFailed
                recovered.transcriptStatusMessage = interruptedMidCaptureMessage
            } else {
                recovered.transcriptState = .finalizationFailed
                recovered.transcriptStatusMessage = "Final transcription was interrupted. Retry from the saved audio."
            }
        case .empty, .final, .finalizationFailed:
            if hasRecordingInProgress {
                recovered.transcriptState = .finalizationFailed
                recovered.transcriptStatusMessage = interruptedMidCaptureMessage
            }
        }
        if recovered.transcriptState == .finalizationFailed {
            for index in recovered.effectiveAudioRecordings.indices
            where !recovered.effectiveAudioRecordings[index].isKeptDraft &&
                  interruptedStates.contains(recovered.effectiveAudioRecordings[index].effectiveState) {
                recovered.audioRecordings?[index].state = .finalizationFailed
            }
        }
        return recovered
    }
}

enum TranscriptSpeaker: String, Codable, Sendable {
    case user
    case systemAudio
    case mixedAudio
    case unknown

    var displayName: String {
        switch self {
        case .user:
            return "You"
        case .systemAudio:
            return "System Audio"
        case .mixedAudio:
            return "Mixed Audio"
        case .unknown:
            return "Speaker"
        }
    }
}

/// An editable, per-meeting speaker identity. Distinct from the
/// `TranscriptSpeaker` capture-source proxy: a proxy is an inferred label
/// derived from the audio source, while a `MeetingSpeakerIdentity` is a
/// user-assigned (or user-corrected) person the user can rename, merge, or split.
struct MeetingSpeakerIdentity: Codable, Equatable, Identifiable, Sendable {
    enum CodingKeys: String, CodingKey {
        case id, displayName
    }

    var id: UUID
    var displayName: String

    init(id: UUID = UUID(), displayName: String) {
        self.id = id
        self.displayName = displayName
    }
}

struct TranscriptSegment: Codable, Equatable, Identifiable, Sendable {
    enum CodingKeys: String, CodingKey {
        case id, text, startTime, endTime, speaker, captureSource, createdAt, origin
        case recordingID, speakerID, audioWindows
    }

    var id: UUID
    var text: String {
        didSet {
            if !text.utf8.elementsEqual(oldValue.utf8) { audioWindows = nil }
        }
    }
    var startTime: TimeInterval
    var endTime: TimeInterval
    var speaker: TranscriptSpeaker?
    var captureSource: MeetingCaptureSource?
    var createdAt: Date
    var origin: TranscriptSegmentOrigin?
    var recordingID: UUID?
    var speakerID: UUID?
    var audioWindows: [TranscriptAudioWindow]?

    init(
        id: UUID = UUID(),
        text: String,
        startTime: TimeInterval,
        endTime: TimeInterval,
        speaker: TranscriptSpeaker? = nil,
        captureSource: MeetingCaptureSource? = nil,
        createdAt: Date = Date(),
        origin: TranscriptSegmentOrigin? = nil,
        recordingID: UUID? = nil,
        speakerID: UUID? = nil
    ) {
        self.id = id
        self.text = text
        self.startTime = startTime
        self.endTime = endTime
        self.speaker = speaker
        self.captureSource = captureSource
        self.createdAt = createdAt
        self.origin = origin
        self.recordingID = recordingID
        self.speakerID = speakerID
    }

    var speakerDisplayName: String? {
        speaker?.displayName
    }

    var effectiveOrigin: TranscriptSegmentOrigin {
        origin ?? .final
    }

    // Only a continuous fragment from the same speaker can
    // extend an existing time range. Keep anchored passages independent.
    func canExtend(with next: TranscriptSegment) -> Bool {
        guard recordingID == next.recordingID, origin == next.origin,
              speakerID == next.speakerID, speaker == next.speaker,
              captureSource == next.captureSource,
              audioWindows == nil, next.audioWindows == nil,
              startTime.isFinite, endTime.isFinite, next.startTime.isFinite, next.endTime.isFinite,
              startTime >= 0, startTime <= next.startTime, next.startTime <= endTime,
              next.endTime >= next.startTime else { return false }
        // Separate final passages may repeat the same words deliberately.
        // Historical segments without origin retain adjacent deduplication.
        guard origin != .final || (startTime == next.startTime && endTime == next.endTime) else { return false }
        return !text.isEmpty && text.utf8.elementsEqual(next.text.utf8)
    }

    static func collapsed(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        collapsed(segments) { _, _ in }
    }

    static func collapsed(
        _ segments: [TranscriptSegment], observingSource: (Int, UUID) throws -> Void
    ) rethrows -> [TranscriptSegment] {
        var result = [TranscriptSegment]()
        result.reserveCapacity(segments.count)
        for (index, segment) in segments.enumerated() {
            try observingSource(index, segment.id)
            if let index = result.indices.last, result[index].canExtend(with: segment) {
                result[index].endTime = max(result[index].endTime, segment.endTime)
            } else {
                result.append(segment)
            }
        }
        return result
    }

    func labeled(speaker: TranscriptSpeaker, captureSource: MeetingCaptureSource) -> TranscriptSegment {
        var segment = self
        segment.speaker = speaker
        segment.captureSource = captureSource
        return segment
    }

    func attributed(origin: TranscriptSegmentOrigin, recordingID: UUID?) -> TranscriptSegment {
        var segment = self
        segment.origin = origin
        segment.recordingID = recordingID
        return segment
    }
}

struct MeetingSummary: Codable, Equatable, Sendable {
    enum CodingKeys: String, CodingKey {
        case overview, decisions, actionItems, openQuestions, followUpDraft, generatedAt
    }

    var overview: String
    var decisions: [String]
    var actionItems: [MeetingActionItem]
    var openQuestions: [String]
    var followUpDraft: String
    var generatedAt: Date

    init(
        overview: String = "",
        decisions: [String] = [],
        actionItems: [MeetingActionItem] = [],
        openQuestions: [String] = [],
        followUpDraft: String = "",
        generatedAt: Date = Date()
    ) {
        self.overview = overview
        self.decisions = decisions
        self.actionItems = actionItems
        self.openQuestions = openQuestions
        self.followUpDraft = followUpDraft
        self.generatedAt = generatedAt
    }
}

enum MeetingSummaryProviderOption: String, CaseIterable, Codable, Identifiable, Sendable {
    case localHeuristic

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .localHeuristic:
            return "Local Heuristic"
        }
    }
}

struct MeetingSummaryConfiguration: Codable, Equatable, Sendable {
    var provider: MeetingSummaryProviderOption

    init(provider: MeetingSummaryProviderOption = .localHeuristic) {
        self.provider = provider
    }
}

struct MeetingActionItem: Codable, Equatable, Identifiable, Sendable {
    enum CodingKeys: String, CodingKey {
        case id, text, owner, dueDate, isComplete
    }

    var id: UUID
    var text: String
    var owner: String?
    var dueDate: Date?
    var isComplete: Bool

    init(
        id: UUID = UUID(),
        text: String,
        owner: String? = nil,
        dueDate: Date? = nil,
        isComplete: Bool = false
    ) {
        self.id = id
        self.text = text
        self.owner = owner
        self.dueDate = dueDate
        self.isComplete = isComplete
    }
}
