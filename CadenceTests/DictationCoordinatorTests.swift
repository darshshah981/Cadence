import AppKit
import AVFoundation
import CoreAudio
import Foundation
import Testing
@testable import Cadence

@MainActor
struct DictationCoordinatorTests {
    @Test
    func cleanupCueDistinguishesPossibleEditsFromActualPayloadChanges() async throws {
        var off = TranscriptionConfiguration()
        off.appAwarePolishingEnabled = false
        off.currentVocabularyEnabled = false
        #expect(HUDWritingCue.dictation(off, hasShortcuts: false) == nil)
        #expect(HUDWritingCue.dictation(off, hasShortcuts: true) == .cleanupEnabled)
        #expect(HUDWritingCue.result(spoken: "  Hello ", written: "Hello") == nil)
        #expect(HUDWritingCue.result(spoken: "Return", written: "") == nil)
        #expect(HUDWritingCue.result(spoken: "Here is the note", written: "Here is the note.") == .polished)
        for targeted in [false, true] {
            for enabled in [false, true] {
                let spoken = "Meet Thursday, actually Friday."
                let fixture = DictationCoordinatorFixture(target: targeted ? Self.capture() : nil, transcript: spoken)
                var setup = off
                setup.resolveSpokenCorrections = enabled
                _ = try await fixture.coordinator.updateTranscriptionConfiguration(setup)
                var states: [HUDState] = []
                fixture.coordinator.onHUDChange = { states.append($0) }
                await fixture.coordinator.startDictation()
                await fixture.coordinator.finishDictation()
                let preparation = try #require(states.first(where: { $0.visualState.representsCapture }))
                #expect(preparation.writingCue == (enabled ? .cleanupEnabled : nil))
                let delivery = try #require(states.last)
                #expect(delivery.writingCue == (enabled ? .polished : nil))
                if !targeted { #expect(delivery.visualState == .copied) }
                let actual = targeted ? fixture.insertion.values.first : fixture.pasteboard.value
                #expect(actual?.trimmingCharacters(in: .whitespaces) == (enabled ? "Meet Friday." : spoken))
            }
        }
    }

    @Test
    func silentReleaseSkipsModelAndKeepsHistoryClipboardAndEditorUntouched() async {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Unwanted word")
        fixture.audio.duration = 0.307
        fixture.audio.speechDetected = false
        var outcomes: [HUDVisualState] = []
        var published = 0
        fixture.coordinator.onHUDChange = { outcomes.append($0.visualState) }
        fixture.coordinator.onTranscript = { _, _, _, _ in published += 1 }
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        #expect(fixture.engine.cancelCount == 1 && fixture.arbiter.activeKind == nil)
        #expect(fixture.engine.prepareCount == 0)
        #expect(published == 0 && fixture.insertion.events.isEmpty)
        #expect(fixture.pasteboard.changeCount == 0)
        #expect(!outcomes.contains(.transcribing) && !outcomes.contains(.preparingModel))
        #expect(!outcomes.contains(.success) && outcomes.last == HUDState.logoIdle.visualState)
    }

    @Test
    func flatMicrophoneInputIsDistinctFromUnrecognizedSpeech() async {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Unwanted word")
        fixture.audio.duration = 8.824
        fixture.audio.speechDetected = false
        var outcomes: [HUDVisualState] = []
        var published = 0
        fixture.coordinator.onHUDChange = { outcomes.append($0.visualState) }
        fixture.coordinator.onTranscript = { _, _, _, _ in published += 1 }
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        #expect(fixture.engine.cancelCount == 1 && fixture.arbiter.activeKind == nil)
        #expect(!outcomes.contains(.transcribing) && !outcomes.contains(.preparingModel))
        #expect(outcomes.last == .error(message: CadenceError.audioInputUnavailable.localizedDescription))
        #expect(HUDContentSizing.compactErrorText(
            for: CadenceError.audioInputUnavailable.localizedDescription
        ) == "No mic signal")
        #expect(published == 0 && fixture.insertion.events.isEmpty && fixture.pasteboard.changeCount == 0)
    }

    @Test
    func aQuietSignalIsNeverDiagnosedAsFlatInput() {
        func metrics(_ peak: Double, _ duration: Double) -> AudioCaptureSessionMetrics {
            .init(duration: duration, frameCount: Int(duration * 16_000), sampleRate: 16_000,
                  speechDetected: false, speechFrameCount: 0, peakLevel: peak)
        }
        #expect(!metrics(0.000_001, 8).hasNoInputSignal(interrupted: false))
        #expect(!metrics(0, 8).hasNoInputSignal(interrupted: true))
        #expect(!metrics(0, 0.799).hasNoInputSignal(interrupted: false))
        #expect(metrics(0, 0.8).hasNoInputSignal(interrupted: false))
        #expect(!metrics(0, 0.8).isSilentTap(interrupted: false))
    }

    @Test(arguments: ["starting", "recording", "processing"])
    func lostMicrophoneGrantCannotPublishAnEnding(stage: String) async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Withdrawn take")
        let recorder = fixture.coordinator.makeEndingRecorder { true }
        fixture.engine.suspendStart = stage == "starting"
        fixture.engine.suspendFinish = stage == "processing"
        let deadline = ContinuousClock.now + .seconds(4)
        recorder.start()
        let take = try #require(recorder.takeID)
        if stage == "starting" {
            while fixture.engine.startContinuation == nil, ContinuousClock.now < deadline { await Task.yield() }
            let resume = try #require(fixture.engine.startContinuation)
            fixture.permissions.microphoneGranted = false
            resume.resume()
        } else {
            while recorder.phase == .starting, ContinuousClock.now < deadline { await Task.yield() }
            try #require(recorder.phase == .recording)
            fixture.audio.emit(1)
            if stage == "recording" { fixture.permissions.microphoneGranted = false }
            recorder.stop()
            if stage == "processing" {
                while fixture.engine.finishContinuation == nil, ContinuousClock.now < deadline { await Task.yield() }
                let resume = try #require(fixture.engine.finishContinuation)
                fixture.permissions.microphoneGranted = false
                resume.resume()
            }
        }
        while fixture.arbiter.activeKind != nil, ContinuousClock.now < deadline { await Task.yield() }
        #expect(fixture.arbiter.activeKind == nil && recorder.takeID == nil)
        #expect(fixture.audio.startCount == (stage == "starting" ? 0 : 1))
        #expect(fixture.audio.stopCount == fixture.audio.startCount)
        #expect(recorder.appendReviewedEnding(takeID: take, to: "Original") == nil)
        #expect(fixture.insertion.events.isEmpty && fixture.pasteboard.changeCount == 0)
        if stage == "recording" { #expect(fixture.engine.finishedSamples.isEmpty) }
    }

    @Test
    func voiceEndingRequiresReviewAndNeverRunsCommandsOrInserts() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Friday press enter")
        let recorder = fixture.coordinator.makeEndingRecorder { true }
        let meeting = try fixture.arbiter.acquire(for: .meeting)
        recorder.start()
        #expect(fixture.audio.startCount == 0)
        fixture.arbiter.release(meeting)
        recorder.start()
        while recorder.phase == .starting { await Task.yield() }
        try #require(recorder.phase == .recording)
        fixture.audio.emit(7)
        fixture.audio.emit(9)
        recorder.stop()
        while recorder.phase == .processing { await Task.yield() }
        #expect(recorder.phase == .review("Friday press enter", interrupted: false))
        #expect(fixture.engine.finishedSamples == [7, 9])
        let take = try #require(recorder.takeID)
        #expect(recorder.appendReviewedEnding(takeID: take, to: "We can deliver") == "We can deliver Friday press enter")
        #expect(recorder.appendReviewedEnding(takeID: take, to: "We can deliver") == nil)
        #expect(fixture.insertion.events.isEmpty && fixture.pasteboard.changeCount == 0)
        #expect(fixture.arbiter.activeKind == nil)
        recorder.discard()
        #expect(recorder.appendReviewedEnding(takeID: take, to: "Previous") == nil)
        recorder.start()
        while recorder.phase == .starting { await Task.yield() }
        recorder.discard()
        while recorder.phase == .cancelling { await Task.yield() }
        #expect(fixture.audio.stopCount == 2 && fixture.arbiter.activeKind == nil)
        #expect(recorder.phase == .idle)
    }

    @Test
    func repeatedEndingControlsCannotConsumeAnotherTakeOrChangeTheOriginal() async throws {
        let source = "We can deliver\n"
        let words = "Friday press enter"
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: words)
        var item = TranscriptHistoryItem(text: source)
        item.deliveryNotice = .interrupted
        let archive = TranscriptHistoryArchive(items: [item])
        let data = archive.data
        let original = InterruptedDictationSource.saved(item)
        let retention = TranscriptHistoryRetention(enabled: false)
        var valid = true
        let recorder = fixture.coordinator.makeEndingRecorder {
            valid && original.isCurrent(archive: archive, retention: retention)
        }
        func take() async throws -> UUID {
            recorder.start()
            while recorder.phase == .starting { await Task.yield() }
            try #require(recorder.phase == .recording)
            let id = try #require(recorder.takeID)
            fixture.audio.emit(1)
            recorder.stop()
            while recorder.phase == .processing { await Task.yield() }
            try #require(recorder.phase == .review(words, interrupted: false))
            try #require(recorder.takeID == id && fixture.arbiter.activeKind == nil)
            return id
        }

        let first = try await take()
        recorder.start()
        #expect(recorder.takeID == first && fixture.audio.startCount == 1)
        let amended = try #require(recorder.appendReviewedEnding(takeID: first, to: source))
        #expect(amended == source + words)
        #expect(recorder.appendReviewedEnding(takeID: first, to: amended) == nil)
        #expect(recorder.takeID == nil && recorder.phase == .idle)

        let second = try await take()
        #expect(first != second)
        recorder.discard(takeID: first)
        #expect(recorder.appendReviewedEnding(takeID: first, to: amended) == nil)
        #expect(recorder.takeID == second && recorder.phase == .review(words, interrupted: false))
        valid = false
        #expect(recorder.appendReviewedEnding(takeID: second, to: amended) == nil)
        valid = true
        #expect(recorder.appendReviewedEnding(takeID: second, to: amended) == nil)
        #expect(recorder.phase == .idle && recorder.takeID == nil)
        #expect(archive.items.first?.text == source && archive.data == data)
        #expect(fixture.insertion.events.isEmpty && fixture.pasteboard.changeCount == 0)
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test
    func expiringPartialCannotReceiveALateVoiceEnding() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Late words")
        var current = true
        let recorder = fixture.coordinator.makeEndingRecorder { current }
        fixture.engine.suspendFinish = true
        recorder.start()
        while recorder.phase == .starting { await Task.yield() }
        try #require(recorder.phase == .recording)
        let expiredTake = try #require(recorder.takeID)
        fixture.audio.emit(1)
        recorder.stop()
        while fixture.engine.finishContinuation == nil { await Task.yield() }
        current = false
        fixture.engine.finishContinuation?.resume()
        while recorder.phase == .processing { await Task.yield() }
        #expect(recorder.phase == .idle)
        #expect(recorder.appendReviewedEnding(takeID: expiredTake, to: "Expired") == nil)
        #expect(fixture.arbiter.activeKind == nil)
        #expect(fixture.insertion.events.isEmpty && fixture.pasteboard.changeCount == 0)
    }

    @Test
    func deliveryLabelsKeepRecoveryBoundToItsSnapshotAndEvidence() throws {
        let text = "First sentence. Last sentence."
        let notices: [DictationDeliveryNotice] = [
            .cursorAdvanced, .eventsPosted, .checkEditor, .notInserted, .clipboardOnly, .interrupted, .returnSkipped
        ]
        let items = notices.map { notice in
            var item = TranscriptHistoryItem(text: text)
            item.deliveryNotice = notice
            return item
        }
        let reopened = try JSONDecoder().decode([TranscriptHistoryItem].self, from: JSONEncoder().encode(items))
        #expect(reopened == items)
        #expect(Set(notices.map(\.title)).count == notices.count)
        #expect(!HUDVisualState.success.accessibilityLabel.contains("inserted"))
        let review = TranscriptHistorySearch(text: "", scope: .review, revision: UUID())
        let matches = try review.find(in: reopened).map(\.item.deliveryNotice)
        #expect(matches == [.eventsPosted, .checkEditor, .notInserted, .interrupted, .returnSkipped])
        var archive = TranscriptHistoryArchive(items: reopened)
        let retention = TranscriptHistoryRetention(enabled: false)
        for item in reopened {
            let source = InterruptedDictationSource.saved(item)
            let remainder = source.remainder(after: "First sentence.", archive: archive, retention: retention)
            let canRecover = item.deliveryNotice == .eventsPosted || item.deliveryNotice == .returnSkipped ||
                item.deliveryNotice == .checkEditor
            #expect(remainder == (canRecover ? " Last sentence." : nil))
            #expect(item.unsentText == nil)
            let target = HUDViewModel.CopyTarget(id: item.id, notice: item.deliveryNotice, hasUnsentText: false)
            #expect(target.requiresReview == (canRecover || item.deliveryNotice == .interrupted))
        }

        var draft = TranscriptHistoryItem(text: text, composeOriginalText: "Write two sentences.")
        draft.deliveryNotice = .eventsPosted
        archive.prepend(draft)
        let snapshot = InterruptedDictationSource.saved(draft)
        #expect(snapshot.remainder(after: "First sentence.", archive: archive, retention: retention) == " Last sentence.")
        archive.annotate(at: 0, notice: .cursorAdvanced)
        #expect(snapshot.remainder(after: "First sentence.", archive: archive, retention: retention) == nil)
        #expect(archive.items.first?.text == text)
    }

    @Test
    func recoverFromVisibleEndingWithoutTrustingTheLastAttemptedBatch() throws {
        let text = "Meet Jo at noon.\nBring Jo the 👩🏽‍💻 notes."
        var item = TranscriptHistoryItem(text: text)
        item.deliveryNotice = .checkEditor
        item.stoppedAfterUTF16 = 16
        let archive = TranscriptHistoryArchive(items: [item])
        var retention = TranscriptHistoryRetention(enabled: false)
        let saved = InterruptedDictationSource.saved(item)
        let tail = " at noon.\nBring Jo the 👩🏽‍💻 notes."
        #expect(saved.remainder(after: "Meet Jo", archive: archive, retention: retention) == tail)
        #expect(DictationRemainder.find(after: "Jo", in: text) == .repeated)
        #expect(DictationRemainder.find(after: "notes.", in: text) == .complete)
        #expect(DictationRemainder.find(after: "👩", in: text) == .missing)
        #expect(DictationRemainder.find(after: "👩🏽‍💻", in: text) == .found(" notes."))
        let removed = try #require(archive.removing(item))
        #expect(saved.remainder(after: "Meet Jo", archive: removed, retention: retention) == nil)

        let start = ContinuousClock.now
        _ = retention.route(text, permit: nil, notice: .returnSkipped, now: start)
        let temporary = InterruptedDictationSource.temporary(try #require(retention.temporary?.id))
        func remaining(at seconds: Int) -> String? {
            temporary.remainder(after: "Meet Jo", archive: archive, retention: retention, now: start + .seconds(seconds))
        }
        #expect(remaining(at: 119) == tail)
        #expect(remaining(at: 120) == nil)
    }

    @Test
    func editedPartialCopyNeedsTheSameUnexpiredSource() throws {
        var item = TranscriptHistoryItem(text: "We can deliver")
        item.deliveryNotice = .interrupted
        let archive = TranscriptHistoryArchive(items: [item])
        var retention = TranscriptHistoryRetention(enabled: false)
        let start = ContinuousClock.now
        let edit = "We can deliver Friday, subject to approval.\nPlease confirm."
        let saved = InterruptedDictationSource.saved(item)
        #expect(item.copyActionTitle == "Copy partial transcript")
        #expect(saved.reviewedText(edit, archive: archive, retention: retention) == edit)
        #expect(archive.items.first?.text == "We can deliver")
        let removed = try #require(archive.removing(item))
        #expect(saved.reviewedText(edit, archive: removed, retention: retention) == nil)

        let savedFirst = retention.route(item.text, permit: nil, notice: .interrupted, now: start)
        #expect(!savedFirst)
        let id = try #require(retention.temporary?.id)
        let temporary = InterruptedDictationSource.temporary(id)
        func copy(at seconds: Int) -> String? {
            temporary.reviewedText(edit, archive: archive, retention: retention, now: start + .seconds(seconds))
        }
        #expect(copy(at: 119) == edit)
        #expect(retention.words(for: id, now: start + .seconds(119)) == item.text)
        #expect(copy(at: 120) == nil)
        let savedNext = retention.route(item.text, permit: nil, notice: .interrupted, now: start + .seconds(121))
        #expect(!savedNext)
        #expect(copy(at: 122) == nil)
    }

    @Test
    func deletingReviewedHistoryRemovesBothTextsAndRejectsLateComposeWrites() throws {
        let keep = TranscriptHistoryItem(text: "Unrelated note")
        let draft = TranscriptHistoryItem(text: "Old draft", composeOriginalText: "Spoken source")
        let updated = TranscriptHistoryItem(id: draft.id, text: "Revised draft",
                                            createdAt: draft.createdAt, composeOriginalText: draft.composeOriginalText)
        var archive = TranscriptHistoryArchive(items: [keep])
        archive.upsert(draft)
        archive.upsert(updated)
        #expect(archive.removing(draft) == nil)
        var deleted = try #require(archive.removing(updated))
        #expect(!deleted.containsCurrent(updated))
        deleted.upsert(updated)
        let savedBytes = try #require(deleted.data)
        let reopened = TranscriptHistoryArchive(data: savedBytes)
        #expect(reopened.items == [keep])
        let exported = TranscriptHistoryMarkdownFormatter.markdown(for: reopened.items)
        #expect(!exported.contains("Spoken source") && !exported.contains("Revised draft"))
        let lookup = TranscriptHistorySearch(text: "Spoken source", scope: .all, revision: UUID())
        let results = try lookup.find(in: reopened.items)
        #expect(results.isEmpty)
        var retention = TranscriptHistoryRetention(enabled: true)
        retention.removed(updated.id, wasLatest: true)
        #expect(!retention.usesArchive)
        let permit = retention.permit
        let save = retention.route("Next recording", permit: permit)
        #expect(save && retention.usesArchive)
        retention.setEnabled(false)
        _ = retention.route(updated.text, permit: nil, sourceID: updated.id)
        retention.removed(keep.id, wasLatest: false)
        #expect(retention.temporary != nil)
        retention.removed(updated.id, wasLatest: true)
        #expect(retention.temporary == nil)
    }

    @Test
    func incrementalHistoryPreservesLegacyEntriesAndDeliveryUpdates() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let existing = (0..<5_000).map {
            TranscriptHistoryItem(text: "Weekly update \($0) — review [Thursday], then Friday.",
                                  createdAt: Date(timeIntervalSinceReferenceDate: Double($0)))
        }
        let legacy = try encoder.encode(existing)
        var archive = TranscriptHistoryArchive(data: legacy)
        let item = TranscriptHistoryItem(text: "Review ],[ \"quoted\"\nZoë 🚀", analyticsSessionID: "new")
        let clock = ContinuousClock()
        let baselineStart = clock.now
        var expected = TranscriptHistoryPolicy.inserting(item, into: existing)
        let firstWrite = try encoder.encode(expected)
        expected[0].deliveryNotice = .checkEditor
        let secondWrite = try encoder.encode(expected)
        let baselineTime = baselineStart.duration(to: clock.now)

        let start = clock.now
        archive.prepend(item)
        let inserted = archive.data
        archive.annotate(at: 0, notice: .checkEditor)
        let updated = archive.data
        let elapsed = start.duration(to: clock.now)
        print("Synthetic history entries=\(archive.items.count) bytes=\(secondWrite.count) full=\(baselineTime) incremental=\(elapsed)")
        let before = try decoder.decode([TranscriptHistoryItem].self, from: #require(inserted))
        let after = try decoder.decode([TranscriptHistoryItem].self, from: #require(updated))
        let initial = try decoder.decode([TranscriptHistoryItem].self, from: firstWrite)
        #expect(before == initial)
        #expect(after == expected)
        #expect(after == archive.items)

        // An editor without range evidence can carry its warning in the
        // first submission. The archive must match the former two-write result.
        var onePass = TranscriptHistoryArchive(data: legacy)
        var warned = item
        warned.deliveryNotice = .checkEditor
        onePass.prepend(warned)
        let single = try #require(onePass.data)
        #expect(try decoder.decode([TranscriptHistoryItem].self, from: single) == after)
        print("Synthetic archive bytes submitted before=\(firstWrite.count + secondWrite.count) after=\(single.count)")

        let draft = TranscriptHistoryItem(id: existing[24].id, text: "Updated draft", composeOriginalText: "Original request")
        archive.upsert(draft)
        archive.annotate(at: 1, notice: .returnSkipped)
        let reloaded = TranscriptHistoryArchive(data: archive.data)
        #expect(reloaded.items == archive.items)
        #expect(reloaded.items.count == existing.count + 1)
        #expect(reloaded.items.first == draft)
        #expect(reloaded.items[1].deliveryNotice == .returnSkipped)

        var damaged = TranscriptHistoryArchive(data: Data("[broken".utf8))
        damaged.prepend(item)
        #expect(damaged.unreadable && damaged.data == nil)
        #expect(damaged.items == [item])
    }

    @Test
    func searchFindsRecoverableWordsAndOriginalComposeRequestsBeyondThePreview() throws {
        var archive = (0..<5_000).map {
            TranscriptHistoryItem(text: "Update \($0) on the delivery schedule for next Tuesday.")
        }
        let draft = TranscriptHistoryItem(text: "Meet at noon.", composeOriginalText: "Ask Zoë to meet at noon.")
        var interrupted = TranscriptHistoryItem(text: String(repeating: "Earlier words ", count: 24) + "Call Zoë")
        interrupted.deliveryNotice = .interrupted
        var clipboard = TranscriptHistoryItem(text: "Send Zoë the notes")
        clipboard.deliveryNotice = .clipboardOnly
        archive.append(contentsOf: [draft, interrupted, clipboard])
        let revision = UUID()
        let search = TranscriptHistorySearch(text: "ZOE", scope: .all, revision: revision)
        let start = ContinuousClock.now
        let matches = try search.find(in: archive)
        let elapsed = start.duration(to: .now)
        print("Synthetic history search entries=\(archive.count) elapsed=\(elapsed)")
        #expect(matches.map(\.id) == [draft.id, interrupted.id, clipboard.id])
        let first = try #require(matches.first)
        #expect(first.inOriginal)
        #expect(first.excerpt?.contains("Zoë") == true)
        #expect(first.item.text == "Meet at noon.")
        let review = TranscriptHistorySearch(text: "zoe", scope: .review, revision: revision)
        let recovered = try review.find(in: archive)
        #expect(recovered.map(\.id) == [interrupted.id])
        #expect(recovered.first?.excerpt?.hasSuffix("Call Zoë") == true)
        #expect(recovered.first?.item.text == interrupted.text)
        let sections = search.sections(for: first.item)
        #expect(sections.map(\.id) == [.original, .draft])
        #expect(sections.last?.text == draft.text)
        let plain = try #require(review.sections(for: interrupted).first)
        #expect(plain.id == .transcript)
        #expect(plain.text == interrupted.text)
        let hit = try #require(plain.hit)
        #expect(String(plain.text[hit]) == "Zoë")
        let pasteboard = DictationPasteboardFake()
        let copied = TranscriptCopyCommit.perform(first.item.text, using: pasteboard) {}
        #expect(copied && pasteboard.value == draft.text)
    }


    @Test
    func delayedCaretKeepsEveryBatchInOrder() async throws {
        let text = String(repeating: "🚀 fifteen chars!", count: 16)
        let poster = DictationRecordingPoster()
        let insertion = TextInsertionService(isAccessibilityTrusted: { true }, unicodePosterFactory: { poster })
        var acknowledged = 0
        var reads = 0
        let pin = try #require(DictationSelectionPin {
            guard !poster.posted.isEmpty else { return NSRange(location: 5, length: 2) }
            // The editor reports a partial prefix on the first read per batch.
            reads += 1
            let length = poster.posted.utf16.count
            return NSRange(location: 5 + length - (reads.isMultiple(of: 2) ? 0 : 1), length: 0)
        })
        let start = ContinuousClock.now
        try await insertion.insert(text) { count in
            guard await pin.awaitProgress(postedUTF16Count: count, acknowledged: acknowledged,
                                          fieldIsCurrent: { true }) else { throw CadenceError.insertionInterrupted }
            acknowledged = count
        }
        let complete = await pin.awaitProgress(postedUTF16Count: text.utf16.count, acknowledged: acknowledged,
                                                fieldIsCurrent: { true })
        print("Simulated 16-batch delivery: \(start.duration(to: .now)), \(reads) range reads")
        #expect(complete && poster.posted == text && reads == 32)
    }

    @Test
    func collapsedSelectionCannotReappearWhileWaitingForEditor() async throws {
        let original = NSRange(location: 8, length: 3)
        var observations = [original, NSRange(location: 8, length: 0), original, NSRange(location: 24, length: 0)]
        let pin = try #require(DictationSelectionPin {
            observations.isEmpty ? nil : observations.removeFirst()
        })
        #expect(!(await pin.awaitProgress(postedUTF16Count: 16, fieldIsCurrent: { true })))
        #expect(observations.count == 1)
    }

    @Test(arguments: [true, false])
    func editorCannotRewindBehindAcknowledgedProgress(betweenBatches: Bool) async throws {
        var observations = [NSRange(location: 4, length: 0)]
        if !betweenBatches { observations.append(NSRange(location: 21, length: 0)) }
        observations += [NSRange(location: 12, length: 0), NSRange(location: 36, length: 0)]
        let pin = try #require(DictationSelectionPin {
            observations.isEmpty ? nil : observations.removeFirst()
        })
        let matched = await pin.awaitProgress(postedUTF16Count: 32, acknowledged: betweenBatches ? 16 : 0,
                                              fieldIsCurrent: { true })
        #expect(!matched)
        #expect(observations.count == 1)
    }

    @Test(arguments: ["pinned", "moved", "noRange", "selection", "otherPath", "otherApp", "noLaunch", "compose", "searchBox"])
    func onlyAPinnedTextEditCaretCanReceiveLargerDictationEvents(_ scenario: String) async throws {
        let trusted = ComposeTextEditApplicationIdentity.self
        let target = ApplicationTargetCapture(process: .init(
            processIdentifier: 88,
            bundleIdentifier: scenario == "otherApp" ? "com.google.Chrome" : trusted.bundleIdentifier,
            bundleURL: scenario == "otherPath" ? URL(fileURLWithPath: "/Applications/Other.app") : trusted.bundleURL,
            incarnation: UUID(), launchDate: scenario == "noLaunch" ? nil : Date()
        ), identityRevision: 1, captureRevision: 1, source: scenario == "compose" ? .scribeAccessibility : .dictation)
        // The joined emoji would straddle a fixed-width split. Count both
        // the down/up pair and actual UTF-16 progress through the coordinator.
        let prefix = String(repeating: "a", count: 62)
        let words = prefix + "👩🏽‍💻 cafe\u{301}  東京 and one more word"
        var field: DictationTargetCapabilityFake?
        var downs: [String] = []
        var ups: [String] = []
        let service = TextInsertionService(isAccessibilityTrusted: { true }, postEvent: { event in
            MainActor.assumeIsolated {
                var count = 0
                var units = [UniChar](repeating: 0, count: 128)
                event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &count, unicodeString: &units)
                let value = String(decoding: units.prefix(count), as: UTF16.self)
                if event.type == .keyDown { downs.append(value) } else { ups.append(value) }
                if scenario != "noRange" {
                    field?.selection = NSRange(location: 3 + downs.joined().utf16.count, length: 0)
                }
                if scenario == "moved" { field?.fieldID = UUID() }
            }
        })
        let fixture = DictationCoordinatorFixture(
            target: target, transcript: words,
            targetAssessment: .editable(scenario == "searchBox" ? .selectedTextSettable : .nativeTextArea),
            insertionOverride: service
        )
        field = fixture.targetCapability
        if scenario != "noRange" { field?.selection = NSRange(location: 3, length: scenario == "selection" ? 1 : 0) }
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        #expect(!downs.isEmpty && downs == ups)
        if scenario == "pinned" || scenario == "moved" {
            #expect(downs.first?.utf16.count == prefix.utf16.count)
            #expect(downs.allSatisfy { $0.utf16.count <= 64 })
        } else {
            #expect(downs.allSatisfy { $0.utf16.count <= 16 })
        }
        if scenario == "moved" {
            #expect(downs.count == 1)
            #expect(fixture.feedback.completionCount == 0)
        } else {
            #expect(downs.joined().contains("👩🏽‍💻"))
            #expect(fixture.feedback.completionCount == 1)
        }
        #expect(fixture.pasteboard.changeCount == 0)
    }

    @Test
    func staleCursorReplyCannotReleaseTheNextBatch() async {
        let prefix = String(repeating: "a", count: 16)
        let poster = DictationRecordingPoster()
        let service = TextInsertionService(isAccessibilityTrusted: { true }, unicodePosterFactory: { poster })
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: prefix + " private ending",
                                                   insertionOverride: service)
        let field = fixture.targetCapability
        field.selection = NSRange(location: 3, length: 0)
        poster.onPost = { [field] posted in
            field.selection = NSRange(location: 3 + posted.utf16.count, length: 0)
            if posted == prefix {
                field.onRangeRead = { [weak field] in
                    field?.onRangeRead = nil
                    field?.fieldID = UUID()
                }
            }
        }
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        #expect(poster.posted == prefix)
        #expect(fixture.feedback.completionCount == 0)
        #expect(fixture.pasteboard.changeCount == 0)
    }

    @Test(arguments: ["forward", "backward", "partial", "missing", "selection", "delayed", "stable"])
    func streamingDictationCannotFollowTheCursorWithinOneField(outcome: String) async {
        let prefix = "🚀" + String(repeating: "a", count: 15)
        let text = prefix + "private ending"
        let poster = DictationRecordingPoster()
        let service = TextInsertionService(isAccessibilityTrusted: { true }, unicodePosterFactory: { poster })
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: text, insertionOverride: service)
        let field = fixture.targetCapability
        field.selection = NSRange(location: 12, length: 4)
        poster.onPost = { [field] posted in
            let expected = NSRange(location: 12 + posted.utf16.count, length: 0)
            field.selection = expected
            guard posted == prefix else { return }
            switch outcome {
            case "forward": field.selection = NSRange(location: 90, length: 0)
            case "backward": field.selection = NSRange(location: 1, length: 0)
            case "partial": field.selection = NSRange(location: 18, length: 0)
            case "missing": field.selection = nil
            case "selection": field.selection = NSRange(location: expected.location, length: 3)
            case "delayed":
                field.selection = NSRange(location: 18, length: 0)
                field.onRangeRead = { [weak field] in
                    field?.onRangeRead = nil
                    field?.selection = expected
                }
            default: break
            }
        }
        var retained: String?
        fixture.coordinator.onTranscript = { text, _, _, _ in retained = text }
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        let stable = outcome == "stable" || outcome == "delayed"
        #expect(poster.posted.trimmingCharacters(in: .whitespaces) == (stable ? text : prefix))
        #expect(fixture.feedback.completionCount == (stable ? 1 : 0))
        #expect(retained == text)
        #expect(fixture.pasteboard.changeCount == 0)
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test
    func compactDeliveryWarningsDoNotEncourageBlindRetries() {
        #expect(HUDContentSizing.compactErrorText(for: CadenceError.insertionInterrupted.localizedDescription) == "Check editor")
        #expect(HUDContentSizing.compactErrorText(for: CadenceError.returnSkipped.localizedDescription) == "Return skipped")
        #expect(HUDContentSizing.compactErrorText(for: CadenceError.selectionMoved.localizedDescription) == "Not inserted")
        #expect(HUDContentSizing.compactErrorText(for: CadenceError.clipboardChanged.localizedDescription) == "Clipboard changed")
        #expect(HUDContentSizing.compactErrorText(for: CadenceError.partialDictation.localizedDescription) == "Audio interrupted")
        #expect(HUDVisualState.returnSent.accessibilityLabel.contains("Submission unconfirmed"))
    }

    @Test
    func firstSignalDrivesOneMeterUpdateAndKeepsSixQuietBuffers() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        await fixture.coordinator.startDictation()
        let receive = try #require(fixture.audio.handler)
        var levels = [Double]()
        fixture.coordinator.onHUDChange = { state in
            if case .recording = state.visualState { levels.append(state.level) }
        }
        let gate = SpeechOnsetGate()
        for index in 1...8 {
            gate.accept(.init(samples: [Float(index)], frameCount: 1, sampleRate: 16_000),
                        level: 0.001, emit: receive)
        }
        #expect(gate.firstAudioUptime != nil && gate.firstSignalUptime == nil)
        gate.accept(.init(samples: [9], frameCount: 1, sampleRate: 16_000), level: 0.65, emit: receive)
        fixture.audio.firstAudioUptime = gate.firstAudioUptime
        fixture.audio.firstSignalUptime = gate.firstSignalUptime
        let deadline = ContinuousClock.now + .seconds(2)
        while levels.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(levels == [0.65])
        #expect(fixture.engine.prepareCount == 1)
        #expect(gate.speechFrames == 7)
        await fixture.coordinator.finishDictation()
        #expect(fixture.engine.finishedSamples == [3, 4, 5, 6, 7, 8, 9])
        let report = fixture.coordinator.timingBuffer
        let started = try #require(report.timing(for: .captureStarted).p50Nanoseconds)
        let first = try #require(report.timing(for: .firstAudio).p50Nanoseconds)
        #expect(first >= started)
        #expect(report.timing(for: .signalToMeter).sampleCount == 1)
    }

    #if DEBUG
    @Test
    func recognitionTimingExistsOnlyInsideTheRightLocalEventCallback() throws {
        let binding = HotkeyBinding.defaultTapToStartStop
        let now = ProcessInfo.processInfo.systemUptime
        func replay(_ action: HotkeyAction, at timestamp: TimeInterval) throws -> [UInt64?] {
            let keys = HotkeyService(replaying: [
                HotkeyBinding(action: action, isEnabled: true, shortcut: binding.shortcut)
            ])
            var callbacks: [UInt64?] = []
            var aggregate: [UInt64] = []
            keys.onPress = { [weak keys] triggered in
                #expect(triggered == action)
                callbacks.append(keys?.currentRecognitionDelay)
            }
            keys.onRelease = keys.onPress
            keys.onRecognitionDelay = { [weak keys] _, elapsed in
                #expect(keys?.currentRecognitionDelay == nil)
                aggregate.append(elapsed)
            }
            func emit(_ type: NSEvent.EventType, _ code: UInt16, _ flags: NSEvent.ModifierFlags) throws {
                let event = try #require(NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: flags, timestamp: timestamp,
                    windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: code
                ))
                keys.replay(event)
                #expect(keys.currentRecognitionDelay == nil)
            }
            try emit(.flagsChanged, 59, .control)
            try emit(.keyDown, 49, .control)
            try emit(.keyUp, 49, .control)
            try emit(.flagsChanged, 59, [])
            #expect(keys.isIsolatedFromDesktop)
            #expect(aggregate == callbacks.compactMap { $0 })
            try #require(callbacks.count == 2)
            return callbacks
        }
        let timed = try replay(.tapToStartStop, at: now - 0.05)
        #expect(timed.allSatisfy { ($0 ?? 0) >= 49_000_000 })
        for stamp in [0, now + 120, now - 31] {
            let invalid = try replay(.tapToStartStop, at: stamp)
            #expect(invalid.allSatisfy { $0 == nil })
        }
        let compose = try replay(.scribe, at: now)
        #expect(compose.allSatisfy { $0 == nil })
    }
    #endif

    #if DEBUG
    @Test func realModifierServiceRecoversBothRoutesAfterAnInterruptedShortcut() async throws {
        // Exercise the production recognizer and coordinator together, with
        // local event objects, disposable settings and no real capture or paste.
        let keys = HotkeyService(replaying: [
            .init(action: .holdToTalk, isEnabled: true,
                  shortcut: .modifierOnly(modifiers: [.control, .option], sidedModifierKeyCodes: [59, 58])),
            .init(action: .scribe, isEnabled: true,
                  shortcut: .modifierOnly(modifiers: [.control, .shift], sidedModifierKeyCodes: [59, 56]))
        ])
        let fixture = DictationCoordinatorFixture(target: Self.capture(), shortcutSource: keys)
        fixture.simulateCursorProgress()
        var showedRecording = false
        var compose = [String]()
        fixture.coordinator.onHUDChange = { snapshot in
            if case .recording = snapshot.visualState { showedRecording = true }
        }
        fixture.coordinator.onScribeRequested = { compose.append("start") }
        fixture.coordinator.onScribeReleased = { compose.append("stop") }
        func send(_ code: UInt16, _ flags: NSEvent.ModifierFlags) throws {
            let event = try #require(CGEvent(source: nil))
            event.type = .flagsChanged
            event.flags = CGEventFlags(rawValue: UInt64(flags.rawValue))
            event.setIntegerValueField(.keyboardEventKeycode, value: Int64(code))
            keys.replayModifier(event)
        }
        for (code, other) in [(UInt16(58), NSEvent.ModifierFlags.option), (56, .shift)] {
            try send(59, .control)
            try send(code, [.control, other])
            try send(55, [.control, other, .command])
            try send(code, [.control, .command])
            try send(59, .command)
            // No all-up event arrives. A new physical hold must still work.
            try send(59, .control)
            try send(code, [.control, other])
            let startDeadline = ContinuousClock.now + .seconds(1)
            while (code == 58 ? !showedRecording : compose.isEmpty), ContinuousClock.now < startDeadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try send(code, .control)
            try send(59, [])
            let stopDeadline = ContinuousClock.now + .seconds(1)
            while (code == 58 ? fixture.audio.stopCount == 0 : compose.count < 2), ContinuousClock.now < stopDeadline {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        #expect(showedRecording)
        #expect(fixture.audio.startCount == 1 && fixture.audio.stopCount == 1)
        #expect(compose == ["start", "stop"])
        #expect(keys.isIsolatedFromDesktop)
    }
    #endif

    @Test
    func oneRecordingKeepsOnlyTheTwoShortcutEventsThatActuallyStartedAndStoppedIt() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        fixture.simulateCursorProgress()
        let keys = fixture.hotkey
        let report = fixture.coordinator.timingBuffer
        var promoted = false
        fixture.coordinator.onHUDChange = {
            if $0.visualState == .recording(triggerMode: .tapToStartStop, showsHint: false) {
                promoted = true
            }
        }
        keys.currentRecognitionDelay = 17_000_000
        keys.onPress?(.holdToTalk)
        keys.currentRecognitionDelay = nil
        for _ in 0..<1_000 where fixture.audio.startCount == 0 { await Task.yield() }
        try #require(fixture.audio.startCount == 1)
        keys.currentRecognitionDelay = 88_000_000
        keys.onPress?(.tapToStartStop) // Locks an existing hold. It did not start this take.
        keys.currentRecognitionDelay = nil
        for _ in 0..<1_000 where !promoted { await Task.yield() }
        try #require(promoted)
        keys.currentRecognitionDelay = 99_000_000
        keys.onRelease?(.holdToTalk) // No longer a stop.
        keys.currentRecognitionDelay = 7_000_000
        keys.onPress?(.tapToStartStop)
        keys.currentRecognitionDelay = nil
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while report.samples.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let sample = try #require(report.samples.first)
        let start = try #require(sample.startShortcut)
        let stop = try #require(sample.stopShortcut)
        let request = try #require(sample.recordingRequest)
        let cursor = try #require(sample.cursorObserved)
        #expect(start.recognition == 17_000_000 && stop.recognition == 7_000_000)
        #expect(request >= (sample.captureStarted ?? UInt64.max))
        #expect(report.timing(for: .shortcutToRecordingRequest).p50Nanoseconds == start.recognition + start.dispatch + request)
        #expect(report.timing(for: .shortcutStopToCursor).p50Nanoseconds == stop.recognition + stop.dispatch + cursor)
        #expect(report.shortcutPress.isEmpty && report.shortcutRelease.isEmpty)
        var fallback = sample
        fallback.outcome = .clipboard
        report.record(fallback)
        #expect(report.timing(for: .shortcutStopToCursor).sampleCount == 1)
        report.clear()
        #expect(report.timing(for: .shortcutToRecordingRequest).sampleCount == 0)
    }

    @Test
    func shortcutTimingCannotLeakFromAnUnrelatedActionOrInventACursor() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        let report = fixture.coordinator.timingBuffer
        report.recordShortcut(release: false, nanoseconds: 123)
        report.recordShortcut(release: true, nanoseconds: 321)
        fixture.hotkey.currentRecognitionDelay = 500
        fixture.hotkey.onRelease?(.holdToTalk)
        fixture.hotkey.currentRecognitionDelay = nil
        await Task.yield()
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        let sample = try #require(report.samples.first)
        #expect(sample.startShortcut == nil && sample.stopShortcut == nil)
        #expect(report.timing(for: .recordingRequest).sampleCount == 1)
        #expect(report.timing(for: .shortcutToRecordingRequest).sampleCount == 0)
        #expect(report.timing(for: .shortcutStopToCursor).sampleCount == 0)
        #expect(DictationStopTiming.Shortcut(recognition: UInt64.max, dispatch: 1).through(2) == nil)
    }

    @Test
    func dictationStopReportSeparatesCursorEvidenceFromOtherOutcomes() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Ready 🚀")
        fixture.audio.duration = 5
        let field = fixture.targetCapability
        field.selection = NSRange(location: 9, length: 0)
        fixture.insertion.afterInsert = { [weak fixture, field] in
            guard let text = fixture?.insertion.values.first else { return }
            field.selection = NSRange(location: 9 + text.utf16.count, length: 0)
        }
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        let report = fixture.coordinator.timingBuffer
        let sample = try #require(report.samples.first)
        #expect(sample.outcome == .cursorConfirmed && sample.readyShortRecording)
        let transcript = try #require(report.timing(for: .transcription).p50Nanoseconds)
        let preparation = try #require(report.timing(for: .preparation).p50Nanoseconds)
        let delivery = try #require(report.timing(for: .delivery).p50Nanoseconds)
        #expect(report.timing(for: .readyShortStopToCursor).p50Nanoseconds == transcript + preparation + delivery)
        for outcome in [DictationStopTiming.Outcome.unverified, .failed, .clipboard, .command, .cancelled] {
            var other = sample
            other.outcome = outcome
            report.record(other)
        }
        #expect(report.timing(for: .stopToCursor).sampleCount == 1)
        report.clear()
        #expect(report.samples.isEmpty)
    }

    @Test(arguments: ["partial", "unchanged", "missing", "otherField", "delayed", "complete"])
    func ordinaryInsertionChecksTheOriginalFieldBeforeClaimingSuccess(outcome: String) async {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Ready 🚀")
        let field = fixture.targetCapability
        field.selection = NSRange(location: 9, length: 5)
        var states: [HUDVisualState] = []
        var retained: [String] = []
        fixture.coordinator.onHUDChange = { states.append($0.visualState) }
        fixture.coordinator.onTranscript = { text, _, _, _ in retained.append(text) }
        fixture.insertion.afterInsert = { [weak fixture, field] in
            guard let text = fixture?.insertion.values.first else { return }
            let expected = NSRange(location: 9 + text.utf16.count, length: 0)
            switch outcome {
            case "partial": field.selection = NSRange(location: 11, length: 0)
            case "unchanged": break
            case "missing": field.selection = nil
            case "otherField":
                field.fieldID = UUID()
                field.selection = expected
            case "delayed":
                field.selection = NSRange(location: 11, length: 0)
                field.onRangeRead = { [weak field] in
                    field?.onRangeRead = nil
                    field?.selection = expected
                }
            default: field.selection = expected
            }
        }
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        let complete = outcome == "complete" || outcome == "delayed"
        #expect(states.contains(.success) == complete)
        #expect(fixture.feedback.completionCount == (complete ? 1 : 0))
        #expect(retained == ["Ready 🚀"])
        #expect(fixture.insertion.events.count == 1)
        #expect(fixture.pasteboard.changeCount == 0)
        #expect(fixture.arbiter.activeKind == nil)
        if !complete {
            #expect(states.contains(.error(message: CadenceError.insertionInterrupted.localizedDescription)))
        }
    }

    @Test
    func removingFillersCannotJoinNewTriggersAndProtectedRangesRemainExact() {
        let editor = VocabularyPostProcessor.proseEditor(configuration:
            .init(fillerWordPolicy: .remove, vocabularyText: "Updated: Atlas"))
        let text = ShortcutExpansionService.expand(
            "quick um note, then quick note and “Atlas quick note” plus Atlas.",
            bundleIdentifier: nil,
            shortcuts: [.init(trigger: "quick note", template: "Atlas")],
            protectedValues: ["Atlas quick note", "Atlas quick"],
            editProse: editor
        )
        #expect(text == "quick note, then Atlas and “Atlas quick note” plus Updated.")
    }

    @Test
    func spokenCorrectionsAreOptInAndCannotTriggerShortcuts() async throws {
        let spoken = "Meet Thursday, actually Friday."
        for enabled in [false, true] {
            let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: spoken)
            try fixture.personalization.save(.init(shortcuts: [
                .init(trigger: "Meet Friday", template: "Unexpected expansion")
            ], styleProfiles: []))
            var config = TranscriptionConfiguration()
            if enabled { config.resolveSpokenCorrections = true }
            _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
            var recognized: String?
            fixture.coordinator.onTranscript = { _, _, original, _ in recognized = original }
            await fixture.coordinator.startDictation()
            await fixture.coordinator.finishDictation()
            let inserted = try #require(fixture.insertion.values.first)
            #expect(inserted.trimmingCharacters(in: .whitespaces) == (enabled ? "Meet Friday." : spoken))
            #expect(recognized == spoken)
        }
    }

    @Test
    func mixedDictationRepairsOnlyUnprotectedSpeechAndKeepsContext() async throws {
        func dictate(_ speech: String) async throws -> String {
            let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: speech)
            try fixture.personalization.save(.init(shortcuts: [
                .init(trigger: "team note", template: "Tuesday, actually Wednesday"),
                .init(trigger: "Meet Friday", template: "Unexpected expansion")
            ], styleProfiles: []))
            _ = try await fixture.coordinator.updateTranscriptionConfiguration(
                .init(resolveSpokenCorrections: true, vocabularyText: "Neela: Nila"))
            await fixture.coordinator.startDictation()
            await fixture.coordinator.finishDictation()
            let inserted = try #require(fixture.insertion.values.first)
            return inserted.trimmingCharacters(in: .whitespaces)
        }

        let mixed = "Meet Thursday, actually Friday. Send Nila team note and “Monday, actually Tuesday” at 2 pm, sorry 3 pm."
        let delivered = try await dictate(mixed)
        #expect(delivered == "Meet Friday. Send Neela Tuesday, actually Wednesday and “Monday, actually Tuesday” at 3 pm.")
        let contrast = try await dictate("Compare team note with Thursday, actually Friday.")
        #expect(contrast == "Compare Tuesday, actually Wednesday with Thursday, actually Friday.")
        let split = "Meet Thursday “Nila” actually Friday."
        let intact = try await dictate(split)
        #expect(intact == split)
        #expect(ScribeSpokenCorrections(mixed, protectedValues: []) == nil)
    }

    @Test
    func dictionaryCannotManufactureAnotherShortcutOrEditItsTemplate() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(),
            transcript: "nova then quick note then nova")
        try fixture.personalization.save(.init(shortcuts: [
            .init(trigger: "quick note", template: "Atlas")
        ], styleProfiles: []))
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(
            .init(vocabularyText: "quick note: nova\nWrong: Atlas"))
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.values.first?.trimmingCharacters(in: .whitespaces) == "quick note then Atlas then quick note")
    }

    @Test
    func moveSavedSpellingPreservesAliasesAndIsolatesDestinations() throws {
        let original = "First\r\n  Neela: nee la,  nila\r\n\r\n[app=other] Nyla: nila\r\nLast"
        let rules = VocabularyScopeRule.rules(in: original)
        let rule = try #require(rules.first { $0.entry.canonical == "Neela" })
        let moved = try rule.moving(to: "editor", current: original)
        #expect(moved.utf8.elementsEqual("First\r\n  [app=editor] Neela: nee la,  nila\r\n\r\n[app=other] Nyla: nila\r\nLast".utf8))
        let config = TranscriptionConfiguration(vocabularyText: moved)
        #expect(VocabularyPostProcessor.apply(to: "nee la and nila", configuration: config,
                                               bundleIdentifier: "editor") == "Neela and Neela")
        #expect(VocabularyPostProcessor.apply(to: "nee la and nila", configuration: config) == "nee la and nila")
        #expect(VocabularyPostProcessor.apply(to: "nila", configuration: config, bundleIdentifier: "other") == "Nyla")
        #expect(!VocabularyEntry.promptHint(from: moved).contains("Neela"))
        #expect(throws: VocabularyEntry.AdditionError.self) { try rule.moving(to: "other", current: original) }
        #expect(throws: VocabularyScopeRule.EditError.self) { try rule.moving(to: "editor", current: original + "X") }
        let change = VocabularyChange(before: original, after: moved, applicationID: "editor", movedSpelling: rule.spelling)
        #expect(change.restoring(change.id, current: moved)?.utf8.elementsEqual(original.utf8) == true)
        let scoped = try #require(VocabularyScopeRule.rules(in: moved).first { $0.entry.applicationID == "editor" })
        #expect(try scoped.moving(to: nil, current: moved).utf8.elementsEqual(original.utf8))
    }

    @Test
    func undoScopedSpellingRestoresGlobalRuleAndRejectsStaleActions() throws {
        let original = "Zoe\u{308}\r\nNila: nee la\r\n"
        let app = "com.example.Editor"
        let updated = try VocabularyEntry.adding(spelling: "Neela", spoken: "nee la",
                                                 applicationID: app, to: original)
        let saved = VocabularyChange(before: original, after: updated, applicationID: app)
        #expect(saved.spelling == "Neela: nee la")
        #expect(saved.applicationID == app)
        func dictate(_ dictionary: String) -> String {
            VocabularyPostProcessor.apply(to: "Ask nee la", configuration: .init(vocabularyText: dictionary),
                                           bundleIdentifier: app)
        }
        #expect(dictate(updated) == "Ask Neela")
        let restored = try #require(saved.restoring(saved.id, current: updated))
        #expect(restored.utf8.elementsEqual(original.utf8))
        #expect(dictate(restored) == "Ask Nila")
        let newer = VocabularyChange(before: original, after: updated, applicationID: app)
        #expect(newer.restoring(saved.id, current: updated) == nil)
        #expect(saved.restoring(saved.id, current: updated.precomposedStringWithCanonicalMapping) == nil)
        #expect(saved.restoring(saved.id, current: updated + "\nOther") == nil)
    }

    @Test
    func historySpellingPreviewLeavesSavedWordsAndLiteralSpansAlone() throws {
        let original = "Um, Nila will ask Nina. Remind Nila. Keep “Nila” and https://example.test/Nila."
        let item = TranscriptHistoryItem(text: original)
        let archive = TranscriptHistoryArchive(items: [item])
        let result = try HistorySpellingPreview(item: item, spelling: "Neela", spoken: "Nila")
        var preview = try #require(result)
        #expect(preview.text == "Um, Neela will ask Nina. Remind Neela. Keep “Nila” and https://example.test/Nila.")
        #expect(preview.mentions.count == 2)
        let second = try #require(preview.mentions.last)
        #expect(preview.context(for: second).contains("Remind 〔Nila〕"))
        preview.selectAll(false)
        #expect(preview.selected.isEmpty && preview.text == original)
        preview.setIncluded(true, id: second.id)
        #expect(preview.text == "Um, Nila will ask Nina. Remind Neela. Keep “Nila” and https://example.test/Nila.")
        preview.selectAll(true)
        preview.setIncluded(false, id: second.id)
        #expect(preview.text == "Um, Neela will ask Nina. Remind Nila. Keep “Nila” and https://example.test/Nila.")
        #expect(archive.items.first?.text == original)
        let deleted = try #require(archive.removing(item))
        #expect(!deleted.containsCurrent(preview.item))
    }

    @Test
    func historySpellingKeepsTheActualSearchHitAndRespectsAppScope() throws {
        let item = TranscriptHistoryItem(text: "Please ask Níla to review this with Nina.")
        func candidate(_ query: String, in entry: TranscriptHistoryItem) -> String? {
            TranscriptHistorySearch(text: query, scope: .all, revision: UUID()).spellingCandidate(in: entry)
        }
        let heard = try #require(candidate("nila", in: item))
        #expect(heard == "Níla")
        #expect(candidate("nil", in: item) == nil)
        #expect(candidate("nila", in: .init(text: item.text, composeOriginalText: "Ask for a review.")) == nil)
        var settings = TranscriptionConfiguration()
        settings.vocabularyText = try VocabularyEntry.adding(
            spelling: "Neela", spoken: heard, applicationID: "synthetic.editor", to: ""
        )
        #expect(VocabularyPostProcessor.apply(to: item.text, configuration: settings,
                                              bundleIdentifier: "synthetic.editor") ==
                "Please ask Neela to review this with Nina.")
        #expect(VocabularyPostProcessor.apply(to: item.text, configuration: settings,
                                              bundleIdentifier: "synthetic.other") == item.text)
    }

    @Test
    func appVocabularyRejectsNearMatchesAndIncompleteScopes() {
        let config = TranscriptionConfiguration(vocabularyText: """
        [app=com.example.Editor] Orion: ory on
        [app=com.example.Editor] Orian: ory on
        [app=com.example.Editor] Vega: vay ga
        [app=com.example.Editor Broken: malformed
        [app com.example.Editor] Private: no equals
        [app=] Empty: missing
        [ app =com.example.Editor] Typo: invalid scope
        [app=com.example.Editor] : blank
        """)
        let spoken = "ory on, vay ga, malformed, missing, blank, invalid scope, no equals"
        for app in ["com.example.Editor.beta", "com.example.editor", "com.example", ""] {
            #expect(VocabularyPostProcessor.apply(to: spoken, configuration: config, bundleIdentifier: app) == spoken)
        }
        #expect(VocabularyPostProcessor.apply(to: spoken, configuration: config) == spoken)
        #expect(VocabularyPostProcessor.apply(to: spoken, configuration: config, bundleIdentifier: "com.example.Editor")
                == "ory on, Vega, malformed, missing, blank, invalid scope, no equals")
    }

    @Test
    func largeVocabularyPreservesLiteralAndMultilingualBoundaries() throws {
        let dictionary = (0..<500).map { "Project_\($0): label \($0)" }.joined(separator: "\n")
        let config = TranscriptionConfiguration(vocabularyText: dictionary + "\nMünchen: munich\nC++: sea plus plus\n$50: fifty bucks")
        let text = "Label 499, label 49! 🌗 munich, sea plus plus, fifty bucks. “label 49” /tmp/munich 東京munich"
        let start = ContinuousClock.now
        let result = VocabularyPostProcessor.apply(to: text, configuration: config)
        let cold = start.duration(to: .now)
        let prepared = try #require(VocabularyPostProcessor.proseEditor(configuration: config))
        let ready = ContinuousClock.now
        let repeated = SpokenLiteralSpans.transformProse(in: text, prepared)
        let warm = ready.duration(to: .now)
        print("Vocabulary 500 entries compile+apply=\(cold) prepared apply=\(warm)")
        #expect(repeated.utf8.elementsEqual(result.utf8))
        #expect(result == "Project_499, Project_49! 🌗 München, C++, $50. “label 49” /tmp/munich 東京munich")
    }

    @Test
    func vocabularyDoesNotCascadeOrGuessBetweenConflictingNames() {
        let config = TranscriptionConfiguration(vocabularyText: """
        Project Atlas: project at last
        Atlas Labs: atlas
        Maren: marrin
        Marin: marrin
        """)
        let result = VocabularyPostProcessor.apply(
            to: "Project at last, atlas, marrin, user_atlas and “atlas”.", configuration: config
        )
        #expect(result == "Project Atlas, Atlas Labs, marrin, user_atlas and “atlas”.")
    }

    @Test(arguments: [true, false])
    func appVocabularyAppliesOnlyToTheCapturedDestination(hasTarget: Bool) async throws {
        let fixture = DictationCoordinatorFixture(target: hasTarget ? Self.capture() : nil, transcript: "Use sea shell")
        let global = try VocabularyEntry.adding(spelling: "seashell", spoken: "sea shell",
                                                applicationID: nil, to: "")
        let scoped = try VocabularyEntry.adding(spelling: "CShell", spoken: "sea shell",
                                                applicationID: "com.openai.codex", to: global)
        let dictionary = try VocabularyEntry.adding(spelling: "OtherShell", spoken: "sea shell",
                                                    applicationID: "com.other.editor", to: scoped)
        #expect(dictionary == "seashell: sea shell\n[app=com.openai.codex] CShell: sea shell\n[app=com.other.editor] OtherShell: sea shell")
        #expect(throws: VocabularyEntry.AdditionError.self) {
            try VocabularyEntry.adding(spelling: "Conflict", spoken: "Sea Shell",
                                       applicationID: "com.openai.codex", to: dictionary)
        }
        #expect(throws: VocabularyEntry.AdditionError.self) {
            try VocabularyEntry.adding(spelling: "CShell", spoken: "sea shell\nGlobal: accidental",
                                       applicationID: "com.openai.codex", to: dictionary)
        }
        let config = TranscriptionConfiguration(vocabularyText: dictionary)
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(
            .init(vocabularyText: "Superseded: sea shell"))
        await fixture.coordinator.startDictation()
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        await fixture.coordinator.finishDictation()
        let text = hasTarget ? fixture.insertion.values.first : fixture.pasteboard.value
        #expect(text?.trimmingCharacters(in: .whitespaces) == (hasTarget ? "Use CShell" : "Use seashell"))
        #expect(VocabularyEntry.promptHint(from: config.vocabularyText) == "seashell, sea shell")
    }

    @Test(arguments: [true, false])
    func builtInSpellingsApplyToTheEditorWhilePreservingTheOriginal(enabled: Bool) async throws {
        let words = "Ask codecs to check the git hub repository."
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: words)
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(.init(currentVocabularyEnabled: enabled))
        var originals: [String?] = []
        fixture.coordinator.onTranscript = { _, _, original, _ in originals.append(original) }
        fixture.simulateCursorProgress()
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        let written = fixture.insertion.values.first?.trimmingCharacters(in: .whitespaces)
        #expect(written == (enabled ? "Ask Codex to check the GitHub repository." : words))
        #expect(originals == [words])
        #expect(fixture.pasteboard.changeCount == 0)
    }

    @Test(arguments: [false, true])
    func originalWordsSurviveExpansionAndFailedDelivery(targetChanges: Bool) async throws {
        let spoken = "Quick note, send now!"
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: spoken)
        try fixture.personalization.save(.init(shortcuts: [
            .init(trigger: "Quick note", template: "Ready for review")
        ], styleProfiles: []))
        var config = TranscriptionConfiguration()
        config.pressEnterCommandEnabled = true
        config.pressEnterCommandPhrase = "send now"
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        var results: [(String, String?)] = []
        fixture.coordinator.onTranscript = { text, _, original, _ in results.append((text, original)) }
        fixture.simulateCursorProgress()
        await fixture.coordinator.startDictation()
        if targetChanges { fixture.authority.verifyError = .targetChanged }
        await fixture.coordinator.finishDictation()
        #expect(results.count == 1)
        let result = try #require(results.first)
        #expect(result.0 == "Ready for review")
        #expect(result.1 == spoken)
        let item = TranscriptHistoryItem(text: result.0)
        let now = ContinuousClock.now
        let recovery = try #require(DictationOriginal(recognized: result.1, item: item, now: now))
        #expect(recovery.read(for: item.id, now: now + .seconds(119)) == spoken)
        #expect(recovery.read(for: item.id, now: now + .seconds(120)) == nil)
        #expect(recovery.read(for: UUID(), now: now) == nil)
        let encoded = try JSONEncoder().encode([item])
        #expect(!String(decoding: encoded, as: UTF8.self).contains(spoken))
        let exported = TranscriptHistoryMarkdownFormatter.markdown(for: [item])
        #expect(!exported.contains(spoken))
        #expect(exported.contains(result.0))
        #expect(fixture.pasteboard.changeCount == 0)
        if targetChanges {
            #expect(fixture.insertion.events.isEmpty)
        } else {
            #expect(fixture.insertion.events == [.insert(result.0), .pressReturn])
        }
    }

    @Test
    func selectiveDictationRecoveryKeepsOtherChangesAndExpiresWithOriginal() throws {
        let item = TranscriptHistoryItem(text: "Send Atlas to Maya on Friday.")
        let now = ContinuousClock.now
        var original = try #require(DictationOriginal(
            recognized: "Send quick note to Maia on Friday, press enter.", item: item, now: now
        ))
        #expect(original.comparison(for: item, now: now) == nil)
        original.prepareComparison(for: item, now: now)
        let diff = try #require(original.comparison(for: item, now: now))
        let spelling = try #require(diff.changes.first { $0.earlier == "Maia" })
        let choice: Set<Int> = [spelling.id]
        #expect(original.restoredText(for: item, selection: choice, now: now) == "Send Atlas to Maia on Friday.")
        #expect(item.text == "Send Atlas to Maya on Friday.")
        let replaced = TranscriptHistoryItem(id: item.id, text: "Different entry")
        #expect(original.restoredText(for: replaced, selection: choice, now: now) == nil)
        #expect(original.restoredText(for: item, selection: choice, now: now + .seconds(120)) == nil)
        #expect(original.restoredText(for: item, selection: [999], now: now) == nil)
    }

    @Test
    func originalWordsExcludeComposeEmptyAndUnchangedResults() {
        let item = TranscriptHistoryItem(text: "Ready")
        #expect(DictationOriginal(recognized: "  Ready  ", item: item) == nil)
        #expect(DictationOriginal(recognized: nil, item: item) == nil)
        #expect(DictationOriginal(recognized: "  ", item: item) == nil)
        let compose = TranscriptHistoryItem(text: "Ready", composeOriginalText: "Try this")
        #expect(DictationOriginal(recognized: "Try this", item: compose) == nil)
    }

    @Test(arguments: [false, true], DictationTriggerMode.allCases)
    func nextKeyDuringStartupHonorsTogglePreference(enabled: Bool, mode: DictationTriggerMode) async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        var configuration = TranscriptionConfiguration()
        configuration.tapStopsOnNextKeyPress = enabled
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(configuration)
        fixture.engine.suspendStart = true
        var pending: [String?] = []
        fixture.coordinator.onStartupChange = { pending.append($0) }
        let start = Task { await fixture.coordinator.startDictation(triggerMode: mode) }
        let deadline = ContinuousClock.now + .seconds(2)
        while fixture.engine.startContinuation == nil && ContinuousClock.now < deadline { await Task.yield() }
        let continuation = try #require(fixture.engine.startContinuation)
        let id = fixture.coordinator.cancellableSessionID
        fixture.hotkey.onAnyKeyPress?()
        let shouldStop = enabled && mode == .tapToStartStop
        #expect((fixture.coordinator.cancellableSessionID == nil) == shouldStop)
        continuation.resume()
        await start.value
        #expect(id != nil)
        #expect(pending == [id, nil])
        #expect(fixture.audio.startCount == (shouldStop ? 0 : 1))
        #expect(fixture.engine.cancelCount == (shouldStop ? 1 : 0))
        if !shouldStop {
            #expect(fixture.coordinator.cancellableSessionID == id)
            await fixture.coordinator.finishDictation()
        }
        #expect(fixture.insertion.values.count == (shouldStop ? 0 : 1))
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test(arguments: [false, true])
    func cancelDuringTargetLookupSuppressesLateFailureAndAllowsRetry(useMenu: Bool) async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        var errors: [String] = []
        fixture.coordinator.onError = { errors.append($0) }
        var configuration = TranscriptionConfiguration()
        configuration.tapStopsOnNextKeyPress = true
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(configuration)
        fixture.authority.suspendThenThrow = true
        let start = Task { await fixture.coordinator.startDictation() }
        await fixture.authority.waitUntilCaptureSuspends()
        let id = try #require(fixture.coordinator.cancellableSessionID)
        if useMenu {
            fixture.coordinator.cancelDictation(sessionID: id)
        } else {
            fixture.hotkey.onAnyKeyPress?()
        }
        #expect(fixture.coordinator.cancellableSessionID == nil)
        fixture.authority.releaseCapture()
        await start.value
        #expect(errors.isEmpty)
        #expect(fixture.engine.startCount == 0)
        #expect(fixture.audio.startCount == 0)
        #expect(fixture.arbiter.activeKind == nil)
        fixture.authority.suspendThenThrow = false
        await fixture.coordinator.startDictation()
        fixture.coordinator.cancelDictation(sessionID: id)
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.values.count == 1)
    }

    @Test(arguments: DictationTriggerMode.allCases)
    func cancelRecordingStopsOnceAndDiscardsAudio(mode: DictationTriggerMode) async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        await fixture.coordinator.startDictation(triggerMode: mode)
        fixture.audio.emit(0.3)
        let id = try #require(fixture.coordinator.cancellableSessionID)
        let cleanup = try #require(fixture.coordinator.cancelDictation(sessionID: id))
        #expect(fixture.coordinator.cancelDictation(sessionID: id) == nil)
        await fixture.coordinator.finishDictation()
        await cleanup.value
        #expect(fixture.audio.stopCount == 1)
        #expect(fixture.engine.cancelCount == 1)
        #expect(fixture.arbiter.activeKind == nil)
        #expect(fixture.insertion.events.isEmpty)
        #expect(fixture.pasteboard.changeCount == 0)
    }

    @Test(arguments: ["decode", "error", "verify", "clipboard"])
    func cancellationRejectsLateCompletionDuringNextRecording(stage: String) async throws {
        let fixture = DictationCoordinatorFixture(target: stage == "clipboard" ? nil : Self.capture())
        let coordinator = fixture.coordinator
        var history: [String] = []
        coordinator.onTranscript = { text, _, _, _ in history.append(text) }
        await coordinator.startDictation()
        let id = try #require(coordinator.cancellableSessionID)
        fixture.engine.suspendFinish = stage != "verify"
        fixture.engine.failure = stage == "error" ? .noTranscript : nil
        fixture.authority.suspendVerify = stage == "verify"
        let finish = Task { await coordinator.finishDictation() }
        let deadline = ContinuousClock.now + .seconds(2)
        while fixture.engine.finishContinuation == nil && fixture.authority.verifyContinuation == nil
                && ContinuousClock.now < deadline { await Task.yield() }
        let suspended = try #require(fixture.engine.finishContinuation ?? fixture.authority.verifyContinuation)
        let cleanup = try #require(coordinator.cancelDictation(sessionID: id))
        await cleanup.value
        #expect(fixture.audio.stopCount == 1)
        #expect(fixture.arbiter.activeKind == nil)
        fixture.engine.suspendFinish = false
        fixture.engine.failure = nil
        fixture.engine.transcript = "New recording"
        fixture.authority.suspendVerify = false
        await coordinator.startDictation()
        suspended.resume()
        await finish.value
        #expect(coordinator.cancelDictation(sessionID: id) == nil)
        #expect(coordinator.cancellableSessionID != nil)
        #expect(history.isEmpty)
        #expect(fixture.insertion.events.isEmpty)
        #expect(fixture.pasteboard.changeCount == 0)
        #expect(fixture.feedback.completionCount == 0)
        await coordinator.finishDictation()
        #expect(history == ["New recording"])
        if stage == "clipboard" {
            #expect(fixture.pasteboard.value == "New recording ")
        } else {
            #expect(fixture.insertion.values == ["New recording "])
        }
    }

    @Test(arguments: [false, true])
    func delayedCaretMustStillMatchAfterFinalTargetVerification(moveAgain: Bool) async throws {
        let payload = "Ready 👩🏽‍💻"
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: payload + " press enter")
        var config = TranscriptionConfiguration()
        config.pressEnterCommandEnabled = true
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        let field = fixture.targetCapability
        field.selection = NSRange(location: 12, length: 7)
        fixture.insertion.afterInsert = { [field] in
            field.selection = NSRange(location: 13, length: 0)
            field.onRangeRead = { [weak field] in
                field?.onRangeRead = nil
                field?.selection = NSRange(location: 12 + payload.utf16.count, length: 0)
            }
        }
        fixture.authority.onVerify = { count in
            if moveAgain && count == 2 { field.selection = NSRange(location: 1, length: 0) }
        }
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        #expect(fixture.authority.verifyCount == 2)
        if moveAgain {
            #expect(fixture.insertion.events == [.insert(payload)])
            #expect(fixture.feedback.completionCount == 0)
        } else {
            #expect(fixture.insertion.events == [.insert(payload), .pressReturn])
            #expect(fixture.feedback.completionCount == 1)
        }
    }

    @Test(arguments: ["returns", "movesAgain", "newSelection", "hadSelection", "otherField",
                      "missing", "returnCommand", "clipboardBackup"])
    func transientCaretNeedsTwoStableOriginalReadingsBeforeAnyWrite(_ situation: String) async throws {
        let command = situation == "returnCommand"
        let fixture = DictationCoordinatorFixture(
            target: Self.capture(), transcript: command ? "Ready press enter" : "Ready",
            targetAssessment: situation == "clipboardBackup" ? .unknown(.roleUnavailable) : .editable(.standardTextRole)
        )
        if command {
            var config = TranscriptionConfiguration()
            config.pressEnterCommandEnabled = true
            _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        }
        let field = fixture.targetCapability
        let original = NSRange(location: 7, length: situation == "hadSelection" ? 2 : 0)
        field.selection = original
        var notices: [DictationDeliveryNotice] = []
        fixture.coordinator.onDeliveryNotice = { _, notice, _ in notices.append(notice) }
        await fixture.coordinator.startDictation()
        field.selection = NSRange(location: 15, length: situation == "newSelection" ? 3 : 0)
        var reads = 0
        field.onRangeRead = { [weak field] in
            reads += 1
            if reads == 1 { field?.selection = original }
            if reads == 2 {
                if situation == "movesAgain" { field?.selection = NSRange(location: 19, length: 0) }
                if situation == "otherField" { field?.fieldID = UUID() }
                if situation == "missing" { field?.selection = nil }
            }
        }
        var readsAtInsertion: Int?
        fixture.insertion.afterInsert = { [weak fixture] in
            readsAtInsertion = reads
            guard let text = fixture?.insertion.values.last else { return }
            field.onRangeRead = nil
            field.selection = NSRange(location: original.location + text.utf16.count, length: 0)
        }
        await fixture.coordinator.finishDictation()
        #expect(fixture.pasteboard.changeCount == 0)
        if situation == "returns" {
            #expect(readsAtInsertion == 3)
            #expect(fixture.insertion.values.count == 1)
            #expect(notices == [.cursorAdvanced])
        } else {
            #expect(fixture.insertion.events.isEmpty)
            #expect(notices == [.notInserted])
            if ["newSelection", "hadSelection", "returnCommand", "clipboardBackup"].contains(situation) {
                #expect(reads == 1)
            }
        }
    }

    @Test(arguments: ["restored", "changedAgain", "clipboardChanged", "otherField"])
    func genericEditorMustRestoreTheSameCursorBeforeClipboardBackup(_ scenario: String) async {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), targetAssessment: .unknown(.unrecognizedRole))
        let field = fixture.targetCapability
        let original = NSRange(location: 7, length: 0)
        field.selection = original
        await fixture.coordinator.startDictation()
        field.selection = NSRange(location: 15, length: 0)
        var reads = 0
        field.onRangeRead = { [weak field, weak fixture] in
            reads += 1
            if reads <= 3 { #expect(fixture?.insertion.events.isEmpty == true) }
            if reads == 1 { field?.selection = original }
            if reads == 2 {
                switch scenario {
                case "changedAgain": field?.selection = NSRange(location: 20, length: 0)
                case "clipboardChanged": fixture?.pasteboard.externalCopy("Newer copy")
                case "otherField": field?.fieldID = UUID()
                default: break
                }
            }
        }
        fixture.insertion.afterInsert = { [weak fixture] in
            guard let text = fixture?.insertion.values.last else { return }
            field.onRangeRead = nil
            field.selection = NSRange(location: original.location + text.utf16.count, length: 0)
        }
        await fixture.coordinator.finishDictation()
        if scenario == "restored" {
            #expect(reads >= 3)
            #expect(fixture.insertion.events.count == 1)
            #expect(fixture.pasteboard.value == fixture.insertion.values.first)
            #expect(fixture.coordinator.timingBuffer.samples.last?.outcome == .cursorConfirmed)
        } else {
            #expect(fixture.insertion.events.isEmpty)
            #expect(fixture.pasteboard.value == (scenario == "clipboardChanged" ? "Newer copy" : nil))
        }
    }

    /// Exercise the real Unicode batcher without posting to the system.
    /// Only the private, windowless text view receives the synthetic payload.
    @Test(arguments: ["automatic", "explicit", "partial"])
    func recoveredDictationReachesANativeEditorOnce(_ mode: String) async throws {
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 80))
        let prefix = "Before "
        let words = "Meet Zoë at the café 👩🏽‍💻 on Friday"
        let suffix = "after"
        editor.string = prefix + suffix
        editor.setSelectedRange(NSRange(location: mode == "explicit" ? 0 : prefix.utf16.count, length: 0))
        var field: DictationTargetCapabilityFake?
        var posted = [String]()
        var released = [String]()
        let service = TextInsertionService(isAccessibilityTrusted: { true }, postEvent: { event in
            MainActor.assumeIsolated {
                var length = 0
                var buffer = [UniChar](repeating: 0, count: 128)
                event.keyboardGetUnicodeString(maxStringLength: buffer.count, actualStringLength: &length, unicodeString: &buffer)
                let chunk = String(decoding: buffer.prefix(length), as: UTF16.self)
                if event.type == .keyDown {
                    posted.append(chunk)
                    editor.insertText(chunk, replacementRange: editor.selectedRange())
                    field?.selection = mode == "partial" ? nil : editor.selectedRange()
                } else { released.append(chunk) }
            }
        })
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: words,
            targetAssessment: .editable(.selectedTextSettable), insertionOverride: service)
        var config = TranscriptionConfiguration()
        config.appAwarePolishingEnabled = false
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        field = fixture.targetCapability
        field?.selection = editor.selectedRange()
        var offers = 0
        var notices = [DictationDeliveryNotice]()
        fixture.coordinator.onDeliveryNotice = { _, notice, _ in notices.append(notice) }
        fixture.coordinator.destinations.onChange = { [weak fixture] prompt in
            guard let prompt, let fixture else { return }
            offers += 1
            #expect(posted.isEmpty && editor.string == prefix + suffix)
            editor.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
            field?.selection = editor.selectedRange()
            fixture.coordinator.destinations.respond(offers == 1 ? .current : .dismiss, to: prompt.id)
        }
        await fixture.coordinator.startDictation()
        if mode == "explicit" { field?.selection = nil }
        else { field?.cursorTimeouts = 1 }
        await fixture.coordinator.finishDictation()
        #expect(editor.window == nil && fixture.pasteboard.changeCount == 0)
        #expect(offers == (mode == "explicit" ? 1 : 0))
        #expect(!posted.isEmpty && posted == released)
        #expect(editor.string.utf8.elementsEqual((prefix + posted.joined() + suffix).utf8))
        if mode == "partial" {
            #expect(posted.count == 1 && (words + " ").hasPrefix(posted.joined()))
            #expect(notices.last == .checkEditor)
        } else {
            #expect(posted.count > 1 && posted.joined().utf8.elementsEqual((words + " ").utf8))
            #expect(editor.selectedRange() == NSRange(location: (prefix + words + " ").utf16.count, length: 0))
            #expect(notices.last == .cursorAdvanced)
        }
    }

    @Test(arguments: ["missing", "invalid", "moved"])
    func selectionFailureReportsOnlyWhatTheEditorActuallyConfirmed(_ condition: String) async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        fixture.targetCapability.selection = NSRange(location: 9, length: 0)
        var states: [HUDVisualState] = []
        fixture.coordinator.onHUDChange = { states.append($0.visualState) }
        await fixture.coordinator.startDictation()
        switch condition {
        case "missing": fixture.targetCapability.selection = nil
        case "invalid": fixture.targetCapability.selection = NSRange(location: NSNotFound, length: 0)
        default: fixture.targetCapability.selection = NSRange(location: 14, length: 0)
        }
        await fixture.coordinator.finishDictation()
        let reason: CadenceError = condition == "moved" ? .selectionMoved : .fieldVerificationFailed
        #expect(states.contains(.error(message: reason.localizedDescription)))
        #expect(fixture.insertion.events.isEmpty)
        #expect(fixture.pasteboard.changeCount == 0)
    }

    @Test
    func rangeIsCapturedBeforeModelStartupAndResetOnNextRecording() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        fixture.targetCapability.selection = NSRange(location: 0, length: 6)
        fixture.engine.suspendStart = true
        let start = Task { await fixture.coordinator.startDictation() }
        while fixture.engine.startContinuation == nil { await Task.yield() }
        fixture.targetCapability.selection = NSRange(location: 0, length: 0)
        fixture.engine.startContinuation?.resume()
        await start.value
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.events.isEmpty)
        fixture.engine.suspendStart = false
        fixture.targetCapability.selection = NSRange(location: 9, length: 2)
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.values.count == 1)
    }

    @Test
    func rangeValidationRejectsInvalidOffsetsAndReturnOverSelectedText() async throws {
        #expect(DictationSelectionPin { NSRange(location: NSNotFound, length: 0) } == nil)
        #expect(DictationSelectionPin { NSRange(location: 1, length: Int.max) } == nil)
        let pin = try #require(DictationSelectionPin { NSRange(location: 9, length: 2) })
        #expect(!pin.matchesInsertion(of: ""))
        #expect(!(await pin.awaitInsertion(of: "", fieldIsCurrent: { true })))
        let nearLimit = try #require(DictationSelectionPin { NSRange(location: Int.max - 1, length: 0) })
        #expect(!nearLimit.matchesInsertion(of: "🚀"))
    }

    @Test(arguments: [NSRange(location: 3, length: 0), NSRange(location: 7, length: 9), nil] as [NSRange?])
    func movedSelectionCannotReceivePendingSpeech(_ current: NSRange?) async {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), targetAssessment: .unknown(.roleUnavailable))
        fixture.targetCapability.selection = NSRange(location: 7, length: 0)
        var retained: String?
        fixture.coordinator.onTranscript = { text, _, _, _ in retained = text }
        await fixture.coordinator.startDictation()
        fixture.targetCapability.selection = current
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.events.isEmpty)
        #expect(fixture.pasteboard.changeCount == 0)
        #expect(fixture.feedback.completionCount == 0)
        #expect(retained == "Keep this transcript")
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test
    func partialInsertionInSameFieldCannotTriggerSpokenReturn() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Approved press enter")
        var config = TranscriptionConfiguration()
        config.pressEnterCommandEnabled = true
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        fixture.targetCapability.selection = NSRange(location: 8, length: 4)
        fixture.insertion.afterInsert = { [weak fixture] in
            fixture?.targetCapability.selection = NSRange(location: 10, length: 0)
        }
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.events == [.insert("Approved")])
        #expect(fixture.feedback.completionCount == 0)
    }

    @Test
    func writingPolishPreservesBytesAndSentenceThreshold() {
        let mail = DictationTargetApplication(bundleIdentifier: "com.apple.mail", displayName: "Mail")
        func insertion(_ text: String) -> String {
            AppAwareTextPolisher.apply(to: text, configuration: .init(), targetApplication: mail).insertionText
        }

        #expect(insertion("Ask Zoë tomorrow") == "Ask Zoë tomorrow ")
        #expect(insertion("Ask Zoe\u{308} again tomorrow").utf8.elementsEqual("Ask Zoe\u{308} again tomorrow. ".utf8))
        #expect(insertion("  Keep\t“a  b”  here  ") == "Keep “a  b” here. ")
    }

    @Test
    func quotedVocabularyAndFillerWordsStayByteExact() {
        let settings = TranscriptionConfiguration(fillerWordPolicy: .remove, vocabularyText: "A$1: alpha")
        let spoken = "Um, alpha said “um,  alpha” and \u{60}alpha  beta\u{60} then alpha."
        let cleaned = VocabularyPostProcessor.apply(to: spoken, configuration: settings)
        #expect(cleaned == "A$1 said “um,  alpha” and \u{60}alpha  beta\u{60} then A$1.")
        #expect(AppAwareTextPolisher.apply(to: cleaned, configuration: settings,
                                           targetApplication: nil).text == cleaned)
        #expect(VocabularyPostProcessor.apply(to: "Um, I mean, this is a test.", configuration: settings)
                == "this is a test.")
        #expect(VocabularyPostProcessor.apply(to: "Do you know who I mean?", configuration: settings)
                == "Do you know who I mean?")
        let repaired = VocabularyPostProcessor.apply(to: "Meet Tuesday, I mean, Friday.", configuration: settings)
        #expect(repaired.contains("I mean"))
        #expect(ScribeSpokenCorrections(repaired, protectedValues: []) != nil)
    }

    @Test
    func quoteBoundariesAndProtectedTokensAreOccurrenceSpecific() {
        let entries = [PersonalShortcut(trigger: "brb", template: "expanded")]
        for example in ["“brb”", "‘brb’", "«brb»", "'brb'", "brb@example.net", "--brb",
                        "src/brb.swift", "/tmp/brb", "brb.io", "literal brb end literal",
                        "\u{60}\u{60}\u{60}sh\necho brb\n\u{60}\u{60}\u{60}", "👋 \"brb\""] {
            let text = "I’m ready, " + example + " and brb."
            #expect(ShortcutExpansionService.expand(text, bundleIdentifier: nil, shortcuts: entries) ==
                    "I’m ready, " + example + " and expanded.")
        }
        for text in ["Never expand brb.", "The shortcut is brb.", "Type the phrase brb.",
                     "Write the exact words brb.", "He said “please brb", "She said \"brb"] {
            #expect(ShortcutExpansionService.expand(text, bundleIdentifier: nil, shortcuts: entries) == text)
        }
        let command = "She said “press enter”. Press enter."
        #expect(DictationCommandInterpreter.interpret(command, pressEnterEnabled: true) ==
                .init(text: "She said “press enter”.", shouldPressReturn: true))
        #expect(!DictationCommandInterpreter.interpret("Quote please send now",
                    pressEnterEnabled: true, commandPhrase: "send now").shouldPressReturn)
    }

    @Test
    func literalDictationCannotExecuteEvenACustomReturnPhraseOrExpandItsShortcut() async throws {
        let speech = "Write the words delete this paragraph"
        let phrase = "delete this paragraph"
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: speech)
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(.init(
            appAwarePolishingEnabled: false, pressEnterCommandEnabled: true,
            pressEnterCommandPhrase: phrase, vocabularyText: "Press enter: delete this paragraph"
        ))
        try fixture.personalization.save(.init(shortcuts: [
            .init(trigger: phrase, template: "Unrequested content")
        ], styleProfiles: []))
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.events == [.insert(speech + " ")])
        #expect(fixture.pasteboard.changeCount == 0)
    }

    @Test
    func literalInstructionsCannotTriggerReturnOrExposeShortcutContents() async throws {
        let spoken = "Write the words quick note then press enter"
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: spoken)
        var config = TranscriptionConfiguration()
        config.pressEnterCommandEnabled = true
        config.appAwarePolishingEnabled = false
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        try fixture.personalization.save(.init(shortcuts: [
            .init(trigger: "quick note", template: "Private expansion")
        ], styleProfiles: []))
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.events == [.insert(spoken + " ")])
        #expect(fixture.pasteboard.changeCount == 0)
    }

    @Test
    func shortcutReferencesAndTechnicalTextPreserveOnlyTheProtectedOccurrences() {
        let shortcuts = [PersonalShortcut(trigger: "brb", template: "be right back")]
        let text = "brb, “brb” and \u{60}brb\u{60}. Email brb@example.com or see https://example.com/brb. Then brb."
        #expect(ShortcutExpansionService.expand(text, bundleIdentifier: nil, shortcuts: shortcuts) ==
                "be right back, “brb” and \u{60}brb\u{60}. Email brb@example.com or see https://example.com/brb. Then be right back.")
    }

    @Test(arguments: [true, false])
    func interruptedSpeechIsRecoveredWithoutTypingOrReturn(releaseImmediately: Bool) async throws {
        let words = "Review this press enter"
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: words)
        var config = TranscriptionConfiguration()
        config.pressEnterCommandEnabled = true
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        var recovered: [String] = []
        var warning: String?
        var notices: [DictationDeliveryNotice] = []
        fixture.coordinator.onTranscript = { text, _, _, notice in
            recovered.append(text)
            if let notice { notices.append(notice) }
        }
        fixture.coordinator.onError = { warning = $0 }
        fixture.coordinator.onDeliveryNotice = { _, notice, _ in notices.append(notice) }
        await fixture.coordinator.startDictation()
        let interrupt = try #require(fixture.audio.interrupt)
        fixture.audio.emit(7)
        fixture.audio.emit(9)
        interrupt()
        interrupt()
        if releaseImmediately { await fixture.coordinator.finishDictation() }
        let deadline = ContinuousClock.now + .seconds(2)
        while warning == nil, ContinuousClock.now < deadline { await Task.yield() }
        #expect(notices == [.interrupted])
        #expect(warning == CadenceError.partialDictation.localizedDescription)
        #expect(fixture.audio.stopCount == 1)
        #expect(fixture.engine.finishedSamples == [7, 9])
        #expect(recovered == [words])
        #expect(fixture.insertion.events.isEmpty)
        #expect(fixture.pasteboard.changeCount == 0)
        #expect(fixture.arbiter.activeKind == nil)

        fixture.engine.transcript = "Fresh start"
        await fixture.coordinator.startDictation()
        interrupt()
        await Task.yield()
        fixture.audio.emit(11)
        await fixture.coordinator.finishDictation()
        #expect(fixture.engine.finishedSamples == [11])
        #expect(fixture.insertion.values.count == 1)
    }

    @Test
    func longDictationStopsAfterTheFieldChangesAndKeepsAllWordsForRecovery() async throws {
        let text = String(repeating: "review ", count: 20) + "confidential ending"
        let poster = DictationRecordingPoster()
        let service = TextInsertionService(isAccessibilityTrusted: { true }, unicodePosterFactory: { poster })
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: text,
                                                   insertionOverride: service)
        fixture.targetCapability.fieldStillCurrent = { poster.posted.count < 16 }
        var message: String?
        var transcript: String?
        fixture.coordinator.onError = { message = $0 }
        var retention = TranscriptHistoryRetention(enabled: false)
        let now = ContinuousClock.now
        var session: String?
        fixture.coordinator.onTranscript = { text, id, _, _ in
            transcript = text
            session = id
            _ = retention.route(text, permit: nil, dictationSession: id, now: now)
        }
        var archive = TranscriptHistoryArchive(items: [TranscriptHistoryItem(text: text)])
        fixture.coordinator.onDeliveryNotice = { id, notice, offset in
            _ = retention.annotateTemporary(session: id, notice: notice, stoppedAfterUTF16: offset, now: now + .seconds(1))
            archive.annotate(at: 0, notice: notice, stoppedAfterUTF16: offset)
        }
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        #expect(poster.posted == String(text.prefix(16)))
        #expect(transcript == text)
        let entry = try #require(retention.temporary)
        let originalSession = try #require(session)
        #expect(entry.notice == .checkEditor)
        let unsent = try #require(retention.unsentText(for: entry.id, now: now + .seconds(1)))
        #expect(unsent.precedingContext == poster.posted)
        #expect((poster.posted + unsent.remainder).utf8.elementsEqual(text.utf8))
        let data = try #require(archive.data)
        let reopened = TranscriptHistoryArchive(data: data)
        #expect(reopened.items.first?.unsentText == unsent)
        #expect(retention.unsentText(for: entry.id, now: now + .seconds(120)) == nil)
        #expect(DictationUnsentText(text: "A👩🏽‍💻B", postedUTF16: 3) == nil)
        #expect(DictationUnsentText(text: "A🦊 B", postedUTF16: 3)?.remainder == " B")
        #expect(retention.words(for: entry.id, now: now + .seconds(119)) == text)
        #expect(retention.words(for: entry.id, now: now + .seconds(120)) == nil)
        _ = retention.route("Next recording", permit: nil, dictationSession: "next", now: now + .seconds(2))
        let late = retention.annotateTemporary(session: originalSession, notice: .notInserted, now: now + .seconds(3))
        #expect(!late && retention.temporary?.notice == nil)
        #expect(retention.words(for: entry.id, now: now + .seconds(3)) == nil)
        #expect(fixture.feedback.completionCount == 0)
        #expect(fixture.pasteboard.changeCount == 0)
        #expect(message == "Some text may be missing — check before pasting")
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test
    func shortcutPreparationHonorsEditsAndRevocationDuringRecording() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Quick note")
        func save(_ template: String) throws {
            try fixture.personalization.save(.init(shortcuts: [
                .init(trigger: "Quick note", template: template)
            ], styleProfiles: []))
        }
        try save("Old expansion")
        await fixture.coordinator.startDictation()
        try save("Updated expansion")
        await fixture.coordinator.finishDictation()
        await fixture.coordinator.startDictation()
        fixture.personalization.setSpokenShortcutsEnabled(false)
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                == ["Updated expansion", "Quick note"])
    }

    @Test
    func disabledShortcutKeepsTriggerInDictationAndReenableExpandsIt() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Quick note")
        try fixture.personalization.save(.init(shortcuts: [
            .init(trigger: "Quick note", template: "Private expansion")
        ], styleProfiles: []))
        for enabled in [false, true] {
            fixture.personalization.setSpokenShortcutsEnabled(enabled)
            await fixture.coordinator.startDictation()
            await fixture.coordinator.finishDictation()
        }
        #expect(fixture.insertion.values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                == ["Quick note", "Private expansion"])
    }

    @Test(arguments: [0, 1, 2])
    func automaticCopyRespectsANewerClipboard(_ scenario: Int) async {
        let fixture = DictationCoordinatorFixture(
            target: scenario == 0 ? nil : Self.capture(),
            targetAssessment: scenario == 1 ? .notEditable(.nonTextRole) : .unknown(.focusedElementUnavailable)
        )
        var retained: String?
        var error: String?
        fixture.coordinator.onTranscript = { text, _, _, _ in retained = text }
        fixture.coordinator.onError = { error = $0 }
        await fixture.coordinator.startDictation()
        fixture.pasteboard.externalCopy("New clipboard owner")
        await fixture.coordinator.finishDictation()
        #expect(fixture.pasteboard.value == "New clipboard owner")
        #expect(fixture.pasteboard.changeCount == 1)
        #expect(fixture.insertion.events.isEmpty)
        #expect(retained == "Keep this transcript")
        #expect(error == "Clipboard changed — use Copy Last")
        #expect(fixture.feedback.completionCount == 0)
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test
    func clipboardGenerationIsPinnedBeforeEngineStartAndRenewedForNextRecording() async throws {
        let fixture = DictationCoordinatorFixture(target: nil)
        fixture.engine.suspendStart = true
        let start = Task { await fixture.coordinator.startDictation() }
        while fixture.engine.startContinuation == nil { await Task.yield() }
        fixture.pasteboard.externalCopy("New data")
        fixture.engine.startContinuation?.resume()
        await start.value
        await fixture.coordinator.finishDictation()
        #expect(fixture.pasteboard.value == "New data")
        fixture.engine.suspendStart = false
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        #expect(fixture.pasteboard.value?.trimmingCharacters(in: .whitespaces) == "Keep this transcript")
        #expect(fixture.pasteboard.changeCount == 2)
    }

    @Test
    func clipboardChangesNeverBlockAnEditableTargetOrExplicitCopy() async {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        await fixture.coordinator.startDictation()
        fixture.pasteboard.externalCopy("Unrelated copy")
        await fixture.coordinator.finishDictation()
        #expect(fixture.pasteboard.value == "Unrelated copy")
        #expect(fixture.insertion.values.count == 1)
        #expect(TranscriptCopyCommit.perform("Explicit copy", using: fixture.pasteboard, onSuccess: {}))
        #expect(fixture.pasteboard.value == "Explicit copy")
    }

    @Test
    func secureFieldDuringModelStartCancelsBeforeMicrophoneCapture() async {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        fixture.engine.suspendStart = true
        let start = Task { await fixture.coordinator.startDictation() }
        while fixture.engine.startContinuation == nil { await Task.yield() }
        fixture.targetCapability.assessment = .notEditable(.secureTextRole)
        fixture.engine.startContinuation?.resume()
        await start.value
        #expect(fixture.audio.startCount == 0)
        #expect(fixture.engine.cancelCount == 1)
        #expect(fixture.arbiter.activeKind == nil)
        #expect(fixture.insertion.events.isEmpty)
        #expect(fixture.pasteboard.changeCount == 0)
    }

    @Test
    func privateSystemBoardPreservesInterveningCopiesThroughDictationAndStaging() async throws {
        struct EmptySelection: AccessibilitySelectionReading {
            func selectedText() throws -> String? { nil }
            func scopedSelection() throws -> (text: String?, applicationID: String) {
                (" \n", "com.example.Editor")
            }
        }
        final class ObservedReader: ClipboardTextReading {
            private let source: SystemClipboardTextReader
            private(set) var reads = 0
            init(_ board: NSPasteboard) { source = SystemClipboardTextReader(pasteboard: board) }
            func clipboardText() throws -> String? {
                reads += 1
                return try source.clipboardText()
            }
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let peer = NSPasteboard(name: board.name)
        let writer = SystemTextPasteboardWriter(pasteboard: board)
        let reader = ObservedReader(peer)
        let selection = SelectionCaptureService(accessibilityReader: EmptySelection(), clipboardReader: reader)
        let marker = NSPasteboard.PasteboardType("com.example.cadence.ownership")
        let payload = Data([3, 1, 4, 1, 5, 9])
        func independentCopy(_ text: String) -> Bool {
            let item = NSPasteboardItem()
            guard item.setString(text, forType: .string), item.setData(payload, forType: marker) else { return false }
            peer.clearContents()
            return peer.writeObjects([item])
        }
        try #require(independentCopy("Private sentinel"))
        let initial = peer.changeCount
        #expect(try selection.capture() == nil)
        #expect(try selection.capture(from: .currentApp) == nil)
        #expect(reader.reads == 0 && writer.changeCount == initial)
        #expect(try selection.capture(from: .clipboard)?.text == "Private sentinel")
        #expect(reader.reads == 1)
        #expect(writer.replaceContents(with: "", ifUnchangedSince: initial) == .failed)
        #expect(peer.data(forType: marker) == payload && peer.changeCount == initial)

        let fixture = DictationCoordinatorFixture(target: nil, pasteboardOverride: writer)
        var retained: String?
        var failure: String?
        fixture.coordinator.onTranscript = { text, _, _, _ in retained = text }
        fixture.coordinator.onError = { failure = $0 }
        await fixture.coordinator.startDictation()
        try #require(independentCopy("Copied during recording"))
        let during = peer.changeCount
        await fixture.coordinator.finishDictation()
        #expect(retained == "Keep this transcript")
        #expect(failure == "Clipboard changed — use Copy Last")
        #expect(fixture.insertion.events.isEmpty)
        #expect(peer.changeCount == during && peer.data(forType: marker) == payload)
        #expect(peer.string(forType: .string) == "Copied during recording")

        // Simulate the other owner changing its value after native item
        // preparation, just before Cadence's last ownership check.
        var staged: Int?
        let outcome = writer.replaceContents(with: "Stale", ifUnchangedSince: during) {
            guard independentCopy("Copied during staging") else { return false }
            staged = peer.changeCount
            return true
        }
        try #require(staged != nil)
        #expect(outcome == .ownershipChanged && peer.changeCount == staged)
        #expect(peer.string(forType: .string) == "Copied during staging")
        #expect(peer.data(forType: marker) == payload)
        #expect(writer.replaceContents(with: "Stale", ifUnchangedSince: during) == .ownershipChanged)
        #expect(peer.changeCount == staged)
        let approved = try #require(retained)
        #expect(writer.replaceContents(with: approved, ifUnchangedSince: peer.changeCount) == .copied)
        #expect(peer.string(forType: .string) == approved && peer.data(forType: marker) == nil)
        #expect(reader.reads == 1)
    }

    @Test
    func emptyOrFailedSelectionNeverReadsSentinelClipboard() throws {
        struct EmptyReader: AccessibilitySelectionReading {
            let fails: Bool
            func selectedText() throws -> String? {
                if fails { throw SelectionCaptureError.unavailable }
                return nil
            }
        }
        final class Sentinel: ClipboardTextReading {
            var reads = 0
            func clipboardText() throws -> String? { reads += 1; return "Unrelated" }
        }
        let clipboard = Sentinel()
        let empty = SelectionCaptureService(accessibilityReader: EmptyReader(fails: false), clipboardReader: clipboard)
        let failed = SelectionCaptureService(accessibilityReader: EmptyReader(fails: true), clipboardReader: clipboard)
        #expect(try empty.capture() == nil)
        #expect(throws: SelectionCaptureError.unavailable) { try failed.capture() }
        #expect(throws: SelectionCaptureError.unavailable) { try failed.capture(from: .currentApp) }
        // This app-only spelling must be distinct from the public lexicon.
        struct AppReader: AccessibilitySelectionReading {
            func selectedText() throws -> String? { throw SelectionCaptureError.unavailable }
            func scopedSelection() throws -> (text: String?, applicationID: String) {
                ("  CedarPaneKit  ", "com.example.Editor")
            }
        }
        let scoped = SelectionCaptureService(accessibilityReader: AppReader(), clipboardReader: clipboard)
        let capture = try #require(try scoped.capture(from: .currentApp))
        let updated = try #require(VocabularyTextAppender.appending(capture.text, to: "Existing",
                                                                      applicationID: capture.applicationID))
        #expect(updated == "Existing\n[app=com.example.Editor] CedarPaneKit")
        let settings = TranscriptionConfiguration(vocabularyText: updated)
        #expect(VocabularyPostProcessor.apply(to: "cedarpanekit", configuration: settings,
                                              bundleIdentifier: "com.example.Editor") == "CedarPaneKit")
        #expect(VocabularyPostProcessor.apply(to: "cedarpanekit", configuration: settings) == "cedarpanekit")
        #expect(VocabularyTextAppender.appending("First\nSecond", to: updated) == nil)
        #expect(VocabularyTextAppender.appending("Alias: extra", to: updated) == nil)
        #expect(VocabularyTextAppender.appending("[app=com.example.Editor] Other", to: updated) == nil)
        #expect(clipboard.reads == 0)
        #expect(try empty.capture(from: .clipboard)?.text == "Unrelated")
        #expect(clipboard.reads == 1)
    }

    @Test
    func secureTargetNeverStartsRecordingOrCopiesSpeech() async {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), targetAssessment: .notEditable(.secureTextRole))
        await fixture.coordinator.startDictation()
        #expect(fixture.audio.startCount == 0)
        #expect(fixture.engine.startCount == 0)
        await fixture.coordinator.finishDictation()
        #expect(fixture.pasteboard.changeCount == 0)
        #expect(fixture.insertion.events.isEmpty)
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test
    func changedToSecureTargetNeverCopiesOrTypes() async {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        await fixture.coordinator.startDictation()
        fixture.targetCapability.assessment = .notEditable(.secureTextRole)
        await fixture.coordinator.finishDictation()
        #expect(fixture.pasteboard.changeCount == 0)
        #expect(fixture.insertion.events.isEmpty)
        #expect(fixture.feedback.completionCount == 0)
    }

    @Test
    func captionCorrectsCompleteSpeechAndKeepsShortcutPayloadPrivate() async throws {
        let spoken = "Send Nila team note Thursday, actually Friday."
        let fixture = DictationCoordinatorFixture(target: Self.capture(),
            transcript: "Send Nila team note Thursday, actually Monday.")
        try fixture.personalization.save(.init(shortcuts: [
            .init(trigger: "team note", template: "Internal details")
        ], styleProfiles: []))
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(.init(
            livePreviewEnabled: true, resolveSpokenCorrections: true,
            vocabularyText: "Neela: Nila\nWrong: team note"))
        var captions = [String]()
        fixture.coordinator.onPreviewTranscript = { captions.append($0.composedText) }
        fixture.engine.preview = .init(confirmedText: "", unconfirmedText: spoken)
        await fixture.coordinator.startDictation()
        fixture.audio.emit(1)
        let first = ContinuousClock.now + .seconds(3)
        while captions.last?.isEmpty != false, ContinuousClock.now < first {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(captions.last == "Send Neela team note Friday.")
        #expect(fixture.insertion.values.isEmpty)
        fixture.engine.preview = .init(confirmedText: "", unconfirmedText: spoken, isExcerpt: true)
        fixture.audio.emit(2)
        let next = ContinuousClock.now + .seconds(3)
        while captions.last?.hasPrefix("… ") != true, ContinuousClock.now < next {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(captions.last == "… Send Neela team note Thursday, actually Friday.")
        await fixture.coordinator.finishDictation()
        #expect(!captions.contains { $0.contains("Internal details") || $0.contains("Wrong") })
        #expect(fixture.insertion.values.first?.trimmingCharacters(in: .whitespaces) == "Send Neela Internal details Monday.")
    }

    @Test
    func provisionalPreviewCannotReplaceTheFinalCorrection() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Meet on Friday.")
        var config = TranscriptionConfiguration()
        config.livePreviewEnabled = true
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        fixture.engine.preview = PreviewTranscript(confirmedText: "", unconfirmedText: "Meet on Thursday.")
        var displayed = false
        var lastHUD: HUDState?
        fixture.coordinator.onHUDChange = { lastHUD = $0 }
        fixture.coordinator.onPreviewTranscript = { if $0.composedText == "Meet on Thursday." { displayed = true } }
        await fixture.coordinator.startDictation()
        fixture.audio.emit(1)
        let deadline = ContinuousClock.now + .seconds(3)
        while !displayed, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(displayed)
        #expect(lastHUD?.dictationPreview?.confirmedText == "")
        fixture.engine.preview = PreviewTranscript(confirmedText: "", unconfirmedText: "Meet on Thursday morning.")
        fixture.audio.emit(2)
        let nextPause = ContinuousClock.now + .seconds(3)
        while lastHUD?.subtitle != "Meet on Thursday morning.", ContinuousClock.now < nextPause {
            try await Task.sleep(for: .milliseconds(20))
        }
        let preview = try #require(lastHUD?.dictationPreview)
        #expect(preview.confirmedText == "Meet on")
        #expect(preview.unconfirmedText == "Thursday morning.")
        #expect(preview.composedText == lastHUD?.subtitle)
        let revision = preview.updating(with: "Call on Friday.")
        #expect(revision.confirmedText.isEmpty && revision.composedText == "Call on Friday.")
        config.vocabularyText = "MEET: meet"
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        #expect(lastHUD?.showsSubtitle == false && lastHUD?.dictationPreview == nil)
        let refresh = ContinuousClock.now + .seconds(3)
        while lastHUD?.subtitle != "MEET on Thursday morning.", ContinuousClock.now < refresh {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(lastHUD?.subtitle == "MEET on Thursday morning.")
        config.livePreviewEnabled = false
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        #expect(lastHUD?.showsSubtitle == false && lastHUD?.dictationPreview == nil)
        #expect(fixture.audio.startCount == 1 && fixture.audio.stopCount == 0)
        fixture.audio.emit(3)
        await fixture.coordinator.finishDictation()
        #expect(fixture.engine.finishedSamples == [1, 2, 3])
        #expect(fixture.insertion.values.first?.contains("MEET on Friday") == true)
    }

    @Test
    func promotingAStartingHoldToToggleKeepsTheMicrophoneLiveThroughRelease() async {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        fixture.engine.suspendStart = true
        let start = Task { await fixture.coordinator.startDictation(triggerMode: .holdToTalk) }
        while fixture.engine.startContinuation == nil { await Task.yield() }
        fixture.hotkey.onPress?(.tapToStartStop)
        for _ in 0..<20 { await Task.yield() }
        fixture.hotkey.onRelease?(.holdToTalk)
        for _ in 0..<20 { await Task.yield() }
        fixture.engine.startContinuation?.resume()
        await start.value
        #expect(fixture.audio.startCount == 1)
        #expect(fixture.arbiter.activeKind == .dictation)
        await fixture.coordinator.finishDictation()
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test
    func meterReachesLatestLevelWhileRecognizerIsSuspended() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        let paused = AsyncStream.makeStream(of: Void.self)
        let release = AsyncStream.makeStream(of: Void.self)
        fixture.engine.beforeAppend = {
            paused.continuation.yield(())
            for await _ in release.stream { break }
        }
        await fixture.coordinator.startDictation()
        let receive = try #require(fixture.audio.handler)
        var levels = [Double]()
        fixture.coordinator.onHUDChange = { state in
            if case .recording = state.visualState { levels.append(state.level) }
        }
        fixture.audio.emit(0)
        for await _ in paused.stream { break }
        paused.continuation.finish()
        for index in 1...32 {
            receive(.init(samples: [Float(index)], frameCount: 1, sampleRate: 16_000), Double(index) / 32)
        }
        let deadline = ContinuousClock.now + .seconds(1)
        while levels.last != 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(levels.last == 1)
        #expect(levels.count <= 3)
        #expect(fixture.engine.samples.isEmpty)
        release.continuation.finish()
        await fixture.coordinator.finishDictation()
        #expect(fixture.engine.finishedSamples == (0...32).map(Float.init))
        #expect(fixture.insertion.values.count == 1)
    }

    @Test
    func releaseDrainsEveryAudioChunkInOrderAndRejectsStaleCallbacks() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        await fixture.coordinator.startDictation()
        let oldCapture = try #require(fixture.audio.handler)
        // Drain a partial batch, then cross the end of the 256-slot ring.
        let drained = AsyncStream.makeStream(of: Void.self)
        fixture.engine.afterAppend = { count in
            if count == 191 { drained.continuation.finish() }
        }
        for index in 0..<191 { fixture.audio.emit(Float(index)) }
        for await _ in drained.stream {}
        for index in 191..<383 { fixture.audio.emit(Float(index)) }
        await fixture.coordinator.finishDictation()
        #expect(fixture.engine.finishedSamples == (0..<383).map(Float.init))

        await fixture.coordinator.startDictation()
        oldCapture(.init(samples: [-1], frameCount: 1, sampleRate: 16_000), 0.1)
        fixture.audio.emit(42)
        await fixture.coordinator.finishDictation()
        #expect(fixture.engine.finishedSamples == [42])
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test
    func stalledRecognitionSealsTheContinuousPrefixUnderSustainedLoad() async throws {
        let words = "Tell Nila the pilot is tentative press enter"
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: words)
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(.init(pressEnterCommandEnabled: true))
        let entered = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let release = AsyncStream.makeStream(of: Void.self)
        defer {
            entered.continuation.finish()
            release.continuation.finish()
        }
        fixture.engine.beforeAppend = {
            entered.continuation.yield(())
            for await _ in release.stream { break }
        }
        var recovered = [String]()
        var notices = [DictationDeliveryNotice]()
        fixture.coordinator.onTranscript = { text, _, _, notice in
            recovered.append(text)
            if let notice { notices.append(notice) }
        }
        await fixture.coordinator.startDictation()
        let send = try #require(fixture.audio.handler)
        let produce: @Sendable (Int) -> Void = { index in
            let samples = Array(repeating: Float(index) / 8192, count: 320)
            send(.init(samples: samples, frameCount: 320, sampleRate: 16_000), 0.2)
        }
        produce(0)
        for await _ in entered.stream { break }
        // One frame is held by recognition. Fill all 256 slots and keep
        // sending from the audio side after the first rejected submission.
        await Task.detached {
            for index in 1..<4096 { produce(index) }
        }.value
        let stopped = ContinuousClock.now + .seconds(2)
        while fixture.audio.stopCount == 0, ContinuousClock.now < stopped { await Task.yield() }
        #expect(fixture.audio.stopCount == 1)
        #expect(fixture.engine.samples.isEmpty && recovered.isEmpty)
        release.continuation.finish()
        let deadline = ContinuousClock.now + .seconds(3)
        while recovered.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
        let prefix = fixture.engine.finishedSamples
        let exact = prefix.enumerated().allSatisfy { $0.element == Float($0.offset / 320) / 8192 }
        #expect(prefix.count == 257 * 320 && exact)
        #expect(recovered == [words] && notices == [.interrupted])
        #expect(fixture.audio.stopCount == 1 && fixture.arbiter.activeKind == nil)
        #expect(fixture.insertion.events.isEmpty && fixture.pasteboard.changeCount == 0)
        fixture.engine.beforeAppend = nil
        fixture.engine.transcript = "Independent second take"
        await fixture.coordinator.startDictation()
        produce(4096)
        fixture.audio.emit(0.75)
        await fixture.coordinator.finishDictation()
        #expect(fixture.engine.finishedSamples == [0.75])
        #expect(fixture.insertion.values == ["Independent second take "])
    }

    @Test(arguments: [false, true])
    func overloadedCaptureCannotInsertATruncatedTranscript(manualStop: Bool) async throws {
        let words = "Call Nila press enter"
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: words)
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(.init(pressEnterCommandEnabled: true))
        var recovered = [String]()
        var notices = [DictationDeliveryNotice]()
        fixture.coordinator.onTranscript = { text, _, _, notice in
            recovered.append(text)
            if let notice { notices.append(notice) }
        }
        await fixture.coordinator.startDictation()
        for index in 0..<512 { fixture.audio.emit(Float(index)) }
        if manualStop { await fixture.coordinator.finishDictation() }
        let deadline = ContinuousClock.now + .seconds(2)
        while recovered.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
        #expect(fixture.audio.stopCount == 1)
        let prefix = fixture.engine.finishedSamples
        // A waiting consumer can take one frame before the queue fills.
        #expect((256...257).contains(prefix.count))
        #expect(prefix == (0..<prefix.count).map(Float.init))
        #expect(recovered == [words])
        #expect(notices == [.interrupted])
        #expect(fixture.insertion.events.isEmpty)
        #expect(fixture.pasteboard.changeCount == 0)
        fixture.engine.transcript = "Fresh start"
        #expect(fixture.arbiter.activeKind == nil)
        await fixture.coordinator.startDictation()
        fixture.audio.emit(17)
        await fixture.coordinator.finishDictation()
        #expect(fixture.engine.finishedSamples == [17])
        #expect(fixture.insertion.values.count == 1)
    }

    @Test(arguments: ["microphone", "accessibility", "inputMonitoring"])
    func revokedPermissionDuringEngineStartupBlocksAudioAndReleasesSession(_ kind: String) async {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        fixture.engine.suspendStart = true
        var blocked = 0
        fixture.coordinator.onPermissionsBlocked = { blocked += 1 }
        let start = Task { await fixture.coordinator.startDictation() }
        while fixture.engine.startContinuation == nil { await Task.yield() }
        fixture.permissions.microphoneGranted = kind != "microphone"
        fixture.permissions.accessibilityGranted = kind != "accessibility"
        fixture.permissions.inputMonitoringGranted = kind != "inputMonitoring"
        fixture.engine.startContinuation?.resume()
        await start.value
        #expect(blocked == 1)
        #expect(fixture.audio.startCount == 0)
        #expect(fixture.engine.cancelCount == 1)
        #expect(fixture.arbiter.activeKind == nil)
        #expect(fixture.insertion.values.isEmpty && fixture.pasteboard.changeCount == 0)
        if let id = fixture.coordinator.cancellableSessionID {
            await fixture.coordinator.cancelDictation(sessionID: id)?.value
        }
        fixture.engine.suspendStart = false
        fixture.permissions.microphoneGranted = true
        fixture.permissions.accessibilityGranted = true
        fixture.permissions.inputMonitoringGranted = true
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        #expect(fixture.audio.startCount == 1 && fixture.audio.stopCount == 1)
        #expect(fixture.insertion.values.count == 1 && fixture.arbiter.activeKind == nil)
    }

    @Test
    func releaseDuringEngineStartupDoesNotLeaveTheMicrophoneRunning() async {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        fixture.engine.suspendStart = true
        let start = Task { await fixture.coordinator.startDictation(triggerMode: .holdToTalk) }
        while fixture.engine.startContinuation == nil { await Task.yield() }
        await fixture.coordinator.finishDictation()
        fixture.engine.startContinuation?.resume()
        await start.value
        #expect(fixture.audio.startCount == 0)
        #expect(fixture.engine.cancelCount == 1)
        #expect(fixture.arbiter.activeKind == nil)
        #expect(fixture.insertion.values.isEmpty)
    }

    @Test(arguments: [WhisperEngineError.emptyAudio, .noTranscript])
    func silenceErrorsConsistentlyShowNoSpeech(_ error: WhisperEngineError) async {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        fixture.engine.failure = error
        var states: [HUDVisualState] = []
        fixture.coordinator.onHUDChange = { states.append($0.visualState) }
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        guard case .error(let message) = states.last else {
            Issue.record("Expected compact silence feedback")
            return
        }
        #expect(HUDContentSizing.compactErrorText(for: message) == "No speech")
        #expect(fixture.insertion.values.isEmpty)
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test
    func waveformUsesRollingSpeechEnvelopeInsteadOfUniformSampleBuckets() {
        let quiet = DictationCoordinator.updatedWaveformLevels(
            previous: Array(repeating: 0, count: 16),
            samples: Array(repeating: 0.01, count: 160),
            sensitivity: 0.1
        )
        let voiced = DictationCoordinator.updatedWaveformLevels(
            previous: quiet,
            samples: Array(repeating: 0.08, count: 160),
            sensitivity: 0.1
        )

        #expect(quiet.dropLast().allSatisfy { $0 == 0 })
        #expect(quiet.last ?? 0 > 0.2)
        #expect(voiced[14] == quiet[15])
        #expect(voiced[15] > voiced[14])
        #expect(Set(voiced.map { Int(($0 * 100).rounded()) }).count >= 3)
    }

    @Test
    func noTargetRecordsAndCopiesInsteadOfShowingAnInsertionError() async {
        let fixture = DictationCoordinatorFixture(target: nil)
        await fixture.coordinator.startDictation()

        #expect(fixture.engine.startCount == 1)
        #expect(fixture.audio.startCount == 1)
        #expect(fixture.arbiter.activeKind == .dictation)

        await fixture.coordinator.finishDictation()

        #expect(fixture.pasteboard.value?.trimmingCharacters(in: .whitespacesAndNewlines) == "Keep this transcript")
        #expect(fixture.feedback.completionCount == 1)
        #expect(fixture.insertion.values.isEmpty)
        #expect(fixture.arbiter.activeKind == nil)
        #expect(fixture.coordinator.timingBuffer.samples.map(\.outcome) == [.clipboard])
    }

    @Test
    func visibleHUDSkipsTheEphemeralInsertingState() async {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        var visualStates: [HUDVisualState] = []
        fixture.coordinator.onHUDChange = { visualStates.append($0.visualState) }

        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()

        #expect(visualStates.contains(.transcribing))
        #expect(visualStates.last == .keysSent)
        #expect(!visualStates.contains(.returnSent))
        #expect(!visualStates.contains(.success))
        #expect(!visualStates.contains(.inserting))
        #expect(fixture.coordinator.timingBuffer.samples.map(\.outcome) == [.unverified])
    }

    @Test(arguments: ["listening", "beforeTyping", "missingFieldAtShortcut", "stalled", "vanishedAfterTyping"])
    func lateCursorEvidenceOnlyConfirmsObservedProgress(_ situation: String) async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Speak 👋 once")
        let field = fixture.targetCapability
        let cursor = NSRange(location: 17, length: 0)
        var states: [HUDVisualState] = []
        var notices: [DictationDeliveryNotice] = []
        fixture.coordinator.onHUDChange = { states.append($0.visualState) }
        fixture.coordinator.onDeliveryNotice = { _, notice, _ in notices.append(notice) }
        if situation == "missingFieldAtShortcut" {
            field.fieldID = nil
            fixture.engine.suspendStart = true
            let starting = Task { await fixture.coordinator.startDictation() }
            while fixture.engine.startContinuation == nil { await Task.yield() }
            field.fieldID = UUID()
            field.selection = cursor
            fixture.engine.startContinuation?.resume()
            await starting.value
        } else {
            if situation == "listening" {
                field.onRangeRead = { [weak field] in
                    field?.onRangeRead = nil
                    field?.selection = cursor
                }
            }
            await fixture.coordinator.startDictation()
            field.selection = cursor
        }
        fixture.insertion.afterInsert = { [weak fixture] in
            guard let text = fixture?.insertion.values.last else { return }
            if situation == "vanishedAfterTyping" { field.selection = nil }
            else if situation != "stalled" {
                field.selection = NSRange(location: cursor.location + text.utf16.count, length: 0)
            }
        }
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.events.count == 1)
        #expect(fixture.pasteboard.changeCount == 0)
        #expect(!states.contains(.keysSent))
        if situation == "stalled" || situation == "vanishedAfterTyping" {
            #expect(notices == [.checkEditor])
            #expect(states.last == .error(message: CadenceError.insertionInterrupted.localizedDescription))
        } else {
            #expect(states.last == .success)
            #expect(notices == [.cursorAdvanced])
            #expect(fixture.coordinator.timingBuffer.samples.map(\.outcome) == [.cursorConfirmed])
        }
    }

    @Test(arguments: ["selection", "lost", "moved", "changesOnRead", "otherField", "secure"])
    func recoveringACursorNeverRedirectsOrOverwrites(_ situation: String) async {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        let field = fixture.targetCapability
        var notices: [DictationDeliveryNotice] = []
        fixture.coordinator.onDeliveryNotice = { _, notice, _ in notices.append(notice) }
        if ["lost", "moved"].contains(situation) {
            field.onRangeRead = { [weak field] in
                field?.onRangeRead = nil
                field?.selection = NSRange(location: 12, length: 0)
            }
        }
        await fixture.coordinator.startDictation()
        switch situation {
        case "selection": field.selection = NSRange(location: 5, length: 3)
        case "lost": field.selection = nil
        case "moved": field.selection = NSRange(location: 16, length: 0)
        case "changesOnRead":
            field.selection = NSRange(location: 3, length: 0)
            field.onRangeRead = { [weak field] in field?.selection = NSRange(location: 9, length: 0) }
        case "otherField": field.fieldID = UUID()
        default: field.assessment = .notEditable(.secureTextRole)
        }
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.events.isEmpty)
        #expect(fixture.pasteboard.changeCount == 0)
        #expect(!notices.contains(.cursorAdvanced) && !notices.contains(.eventsPosted))
    }

    @Test(arguments: [true, false])
    func firstCursorTimeoutDoesNotLoseSpeechOrPermitBlindTyping(recovers: Bool) async {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        fixture.targetCapability.cursorTimeouts = 1
        var notices: [DictationDeliveryNotice] = []
        var transcripts = 0
        fixture.coordinator.onTranscript = { _, _, _, _ in transcripts += 1 }
        fixture.coordinator.onDeliveryNotice = { _, notice, _ in notices.append(notice) }
        await fixture.coordinator.startDictation()
        #expect(fixture.audio.startCount == 1)
        if recovers { fixture.simulateCursorProgress() }
        await fixture.coordinator.finishDictation()
        #expect(transcripts == 1)
        #expect(fixture.insertion.events.count == (recovers ? 1 : 0))
        #expect(notices == (recovers ? [.cursorAdvanced] : [.notInserted]))
    }

    @Test
    func composeKeyEventsHaveTheSameNeutralStatusAsDictation() {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        var states: [HUDVisualState] = []
        fixture.coordinator.onHUDChange = { states.append($0.visualState) }
        fixture.coordinator.presentComposeDeliveryNotice()
        #expect(states == [.keysSent])
    }

    @Test
    func aLaterCursorCannotAuthorizeSpokenReturn() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Review this press enter")
        var config = TranscriptionConfiguration()
        config.pressEnterCommandEnabled = true
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        var notices: [DictationDeliveryNotice] = []
        fixture.coordinator.onDeliveryNotice = { _, notice, _ in notices.append(notice) }
        await fixture.coordinator.startDictation()
        fixture.simulateCursorProgress()
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.events == [.insert("Review this")])
        #expect(notices == [.returnSkipped])
    }

    @Test
    func toggleShortcutPromotesHoldSessionAndHoldReleaseDoesNotStopIt() async {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        var visualStates: [HUDVisualState] = []
        fixture.coordinator.onHUDChange = { visualStates.append($0.visualState) }

        fixture.hotkey.onPress?(.holdToTalk)
        for _ in 0..<1_000 where fixture.audio.startCount == 0 {
            await Task.yield()
        }
        fixture.hotkey.onPress?(.tapToStartStop)
        for _ in 0..<1_000
            where visualStates.last != .recording(triggerMode: .tapToStartStop, showsHint: false) {
            await Task.yield()
        }
        fixture.hotkey.onRelease?(.holdToTalk)
        for _ in 0..<20 { await Task.yield() }

        #expect(fixture.audio.stopCount == 0)
        #expect(visualStates.last == .recording(triggerMode: .tapToStartStop, showsHint: false))

        fixture.hotkey.onPress?(.tapToStartStop)
        for _ in 0..<1_000 where fixture.audio.stopCount == 0 {
            await Task.yield()
        }
        #expect(fixture.audio.stopCount == 1)
    }

    @Test
    func doublePressingHoldShortcutStartsLockedAndItsReleaseDoesNotStop() async {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        var visualStates: [HUDVisualState] = []
        fixture.coordinator.onHUDChange = { visualStates.append($0.visualState) }

        fixture.hotkey.onDoublePress?(.holdToTalk)
        for _ in 0..<1_000 where fixture.audio.startCount == 0 {
            await Task.yield()
        }

        #expect(fixture.audio.startCount == 1)
        #expect(visualStates.last == .recording(triggerMode: .tapToStartStop, showsHint: false))

        fixture.hotkey.onRelease?(.holdToTalk)
        for _ in 0..<20 { await Task.yield() }
        #expect(fixture.audio.stopCount == 0)

        fixture.hotkey.onQuickTap?(.holdToTalk)
        for _ in 0..<1_000 where fixture.audio.stopCount == 0 {
            await Task.yield()
        }
        #expect(fixture.audio.stopCount == 1)
    }

    @Test(arguments: ["app", "secure", "field", "unknown"])
    func returnRequiresTheSameEditableFieldAfterInsertion(_ change: String) async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Review this press enter")
        var config = TranscriptionConfiguration()
        config.pressEnterCommandEnabled = true
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        fixture.targetCapability.selection = NSRange(location: 0, length: 0)
        fixture.insertion.afterInsert = { [weak fixture] in
            fixture?.targetCapability.selection = NSRange(location: "Review this".utf16.count, length: 0)
            switch change {
            case "app": fixture?.authority.verifyError = .targetChanged
            case "secure": fixture?.targetCapability.assessment = .notEditable(.secureTextRole)
            case "field": fixture?.targetCapability.fieldID = UUID()
            default: fixture?.targetCapability.assessment = .unknown(.roleUnavailable)
            }
        }
        var error: String?
        fixture.coordinator.onError = { error = $0 }
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.events == [.insert("Review this")])
        #expect(fixture.feedback.completionCount == 0)
        #expect(error == "Return skipped — check the original field")
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test
    func spokenReturnNeedsCursorEvidenceEvenWhenFieldIdentityIsStable() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Review this press enter")
        var config = TranscriptionConfiguration()
        config.pressEnterCommandEnabled = true
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        var notices: [DictationDeliveryNotice] = []
        fixture.coordinator.onDeliveryNotice = { _, notice, _ in notices.append(notice) }
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.events == [.insert("Review this")])
        #expect(notices.last == .returnSkipped)
        #expect(fixture.feedback.completionCount == 0)
        #expect(fixture.pasteboard.changeCount == 0)
    }

    @Test
    func unpinnedFieldCannotReceiveReturnEvenIfItLaterLooksEditable() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Review this press enter")
        fixture.targetCapability.fieldID = nil
        var config = TranscriptionConfiguration()
        config.pressEnterCommandEnabled = true
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        await fixture.coordinator.startDictation()
        fixture.targetCapability.fieldID = UUID()
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.events == [.insert("Review this")])
        #expect(fixture.feedback.completionCount == 0)
    }

    @Test
    func enablingCommandDuringRecordingCannotReinterpretEarlierSpeech() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Review this press enter")
        await fixture.coordinator.startDictation()
        var config = TranscriptionConfiguration()
        config.pressEnterCommandEnabled = true
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.values.first?.trimmingCharacters(in: .whitespaces) == "Review this press enter")
        #expect(!fixture.insertion.events.contains(.pressReturn))
    }

    @Test
    func explicitSpokenCommandStillWorksAfterShortcutPayloadExpansion() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Quick note, send now!")
        try fixture.personalization.save(.init(shortcuts: [
            .init(trigger: "Quick note", template: "Ready for review")
        ], styleProfiles: []))
        var config = TranscriptionConfiguration()
        config.pressEnterCommandEnabled = true
        config.pressEnterCommandPhrase = "send now"
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        fixture.simulateCursorProgress()
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.events == [.insert("Ready for review"), .pressReturn])
        #expect(fixture.authority.verifyCount == 2)
    }

    @Test
    func shortcutExpansionCannotCreateAReturnCommand() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Keyboard tip")
        try fixture.personalization.save(.init(shortcuts: [
            .init(trigger: "Keyboard tip", template: "To continue press enter")
        ], styleProfiles: []))
        var config = TranscriptionConfiguration()
        config.pressEnterCommandEnabled = true
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.values.first?.trimmingCharacters(in: .whitespaces) == "To continue press enter")
        #expect(!fixture.insertion.events.contains(.pressReturn))
    }

    @Test
    func switchingEditableFieldsWhileSpeakingNeverRedirectsText() async {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        var recovered: String?
        fixture.coordinator.onTranscript = { text, _, _, _ in recovered = text }
        await fixture.coordinator.startDictation()
        fixture.targetCapability.fieldID = UUID()
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.events.isEmpty)
        #expect(fixture.pasteboard.changeCount == 0)
        #expect(recovered == "Keep this transcript")
    }

    @Test
    func trailingPressEnterCommandIsRemovedAndReturnFollowsInsertedText() async throws {
        let fixture = DictationCoordinatorFixture(
            target: Self.capture(),
            transcript: "Send the update press enter"
        )
        var configuration = TranscriptionConfiguration()
        configuration.pressEnterCommandEnabled = true
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(configuration)

        fixture.simulateCursorProgress()
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()

        #expect(fixture.insertion.events == [
            .insert("Send the update"),
            .pressReturn
        ])
    }

    @Test
    func trailingPressEnterWordsRemainLiteralWhenCommandIsDisabled() async {
        let fixture = DictationCoordinatorFixture(
            target: Self.capture(),
            transcript: "Send the update press enter"
        )

        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()

        #expect(fixture.insertion.values.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        } == ["Send the update press enter"])
        #expect(!fixture.insertion.events.contains(.pressReturn))
    }

    @Test(arguments: [
        "Do not press enter.", "Don’t press enter!", "Never press enter",
        "How do I press enter?", "Please write the words press enter.",
        "The shortcut is press enter.", "Tell them not to press enter.",
        "Make sure you don’t accidentally press enter."
    ])
    func negatedOrMentionedReturnStaysLiteral(_ words: String) {
        let parsed = DictationCommandInterpreter.interpret(words, pressEnterEnabled: true)
        #expect(parsed == .init(text: words, shouldPressReturn: false))
    }

    @Test
    func customReturnPhraseAlsoRespectsNegationAndSentenceBoundaries() {
        let words = "Please do not send now."
        #expect(!DictationCommandInterpreter.interpret(
            words, pressEnterEnabled: true, commandPhrase: "send now"
        ).shouldPressReturn)
        let command = "We did not approve the change. Send now!"
        #expect(DictationCommandInterpreter.interpret(
            command, pressEnterEnabled: true, commandPhrase: "send now"
        ).shouldPressReturn)
    }

    @Test
    func pressEnterCommandHandlesRecognizerPunctuationAndOnlyMatchesAtTheEnd() {
        #expect(DictationCommandInterpreter.interpret(
            "Send the update. PRESS ENTER!",
            pressEnterEnabled: true
        ) == DictationCommandInterpretation(
            text: "Send the update.",
            shouldPressReturn: true
        ))
        #expect(DictationCommandInterpreter.interpret(
            "Discuss press enter behavior tomorrow",
            pressEnterEnabled: true
        ) == DictationCommandInterpretation(
            text: "Discuss press enter behavior tomorrow",
            shouldPressReturn: false
        ))
    }

    @Test
    func customReturnPhraseIsRemovedAndMatchesFlexibleSpacing() {
        #expect(DictationCommandInterpreter.interpret(
            "Send the update, SEND   NOW!",
            pressEnterEnabled: true,
            commandPhrase: "send now"
        ) == DictationCommandInterpretation(
            text: "Send the update",
            shouldPressReturn: true
        ))
        #expect(DictationCommandInterpreter.interpret(
            "Mention send now in the explanation",
            pressEnterEnabled: true,
            commandPhrase: "send now"
        ) == DictationCommandInterpretation(
            text: "Mention send now in the explanation",
            shouldPressReturn: false
        ))
    }

    @Test
    func emptyOrRegexLikeReturnPhraseFailsClosed() {
        #expect(!DictationCommandInterpreter.interpret(
            "Send the update",
            pressEnterEnabled: true,
            commandPhrase: "   "
        ).shouldPressReturn)
        #expect(DictationCommandInterpreter.interpret(
            "Send the update, go (now).",
            pressEnterEnabled: true,
            commandPhrase: "go (now)"
        ).shouldPressReturn)
    }

    @Test
    func unavailableMeetingStorageDoesNotBlockDictationOrLetAnyOwnerStealAnotherLease() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sentinel = Data("not a directory".utf8)
        try sentinel.write(to: folder, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: folder) }
        let notes = MeetingStore(deferredDirectory: folder.appendingPathComponent("notes"))
        let clips = MeetingAudioStore(deferredDirectory: folder.appendingPathComponent("audio"))
        #expect(throws: (any Error).self) { try notes.loadNotes() }
        do {
            _ = try clips.makeRecorder(noteID: UUID(), recordingID: UUID(), source: .microphone)
            Issue.record("Unavailable recording directory unexpectedly admitted a writer")
        } catch MeetingAudioStoreError.recordingDestinationUnavailable {}
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "First word preserved")
        let arbiter = fixture.arbiter
        let owners: [VoiceSessionKind] = [.meeting, .microphoneCheck, .scribe, .dictation]
        var previous: VoiceSessionLease?
        var captures = 0
        arbiter.beforeCapture = { captures += 1 }
        for owner in owners {
            let lease = try arbiter.acquire(for: owner)
            if let previous { arbiter.release(previous) }
            for contender in owners {
                #expect(throws: VoiceSessionArbiterError.busy(owner)) { try arbiter.acquire(for: contender) }
                #expect(arbiter.activeKind == owner)
            }
            if owner != .dictation {
                await fixture.coordinator.startDictation()
                #expect(fixture.audio.startCount == 0)
                #expect(arbiter.activeKind == owner)
            }
            arbiter.release(lease)
            #expect(arbiter.activeKind == nil)
            previous = lease
        }
        #expect(captures == owners.count)
        await fixture.coordinator.startDictation()
        #expect(arbiter.activeKind == .dictation)
        if let previous { arbiter.release(previous) }
        #expect(arbiter.activeKind == .dictation)
        await fixture.coordinator.finishDictation()
        #expect(arbiter.activeKind == nil)
        #expect(fixture.audio.startCount == 1 && fixture.audio.stopCount == 1)
        // Continuous dictation inserts a separator for the next take.
        #expect(fixture.insertion.values == ["First word preserved "])
        #expect(try Data(contentsOf: folder) == sentinel)
    }

    @Test
    func clipboardOnlyDictationRemovesCommandWithoutPostingReturn() async throws {
        let fixture = DictationCoordinatorFixture(
            target: nil,
            transcript: "Save this note, press enter."
        )
        var configuration = TranscriptionConfiguration()
        configuration.pressEnterCommandEnabled = true
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(configuration)

        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()

        #expect(fixture.pasteboard.value == "Save this note")
        #expect(fixture.insertion.events.isEmpty)
    }

    @Test
    func externalAppWithoutEditableFocusCopiesAndReportsCopied() async {
        let fixture = DictationCoordinatorFixture(
            target: Self.capture(),
            hasEditableTarget: false
        )
        var visualStates: [HUDVisualState] = []
        fixture.coordinator.onHUDChange = { visualStates.append($0.visualState) }

        var notices: [DictationDeliveryNotice] = []
        fixture.coordinator.onDeliveryNotice = { _, notice, _ in notices.append(notice) }
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()

        #expect(notices == [.clipboardOnly])
        #expect(fixture.pasteboard.value?.trimmingCharacters(in: .whitespacesAndNewlines)
            == "Keep this transcript")
        #expect(fixture.insertion.events.isEmpty)
        #expect(visualStates.contains(.copied))
        #expect(!visualStates.contains(.success))
    }

    @Test
    func buttonBackedWebComposerInsertsWithBackupWithoutSubmitting() async throws {
        let assessment = DictationTargetCapabilityPolicy.assess(
            .init(role: "AXButton", selectedTextIsSettable: false, hasTextCursorHint: true),
            bundleIdentifier: "com.meta.endo"
        )
        let fixture = DictationCoordinatorFixture(
            target: Self.capture(), transcript: "Keep this transcript press enter",
            targetAssessment: assessment
        )
        var configuration = TranscriptionConfiguration()
        configuration.pressEnterCommandEnabled = true
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(configuration)
        var states: [HUDVisualState] = []
        fixture.coordinator.onHUDChange = { states.append($0.visualState) }

        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()

        #expect(fixture.pasteboard.value == "Keep this transcript")
        #expect(fixture.insertion.values == ["Keep this transcript"])
        #expect(!fixture.insertion.events.contains(.pressReturn))
        #expect(states.contains(.keysSent))
        #expect(!states.contains(.returnSent))
        #expect(!states.contains(.success))
        #expect(!states.contains(.copied))
    }

    @Test(arguments: [true, false])
    func historyWarnsBeforeFirstPostAndRecordsOnlyObservedEvidence(hasCursor: Bool) async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Review before copying")
        let field = fixture.targetCapability
        field.selection = hasCursor ? NSRange(location: 7, length: 0) : nil
        var saved: TranscriptHistoryItem?
        var firstSave: Data?
        var atPost: DictationDeliveryNotice?
        var updates = 0
        fixture.coordinator.onTranscript = { text, session, _, notice in
            var item = TranscriptHistoryItem(text: text, analyticsSessionID: session)
            item.deliveryNotice = notice
            firstSave = try? JSONEncoder().encode(item)
            saved = item
        }
        fixture.insertion.afterInsert = { [weak fixture] in
            atPost = saved?.deliveryNotice
            if hasCursor, let text = fixture?.insertion.values.first {
                field.selection = NSRange(location: 7 + text.utf16.count, length: 0)
            }
        }
        fixture.coordinator.onDeliveryNotice = { session, notice, cut in
            #expect(saved?.analyticsSessionID == session)
            #expect(cut == nil)
            saved?.deliveryNotice = notice
            updates += 1
        }
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        let snapshot = try JSONDecoder().decode(TranscriptHistoryItem.self, from: #require(firstSave))
        #expect(snapshot.deliveryNotice == .checkEditor)
        #expect(atPost == .checkEditor)
        #expect(saved?.deliveryNotice == (hasCursor ? .cursorAdvanced : .eventsPosted))
        #expect(updates == 1)
        #expect(saved?.text == snapshot.text)
        #expect(fixture.insertion.events.count == 1)
    }

    @Test
    func standaloneCommandReportsOnlyTheReturnKey() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture(), transcript: "Press enter")
        var config = TranscriptionConfiguration()
        config.pressEnterCommandEnabled = true
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(config)
        fixture.targetCapability.selection = NSRange(location: 8, length: 0)
        var states: [HUDVisualState] = []
        fixture.coordinator.onHUDChange = { states.append($0.visualState) }
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.events == [.pressReturn])
        #expect(states.last == .returnSent)
        #expect(fixture.coordinator.timingBuffer.samples.last?.outcome == .command)
    }

    @Test
    func unknownCustomEditorBacksUpClipboardAndAttemptsKeyboardInsertion() async {
        let fixture = DictationCoordinatorFixture(
            target: Self.capture(),
            targetAssessment: .unknown(.focusedElementUnavailable)
        )

        var notices: [DictationDeliveryNotice] = []
        var retention = TranscriptHistoryRetention(enabled: false)
        fixture.coordinator.onTranscript = { text, session, _, notice in
            if let notice { notices.append(notice) }
            _ = retention.route(text, permit: nil, dictationSession: session, notice: notice)
        }
        fixture.insertion.afterInsert = {
            #expect(retention.temporary?.notice == .checkEditor)
        }
        fixture.coordinator.onDeliveryNotice = { session, notice, cut in
            #expect(notice == .eventsPosted)
            #expect(cut == nil)
            let annotated = retention.annotateTemporary(session: session, notice: notice)
            #expect(annotated)
        }
        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()

        #expect(notices == [.checkEditor])
        #expect(retention.temporary?.notice == .eventsPosted)
        #expect(fixture.pasteboard.value?.trimmingCharacters(in: .whitespacesAndNewlines)
            == "Keep this transcript")
        #expect(fixture.insertion.values.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        } == ["Keep this transcript"])
    }

    @Test(arguments: [
        DictationTargetCapabilityAssessment.unknown(.webTextCursorHint),
        .notEditable(.nonTextRole)
    ])
    func clipboardFailureRetainsWordsWithoutTypingOrClaimingSuccess(
        _ assessment: DictationTargetCapabilityAssessment
    ) async {
        let fixture = DictationCoordinatorFixture(
            target: Self.capture(), targetAssessment: assessment
        )
        fixture.pasteboard.succeeds = false
        var retainedTranscript: String?
        var displayedError: String?
        var states: [HUDVisualState] = []
        fixture.coordinator.onTranscript = { text, _, _, _ in retainedTranscript = text }
        fixture.coordinator.onError = { displayedError = $0 }
        fixture.coordinator.onHUDChange = { states.append($0.visualState) }

        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()

        #expect(retainedTranscript == "Keep this transcript")
        #expect(displayedError == "Couldn’t copy that — try again")
        #expect(fixture.pasteboard.value == nil)
        #expect(fixture.insertion.events.isEmpty)
        #expect(fixture.feedback.completionCount == 0)
        #expect(!states.contains(.copied) && !states.contains(.success))
    }

    @Test
    func pressEnterDoesNotFireWithoutEditableFocus() async throws {
        let fixture = DictationCoordinatorFixture(
            target: Self.capture(),
            transcript: "Send the update press enter",
            hasEditableTarget: false
        )
        var configuration = TranscriptionConfiguration()
        configuration.pressEnterCommandEnabled = true
        _ = try await fixture.coordinator.updateTranscriptionConfiguration(configuration)

        await fixture.coordinator.startDictation()
        await fixture.coordinator.finishDictation()

        #expect(fixture.pasteboard.value == "Send the update")
        #expect(fixture.insertion.events.isEmpty)
    }

    @Test
    func focusRaceDuringAtomicCaptureReleasesLeaseBeforeEngineOrAudio() async {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        var displayedError: String?
        fixture.coordinator.onError = { displayedError = $0 }
        fixture.authority.suspendThenThrow = true
        let start = Task { await fixture.coordinator.startDictation() }
        await fixture.authority.waitUntilCaptureSuspends()
        #expect(fixture.arbiter.activeKind == .dictation)
        fixture.authority.releaseCapture()
        await start.value

        #expect(fixture.engine.startCount == 0)
        #expect(fixture.audio.startCount == 0)
        #expect(fixture.arbiter.activeKind == nil)
        #expect(displayedError == "The destination changed — try again")
        #expect(!(displayedError?.contains("ApplicationTargetAuthorityError") ?? false))
    }

    @Test
    func focusSwitchBlocksInsertionWithoutRedirectAndPreservesProcessedTranscript() async throws {
        let fixture = DictationCoordinatorFixture(target: Self.capture())
        var transcripts: [String] = []
        var notices: [DictationDeliveryNotice] = []
        fixture.coordinator.onTranscript = { text, _, _, notice in
            transcripts.append(text)
            if let notice { notices.append(notice) }
        }
        fixture.coordinator.onDeliveryNotice = { _, notice, _ in notices.append(notice) }
        await fixture.coordinator.startDictation()
        fixture.authority.verifyError = .targetChanged
        await fixture.coordinator.finishDictation()

        #expect(notices == [.notInserted])
        #expect(transcripts == ["Keep this transcript"])
        let original = TranscriptHistoryItem(text: try #require(transcripts.first))
        let oldData = try JSONEncoder().encode(original)
        var item = try JSONDecoder().decode(TranscriptHistoryItem.self, from: oldData)
        #expect(item.deliveryNotice == nil)
        item.deliveryNotice = notices.first
        let saved = try JSONEncoder().encode(item)
        let restored = try JSONDecoder().decode(TranscriptHistoryItem.self, from: saved)
        #expect(restored.text == original.text)
        #expect(restored.deliveryNotice == .notInserted)
        #expect(fixture.pasteboard.changeCount == 0)
        let newer = TranscriptHistoryItem(text: "Newer recording")
        let stale = HUDCopyLastAction.perform(history: [newer, restored], displayedID: restored.id) {
            TranscriptCopyCommit.perform($0.text, using: fixture.pasteboard) {}
        }
        #expect(!stale && fixture.pasteboard.changeCount == 0)
        let copied = HUDCopyLastAction.perform(history: [restored], displayedID: restored.id) {
            TranscriptCopyCommit.perform($0.text, using: fixture.pasteboard) {}
        }
        #expect(copied)
        #expect(fixture.pasteboard.value == original.text)
        #expect(TranscriptHistoryMarkdownFormatter.markdown(for: [restored]).contains("**Not inserted**"))
        #expect(fixture.insertion.values.isEmpty)
        #expect(fixture.authority.verifyCount == 1)
        #expect(fixture.coordinator.timingBuffer.samples.map(\.outcome) == [.failed])
    }

    @Test
    func idleRefreshCannotEraseAStartingTargetOrOutliveAComposeHandoff() async {
        let capture = Self.capture()
        let fixture = DictationCoordinatorFixture(target: capture)
        var cleared: [UUID] = []
        fixture.coordinator.onTargetClear = { cleared.append($0) }
        fixture.engine.suspendStart = true
        let start = Task { await fixture.coordinator.startDictation() }
        while fixture.engine.startContinuation == nil { await Task.yield() }
        #expect(!fixture.coordinator.canRefreshIdleLogo)
        fixture.coordinator.presentLogoIdle()
        #expect(!fixture.coordinator.claimPresentationForCompose())
        #expect(cleared.isEmpty)
        fixture.engine.startContinuation?.resume()
        await start.value
        await fixture.coordinator.finishDictation()
        #expect(fixture.insertion.values.count == 1)
        #expect(!fixture.coordinator.canRefreshIdleLogo)
        #expect(fixture.coordinator.claimPresentationForCompose())
        #expect(fixture.coordinator.canRefreshIdleLogo)
        #expect(cleared == [capture.id])
    }

    @Test
    func targetPinsAtAcceptedCaptureAndClearsOnlyExactTokenAtIdle() async {
        let capture = Self.capture()
        let fixture = DictationCoordinatorFixture(target: capture)
        var pinned: [UUID] = []
        var cleared: [UUID] = []
        fixture.coordinator.onTargetPin = { target, _ in pinned.append(target.id) }
        fixture.coordinator.onTargetClear = { cleared.append($0) }
        await fixture.coordinator.startDictation()
        #expect(pinned == [capture.id])
        await fixture.coordinator.finishDictation()
        #expect(cleared.isEmpty)
        fixture.coordinator.presentLogoIdle()

        #expect(cleared == [capture.id])
        #expect(fixture.insertion.values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } == ["Keep this transcript"])
    }

    private static func capture() -> ApplicationTargetCapture {
        .init(
            process: .init(
                processIdentifier: 88,
                bundleIdentifier: "com.openai.codex",
                bundleURL: URL(fileURLWithPath: "/Applications/Codex.app"),
                incarnation: UUID()
            ),
            identityRevision: 1,
            captureRevision: 1,
            source: .dictation,
            displayName: "Codex"
        )
    }
}

@MainActor
private final class DictationCoordinatorFixture {
    let authority: DictationTargetAuthorityFake
    let permissions = DictationPermissionsFake()
    let engine = DictationEngineFake()
    let audio = DictationAudioFake()
    let insertion = DictationInsertionFake()
    let pasteboard = DictationPasteboardFake()
    let feedback = DictationFeedbackFake()
    let hotkey = DictationHotkeyFake()
    let targetCapability: DictationTargetCapabilityFake
    let arbiter = VoiceSessionArbiter()
    let coordinator: DictationCoordinator
    let personalization: PersonalizationStore
    private let suite = "DictationTests." + UUID().uuidString

    func simulateCursorProgress() {
        targetCapability.selection = NSRange(location: 0, length: 0)
        insertion.afterInsert = { [weak self] in
            guard let self, let text = self.insertion.values.last else { return }
            self.targetCapability.selection = NSRange(location: text.utf16.count, length: 0)
        }
    }

    deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }

    init(
        target: ApplicationTargetCapture?,
        transcript: String = "Keep this transcript",
        hasEditableTarget: Bool = true,
        targetAssessment: DictationTargetCapabilityAssessment? = nil,
        insertionOverride: TextInsertionServing? = nil,
        pasteboardOverride: DictationPasteboardWriting? = nil,
        shortcutSource: HotkeyServing? = nil
    ) {
        let defaults = UserDefaults(suiteName: suite)!
        personalization = PersonalizationStore(defaults: defaults)
        authority = DictationTargetAuthorityFake(target: target)
        targetCapability = DictationTargetCapabilityFake(
            assessment: targetAssessment
                ?? (hasEditableTarget ? .editable(.standardTextRole) : .notEditable(.nonTextRole))
        )
        engine.transcript = transcript
        coordinator = DictationCoordinator(
            hotkeyService: shortcutSource ?? hotkey,
            permissionsService: permissions,
            audioCaptureService: audio,
            transcriptionEngine: engine,
            textInsertionService: insertionOverride ?? insertion,
            hudController: DictationHUDFake(),
            analytics: AnalyticsService(isEnabled: false),
            feedbackService: feedback,
            sessionArbiter: arbiter,
            targetAuthority: authority,
            personalizationStore: personalization,
            pasteboardWriter: pasteboardOverride ?? pasteboard,
            targetCapability: targetCapability,
            hintDefaults: defaults
        )
    }
}

@MainActor
private final class DictationTargetAuthorityFake: ApplicationTargetAuthorizing {
    var target: ApplicationTargetCapture?
    var verifyError: ApplicationTargetAuthorityError?
    var foregroundChecked = false
    var onActivate: ((ApplicationTargetCapture) -> Bool)?
    private(set) var activations: [UUID] = []
    var suspendThenThrow = false
    private var captureSuspended = false
    private var captureContinuation: CheckedContinuation<Void, Never>?
    private(set) var verifyCount = 0
    var suspendVerify = false
    var verifyContinuation: CheckedContinuation<Void, Never>?
    var onVerify: ((Int) -> Void)?
    init(target: ApplicationTargetCapture?) { self.target = target }
    func capture(source: ApplicationTargetCapture.Source) async throws -> ApplicationTargetCapture {
        if suspendThenThrow {
            captureSuspended = true
            await withCheckedContinuation { captureContinuation = $0 }
            throw ApplicationTargetAuthorityError.targetChanged
        }
        guard let target else { throw ApplicationTargetAuthorityError.noExternalTarget }
        return target
    }
    func verify(_ capture: ApplicationTargetCapture) async throws {
        verifyCount += 1
        onVerify?(verifyCount)
        if suspendVerify { await withCheckedContinuation { verifyContinuation = $0 } }
        if let verifyError { throw verifyError }
        if foregroundChecked && !matchesCurrent(capture.process) { throw ApplicationTargetAuthorityError.targetChanged }
    }
    func activate(_ capture: ApplicationTargetCapture) -> Bool {
        activations.append(capture.id)
        return onActivate?(capture) ?? true
    }
    func enrich(processIdentifier: Int32, bundleIdentifier: String?) -> ApplicationProcessIdentity? { nil }
    func enrichCapture(id: UUID, processIdentifier: Int32, bundleIdentifier: String?) -> ApplicationTargetCapture? { nil }
    func matchesCurrent(_ identity: ApplicationProcessIdentity) -> Bool {
        !foregroundChecked || target?.process == identity
    }
    func waitUntilCaptureSuspends() async {
        while !captureSuspended { await Task.yield() }
    }
    func releaseCapture() {
        captureContinuation?.resume()
        captureContinuation = nil
    }
}

private final class DictationInsertionFake: TextInsertionServing {
    enum Event: Equatable {
        case insert(String)
        case pressReturn
    }

    @MainActor private(set) var processes: [ApplicationProcessIdentity] = []
    @MainActor
    func insert(_ text: String, into capture: ApplicationTargetCapture, mode: UnicodeDeliveryMode,
                checkingContinuation: @MainActor (_ postedUTF16Count: Int) async throws -> Void) async throws {
        processes.append(capture.process)
        try await insert(text)
    }
    private(set) var values: [String] = []
    private(set) var events: [Event] = []
    var afterInsert: (@MainActor () -> Void)?
    func insert(_ text: String) async throws {
        values.append(text)
        events.append(.insert(text))
        await afterInsert?()
    }
    func pressReturn(into capture: ApplicationTargetCapture, whileCurrent: @MainActor () -> Bool) async throws {
        guard whileCurrent() else { throw CadenceError.returnSkipped }
        events.append(.pressReturn)
    }
    func deleteLastInsertion() async throws {}
}

@MainActor
private final class DictationTargetCapabilityFake: DictationTargetCapabilityServing {
    var assessment: DictationTargetCapabilityAssessment
    var fieldID: UUID? = UUID()
    var selection: NSRange?
    var cursorTimeouts = 0
    var onRangeRead: (() -> Void)?
    var fieldStillCurrent: () -> Bool = { true }

    init(assessment: DictationTargetCapabilityAssessment) {
        self.assessment = assessment
    }

    func inspectField(for capture: ApplicationTargetCapture) -> DictationFieldInspection {
        if assessment.reason == .secureTextRole { return .secure }
        guard let fieldID else { return .unavailable }
        return .pinned(isCurrent: { [weak self] in
            self?.fieldID == fieldID && self?.fieldStillCurrent() == true
        }, readRange: { [weak self] in
            if let self, self.cursorTimeouts > 0 {
                self.cursorTimeouts -= 1
                throw DictationCursorReadError.timedOut
            }
            let snapshot = self?.selection
            self?.onRangeRead?()
            return snapshot
        })
    }

    func assessFocusedElement(for capture: ApplicationTargetCapture) -> DictationTargetCapabilityAssessment {
        assessment
    }
}

@MainActor
private final class DictationPasteboardFake: DictationPasteboardWriting {
    private(set) var value: String?
    private(set) var changeCount = 0
    func externalCopy(_ text: String) {
        changeCount += 1
        value = text
    }
    var succeeds = true

    func replaceContents(with text: String) -> Bool {
        guard succeeds else { return false }
        changeCount += 1
        value = text
        return true
    }
}

/// These cases have no desktop, microphone, provider or system clipboard access.
@MainActor
struct DictationDestinationTests {
    private static func app(_ pid: Int32, name: String = "Notes") -> ApplicationTargetCapture {
        .init(process: .init(processIdentifier: pid, bundleIdentifier: "com.example.\(name)",
                             bundleURL: URL(fileURLWithPath: "/Applications/\(name).app"),
                             incarnation: UUID(), launchDate: Date(timeIntervalSince1970: Double(pid))),
              identityRevision: Int(pid), captureRevision: Int(pid), source: .dictation, displayName: name)
    }

    @MainActor
    private final class Trip {
        let original = app(10)
        let other = app(20, name: "Mail")
        let initialField = UUID()
        let otherField = UUID()
        let fixture: DictationCoordinatorFixture
        var questions: [DictationDestinationPrompt] = []
        var notices: [DictationDeliveryNotice] = []
        var transcripts: [String] = []
        var response: ((DictationDestinationPrompt) -> Void)?
        var coordinator: DictationCoordinator { fixture.coordinator }

        init(_ words: String = "Meet on Friday") {
            fixture = DictationCoordinatorFixture(target: original, transcript: words)
            fixture.authority.foregroundChecked = true
            fixture.targetCapability.fieldID = initialField
            fixture.targetCapability.selection = NSRange(location: 4, length: 0)
            fixture.insertion.afterInsert = { [weak self] in
                guard let self, let text = fixture.insertion.values.last,
                      let range = fixture.targetCapability.selection else { return }
                fixture.targetCapability.selection = NSRange(location: range.location + text.utf16.count, length: 0)
            }
            fixture.authority.onActivate = { [weak self] capture in
                guard let self, capture == original else { return false }
                focus(original, field: initialField, cursor: 4)
                return true
            }
            coordinator.destinations.onChange = { [weak self] question in
                guard let self, let question else { return }
                questions.append(question)
                if questions.count > 4 { answer(.dismiss, question); return }
                response?(question)
            }
            coordinator.onTranscript = { [weak self] text, _, _, notice in
                self?.transcripts.append(text)
                if let notice { self?.notices.append(notice) }
            }
            coordinator.onDeliveryNotice = { [weak self] _, notice, _ in self?.notices.append(notice) }
        }

        func focus(_ capture: ApplicationTargetCapture, field: UUID?, cursor: Int?) {
            fixture.authority.target = capture
            fixture.targetCapability.fieldID = field
            fixture.targetCapability.selection = cursor.map { NSRange(location: $0, length: 0) }
            coordinator.observedForeground(.init(process: capture.process, displayName: capture.displayName,
                                                 identityRevision: capture.identityRevision,
                                                 presentationRevision: capture.captureRevision, observedAt: Date()))
        }

        func goElsewhere() { focus(other, field: otherField, cursor: 12) }
        func answer(_ action: DictationDestinationPrompt.Action, _ question: DictationDestinationPrompt) {
            coordinator.destinations.respond(action, to: question.id)
        }
    }

    @Test(arguments: ["missing", "twoGaps", "timeout", "earlyPin", "moved", "selection", "invalid",
                      "otherField", "lostOnGap", "secure", "detour", "replacement", "command", "unknown", "afterPost"])
    func onlyAnUninterruptedOriginalCursorCanRecoverSilently(_ scenario: String) async throws {
        let trip = Trip(scenario == "command" ? "Ready press enter" : "Ready")
        let field = trip.fixture.targetCapability
        field.assessment = scenario == "unknown" ? .unknown(.unrecognizedRole) : .editable(.selectedTextSettable)
        if scenario == "command" {
            var config = TranscriptionConfiguration()
            config.pressEnterCommandEnabled = true
            _ = try await trip.coordinator.updateTranscriptionConfiguration(config)
        }
        if scenario == "replacement" { field.selection = NSRange(location: 4, length: 2) }
        if scenario == "earlyPin" { field.cursorTimeouts = 1 }
        trip.response = { [weak trip] question in trip?.answer(.dismiss, question) }
        await trip.coordinator.startDictation()
        let original = NSRange(location: 4, length: 0)
        switch scenario {
        case "timeout": field.cursorTimeouts = 1
        case "invalid": field.selection = NSRange(location: NSNotFound, length: 0)
        case "afterPost": trip.fixture.insertion.afterInsert = { [weak field] in field?.selection = nil }
        default: field.selection = nil
        }
        var reads = 0
        var readsBeforePost: Int?
        let afterPost = trip.fixture.insertion.afterInsert
        trip.fixture.insertion.afterInsert = { [weak field] in
            readsBeforePost = reads
            field?.onRangeRead = nil
            afterPost?()
        }
        field.onRangeRead = { [weak field, weak trip] in
            guard let field, let trip else { return }
            reads += 1
            if scenario == "twoGaps" && reads == 1 { return }
            if scenario == "lostOnGap" { field.fieldID = reads == 1 ? UUID() : trip.initialField }
            if scenario == "afterPost" { return }
            field.selection = original
            if reads == 2 {
                switch scenario {
                case "moved": field.selection = NSRange(location: 12, length: 0)
                case "selection": field.selection = NSRange(location: 4, length: 3)
                case "otherField": field.fieldID = UUID()
                case "secure": field.assessment = .notEditable(.secureTextRole)
                case "detour":
                    trip.goElsewhere()
                    trip.focus(trip.original, field: trip.initialField, cursor: 4)
                default: break
                }
            }
        }
        await trip.coordinator.finishDictation()
        #expect(trip.transcripts.count == 1)
        #expect(trip.fixture.pasteboard.changeCount == 0)
        #expect(trip.questions.isEmpty)
        if ["missing", "twoGaps", "timeout", "earlyPin"].contains(scenario) {
            #expect(readsBeforePost == (scenario == "timeout" ? 2 : scenario == "twoGaps" ? 4 : 3))
            #expect(trip.fixture.insertion.processes == [trip.original.process])
            #expect(trip.notices.last == .cursorAdvanced)
        } else if scenario == "afterPost" {
            #expect(trip.fixture.insertion.events.count == 1)
            #expect(trip.notices.last == .checkEditor)
        } else {
            #expect(trip.fixture.insertion.events.isEmpty)
            #expect(trip.notices.last == .notInserted)
            if ["invalid", "lostOnGap", "command", "replacement", "unknown"].contains(scenario) { #expect(reads == 1) }
        }
    }

    @Test(arguments: ["insert", "copy", "dismiss", "newRecording", "forget", "noEarlyPosition"])
    func anUnreadableCursorOffersOneRecoverableRecording(_ action: String) async throws {
        let trip = Trip()
        let field = trip.fixture.targetCapability
        field.assessment = .editable(.selectedTextSettable)
        var savedSession: String?
        let save = trip.coordinator.onTranscript
        trip.coordinator.onTranscript = { text, session, raw, notice in
            savedSession = session
            save?(text, session, raw, notice)
        }
        if action == "noEarlyPosition" { field.cursorTimeouts = 2 }
        await trip.coordinator.startDictation()
        field.selection = nil
        var finished = false
        let finish = Task {
            await trip.coordinator.finishDictation()
            finished = true
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while trip.questions.isEmpty && !finished && ContinuousClock.now < deadline { await Task.yield() }
        guard let question = trip.questions.first else {
            trip.coordinator.keepPendingDictation()
            await finish.value
            Issue.record("No recovery offered")
            return
        }
        #expect(question.originalName == nil && question.currentTitle == "Insert here")
        #expect(question.currentMenuTitle == "Insert at cursor in Notes")
        #expect(trip.fixture.arbiter.activeKind == nil)
        #expect(trip.fixture.pasteboard.changeCount == 0 && trip.fixture.insertion.events.isEmpty)
        #expect(trip.transcripts == ["Meet on Friday"] && trip.notices.last == .notInserted)
        switch action {
        case "copy": trip.answer(.copy, question)
        case "dismiss": trip.answer(.dismiss, question)
        case "newRecording": await trip.coordinator.startDictation()
        case "forget":
            trip.coordinator.dismissRecovery(for: "unrelated")
            #expect(trip.coordinator.destinations.prompt?.id == question.id)
            trip.coordinator.dismissRecovery(for: savedSession)
            #expect(trip.coordinator.destinations.prompt == nil)
            trip.answer(.copy, question)
        default:
            trip.focus(trip.original, field: UUID(), cursor: 42)
            trip.answer(.current, question)
        }
        await finish.value
        trip.answer(.current, question)
        trip.answer(.copy, question)
        #expect(trip.transcripts == ["Meet on Friday"] && trip.questions.count == 1)
        #expect(trip.fixture.authority.activations.isEmpty)
        #expect(trip.fixture.pasteboard.changeCount == (action == "copy" ? 1 : 0))
        #expect(trip.coordinator.timingBuffer.samples.isEmpty)
        if action == "insert" || action == "noEarlyPosition" {
            #expect(trip.fixture.insertion.processes == [trip.original.process])
            #expect(trip.notices.last == .cursorAdvanced)
        } else {
            #expect(trip.fixture.insertion.events.isEmpty)
            #expect(trip.notices.last == (action == "copy" ? .clipboardOnly : .notInserted))
        }
        if action == "newRecording" {
            #expect(trip.fixture.audio.startCount == 2 && trip.fixture.arbiter.activeKind == .dictation)
            let id = try #require(trip.coordinator.cancellableSessionID)
            await trip.coordinator.cancelDictation(sessionID: id)?.value
        }
        #expect(trip.fixture.arbiter.activeKind == nil)
    }

    @Test(arguments: ["missing", "invalid", "selection", "otherApp", "secure", "lostFocus", "changed", "timeout"])
    func explicitRecoveryRequiresAFreshEmptyCursorInTheNamedApp(_ scenario: String) async {
        let trip = Trip()
        await trip.coordinator.startDictation()
        let field = trip.fixture.targetCapability
        field.selection = nil
        trip.response = { [weak trip, weak field] question in
            guard let trip, let field else { return }
            if trip.questions.count > 1 {
                if scenario == "otherApp" {
                    #expect(question.originalName == nil && question.currentTitle == nil)
                    trip.answer(.current, question)
                }
                trip.answer(.dismiss, question)
                return
            }
            switch scenario {
            case "invalid": field.selection = NSRange(location: NSNotFound, length: 0)
            case "selection": field.selection = NSRange(location: 5, length: 9)
            case "secure": field.assessment = .notEditable(.secureTextRole)
            case "otherApp": trip.goElsewhere()
            case "timeout": field.cursorTimeouts = 1
            case "lostFocus", "changed":
                field.selection = NSRange(location: 8, length: 0)
                field.onRangeRead = { [weak field] in
                    if scenario == "lostFocus" { field?.fieldID = UUID() }
                    else { field?.selection = NSRange(location: 9, length: 0) }
                }
            default: break
            }
            trip.answer(.current, question)
        }
        await trip.coordinator.finishDictation()
        #expect(trip.questions.count == 2)
        #expect(trip.transcripts == ["Meet on Friday"] && trip.notices.last == .notInserted)
        #expect(trip.fixture.authority.activations.isEmpty)
        #expect(trip.fixture.pasteboard.changeCount == 0 && trip.fixture.insertion.events.isEmpty)
    }


    @Test(arguments: [false, true])
    func stayingOrReturningToOriginalCursorIsAutomatic(detour: Bool) async {
        let trip = Trip()
        trip.response = { [weak trip] question in trip?.answer(.dismiss, question) }
        await trip.coordinator.startDictation()
        if detour {
            trip.goElsewhere()
            trip.focus(trip.original, field: trip.initialField, cursor: 4)
        }
        await trip.coordinator.finishDictation()
        #expect(trip.questions.isEmpty)
        #expect(trip.fixture.insertion.processes == [trip.original.process])
        #expect(trip.notices == [.checkEditor, .cursorAdvanced])
        #expect(trip.fixture.pasteboard.changeCount == 0)
        #expect(trip.coordinator.timingBuffer.samples.count == 1)
    }

    @Test(arguments: ["same", "moved", "noEarlyObservation", "otherField"])
    func returningToALateCursorNeedsTheSamePositionAndField(_ scenario: String) async {
        let trip = Trip()
        let field = trip.fixture.targetCapability
        field.selection = nil
        if scenario != "noEarlyObservation" {
            field.onRangeRead = { [weak field] in
                field?.onRangeRead = nil
                field?.selection = NSRange(location: 4, length: 0)
            }
        }
        trip.response = { [weak trip] question in trip?.answer(.dismiss, question) }
        await trip.coordinator.startDictation()
        trip.goElsewhere()
        trip.focus(trip.original, field: scenario == "otherField" ? UUID() : trip.initialField,
                   cursor: scenario == "moved" ? 7 : 4)
        await trip.coordinator.finishDictation()
        #expect(trip.questions.count == (scenario == "same" ? 0 : 1))
        #expect(trip.fixture.insertion.events.count == (scenario == "same" ? 1 : 0))
        #expect(trip.fixture.pasteboard.changeCount == 0)
    }

    @Test(arguments: [DictationDestinationPrompt.Action.current, .original, .copy, .dismiss])
    func otherAppWaitsForOneExplicitChoice(action: DictationDestinationPrompt.Action) async throws {
        let trip = Trip()
        await trip.coordinator.startDictation()
        trip.goElsewhere()
        trip.response = { [weak trip] q in
            guard let trip else { return }
            #expect(trip.fixture.audio.stopCount == 1 && trip.fixture.arbiter.activeKind == nil)
            #expect(trip.fixture.insertion.events.isEmpty && trip.fixture.pasteboard.changeCount == 0)
            #expect(q.originalName == "Notes" && q.currentName == "Mail" && q.canRestoreCursor)
            trip.answer(action, q)
            trip.answer(.current, q)
        }
        await trip.coordinator.finishDictation()
        #expect(trip.questions.count == 1 && trip.transcripts.count == 1)
        #expect(trip.fixture.arbiter.activeKind == nil && trip.coordinator.cancellableSessionID == nil)
        #expect(trip.fixture.authority.activations == (action == .original ? [trip.original.id] : []))
        #expect(trip.coordinator.timingBuffer.samples.isEmpty)
        let destination = action == .original ? trip.original : trip.other
        if action == .current || action == .original {
            #expect(trip.fixture.insertion.processes == [destination.process])
            #expect(trip.notices.last == .cursorAdvanced)
        } else {
            #expect(trip.fixture.insertion.events.isEmpty)
            #expect(trip.notices == (action == .copy ? [.clipboardOnly] : [.notInserted]))
        }
        #expect(trip.fixture.pasteboard.changeCount == (action == .copy ? 1 : 0))
    }

    @Test(arguments: ["otherWindow", "movedCursor", "unreadableOriginal", "relaunch", "selection"])
    func originalChoiceCannotMoveTheCursorOrOverwriteASelection(scenario: String) async {
        let trip = Trip()
        if scenario == "unreadableOriginal" { trip.fixture.targetCapability.selection = nil }
        await trip.coordinator.startDictation()
        trip.goElsewhere()
        trip.fixture.authority.onActivate = { [weak trip] _ in
            guard let trip, scenario != "relaunch" else { return false }
            trip.focus(trip.original, field: scenario == "otherWindow" ? UUID() : trip.initialField,
                       cursor: scenario == "movedCursor" ? 18 : 4)
            if scenario == "selection" { trip.fixture.targetCapability.selection = .init(location: 4, length: 6) }
            return true
        }
        trip.response = { [weak trip] q in
            guard let trip else { return }
            trip.answer(trip.questions.count == 1 ? .original : .dismiss, q)
        }
        await trip.coordinator.finishDictation()
        #expect(trip.questions.count == 2)
        #expect(trip.questions.last?.guidance != nil)
        #expect(trip.fixture.insertion.events.isEmpty && trip.fixture.pasteboard.changeCount == 0)
        #expect(trip.notices == [.notInserted])
    }

    @Test(arguments: ["secure", "selection", "unknown", "button", "missing", "replacedProcess", "focusLost"])
    func currentChoiceRequiresAnEligibleAndStableField(scenario: String) async {
        let trip = Trip()
        await trip.coordinator.startDictation()
        trip.goElsewhere()
        trip.response = { [weak trip] q in
            guard let trip else { return }
            if trip.questions.count > 1 {
                trip.answer(.copy, trip.questions[0]) // stale menu
                trip.answer(.dismiss, q)
                return
            }
            let field = trip.fixture.targetCapability
            switch scenario {
            case "secure": field.assessment = .notEditable(.secureTextRole)
            case "selection": field.selection = .init(location: 9, length: 6)
            case "unknown": field.assessment = .unknown(.unrecognizedRole)
            case "button": field.assessment = .notEditable(.nonTextRole)
            case "missing": field.fieldID = nil
            case "replacedProcess": trip.fixture.authority.target = Self.app(20, name: "Mail")
            case "focusLost": field.fieldStillCurrent = { false }
            default: break
            }
            trip.answer(.current, q)
        }
        await trip.coordinator.finishDictation()
        #expect(trip.questions.count == 2)
        #expect(trip.fixture.insertion.events.isEmpty && trip.fixture.pasteboard.changeCount == 0)
        #expect(trip.transcripts == ["Meet on Friday"] && trip.notices == [.notInserted])
    }

    @Test(arguments: [true, false])
    func chosenAppOwnsItsOwnVocabularyButNeverReceivesReturn(original: Bool) async throws {
        let trip = Trip("Use sea shell press enter")
        var config = TranscriptionConfiguration()
        config.pressEnterCommandEnabled = true
        config.vocabularyText = "[app=com.example.Notes] BlueShell: sea shell\n[app=com.example.Mail] GreenShell: sea shell"
        _ = try await trip.coordinator.updateTranscriptionConfiguration(config)
        await trip.coordinator.startDictation()
        trip.goElsewhere()
        trip.response = { [weak trip] q in trip?.answer(original ? .original : .current, q) }
        await trip.coordinator.finishDictation()
        #expect(trip.fixture.insertion.events == [.insert(original ? "Use BlueShell" : "Use GreenShell")])
        #expect(trip.transcripts == (original ? ["Use BlueShell"] : ["Use GreenShell"]))
    }

    @Test(arguments: ["release", "decode", "movedAfterReturn"])
    func switchDuringDecodingAndChangedReturnNeedConfirmation(stage: String) async throws {
        let trip = Trip()
        trip.fixture.engine.suspendFinish = true
        trip.response = { [weak trip] q in trip?.answer(.dismiss, q) }
        await trip.coordinator.startDictation()
        if stage == "release" { trip.goElsewhere() }
        let finish = Task { await trip.coordinator.finishDictation() }
        let deadline = ContinuousClock.now + .seconds(2)
        while trip.fixture.engine.finishContinuation == nil && ContinuousClock.now < deadline { await Task.yield() }
        let suspended = try #require(trip.fixture.engine.finishContinuation)
        if stage != "release" { trip.goElsewhere() }
        if stage != "decode" {
            trip.focus(trip.original, field: trip.initialField, cursor: stage == "movedAfterReturn" ? 10 : 4)
        }
        suspended.resume()
        await finish.value
        #expect(trip.questions.count == 1 && trip.transcripts.count == 1)
        #expect(trip.fixture.insertion.events.isEmpty && trip.fixture.pasteboard.changeCount == 0)
    }

    @Test
    func missingForegroundOffersNoBlindInsertionAndRefreshesOnFocus() async {
        let trip = Trip()
        await trip.coordinator.startDictation()
        trip.fixture.authority.target = nil
        trip.coordinator.observedForeground(nil)
        trip.response = { [weak trip] question in
            guard let trip else { return }
            if trip.questions.count == 1 {
                #expect(question.currentTitle == nil && question.guidance != nil)
                trip.answer(.current, question)
                #expect(trip.coordinator.destinations.prompt?.id == question.id)
                trip.goElsewhere()
            } else {
                #expect(question.currentTitle == "Insert in Mail")
                trip.answer(.current, question)
            }
        }
        await trip.coordinator.finishDictation()
        #expect(trip.questions.count == 2)
        #expect(trip.fixture.insertion.processes == [trip.other.process])
        #expect(trip.fixture.pasteboard.changeCount == 0)
    }

    @Test
    func movingAgainRefreshesTheLabelAndRejectsTheOldChoice() async {
        let trip = Trip()
        let third = Self.app(30, name: "Drafts")
        await trip.coordinator.startDictation()
        trip.goElsewhere()
        trip.response = { [weak trip] q in
            guard let trip else { return }
            if trip.questions.count == 1 {
                trip.focus(third, field: UUID(), cursor: 8)
                trip.answer(.current, q)
            } else {
                #expect(q.currentName == "Drafts")
                trip.answer(.copy, trip.questions[0])
                trip.answer(.current, q)
            }
        }
        await trip.coordinator.finishDictation()
        #expect(trip.questions.count == 2)
        #expect(trip.fixture.insertion.processes == [third.process])
        #expect(trip.fixture.pasteboard.changeCount == 0)
    }

    @Test
    func originalWithNoRangeReturnsFirstThenWaitsForTheNewCursor() async {
        let trip = Trip()
        trip.fixture.targetCapability.selection = nil
        await trip.coordinator.startDictation()
        trip.goElsewhere()
        trip.response = { [weak trip] q in
            guard let trip else { return }
            #expect(trip.fixture.insertion.values.isEmpty)
            if trip.questions.count == 1 {
                #expect(!q.canRestoreCursor)
                trip.answer(.original, q)
            } else {
                #expect(q.currentName == "Notes" && q.originalName == nil)
                trip.focus(trip.original, field: UUID(), cursor: 13)
                trip.answer(.current, q)
            }
        }
        await trip.coordinator.finishDictation()
        #expect(trip.questions.count == 2)
        #expect(trip.fixture.insertion.processes == [trip.original.process])
        #expect(trip.notices.last == .cursorAdvanced)
    }

    @Test(arguments: ["noRange", "webHint", "readOnlyAfterChoice", "clipboardChanged", "secureAfterChoice"])
    func onlyAnExplicitCopyMayTouchTheClipboardAfterASwitch(scenario: String) async {
        let trip = Trip()
        await trip.coordinator.startDictation()
        trip.goElsewhere()
        let field = trip.fixture.targetCapability
        field.selection = nil
        if scenario == "webHint" { field.assessment = .unknown(.webTextCursorHint) }
        if scenario == "clipboardChanged" { trip.fixture.pasteboard.externalCopy("New clipboard") }
        trip.fixture.authority.onVerify = { _ in
            if scenario == "readOnlyAfterChoice" { field.assessment = .notEditable(.nonTextRole) }
            if scenario == "secureAfterChoice" { field.assessment = .notEditable(.secureTextRole) }
        }
        trip.response = { [weak trip] q in trip?.answer(.current, q) }
        await trip.coordinator.finishDictation()
        let blocked = scenario == "readOnlyAfterChoice" || scenario == "secureAfterChoice"
        #expect(trip.questions.count == 1)
        #expect(trip.fixture.insertion.processes == (blocked ? [] : [trip.other.process]))
        #expect(trip.notices.last == (blocked ? .notInserted : .eventsPosted))
        #expect(trip.fixture.pasteboard.changeCount == (scenario == "clipboardChanged" ? 1 : 0))
        #expect(trip.fixture.pasteboard.value == (scenario == "clipboardChanged" ? "New clipboard" : nil))
    }

    @Test
    func failedOrPartialTypingNeverPresentsAnotherDestination() async {
        let trip = Trip()
        await trip.coordinator.startDictation()
        trip.goElsewhere()
        trip.fixture.insertion.afterInsert = { [weak trip] in
            guard let trip else { return }
            trip.focus(trip.original, field: trip.initialField, cursor: 4)
        }
        trip.response = { [weak trip] q in trip?.answer(.current, q) }
        await trip.coordinator.finishDictation()
        #expect(trip.questions.count == 1)
        #expect(trip.transcripts.count == 1 && trip.notices.last == .checkEditor)
        #expect(trip.fixture.insertion.processes == [trip.other.process])
        #expect(trip.fixture.pasteboard.changeCount == 0)
    }

    @Test
    func unansweredChoiceExpiresAndCannotBeRevived() async {
        let trip = Trip()
        trip.goElsewhere()
        let chooser = DictationDestinationChooser(lifetime: .milliseconds(40))
        var offered: DictationDestinationPrompt?
        chooser.onChange = { if let question = $0 { offered = question } }
        let answer = await chooser.choose(original: trip.original, pin: nil, authority: trip.fixture.authority,
                                          capability: trip.fixture.targetCapability)
        if case .keep = answer {} else { Issue.record("Expired offer was accepted") }
        if let offered { chooser.respond(.original, to: offered.id) }
        #expect(offered != nil && chooser.prompt == nil)
        #expect(trip.fixture.authority.activations.isEmpty)
    }

    @Test(arguments: ["newRecording", "lock", "cancel"])
    func pendingChoiceCannotOutliveItsRecording(stop: String) async throws {
        let trip = Trip()
        await trip.coordinator.startDictation()
        trip.goElsewhere()
        let finish = Task { await trip.coordinator.finishDictation() }
        let deadline = ContinuousClock.now + .seconds(2)
        while trip.questions.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
        let stale = try #require(trip.questions.first)
        if stop == "newRecording" { await trip.coordinator.startDictation() }
        else if stop == "cancel" { finish.cancel() }
        else { trip.coordinator.keepPendingDictation() }
        await finish.value
        trip.answer(.current, stale)
        trip.answer(.copy, stale)
        #expect(trip.transcripts == ["Meet on Friday"] && trip.notices == [.notInserted])
        #expect(trip.fixture.insertion.events.isEmpty && trip.fixture.pasteboard.changeCount == 0)
        #expect(trip.coordinator.destinations.prompt == nil)
        if stop == "newRecording" {
            #expect(trip.fixture.audio.startCount == 2 && trip.fixture.arbiter.activeKind == .dictation)
            let id = try #require(trip.coordinator.cancellableSessionID)
            await trip.coordinator.cancelDictation(sessionID: id)?.value
        }
        #expect(trip.fixture.arbiter.activeKind == nil)
    }
}

struct DictationEarlyDecodeTests {
    @MainActor
    @Test(arguments: ["missing", "futureOfflineModel", "mediumEnglish", "largeV3"])
    func restoredModelAndDictionarySurviveMigrationAndUnrelatedEdits(_ choice: String) throws {
        let suite = "Cadence.restoredSpeech." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let stored: String? = choice == "missing" ? nil : choice
        if let stored { defaults.set(stored, forKey: "FlowState.whisperModel") }
        let custom = "Café: Cafe\u{301}\nSynth 🪴: SYNTHETIC\nカデンス: Cadence"
        defaults.set(custom, forKey: "FlowState.vocabularyText")
        defaults.set(true, forKey: "FlowState.livePreviewEnabled")
        defaults.set(true, forKey: "Cadence.pressEnterCommandEnabled")
        defaults.set("send now", forKey: "Cadence.pressEnterCommandPhrase")
        let first = AppModel.loadConfiguration(defaults: defaults)
        let expected = WhisperModelOption(rawValue: choice) ?? .baseEnglish
        #expect(first.model == expected)
        #expect(first.livePreviewEnabled && first.vocabularyText.utf8.elementsEqual(custom.utf8))
        #expect(defaults.bool(forKey: "FlowState.didMigrateToFastDefaults"))
        #expect(defaults.bool(forKey: "FlowState.didUndoLivePreviewDefault.v1"))
        var next = first
        next.trimSilence.toggle()
        AppModel.persist(configuration: next, replacing: first, defaults: defaults)
        #expect(defaults.string(forKey: "FlowState.whisperModel") == stored)
        let restored = AppModel.loadConfiguration(defaults: defaults)
        #expect(restored == next && restored.vocabularyText.utf8.elementsEqual(custom.utf8))
        if choice == "mediumEnglish" { #expect(restored.model.recognitionModel == .smallEnglish) }
        let meeting = AppModel.meetingCaptureTranscriptionConfiguration(from: restored)
        #expect(meeting.model == .baseEnglish && !meeting.pressEnterCommandEnabled)
        #expect(restored.pressEnterCommandEnabled && restored.pressEnterCommandPhrase == "send now")
        #expect(defaults.string(forKey: "FlowState.whisperModel") == stored)
    }

    @Test
    func cachedModelRequiresCompleteSelectedPayload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("models/argmaxinc/whisperkit-coreml/openai_whisper-base.en")
        func cached(_ model: WhisperModelOption) -> URL? {
            WhisperKitTranscriptionEngine.cachedModelFolder(for: model, in: root)
        }
        #expect(cached(.baseEnglish) == nil)
        for component in ["AudioEncoder", "TextDecoder", "MelSpectrogram"] {
            let compiled = folder.appendingPathComponent("\(component).mlmodelc")
            let weights = compiled.appendingPathComponent("weights")
            try FileManager.default.createDirectory(at: weights, withIntermediateDirectories: true)
            try Data([1]).write(to: weights.appendingPathComponent("weight.bin"))
            try Data([1]).write(to: compiled.appendingPathComponent("coremldata.bin"))
        }
        try Data([1]).write(to: folder.appendingPathComponent("config.json"))
        let generation = folder.appendingPathComponent("generation_config.json")
        try Data().write(to: generation)
        #expect(cached(.baseEnglish) == nil)
        try Data([1]).write(to: generation)
        #expect(cached(.baseEnglish)?.path == folder.path)
        #expect(cached(.tinyEnglish) == nil)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("TextDecoder.mlmodelc/weights/weight.bin"))
        #expect(cached(.baseEnglish) == nil)
    }

    private let metrics = AudioCaptureSessionMetrics(
        duration: 1, frameCount: 16_000, sampleRate: 16_000, speechDetected: true,
        speechFrameCount: 12_000, peakLevel: 0.5
    )
    @MainActor @Test
    func quietPreparationIsAnExplicitLocalPreferenceIndependentOfCaptions() throws {
        let suite = "Cadence.quietPreparation." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("largeV3", forKey: "FlowState.whisperModel")
        defaults.set("beamSearch", forKey: "FlowState.decodingMode")
        var config = AppModel.loadConfiguration(defaults: defaults)
        #expect(config.model.displayName == "Large v3 Turbo")
        #expect(config.speechPauseBehavior == .wait)
        for behavior in [SpeechPauseBehavior.prepare, .preview, .wait] {
            let previous = config
            config.speechPauseBehavior = behavior
            AppModel.persist(configuration: config, replacing: previous, defaults: defaults)
            let restored = AppModel.loadConfiguration(defaults: defaults)
            #expect(restored == config)
            #expect(restored.livePreviewEnabled == (behavior == .preview))
            #expect(restored.canPrepareLargeSpeech == (behavior != .wait))
            #expect(restored.decodingMode == .beamSearch)
            let meeting = AppModel.meetingCaptureTranscriptionConfiguration(from: restored)
            #expect(meeting.model == .baseEnglish && !meeting.prepareLargeSpeechDuringPauses)
        }
    }

    private var quietSettings: TranscriptionConfiguration {
        .init(model: .largeV3, decodingMode: .beamSearch, prepareLargeSpeechDuringPauses: true)
    }

    private func sampleChunk(_ samples: [Float]) -> AudioChunk {
        .init(samples: samples, frameCount: samples.count, sampleRate: 16_000)
    }

    private var largeTurn: [Float] {
        [Float](repeating: 0.2, count: 24_000) + [Float](repeating: 0, count: 2_560)
    }

    @Test(arguments: [false, true])
    func quietPreparationOnBothShortcutsKeepsOneFullLocalResult(compose: Bool) async throws {
        let spy = DecodeSpy()
        let dictation = WhisperKitTranscriptionEngine(startup: .dictation) { try await spy.decode($0) }
        try await dictation.updateConfiguration(quietSettings)
        let engine = compose
            ? WhisperKitTranscriptionEngine(isComposeEngine: true, dictationSource: dictation)
            : dictation
        try await engine.updateConfiguration(quietSettings)
        try await engine.startSession()
        await engine.appendAudio(sampleChunk(Array(largeTurn.dropLast(1))))
        await engine.appendAudio(sampleChunk([0]))
        #expect(await engine.previewTranscript() == nil)
        let tail = [Float](repeating: 0, count: 52_000)
        for _ in 0..<4 { await engine.appendAudio(sampleChunk(Array(tail.prefix(13_000)))) }
        let finished = try await engine.finishSession(metrics: metrics)
        #expect(finished.reusedPreview && finished.cleanedText == "Early draft")
        let input = TranscriptionAudioPreprocessor.preprocessWithOffset(
            largeTurn + tail, configuration: quietSettings, preserveOpening: true
        )
        #expect(await spy.inputs == [input.samples])
        #expect(await dictation.isPrepared())
        if compose { #expect(!(await engine.isPrepared())) }
    }

    @Test
    func quietPreparationWaitsForTheCompleteRollingTrimPadding() async throws {
        let spy = DecodeSpy()
        let engine = WhisperKitTranscriptionEngine(startup: .dictation) { try await spy.decode($0) }
        try await engine.updateConfiguration(quietSettings)
        try await engine.startSession()
        var audio = largeTurn
        // Each 10 ms block looks quiet by itself. The rolling trim also
        // sees the louder window that straddles their shared boundary.
        audio[24_040] = 0.9
        audio[24_160] = 0.9
        let initial = TranscriptionAudioPreprocessor.preprocessWithOffset(
            audio, configuration: quietSettings, preserveOpening: true
        )
        #expect(initial.samples.count == audio.count)
        await engine.appendAudio(sampleChunk(audio))
        let more = [Float](repeating: 0, count: 320)
        await engine.appendAudio(sampleChunk(more))
        let final = TranscriptionAudioPreprocessor.preprocessWithOffset(
            audio + more, configuration: quietSettings, preserveOpening: true
        )
        #expect(final.samples.count > audio.count)
        let result = try await engine.finishSession(metrics: metrics)
        #expect(result.reusedPreview)
        #expect(await spy.inputs == [final.samples])
    }

    @Test(arguments: [false, true])
    func quietPreparationStopsWhenSpeechResumesAndKeepsTheCorrection(compose: Bool) async throws {
        let hold = AsyncStream<Void>.makeStream()
        defer { hold.continuation.finish() }
        let spy = SlowDecoder(holdFirst: hold.stream)
        let engine = WhisperKitTranscriptionEngine(isComposeEngine: compose, startup: compose ? .standard : .dictation) {
            try await spy.decode($0)
        }
        try await engine.updateConfiguration(quietSettings)
        try await engine.startSession()
        await engine.appendAudio(sampleChunk(largeTurn))
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await spy.started == 0, ContinuousClock.now < deadline { await Task.yield() }
        try #require(await spy.started == 1)
        await engine.appendAudio(sampleChunk([Float](repeating: 0.4, count: 320)))
        while await spy.active > 0, ContinuousClock.now < deadline { await Task.yield() }
        #expect(await spy.active == 0)
        let final = try await engine.finishSession(metrics: metrics)
        #expect(!final.reusedPreview && final.cleanedText == "Second")
        #expect(await spy.maximum == 1)
    }

    @Test(arguments: ["disabled", "base", "short", "untrimmed", "tooLong", "meeting", "noSpeech", "backlog"])
    func quietPreparationRequiresAnEligibleFullTurn(_ reason: String) async throws {
        let spy = DecodeSpy()
        var settings = quietSettings
        var samples = largeTurn
        switch reason {
        case "disabled": settings.speechPauseBehavior = .wait
        case "base": settings.model = .baseEnglish
        case "short": samples = speech.samples
        case "untrimmed": settings.trimSilence = false
        case "tooLong": samples += [Float](repeating: 0, count: 480_000)
        case "noSpeech": samples = [Float](repeating: 0, count: 42_000)
        default: break
        }
        let engine = WhisperKitTranscriptionEngine(startup: reason == "meeting" ? .liveMeeting : .dictation) {
            try await spy.decode($0)
        }
        try await engine.updateConfiguration(settings)
        try await engine.startSession()
        var chunks = [sampleChunk(samples)]
        if reason == "backlog" { chunks.append(sampleChunk([Float](repeating: 0.8, count: 320))) }
        await engine.appendQueuedAudio(chunks)
        #expect(await engine.previewTranscript() == nil)
        let final = try await engine.finishSession(metrics: metrics)
        #expect(!final.reusedPreview)
        #expect(await spy.count == 1)
    }

    @Test
    func aQuietResultCannotOverrideTheFinalSpeechGate() async throws {
        let spy = DecodeSpy()
        let engine = WhisperKitTranscriptionEngine(startup: .dictation) { try await spy.decode($0) }
        try await engine.updateConfiguration(quietSettings)
        try await engine.startSession()
        await engine.appendAudio(sampleChunk(largeTurn))
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await spy.count == 0, ContinuousClock.now < deadline { await Task.yield() }
        try #require(await spy.count == 1)
        let noSpeech = AudioCaptureSessionMetrics(
            duration: 1.66, frameCount: largeTurn.count, sampleRate: 16_000,
            speechDetected: false, speechFrameCount: 0, peakLevel: 0
        )
        do {
            _ = try await engine.finishSession(metrics: noSpeech)
            Issue.record("A tentative transcript escaped a failed speech gate")
        } catch WhisperEngineError.emptyAudio {}
        try await engine.startSession()
        await engine.appendAudio(speech)
        let next = try await engine.finishSession(metrics: metrics)
        #expect(!next.reusedPreview && next.cleanedText == "Final correction")
    }

    @Test(arguments: ["settings", "cancel", "retry", "quietCorrection"])
    func quietPreparationFallbackAlwaysUsesTheCompleteCurrentInput(_ reason: String) async throws {
        let spy = DecodeSpy(failFirst: reason == "retry")
        let engine = WhisperKitTranscriptionEngine(startup: .dictation) { try await spy.decode($0) }
        var settings = quietSettings
        try await engine.updateConfiguration(settings)
        try await engine.startSession()
        await engine.appendAudio(sampleChunk(largeTurn))
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await spy.count == 0, ContinuousClock.now < deadline { await Task.yield() }
        try #require(await spy.count == 1)
        var recorded = largeTurn
        if reason == "settings" {
            settings.speechPauseBehavior = .wait
            try await engine.updateConfiguration(settings)
        } else if reason == "cancel" {
            await engine.cancelSession()
            try await engine.startSession()
            recorded = speech.samples
            await engine.appendAudio(speech)
        } else if reason == "quietCorrection" {
            // A short new sound can straddle a scheduler window. Final trim
            // must still check every retained sample even without a VAD hit.
            let addition = [Float](repeating: 0, count: 152) + [0.9, 0.9]
            recorded += addition
            await engine.appendAudio(sampleChunk(addition))
        }
        let final = try await engine.finishSession(metrics: metrics)
        #expect(!final.reusedPreview && final.cleanedText == "Final correction")
        let expected = TranscriptionAudioPreprocessor.preprocessWithOffset(
            recorded, configuration: settings, preserveOpening: true
        )
        #expect(await spy.inputs.last == expected.samples)
        #expect(await spy.count == 2)
    }

    @Test
    func appendedSilenceRequiresTrimPaddingAndAnUnchangedTrailingWindow() {
        let prefix = [Float](repeating: 0.3, count: 12_000)
        let settings = TranscriptionConfiguration()
        for padding in [0, 159, 160, 2_399, 2_400, 2_560, 4_000] {
            let samples = prefix + [Float](repeating: 0, count: padding)
            let prior = TranscriptionAudioPreprocessor.preprocessWithOffset(samples, configuration: settings)
            let end = prior.leadingFrames + prior.samples.count
            let extended = samples + [Float](repeating: 0, count: 800)
            let reusable = TranscriptionAudioPreprocessor.preservesTrimmedInput(
                extended, originalCount: samples.count, retainedEnd: end)
            if reusable {
                let full = TranscriptionAudioPreprocessor.preprocessWithOffset(extended, configuration: settings)
                #expect(prior.samples == full.samples)
                #expect(prior.leadingFrames == full.leadingFrames)
            }
            if padding == 4_000 { #expect(reusable) }
            if padding < 2_400 { #expect(!reusable) }
            let withNoise = extended + [0.00001]
            let noisyReuse = TranscriptionAudioPreprocessor.preservesTrimmedInput(
                withNoise, originalCount: samples.count, retainedEnd: end)
            if noisyReuse {
                let full = TranscriptionAudioPreprocessor.preprocessWithOffset(withNoise, configuration: settings)
                #expect(prior.samples == full.samples && prior.leadingFrames == full.leadingFrames)
            }
            if padding == 4_000 { #expect(noisyReuse) }
            #expect(!TranscriptionAudioPreprocessor.preservesTrimmedInput(
                extended, originalCount: samples.count, retainedEnd: samples.count))
        }
    }

    @Test
    func longPauseWorkIsPacedAndCannotDiscardNewAudio() async throws {
        let spy = DecodeSpy()
        let engine = WhisperKitTranscriptionEngine { try await spy.decode($0) }
        try await engine.updateConfiguration(.init(livePreviewEnabled: true))
        try await engine.startSession()
        func append(_ seconds: Int, _ level: Float) async {
            let count = seconds * 16_000
            await engine.appendAudio(.init(samples: Array(repeating: level, count: count),
                                           frameCount: count, sampleRate: 16_000))
        }
        await append(13, 0.2)
        #expect(await engine.previewTranscript()?.composedText == "Early draft")
        await append(1, 0.4)
        #expect(await engine.previewTranscript() == nil)
        await append(5, 0.6)
        #expect(await engine.previewTranscript()?.composedText == "Final correction")
        await append(12, 0.8)
        let excerpt = await engine.previewTranscript()
        #expect(excerpt?.isExcerpt == true && excerpt?.confirmedText == "")
        await append(1, 0.3)
        #expect(await engine.previewTranscript() == nil)
        await append(4, 0.4)
        #expect(await engine.previewTranscript()?.isExcerpt == true)
        await append(1, 0.7)
        let result = try await engine.finishSession(metrics: metrics)
        #expect(!result.reusedPreview)
        let lengths = await spy.sampleCounts
        #expect(lengths == [13, 19, 12, 12, 37].map { $0 * 16_000 })
    }

    @Test(arguments: [false, true])
    func longPauseMayReuseOnlyTheCompleteRecording(correction: Bool) async throws {
        let spy = DecodeSpy()
        let engine = WhisperKitTranscriptionEngine { try await spy.decode($0) }
        try await engine.updateConfiguration(.init(livePreviewEnabled: true))
        try await engine.startSession()
        let quiet = (0..<8_000).map { Float($0 % 23 - 11) * 0.0001 }
        let audio = [Float](repeating: 0.4, count: 312_000) + quiet
        await engine.appendAudio(.init(samples: audio, frameCount: audio.count, sampleRate: 16_000))
        #expect(await engine.previewTranscript() != nil)
        let tail = correction ? [Float](repeating: 0.5, count: 320) : Array(quiet.prefix(320))
        let extended = audio + tail
        let settings = TranscriptionConfiguration(livePreviewEnabled: true)
        let prior = TranscriptionAudioPreprocessor.preprocessWithOffset(audio, configuration: settings)
        let start = ContinuousClock.now
        let full = TranscriptionAudioPreprocessor.preprocessWithOffset(extended, configuration: settings)
        let scanStart = ContinuousClock.now
        let unchanged = TranscriptionAudioPreprocessor.preservesTrimmedInput(
            extended, originalCount: audio.count, retainedEnd: prior.leadingFrames + prior.samples.count)
        let scanElapsed = scanStart.duration(to: .now)
        if !correction { print("Quiet tail full=\(start.duration(to: scanStart)) check=\(scanElapsed)") }
        #expect(unchanged == !correction)
        #expect(unchanged == (prior.samples == full.samples && prior.leadingFrames == full.leadingFrames))
        await engine.appendAudio(.init(samples: tail, frameCount: tail.count, sampleRate: 16_000))
        let result = try await engine.finishSession(metrics: metrics)
        #expect(result.reusedPreview == !correction)
        #expect(await spy.count == (correction ? 2 : 1))
    }

    private let speech = AudioChunk(
        samples: Array(repeating: 0.4, count: 12_000) + Array(repeating: 0, count: 4_000),
        frameCount: 16_000, sampleRate: 16_000
    )

    @Test
    func cachedPreviewCannotConfirmItsOwnTextOrHideAChangedCaption() {
        let first = UUID(), next = UUID()
        let initial = PreviewTranscript(confirmedText: "", unconfirmedText: "Go go Thursday", hypothesisID: first)
        let cached = initial.updating(with: "Go go Thursday", hypothesisID: first)
        #expect(cached.confirmedText.isEmpty)
        let independent = cached.updating(with: "Go go Friday", hypothesisID: next)
        #expect(independent.confirmedText == "Go go")
        #expect(independent.retainedPrefix(in: "Go Friday") == false)
        let edited = independent.updating(with: "Go now Friday", hypothesisID: next)
        #expect(edited.confirmedText.isEmpty && edited.composedText == "Go now Friday")
    }

    @Test
    func aQueuedCorrectionRetiresThePauseInsideThatBatch() async throws {
        let spy = DecodeSpy()
        let engine = WhisperKitTranscriptionEngine(isComposeEngine: true) { try await spy.decode($0) }
        try await engine.updateConfiguration(.init(livePreviewEnabled: true))
        try await engine.startSession()
        await engine.appendQueuedAudio([
            speech,
            .init(samples: Array(repeating: 0, count: 4_000), frameCount: 4_000, sampleRate: 16_000),
            .init(samples: Array(repeating: 0.5, count: 1_600), frameCount: 1_600, sampleRate: 16_000)
        ])
        let final = try await engine.finishSession(metrics: metrics)
        #expect(!final.reusedPreview)
        #expect(await spy.count == 1)
    }

    @Test
    func identicalDecoderInputReusesWorkEvenWithExtraTrailingSilence() async throws {
        let spy = DecodeSpy()
        let engine = WhisperKitTranscriptionEngine { try await spy.decode($0) }
        try await engine.updateConfiguration(.init(livePreviewEnabled: true))
        try await engine.startSession()
        await engine.appendAudio(speech)
        #expect(await engine.previewTranscript()?.unconfirmedText == "Early draft")
        await engine.appendAudio(.init(samples: Array(repeating: 0, count: 800), frameCount: 800, sampleRate: 16_000))
        let result = try await engine.finishSession(metrics: metrics)
        #expect(result.reusedPreview)
        #expect(result.cleanedText == "Early draft")
        #expect(await spy.count == 1)
    }

    @Test
    func spellingEditReusesAudioAndKeepsAnInFlightFinal() async throws {
        let spy = DecodeSpy()
        let engine = WhisperKitTranscriptionEngine { try await spy.decode($0) }
        try await engine.updateConfiguration(.init(livePreviewEnabled: true))
        try await engine.startSession()
        await engine.appendAudio(speech)
        #expect(await engine.previewTranscript()?.composedText == "Early draft")
        let revised = TranscriptionConfiguration(livePreviewEnabled: true, vocabularyText: "EARLY: early")
        try await engine.updateConfiguration(revised)
        let result = try await engine.finishSession(metrics: metrics)
        #expect(result.reusedPreview)
        #expect(await spy.count == 1)
        #expect(VocabularyPostProcessor.apply(to: result.cleanedText, configuration: revised) == "EARLY draft")

        let slow = SlowDecoder()
        let finalEngine = WhisperKitTranscriptionEngine { try await slow.decode($0) }
        try await finalEngine.startSession()
        await finalEngine.appendAudio(speech)
        let final = Task { try await finalEngine.finishSession(metrics: metrics) }
        while await slow.started == 0 { await Task.yield() }
        try await finalEngine.updateConfiguration(.init(vocabularyText: "Updated"))
        let completed = try await final.value
        #expect(completed.cleanedText == "First")
        #expect(await slow.started == 1)
    }

    @Test
    func newSpeechOrChangedConfigurationForcesAFullPass() async throws {
        for changesAudio in [true, false] {
            let spy = DecodeSpy()
            let engine = WhisperKitTranscriptionEngine { try await spy.decode($0) }
            try await engine.updateConfiguration(.init(livePreviewEnabled: true))
            try await engine.startSession()
            await engine.appendAudio(speech)
            #expect(await engine.previewTranscript() != nil)
            if changesAudio {
                await engine.appendAudio(.init(samples: Array(repeating: 0.8, count: 320), frameCount: 320, sampleRate: 16_000))
            } else {
                try await engine.updateConfiguration(.init(decodingMode: .beamSearch, livePreviewEnabled: true))
            }
            let result = try await engine.finishSession(metrics: metrics)
            #expect(!result.reusedPreview)
            #expect(result.cleanedText == "Final correction")
            #expect(await spy.count == 2)
        }
    }

    @Test
    func disabledPreviewAndCancelledSessionsDoNotReuseSpeech() async throws {
        let spy = DecodeSpy()
        let engine = WhisperKitTranscriptionEngine { try await spy.decode($0) }
        try await engine.startSession()
        await engine.appendAudio(speech)
        #expect(await engine.previewTranscript() == nil)
        #expect(await spy.count == 0)
        try await engine.updateConfiguration(.init(livePreviewEnabled: true))
        #expect(await engine.previewTranscript() != nil)
        await engine.cancelSession()
        try await engine.startSession()
        await engine.appendAudio(speech)
        let result = try await engine.finishSession(metrics: metrics)
        #expect(!result.reusedPreview)
        #expect(result.cleanedText == "Final correction")
    }

    @Test
    func failedEarlyPassStillUsesTheNormalFinalPath() async throws {
        let spy = DecodeSpy(failFirst: true)
        let engine = WhisperKitTranscriptionEngine { try await spy.decode($0) }
        try await engine.updateConfiguration(.init(livePreviewEnabled: true))
        try await engine.startSession()
        await engine.appendAudio(speech)
        #expect(await engine.previewTranscript() == nil)
        let result = try await engine.finishSession(metrics: metrics)
        #expect(!result.reusedPreview)
        #expect(result.cleanedText == "Final correction")
    }

    @Test
    func replacingAnInFlightFinalNeverOverlapsDecoderWork() async throws {
        let spy = SlowDecoder()
        let engine = WhisperKitTranscriptionEngine { try await spy.decode($0) }
        try await engine.startSession()
        await engine.appendAudio(speech)
        let first = Task { try await engine.finishSession(metrics: metrics) }
        while await spy.started == 0 { await Task.yield() }
        try await engine.startSession()
        await engine.appendAudio(speech)
        let next = try await engine.finishSession(metrics: metrics)
        #expect(next.cleanedText == "Second")
        #expect(await spy.maximum == 1)
        await #expect(throws: CancellationError.self) { try await first.value }
    }

    @Test
    func composeUsesTheWarmDictationModelButOwnsItsAudioAndPreview() async throws {
        let spy = DecodeSpy()
        let dictation = WhisperKitTranscriptionEngine(startup: .dictation) { try await spy.decode($0) }
        let compose = WhisperKitTranscriptionEngine(isComposeEngine: true, dictationSource: dictation)
        let settings = TranscriptionConfiguration(trimSilence: false, livePreviewEnabled: true)
        try await dictation.updateConfiguration(settings)
        try await compose.updateConfiguration(settings)
        try await dictation.startSession()
        await dictation.appendAudio(speech)
        #expect(await dictation.previewTranscript()?.composedText == "Early draft")

        try await compose.startSession()
        #expect(await compose.isPrepared())
        #if DEBUG
        let warmed = await dictation.preparedModelID
        #expect(warmed != nil)
        #expect(await compose.preparedModelID == warmed)
        #endif
        await compose.appendAudio(speech)
        await compose.appendAudio(speech)
        let draft = try await compose.finishSession(metrics: metrics)
        #expect(draft.cleanedText == "Final correction")
        #expect(!draft.reusedPreview)
        #expect(!(await compose.isPrepared()))
        #expect(await dictation.isPrepared())
        let original = try await dictation.finishSession(metrics: metrics)
        #expect(original.reusedPreview)
        #expect(original.cleanedText == "Early draft")
        // The two-second Compose turn alone receives the decoder lead-in.
        // Verify every sample so one session cannot borrow another's audio.
        let first = TranscriptionAudioPreprocessor.preprocess(speech.samples, configuration: settings)
        let second = TranscriptionAudioPreprocessor.preprocess(speech.samples + speech.samples, configuration: settings)
        let inputs = await spy.inputs
        try #require(inputs.count == 2)
        #expect(inputs[0].elementsEqual(first))
        #expect(inputs[1].count == 5_120 + second.count)
        #expect(inputs[1].prefix(5_120).allSatisfy { $0 == 0 })
        #expect(inputs[1].dropFirst(5_120).elementsEqual(second))
    }

    @Test
    func switchingShortcutsDrainsOnePredictionBeforeStartingTheNext() async throws {
        let spy = SlowDecoder()
        let dictation = WhisperKitTranscriptionEngine(startup: .dictation) { try await spy.decode($0) }
        let compose = WhisperKitTranscriptionEngine(isComposeEngine: true, dictationSource: dictation)
        try await compose.startSession()
        await compose.appendAudio(speech)
        let discarded = Task { try await compose.finishSession(metrics: metrics) }
        while await spy.started == 0 { await Task.yield() }
        await compose.cancelSession()
        #expect(!(await compose.isPrepared()))
        try await dictation.startSession()
        await dictation.appendAudio(speech)
        let result = try await dictation.finishSession(metrics: metrics)
        #expect(result.cleanedText == "Second")
        #expect(await spy.maximum == 1)
        await #expect(throws: CancellationError.self) { try await discarded.value }
    }

    @Test
    func composeReleasesItsBorrowOnFailureAndCanUseTheSameModelAgain() async throws {
        let spy = DecodeSpy(failFirst: true)
        let dictation = WhisperKitTranscriptionEngine(startup: .dictation) { try await spy.decode($0) }
        let compose = WhisperKitTranscriptionEngine(isComposeEngine: true, dictationSource: dictation)
        try await compose.startSession()
        await compose.appendAudio(speech)
        await #expect(throws: WhisperEngineError.noTranscript) { try await compose.finishSession(metrics: metrics) }
        #expect(!(await compose.isPrepared()))
        try await compose.startSession()
        await compose.appendAudio(speech)
        let result = try await compose.finishSession(metrics: metrics)
        #expect(result.cleanedText == "Final correction")
        #expect(await spy.count == 2)
    }

    @Test
    func aChangedModelRevokesTheBorrowWithoutReconfiguringDictation() async throws {
        let dictation = WhisperKitTranscriptionEngine(startup: .dictation) { _ in "Dictated" }
        let compose = WhisperKitTranscriptionEngine(isComposeEngine: true, dictationSource: dictation)
        try await compose.startSession()
        #expect(await compose.isPrepared())
        try await compose.updateConfiguration(.init(model: .smallEnglish))
        #expect(!(await compose.isPrepared()))
        #expect(await dictation.isPrepared())
        await compose.cancelSession()
        try await compose.updateConfiguration(.init(model: .baseEnglish))
        try await compose.startSession()
        await compose.appendAudio(speech)
        let restored = try await compose.finishSession(metrics: metrics)
        #expect(restored.cleanedText == "Dictated")
    }

    #if DEBUG
    @Test
    func retiringAQueuedRecordingSkipsItsModelCall() async throws {
        let release = AsyncStream.makeStream(of: Void.self)
        defer { release.continuation.finish() }
        let spy = SlowDecoder(holdFirst: release.stream)
        let dictation = WhisperKitTranscriptionEngine(startup: .dictation) { try await spy.decode($0) }
        let compose = WhisperKitTranscriptionEngine(isComposeEngine: true, dictationSource: dictation)
        try await dictation.startSession()
        await dictation.appendAudio(speech)
        let first = Task { try await dictation.finishSession(metrics: metrics) }
        while await spy.started == 0 { await Task.yield() }
        try await compose.startSession()
        await compose.appendAudio(speech)
        let queued = Task { try await compose.finishSession(metrics: metrics) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await compose.hasPendingPrediction), ContinuousClock.now < deadline { await Task.yield() }
        #expect(await compose.hasPendingPrediction)
        await compose.cancelSession()
        release.continuation.finish()
        let original = try await first.value
        #expect(original.cleanedText == "First")
        await #expect(throws: CancellationError.self) { try await queued.value }
        #expect(await spy.started == 1)
    }
    #endif

    private actor SlowDecoder {
        let holdFirst: AsyncStream<Void>?
        init(holdFirst: AsyncStream<Void>? = nil) { self.holdFirst = holdFirst }

        var started = 0
        var maximum = 0
        var active = 0
        func decode(_ samples: [Float]) async throws -> String {
            started += 1
            active += 1
            defer { active -= 1 }
            maximum = max(maximum, active)
            if started == 1 {
                if let holdFirst {
                    for await _ in holdFirst { break }
                } else {
                    try await Task.sleep(for: .milliseconds(150))
                }
                return "First"
            }
            return "Second"
        }
    }

    private actor DecodeSpy {
        private(set) var inputs: [[Float]] = []
        var sampleCounts: [Int] { inputs.map(\.count) }
        private(set) var count = 0
        let failFirst: Bool
        init(failFirst: Bool = false) { self.failFirst = failFirst }
        func decode(_ samples: [Float]) throws -> String {
            inputs.append(samples)
            count += 1
            if failFirst && count == 1 { throw WhisperEngineError.noTranscript }
            return count == 1 ? "Early draft" : "Final correction"
        }
    }
}


private final class DictationRecordingPoster: UnicodeScalarEventPosting {
    private(set) var posted = ""
    var onPost: ((String) -> Void)?
    func post(_ scalar: Unicode.Scalar) throws {
        posted.unicodeScalars.append(scalar)
        onPost?(posted)
    }
}

struct SpokenInputRegressionTests {
    @Test
    func onlyPlayingBuiltInSpeakersUseEchoCancellation() {
        let builtIn = kAudioDeviceTransportTypeBuiltIn
        let headset = kAudioDeviceTransportTypeBluetooth
        #expect(SpokenInputRoute(input: builtIn, output: builtIn, playing: 1).usesEchoCancellation)
        #expect(!SpokenInputRoute(input: builtIn, output: builtIn, playing: 0).usesEchoCancellation)
        #expect(!SpokenInputRoute(input: builtIn, output: headset, playing: 1).usesEchoCancellation)
        #expect(!SpokenInputRoute(input: headset, output: builtIn, playing: 1).usesEchoCancellation)
        #expect(!SpokenInputRoute(input: nil, output: nil, playing: nil).usesEchoCancellation)
    }

    @Test(arguments: [true, false])
    func stoppedEngineIsExclusiveAndReleasedBeforeChangingMicrophoneModes(processed: Bool) {
        let slot = IdleMicrophoneEngine()
        weak var old: AVAudioEngine?
        autoreleasepool {
            // No node or tap is installed. Exercise ownership without opening the mic.
            let engine = AVAudioEngine()
            old = engine
            slot.store(engine, voiceProcessing: processed)
            #expect(slot.take(voiceProcessing: processed) === engine)
            #expect(slot.take(voiceProcessing: processed) == nil)
            slot.store(engine, voiceProcessing: processed)
        }
        #expect(old != nil)
        #expect(slot.take(voiceProcessing: !processed) == nil)
        #expect(old == nil)
        #expect(slot.take(voiceProcessing: processed) == nil)
    }

    @Test
    func externalUnknownAndRawInputsKeepTheSystemChannelMap() throws {
        let source = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let target = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let baseline = try #require(AVAudioConverter(from: source, to: target))
        let routes: [SpokenInputRoute?] = [
            nil, .init(input: nil, output: nil, playing: nil),
            .init(input: kAudioDeviceTransportTypeUSB, output: kAudioDeviceTransportTypeBuiltIn, playing: 1)
        ]
        for route in routes {
            let converter = try #require(AudioCaptureService.inputConverter(
                from: source, to: target, spokenRoute: route
            ))
            #expect(converter.channelMap == baseline.channelMap)
        }
    }

    // The built-in mic can stay three-channel when switching from a
    // voice-processed dictation to an ordinary Compose recording.
    @Test(arguments: [1, 3, 9], [44_100.0, 48_000.0])
    func voiceInputPreservesTheMicAndExcludesOtherChannels(channelCount: Int, rate: Double) throws {
        let tag = channelCount == 1 ? kAudioChannelLayoutTag_Mono
            : kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channelCount)
        let layout = try #require(AVAudioChannelLayout(layoutTag: tag))
        let source = AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: layout)
        let target = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 4_800))
        buffer.frameLength = buffer.frameCapacity
        let channels = try #require(buffer.floatChannelData)
        let route = SpokenInputRoute(input: kAudioDeviceTransportTypeBuiltIn, output: kAudioDeviceTransportTypeBuiltIn,
                                     playing: channelCount == 9 ? 1 : 0)
        for micOn in [true, false] {
            let converter = try #require(AudioCaptureService.inputConverter(
                from: source, to: target, spokenRoute: route
            ))
            if channelCount > 1 { #expect(converter.channelMap == [0]) }
            for i in 0..<Int(buffer.frameLength) {
                let signal = Float(0.05 * sin(Double(i) * 2 * .pi * 220 / source.sampleRate))
                channels[0][i] = micOn ? signal : 0
                for channel in 1..<channelCount { channels[channel][i] = micOn ? 0 : signal }
            }
            let chunk = try #require(AudioCaptureService.makeChunk(
                from: buffer, converter: converter, targetFormat: target
            ))
            // The first callback primes the sample-rate converter.
            #expect(chunk.frameCount > 0 && chunk.frameCount == chunk.samples.count)
            #expect(chunk.sampleRate == 16_000)
            #expect(chunk.samples.allSatisfy { $0.isFinite })
            if micOn {
                #expect(chunk.samples.contains { abs($0) > 0.04 })
            } else {
                #expect(chunk.samples.allSatisfy { $0 == 0 })
            }
        }
    }

    @Test
    func actualWordsAndQuotedSoundReferencesSurvive() {
        for phrase in ["you", "Yes.", "Play the music", "The caption was [BLANK_AUDIO].", "(music) followed by a voice"] {
            #expect(WhisperKitTranscriptionEngine.spokenText(phrase) == phrase)
        }
    }

    private func tone(_ hz: Double, _ gain: Double, frames: Int) -> [Float] {
        (0..<frames).map { i in
            let phase = Double(i) * 2 * .pi / 16_000
            return Float(gain * sin(hz * phase) * (0.74 + 0.26 * cos(9 * phase)))
        }
    }

    private func capture(_ samples: [Float], block: Int) -> (audio: [Float], detected: Bool) {
        let gate = SpeechOnsetGate(spokenInput: true)
        var received = [Float]()
        for i in stride(from: 0, to: samples.count, by: block) {
            let chunk = Array(samples[i..<min(samples.count, i + block)])
            let energy = chunk.reduce(Float(0)) { $0 + $1 * $1 }
            let level = min(1.0, Double(sqrt(energy / Float(chunk.count))) * 8)
            gate.accept(.init(samples: chunk, frameCount: chunk.count, sampleRate: 16_000),
                        level: level) { value, _ in received += value.samples }
        }
        gate.discardPreroll()
        return (received, gate.firstSignalUptime != nil)
    }

    @Test(arguments: [160, 341, 1_600])
    func aSilentPressKeyNoiseAndRoomNoiseDoNotOpenRecognition(block: Int) {
        var click = [Float](repeating: 0, count: 3_200)
        for i in 0..<105 {
            click[1_450+i] = Float(0.096 * exp(-Double(i) / 24) * sin(Double(i) * 1.1))
        }
        var seed: UInt32 = 47
        let hiss = (0..<16_000).map { _ -> Float in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return (Float(seed) / Float(UInt32.max) - 0.5) * 0.024
        }
        let fan = (0..<16_000).map { i -> Float in
            let phase = Double(i) * 2 * .pi / 16_000
            return Float(0.005 * sin(120 * phase) + 0.003 * sin(60 * phase)) + hiss[i] * 0.12
        }
        let sustained = (0..<16_000).map { i -> Float in
            Float(0.015 * sin(Double(i) * 2 * .pi * 455 / 16_000))
        }
        var key = [Float](repeating: 0, count: 4_800)
        for i in 0..<3_600 {
            let phase = Double(i) * 2 * .pi / 16_000
            let overtones = 0.3 * sin(1_728 * phase) + 0.34 * sin(542 * phase) + 0.16 * sin(208 * phase)
            key[800 + i] = Float(0.15 * overtones * exp(-Double(i) / 207))
        }
        for audio in [Array(repeating: Float.zero, count: 4_800), click, key,
                      tone(60, 0.012, frames: 16_000), hiss, fan, sustained] {
            let result = capture(audio, block: block)
            #expect(!result.detected)
            #expect(result.audio.isEmpty)
        }
    }

    @Test(arguments: [160, 341, 1_600])
    func preserveQuietOnsetAndShortWordsAcrossCallbackSizes(block: Int) {
        let quiet = tone(175, 0.001, frames: 5_600)
        let louder = tone(265, 0.08, frames: 6_400)
        let result = capture(quiet + louder, block: block)
        #expect(result.detected)
        #expect(result.audio.count == quiet.count + louder.count)
        #expect(result.audio.prefix(quiet.count).elementsEqual(quiet))
        let short = tone(181, 0.012, frames: 2_320)
        #expect(capture(short, block: block).audio == short)
    }

    @Test
    func separatedSoftOpeningIsRetainedEvenWhenTheNextSyllableIsMuchLouder() {
        let radians = 2 * Double.pi / 16_000
        let opening = (0..<4_800).map { Float(0.006 * sin(Double($0) * radians * 175)) }
        let next = (0..<6_400).map { Float(0.085 * sin(Double($0) * radians * 265)) }
        let audio = opening + [Float](repeating: 0, count: 1_600) + next
        let result = capture(audio, block: 320)
        #expect(result.detected && result.audio == audio)
    }

    @Test(arguments: [false, true])
    func aLoudPressCannotTrimAwayASoftReplyBeforeNormalization(compose: Bool) async throws {
        let press = tone(810, 0.2, frames: 480) + Array(repeating: Float.zero, count: 1_920)
        let reply = tone(174, 0.004, frames: 8_000)
        let samples = press + reply
        let captured = capture(samples, block: 1_600)
        #expect(captured.detected && captured.audio == samples)
        let configuration = TranscriptionConfiguration(trimSilence: true, normalizeAudio: true)
        // Keep the original saved-meeting behavior and a meaningful fixture.
        #expect(TranscriptionAudioPreprocessor.preprocess(samples, configuration: configuration).count < samples.count)
        let engine = WhisperKitTranscriptionEngine(
            isComposeEngine: compose, startup: compose ? .standard : .dictation
        ) { audio in
            audio.count == samples.count && audio.suffix(1_600).contains { abs($0) > 0.01 } ? "Yes." : ""
        }
        try await engine.updateConfiguration(configuration)
        try await engine.startSession()
        await engine.appendAudio(.init(samples: samples, frameCount: samples.count, sampleRate: 16_000))
        let result = try await engine.finishSession(metrics: .init(
            duration: 0.65, frameCount: samples.count, sampleRate: 16_000,
            speechDetected: true, speechFrameCount: reply.count, peakLevel: 0.5
        ))
        #expect(result.cleanedText == "Yes.")
    }

    @Test
    func shortReplyProtectionStillTrimsSilenceOnLongerSpeech() {
        let signal = tone(180, 0.1, frames: 16_000)
        let samples = signal + Array(repeating: Float.zero, count: 16_000)
        let result = TranscriptionAudioPreprocessor.preprocessWithOffset(
            samples, configuration: .init(trimSilence: true, normalizeAudio: false), preserveOpening: true
        )
        #expect(result.leadingFrames == 0)
        #expect(result.samples.starts(with: signal) && result.samples.count < samples.count)
    }

    @Test(arguments: [false, true])
    func spokenDecoderKeepsTheQuietOpeningWord(compose: Bool) async throws {
        let first = tone(175, 0.006, frames: 4_800) + [Float](repeating: 0, count: 1_600)
        let samples = first + tone(260, 0.08, frames: 22_400)
        let engine = WhisperKitTranscriptionEngine(isComposeEngine: compose, startup: compose ? .standard : .dictation) { audio in
            audio.count >= samples.count ? "Please send it" : "Send it"
        }
        try await engine.updateConfiguration(.init(trimSilence: true, normalizeAudio: true))
        try await engine.startSession()
        await engine.appendAudio(.init(samples: samples, frameCount: samples.count, sampleRate: 16_000))
        let transcript = try await engine.finishSession(metrics: .init(
            duration: 1.8, frameCount: samples.count, sampleRate: 16_000, speechDetected: true,
            speechFrameCount: samples.count, peakLevel: 0.5))
        #expect(transcript.cleanedText == "Please send it")
    }

    @Test(arguments: ["[BLANK_AUDIO]", "[blank audio]", " (music) ", "[silence] [Music]", "♪ ♪",
                      "(static)", "(sighs)", "(chiming)", "(chimes)", "(buzzing)"])
    func aSoundDescriptionIsNotADictatedMessage(marker: String) async throws {
        let pcm = tone(167, 0.1, frames: 8_000)
        let engine = WhisperKitTranscriptionEngine(startup: .dictation) { _ in marker }
        try await engine.startSession()
        await engine.appendAudio(.init(samples: pcm, frameCount: pcm.count, sampleRate: 16_000))
        await #expect(throws: WhisperEngineError.noTranscript) {
            try await engine.finishSession(metrics: .init(duration: 0.5, frameCount: pcm.count, sampleRate: 16_000,
                                                           speechDetected: true, speechFrameCount: pcm.count, peakLevel: 0.32))
        }
    }

    @Test
    func successDoesNotClaimThatTheUserMovedTheCursor() {
        #expect(!HUDVisualState.success.accessibilityLabel.lowercased().contains("moved"))
        #expect(!DictationDeliveryNotice.cursorAdvanced.title.lowercased().contains("moved"))
    }
}
