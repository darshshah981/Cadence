import AppKit
import Foundation
import Testing
@testable import Cadence

struct MeetingFollowUpTests {
    @Test(arguments: MeetingCaptureSource.allCases)
    func meetingPermissionsFollowSelectedInputsAcrossRevocation(_ source: MeetingCaptureSource) {
        func snapshot(_ mic: Bool, _ system: Bool) -> PermissionsSnapshot {
            .init(microphoneGranted: mic, accessibilityGranted: false,
                  inputMonitoringGranted: false, screenRecordingGranted: system)
        }
        #expect(source.missingPermission(in: snapshot(true, true)) == nil)
        #expect(source.missingPermission(in: snapshot(false, false)) == (source == .systemAudio ? .systemAudio : .microphone))
        #expect(source.missingPermission(in: snapshot(true, false)) == (source == .microphone ? nil : .systemAudio))
        #expect(source.missingPermission(in: snapshot(false, true)) == (source == .systemAudio ? nil : .microphone))
        #expect(source.missingPermission(in: snapshot(true, true)) == nil)
    }

    @Test
    func searchUsesCollapsedTimesOriginalLinesAndUnambiguousSources() throws {
        let first = TranscriptSegment(text: "Decision: Pilot on Friday.\nOnly if approved. Question: Who approves?",
                                      startTime: 3.9, endTime: 6.2, origin: .liveDraft)
        var second = first
        second.id = UUID()
        second.startTime = 5
        second.endTime = 8.1
        var note = MeetingNote(transcriptSegments: [first, second])
        let evidence = try #require(MeetingEvidence.forSearch(in: note))
        let decision = try #require(evidence.matches(.init("decisions")).first?.entry)
        #expect(decision.body == "Pilot on Friday. Only if approved.")
        let citation = try #require(evidence.citation(for: decision, in: note))
        #expect(citation.contains("00:03–00:09"))
        #expect(citation.contains("speaker unconfirmed"))
        #expect(citation.contains("lines 1–2"))
        #expect(evidence.matches(.init("questions")).first?.entry.body == "Who approves?")
        note.transcriptSegments[1].id = first.id
        #expect(MeetingEvidence(note: note).matches(.init("decisions")).isEmpty)
    }

    @Test
    func identicalStatementsKeepEachSpeakerAndTimeThroughReopening() throws {
        let recording = UUID()
        let first = MeetingSpeakerIdentity(displayName: "Ari")
        let second = MeetingSpeakerIdentity(displayName: "Jin")
        let sentence = "Decision: Move the pilot to Monday."
        let turns = [(first, 5.0), (second, 17.0), (first, 61.0)].map { speaker, start in
            TranscriptSegment(text: sentence, startTime: start, endTime: start + 2, origin: .final,
                              recordingID: recording, speakerID: speaker.id)
        }
        let note = MeetingNote(
            transcriptSegments: turns,
            audioRecordings: [.init(id: recording, fileName: "meeting.caf", source: .systemAudio)],
            speakers: [first, second]
        )
        let reopened = try JSONDecoder().decode(MeetingNote.self, from: JSONEncoder().encode(note))
        let evidence = try #require(MeetingEvidence.forSearch(in: reopened))
        let matches = evidence.matches(.init("decisions"))
        try #require(matches.count == 3)
        let expected = [("Ari", "00:05–00:07"), ("Jin", "00:17–00:19"), ("Ari", "01:01–01:03")]
        for (match, label) in zip(matches, expected) {
            let citation = try #require(evidence.citation(for: match.entry, in: reopened))
            #expect(match.entry.body == "Move the pilot to Monday.")
            #expect(citation.contains(label.0))
            #expect(citation.contains(label.1))
        }
    }

    @Test
    func numericSearchShowsTheQualifyingOccurrenceAndKeepsACondition() throws {
        let note = MeetingNote(userNotes: """
        Lunch was $12.50. The pilot was $55.00. Shipping was $12.50.
        Decision: Trial the pilot. Only if it stays under $12.50.
        """)
        let evidence = MeetingEvidence(note: note)
        let matches = evidence.matches(.init("pilot $12.50"))
        #expect(matches.count == 1)
        let hit = try #require(matches.first)
        #expect(hit.snippet.contains("Trial the pilot. Only if it stays under $12.50."))
        #expect(hit.entry.lineLabel == "line 2")
        #expect(evidence.matches(.init("pilot $12.51")).isEmpty)
        #expect(evidence.matches(.init("shipping $55.00")).isEmpty)
    }

    @Test
    func searchAndSummaryUseTheSameConditionalPassageAcrossEqualTimeEditsAndFinalization() async throws {
        let recordingID = UUID()
        let speaker = MeetingSpeakerIdentity(displayName: "Ravi")
        let duplicate = MeetingSpeakerIdentity(displayName: " RAVI ")
        let decision = "Start the pilot on 12 May 2027."
        let condition = "Only if the cap remains $12.50."
        let alternative = "Otherwise the trial is deferred."
        let lines = ["Decision: " + decision, condition, alternative]
        let paragraph = lines.joined(separator: "\n")
        let segment = TranscriptSegment(
            text: paragraph, startTime: 12.5, endTime: 16.2,
            origin: .liveDraft, recordingID: recordingID, speakerID: speaker.id
        )
        var note = MeetingNote(
            title: "Pilot", userNotes: "Café. Shipping cost $11.50 on 12 May 2026.",
            transcriptSegments: [segment], speakers: [speaker, duplicate]
        )
        let missing = MeetingEvidence(note: note).blockLabel(for: segment.id, in: note)
        #expect(missing?.contains("timing unavailable") == true)
        note.audioRecordings = [.init(id: recordingID, fileName: "synthetic.caf", source: .microphone)]
        let summary = LocalHeuristicSummaryProvider().generateSummary(for: note)
        #expect(summary.decisions == [[decision, condition, alternative].joined(separator: " ")])
        let sources = try #require(MeetingRecapSources(summary: summary, note: note))
        let citation = try #require(sources.byKind[.decision]?.first)
        #expect(citation.original.map(String.init) == paragraph)
        #expect(citation.label.contains("speaker unconfirmed"))
        #expect(citation.label.contains("00:12–00:17"))
        #expect(citation.label.contains("lines 1–3"))
        let answer = try #require(await MeetingAskAnswer.answer(
            question: "pilot $12.50", note: note, revision: 5
        ))
        #expect(answer.isCurrent(in: note))
        #expect(!answer.isCurrent(in: nil))
        #expect(answer.answer.contains("speaker unconfirmed"))
        for part in [decision, condition, alternative] { #expect(answer.answer.contains(part)) }
        let dated = try #require(await MeetingAskAnswer.answer(
            question: "pilot 12 May 2027", note: note, revision: 5
        ))
        #expect(dated.answer.contains(alternative))
        #expect(!dated.answer.contains("2026"))
        var edited = note
        edited.userNotes = "Cafe\u{301}. Shipping cost $11.50 on 12 May 2026."
        #expect(edited == note)
        #expect(!answer.isCurrent(in: edited))
        edited = note
        edited.transcriptSegments[0].text = "Decision: Defer the trial."
        #expect(!answer.isCurrent(in: edited))
        #expect(MeetingRecapSources(summary: summary, note: edited) == nil)
        #expect(MeetingEvidence(note: edited).matches(.init("pilot $12.50")).isEmpty)
        edited = note
        edited.transcriptSegments.removeAll()
        #expect(!answer.isCurrent(in: edited))
        #expect(MeetingRecapSources(summary: summary, note: edited) == nil)

        let final = TranscriptSegment(text: "Decision: Pilot moves to 14 May 2027. Only if capped at $11.25.",
                                      startTime: 0, endTime: 18, origin: .final, recordingID: recordingID)
        let accepted = note.applyFinalSegments([final], forRecording: recordingID)
        #expect(accepted)
        #expect(!answer.isCurrent(in: note))
        #expect(MeetingRecapSources(summary: summary, note: note) == nil)
        #expect(MeetingEvidence(note: note).matches(.init("pilot $12.50")).isEmpty)
        let fresh = try #require(await MeetingAskAnswer.answer(
            question: "pilot $11.25", note: note, revision: 6
        ))
        #expect(fresh.answer.contains("14 May 2027"))
        #expect(!fresh.answer.contains("12 May 2027"))
    }

    private func fixture() -> MeetingNote {
        let recording = UUID()
        return MeetingNote(
            title: "Private heading", userNotes: "Private sidebar",
            transcriptSegments: [
                .init(text: "Private opening. We might pilot on Friday. No launch was promised.",
                      startTime: 0, endTime: 3702.2, speaker: .systemAudio,
                      origin: .final, recordingID: recording)
            ],
            summary: .init(overview: "A stale summary claimed approval."),
            audioRecordings: [.init(id: recording, fileName: "secret.caf", source: .systemAudio)]
        )
    }

    @Test
    func combinedFollowUpKeepsQualificationsAndRejectsStaleEvidence() throws {
        var note = fixture()
        let speaker = MeetingSpeakerIdentity(displayName: "Mira")
        note.speakers = [speaker]
        let other = TranscriptSegment(text: "We still need approval.", startTime: 7, endTime: 11,
                                      speaker: .systemAudio, origin: .final)
        note.transcriptSegments.append(other)
        note.transcriptSegments[1].speakerID = speaker.id
        let first = try #require(MeetingFollowUpSource(note: note, segmentID: note.transcriptSegments[0].id))
        let second = try #require(MeetingFollowUpSource(note: note, segmentID: other.id))
        var draft = MeetingFollowUpDraft()
        let added = draft.add(first, index: 1, in: note)
        #expect(added)
        let duplicate = draft.add(first, index: 1, in: note)
        #expect(!duplicate)
        let qualified = draft.add(first, index: 2, in: note)
        #expect(qualified)
        let attributed = draft.add(second, index: 0, in: note)
        #expect(attributed)
        let preview = try #require(draft.text(in: note))
        #expect(preview.contains("We might pilot on Friday."))
        #expect(preview.contains("No launch was promised."))
        #expect(preview.contains("We still need approval."))
        #expect(preview.contains("speaker unconfirmed") && preview.contains("labeled Mira"))
        #expect(preview.contains("00:07–00:11") && !preview.contains("Private"))
        #expect(!preview.contains("stale summary"))
        let foreign = draft.add(first, index: 0, in: fixture())
        #expect(!foreign)
        note.renameSpeaker(id: speaker.id, to: "Meera")
        #expect(draft.text(in: note) == nil)
        let stale = try #require(draft.items.last)
        draft.remove(stale.id)
        #expect(draft.text(in: note) != nil)
        #expect(draft.text(in: fixture()) == nil)
    }

    @Test
    func editedFollowUpMovesEvidenceTogetherAndForgetsOpeningAfterLastRemoval() throws {
        let note = fixture()
        let source = try #require(MeetingFollowUpSource(note: note, segmentID: note.transcriptSegments[0].id))
        var draft = MeetingFollowUpDraft()
        _ = draft.add(source, index: 1, in: note)
        _ = draft.add(source, index: 2, in: note)
        let first = try #require(draft.items.first)
        let last = try #require(draft.items.last)
        let opening = "Hi team,\n\nCan we confirm who will check the pilot date?"
        draft.customOpening = opening
        draft.move(last.id, earlier: true)
        let expected = try [opening, #require(last.quote(in: note)), #require(first.quote(in: note))]
        #expect(draft.text(in: note) == expected.joined(separator: "\n\n"))
        draft.customOpening = "  "
        #expect(draft.text(in: note) == nil)
        draft.customOpening = opening
        draft.remove(last.id)
        #expect(draft.question == opening)
        draft.remove(first.id)
        #expect(draft.customOpening == nil && draft.text(in: note) == nil)
        _ = draft.add(source, index: 1, in: note)
        #expect(draft.text(in: note) == source.draft(at: 1, in: note))
    }

    @Test
    func selectedPassageIsVerbatimAndCitedWithoutInventingAnOwnerOrExactTime() throws {
        let note = fixture()
        let source = try #require(MeetingFollowUpSource(note: note, segmentID: note.transcriptSegments[0].id))
        #expect(source.passages.count == 3)
        #expect(source.passageIndices(matching: " FRIDAY ") == [1])
        #expect(source.passageIndices(matching: "System Audio") == [0, 1, 2])
        #expect(source.passageIndices(matching: "") == [0, 1, 2])
        let draft = try #require(source.draft(at: 1, in: note))
        #expect(draft == """
        Could you confirm where we landed on this point and whether anything is still open?

        “We might pilot on Friday.”

        Recording 1 · block 00:00–61:43 · speaker unconfirmed
        """)
        #expect(source.draft(at: -1, in: note) == nil)
        #expect(source.draft(at: 3, in: note) == nil)
        let restored = try JSONDecoder().decode(MeetingNote.self, from: JSONEncoder().encode(note))
        #expect(source.draft(at: 1, in: restored) == draft)
    }

    @Test
    func reviewedSpeakerUpdatePreservesOpeningAndRejectsStaleOrChangedEvidence() throws {
        var note = fixture()
        let segmentID = note.transcriptSegments[0].id
        let assigned = note.assignSpeaker(named: "Mira", turnSegmentIDs: [segmentID])
        let speaker = try #require(assigned)
        let source = try #require(MeetingFollowUpSource(note: note, segmentID: segmentID))
        var draft = MeetingFollowUpDraft()
        _ = draft.add(source, index: 1, in: note)
        let item = try #require(draft.items.first)
        draft.customOpening = "Can we confirm the date?"
        note.renameSpeaker(id: speaker, to: "Meera")
        let reviewed = try #require(source.updatingSpeaker(in: note))
        #expect(draft.text(in: note) == nil)
        var changed = note
        changed.renameSpeaker(id: speaker, to: "Another speaker")
        let stale = draft.acceptSpeaker(for: item.id, reviewed: reviewed, in: changed)
        #expect(!stale && draft.text(in: changed) == nil)
        changed = note
        changed.transcriptSegments[0].text = "We will pilot on Friday."
        #expect(source.updatingSpeaker(in: changed) == nil)
        let accepted = draft.acceptSpeaker(for: item.id, reviewed: reviewed, in: note)
        #expect(accepted)
        let quote = try #require(reviewed.quote(at: 1, in: note))
        #expect(quote.contains("labeled Meera") && quote.contains("We might pilot on Friday."))
        #expect(draft.text(in: note) == "Can we confirm the date?\n\n" + quote)
    }

    @Test
    func speakerCorrectionsInvalidateThePreviouslyOfferedAttribution() throws {
        var note = fixture()
        let person = MeetingSpeakerIdentity(displayName: "Mira")
        note.speakers = [person]
        note.transcriptSegments[0].speakerID = person.id
        let id = note.transcriptSegments[0].id
        let source = try #require(MeetingFollowUpSource(note: note, segmentID: id))
        #expect(source.citation.contains("labeled Mira"))
        note.renameSpeaker(id: person.id, to: "Meera")
        #expect(source.draft(at: 0, in: note) == nil)
        let corrected = try #require(MeetingFollowUpSource(note: note, segmentID: id))
        #expect(corrected.citation.contains("labeled Meera"))
        note.speakers = []
        #expect(corrected.draft(at: 0, in: note) == nil)
        #expect(MeetingFollowUpSource(note: note, segmentID: id)?.citation.contains("speaker unconfirmed") == true)
    }

    @MainActor @Test
    func correctedMeetingCitationsSurviveReorderingAndCommitOnlyTheReviewedBytes() throws {
        let mic = UUID(), system = UUID()
        let ari = MeetingSpeakerIdentity(displayName: "Ari")
        let sam = MeetingSpeakerIdentity(displayName: "Sam")
        let a = TranscriptSegment(text: "Decision: Pilot only if the team approves.", startTime: 5, endTime: 7,
                                  origin: .final, recordingID: mic, speakerID: ari.id)
        let b = TranscriptSegment(text: "Question: Is Wednesday confirmed?", startTime: 65, endTime: 69,
                                  origin: .final, recordingID: system, speakerID: sam.id)
        var note = MeetingNote(title: "Private meeting title", transcriptSegments: [a, b],
                               audioRecordings: [.init(id: mic, fileName: "mic.caf", source: .microphone),
                                                 .init(id: system, fileName: "remote.caf", source: .systemAudio)],
                               speakers: [ari, sam])
        let sourceA = try #require(MeetingFollowUpSource(note: note, segmentID: a.id))
        let sourceB = try #require(MeetingFollowUpSource(note: note, segmentID: b.id))
        var draft = MeetingFollowUpDraft()
        let addedA = draft.add(sourceA, index: 0, in: note)
        let addedB = draft.add(sourceB, index: 0, in: note)
        try #require(addedA && addedB)
        let opening = "Could you check these two points, please?"
        draft.customOpening = opening
        let initial = try #require(draft.reviewedCopy(in: note))
        let itemA = try #require(draft.items.first)
        let itemB = try #require(draft.items.last)
        draft.move(itemB.id, earlier: true)
        note.renameSpeaker(id: ari.id, to: "Ari K.")
        #expect(draft.reviewedCopy(in: note) == nil)
        let reviewed = try #require(sourceA.updatingSpeaker(in: note))
        let accepted = draft.acceptSpeaker(for: itemA.id, reviewed: reviewed, in: note)
        try #require(accepted)
        let corrected = try #require(draft.reviewedCopy(in: note))
        let expected = """
        \(opening)

        “Question: Is Wednesday confirmed?”

        Recording 2 · block 01:05–01:09 · labeled Sam

        “Decision: Pilot only if the team approves.”

        Recording 1 · block 00:05–00:07 · labeled Ari K.
        """
        #expect(corrected.text.utf8.elementsEqual(expected.utf8))
        let summary = LocalHeuristicSummaryProvider().generateSummary(for: note)
        #expect(summary.decisions == ["Pilot only if the team approves."])
        #expect(summary.openQuestions == ["Is Wednesday confirmed?"])
        let citations = try #require(MeetingRecapSources(summary: summary, note: note))
        let decision = try #require(citations.byKind[.decision]?.first)
        let question = try #require(citations.byKind[.question]?.first)
        #expect(decision.original.map(String.init) == a.text)
        #expect(question.original.map(String.init) == b.text)
        #expect(decision.label.contains("00:05–00:07") && decision.label.contains("Ari K."))
        #expect(question.label.contains("01:05–01:09") && question.label.contains("Sam"))

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let peer = NSPasteboard(name: board.name)
        let writer = SystemTextPasteboardWriter(pasteboard: board)
        try #require(writer.replaceContents(with: "Prior contents"))
        let generation = peer.changeCount
        func copy(_ preview: MeetingFollowUpDraft.ReviewedCopy, _ value: MeetingFollowUpDraft,
                  noteAtCommit: MeetingNote) -> PasteboardWriteOutcome {
            var reads = 0
            return preview.copy(using: writer, currentDraft: { value }) {
                reads += 1
                return reads == 1 ? note : noteAtCommit
            }
        }
        #expect(copy(initial, draft, noteAtCommit: note) == .ownershipChanged)
        var other = note
        other.id = UUID()
        #expect(copy(corrected, draft, noteAtCommit: other) == .ownershipChanged)
        other = note
        other.audioRecordings?[0].hasAudioWriteGap = true
        #expect(copy(corrected, draft, noteAtCommit: other) == .ownershipChanged)
        var replaced = draft
        replaced.remove(try #require(draft.items.last?.id))
        let reselected = replaced.add(reviewed, index: 0, in: note)
        try #require(reselected)
        #expect(replaced.text(in: note) == expected)
        #expect(copy(corrected, replaced, noteAtCommit: note) == .ownershipChanged)
        #expect(peer.changeCount == generation && peer.string(forType: .string) == "Prior contents")
        #expect(copy(corrected, draft, noteAtCommit: note) == .copied)
        let received = try #require(peer.string(forType: .string))
        #expect(received.utf8.elementsEqual(expected.utf8))
        #expect(!received.contains(note.title) && !received.contains(".caf"))
    }

    @Test
    func incompleteAudioLeavesOnlyAnExplicitlyQualifiedBlockReference() throws {
        var note = fixture()
        let words = "First. Second."
        note.transcriptSegments[0].text = words
        note.transcriptSegments[0].endTime = 2
        note.transcriptSegments[0].audioWindows = TranscriptAudioWindow.index(
            chunks: [("First.", 0), ("Second.", 1)], cleaned: words,
            leadingFrames: 0, processedFrames: 32_000, sampleRate: 16_000
        )
        let segmentID = note.transcriptSegments[0].id
        let before = try #require(MeetingFollowUpSource(note: note, segmentID: segmentID))
        try #require(before.excerpt(at: 1, in: note) != nil)
        note.audioRecordings?[0].hasAudioWriteGap = true
        note.audioRecordings?[0].sourceIsUnknown = true
        #expect(before.excerpt(at: 1, in: note) == nil)
        let source = try #require(MeetingFollowUpSource(note: note, segmentID: segmentID))
        let quote = try #require(source.quote(at: 1, in: note))
        #expect(quote.contains("audio incomplete") && quote.contains("input unknown"))
        #expect(quote.contains("block 00:00–00:02") && !quote.contains("audio window"))
        #expect(source.excerpt(at: 1, in: note) == nil)
    }

    @Test
    func sameRecordingIDCannotHideAChangedFileOrLostAudio() throws {
        let note = fixture()
        let source = try #require(MeetingFollowUpSource(note: note, segmentID: note.transcriptSegments[0].id))
        var draft = MeetingFollowUpDraft()
        let added = draft.add(source, index: 1, in: note)
        try #require(added && draft.text(in: note) != nil)
        for change in ["filename", "source", "gap", "origin", "duration"] {
            var changed = note
            switch change {
            case "filename": changed.audioRecordings?[0].fileName = "replacement.caf"
            case "source": changed.audioRecordings?[0].source = .microphone
            case "gap": changed.audioRecordings?[0].hasAudioWriteGap = true
            case "origin": changed.audioRecordings?[0].sourceIsUnknown = true
            default: changed.audioRecordings?[0].duration = 77
            }
            #expect(!source.isCurrent(in: changed), "Stale recording accepted after \(change)")
            #expect(draft.text(in: changed) == nil, "Stale copy offered after \(change)")
        }
        #expect(source.isCurrent(in: note))
    }

    @Test
    func followUpCannotCrossMeetingsRecordingsOrChangedText() throws {
        var note = fixture()
        note.transcriptSegments[0].text = "Cafe\u{301} might be ready."
        let segment = note.transcriptSegments[0]
        let source = try #require(MeetingFollowUpSource(note: note, segmentID: segment.id))
        let draft = try #require(source.draft(at: 0, in: note))
        #expect(Data(draft.utf8).range(of: Data(segment.text.utf8)) != nil)
        var changed = note
        changed.id = UUID()
        #expect(source.draft(at: 0, in: changed) == nil)
        changed = note
        changed.transcriptSegments[0].text = "Café might be ready."
        #expect(source.draft(at: 0, in: changed) == nil)
        changed = note
        changed.transcriptSegments[0].recordingID = UUID()
        #expect(source.draft(at: 0, in: changed) == nil)
        changed = note
        changed.transcriptSegments.append(segment)
        #expect(source.draft(at: 0, in: changed) == nil)
        changed = note
        changed.audioRecordings = []
        #expect(source.draft(at: 0, in: changed) == nil)
        changed = note
        changed.userNotes = "Unrelated notes"
        #expect(source.draft(at: 0, in: changed) == draft)
    }

    @Test
    func emptyOrForeignFinalPassPreservesTheDraftAndAnotherRecordingsEvidence() throws {
        var note = fixture()
        let other = note.transcriptSegments[0]
        let id = UUID()
        let live = TranscriptSegment(text: "Do we have approval?", startTime: 60.8, endTime: 64.9,
                                     origin: .liveDraft, recordingID: id)
        note.audioRecordings?.append(.init(id: id, fileName: "second.caf", source: .microphone))
        note.transcriptSegments.append(live)
        let untouched = try #require(MeetingFollowUpSource(note: note, segmentID: other.id))
        let pending = try #require(MeetingFollowUpSource(note: note, segmentID: live.id))
        #expect(pending.citation.contains("Recording 2 · block 01:00–01:05 · live draft"))
        let before = note
        let final = TranscriptSegment(text: "Approval is pending.", startTime: 0, endTime: 65,
                                      origin: .final, recordingID: id)
        var empty = final
        empty.text = "  \n"
        var collision = final
        collision.id = other.id
        for batch in [[], [empty], [live], [other], [final, other], [final, final], [collision]] {
            let accepted = note.applyFinalSegments(batch, forRecording: id)
            #expect(!accepted)
            #expect(note == before)
            #expect(pending.isCurrent(in: note))
        }
        let accepted = note.applyFinalSegments([final], forRecording: id)
        #expect(accepted)
        #expect(!pending.isCurrent(in: note))
        #expect(untouched.isCurrent(in: note))
        let current = try #require(MeetingFollowUpSource(note: note, segmentID: final.id))
        #expect(current.citation.contains("transcript versions differ"))
        note.revertFinalPass(for: id)
        #expect(!current.isCurrent(in: note))
        #expect(pending.isCurrent(in: note))
        #expect(untouched.isCurrent(in: note))
    }

    @Test
    func malformedTimesAndAbsentEvidenceRefuse() {
        var note = fixture()
        let id = note.transcriptSegments[0].id
        for start in [Double.nan, .infinity, -1, 4000] {
            note.transcriptSegments[0].startTime = start
            #expect(MeetingFollowUpSource(note: note, segmentID: id) == nil)
        }
        note.transcriptSegments[0].startTime = 0
        note.transcriptSegments[0].text = " \n "
        #expect(MeetingFollowUpSource(note: note, segmentID: id) == nil)
    }
}

extension MeetingFollowUpTests {
    @Test
    func repeatedQuotesAndSentencesAcrossChunksUseTheirOwnAudioWindows() throws {
        var note = fixture()
        let text = "Café ☕️. Same words. We might launch Friday. Same words."
        let chunks: [(String, Double?)] = [
            (" Café ☕️.\nSame words. We", 0), ("might   launch Friday.", 20), (" Same words.", 45)
        ]
        let windows = try #require(TranscriptAudioWindow.index(
            chunks: chunks, cleaned: text, leadingFrames: 20_000, processedFrames: 60 * 16_000, sampleRate: 16_000
        ))
        note.transcriptSegments[0].text = text
        note.transcriptSegments[0].audioWindows = windows
        let stored = try JSONEncoder().encode(note)
        let loaded = try JSONDecoder().decode(MeetingNote.self, from: stored)
        let source = try #require(MeetingFollowUpSource(note: loaded, segmentID: loaded.transcriptSegments[0].id))
        let repeated = source.passageIndices(matching: "Same words")
        try #require(repeated.count == 2)
        #expect(source.draft(at: repeated[0], in: loaded)?.contains("audio window 00:01–00:22") == true)
        #expect(source.draft(at: repeated[1], in: loaded)?.contains("audio window 00:46–01:02") == true)
        let index = try #require(source.passages.firstIndex(of: "We might launch Friday."))
        #expect(source.draft(at: index, in: loaded)?.contains("audio window 00:01–00:47") == true)
        note.transcriptSegments[0].text = "Updated text."
        #expect(note.transcriptSegments[0].audioWindows == nil)
        #expect(source.draft(at: index, in: note) == nil)
    }

    @Test
    func invalidTimingDataFallsBackToTheBlockWithoutChangingTheQuote() throws {
        func windows(_ seek: Double?, cleaned: String = "First. Second.") -> [TranscriptAudioWindow]? {
            TranscriptAudioWindow.index(chunks: [("First.", 0), ("Second.", seek)], cleaned: cleaned,
                                        leadingFrames: 0, processedFrames: 480_000, sampleRate: 16_000)
        }
        for seek: Double? in [nil, -1, 0, .nan, .infinity, 30, 50] {
            #expect(windows(seek) == nil)
        }
        #expect(windows(15, cleaned: "Different. Second.") == nil)
        var note = fixture()
        note.transcriptSegments[0].text = "First. Second."
        let id = note.transcriptSegments[0].id
        var damaged = try #require(windows(15))
        damaged[1] = .init(startUTF8: 7, endUTF8: 14, startTime: 10, endTime: 30)
        note.transcriptSegments[0].audioWindows = damaged
        let source = try #require(MeetingFollowUpSource(note: note, segmentID: id))
        let draft = try #require(source.draft(at: 1, in: note))
        #expect(draft.contains("“Second.”"))
        #expect(draft.contains("block 00:00–61:43"))
        #expect(!draft.contains("audio window"))
    }

    @Test
    func leadingSilenceIsAddedBackToWindowTimes() throws {
        let input = [Float](repeating: 0, count: 32_000) + [Float](repeating: 0.4, count: 48_000)
        var settings = TranscriptionConfiguration()
        settings.normalizeAudio = false
        settings.trimSilence = true
        let trimmed = TranscriptionAudioPreprocessor.preprocessWithOffset(input, configuration: settings)
        #expect(trimmed.leadingFrames > 28_000)
        #expect(trimmed.samples == Array(input.dropFirst(trimmed.leadingFrames)))
        let windows = try #require(TranscriptAudioWindow.index(
            chunks: [("First.", 0), ("Last.", 2)], cleaned: "First. Last.",
            leadingFrames: trimmed.leadingFrames, processedFrames: trimmed.samples.count, sampleRate: 16_000
        ))
        #expect(windows[1].startTime > 3.75)
        #expect(abs(windows[1].endTime - 5) < 0.00001)
        settings.trimSilence = false
        let full = TranscriptionAudioPreprocessor.preprocessWithOffset(input, configuration: settings)
        #expect(full.leadingFrames == 0)
        #expect(full.samples == input)
    }

    @Test
    func cleanLiveDrainTransfersOnlyTheRecognizerAndReplaysTheSavedFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try MeetingAudioStore(directoryURL: root)
        let recorder = try store.makeRecorder(noteID: UUID(), recordingID: UUID(), source: .microphone)
        let saved = [Float](repeating: 0.1, count: 32_000)
        try await recorder.append(.init(samples: saved, frameCount: saved.count, sampleRate: 16_000), level: 0.1)
        let recording = await recorder.finish(fallbackMetrics: nil)

        let engine = WhisperKitTranscriptionEngine(startup: .liveMeeting, decode: { samples in
            if samples.count == 16_000 { return "Live only" }
            guard samples.count == 32_000 else { throw WhisperEngineError.noTranscript }
            return "From saved audio"
        })
        let rolling = MeetingRollingTranscriptionService(engine: engine)
        let config = TranscriptionConfiguration(model: .baseEnglish, trimSilence: false, normalizeAudio: false)
        try await rolling.start(configuration: config)
        #expect(await rolling.takeEngineForFinalPass() == nil)
        _ = try await rolling.append(.init(samples: Array(saved.prefix(16_000)), frameCount: 16_000,
                                           sampleRate: 16_000), level: 0.1)
        let live = try await rolling.finish()
        #expect(live.map(\.text) == ["Live only"])
        let transferred = await rolling.takeEngineForFinalPass()
        let prepared = try #require(transferred)
        #expect(prepared === engine)
        #expect(await rolling.takeEngineForFinalPass() == nil)
        await #expect(throws: CancellationError.self) { try await rolling.start(configuration: config) }
        await rolling.cancel()
        let service = MeetingFinalTranscriptionService(audioStore: store, makeEngine: { TimedMeetingEngine() })
        let final = try await service.transcribe(recording: recording, configuration: config, reusing: prepared)
        #expect(final.map(\.text) == ["From saved audio"])
        #expect(final.first?.recordingID == recording.id)
        #expect(final.first?.origin == .final)
    }

    @Test
    func cancelledOrFailedLivePassCannotHandOffAnEngine() async throws {
        let engine = WhisperKitTranscriptionEngine(startup: .liveMeeting, decode: { _ in
            throw WhisperEngineError.contextInitializationFailed
        })
        let rolling = MeetingRollingTranscriptionService(engine: engine)
        try await rolling.start(configuration: .init())
        await rolling.cancel()
        #expect(await rolling.takeEngineForFinalPass() == nil)
        try await rolling.start(configuration: .init())
        _ = try await rolling.append(.init(samples: Array(repeating: 0.1, count: 16_000),
                                            frameCount: 16_000, sampleRate: 16_000), level: 0.1)
        await #expect(throws: WhisperEngineError.self) { _ = try await rolling.finish() }
        #expect(await rolling.takeEngineForFinalPass() == nil)
    }

    @Test
    @MainActor
    func savedAudioReplayCarriesWindowMetadataWithoutSplittingTheFinalTranscript() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try MeetingAudioStore(directoryURL: directory)
        let id = UUID()
        let recordingID = UUID()
        let recorder = try store.makeRecorder(noteID: id, recordingID: recordingID, source: .systemAudio)
        let samples = [Float](repeating: 0.1, count: 64_000)
        try await recorder.append(.init(samples: samples, frameCount: samples.count, sampleRate: 16_000), level: 0.1)
        let recording = await recorder.finish(fallbackMetrics: nil)
        let service = MeetingFinalTranscriptionService(audioStore: store, makeEngine: { TimedMeetingEngine() },
                                                       readChunkFrames: 8_000)
        let result = try await service.transcribe(recording: recording, configuration: .init())
        try #require(result.count == 1)
        #expect(result[0].text == "First. Second.")
        let note = MeetingNote(id: id, transcriptSegments: result, audioRecordings: [recording])
        let source = try #require(MeetingFollowUpSource(note: note, segmentID: result[0].id))
        #expect(source.draft(at: 1, in: note)?.contains("audio window 00:02–00:04") == true)

        // Inspect the actual CAF frame selection. The injected sink never
        // connects an output device and never plays sound.
        let arbiter = VoiceSessionArbiter()
        var spans = [Range<Int64>]()
        var stops = 0
        var callbacks = [@Sendable () -> Void]()
        let player = MeetingExcerptPlayer(store: store, arbiter: arbiter) { file, frames, done in
            #expect(file.length == 64_000)
            spans.append(frames)
            callbacks.append(done)
            return { stops += 1 }
        }
        let first = UUID(), second = UUID()
        try player.play(source, index: 0, note: note, owner: first)
        try player.play(source, index: 1, note: note, owner: second)
        #expect(spans == [0..<32_000, 32_000..<64_000])
        #expect(stops == 1)
        player.stop(owner: first)
        callbacks[0]()
        await Task.yield()
        #expect(player.owner == second)
        #expect(stops == 1)
        let lease = try arbiter.acquire(for: .dictation)
        #expect(player.owner == nil)
        #expect(stops == 2)
        #expect(throws: MeetingAudioStoreError.self) {
            try player.play(source, index: 0, note: note, owner: first)
        }
        arbiter.release(lease)
        var changed = note
        changed.audioRecordings?[0].fileName = "other.caf"
        #expect(throws: MeetingAudioStoreError.self) {
            try player.play(source, index: 0, note: changed, owner: first)
        }
        changed = note
        changed.transcriptSegments[0].text = "Superseded."
        #expect(throws: MeetingAudioStoreError.self) {
            try player.play(source, index: 1, note: changed, owner: second)
        }
        #expect(spans.count == 2)
        try player.play(source, index: 1, note: note, owner: second)
        callbacks[2]()
        let deadline = ContinuousClock.now + .seconds(1)
        while player.owner != nil, ContinuousClock.now < deadline { await Task.yield() }
        #expect(stops == 3)
        #expect(player.owner == nil)
    }
}

private final class TimedMeetingEngine: TranscriptionEngine {
    private var frames = 0
    func updateConfiguration(_ configuration: TranscriptionConfiguration) async throws {}
    func isPrepared() async -> Bool { true }
    func prepare() async throws {}
    func startSession() async throws { frames = 0 }
    func appendAudio(_ chunk: AudioChunk) async { frames += chunk.frameCount }
    func previewTranscript() async -> PreviewTranscript? { nil }
    func cancelSession() async {}
    func statusSummary() async -> String { "ready" }
    func finishSession(metrics: AudioCaptureSessionMetrics) async throws -> FinalTranscript {
        let text = "First. Second."
        let windows = TranscriptAudioWindow.index(chunks: [("First.", 0), ("Second.", 2)], cleaned: text,
                                                  leadingFrames: 0, processedFrames: frames, sampleRate: metrics.sampleRate)
        return .init(rawText: text, cleanedText: text, duration: metrics.duration, audioWindows: windows)
    }
}

extension MeetingFollowUpTests {
    @Test
    func savedAlignmentRetainsRepeatedUnicodeWordsAndOriginalLeadingTrim() throws {
        let original = " Café. Café. 最後。"
        let audio = [Float](repeating: 0, count: 16_000 * 14)
        let pieces = TranscriptAudioWindow.separatedByPauses(
            text: original, start: 2, end: 14, words: [
                .init(text: " Café.", start: 2.25, end: 4, probability: 0.91),
                .init(text: " Café.", start: 6, end: 7, probability: 0.90),
                .init(text: " 最後。", start: 11, end: 13, probability: 0.90)
            ], audio: audio)
        #expect(pieces.map(\.text).joined().utf8.elementsEqual(original.utf8))
        let windows = try #require(TranscriptAudioWindow.index(
            chunks: pieces, cleaned: "Café. Café. 最後。", leadingFrames: 8_000,
            processedFrames: audio.count, sampleRate: 16_000))
        #expect(windows.map(\.startTime) == [2.5, 5.5, 9.5])
        #expect(windows.map(\.endTime) == [5.5, 9.5, 14.5])
        #expect(windows.map(\.startUTF8) == [0, 7, 14])
        #expect(windows.map(\.endUTF8) == [6, 13, 23])
    }

    @Test
    func savedAlignmentRefusesUncertainCutsAndKeepsOriginalVADBoundary() {
        typealias Word = TranscriptAudioWindow.AlignedWord
        let first = Word(text: " First.", start: 2, end: 3, probability: 0.9)
        let last = Word(text: " Last.", start: 6, end: 7, probability: 0.9)
        let quiet = [Float](repeating: 0, count: 16_000 * 9)
        func check(_ words: [Word], audio: [Float], original: String? = nil) {
            let text = original ?? words.map(\.text).joined()
            let chunks = TranscriptAudioWindow.separatedByPauses(
                text: text, start: 1, end: 8, words: words, audio: audio)
            #expect(chunks.count == 1)
            #expect(chunks.first?.seek == 1)
            #expect(chunks.first?.text == text)
        }
        check([first, last], audio: quiet, original: "First. Revised.")
        check([first, last], audio: Array(quiet.prefix(16_000)))
        check([first, last], audio: [Float](repeating: 0.005, count: quiet.count))
        for peak: Float in [0.03, -0.4, .nan, .infinity] {
            var corrupt = quiet
            corrupt[72_000] = peak
            check([first, last], audio: corrupt)
        }
        for end in [0.0, 2, 4.01, 6.2, .infinity, .nan] {
            check([Word(text: " First.", start: 2, end: end, probability: 0.9), last], audio: quiet)
        }
        for confidence: Float in [0.1, .nan, .infinity, 1.1] {
            check([first, Word(text: last.text, start: 6, end: 7, probability: confidence)], audio: quiet)
        }
        check([Word(text: " First,", start: 2, end: 3, probability: 0.9), last], audio: quiet)
        check([first, Word(text: "Last.", start: 6, end: 7, probability: 0.9)], audio: quiet)
        check([first, last, Word(text: " More.", start: 7.1, end: 10, probability: 0.9)], audio: quiet)
    }
}
