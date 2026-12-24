import Foundation
import Testing
@testable import Cadence

struct MeetingFollowUpTests {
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
