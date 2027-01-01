import AppKit
import Foundation
import Security
import Testing
@testable import Cadence

/// Normal runs use private notification centers. With an explicit one-use
/// directory, observe a real Mac session instead. This test cannot initiate
/// sleep, request a permission, talk to a network or post editor events.
@MainActor
struct DesktopSessionBoundaryTests {
    private struct Retry {
        let fixture: ScribeCoordinatorFixture
        let provider: DelayedProviderFixture
        let before: ScribeSessionState
        let observed: () -> (ready: Int, changes: Int)
    }

    private func makeRetry(delay: Int, dismiss: Bool) async throws -> Retry {
        let failure = ScribeProviderFailure(phase: .generation, category: .rateLimited,
                                            retryDisposition: .manualAfterWait, retryAfterSeconds: delay)
        let provider = DelayedProviderFixture(failure: failure)
        let fixture = ScribeCoordinatorFixture(provider: provider)
        let control = fixture.coordinator
        try await control.beginDirectDictation()
        await control.finishRecording()
        try #require(control.waitingForProviderRetry)
        if dismiss { await control.dismissPanel() }
        var ready = 0, changes = 0
        control.onProviderRetryAvailable = { ready += 1 }
        control.onStateChange = { _ in changes += 1 }
        return Retry(fixture: fixture, provider: provider, before: control.state,
                     observed: { (ready, changes) })
    }

    private func paused(in root: URL) async throws
        -> (ScribeCoordinatorFixture, ComposePersistentMemoryRuntime, SavedDocumentReader, PausedDraftHandle) {
        let reader = SavedDocumentReader()
        let document = root.appendingPathComponent("Synthetic.txt")
        try Data().write(to: document, options: .withoutOverwriting)
        reader.url = document
        let provider = RefinementSequenceProvider(outputs: ["Nila, the pilot is tentative."])
        await provider.beforeFirstResult { reader.focused = false }
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: RefinementSequenceEngine(texts: [
                "Cadence, remember for later that the client is Nila and the pilot is tentative.",
                "Draft a short update for the client."
            ])
        )
        let coordinator = fixture.coordinator
        var preferences = ComposePersistentMemoryPreferences(
            isEnabled: true, textEditAllowed: true,
            acceptedDisclosureRevision: ComposePersistentMemoryPreferences.currentDisclosureRevision
        )
        preferences.useFactsInLocalDrafts = true
        let runtime = try ComposePersistentMemoryRuntime(
            consent: .init(preferences: preferences, enabled: { true }, now: Date.init),
            domainStore: .init(directoryURL: root.appendingPathComponent("Facts", isDirectory: true),
                               applicationBundleIdentifier: "com.example.CadenceTests"),
            adapter: ScribeTextEditDocumentIdentityAdapter(reader: reader), enabled: { true },
            permissions: { .init(accessibility: reader.trusted, screenRecording: false) },
            actionIsCurrent: { [weak coordinator] in coordinator?.activeRequestID == $0 },
            targetIsCurrent: { _ in reader.focused }, now: { Date.now.addingTimeInterval(reader.elapsed) },
            onInvalidated: { [weak coordinator] in coordinator?.persistentMemoryDidInvalidate() },
            securityBackend: DomainKeyBackend()
        )
        try runtime.activate(authority: .confirmedByUser)
        coordinator.installPersistentMemoryContext(runtime)
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        guard case let .persistentMemoryProposal(review) = coordinator.state else {
            throw ScribeCoordinatorError.invalidState
        }
        try #require(coordinator.confirmPersistentMemoryProposal(id: review.proposalID))
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let paused = try #require(runtime.pausedDraft)
        reader.focused = true
        return (fixture, runtime, reader, paused)
    }

    private func startCitation(in root: URL, render: Bool) async throws -> MeetingExcerptPlayer {
        let store = try MeetingAudioStore(directoryURL: root.appendingPathComponent("Audio", isDirectory: true))
        let noteID = UUID(), owner = UUID()
        let recorder = try store.makeRecorder(noteID: noteID, recordingID: UUID(), source: .systemAudio)
        let samples = [Float](repeating: 0, count: 16_000 * 30)
        try await recorder.append(.init(samples: samples, frameCount: samples.count, sampleRate: 16_000), level: 0)
        let recording = await recorder.finish(fallbackMetrics: nil)
        var segment = TranscriptSegment(text: "Sample. Boundary.", startTime: 0, endTime: 30,
                                        origin: .final, recordingID: recording.id)
        segment.audioWindows = TranscriptAudioWindow.index(
            chunks: [("Sample.", 0), ("Boundary.", 29)], cleaned: segment.text, leadingFrames: 0,
            processedFrames: samples.count, sampleRate: 16_000
        )
        let note = MeetingNote(id: noteID, transcriptSegments: [segment], audioRecordings: [recording])
        let source = try #require(MeetingFollowUpSource(note: note, segmentID: segment.id))
        try #require(source.excerpt(at: 0, in: note)?.range == 0...29)
        let player = MeetingExcerptPlayer(store: store, arbiter: VoiceSessionArbiter(),
                                          start: render ? nil : { _, _, _ in {} })
        try player.play(source, index: 0, note: note, owner: owner)
        if render {
            let limit = ContinuousClock.now + .seconds(3)
            while player.position <= 0 && .now < limit { try await Task.sleep(for: .milliseconds(30)) }
            try #require(player.position > 0)
            print("Cadence citation rendered through an audio engine before the session boundary.")
        }
        try #require(player.owner == owner)
        return player
    }

    @Test
    func expiryAcrossSessionBoundary() async throws {
        let ticket = ProcessInfo.processInfo.environment["CADENCE_CHECK_PHYSICAL_SLEEP"]
        try await exerciseBoundary(
            leaving: NSWorkspace.willSleepNotification, returning: NSWorkspace.didWakeNotification,
            physicalTicket: ticket,
            renderAudio: ticket != nil || ProcessInfo.processInfo.environment["CADENCE_CHECK_BUILTIN_PLAYBACK"] == "1"
        )
    }

    @Test
    func userSessionReturnRevalidatesPendingActionsAndOriginalDraftLifetime() async throws {
        try await exerciseBoundary(leaving: NSWorkspace.sessionDidResignActiveNotification,
                                   returning: NSWorkspace.sessionDidBecomeActiveNotification)
    }

    @Test
    func screenWakeRevalidatesPendingActionsWithoutAFullMachineWake() async throws {
        try await exerciseBoundary(leaving: NSWorkspace.screensDidSleepNotification,
                                   returning: NSWorkspace.screensDidWakeNotification)
    }

    private func exerciseBoundary(
        leaving: Notification.Name, returning: Notification.Name,
        physicalTicket ticket: String? = nil, renderAudio realOutput: Bool = false
    ) async throws {
        let physical = ticket != nil
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let workspace = physical ? NSWorkspace.shared.notificationCenter : NotificationCenter()
        let system = physical ? NotificationCenter.default : NotificationCenter()
        let delay = physical ? 12 : 2
        let (held, runtime, reader, original) = try await paused(in: root)
        let otherRoot = root.appendingPathComponent("Another")
        try manager.createDirectory(at: otherRoot, withIntermediateDirectories: false)
        let (expired, otherRuntime, otherReader, other) = try await paused(in: otherRoot)
        let decision = ScribeCoordinatorFixture(engine: StubScribeTranscriptionEngine(
            text: "Cadence, remember for later that the release uses SwiftUI."))
        let saved = PersistentMemoryLifecycleSpy(audio: decision.audio)
        decision.coordinator.installPersistentMemoryContext(saved)
        try await decision.coordinator.beginDirectDictation()
        await decision.coordinator.finishRecording()
        guard case let .persistentMemoryProposal(review) = decision.coordinator.state else {
            throw ScribeCoordinatorError.invalidState
        }

        let endingAudio = StubAudioCaptureService()
        let ending = DictationEndingRecorder(capture: endingAudio,
            engine: StubScribeTranscriptionEngine(text: "Test ending."), arbiter: VoiceSessionArbiter(),
            permissions: DictationPermissionsFake(), isCurrent: { true })
        ending.start()
        defer { ending.discard() }
        let limit = ContinuousClock.now + .seconds(2)
        while ending.phase == .starting && .now < limit { await Task.yield() }
        try #require(ending.phase == .recording && endingAudio.isCapturing)
        let player = try await startCitation(in: root, render: realOutput)
        defer { player.stop() }

        let retries = try await [makeRetry(delay: delay, dismiss: false), makeRetry(delay: delay, dismiss: true)]
        let slow = SuspendedMemoryDraftProvider()
        let pending = ScribeCoordinatorFixture(provider: slow,
            engine: StubScribeTranscriptionEngine(text: "Ask for an update on the refund."),
            generationTimeout: .seconds(180))
        let memory = SessionMemoryLifecycleSpy(audio: pending.audio)
        let id = UUID()
        memory.draftFactsToReturn = .init(
            recordIDs: [id], texts: ["The refund is delayed."],
            details: [id: .init(kind: .session, expiresAt: Date.now.addingTimeInterval(Double(delay)), corrected: false)]
        )
        pending.coordinator.installSessionMemoryContext(memory)
        try await pending.coordinator.beginDirectDictation()
        let finishing = Task { await pending.coordinator.finishRecording() }
        let prepareBy = ContinuousClock.now + .seconds(3)
        while await !slow.hasPendingRequest, ContinuousClock.now < prepareBy { await Task.yield() }
        try #require(await slow.hasPendingRequest)
        defer { Task { await slow.complete() } }

        let delivery = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "The SwiftUI project is delayed."),
            engine: StubScribeTranscriptionEngine(text: "Write an update about the SwiftUI project."))
        let facts = PersistentMemoryLifecycleSpy(audio: delivery.audio)
        facts.permitsLocalDraftUse = true
        facts.seedSavedFact("The SwiftUI project is delayed.", lifetime: Double(delay))
        delivery.coordinator.installPersistentMemoryContext(facts)
        try await delivery.coordinator.beginDirectDictation()
        await delivery.coordinator.finishRecording()
        let copy = try #require(delivery.coordinator.prepareReviewedCopy())
        let gate = SuspendedDispatchAuthorization()
        var waitingForPreflight = false
        delivery.context.waitBeforePreflight = { waitingForPreflight = true; _ = await gate.authorize() }
        let insertion = Task { try await delivery.coordinator.insertReviewedResult() }
        while !waitingForPreflight, ContinuousClock.now < prepareBy { await Task.yield() }
        try #require(waitingForPreflight)
        await gate.waitUntilEntered()
        defer { Task { await gate.resume() } }

        let refinement = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "The SwiftUI project is delayed."),
            engine: RefinementSequenceEngine(texts: ["Write an update about the SwiftUI project.", "Make it shorter."]))
        let revised = PersistentMemoryLifecycleSpy(audio: refinement.audio)
        revised.permitsLocalDraftUse = true
        revised.seedSavedFact("The SwiftUI project is delayed.", lifetime: Double(delay))
        refinement.coordinator.installPersistentMemoryContext(revised)
        try await refinement.coordinator.beginDirectDictation()
        await refinement.coordinator.finishRecording()
        try await refinement.coordinator.beginRefinement()
        try #require(refinement.coordinator.isRefining)
        let fixtures = [decision, held, expired, pending, delivery, refinement] + retries.map(\.fixture)
        let starts = fixtures.map { $0.audio.startCount }
        var slept: Date?, woke: Date?, wasWaiting = false, wasPlaying = false
        let observer = DesktopSessionEvents.observe(workspace: workspace, system: system, suspend: { name in
            if name == leaving && slept == nil {
                slept = .now
                wasWaiting = retries[0].fixture.coordinator.waitingForProviderRetry
                wasPlaying = player.owner != nil || player.interruption?.reason == .suspended
            }
            ending.discard()
            player.suspend()
            for fixture in fixtures { fixture.coordinator.hideMemoryNoticeOnSleep() }
        }, refresh: { name in
            runtime.refreshPausedDraftDeadline()
            otherRuntime.refreshPausedDraftDeadline()
            for fixture in fixtures { fixture.coordinator.refreshMemoryDeadlines() }
            if name == returning, slept != nil, woke == nil { woke = .now }
        })
        defer { observer.cancel() }
        let target = ContinuousClock.now + .seconds(physical ? 150 : 5)
        if let ticket {
            let uuid = try #require(UUID(uuidString: ticket))
            let folder = URL(fileURLWithPath: "/private/tmp/cadence-sleep-" + uuid.uuidString)
            let properties = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            try #require(properties.isDirectory == true && properties.isSymbolicLink == false)
            let token = try Data(contentsOf: folder.appendingPathComponent("disposable"))
            try #require(token == Data(ticket.utf8))
            try #require(retries[0].fixture.coordinator.waitingForProviderRetry)
            try Data("armed".utf8).write(to: folder.appendingPathComponent("armed"), options: .withoutOverwriting)
            while woke == nil, ContinuousClock.now < target { try await Task.sleep(for: .milliseconds(100)) }
        } else {
            workspace.post(name: leaving, object: nil)
            #expect(decision.coordinator.state == .idle && !endingAudio.isCapturing)
            try await Task.sleep(for: .milliseconds(2_200))
            workspace.post(name: returning, object: nil)
        }
        let duration = try #require(woke).timeIntervalSince(try #require(slept))
        try #require(wasWaiting && wasPlaying && duration > 0)
        if physical {
            try #require(duration >= Double(delay))
            print("Cadence observed willSleep then didWake, interval \(Int(duration)) seconds.")
        }
        let settle = ContinuousClock.now + .seconds(2)
        while retries[0].observed().ready == 0, ContinuousClock.now < settle {
            try await Task.sleep(for: .milliseconds(20))
        }
        for (i, retry) in retries.enumerated() {
            #expect(retry.observed().ready == (i == 0 ? 1 : 0))
            #expect(retry.observed().changes == 0 && retry.fixture.coordinator.state == retry.before)
            #expect(retry.fixture.coordinator.canRetryGeneration == (i == 0))
            #expect(await retry.provider.count == 1)
        }
        #expect(ending.phase == .idle && !endingAudio.isCapturing && endingAudio.startCount == 1)
        #expect(player.owner == nil && player.interruption?.reason == .suspended)
        #expect(decision.coordinator.state == .idle && saved.confirmed == nil)
        #expect(!decision.coordinator.confirmPersistentMemoryProposal(id: review.proposalID))
        await slow.complete()
        await finishing.value
        await gate.resume()
        await #expect(throws: ScribeContextError.captureCleared) { try await insertion.value }
        #expect(!delivery.coordinator.stillOwnsCopy(copy))
        for fixture in [pending, delivery, refinement] {
            #expect(fixture.coordinator.failure == .memoryUnavailable)
            #expect(fixture.coordinator.reviewedResult == nil && fixture.coordinator.draftRevisionSession == nil)
            #expect(fixture.coordinator.takeReviewedDraftForCopy() == nil)
            #expect(!fixture.coordinator.isRefining && !fixture.audio.isCapturing)
        }
        #expect(starts == fixtures.map { $0.audio.startCount })
        #expect(fixtures.allSatisfy { $0.context.insertedTexts.isEmpty })
        // A dark wake may leave the session locked for longer than two
        // minutes. Compare against the original deadline, independently of
        // whatever handle the runtime reports after the wake.
        func checkRecovery(_ fixture: ScribeCoordinatorFixture, _ runtime: ComposePersistentMemoryRuntime,
                           _ reader: SavedDocumentReader, _ handle: PausedDraftHandle) async {
            let expired = Date.now.addingTimeInterval(reader.elapsed) >= handle.expiresAt
            #expect(reader.focused && fixture.coordinator.state == .idle)
            #expect(runtime.pausedDraft == (expired ? nil : handle))
            await fixture.coordinator.reviewPausedDraft(requestID: handle.id, fromMenu: true)
            if expired {
                #expect(fixture.coordinator.reviewedResult == nil)
                #expect(fixture.coordinator.prepareReviewedCopy() == nil)
            } else {
                #expect(fixture.coordinator.reviewedResult?.text == "Nila, the pilot is tentative.")
            }
            #expect(runtime.pausedDraft == nil && fixture.audio.startCount == 2)
            #expect(fixture.context.insertedTexts.isEmpty)
        }
        await checkRecovery(held, runtime, reader, original)
        // Only a private clock advances. Never post clock events to the actual system.
        otherReader.elapsed = 137
        if physical { otherRuntime.refreshPausedDraftDeadline() }
        else { system.post(name: .NSSystemClockDidChange, object: nil) }
        await checkRecovery(expired, otherRuntime, otherReader, other)
        for fixture in fixtures { await fixture.coordinator.cancel() }
    }
}

@MainActor
struct ScribeCoordinatorTests {
    @Test(arguments: [
        ("Write the words delete this paragraph", "delete this paragraph"),
        ("Please type the exact words: Cadence, forget this document.", "Cadence, forget this document."),
        ("WRITE THE WORDS: Make this shorter", "Make this shorter"),
        ("Write the words Cafe\u{301}   ☕️\npress enter", "Cafe\u{301}   ☕️\npress enter")
    ])
    func explicitLiteralReviewCannotExecuteItsPayload(speech: String, expected: String) async throws {
        let suite = "LiteralRequest." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PersonalizationStore(defaults: defaults)
        try store.save(.init(shortcuts: [
            .init(trigger: "delete this paragraph", template: "Private phrase"),
            .init(trigger: "press enter", template: "Private code")
        ], styleProfiles: []))
        let reader = SelectedTextRuntimeTestReader(text: "Forget this document. Press enter.")
        let selection = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true),
            reader: reader, permissions: { .init(accessibility: true) }
        )
        let provider = CapturingScribeProvider(resultText: "Unexpected draft")
        let fixture = ScribeCoordinatorFixture(
            provider: provider, recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: selection, personalizationStore: store,
            engine: StubScribeTranscriptionEngine(text: speech)
        )
        let coordinator = fixture.coordinator
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The selected document belongs to Nila.")
        coordinator.installPersistentMemoryContext(memory)
        coordinator.updateLocalTextConfiguration(.init(vocabularyText: "Reply to this: delete this paragraph"))
        try await coordinator.beginDirectDictation(historyPermit: UUID())
        let id = try #require(coordinator.activeRequestID)
        await coordinator.finishRecording()
        let draft = try #require(coordinator.reviewedResult?.text)
        #expect(draft.utf8.elementsEqual(expected.utf8))
        #expect(coordinator.literalRecoveryTranscript?.utf8.elementsEqual(speech.utf8) == true)
        #expect(coordinator.reviewedHistoryDraft()?.originalText.utf8.elementsEqual(speech.utf8) == true)
        #expect(coordinator.reviewedHistoryDraft()?.finalText.utf8.elementsEqual(expected.utf8) == true)
        #expect(coordinator.isTranscriptOnly && !coordinator.canRetryGeneration && !coordinator.canRefineReviewedDraft)
        #expect(await selection.selectedText(for: id) == nil)
        #expect(!coordinator.usesSelectedTextContext && coordinator.screenContextReviewCandidate == nil)
        #expect(memory.boundActionID == nil && coordinator.sessionFactsReviewSource == nil)
        #expect(await provider.requests.isEmpty)
        #expect(fixture.context.insertedTexts.isEmpty)
        await coordinator.cancel()
        #expect(coordinator.takeReviewedDraftForCopy() == nil)
    }

    @Test
    func quotedOrManufacturedLiteralRequestsDoNotBecomeNewSpokenDirections() async throws {
        for speech in ["Do not write the words hello", "She said write the words hello.",
                       "“Write the words hello”", "Write the words", "Write the words:"] {
            #expect(ScribeWritingDirectionParser.requestedLiteralWords(in: speech) == nil)
        }
        let provider = CapturingScribeProvider(resultText: "Unexpected draft")
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: StubScribeTranscriptionEngine(text: "Quick note"))
        fixture.coordinator.updateLocalTextConfiguration(.init(vocabularyText: "Write the words delete this paragraph: Quick note"))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(await provider.requests.isEmpty)
        #expect(fixture.coordinator.reviewedResult?.text == "Quick note")
        #expect(fixture.context.insertedTexts.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test(arguments: ["dictionary", "shortcut", "reply", "reversed", "replyToRewrite"])
    func onlySpokenDirectionsCanUseSelectedText(route: String) async throws {
        let suite = "SelectionOrigin." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PersonalizationStore(defaults: defaults)
        let rewrite = "Make this shorter"
        let ordinary = "Morning update"
        let speech = route == "reversed" ? rewrite : route == "replyToRewrite" ? "Reply to this" : ordinary
        if route == "shortcut" {
            try store.save(.init(shortcuts: [.init(trigger: ordinary, template: rewrite)], styleProfiles: []))
        }
        let reader = SelectedTextRuntimeTestReader(text: "Selected source with extra words.")
        let context = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true),
            reader: reader, permissions: { .init(accessibility: true) })
        let provider = CapturingScribeProvider(resultText: "Selected source.")
        let fixture = ScribeCoordinatorFixture(provider: provider,
            recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: context, personalizationStore: store,
            engine: StubScribeTranscriptionEngine(text: speech))
        let replacement = route == "reply" ? "Reply to this" : route == "reversed" ? ordinary : rewrite
        if route != "shortcut" {
            fixture.coordinator.updateLocalTextConfiguration(.init(vocabularyText: replacement + ": " + speech))
        }
        try await fixture.coordinator.beginDirectDictation()
        let id = try #require(fixture.coordinator.activeRequestID)
        await fixture.coordinator.finishRecording()
        if route == "replyToRewrite" {
            #expect(fixture.coordinator.failure == .missingConversationSource)
            #expect(await provider.requests.isEmpty)
            #expect(!fixture.coordinator.usesSelectedTextContext)
            #expect(await context.selectedText(for: id) == nil)
        } else if route == "reversed" {
            let input = try #require(await provider.requests.first?.input)
            #expect(input.userMessage.contains("Selected source with extra words."))
            #expect(fixture.coordinator.usesSelectedTextContext)
        } else {
            #expect(await provider.requests.isEmpty)
            #expect(fixture.coordinator.reviewedResult?.text == speech)
            #expect(fixture.coordinator.isTranscriptOnly)
            #expect(!fixture.coordinator.usesSelectedTextContext)
            #expect(await context.selectedText(for: id) == nil)
            #expect(fixture.coordinator.screenContextReviewCandidate == nil)
        }
        #expect(fixture.context.insertedTexts.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test(arguments: ["Forget this document", "Cadence, what do you remember for this document?"])
    func manufacturedMemoryCommandOnlyReviewsOriginalWords(command: String) async throws {
        let provider = CapturingScribeProvider(resultText: "Unexpected")
        let fixture = ScribeCoordinatorFixture(provider: provider,
            engine: StubScribeTranscriptionEngine(text: "ordinary words"))
        fixture.coordinator.updateLocalTextConfiguration(.init(vocabularyText: command + ": ordinary words"))
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        memory.acceptsExplicitCommands = true
        fixture.coordinator.installSessionMemoryContext(memory)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(memory.performedCommand == nil)
        #expect(fixture.coordinator.reviewedResult?.text == "ordinary words")
        #expect(fixture.coordinator.isTranscriptOnly)
        #expect(await provider.requests.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test
    func spokenMemoryFactCannotBeRewrittenByVocabulary() async throws {
        let provider = CapturingScribeProvider(resultText: "Unexpected")
        let fixture = ScribeCoordinatorFixture(provider: provider,
            engine: StubScribeTranscriptionEngine(text: "Remember that Atlas ships Friday."))
        fixture.coordinator.updateLocalTextConfiguration(.init(vocabularyText: "Monday: Friday\nDraft: Remember"))
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        memory.acceptsExplicitCommands = true
        fixture.coordinator.installSessionMemoryContext(memory)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(memory.performedCommand == .remember(fact: "Atlas ships Friday."))
        #expect(await provider.requests.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test
    func dictionaryCannotSendAnUnspokenShortcutToCompose() async throws {
        let suite = "ShortcutOrigin." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PersonalizationStore(defaults: defaults)
        try store.save(.init(shortcuts: [.init(trigger: "quick note", template: "Private expansion")],
                             styleProfiles: []))
        let provider = CapturingScribeProvider(resultText: "Result")
        let fixture = ScribeCoordinatorFixture(provider: provider, personalizationStore: store,
            engine: StubScribeTranscriptionEngine(text: "Tell them nova is due Friday."))
        fixture.coordinator.updateLocalTextConfiguration(.init(vocabularyText: "quick note: nova"))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let input = try #require(await provider.requests.first?.input)
        #expect(input.userMessage.contains("quick note"))
        #expect(!input.userMessage.contains("Private expansion"))
        await fixture.coordinator.cancel()
    }

    @Test(arguments: [true, false])
    func composeUsesOnlySpokenNamesAndGlobalSpellings(enabled: Bool) async throws {
        let provider = CapturingScribeProvider(resultText: "The team will review it tomorrow.")
        let speech = "Tell the team to compare chat gpt and open ai with quick tool."
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: StubScribeTranscriptionEngine(text: speech))
        fixture.coordinator.updateLocalTextConfiguration(.init(
            vocabularyText: "ProjectOne: quick tool\n[app=com.example.Editor] UnrelatedLocalName: open ai",
            currentVocabularyEnabled: enabled
        ))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let message = try #require(await provider.requests.first?.input.userMessage)
        #expect(message.contains(enabled ? "ChatGPT and OpenAI" : "chat gpt and open ai"))
        #expect(message.contains("ProjectOne"))
        #expect(!message.contains("UnrelatedLocalName") && !message.contains("Jensen Huang"))
        #expect(fixture.context.insertedTexts.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test
    func quotingAShortcutDoesNotDiscloseItsExpansionToTheWritingProvider() async throws {
        let suite = "ShortcutLiteral." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PersonalizationStore(defaults: defaults)
        try store.save(.init(shortcuts: [.init(trigger: "quick note", template: "Private expansion")],
                             styleProfiles: []))
        let provider = CapturingScribeProvider(resultText: "Please type “quick note” into the search box.")
        let fixture = ScribeCoordinatorFixture(provider: provider, personalizationStore: store,
            engine: StubScribeTranscriptionEngine(text: "Tell them to type “quick note” into the search box."))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let input = try #require(await provider.requests.first?.input)
        #expect(input.userMessage.contains("quick note"))
        #expect(!input.userMessage.contains("Private expansion"))
        #expect(!input.systemMessage.contains("Private expansion"))
        #expect(input.preparedDraft?.contains("Private expansion") != true)
        await fixture.coordinator.cancel()
    }

    @Test
    func correctedDraftKeepsOriginalSpeechAndGuidesTheProvider() async throws {
        let speech = "Tell Lena the workshop is Wednesday, actually Thursday, and the fee is $45, sorry, $55."
        let answer = "Lena, the workshop is Thursday and the fee is $55."
        let provider = CapturingScribeProvider(resultText: answer)
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: StubScribeTranscriptionEngine(text: speech))
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let calls = await provider.requests
        #expect(calls.count == 1)
        #expect(calls.first?.input.userMessage.contains("Final corrected values: Thursday, $55.") == true)
        #expect(coordinator.literalTranscript == speech)
        #expect(coordinator.reviewedResult?.text == answer)
        #expect(fixture.context.insertedTexts.isEmpty)
        await coordinator.cancel()
    }

    #if canImport(FoundationModels)
    /// The driver starts the signed Debug app twice and checks process exit
    /// before the second launch. Only the file observation, audio and key
    /// backend are synthetic. Both processes use the same encrypted directory.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CADENCE_EVAL_SIGNED_REOPEN"] == "1"))
    func signedApplicationReopensOnlyTheConfirmedCorrection() async throws {
        guard #available(macOS 26.0, *) else {
            Issue.record("The signed local writing probe requires macOS 26")
            return
        }
        let environment = ProcessInfo.processInfo.environment
        let suffix = try #require(environment["CADENCE_REOPEN_SUFFIX"])
        let phase = try #require(environment["CADENCE_REOPEN_PHASE"])
        let app = try #require(environment["CADENCE_REOPEN_APP"])
        try #require(["save", "reopen"].contains(phase))
        try #require(suffix.range(of: #"^[a-f0-9]{32}$"#, options: .regularExpression) != nil)
        let bundle = Bundle.main
        try #require(bundle.bundleIdentifier == "com.darshshah.Cadence.debug")
        try #require(bundle.bundleURL.resolvingSymlinksInPath().path == URL(fileURLWithPath: app).resolvingSymlinksInPath().path)
        let expected = try #require(environment["CADENCE_REOPEN_REVISION"])
        try #require(bundle.object(forInfoDictionaryKey: "CadenceSourceCommit") as? String == expected)
        let parent = URL(fileURLWithPath: "/tmp", isDirectory: true).resolvingSymlinksInPath()
        let directory = parent.appendingPathComponent("cadence-signed-reopen." + suffix, isDirectory: true)
        let file = directory.appendingPathComponent("Update.txt")
        let registry = directory.appendingPathComponent("Memory", isDirectory: true)
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        try #require((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        try #require((attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid())
        try #require([directory, file, registry].allSatisfy { $0.resolvingSymlinksInPath().path == $0.path })
        try #require(try Data(contentsOf: file) == Data("Synthetic Cadence relaunch fixture\n".utf8))
        try #require(FileManager.default.fileExists(atPath: registry.path) == (phase == "reopen"))
        let prior = directory.appendingPathComponent("save.pid")
        let pid = ProcessInfo.processInfo.processIdentifier
        if phase == "reopen" {
            let originalPID = try #require(Int32(try String(contentsOf: prior, encoding: .utf8)))
            try #require(originalPID != pid)
        }
        try await SignedProductRelaunchChecks.run(phase: phase, suffix: suffix, directory: directory)
        let one = "The client is Nila and the pilot is tentative."
        let two = "The client is Neela and the pilot is tentative."
        let speech = "Draft a short update for the client. Thursday, actually Friday. Don’t promise a launch."
        let utterances = phase == "save" ? [
            "Cadence, remember for later that " + one,
            "Cadence, correct saved memory Nila should be Neela."
        ] : [speech]
        let provider = RecordedLocalRevisionProvider()
        let suiteName = "com.example.CadenceSignedReopen." + suffix
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let fixture = ScribeCoordinatorFixture(
            provider: provider, personalizationStore: PersonalizationStore(defaults: defaults),
            engine: RefinementSequenceEngine(texts: utterances)
        )
        let coordinator = fixture.coordinator
        let reader = SavedDocumentReader()
        reader.url = file
        var preferences = ComposePersistentMemoryPreferences(
            isEnabled: true, textEditAllowed: true,
            acceptedDisclosureRevision: ComposePersistentMemoryPreferences.currentDisclosureRevision
        )
        preferences.useFactsInLocalDrafts = true
        let runtime = try ComposePersistentMemoryRuntime(
            consent: .init(preferences: preferences, enabled: { true }),
            domainStore: .init(directoryURL: registry, applicationBundleIdentifier: "com.example.CadenceSignedReopen"),
            adapter: ScribeTextEditDocumentIdentityAdapter(reader: reader),
            enabled: { true }, permissions: { .init(accessibility: true, screenRecording: false) },
            actionIsCurrent: { [weak coordinator] in coordinator?.activeRequestID == $0 },
            targetIsCurrent: { _ in reader.focused },
            onInvalidated: { [weak coordinator] in coordinator?.persistentMemoryDidInvalidate() },
            securityBackend: SignedReopenFixtureKey()
        )
        defer { runtime.updatePreferences(.init()) }
        coordinator.installPersistentMemoryContext(runtime)
        if phase == "save" {
            try runtime.activate(authority: .confirmedByUser)
            for text in [one, two] {
                try await coordinator.beginDirectDictation(mode: .savedMemory)
                await coordinator.finishRecording()
                guard case let .persistentMemoryProposal(proposal) = coordinator.state else {
                    Issue.record("Missing signed-host fact proposal")
                    return
                }
                try #require(proposal.fact == text && proposal.replacingFact == (text == one ? nil : one))
                try #require(coordinator.confirmPersistentMemoryProposal(id: proposal.proposalID))
            }
            try #require(await provider.requests.isEmpty)
        } else {
            try #require(try runtime.openExisting())
            try await coordinator.beginDirectDictation()
            await coordinator.finishRecording()
            let source = try #require(coordinator.sessionFactsReviewSource)
            try #require(source.kind == .saved && source.facts == [two])
            try #require(source.detail(at: 0)?.corrected == true)
            let requests = await provider.requests
            try #require(requests.count == 1)
            let request = requests[0].input
            try #require(request.userMessage.contains(two) && !request.systemMessage.contains(two))
            try #require(![request.systemMessage, request.userMessage, request.preparedDraft ?? ""]
                .contains(where: { $0.contains("Nila") }))
            let result = try #require(coordinator.reviewedResult?.text)
            let binding = try #require(ScribeRequestPolicy.tentativeUpdateBinding(speech, facts: [two]))
            try #require(binding.accepts(result) && !result.contains("Nila"))
            await coordinator.cancel()
        }
        try #require(fixture.context.insertedTexts.isEmpty)
        let receipt = directory.appendingPathComponent(phase + ".pid")
        try Data(String(pid).utf8).write(to: receipt, options: .withoutOverwriting)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CADENCE_EVAL_DOCUMENT_REFINEMENT"] == "1"))
    func localApprovedUpdateKeepsItsMeaningThroughShorterComparisonAndUndo() async throws {
        guard #available(macOS 26.0, *) else {
            Issue.record("Local revision evaluation requires macOS 26")
            return
        }
        let fact = "The client is Nila and the pilot is tentative."
        let speech = "Draft a short update for the client, Thursday, actually Friday, don't promise a launch."
        let binding = try #require(ScribeRequestPolicy.tentativeUpdateBinding(speech, facts: [fact]))
        let provider = RecordedLocalRevisionProvider()
        let fixture = ScribeCoordinatorFixture(
            provider: provider, engine: RefinementSequenceEngine(texts: [speech, "Shorter."])
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact(fact)
        let coordinator = fixture.coordinator
        coordinator.installPersistentMemoryContext(memory)
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let original = try #require(coordinator.reviewedResult?.text)
        try #require(binding.accepts(original))
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        let revised = try #require(coordinator.reviewedResult?.text)
        let calls = await provider.requests
        try #require(calls.count == 2)
        #expect(calls[0].id != calls[1].id)
        #expect(calls[1].input.preparedDraft == revised)
        #expect(calls[1].input.userMessage.contains(original))
        #expect(!calls[1].input.systemMessage.contains(fact))
        #expect(!calls[1].input.userMessage.contains(fact))
        #expect(binding.accepts(revised))
        #expect(revised.utf8.count < original.utf8.count)
        let options = try #require(coordinator.comparisonOptions)
        try #require(options.hasPrevious && coordinator.canUndoRefinement)
        coordinator.toggleComparison(versionID: options.versionID)
        let comparison = try #require(coordinator.comparison)
        #expect(comparison.previous.map(\.text).joined().utf8.elementsEqual(original.utf8))
        #expect(comparison.current.map(\.text).joined().utf8.elementsEqual(revised.utf8))
        coordinator.undoRefinement()
        #expect(coordinator.reviewedResult?.text.utf8.elementsEqual(original.utf8) == true)
        #expect(coordinator.sessionFactsReviewSource?.facts == [fact])
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(fixture.audio.startCount == 2)
        await coordinator.cancel()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CADENCE_EVAL_DOCUMENT_RETRY"] == "1"))
    func localPilotComparesPreparedDraftForcedGenerationAndCoordinatorRetry() async throws {
        guard #available(macOS 26.0, *) else {
            Issue.record("Local pilot evaluation requires macOS 26")
            return
        }
        let fact = "The client is Nila and the pilot is tentative."
        let speech = "Draft a short update for the client. Thursday, actually Friday. Don’t promise a launch."
        let request = ScribeRequest.directDictation(processedDictation: speech)
        let first = try ScribeRequestPolicy.providerSafeInput(
            for: request, destination: .legacyLocal, memoryFacts: [fact]
        )
        let forced = try ScribeRequestPolicy.providerSafeInput(
            for: request, destination: .legacyLocal, memoryFacts: [fact], retryCorrection: true
        )
        let review = ScribeRequestPolicy.DirectDraftReview(request: request, facts: [fact])
        let local = FoundationModelsScribeProvider()
        try #require(local.capabilities.contains(.semanticGeneration))
        try #require(first.preparedDraft != nil && forced.preparedDraft == nil)
        let prepared = try await local.generate(.init(id: request.id, input: first))
        let rewritten = try await local.generate(.init(id: request.id, input: forced))
        #expect(prepared.text == first.preparedDraft)
        #expect(first.systemMessage == ScribeRequestPolicy.writingPrinciples)
        #expect(first.userMessage.contains(fact))
        #expect(forced.userMessage == prepared.text)
        #expect(!forced.systemMessage.contains(fact))
        #expect(!forced.userMessage.contains("Thursday"))

        // Inject one wrong candidate to reach the same user retry action used
        // by the app. This is not a claim that the first model call failed.
        let provider = PilotRepairProvider()
        let fixture = ScribeCoordinatorFixture(
            provider: provider, engine: StubScribeTranscriptionEngine(text: speech)
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact(fact)
        let coordinator = fixture.coordinator
        coordinator.installPersistentMemoryContext(memory)
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        try #require(coordinator.failure == .spokenCorrectionMismatch)
        try #require(coordinator.canRetryGeneration)
        #expect(coordinator.reviewedResult == nil)
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(await provider.requests.count == 1)
        await coordinator.retryGeneration()
        let calls = await provider.requests
        try #require(calls.count == 2)
        #expect(calls[0].id == calls[1].id)
        #expect(calls[0].resultBinding != calls[1].resultBinding)
        for (sent, expected) in zip(calls.map(\.input), [first, forced]) {
            #expect(sent.systemMessage.utf8.elementsEqual(expected.systemMessage.utf8))
            #expect(sent.userMessage.utf8.elementsEqual(expected.userMessage.utf8))
            #expect(sent.preparedDraft == expected.preparedDraft)
            #expect(!sent.userMessage.contains("rejected-output"))
        }
        let repaired = try #require(coordinator.reviewedResult?.text)
        for candidate in [prepared.text, rewritten.text, repaired] {
            let text = try review.validate(candidate)
            #expect(text.contains("Nila"))
            #expect(text.lowercased().contains("pilot") && text.lowercased().contains("tentativ"))
            #expect(text.contains("Friday"))
            #expect(!text.contains("Thursday") && !text.lowercased().contains("launch"))
            #expect(!text.contains("rejected-output"))
        }
        #expect(coordinator.sessionFactsReviewSource?.facts == [fact])
        #expect(coordinator.literalTranscript == speech)
        #expect(coordinator.reviewedHistoryDraft() == nil)
        #expect(fixture.audio.startCount == 1)
        #expect(fixture.context.insertedTexts.isEmpty)
        print("Synthetic pilot, 1 prepared path, 1 forced rewrite, 1 injected rejection, 1 explicit retry")
        print("Synthetic pilot forced and retry identical = \(rewritten.text.utf8.elementsEqual(repaired.utf8))")
        await coordinator.cancel()
    }
    #endif

    @Test
    func failedCorrectionCanBeRetriedWithoutReRecording() async throws {
        let speech = "Tell Mira the fee is €30, actually €35."
        let answer = "Mira, the fee is €35."
        let provider = RefinementSequenceProvider(outputs: ["Mira, the fee is €30.", answer])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: StubScribeTranscriptionEngine(text: speech))
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        #expect(coordinator.failure == .spokenCorrectionMismatch)
        #expect(coordinator.canRetryGeneration)
        await coordinator.retryGeneration()
        #expect(coordinator.reviewedResult?.text == answer)
        #expect(coordinator.failure == nil)
        #expect(fixture.audio.startCount == 1)
        #expect(await provider.requests.count == 2)
        #expect(fixture.context.insertedTexts.isEmpty)
        await coordinator.cancel()
    }

    @Test
    func retryDelayUpdatesOnlyTheCurrentReviewAndNeverStartsAnAction() async throws {
        enum End: CaseIterable { case leaveOpen, dismiss, changeAccount, revoke, useWords, quota, refused }
        struct Before {
            let count: Int
            let state: ScribeSessionState
            let review: String?
        }
        var observations = [(End, ScribeCoordinatorFixture, DelayedProviderFixture, Before, () -> (Int, Int))]()
        for end in End.allCases {
            let failure = ScribeProviderFailure(
                phase: .generation, category: end == .quota ? .balanceRequired : end == .refused ? .providerRejected : .rateLimited,
                retryDisposition: end == .refused ? .none : .manualAfterWait, retryAfterSeconds: 1
            )
            let provider = DelayedProviderFixture(failure: failure)
            let fixture = ScribeCoordinatorFixture(provider: provider)
            let control = fixture.coordinator
            var updates = 0, events = 0
            control.onProviderRetryAvailable = { updates += 1 }
            control.onStateChange = { _ in events += 1 }
            try await control.beginDirectDictation()
            await control.finishRecording()
            try #require(control.providerFailure == failure)
            #expect(!control.canRetryGeneration)
            await control.retryGeneration()
            #expect(await provider.count == 1)
            switch end {
            case .dismiss: await control.dismissPanel()
            case .changeAccount: control.invalidateProviderWork()
            case .revoke: await control.cancel()
            case .useWords: control.useLiteralTranscript()
            default: break
            }
            control.hideMemoryNoticeOnSleep()
            let prior = Before(count: events, state: control.state, review: control.reviewedResult?.text)
            observations.append((end, fixture, provider, prior, { (updates, events) }))
        }
        try await Task.sleep(for: .milliseconds(1_250))
        for (end, fixture, provider, before, counts) in observations {
            let control = fixture.coordinator
            control.refreshMemoryDeadlines()
            let (updates, events) = counts()
            #expect(updates == (end == .leaveOpen ? 1 : 0), "Unexpected retry notification for \(end)")
            #expect(events == before.count && control.state == before.state)
            #expect(control.reviewedResult?.text == before.review)
            #expect(await provider.count == 1)
            #expect(fixture.audio.startCount == 1 && fixture.arbiter.activeKind == nil)
            #expect(fixture.context.insertedTexts.isEmpty)
            #expect(control.canRetryGeneration == (end == .leaveOpen), "Unexpected retry authority for \(end)")
            if end == .leaveOpen {
                await control.retryGeneration()
                #expect(await provider.count == 2)
                #expect(control.reviewedResult?.text == "Retry by hand")
            }
            await control.cancel()
        }
    }

    @Test
    func interruptedCorrectionRepairAndDoubleRetryKeepOnlyTheFinalTerms() async throws {
        let speech = "Tell Mira the call is Tuesday, actually Wednesday, sorry Friday. Spend at most $500, actually $650."
        let provider = PausedCorrectionRepair()
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: StubScribeTranscriptionEngine(text: speech))
        let control = fixture.coordinator
        try await control.beginDirectDictation()
        await control.finishRecording()
        try #require(control.failure == .spokenCorrectionMismatch)
        let firstFailure = try #require(control.literalFailureGeneration)
        await control.retryGeneration()
        try #require(control.failure == .provider(.timedOut))
        let secondFailure = try #require(control.literalFailureGeneration)
        let retry = Task { await control.retryGeneration() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await !provider.waiting, ContinuousClock.now < deadline { await Task.yield() }
        guard await provider.waiting else {
            await provider.release()
            await control.cancel()
            Issue.record("The authorized repair never reached its provider")
            return
        }
        await control.retryGeneration()
        control.reviewFailedRecording(generation: firstFailure)
        control.reviewFailedRecording(generation: secondFailure)
        await provider.release()
        await retry.value
        let calls = await provider.requests
        try #require(calls.count == 3)
        #expect(calls[1].id == calls[2].id && calls[1].resultBinding != calls[2].resultBinding)
        #expect(calls[1].input.systemMessage.utf8.elementsEqual(calls[2].input.systemMessage.utf8))
        #expect(calls[1].input.userMessage.utf8.elementsEqual(calls[2].input.userMessage.utf8))
        #expect(calls[1].input.preparedDraft == calls[2].input.preparedDraft)
        let compiled = [calls[2].input.systemMessage, calls[2].input.userMessage,
                        calls[2].input.preparedDraft ?? ""].joined(separator: "\n")
        for value in ["Mira", "Friday", "at most $650"] { #expect(compiled.contains(value)) }
        for stale in ["Tuesday", "Wednesday", "$500", "rejected-proposal"] { #expect(!compiled.contains(stale)) }
        try #require(control.reviewedResult?.text == "Mira, the call is Friday. Spend at most $650.")
        let original = try #require(control.editableDraft)
        let initialCopy = try #require(control.prepareReviewedCopy())
        try control.editReviewedDraft("Mira, Friday. Spend at most $650.", baseVersionID: original.id)
        let edited = try #require(control.editableDraft)
        #expect(!control.stillOwnsCopy(initialCopy))
        let editedCopy = try #require(control.prepareReviewedCopy())
        control.undoRefinement()
        #expect(!control.stillOwnsCopy(editedCopy))
        #expect(!control.authorizeDraftEdit(baseVersionID: edited.id))
        control.reviewFailedRecording(generation: secondFailure)
        #expect(control.reviewedResult?.text == original.text && control.literalTranscript == speech)
        #expect(fixture.audio.startCount == 1 && fixture.context.insertedTexts.isEmpty)
        #expect(await provider.requests.count == 3)
        await control.cancel()
    }

    @Test
    func correctionRetryCompilesOnlyFinalTermsAndNeverReplaysRejectedText() async throws {
        let speech = "Tell Mira the call is Tuesday, actually Wednesday, sorry Friday. Spend at most $500, actually $650."
        let answer = "Mira, the call is Friday. Spend at most $650."
        let provider = RefinementSequenceProvider(outputs: [
            "Mira, the call is Tuesday. Spend at most $650. Rejected-output-marker.", answer
        ])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: StubScribeTranscriptionEngine(text: speech))
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        #expect(coordinator.failure == .spokenCorrectionMismatch)
        #expect(await provider.requests.count == 1)
        await coordinator.retryGeneration()
        let calls = await provider.requests
        try #require(calls.count == 2)
        #expect(calls[0].id == calls[1].id)
        #expect(calls[0].resultBinding != calls[1].resultBinding)
        #expect(calls[0].input != calls[1].input)
        let retry = calls[1].input
        let compiled = [retry.systemMessage, retry.userMessage, retry.preparedDraft ?? ""].joined(separator: "\n")
        for stale in ["Tuesday", "Wednesday", "$500", "Rejected-output-marker"] {
            #expect(!compiled.contains(stale))
        }
        #expect(compiled.contains("Friday"))
        #expect(compiled.contains("at most $650"))
        #expect(coordinator.literalTranscript == speech)
        #expect(coordinator.reviewedResult?.text == answer)
        #expect(fixture.audio.startCount == 1)
        #expect(fixture.context.insertedTexts.isEmpty)
        await coordinator.cancel()
    }

    @Test
    func correctingADateDoesNotConfirmATentativePlan() async throws {
        let speech = "Tell Alma we might open Monday, actually Wednesday. Training is Friday."
        let answer = "Alma, we may open Wednesday. Training is Friday."
        let provider = RefinementSequenceProvider(outputs: [
            "Alma, we will open Wednesday. Training might be Friday.", answer
        ])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: StubScribeTranscriptionEngine(text: speech))
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        #expect(coordinator.failure == .spokenCorrectionMismatch)
        #expect(coordinator.reviewedResult == nil)
        #expect(coordinator.literalRecoveryTranscript == speech)
        #expect(await provider.requests.count == 1)
        await coordinator.retryGeneration()
        #expect(coordinator.reviewedResult?.text == answer)
        #expect(fixture.audio.startCount == 1)
        #expect(fixture.context.insertedTexts.isEmpty)
        await coordinator.cancel()
    }

    @Test
    func correctedSpendingLimitCannotBecomeAMinimum() async throws {
        let speech = "Tell Mira we can spend at most $500, actually $650."
        let answer = "Mira, we can spend up to $650."
        let provider = RefinementSequenceProvider(outputs: ["Mira, we can spend at least $650.", answer])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: StubScribeTranscriptionEngine(text: speech))
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let input = try #require(await provider.requests.first?.input)
        #expect(input.userMessage.contains("Final corrected values: at most $650."))
        #expect(coordinator.failure == .spokenCorrectionMismatch)
        #expect(coordinator.reviewedResult == nil)
        #expect(coordinator.literalRecoveryTranscript == speech)
        await coordinator.retryGeneration()
        #expect(coordinator.reviewedResult?.text == answer)
        #expect(fixture.audio.startCount == 1)
        #expect(fixture.context.insertedTexts.isEmpty)
        await coordinator.cancel()
    }

    @Test
    func correctedBudgetCannotLoseItsMagnitudeOrBillingInterval() async throws {
        let speech = "Tell Mira the budget is $1 million, actually $2 million per year."
        let answer = "Mira, the budget is $2,000,000/year."
        let provider = RefinementSequenceProvider(outputs: [
            "Mira, the budget is $2 per year.", "Mira, the budget is $2 million per month.", answer
        ])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: StubScribeTranscriptionEngine(text: speech))
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let input = try #require(await provider.requests.first?.input)
        #expect(input.userMessage.contains("Final corrected values: $2 million per year."))
        for _ in 0..<2 {
            #expect(coordinator.failure == .spokenCorrectionMismatch)
            #expect(coordinator.reviewedResult == nil)
            #expect(coordinator.literalRecoveryTranscript == speech)
            await coordinator.retryGeneration()
        }
        #expect(coordinator.reviewedResult?.text == answer)
        #expect(fixture.audio.startCount == 1)
        #expect(fixture.context.insertedTexts.isEmpty)
        await coordinator.cancel()
    }

    @Test
    func correctedAfternoonAppointmentCanRetryWithoutRecording() async throws {
        let speech = "Tell Mira the call is at 14:00, actually 15:30."
        let answer = "Mira, the call is at 3:30 PM."
        let provider = RefinementSequenceProvider(outputs: ["Mira, the call is at 3:30 AM.", answer])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: StubScribeTranscriptionEngine(text: speech))
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let input = try #require(await provider.requests.first?.input)
        #expect(input.userMessage.contains("Final corrected values: 15:30."))
        #expect(coordinator.failure == .spokenCorrectionMismatch)
        #expect(coordinator.reviewedResult == nil)
        #expect(coordinator.literalRecoveryTranscript == speech)
        await coordinator.retryGeneration()
        #expect(coordinator.reviewedResult?.text == answer)
        #expect(fixture.audio.startCount == 1)
        #expect(fixture.context.insertedTexts.isEmpty)
        await coordinator.cancel()
    }

    @Test
    func weekdayRepairCannotChangeTheUncorrectedFee() async throws {
        let speech = "Tell Mira the workshop is Wednesday, actually Thursday, and costs $55."
        let answer = "Mira, the workshop is Thursday and costs $55."
        let provider = RefinementSequenceProvider(outputs: ["Mira, the workshop is Thursday and costs $550.", answer])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: StubScribeTranscriptionEngine(text: speech))
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        #expect(coordinator.failure == .spokenCorrectionMismatch)
        #expect(coordinator.reviewedResult == nil)
        #expect(coordinator.literalRecoveryTranscript == speech)
        #expect(fixture.context.insertedTexts.isEmpty)
        await coordinator.retryGeneration()
        #expect(coordinator.reviewedResult?.text == answer)
        #expect(fixture.context.insertedTexts.isEmpty)
        await coordinator.cancel()
    }

    @Test
    func supersededSpokenValuesCannotReachReview() async throws {
        let speech = "Tell Lena the workshop is Wednesday, actually Thursday, and the fee is $45, sorry, $55."
        for bad in [
            "Lena, the workshop is Wednesday and the fee is $55.",
            "Lena, the workshop is Thursday and the fee is $45.",
            "Lena, the workshop is Thursday and the fee is $550.",
            "Lena, the workshop is Thursday.",
            "Lena, the workshop is Wednesday, actually Thursday, and the fee is $55."
        ] {
            let provider = CapturingScribeProvider(resultText: bad)
            let fixture = ScribeCoordinatorFixture(provider: provider, engine: StubScribeTranscriptionEngine(text: speech))
            let coordinator = fixture.coordinator
            try await coordinator.beginDirectDictation()
            await coordinator.finishRecording()
            #expect(coordinator.reviewedResult == nil)
            #expect(coordinator.failure == .spokenCorrectionMismatch)
            #expect(coordinator.literalRecoveryTranscript == speech)
            #expect(coordinator.canReviewLiteralAfterFailure)
            #expect(fixture.context.insertedTexts.isEmpty)
            #expect(await provider.requests.count == 1)
            await coordinator.cancel()
        }
    }

    @Test(arguments: [false, true])
    func interruptedComposeRequiresExplicitReview(wordsOnly: Bool) async throws {
        let provider = CapturingScribeProvider(resultText: "Must not run")
        let fixture = ScribeCoordinatorFixture(provider: provider)
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation(transcriptOnly: wordsOnly)
        let interrupt = try #require(fixture.audio.interrupt)
        interrupt()
        await coordinator.finishRecording()
        #expect(coordinator.failure == .captureInterrupted)
        #expect(coordinator.reviewedResult == nil)
        #expect(coordinator.canReviewLiteralAfterFailure)
        #expect(!coordinator.canRetryGeneration)
        #expect(coordinator.activeProviderKind == nil)
        #expect(fixture.arbiter.activeKind == nil)
        await coordinator.retryGeneration()
        coordinator.useLiteralTranscript()
        #expect(coordinator.reviewedResult?.text == "Spoken request")
        #expect(coordinator.isTranscriptOnly)
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(await provider.requests.isEmpty)
    }

    @Test
    func interruptedMemoryCommandCannotBeUsedAsDraft() async throws {
        let fixture = ScribeCoordinatorFixture(engine: StubScribeTranscriptionEngine(
            text: "Cadence, remember for later that this project uses SwiftUI."
        ))
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        fixture.audio.interrupt?()
        await coordinator.finishRecording()
        #expect(coordinator.failure == .captureInterrupted)
        #expect(coordinator.literalRecoveryTranscript == nil)
        coordinator.useLiteralTranscript()
        #expect(coordinator.reviewedResult == nil)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func interruptedRefinementPreservesDraftWithoutDispatch() async throws {
        let provider = RefinementSequenceProvider(outputs: ["Hi Maya, the draft is ready.", "Unexpected edit"])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: RefinementSequenceEngine(
            texts: ["Tell Maya the draft is ready.", "Remove the last sentence."]
        ))
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let original = try #require(coordinator.reviewedResult)
        try await coordinator.beginRefinement()
        fixture.audio.interrupt?()
        let deadline = ContinuousClock.now + .seconds(2)
        while coordinator.failure == nil, ContinuousClock.now < deadline { await Task.yield() }
        #expect(coordinator.failure == .captureInterrupted)
        #expect(coordinator.reviewedResult == original)
        #expect(coordinator.lastRefinementInstruction == nil)
        #expect(await provider.requests.count == 1)
        #expect(fixture.arbiter.activeKind == nil)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func overloadedComposeCaptureNeverDispatchesPartialSpeech() async throws {
        let provider = CapturingScribeProvider(resultText: "Must not run")
        let fixture = ScribeCoordinatorFixture(provider: provider)
        fixture.audio.chunkCount = 512
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(await provider.requests.isEmpty)
        #expect(fixture.coordinator.failure == .captureInterrupted)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(!fixture.coordinator.canRetryGeneration)
        #expect(!fixture.audio.isCapturing)
        fixture.coordinator.useLiteralTranscript()
        #expect(fixture.coordinator.reviewedResult?.text == "Spoken request")
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(await provider.requests.isEmpty)
        #expect(fixture.arbiter.activeKind == nil)
    }

    enum ReturnScenario: CaseIterable {
        case uninterrupted, switched, memoryOnly, reviewHere, expired, revoked, replaced, forgotten, documentForgotten, consentChanged
        case renamed, moved, savedAs, duplicate, replacedAtPath, unsaved, fileReadRevoked
        case reopenDenied, eraseAfterRollback, eraseDenied

        var changesFileDuringGeneration: Bool {
            switch self {
            case .renamed, .moved, .savedAs, .duplicate, .replacedAtPath, .unsaved, .fileReadRevoked: return true
            default: return false
            }
        }
    }

    @Test
    func shortSavedCorrectionSurvivesReopeningAndForgetting() async throws {
        try await exerciseDocumentFact(scenario: .uninterrupted)
    }

    @Test(arguments: ReturnScenario.allCases.filter { $0 != .uninterrupted })
    func confirmedDocumentFactReachesOnlyItsOwnLocalProviderRequest(scenario: ReturnScenario) async throws {
        try await exerciseDocumentFact(scenario: scenario)
    }

    private func exerciseDocumentFact(scenario: ReturnScenario) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        func savedDocument(_ project: String) throws -> URL {
            let folder = directory.appendingPathComponent(project)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("Update.txt")
            try Data().write(to: file)
            return file
        }
        let first = try savedDocument("A")
        let second = try savedDocument("B")
        let reader = SavedDocumentReader()
        reader.url = first
        let fact = "The client is Nila and the pilot is tentative."
        let corrected = "The client is Neela and the pilot is tentative."
        let request = "Draft a short update for the client. Thursday, actually Friday. Don’t promise a launch."
        let provider = RefinementSequenceProvider(outputs: [
            "Nila, we’re tentatively planning the pilot for Friday.", "Friday is tentative.",
            scenario == .switched ? "Nila, the pilot is tentative for Friday." : "Neela, the pilot is tentative for Friday.",
            "Friday is tentative.",
            "Friday is tentative."
        ])
        let recover = "Cadence, recover my draft."
        let interrupted = scenario != .uninterrupted
        if interrupted {
            await provider.beforeFirstResult {
                reader.focused = false
                if scenario == .replaced { reader.url = second }
                if scenario == .revoked { reader.trusted = false }
                guard scenario.changesFileDuringGeneration else { return }
                // Keep the same window and navigation tokens. Only the file
                // evidence changes between dispatch and the late result.
                do {
                    let manager = FileManager.default
                    let sibling = first.deletingLastPathComponent()
                    let alternate = sibling.appendingPathComponent("Changed.txt")
                    switch scenario {
                    case .renamed:
                        try manager.moveItem(at: first, to: alternate)
                        reader.changeFileInCurrentWindow(to: alternate)
                    case .moved:
                        let folder = directory.appendingPathComponent("Moved", isDirectory: true)
                        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
                        let moved = folder.appendingPathComponent(first.lastPathComponent)
                        try manager.moveItem(at: first, to: moved)
                        reader.changeFileInCurrentWindow(to: moved)
                    case .savedAs:
                        try Data(contentsOf: first).write(to: alternate, options: .withoutOverwriting)
                        reader.changeFileInCurrentWindow(to: alternate)
                    case .duplicate:
                        try manager.copyItem(at: first, to: alternate)
                        reader.changeFileInCurrentWindow(to: alternate)
                    case .replacedAtPath:
                        try manager.moveItem(at: first, to: alternate)
                        try Data().write(to: first, options: .withoutOverwriting)
                    case .unsaved:
                        reader.changeFileInCurrentWindow(to: nil)
                    case .fileReadRevoked:
                        try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: first.path)
                        #expect(!manager.isReadableFile(atPath: first.path))
                    default: break
                    }
                } catch {
                    Issue.record("Could not create the requested file transition")
                }
            }
        }
        var commands = interrupted ? [recover, request, recover] : [request]
        if scenario.changesFileDuringGeneration { commands = [request] }
        if scenario == .reopenDenied || scenario == .eraseAfterRollback || scenario == .eraseDenied {
            commands = ["Cadence, what do you remember for this document?"]
        }
        if scenario == .documentForgotten {
            commands.insert("Cadence, forget saved facts for this document.", at: 2)
        }
        if scenario == .reviewHere { commands = ["Separate note."] }
        if scenario == .switched { commands.append("Shorter.") }
        if interrupted { commands.append(recover) }
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: RefinementSequenceEngine(texts: [
            "Cadence, remember for later that " + fact, request
        ] + commands + [
            "Cadence, correct saved memory Nila should be Neela.",
            request, request, "Cadence, remember for later that the tooling uses SwiftUI.",
            "Cadence, forget saved fact Neela.", "Cadence, forget saved fact " + corrected,
            "Cadence, what do you remember for this document?",
            "Cadence, forget saved facts for this document.", request
        ]))
        let coordinator = fixture.coordinator
        var preferences = ComposePersistentMemoryPreferences(
            isEnabled: true, textEditAllowed: true,
            acceptedDisclosureRevision: ComposePersistentMemoryPreferences.currentDisclosureRevision
        )
        preferences.useFactsInLocalDrafts = true
        let now = Date.now
        let backend = DomainKeyBackend()
        final class Access { var enabled = true }
        let access = Access()
        func makeRuntime() throws -> ComposePersistentMemoryRuntime {
            try ComposePersistentMemoryRuntime(
                consent: ComposePersistentMemoryConsentController(
                    preferences: preferences, enabled: { access.enabled }, now: { now }
                ),
                domainStore: ScribePersistentMemoryDomainStore(
                    directoryURL: directory.appendingPathComponent("Memory", isDirectory: true),
                    applicationBundleIdentifier: "com.example.CadenceTests"
                ),
                adapter: ScribeTextEditDocumentIdentityAdapter(reader: reader),
                enabled: { access.enabled }, permissions: { .init(accessibility: reader.trusted, screenRecording: false) },
                actionIsCurrent: { [weak coordinator] in coordinator?.activeRequestID == $0 },
                targetIsCurrent: { _ in reader.focused }, now: { now.addingTimeInterval(reader.elapsed) },
                onInvalidated: { [weak coordinator] in coordinator?.persistentMemoryDidInvalidate() },
                securityBackend: backend
            )
        }
        let runtime = try makeRuntime()
        var menuHandle: PausedDraftHandle?
        runtime.onPausedDraftChange = { menuHandle = $0 }
        try runtime.activate(authority: .confirmedByUser)
        coordinator.installPersistentMemoryContext(runtime)
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        guard case let .persistentMemoryProposal(proposal) = coordinator.state else {
            Issue.record("Expected a save proposal before local generation")
            return
        }
        #expect(proposal.fact == fact)
        #expect(await provider.requests.isEmpty)
        try #require(coordinator.confirmPersistentMemoryProposal(id: proposal.proposalID))
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        if interrupted {
            if scenario == .replaced || scenario == .revoked || scenario.changesFileDuringGeneration {
                #expect(coordinator.failure == .memoryUnavailable)
                #expect(menuHandle == nil)
            } else if case let .memoryNotice(notice) = coordinator.state {
                #expect(notice.title == "Draft paused")
                #expect(!notice.detail.contains("Nila"))
            } else {
                Issue.record("Expected a content-free recovery notice")
            }
            #expect(coordinator.reviewedResult == nil)
            #expect(coordinator.takeReviewedDraftForCopy() == nil)
            #expect(coordinator.literalRecoveryTranscript == nil)
            #expect(fixture.context.insertedTexts.isEmpty)
            reader.focused = true
            reader.trusted = true
            if scenario == .reopenDenied || scenario == .eraseAfterRollback || scenario == .eraseDenied {
                try #require(runtime.pausedDraft != nil && menuHandle != nil)
                let provisions = backend.provisionAttempts
                var unavailable = 0
                runtime.onMaintenanceUnavailable = { unavailable += 1 }
                if scenario == .eraseDenied {
                    backend.denyReads(after: 0)
                    #expect(throws: (any Error).self) { try runtime.forgetAll(authority: .confirmedByUser) }
                    #expect(!runtime.isOpen && runtime.pausedDraft == nil && menuHandle == nil)
                    #expect(throws: (any Error).self) { try runtime.openExisting() }
                    backend.denyReads(after: nil)
                    try #require(try runtime.openExisting())
                } else {
                    if scenario == .reopenDenied {
                        // Forget reads once at preflight and once for the encrypted
                        // transaction. Fail the next read in the first maintenance
                        // cycle, after the empty manifest has been committed.
                        backend.denyReads(after: 2)
                    } else {
                        access.enabled = false
                        var disabled = preferences
                        disabled.isEnabled = false
                        runtime.updatePreferences(disabled)
                        #expect(!runtime.isOpen)
                    }
                    try #require(try runtime.forgetAll(authority: .confirmedByUser))
                    #expect(!runtime.isOpen && runtime.pausedDraft == nil && menuHandle == nil)
                    if scenario == .reopenDenied {
                        #expect(unavailable == 1 && runtime.maintenanceFailure == .unavailable)
                        #expect(throws: (any Error).self) { try runtime.openExisting() }
                        backend.denyReads(after: nil)
                    } else {
                        #expect(try !runtime.openExisting())
                        access.enabled = true
                    }
                }
                #expect(backend.provisionAttempts == provisions)
                await coordinator.cancel()
                let fresh = try makeRuntime()
                try #require(try fresh.openExisting())
                coordinator.installPersistentMemoryContext(fresh)
                try await coordinator.beginDirectDictation(mode: .savedMemory)
                await coordinator.finishRecording()
                guard case let .memoryNotice(check) = coordinator.state else {
                    Issue.record("Expected a fresh store inspection")
                    return
                }
                if scenario == .eraseDenied {
                    #expect(check.detail.contains(fact))
                } else {
                    #expect(check.detail == "Nothing is saved for this document.")
                }
                #expect(backend.provisionAttempts == provisions)
                #expect(await provider.requests.count == 1)
                #expect(fixture.context.insertedTexts.isEmpty)
                await coordinator.cancel()
                return
            }
            if scenario.changesFileDuringGeneration {
                await coordinator.cancel()
                // The original document's fact must not be retrieved even
                // for a new action in this same, apparently unchanged window.
                try await coordinator.beginDirectDictation()
                await coordinator.finishRecording()
                let calls = await provider.requests
                try #require(calls.count == 2)
                #expect(calls[0].input.userMessage.contains(fact))
                let fresh = calls[1].input
                #expect(![fresh.systemMessage, fresh.userMessage, fresh.preparedDraft ?? ""].contains {
                    $0.contains("Nila") || $0.contains("pilot")
                })
                #expect(coordinator.sessionFactsReviewSource == nil && menuHandle == nil)
                #expect(fixture.context.insertedTexts.isEmpty)
                await coordinator.cancel()
                return
            }
            reader.url = second
            if scenario == .reviewHere {
                guard case let .memoryNotice(paused) = coordinator.state else {
                    Issue.record("Expected paused review")
                    return
                }
                let starts = fixture.audio.startCount
                let captures = fixture.context.captureCount
                await coordinator.reviewPausedDraft(requestID: UUID())
                #expect(fixture.context.captureCount == captures)
                await coordinator.reviewPausedDraft(requestID: paused.requestID)
                guard case let .memoryNotice(retry) = coordinator.state else {
                    Issue.record("A different document must leave the recovery action available")
                    return
                }
                #expect(retry.lifetime == paused.lifetime && retry.requestID == paused.requestID)
                #expect(!retry.detail.contains("Nila") && coordinator.sessionFactsReviewSource == nil)
                #expect(coordinator.takeReviewedDraftForCopy() == nil && fixture.context.insertedTexts.isEmpty)
                await coordinator.dismissPanel()
                let kept = try #require(menuHandle)
                #expect(kept.id == retry.requestID && kept.expiresAt == paused.lifetime?.expiresAt)
                // Cancel while target preparation is in flight, then return to
                // exactly the same visible state. Both late outcomes must be inert.
                for fail in [false, true] {
                    let gate = SuspendedDispatchAuthorization()
                    let previousCaptures = fixture.context.captureCount
                    fixture.context.beforePreparation = {
                        _ = await gate.authorize()
                        if fail { throw ScribeContextError.targetChanged }
                    }
                    let pendingReview = Task {
                        await coordinator.reviewPausedDraft(requestID: kept.id, fromMenu: true)
                    }
                    await gate.waitUntilEntered()
                    await coordinator.dismissPanel()
                    let restored = coordinator.presentationRevision
                    fixture.context.beforePreparation = nil
                    await gate.resume()
                    await pendingReview.value
                    #expect(coordinator.state == .idle && coordinator.presentationRevision == restored)
                    #expect(menuHandle == kept && !coordinator.isPreparingPausedReview)
                    #expect(fixture.context.captureCount == previousCaptures && fixture.audio.startCount == starts)
                    #expect(fixture.context.insertedTexts.isEmpty && coordinator.reviewedResult == nil)
                }
                await coordinator.reviewPausedDraft(requestID: retry.requestID)
                #expect(coordinator.reviewedResult == nil)
                try await coordinator.beginDirectDictation(mode: .wordsOnly)
                let currentRequest = try #require(coordinator.activeRequestID)
                let currentPresentation = coordinator.presentationRevision
                coordinator.dismissMemoryNotice(requestID: retry.requestID)
                coordinator.discardPausedDraft(requestID: retry.requestID)
                #expect(coordinator.activeRequestID == currentRequest && fixture.audio.isCapturing)
                #expect(coordinator.presentationRevision == currentPresentation && menuHandle == kept)
                await coordinator.finishRecording()
                try await coordinator.insertReviewedResult()
                #expect(fixture.context.insertedTexts == ["Separate note."] && menuHandle == kept)
                reader.url = first
                await coordinator.reviewPausedDraft(requestID: kept.id, fromMenu: true)
                let recovered = try #require(coordinator.reviewedResult)
                #expect(menuHandle == nil)
                #expect(recovered.requestID != paused.requestID)
                #expect(coordinator.takeReviewedDraftForCopy() == "Nila, we’re tentatively planning the pilot for Friday.")
                #expect(coordinator.activeProviderKind == nil && coordinator.reviewedHistoryDraft() == nil)
                #expect(coordinator.literalTranscript == nil && !coordinator.canRefineReviewedDraft)
                let original = try #require(coordinator.editableDraft)
                #expect(coordinator.authorizeDraftEdit(baseVersionID: original.id))
                #expect(coordinator.draftRevisionSession?.originalSpokenRequest.isEmpty == true)
                let correction = "Nila, Friday is tentative for the pilot."
                try coordinator.editReviewedDraft(correction, baseVersionID: original.id)
                let edited = try #require(coordinator.editableDraft)
                #expect(coordinator.comparisonOptions?.hasTranscript == false)
                coordinator.toggleComparison(versionID: edited.id, source: .transcript)
                #expect(coordinator.comparison == nil)
                coordinator.toggleComparison(versionID: edited.id)
                #expect(coordinator.comparison?.previous.map(\.text).joined() == recovered.text)
                #expect(coordinator.comparison?.current.map(\.text).joined() == correction)
                coordinator.undoRefinement()
                #expect(coordinator.takeReviewedDraftForCopy() == recovered.text)
                coordinator.restoreRevision(from: original.id, to: edited.id)
                #expect(coordinator.takeReviewedDraftForCopy() == correction)
                #expect(coordinator.sessionFactsReviewSource?.facts == [fact])
                #expect(coordinator.reviewedHistoryDraft() == nil && coordinator.takeUnpolishedDraftForCopy() == nil)
                // Only the intervening words-only note needed another recording.
                #expect(fixture.context.captureCount == captures + 3 && fixture.audio.startCount == starts + 1)
                #expect(await provider.requests.count == 1)
                #expect(fixture.context.insertedTexts == ["Separate note."])
                try await coordinator.insertReviewedResult()
                #expect(fixture.context.insertedTexts == ["Separate note.", correction])
                await coordinator.cancel()
                return
            }
            try await coordinator.beginDirectDictation(mode: scenario == .memoryOnly ? .savedMemory : .writing)
            await coordinator.finishRecording()
            #expect(coordinator.reviewedResult == nil)
            #expect(coordinator.sessionFactsReviewSource == nil)
            #expect(await provider.requests.count == 1)
            await coordinator.cancel()
        } else {
            #expect(coordinator.sessionFactsReviewSource?.facts == [fact])
            #expect(coordinator.reviewedHistoryDraft() == nil)
            await coordinator.cancel()
        }
        reader.url = second
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        #expect(coordinator.sessionFactsReviewSource == nil)
        let requests = await provider.requests
        try #require(requests.count == 2)
        #expect(requests[0].input.userMessage.contains(fact))
        #expect(!requests[1].input.userMessage.contains("Nila"))
        #expect(!requests[1].input.systemMessage.contains("Nila"))
        #expect(!requests[1].input.userMessage.contains("pilot"))
        await coordinator.cancel()

        reader.url = first
        if interrupted {
            if scenario == .expired {
                let held = try #require(menuHandle)
                reader.elapsed = -3_600
                runtime.refreshPausedDraftDeadline()
                coordinator.refreshMemoryDeadlines()
                #expect(menuHandle?.id == held.id && menuHandle?.expiresAt == held.expiresAt)
                reader.elapsed = 121
                runtime.refreshPausedDraftDeadline()
                coordinator.refreshMemoryDeadlines()
                #expect(menuHandle == nil && runtime.pausedDraft == nil)
                reader.elapsed = 0
                runtime.refreshPausedDraftDeadline()
                #expect(menuHandle == nil && runtime.pausedDraft == nil)
            }
            if scenario == .documentForgotten {
                try await coordinator.beginDirectDictation()
                await coordinator.finishRecording()
                guard case let .persistentMemoryForgetProposal(proposal) = coordinator.state else {
                    Issue.record("Expected a document-specific forget confirmation")
                    return
                }
                try #require(coordinator.confirmPersistentMemoryForgetProposal(id: proposal.proposalID))
            }
            if scenario == .forgotten {
                try #require(try runtime.forgetAll(authority: .confirmedByUser))
            }
            if scenario == .consentChanged {
                var changed = preferences
                changed.useFactsInLocalDrafts = false
                runtime.updatePreferences(changed)
                runtime.updatePreferences(preferences)
            }
            try await coordinator.beginDirectDictation(mode: scenario == .memoryOnly ? .savedMemory : .writing)
            await coordinator.finishRecording()
            #expect(await provider.requests.count == 2)
            if scenario == .memoryOnly {
                #expect(coordinator.activeProviderKind == nil && coordinator.literalTranscript == nil)
                let source = try #require(coordinator.sessionFactsReviewSource)
                #expect(source.facts == [fact] && !source.allowsRegeneration)
                #expect(!coordinator.canRefineReviewedDraft && coordinator.literalRecoveryTranscript == nil)
                #expect(coordinator.reviewedHistoryDraft() == nil && coordinator.screenContextReviewCandidate == nil)
                #expect(coordinator.takeReviewedDraftForCopy() == "Nila, we’re tentatively planning the pilot for Friday.")
                #expect(fixture.context.insertedTexts.isEmpty)
                try await coordinator.insertReviewedResult()
                #expect(fixture.context.insertedTexts == ["Nila, we’re tentatively planning the pilot for Friday."])
            } else if scenario == .switched {
                #expect(coordinator.sessionFactsReviewSource?.facts == [fact])
                #expect(coordinator.takeReviewedDraftForCopy() == "Nila, we’re tentatively planning the pilot for Friday.")
                #expect(coordinator.reviewedHistoryDraft() == nil)
                #expect(coordinator.takeUnpolishedDraftForCopy() == nil)
                #expect(coordinator.unpolishedHistoryDraft() == nil)
                #expect(coordinator.canRefineReviewedDraft)
                try await coordinator.beginRefinement()
                await coordinator.finishRecording()
                #expect(coordinator.reviewedResult?.text == "Nila, the pilot is tentative for Friday.")
                coordinator.undoRefinement()
                #expect(coordinator.sessionFactsReviewSource?.facts == [fact])
                try await coordinator.insertReviewedResult()
                #expect(fixture.context.insertedTexts == ["Nila, we’re tentatively planning the pilot for Friday."])
            } else {
                #expect(coordinator.reviewedResult == nil)
                #expect(fixture.context.insertedTexts.isEmpty)
            }
            await coordinator.cancel()
            try await coordinator.beginDirectDictation(mode: scenario == .memoryOnly ? .savedMemory : .writing)
            await coordinator.finishRecording()
            #expect(coordinator.reviewedResult == nil)
            #expect(await provider.requests.count == (scenario == .switched ? 3 : 2))
            await coordinator.cancel()
            return
        }
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        guard case let .persistentMemoryProposal(correction) = coordinator.state else {
            Issue.record("Expected a correction tied to the first document")
            return
        }
        #expect(correction.replacingFact == fact)
        #expect(correction.fact == corrected)
        try #require(coordinator.confirmPersistentMemoryProposal(id: correction.proposalID))
        runtime.updatePreferences(.init())
        let reopened = try makeRuntime()
        try #require(try reopened.openExisting())
        coordinator.installPersistentMemoryContext(reopened)
        reader.url = first
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        #expect(coordinator.sessionFactsReviewSource?.facts == [corrected])
        let info = try #require(coordinator.sessionFactsReviewSource?.detail(at: 0))
        #expect(info.kind == .saved && info.corrected)
        #expect(info.expiresAt == now.addingTimeInterval(ComposePersistentMemoryPreferences.retentionInterval))
        await coordinator.cancel()
        reader.url = second
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        #expect(coordinator.sessionFactsReviewSource == nil)
        await coordinator.cancel()
        reader.url = first
        try await coordinator.beginDirectDictation(mode: .savedMemory)
        await coordinator.finishRecording()
        guard case let .persistentMemoryProposal(extra) = coordinator.state else {
            Issue.record("Expected unrelated fact review")
            return
        }
        try #require(coordinator.confirmPersistentMemoryProposal(id: extra.proposalID))
        try await coordinator.beginDirectDictation(mode: .savedMemory)
        await coordinator.finishRecording()
        guard case let .memoryNotice(noMatch) = coordinator.state else {
            Issue.record("A partial name cannot authorize forgetting")
            return
        }
        #expect(noMatch.title == "No saved fact changed")
        try await coordinator.beginDirectDictation(mode: .savedMemory)
        await coordinator.finishRecording()
        guard case let .persistentMemoryForgetProposal(single) = coordinator.state else {
            Issue.record("Expected one fact for review")
            return
        }
        #expect(single.factCount == 1 && single.selectedFact == corrected)
        #expect(!single.detail.contains("SwiftUI"))
        #expect(!coordinator.confirmPersistentMemoryForgetProposal(id: UUID()))
        try #require(coordinator.confirmPersistentMemoryForgetProposal(id: single.proposalID))
        try await coordinator.beginDirectDictation(mode: .savedMemory)
        await coordinator.finishRecording()
        guard case let .memoryNotice(remaining) = coordinator.state else {
            Issue.record("Expected remaining document facts")
            return
        }
        #expect(remaining.detail.contains("SwiftUI"))
        #expect(!remaining.detail.contains("Nila") && !remaining.detail.contains("Neela"))
        try await coordinator.beginDirectDictation(mode: .savedMemory)
        await coordinator.finishRecording()
        guard case let .persistentMemoryForgetProposal(forget) = coordinator.state else {
            Issue.record("Expected a scoped forget proposal")
            return
        }
        #expect(forget.factCount == 1 && forget.selectedFact == nil)
        try #require(coordinator.confirmPersistentMemoryForgetProposal(id: forget.proposalID))
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        #expect(coordinator.sessionFactsReviewSource == nil)
        let all = await provider.requests
        try #require(all.count == 5)
        #expect(all[2].input.userMessage.contains(corrected))
        #expect(!all[2].input.userMessage.contains("Nila"))
        #expect(all[3].input == all[1].input)
        #expect(all[4].input == all[1].input)
    }

    @Test
    func savedPhraseCorrectionRequiresOneCompleteOccurrence() throws {
        let fact = "Ask Nila about the pilot."
        for facts in [[fact, "Nila is the reviewer."], ["Ask Nila to call Nila."]] {
            #expect(throws: ComposePersistentMemoryRuntimeError.ambiguousFact) {
                try ComposeMemoryFactMatch.correction(old: "Nila", new: "Neela.", facts: facts)
            }
        }
        #expect(throws: ComposePersistentMemoryRuntimeError.factNotFound) {
            try ComposeMemoryFactMatch.correction(old: "Nila", new: "Neela.", facts: ["Ask Nilam.", "Email Nila@example.org."])
        }
        #expect(throws: ComposePersistentMemoryRuntimeError.factNotFound) {
            try ComposeMemoryFactMatch.correction(old: ".5", new: ".6", facts: ["Order 5 units."])
        }
        let spelling = try ComposeMemoryFactMatch.correction(old: "acme", new: "ACME.", facts: ["Ask Acme."])
        #expect(spelling.text == "Ask ACME.")
        let whole = try ComposeMemoryFactMatch.correction(old: "ask nila about the pilot", new: "Ask Mira.", facts: [fact])
        #expect(whole.text == "Ask Mira.")
    }

    @Test
    func durableVoiceFactRequiresVisibleCurrentActionConfirmation() async throws {
        let provider = CapturingScribeProvider(resultText: "Must not generate")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text:
                "Cadence, remember for later that this project uses SwiftUI.")
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        fixture.coordinator.installPersistentMemoryContext(memory)

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let review: ComposePersistentMemoryReviewProposal
        guard case let .persistentMemoryProposal(proposal) = fixture.coordinator.state else {
            Issue.record("Expected an exact durable-memory proposal")
            return
        }
        review = proposal
        #expect(review.fact == "this project uses SwiftUI.")
        #expect(memory.microphoneWasLiveAtBegin)
        #expect(memory.prepared?.token.id == review.proposalID)
        #expect(memory.confirmed == nil)
        #expect(await provider.requests.isEmpty)
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
        #expect(fixture.coordinator.literalRecoveryTranscript == nil)
        #expect(fixture.coordinator.takeUnpolishedDraftForCopy() == nil)
        #expect(fixture.coordinator.unpolishedHistoryDraft() == nil)
        fixture.coordinator.useLiteralTranscript()
        #expect(fixture.coordinator.state == .persistentMemoryProposal(review))
        await #expect(throws: ScribeCoordinatorError.invalidState) {
            try await fixture.coordinator.insertUnpolishedResult()
        }

        #expect(!fixture.coordinator.confirmPersistentMemoryProposal(id: UUID()))
        #expect(memory.confirmed == nil)
        #expect(fixture.coordinator.confirmPersistentMemoryProposal(id: review.proposalID))
        #expect(memory.confirmed?.token.id == review.proposalID)
        #expect(!fixture.coordinator.confirmPersistentMemoryProposal(id: review.proposalID))
        #expect(memory.confirmationCount == 1)
        guard case let .memoryNotice(notice) = fixture.coordinator.state else {
            Issue.record("Expected a saved-memory notice")
            return
        }
        #expect(notice.requestID == review.requestID)
    }

    @Test(arguments: [false, true])
    func leavingTheUserSessionRetiresOnlyThePendingMemoryDecision(forget: Bool) async throws {
        let fixture = ScribeCoordinatorFixture(engine: StubScribeTranscriptionEngine(text: forget
            ? "Cadence, forget saved facts for this document"
            : "Cadence, remember for later that the release uses SwiftUI."))
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.seedSavedFact("The release target is Friday.")
        let control = fixture.coordinator
        control.installPersistentMemoryContext(memory)
        try await control.beginDirectDictation()
        await control.finishRecording()
        let decision: UUID
        let request: UUID
        switch control.state {
        case let .persistentMemoryForgetProposal(review) where forget:
            (decision, request) = (review.proposalID, review.requestID)
        case let .persistentMemoryProposal(review) where !forget:
            (decision, request) = (review.proposalID, review.requestID)
        default: Issue.record("Expected an active memory decision"); return
        }
        control.hideMemoryNoticeOnSleep()
        control.refreshMemoryDeadlines()
        #expect(control.state == .idle)
        #expect(memory.clearedActionIDs.contains(request))
        #expect(!control.confirmPersistentMemoryProposal(id: decision))
        #expect(!control.confirmPersistentMemoryForgetProposal(id: decision))
        #expect(memory.confirmed == nil && !memory.forgotten)
        #expect(memory.savedFacts.count == 1 && fixture.context.insertedTexts.isEmpty)
    }

    @Test(arguments: [false, true])
    func wakeRechecksTheDocumentBeforeExposingReviewOrRefinement(refining: Bool) async throws {
        let provider = CapturingScribeProvider(resultText: "The SwiftUI project is delayed.")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: RefinementSequenceEngine(texts: ["Write a project update about SwiftUI.", "Make it shorter."])
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The SwiftUI project is delayed.")
        let control = fixture.coordinator
        control.installPersistentMemoryContext(memory)
        try await control.beginDirectDictation()
        await control.finishRecording()
        let staged = try #require(control.prepareReviewedCopy())
        // An unchanged, unexpired document survives the same lifecycle callback.
        control.refreshMemoryDeadlines()
        try #require(control.stillOwnsCopy(staged))
        if refining { try await control.beginRefinement() }
        control.hideMemoryNoticeOnSleep()
        memory.savedFacts.removeAll()
        memory.seedSavedFact("The SwiftUI project is on time.")
        control.refreshMemoryDeadlines()
        #expect(control.failure == .memoryUnavailable)
        #expect(control.reviewedResult == nil && control.draftRevisionSession == nil)
        #expect(!control.isRefining)
        #expect(!control.stillOwnsCopy(staged))
        #expect(control.takeReviewedDraftForCopy() == nil)
        await control.finishRecording()
        #expect(await provider.requests.count == 1)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func cancelledDurableProposalCannotBeSavedLater() async throws {
        let fixture = ScribeCoordinatorFixture(
            engine: StubScribeTranscriptionEngine(text:
                "Cadence, remember for later that the release uses SwiftUI.")
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        fixture.coordinator.installPersistentMemoryContext(memory)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        guard case let .persistentMemoryProposal(review) = fixture.coordinator.state else {
            Issue.record("Expected durable-memory proposal")
            return
        }
        await fixture.coordinator.cancel()
        #expect(!fixture.coordinator.confirmPersistentMemoryProposal(id: review.proposalID))
        #expect(memory.confirmed == nil)
        #expect(memory.clearedActionIDs.contains(review.requestID))
    }

    @Test
    func revokedDurableProposalFailsWithoutSaving() async throws {
        let fixture = ScribeCoordinatorFixture(
            engine: StubScribeTranscriptionEngine(text:
                "Cadence, remember for later that the release uses SwiftUI.")
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        fixture.coordinator.installPersistentMemoryContext(memory)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        guard case let .persistentMemoryProposal(review) = fixture.coordinator.state else {
            Issue.record("Expected durable-memory proposal")
            return
        }
        memory.acceptsExplicitSaves = false
        #expect(!fixture.coordinator.confirmPersistentMemoryProposal(id: review.proposalID))
        #expect(memory.confirmed == nil)
        #expect(fixture.coordinator.failure == .persistentMemoryUnavailable)
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
    }

    @Test
    func durableInspectShowsCurrentFactsWithoutGenerationOrInsertion() async throws {
        let provider = CapturingScribeProvider(resultText: "Must not generate")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text:
                "Cadence, what do you remember for this document?")
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.seedSavedFact("The release uses SwiftUI.")
        fixture.coordinator.installPersistentMemoryContext(memory)

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        guard case let .memoryNotice(notice) = fixture.coordinator.state else {
            Issue.record("Expected saved-memory inspection")
            return
        }
        #expect(notice.detail.contains("The release uses SwiftUI."))
        #expect(await provider.requests.isEmpty)
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
        #expect(fixture.coordinator.literalRecoveryTranscript == nil)
    }

    @Test
    func durableCorrectionReviewsBothFactsAndRequiresCurrentConfirmation() async throws {
        let provider = CapturingScribeProvider(resultText: "Must not generate")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text:
                "Cadence, correct saved memory the release uses UIKit should be the release uses SwiftUI.")
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.seedSavedFact("the release uses UIKit")
        fixture.coordinator.installPersistentMemoryContext(memory)

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        guard case let .persistentMemoryProposal(review) = fixture.coordinator.state else {
            Issue.record("Expected correction review")
            return
        }
        #expect(review.replacingFact == "the release uses UIKit")
        #expect(review.fact == "the release uses SwiftUI.")
        #expect(!fixture.coordinator.confirmPersistentMemoryProposal(id: UUID()))
        #expect(memory.confirmed == nil)
        #expect(fixture.coordinator.confirmPersistentMemoryProposal(id: review.proposalID))
        #expect(memory.confirmed?.record.text == "the release uses SwiftUI.")
        #expect(await provider.requests.isEmpty)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func durableForgetRequiresReviewAndCannotBeConfirmedTwice() async throws {
        let provider = CapturingScribeProvider(resultText: "Must not generate")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text:
                "Cadence, forget saved facts for this document")
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.seedSavedFact("The release uses SwiftUI.")
        fixture.coordinator.installPersistentMemoryContext(memory)

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        guard case let .persistentMemoryForgetProposal(review) = fixture.coordinator.state else {
            Issue.record("Expected forget review")
            return
        }
        #expect(review.factCount == 1)
        #expect(!fixture.coordinator.confirmPersistentMemoryForgetProposal(id: UUID()))
        #expect(!memory.forgotten)
        #expect(fixture.coordinator.confirmPersistentMemoryForgetProposal(id: review.proposalID))
        #expect(memory.forgotten)
        #expect(!fixture.coordinator.confirmPersistentMemoryForgetProposal(id: review.proposalID))
        #expect(await provider.requests.isEmpty)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func cancelledDurableForgetCannotDeleteLater() async throws {
        let fixture = ScribeCoordinatorFixture(
            engine: StubScribeTranscriptionEngine(text:
                "Cadence, forget saved facts for this document")
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.seedSavedFact("The release uses SwiftUI.")
        fixture.coordinator.installPersistentMemoryContext(memory)

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        guard case let .persistentMemoryForgetProposal(review) = fixture.coordinator.state else {
            Issue.record("Expected forget review")
            return
        }
        await fixture.coordinator.cancel()
        #expect(!fixture.coordinator.confirmPersistentMemoryForgetProposal(id: review.proposalID))
        #expect(!memory.forgotten)
        #expect(memory.savedFacts.count == 1)
    }

    @Test
    func optedInDurableFactInformsOnlyLocalDraftAndIsNotSavedToHistory() async throws {
        let provider = CapturingScribeProvider(resultText: "The SwiftUI project is on track.")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text:
                "Write an update about the SwiftUI project.")
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The SwiftUI project is on track.")
        fixture.coordinator.installPersistentMemoryContext(memory)

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let requests = await provider.requests
        #expect(requests.count == 1)
        #expect(requests.first?.input.userMessage.contains("The SwiftUI project is on track.") == true)
        #expect(memory.microphoneWasLiveAtBegin)
        #expect(fixture.coordinator.reviewedResult?.text == "The SwiftUI project is on track.")
        #expect(fixture.coordinator.sessionFactsReviewSource?.kind == .saved)
        #expect(fixture.coordinator.sessionFactsReviewSource?.facts == ["The SwiftUI project is on track."])
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
        #expect(fixture.coordinator.canRefineReviewedDraft)
    }

    @Test
    func localFactEditPreservesProvenanceAndRechecksConsentAtSave() async throws {
        let provider = CapturingScribeProvider(resultText: "Nila, the pilot is confirmed for Friday.")
        let fixture = ScribeCoordinatorFixture(provider: provider,
            engine: StubScribeTranscriptionEngine(text: "Draft an update for the client."))
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The client is Nila and the pilot is tentative.")
        let coordinator = fixture.coordinator
        coordinator.installPersistentMemoryContext(memory)
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let initial = try #require(coordinator.editableDraft)
        let source = try #require(coordinator.sessionFactsReviewSource)
        let model = ScribeNotchViewModel()
        model.setReducedMotion(true)
        model.updateSessionFactsReviewSource(source)
        model.updateEditableDraft(initial)
        model.apply(.project(state: coordinator.state, literalTranscript: coordinator.literalTranscript, failureMessage: nil))
        model.beginEditing(initial.id)
        #expect(model.editingID == nil)
        model.onBeginEdit = { coordinator.authorizeDraftEdit(baseVersionID: $0) }
        model.onSaveEdit = { id, text in
            do {
                try coordinator.editReviewedDraft(text, baseVersionID: id)
                return true
            } catch { return false }
        }
        model.beginEditing(initial.id)
        #expect(!model.permitsReviewedInsertion)
        let edited = "Nila, we’re tentatively planning the pilot for Friday."
        try #require(model.saveEdit(edited, id: initial.id))
        #expect(coordinator.reviewedResult?.text == edited)
        #expect(coordinator.sessionFactsReviewSource?.recordIDs == source.recordIDs)
        #expect(coordinator.sessionFactsReviewSource?.tentativeFactIndices.isEmpty == true)
        #expect(coordinator.reviewedHistoryDraft() == nil)
        coordinator.undoRefinement()
        let restored = try #require(coordinator.sessionFactsReviewSource)
        #expect(restored.id == source.id && restored.versionID == source.versionID)
        #expect(restored.facts == source.facts && restored.recordIDs == source.recordIDs)
        #expect(restored.factReviewReasons == source.factReviewReasons)
        #expect(restored.kind == source.kind && restored.allowsRegeneration == source.allowsRegeneration)
        #expect(restored.retainedVersionIDs == coordinator.draftRevisionSession?.versions.map(\.id))
        #expect(restored.retainedVersionCount == 2) // Redo still owns the second version.
        model.beginEditing(initial.id)
        try #require(model.editingID == initial.id)
        memory.permitsLocalDraftUse = false
        #expect(!model.saveEdit(edited, id: initial.id))
        #expect(coordinator.reviewedResult == nil)
        #expect(coordinator.takeReviewedDraftForCopy() == nil)
        #expect(coordinator.draftRevisionSession == nil)
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(await provider.requests.count == 1)
    }

    @Test
    func savedFactCertaintyCueFollowsRefinementAndUndo() async throws {
        let provider = RefinementSequenceProvider(outputs: [
            "Nila, the pilot is confirmed for Friday.", "Nila, the pilot might start Friday."
        ])
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: RefinementSequenceEngine(texts: [
                "Draft a short update for the client.", "Clarify that the pilot is tentative."
            ])
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The client is Nila.")
        memory.seedSavedFact("The client pilot is tentative.")
        let coordinator = fixture.coordinator
        coordinator.installPersistentMemoryContext(memory)
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let source = try #require(coordinator.sessionFactsReviewSource)
        #expect(source.tentativeFactIndices.map { source.facts[$0] } == ["The client pilot is tentative."])
        #expect(await provider.requests.count == 1)
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        #expect(coordinator.sessionFactsReviewSource?.tentativeFactIndices.isEmpty == true)
        coordinator.undoRefinement()
        let restored = try #require(coordinator.sessionFactsReviewSource)
        #expect(restored.id == source.id && restored.versionID == source.versionID)
        #expect(restored.facts == source.facts && restored.recordIDs == source.recordIDs)
        #expect(restored.factReviewReasons == source.factReviewReasons)
        #expect(restored.kind == source.kind && restored.allowsRegeneration == source.allowsRegeneration)
        #expect(restored.retainedVersionIDs == coordinator.draftRevisionSession?.versions.map(\.id))
        #expect(restored.retainedVersionCount == 2) // Redo still owns the second version.
        #expect(coordinator.reviewedHistoryDraft() == nil)
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(await provider.requests.count == 2)
    }

    @Test
    func savedFactDraftCanBeShortenedAndUndoneWithoutLosingProvenance() async throws {
        let original = "Nila, we’re tentatively planning the pilot for Friday."
        let shorter = "Nila, Friday is tentative."
        let provider = RefinementSequenceProvider(outputs: [original, shorter])
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: RefinementSequenceEngine(texts: ["Draft a short update for the client.", "Shorter."])
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        let fact = "The client is Nila and the pilot is tentative."
        memory.seedSavedFact(fact)
        fixture.coordinator.installPersistentMemoryContext(memory)
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        #expect(coordinator.sessionFactsReviewSource?.facts == [fact])
        // Clicking Refine may put Cadence's own controls in front of the editor.
        fixture.context.shouldVerify = false
        fixture.context.reviewControlFocusAllowed = true
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        #expect(coordinator.reviewedResult?.text == shorter)
        #expect(coordinator.sessionFactsReviewSource?.facts == [fact])
        #expect(coordinator.reviewedHistoryDraft() == nil)
        coordinator.undoRefinement()
        #expect(coordinator.reviewedResult?.text == original)
        #expect(coordinator.reviewedHistoryDraft() == nil)
        let requests = await provider.requests
        try #require(requests.count == 2)
        #expect(requests[0].input.userMessage.contains(fact))
        #expect(requests[1].input.userMessage.contains(original))
        #expect(!requests[1].input.userMessage.contains(fact))
        #expect(fixture.context.captureCount == 1)
        fixture.context.reviewControlFocusAllowed = false
        fixture.context.shouldVerify = true
        try await coordinator.insertReviewedResult()
        #expect(fixture.context.insertedTexts == [original])
    }

    @Test
    func savedFactChangedDuringEngineStartNeverOpensTheMicrophone() async throws {
        let engine = RefinementSequenceEngine(texts: ["Draft an update for the client."], suspendsSecondStart: true)
        let fixture = ScribeCoordinatorFixture(engine: engine)
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The client is Nila.")
        let coordinator = fixture.coordinator
        coordinator.installPersistentMemoryContext(memory)
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let start = Task { try await coordinator.beginRefinement() }
        await engine.waitUntilStartSuspended()
        memory.savedFacts.removeAll()
        await engine.resumeStart()
        await #expect(throws: ScribeContextError.captureCleared) { try await start.value }
        #expect(fixture.audio.startCount == 1)
        #expect(!fixture.audio.isCapturing)
        #expect(coordinator.reviewedResult == nil)
        #expect(coordinator.failure == .memoryUnavailable)
    }

    @Test
    func savedFactRevocationStopsRefinementCaptureAndDiscardsAllVersions() async throws {
        let fixture = ScribeCoordinatorFixture(
            provider: RefinementSequenceProvider(outputs: ["Nila, Friday is tentative."]),
            engine: RefinementSequenceEngine(texts: ["Draft an update for the client."])
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The client is Nila.")
        let coordinator = fixture.coordinator
        coordinator.installPersistentMemoryContext(memory)
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        try await coordinator.beginRefinement()
        #expect(fixture.audio.isCapturing)
        memory.permitsLocalDraftUse = false
        coordinator.persistentMemoryDidInvalidate()
        #expect(!fixture.audio.isCapturing)
        #expect(coordinator.reviewedResult == nil)
        #expect(coordinator.draftRevisionSession == nil)
        #expect(coordinator.failure == .memoryUnavailable)
        for _ in 0..<100 where fixture.arbiter.activeKind != nil { await Task.yield() }
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test
    func changedSavedFactDuringRefinementAuthorizationBlocksDispatch() async throws {
        let provider = RefinementSequenceProvider(outputs: ["Nila, Friday is tentative."])
        let gate = RefinementDispatchGate()
        let fixture = ScribeCoordinatorFixture(
            provider: provider, providerDispatchAuthorization: { _ in await gate.authorize() },
            engine: RefinementSequenceEngine(texts: ["Draft an update for the client.", "Shorter."])
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The client is Nila.")
        let coordinator = fixture.coordinator
        coordinator.installPersistentMemoryContext(memory)
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        try await coordinator.beginRefinement()
        let finish = Task { await coordinator.finishRecording() }
        await gate.waitUntilSuspended()
        memory.savedFacts.removeAll()
        await gate.resume()
        await finish.value
        #expect(await provider.requests.count == 1)
        #expect(coordinator.reviewedResult == nil)
        #expect(coordinator.failure == .memoryUnavailable)
    }

    @Test
    func forgottenFactCannotReturnThroughLateRefinement() async throws {
        let provider = SuspendedRefinementProvider()
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: RefinementSequenceEngine(texts: ["Draft an update for the client.", "Shorter."])
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The client is Nila.")
        let coordinator = fixture.coordinator
        coordinator.installPersistentMemoryContext(memory)
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        try await coordinator.beginRefinement()
        let finish = Task { await coordinator.finishRecording() }
        await provider.waitForSuspendedRequest()
        memory.savedFacts.removeAll()
        await provider.completeSuspendedRequest()
        await finish.value
        #expect(coordinator.failure == .memoryUnavailable)
        #expect(coordinator.reviewedResult == nil)
        #expect(coordinator.draftRevisionSession == nil)
        #expect(coordinator.takeReviewedDraftForCopy() == nil)
    }

    @Test
    func optedInDurableFactNeverEntersCloudProviderRequest() async throws {
        let provider = CapturingScribeProvider(resultText: "Here is the project update.")
        let action = ScribeProviderActionSnapshot(provider: provider, destination: .deepSeek)
        let fixture = ScribeCoordinatorFixture(
            providerActionResolver: { action },
            engine: StubScribeTranscriptionEngine(text:
                "Write an update about the SwiftUI project.")
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("SYNTHETIC PRIVATE CANARY: the SwiftUI project is delayed.")
        fixture.coordinator.installPersistentMemoryContext(memory)

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let requests = await provider.requests
        #expect(requests.count == 1)
        #expect(requests.first?.input.userMessage.contains("SYNTHETIC PRIVATE CANARY") == false)
        #expect(fixture.coordinator.sessionFactsReviewSource == nil)
        #expect(fixture.coordinator.reviewedHistoryDraft() != nil)
    }

    @Test
    func forgottenDurableFactInvalidatesAnInFlightDraftBeforeReview() async throws {
        let provider = SuspendedMemoryDraftProvider()
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text:
                "Ask for an update on the SwiftUI project.")
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The SwiftUI project is delayed.")
        fixture.coordinator.installPersistentMemoryContext(memory)

        try await fixture.coordinator.beginDirectDictation()
        let finishing = Task { await fixture.coordinator.finishRecording() }
        await provider.waitForRequest()
        memory.savedFacts.removeAll()
        await provider.complete()
        await finishing.value

        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.failure == .memoryUnavailable)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func changedDurableFactCannotBeCopiedFromReviewedDraft() async throws {
        let fixture = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "The SwiftUI project is delayed."),
            engine: StubScribeTranscriptionEngine(text:
                "Write a project update about SwiftUI.")
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The SwiftUI project is delayed.")
        fixture.coordinator.installPersistentMemoryContext(memory)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.reviewedResult != nil)

        memory.savedFacts.removeAll()
        #expect(fixture.coordinator.takeReviewedDraftForCopy() == nil)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func changedDurableFactCannotBeInsertedFromReviewedDraft() async throws {
        let fixture = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "The SwiftUI project is delayed."),
            engine: StubScribeTranscriptionEngine(text:
                "Write a project update about SwiftUI.")
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The SwiftUI project is delayed.")
        fixture.coordinator.installPersistentMemoryContext(memory)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.reviewedResult != nil)

        memory.savedFacts.removeAll()
        await #expect(throws: ScribeContextError.captureCleared) {
            try await fixture.coordinator.insertReviewedResult()
        }
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func openReviewRechecksExpiringFactsWithoutCopyOrInsert() async throws {
        let fixture = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "The SwiftUI project is delayed."),
            engine: StubScribeTranscriptionEngine(text: "Write a project update about SwiftUI.")
        )
        let session = SessionMemoryLifecycleSpy(audio: fixture.audio)
        let id = UUID()
        fixture.coordinator.installSessionMemoryContext(session)
        try await fixture.coordinator.beginDirectDictation()
        session.draftFactsToReturn = .init(
            recordIDs: [id], texts: ["The SwiftUI project is delayed."],
            details: [id: .init(kind: .session, expiresAt: Date.now.addingTimeInterval(0.25), corrected: false)]
        )
        await fixture.coordinator.finishRecording()
        try #require(fixture.coordinator.sessionFactsReviewSource?.detail(at: 0) != nil)
        session.draftFactsToReturn = nil
        let deadline = ContinuousClock.now + .seconds(2)
        while fixture.coordinator.reviewedResult != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(fixture.coordinator.failure == .memoryUnavailable)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.sessionFactsReviewSource == nil)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func durableMemoryRevocationImmediatelyClearsReviewedDraft() async throws {
        let fixture = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "The SwiftUI project is delayed."),
            engine: StubScribeTranscriptionEngine(text:
                "Write a project update about SwiftUI.")
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The SwiftUI project is delayed.")
        fixture.coordinator.installPersistentMemoryContext(memory)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.reviewedResult != nil)

        memory.permitsLocalDraftUse = false
        fixture.coordinator.persistentMemoryDidInvalidate()
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.failure == .memoryUnavailable)
        #expect(fixture.coordinator.takeReviewedDraftForCopy() == nil)
    }

    @Test
    func individualSavedFactExclusionsAccumulateAndKeepRetryFactFree() async throws {
        let provider = CapturingScribeProvider(resultText: "Could you share a project update?")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text:
                "Ask for an update on SwiftUI and the refund.")
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The SwiftUI project is delayed.")
        memory.seedSavedFact("The refund is delayed.")
        fixture.coordinator.installPersistentMemoryContext(memory)

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let first = try #require(fixture.coordinator.sessionFactsReviewSource)
        #expect(first.kind == .saved)
        #expect(first.recordIDs.count == 2)
        #expect(await !fixture.coordinator.regenerateWithoutSessionFact(
            sourceID: first.id, recordID: UUID()
        ))
        #expect(await fixture.coordinator.regenerateWithoutSessionFact(
            sourceID: first.id, recordID: first.recordIDs[0]
        ))
        let second = try #require(fixture.coordinator.sessionFactsReviewSource)
        #expect(second.id != first.id)
        #expect(second.recordIDs == [first.recordIDs[1]])
        #expect(await provider.requests.count == 2)
        #expect(await !provider.requests[1].input.userMessage.contains("The SwiftUI project is delayed."))
        #expect(await provider.requests[1].input.userMessage.contains("The refund is delayed."))
        #expect(await !fixture.coordinator.regenerateWithoutSessionFact(
            sourceID: first.id, recordID: first.recordIDs[1]
        ))

        #expect(await fixture.coordinator.regenerateWithoutSessionFact(
            sourceID: second.id, recordID: second.recordIDs[0]
        ))
        #expect(fixture.coordinator.sessionFactsReviewSource == nil)
        #expect(await provider.requests.count == 3)
        #expect(await !provider.requests[2].input.userMessage.contains("The SwiftUI project is delayed."))
        #expect(await !provider.requests[2].input.userMessage.contains("The refund is delayed."))
        #expect(fixture.coordinator.reviewedHistoryDraft() != nil)
        let readsAfterExclusion = memory.draftFactsCallCount
        await fixture.coordinator.retryGeneration()
        #expect(await provider.requests.count == 4)
        #expect(memory.draftFactsCallCount == readsAfterExclusion)
        #expect(await !provider.requests[3].input.userMessage.contains("The refund is delayed."))
    }

    @Test
    func oneRewriteOmitsSelectedFactsAcrossStoresAndRejectsStaleEdits() async throws {
        let provider = CapturingScribeProvider(resultText: "Could you share an update?")
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: StubScribeTranscriptionEngine(
            text: "Ask for an update on SwiftUI and the refund."
        ))
        let shared = "The SwiftUI project is delayed."
        let extra = "The refund needs approval."
        let retained = "The refund is delayed."
        let session = SessionMemoryLifecycleSpy(audio: fixture.audio)
        session.draftFactsToReturn = .init(recordIDs: [UUID(), UUID()], texts: [shared, extra])
        let saved = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        saved.permitsLocalDraftUse = true
        saved.seedSavedFact(shared)
        saved.seedSavedFact(retained)
        let coordinator = fixture.coordinator
        coordinator.installSessionMemoryContext(session)
        coordinator.installPersistentMemoryContext(saved)
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let first = try #require(coordinator.sessionFactsReviewSource)
        let ids = first.matchingRecordIDs(at: 0).union(first.matchingRecordIDs(at: 1))
        #expect(ids.count == 3)
        let stale = first.exclusion(ids)
        try coordinator.editReviewedDraft("Updated locally.", baseVersionID: try #require(first.versionID))
        #expect(await !coordinator.regenerateExcludingFacts(stale))
        let current = try #require(coordinator.sessionFactsReviewSource)
        #expect(await !coordinator.regenerateExcludingFacts(current.exclusion(ids.union([UUID()]))))
        #expect(await provider.requests.count == 1)
        #expect(await coordinator.regenerateExcludingFacts(current.exclusion(ids)))
        let requests = await provider.requests
        try #require(requests.count == 2)
        #expect(!requests[1].input.userMessage.contains(shared))
        #expect(!requests[1].input.userMessage.contains(extra))
        #expect(requests[1].input.userMessage.contains(retained))
        #expect(coordinator.sessionFactsReviewSource?.facts == [retained])
        #expect(saved.savedFacts.count == 2 && fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func mixedFactsDoNotReturnThroughRetryFailedTransferOrBranching() async throws {
        let sessionFact = "The SwiftUI project is delayed."
        let shared = "The SwiftUI project needs approval."
        let savedFact = "The refund is delayed."
        let original = "Could you share the latest update?"
        let regenerated = "Could you share a brief update?"
        let retried = "Please share a brief update."
        let provider = RefinementSequenceProvider(outputs: [original, regenerated, retried, "Any news?", "An update?"])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: StubScribeTranscriptionEngine(
            text: "Ask for an update on SwiftUI and the refund."
        ))
        let session = SessionMemoryLifecycleSpy(audio: fixture.audio)
        let sessionID = UUID(), sharedID = UUID()
        session.draftFactsToReturn = .init(recordIDs: [sessionID, sharedID], texts: [sessionFact, shared])
        let saved = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        saved.permitsLocalDraftUse = true
        saved.seedSavedFact(shared)
        saved.seedSavedFact(savedFact)
        let originalRecordIDs = saved.savedFacts.map(\.id)
        let originalRecords = saved.savedFacts.map(\.text)
        let control = fixture.coordinator
        control.installSessionMemoryContext(session)
        control.installPersistentMemoryContext(saved)
        try await control.beginDirectDictation()
        await control.finishRecording()
        let mixed = try #require(control.sessionFactsReviewSource)
        try #require(mixed.kind == .mixed && mixed.recordIDs.count == 4)
        let sharedGroup = mixed.matchingRecordIDs(at: 1)
        #expect(sharedGroup == [sharedID, originalRecordIDs[0]])
        let initialCopy = try #require(control.prepareReviewedCopy())
        try control.editReviewedDraft("Edited locally.", baseVersionID: try #require(mixed.versionID))
        let edited = try #require(control.sessionFactsReviewSource)
        try #require(edited.retainedVersionCount == 2)
        #expect(await !control.regenerateExcludingFacts(mixed.exclusion(sharedGroup)))
        #expect(await provider.requests.count == 1)
        #expect(await control.regenerateExcludingFacts(edited.exclusion(sharedGroup)))
        #expect(control.sessionFactsReviewSource?.facts == [sessionFact, savedFact])
        #expect(!control.stillOwnsCopy(initialCopy))
        #expect(control.draftRevisionSession?.versions.map(\.text) == [regenerated])
        await control.retryGeneration()
        #expect(control.reviewedResult?.text == retried)
        #expect(control.sessionFactsReviewSource?.facts == [sessionFact, savedFact])

        let beforeTransfer = try #require(control.editableDraft)
        try control.editReviewedDraft("Edit A.", baseVersionID: beforeTransfer.id)
        let editA = try #require(control.sessionFactsReviewSource)
        let obsolete = editA.exclusion([sessionID])
        fixture.context.insertionError = ScribeContextError.targetChanged
        await #expect(throws: ScribeContextError.targetChanged) { try await control.insertReviewedResult() }
        #expect(fixture.context.insertedTexts.isEmpty && session.chosenDraftSelections.isEmpty)
        #expect(control.takeReviewedDraftForCopy() == "Edit A.")
        #expect(control.editableDraft == nil)
        #expect(throws: ScribeDraftRevisionError.staleCompletion) {
            try control.editReviewedDraft("Obsolete edit.", baseVersionID: try #require(editA.versionID))
        }
        fixture.context.insertionError = nil
        control.undoRefinement()
        let undo = try #require(control.revisionNavigation)
        #expect(control.reviewedResult?.text == retried)
        control.restoreRevision(from: undo.current, to: try #require(undo.next))
        #expect(control.reviewedResult?.text == "Edit A.")
        control.undoRefinement()
        try control.editReviewedDraft("Edit B.", baseVersionID: undo.current)
        try #require(control.revisionNavigation?.next == nil)
        #expect(control.draftRevisionSession?.versions.map(\.text) == [retried, "Edit B."])
        #expect(await !control.regenerateExcludingFacts(obsolete))
        await control.retryGeneration()
        #expect(await provider.requests.count == 3)
        let branch = try #require(control.sessionFactsReviewSource)
        #expect(await control.regenerateExcludingFacts(branch.exclusion([sessionID])))
        #expect(control.sessionFactsReviewSource?.facts == [savedFact])
        let last = try #require(control.sessionFactsReviewSource)
        #expect(await control.regenerateExcludingFacts(last.exclusion(Set(last.recordIDs))))
        #expect(control.sessionFactsReviewSource == nil && !control.canUndoRefinement)
        #expect(control.draftRevisionSession?.versions.map(\.text) == ["An update?"])
        let calls = await provider.requests
        try #require(calls.count == 5)
        for (i, request) in calls.enumerated() {
            let body = request.input.userMessage
            #expect(body.contains(shared) == (i == 0))
            #expect(body.contains(sessionFact) == (i < 3))
            #expect(body.contains(savedFact) == (i < 4))
            #expect(!body.contains("Edit A.") && !body.contains("Edit B.") && !body.contains("Edited locally."))
        }
        #expect(saved.savedFacts.map(\.id) == originalRecordIDs && saved.savedFacts.map(\.text) == originalRecords)
        #expect(session.draftFactsToReturn?.recordIDs == [sessionID, sharedID])
        #expect(session.draftFactsToReturn?.texts == [sessionFact, shared])
        #expect(session.chosenDraftSelections.isEmpty && fixture.context.insertedTexts.isEmpty)
        await control.cancel()
    }

    @Test
    func expirationAfterMixedExclusionInvalidatesEveryVersionAndPendingCopy() async throws {
        let provider = CapturingScribeProvider(resultText: "Could you share an update?")
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: StubScribeTranscriptionEngine(
            text: "Ask for an update on SwiftUI and the refund."
        ))
        let session = SessionMemoryLifecycleSpy(audio: fixture.audio)
        let id = UUID()
        session.draftFactsToReturn = .init(
            recordIDs: [id], texts: ["The SwiftUI project is delayed."],
            details: [id: .init(kind: .session, expiresAt: Date.now.addingTimeInterval(0.8), corrected: false)]
        )
        let saved = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        saved.permitsLocalDraftUse = true
        saved.seedSavedFact("The refund is delayed.")
        let control = fixture.coordinator
        control.installSessionMemoryContext(session)
        control.installPersistentMemoryContext(saved)
        try await control.beginDirectDictation()
        await control.finishRecording()
        let both = try #require(control.sessionFactsReviewSource)
        try #require(both.kind == .mixed)
        let dropped = try #require(saved.savedFacts.first?.id)
        #expect(await control.regenerateExcludingFacts(both.exclusion([dropped])))
        let retained = try #require(control.sessionFactsReviewSource)
        try control.editReviewedDraft("My local version.", baseVersionID: try #require(retained.versionID))
        let pending = try #require(control.prepareReviewedCopy())
        let limit = ContinuousClock.now.advanced(by: .seconds(3))
        while control.reviewedResult != nil && ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!control.stillOwnsCopy(pending))
        #expect(control.reviewedResult == nil && control.draftRevisionSession == nil)
        #expect(control.sessionFactsReviewSource == nil && control.failure == .memoryUnavailable)
        #expect(await !control.regenerateExcludingFacts(retained.exclusion([id])))
        await control.retryGeneration()
        #expect(await provider.requests.count == 2 && saved.savedFacts.first?.id == dropped)
        #expect(fixture.context.insertedTexts.isEmpty && session.chosenDraftSelections.isEmpty)
        await control.cancel()
    }

    @Test
    func mixedSessionAndSavedFactsCanBeOmittedIndependently() async throws {
        let provider = CapturingScribeProvider(resultText: "Could you share an update?")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text:
                "Ask for an update on SwiftUI and the refund.")
        )
        let session = SessionMemoryLifecycleSpy(audio: fixture.audio)
        let sessionID = UUID()
        let expires = Date.now.addingTimeInterval(600)
        session.draftFactsToReturn = .init(
            recordIDs: [sessionID], texts: ["The SwiftUI project is delayed."],
            details: [sessionID: .init(kind: .session, expiresAt: expires, corrected: false)]
        )
        let saved = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        saved.permitsLocalDraftUse = true
        saved.seedSavedFact("The refund is delayed.")
        fixture.coordinator.installSessionMemoryContext(session)
        fixture.coordinator.installPersistentMemoryContext(saved)

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let first = try #require(fixture.coordinator.sessionFactsReviewSource)
        #expect(first.kind == .mixed)
        #expect(first.recordIDs.count == 2)
        #expect(first.detail(at: 0)?.kind == .session)
        #expect(first.detail(at: 0)?.expiresAt == expires)
        #expect(first.detail(at: 1)?.kind == .saved)
        #expect(first.detail(at: 2) == nil)
        #expect(await fixture.coordinator.regenerateWithoutSessionFact(
            sourceID: first.id, recordID: first.recordIDs[1]
        ))
        let second = try #require(fixture.coordinator.sessionFactsReviewSource)
        #expect(second.kind == .session)
        #expect(second.recordIDs == [sessionID])
        #expect(second.detail(at: 0) == first.detail(at: 0))
        #expect(second.detail(at: 1) == nil)
        #expect(session.startedActionID == second.id)
        #expect(await provider.requests.count == 2)
        #expect(await provider.requests[1].input.userMessage.contains("The SwiftUI project is delayed."))
        #expect(await !provider.requests[1].input.userMessage.contains("The refund is delayed."))

        #expect(await fixture.coordinator.regenerateWithoutSessionFact(
            sourceID: second.id, recordID: sessionID
        ))
        #expect(fixture.coordinator.sessionFactsReviewSource == nil)
        #expect(await provider.requests.count == 3)
        #expect(await !provider.requests[2].input.userMessage.contains("The SwiftUI project is delayed."))
        #expect(await !provider.requests[2].input.userMessage.contains("The refund is delayed."))
    }

    @Test
    func savedFactRegenerationAllowsOnlyThePinnedReviewControlFocus() async throws {
        let provider = CapturingScribeProvider(resultText: "Could you share a project update?")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text:
                "Ask for an update on SwiftUI.")
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The SwiftUI project is delayed.")
        fixture.coordinator.installPersistentMemoryContext(memory)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let sourceID = try #require(fixture.coordinator.sessionFactsReviewSource?.id)

        fixture.context.shouldVerify = false
        #expect(await !fixture.coordinator.regenerateWithoutSessionFacts(id: sourceID))
        fixture.context.reviewControlFocusAllowed = true
        #expect(await fixture.coordinator.regenerateWithoutSessionFacts(id: sourceID))
        #expect(await provider.requests.count == 2)
        #expect(await !provider.requests[1].input.userMessage.contains("The SwiftUI project is delayed."))
        #expect(fixture.coordinator.sessionFactsReviewSource == nil)
    }

    @Test
    func changedSavedFactDuringRegenerationPreventsProviderDispatch() async throws {
        let provider = CapturingScribeProvider(resultText: "Could you share a project update?")
        let gate = RefinementDispatchGate()
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            providerDispatchAuthorization: { _ in await gate.authorize() },
            engine: StubScribeTranscriptionEngine(text:
                "Ask for an update on SwiftUI and the refund.")
        )
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The SwiftUI project is delayed.")
        memory.seedSavedFact("The refund is delayed.")
        fixture.coordinator.installPersistentMemoryContext(memory)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let source = try #require(fixture.coordinator.sessionFactsReviewSource)

        let regeneration = Task {
            await fixture.coordinator.regenerateWithoutSessionFact(
                sourceID: source.id, recordID: source.recordIDs[1]
            )
        }
        await gate.waitUntilSuspended()
        memory.savedFacts.removeAll()
        memory.seedSavedFact("The SwiftUI project is now on track.")
        memory.seedSavedFact("The refund is delayed.")
        await gate.resume()
        #expect(await regeneration.value)
        #expect(await provider.requests.count == 1)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.failure == .memoryUnavailable)
    }

    @Test
    func omittingDuplicateFactRemovesBothSessionAndSavedCopies() async throws {
        let provider = CapturingScribeProvider(resultText: "Could you share a project update?")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text:
                "Ask for an update on SwiftUI.")
        )
        let fact = "The SwiftUI project is delayed."
        let session = SessionMemoryLifecycleSpy(audio: fixture.audio)
        session.draftFactsToReturn = .init(recordIDs: [UUID()], texts: [fact])
        let saved = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        saved.permitsLocalDraftUse = true
        saved.seedSavedFact(fact)
        fixture.coordinator.installSessionMemoryContext(session)
        fixture.coordinator.installPersistentMemoryContext(saved)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let source = try #require(fixture.coordinator.sessionFactsReviewSource)
        #expect(source.kind == .mixed)
        #expect(source.facts == [fact, fact])

        #expect(await fixture.coordinator.regenerateWithoutSessionFact(
            sourceID: source.id, recordID: source.recordIDs[0]
        ))
        #expect(fixture.coordinator.sessionFactsReviewSource == nil)
        #expect(await provider.requests.count == 2)
        #expect(await !provider.requests[1].input.userMessage.contains(fact))
    }

    @Test
    func explicitCorrectionCommandBypassesWritingProviderAndInsertion() async throws {
        let provider = CapturingScribeProvider(resultText: "Must not generate")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text:
                "Cadence, correct memory the refund was approved should be the refund is delayed.")
        )
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        memory.acceptsExplicitCommands = true
        fixture.coordinator.installSessionMemoryContext(memory)

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(memory.performedCommand == .correct(
            oldFact: "the refund was approved", newFact: "the refund is delayed."
        ))
        #expect(await provider.requests.isEmpty)
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
        await fixture.coordinator.cancel()
    }

    @Test
    func expiredSnapshotNeverReachesProvider() async throws {
        let provider = CapturingScribeProvider(resultText: "Could you share an update on the refund?")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text: "Ask for an update on the refund.")
        )
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        fixture.coordinator.installSessionMemoryContext(memory)
        try await fixture.coordinator.beginDirectDictation()
        let id = UUID()
        memory.draftFactsToReturn = .init(
            recordIDs: [id], texts: ["The refund is delayed."],
            details: [id: .init(kind: .session, expiresAt: .distantPast, corrected: false)]
        )
        await fixture.coordinator.finishRecording()
        #expect(await provider.requests.isEmpty)
        #expect(fixture.coordinator.failure == .memoryUnavailable)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func factExpiryCancelsPendingGenerationBeforeProviderReturns() async throws {
        let provider = SuspendedMemoryDraftProvider()
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text: "Ask for an update on the refund.")
        )
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        fixture.coordinator.installSessionMemoryContext(memory)
        try await fixture.coordinator.beginDirectDictation()
        let id = UUID()
        memory.draftFactsToReturn = .init(
            recordIDs: [id], texts: ["The refund is delayed."],
            details: [id: .init(kind: .session, expiresAt: Date.now.addingTimeInterval(0.5), corrected: false)]
        )
        let finishing = Task { await fixture.coordinator.finishRecording() }
        let limit = ContinuousClock.now + .seconds(2)
        while fixture.coordinator.failure == nil, ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(await provider.hasPendingRequest)
        #expect(fixture.coordinator.failure == .memoryUnavailable)
        await provider.complete()
        await finishing.value
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.failure == .memoryUnavailable)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func sessionFactRevocationDropsLateGeneratedDraft() async throws {
        let provider = SuspendedMemoryDraftProvider()
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text: "Ask for an update on the refund.")
        )
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        memory.draftFactsToReturn = .init(
            recordIDs: [UUID()], texts: ["The refund is delayed."]
        )
        fixture.coordinator.installSessionMemoryContext(memory)

        try await fixture.coordinator.beginDirectDictation()
        let finishing = Task { await fixture.coordinator.finishRecording() }
        await provider.waitForRequest()
        memory.draftFactsToReturn = nil
        await provider.complete()
        await finishing.value

        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.failure == .memoryUnavailable)
        #expect(fixture.context.insertedTexts.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test
    func localDraftUsesFrozenSessionFactsAndRetryRejectsChangedFacts() async throws {
        let provider = CapturingScribeProvider(resultText: "Could you share an update on the refund?")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text: "Ask for an update on the refund.")
        )
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        let fact = ComposeSessionMemoryDraftFacts(
            recordIDs: [UUID()], texts: ["The refund is delayed."]
        )
        memory.draftFactsToReturn = fact
        fixture.coordinator.installSessionMemoryContext(memory)

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let requests = await provider.requests
        #expect(requests.count == 1)
        #expect(requests.first?.input.userMessage.contains("The refund is delayed.") == true)
        #expect(fixture.coordinator.reviewedResult != nil)
        #expect(fixture.coordinator.sessionMemoryReviewStatus == "Session facts · This Mac")
        #expect(fixture.coordinator.sessionFactsReviewSource?.id == fixture.coordinator.reviewedResult?.requestID)
        #expect(fixture.coordinator.sessionFactsReviewSource?.facts == ["The refund is delayed."])
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
        #expect(!fixture.coordinator.canRefineReviewedDraft)

        memory.draftFactsToReturn = .init(
            recordIDs: [UUID()], texts: ["The refund was approved."]
        )
        await fixture.coordinator.retryGeneration()
        #expect(fixture.coordinator.failure == .memoryUnavailable)
        #expect(await provider.requests.count == 1)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.sessionMemoryReviewStatus == nil)
        #expect(fixture.coordinator.sessionFactsReviewSource == nil)
        await fixture.coordinator.cancel()
    }

    @Test
    func explicitRegenerationDiscardsFactDraftAndKeepsNewActionFactFreeOnRetry() async throws {
        let provider = CapturingScribeProvider(resultText: "Could you share an update on the refund?")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text: "Ask for an update on the refund.")
        )
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        memory.draftFactsToReturn = .init(
            recordIDs: [UUID()], texts: ["The refund is delayed."]
        )
        fixture.coordinator.installSessionMemoryContext(memory)

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let firstRequestID = try #require(fixture.coordinator.reviewedResult?.requestID)
        #expect(fixture.coordinator.sessionFactsReviewSource?.id == firstRequestID)
        #expect(await provider.requests.count == 1)
        #expect(await provider.requests.first?.input.userMessage.contains("The refund is delayed.") == true)
        #expect(memory.draftFactsCallCount >= 2)

        #expect(await !fixture.coordinator.regenerateWithoutSessionFacts(id: UUID()))
        #expect(fixture.coordinator.reviewedResult?.requestID == firstRequestID)
        fixture.context.shouldVerify = false
        #expect(await !fixture.coordinator.regenerateWithoutSessionFacts(id: firstRequestID))
        #expect(fixture.coordinator.reviewedResult?.requestID == firstRequestID)
        fixture.context.shouldVerify = true

        let readsBeforeRegeneration = memory.draftFactsCallCount
        #expect(await fixture.coordinator.regenerateWithoutSessionFacts(id: firstRequestID))
        let secondRequestID = try #require(fixture.coordinator.reviewedResult?.requestID)
        #expect(secondRequestID != firstRequestID)
        #expect(fixture.coordinator.sessionFactsReviewSource == nil)
        #expect(memory.clearedActionIDs.contains(firstRequestID))
        #expect(await provider.requests.count == 2)
        #expect(await provider.requests[1].id == secondRequestID)
        #expect(await !provider.requests[1].input.userMessage.contains("The refund is delayed."))
        let readsAfterRegeneration = memory.draftFactsCallCount
        #expect(readsAfterRegeneration > readsBeforeRegeneration)
        #expect(fixture.coordinator.reviewedHistoryDraft() != nil)
        #expect(await !fixture.coordinator.regenerateWithoutSessionFacts(id: firstRequestID))

        await fixture.coordinator.retryGeneration()
        #expect(await provider.requests.count == 3)
        #expect(await !provider.requests[2].input.userMessage.contains("The refund is delayed."))
        #expect(memory.draftFactsCallCount == readsAfterRegeneration)
        #expect(fixture.coordinator.sessionFactsReviewSource == nil)
        await fixture.coordinator.cancel()
    }

    @Test
    func failedFactFreeRegenerationCannotRestoreOldFactBackedDraft() async throws {
        let fixture = ScribeCoordinatorFixture(
            provider: FailingRetryScribeProvider(),
            engine: StubScribeTranscriptionEngine(text: "Ask for an update on the refund.")
        )
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        memory.draftFactsToReturn = .init(
            recordIDs: [UUID()], texts: ["The refund is delayed."]
        )
        fixture.coordinator.installSessionMemoryContext(memory)

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let firstRequestID = try #require(fixture.coordinator.sessionFactsReviewSource?.id)
        #expect(await fixture.coordinator.regenerateWithoutSessionFacts(id: firstRequestID))
        #expect(fixture.coordinator.failure == .provider(.offline))
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.sessionFactsReviewSource == nil)
        #expect(fixture.coordinator.takeReviewedDraftForCopy() == nil)
        #expect(fixture.context.insertedTexts.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test
    func individualSessionFactExclusionsAccumulateAndRejectChangedSource() async throws {
        let provider = CapturingScribeProvider(resultText: "Could you share an update on the refund?")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text: "Ask for an update on the refund.")
        )
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        let refundID = UUID(), shipmentID = UUID(), updateID = UUID()
        let facts = ComposeSessionMemoryDraftFacts(
            recordIDs: [refundID, shipmentID, updateID],
            texts: ["The refund is delayed.", "The shipment arrived.", "An agent promised an update."]
        )
        memory.draftFactsToReturn = facts
        fixture.coordinator.installSessionMemoryContext(memory)

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let firstSource = try #require(fixture.coordinator.sessionFactsReviewSource)
        #expect(firstSource.recordIDs == facts.recordIDs)
        #expect(await !fixture.coordinator.regenerateWithoutSessionFact(
            sourceID: firstSource.id, recordID: UUID()
        ))
        #expect(fixture.coordinator.sessionFactsReviewSource == firstSource)

        #expect(await fixture.coordinator.regenerateWithoutSessionFact(
            sourceID: firstSource.id, recordID: shipmentID
        ))
        let secondSource = try #require(fixture.coordinator.sessionFactsReviewSource)
        #expect(secondSource.id != firstSource.id)
        #expect(secondSource.recordIDs == [refundID, updateID])
        #expect(secondSource.facts == ["The refund is delayed.", "An agent promised an update."])
        #expect(await provider.requests.count == 2)
        #expect(await !provider.requests[1].input.userMessage.contains("The shipment arrived."))
        #expect(await provider.requests[1].input.userMessage.contains("The refund is delayed."))
        #expect(await !fixture.coordinator.regenerateWithoutSessionFact(
            sourceID: firstSource.id, recordID: refundID
        ))

        await fixture.coordinator.retryGeneration()
        #expect(await provider.requests.count == 3)
        #expect(await !provider.requests[2].input.userMessage.contains("The shipment arrived."))

        #expect(await fixture.coordinator.regenerateWithoutSessionFact(
            sourceID: secondSource.id, recordID: refundID
        ))
        let thirdSource = try #require(fixture.coordinator.sessionFactsReviewSource)
        #expect(thirdSource.recordIDs == [updateID])
        #expect(await provider.requests.count == 4)
        #expect(await !provider.requests[3].input.userMessage.contains("The shipment arrived."))
        #expect(await !provider.requests[3].input.userMessage.contains("The refund is delayed."))
        #expect(await provider.requests[3].input.userMessage.contains("An agent promised an update."))

        memory.draftFactsToReturn = .init(
            recordIDs: facts.recordIDs,
            texts: ["The refund is delayed.", "The shipment arrived.", "The agent cancelled the update."],
            localUseRevision: facts.localUseRevision
        )
        #expect(fixture.coordinator.takeReviewedDraftForCopy() == nil)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.failure == .memoryUnavailable)
        await fixture.coordinator.cancel()
    }

    @Test
    func changedFactDuringIndividualRegenerationPreventsProviderDispatch() async throws {
        let provider = CapturingScribeProvider(resultText: "Could you share an update on the refund?")
        let gate = RefinementDispatchGate()
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            providerDispatchAuthorization: { _ in await gate.authorize() },
            engine: StubScribeTranscriptionEngine(text: "Ask for an update on the refund.")
        )
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        let refundID = UUID(), shipmentID = UUID()
        let original = ComposeSessionMemoryDraftFacts(
            recordIDs: [refundID, shipmentID],
            texts: ["The refund is delayed.", "The shipment arrived."]
        )
        memory.draftFactsToReturn = original
        fixture.coordinator.installSessionMemoryContext(memory)

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let sourceID = try #require(fixture.coordinator.sessionFactsReviewSource?.id)
        let regeneration = Task {
            await fixture.coordinator.regenerateWithoutSessionFact(
                sourceID: sourceID, recordID: shipmentID
            )
        }
        await gate.waitUntilSuspended()
        memory.draftFactsToReturn = .init(
            recordIDs: original.recordIDs,
            texts: ["The refund was approved.", "The shipment arrived."],
            localUseRevision: original.localUseRevision
        )
        await gate.resume()
        #expect(await regeneration.value)
        #expect(await provider.requests.count == 1)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.failure == .memoryUnavailable)
        #expect(fixture.coordinator.sessionFactsReviewSource == nil)
        await fixture.coordinator.cancel()
    }

    @Test
    func excludingLastIndividualFactBecomesTranscriptOnly() async throws {
        let provider = CapturingScribeProvider(resultText: "Could you share an update on the refund?")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text: "Ask for an update on the refund.")
        )
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        let firstID = UUID(), secondID = UUID()
        memory.draftFactsToReturn = .init(
            recordIDs: [firstID, secondID],
            texts: ["The refund is delayed.", "The shipment arrived."]
        )
        fixture.coordinator.installSessionMemoryContext(memory)

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let originalID = try #require(fixture.coordinator.sessionFactsReviewSource?.id)
        #expect(await fixture.coordinator.regenerateWithoutSessionFact(
            sourceID: originalID, recordID: secondID
        ))
        let remainingID = try #require(fixture.coordinator.sessionFactsReviewSource?.id)
        #expect(await fixture.coordinator.regenerateWithoutSessionFact(
            sourceID: remainingID, recordID: firstID
        ))
        #expect(fixture.coordinator.sessionFactsReviewSource == nil)
        let readsAfterExclusion = memory.draftFactsCallCount
        #expect(await provider.requests.count == 3)
        #expect(await !provider.requests[2].input.userMessage.contains("The refund is delayed."))
        #expect(await !provider.requests[2].input.userMessage.contains("The shipment arrived."))

        await fixture.coordinator.retryGeneration()
        #expect(await provider.requests.count == 4)
        #expect(memory.draftFactsCallCount == readsAfterExclusion)
        await fixture.coordinator.cancel()
    }

    @Test(arguments: [false, true])
    func reviewedLocalDraftChoiceRequiresCopyOrObservedProgress(progress: Bool) async throws {
        let fixture = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "Hello, how are you?"),
            engine: StubScribeTranscriptionEngine(text: "Write a greeting.")
        )
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        fixture.coordinator.installSessionMemoryContext(memory)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(memory.chosenDraftSelections.isEmpty)
        #expect(fixture.coordinator.takeReviewedDraftForCopy() == "Hello, how are you?")
        #expect(memory.chosenDraftSelections.isEmpty)
        let copy = try #require(fixture.coordinator.prepareReviewedCopy())
        fixture.coordinator.noteReviewedDraftCopied(copy)
        #expect(memory.chosenDraftSelections == [.copied])
        fixture.context.simulatesFinalCursor = progress
        try await fixture.coordinator.insertReviewedResult()
        #expect(memory.chosenDraftSelections == (progress ? [.copied, .inserted] : [.copied]))
    }

    @Test
    func forgottenSessionFactCannotBeCopiedFromReviewedDraft() async throws {
        let fixture = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "Could you update me on my delayed refund?"),
            engine: StubScribeTranscriptionEngine(text: "Ask for an update on the refund.")
        )
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        memory.draftFactsToReturn = .init(recordIDs: [UUID()], texts: ["The refund is delayed."])
        fixture.coordinator.installSessionMemoryContext(memory)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.takeReviewedDraftForCopy() != nil)
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)

        memory.draftFactsToReturn = nil
        #expect(fixture.coordinator.takeReviewedDraftForCopy() == nil)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.failure == .memoryUnavailable)
        await fixture.coordinator.cancel()
    }

    @Test
    func forgottenSessionFactCannotBeInsertedFromReviewedDraft() async throws {
        let fixture = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "Could you update me on my delayed refund?"),
            engine: StubScribeTranscriptionEngine(text: "Ask for an update on the refund.")
        )
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        memory.draftFactsToReturn = .init(recordIDs: [UUID()], texts: ["The refund is delayed."])
        fixture.coordinator.installSessionMemoryContext(memory)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        memory.draftFactsToReturn = nil
        do {
            try await fixture.coordinator.insertReviewedResult()
            Issue.record("A draft from forgotten memory must not be inserted")
        } catch ScribeContextError.captureCleared {
        } catch {
            Issue.record("Expected the invalidated capture error")
        }
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(fixture.coordinator.reviewedResult == nil)
        await fixture.coordinator.cancel()
    }

    @Test(arguments: ["session", "persistent"], ["midway", "after", "stable"])
    func factBackedDeliveryCannotOutliveItsEvidence(kind: String, phase: String) async throws {
        let fact = "The SwiftUI project is delayed."
        let fixture = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "Here is the update. The SwiftUI project is delayed."),
            engine: StubScribeTranscriptionEngine(text: "Write a project update about SwiftUI."))
        let session = SessionMemoryLifecycleSpy(audio: fixture.audio)
        let persistent = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        let revoke: () -> Void
        if kind == "session" {
            session.draftFactsToReturn = .init(recordIDs: [UUID()], texts: [fact])
            fixture.coordinator.installSessionMemoryContext(session)
            revoke = { session.draftFactsToReturn = nil }
        } else {
            persistent.permitsLocalDraftUse = true
            persistent.seedSavedFact(fact)
            fixture.coordinator.installPersistentMemoryContext(persistent)
            revoke = {
                persistent.savedFacts.removeAll()
                persistent.seedSavedFact(fact) // Identical wording, different authority.
            }
        }
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        try #require(coordinator.reviewedResult != nil)
        fixture.context.simulatedProgress = [16, 32]
        if phase == "midway" { fixture.context.beforeProgress = { if $0 == 16 { revoke() } } }
        if phase == "after" { fixture.context.afterPosting = revoke }
        if phase == "stable" {
            try await coordinator.insertReviewedResult()
            #expect(fixture.context.insertedTexts.count == 1)
            #expect(!coordinator.insertionOutcomeUncertain)
        } else {
            await #expect(throws: ScribeContextError.captureCleared) { try await coordinator.insertReviewedResult() }
            #expect(coordinator.failure == .memoryUnavailable)
            #expect(coordinator.insertionOutcomeUncertain)
            #expect(coordinator.reviewedResult == nil)
            #expect(coordinator.takeReviewedDraftForCopy() == nil)
            #expect(fixture.context.insertedTexts.count == (phase == "after" ? 1 : 0))
            #expect(session.chosenDraftSelections.isEmpty)
        }
        #expect(fixture.context.observedProgress == (phase == "midway" ? [16] : [16, 32]))
        #expect(coordinator.reviewedHistoryDraft() == nil)
        await coordinator.cancel()
    }

    @Test
    func persistentRevocationCallbackStopsTheNextBatchAndClearsRetryAuthority() async throws {
        let fixture = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "The SwiftUI project is delayed."),
            engine: StubScribeTranscriptionEngine(text: "Write a project update about SwiftUI."))
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The SwiftUI project is delayed.")
        let coordinator = fixture.coordinator
        coordinator.installPersistentMemoryContext(memory)
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        fixture.context.simulatedProgress = [16]
        fixture.context.beforeProgress = { [weak coordinator] _ in
            memory.permitsLocalDraftUse = false
            coordinator?.persistentMemoryDidInvalidate()
        }
        await #expect(throws: ScribeContextError.captureCleared) { try await coordinator.insertReviewedResult() }
        #expect(coordinator.insertionOutcomeUncertain)
        #expect(coordinator.failure == .memoryUnavailable)
        #expect(coordinator.reviewedResult == nil)
        #expect(fixture.context.insertedTexts.isEmpty)
        await #expect(throws: ScribeCoordinatorError.insertionAlreadyCompleted) {
            try await coordinator.insertReviewedResult()
        }
        await coordinator.cancel()
    }

    @Test
    func factForgottenDuringInsertionPreflightPostsNoText() async throws {
        let fixture = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "Could you update me on my delayed refund?"),
            engine: StubScribeTranscriptionEngine(text: "Ask for an update on the refund.")
        )
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        memory.draftFactsToReturn = .init(recordIDs: [UUID()], texts: ["The refund is delayed."])
        fixture.coordinator.installSessionMemoryContext(memory)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        fixture.context.beforeSelectedTextPreflight = { memory.draftFactsToReturn = nil }

        do {
            try await fixture.coordinator.insertReviewedResult()
            Issue.record("A revoked fact must stop the insertion preflight")
        } catch ScribeContextError.captureCleared {
        } catch {
            Issue.record("Expected the invalidated capture error")
        }
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.failure == .memoryUnavailable)
        #expect(!fixture.coordinator.insertionOutcomeUncertain)
        await fixture.coordinator.cancel()
    }

    @Test
    func ambiguousSessionFollowUpAsksForIssueWithoutCallingProvider() async throws {
        let provider = CapturingScribeProvider(resultText: "Must not generate")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text: "Ask for an update.")
        )
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        memory.draftFactsError = .ambiguousFollowUp
        fixture.coordinator.installSessionMemoryContext(memory)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()

        #expect(fixture.coordinator.failure == .memoryAmbiguous)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(!fixture.coordinator.canRetryGeneration)
        #expect(fixture.coordinator.literalRecoveryTranscript == "Ask for an update.")
        #expect(await provider.requests.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test
    func ambiguityAfterOneFactInvalidatesItsPreviouslyReviewedDraft() async throws {
        let fixture = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "Could you update me on my delayed refund?"),
            engine: StubScribeTranscriptionEngine(text: "Ask for an update.")
        )
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        memory.draftFactsToReturn = .init(recordIDs: [UUID()], texts: ["The refund is delayed."])
        fixture.coordinator.installSessionMemoryContext(memory)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.reviewedResult != nil)

        memory.draftFactsError = .ambiguousFollowUp
        await fixture.coordinator.retryGeneration()
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.failure == .memoryUnavailable)
        #expect(fixture.coordinator.takeReviewedDraftForCopy() == nil)
        await fixture.coordinator.cancel()
    }

    @Test
    func explicitMemoryCommandStaysLocalAndDoesNotBecomeADraft() async throws {
        let provider = CapturingScribeProvider(resultText: "Must not generate")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text: "Remember that this project uses SwiftUI.")
        )
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        memory.acceptsExplicitCommands = true
        fixture.coordinator.installSessionMemoryContext(memory)

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()

        let notice = try #require(memory.performedNotice)
        #expect(memory.performedCommand == .remember(fact: "this project uses SwiftUI."))
        #expect(fixture.coordinator.state == .memoryNotice(notice))
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(await provider.requests.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test
    func sessionMemoryIdentityStartsAfterMicrophoneAndClearsOnCancel() async throws {
        let fixture = ScribeCoordinatorFixture()
        let memory = SessionMemoryLifecycleSpy(audio: fixture.audio)
        fixture.coordinator.installSessionMemoryContext(memory)
        try await fixture.coordinator.beginDirectDictation()
        for _ in 0..<100 where memory.startedActionID == nil { await Task.yield() }
        let actionID = try #require(fixture.coordinator.activeRequestID)
        #expect(memory.startedActionID == actionID)
        #expect(memory.microphoneWasLiveAtBegin)
        await fixture.coordinator.cancel()
        #expect(memory.clearedActionIDs.contains(actionID))
    }

    @Test
    func refreshInvalidatesLateRetryAndKeepsNewSourceAttribution() async throws {
        let reader = SelectedTextRuntimeTestReader(text: "Original source.")
        let controller = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true),
            reader: reader, permissions: { .init(accessibility: true) })
        let provider = SuspendedRefinementProvider()
        let fixture = ScribeCoordinatorFixture(provider: provider,
            recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: controller, engine: StubScribeTranscriptionEngine(text: "Make this shorter."))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let old = try #require(fixture.coordinator.selectedTextReviewSource)
        let retry = Task { await fixture.coordinator.retryGeneration() }
        await provider.waitForSuspendedRequest()
        await reader.setText("New source.")
        let refreshed = await fixture.coordinator.refreshSelectedTextSource(id: old.id)
        #expect(refreshed)
        let currentID = fixture.coordinator.activeRequestID
        await provider.completeSuspendedRequest()
        await retry.value
        #expect(fixture.coordinator.reviewedResult?.text == "Newer accepted draft")
        #expect(fixture.coordinator.reviewedResult?.requestID == currentID)
        #expect(fixture.coordinator.selectedTextReviewSource?.id != old.id)
        #expect(fixture.coordinator.selectedTextReviewSource?.text == "New source.")
        #expect(fixture.context.insertedTexts.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test
    func refreshProviderFailurePublishesEligibleRetry() async throws {
        let reader = SelectedTextRuntimeTestReader()
        let controller = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true),
            reader: reader, permissions: { .init(accessibility: true) })
        let fixture = ScribeCoordinatorFixture(providerResponses: [.success("Draft."), .failure(.offline)],
            recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: controller, engine: StubScribeTranscriptionEngine(text: "Make this shorter."))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let source = try #require(fixture.coordinator.selectedTextReviewSource)
        var retryAtFailurePublication = false
        fixture.coordinator.onStateChange = { state in
            if case .failed = state { retryAtFailurePublication = fixture.coordinator.canRetryGeneration }
        }
        let refreshed = await fixture.coordinator.refreshSelectedTextSource(id: source.id)
        #expect(refreshed)
        #expect(fixture.coordinator.failure == .provider(.offline))
        #expect(retryAtFailurePublication)
        #expect(fixture.coordinator.takeUnpolishedDraftForCopy() == nil)
        fixture.coordinator.onStateChange = nil
        await fixture.coordinator.cancel()
    }

    @Test
    func refreshingSelectionCreatesNewActionWhileRetryKeepsOriginalSnapshot() async throws {
        let reader = SelectedTextRuntimeTestReader(text: "Original selection ready for review.")
        let controller = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true),
            reader: reader, permissions: { .init(accessibility: true) })
        let provider = CapturingScribeProvider(resultText: "Draft for review.")
        let fixture = ScribeCoordinatorFixture(provider: provider,
            recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: controller, engine: RefinementSequenceEngine(texts: ["Make this shorter."]))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let old = try #require(fixture.coordinator.selectedTextReviewSource)
        let oldID = fixture.coordinator.activeRequestID
        await reader.setText("Replacement selection ready for review.")
        await fixture.coordinator.retryGeneration()
        #expect(fixture.coordinator.selectedTextReviewSource?.id == old.id)
        #expect(await reader.readCount == 1)
        let didRefresh = await fixture.coordinator.refreshSelectedTextSource(id: old.id)
        #expect(didRefresh)
        #expect(fixture.coordinator.activeRequestID != oldID)
        let fresh = try #require(fixture.coordinator.selectedTextReviewSource)
        #expect(fresh.id != old.id)
        #expect(fresh.text == "Replacement selection ready for review.")
        let requests = await provider.requests
        try #require(requests.count == 3)
        #expect(requests[0].input == requests[1].input)
        #expect(requests[2].id != requests[1].id)
        #expect(requests[2].input.userMessage.contains("Replacement selection"))
        #expect(!requests[2].input.userMessage.contains("Original selection"))
        #expect(!requests[2].input.userMessage.contains("Draft for review."))
        #expect(await reader.readCount == 2)
        #expect(fixture.context.contextRestoreCount == 1)
        #expect(fixture.context.captureCount == 1)
        #expect(fixture.audio.startCount == 1)
        #expect(fixture.coordinator.literalTranscript == "Make this shorter.")
        #expect(fixture.coordinator.literalRecoveryTranscript == nil)
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
        #expect(fixture.context.insertedTexts.isEmpty)
        let stale = await fixture.coordinator.refreshSelectedTextSource(id: old.id)
        #expect(!stale)
        await fixture.coordinator.cancel()
    }

    @Test(arguments: [false, true])
    func cancelledOrRevokedRefreshCannotPublishLateSource(revoke: Bool) async throws {
        let reader = SelectedTextRuntimeTestReader()
        let controller = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true),
            reader: reader, permissions: { .init(accessibility: true) })
        let provider = CapturingScribeProvider(resultText: "Draft.")
        let fixture = ScribeCoordinatorFixture(provider: provider,
            recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: controller, engine: RefinementSequenceEngine(texts: ["Make this shorter."]))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let source = try #require(fixture.coordinator.selectedTextReviewSource)
        await reader.suspendNextRead()
        let refresh = Task { await fixture.coordinator.refreshSelectedTextSource(id: source.id) }
        await reader.waitForPendingRead()
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.selectedTextReviewSource == nil)
        #expect(fixture.coordinator.literalRecoveryTranscript == nil)
        #expect(!fixture.coordinator.canRetryGeneration)
        let duplicate = await fixture.coordinator.refreshSelectedTextSource(id: source.id)
        #expect(!duplicate)
        if revoke { controller.updatePreferences(.init()) }
        else { await fixture.coordinator.cancel() }
        await reader.resume()
        _ = await refresh.value
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.literalTranscript == nil)
        #expect(fixture.coordinator.selectedTextReviewSource == nil)
        #expect(await provider.requests.count == 1)
        #expect(fixture.context.insertedTexts.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test(arguments: [false, true])
    func failedRefreshNeverPromotesEditingInstructionToMessage(targetFails: Bool) async throws {
        let reader = SelectedTextRuntimeTestReader()
        let controller = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true),
            reader: reader, permissions: { .init(accessibility: true) })
        let provider = CapturingScribeProvider(resultText: "Draft.")
        let fixture = ScribeCoordinatorFixture(provider: provider,
            recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: controller, engine: RefinementSequenceEngine(texts: ["Make this shorter."]))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let source = try #require(fixture.coordinator.selectedTextReviewSource)
        if targetFails { fixture.context.shouldVerify = false }
        else { await reader.setText("") }
        let started = await fixture.coordinator.refreshSelectedTextSource(id: source.id)
        #expect(started)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.takeUnpolishedDraftForCopy() == nil)
        #expect(fixture.coordinator.unpolishedHistoryDraft() == nil)
        #expect(!fixture.coordinator.canRetryGeneration)
        #expect(await provider.requests.count == 1)
        #expect(fixture.audio.startCount == 1)
        #expect(fixture.context.insertedTexts.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test
    func excludedSourceReplacementUsesOnlyNewSpeechAndDoesNotChangeCapturePreferences() async throws {
        let sourceText = "EXCLUDED_SOURCE_CANARY for the previous draft."
        let reader = SelectedTextRuntimeTestReader(text: sourceText)
        let preferences = ComposeSelectedTextContextPreferences(isEnabled: true, textEditAllowed: true)
        let controller = ComposeSelectedTextContextController(preferences: preferences, reader: reader, permissions: { .init(accessibility: true) })
        let provider = CapturingScribeProvider(resultText: "Draft for review.")
        let fixture = ScribeCoordinatorFixture(
            provider: provider, recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: controller,
            engine: RefinementSequenceEngine(texts: ["Make this shorter.", "The new message is ready.", "Make this shorter."])
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let oldActionID = try #require(fixture.coordinator.activeRequestID)
        let old = try #require(fixture.coordinator.selectedTextReviewSource)
        fixture.coordinator.excludeSelectedTextSource(id: old.id)
        let excludedRefresh = await fixture.coordinator.refreshSelectedTextSource(id: old.id)
        #expect(!excludedRefresh)
        #expect(await reader.readCount == 1)
        let staleStarted = try await fixture.coordinator.recordReplacementWithoutSelectedSource(id: UUID())
        #expect(!staleStarted)
        #expect(fixture.coordinator.activeRequestID == oldActionID)
        let started = try await fixture.coordinator.recordReplacementWithoutSelectedSource(id: old.id)
        #expect(started)
        #expect(fixture.coordinator.activeRequestID != oldActionID)
        #expect(fixture.coordinator.selectedTextReviewSource == nil)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(await reader.readCount == 1)
        await fixture.coordinator.finishRecording()
        let requests = await provider.requests
        try #require(requests.count == 2)
        #expect(requests[1].input.userMessage.contains("The new message is ready."))
        #expect(!requests[1].input.userMessage.contains(sourceText))
        #expect(!requests[1].input.systemMessage.contains(sourceText))
        #expect(!requests[1].input.userMessage.contains("Draft for review."))
        #expect(fixture.coordinator.literalTranscript == "The new message is ready.")
        #expect(fixture.coordinator.reviewedHistoryDraft()?.originalText == "The new message is ready.")
        #expect(controller.preferences == preferences)
        await fixture.coordinator.cancel()
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(await reader.readCount == 2)
        #expect(fixture.coordinator.usesSelectedTextContext)
        await fixture.coordinator.cancel()
    }

    @Test
    func genericRecordAgainAlsoHonorsExclusionAndMissingSourceStartsNoModelWork() async throws {
        let reader = SelectedTextRuntimeTestReader()
        let controller = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader,
            permissions: { .init(accessibility: true) }
        )
        let provider = CapturingScribeProvider(resultText: "Old draft.")
        let fixture = ScribeCoordinatorFixture(
            provider: provider, recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: controller, engine: RefinementSequenceEngine(texts: ["Make this shorter.", "Make this shorter."])
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let source = try #require(fixture.coordinator.selectedTextReviewSource)
        let notExcluded = try await fixture.coordinator.recordReplacementWithoutSelectedSource(id: source.id)
        #expect(!notExcluded)
        #expect(fixture.coordinator.reviewedResult?.text == "Old draft.")
        fixture.coordinator.excludeSelectedTextSource(id: source.id)
        try await fixture.coordinator.reRecord()
        await fixture.coordinator.finishRecording()
        #expect(await reader.readCount == 1)
        #expect(await provider.requests.count == 1)
        #expect(fixture.coordinator.failure == .missingSource)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.selectedTextReviewSource == nil)
        await fixture.coordinator.cancel()
    }

    @Test
    func repeatedReplacementCallbacksCannotCancelOrDuplicateTheNewRecording() async throws {
        let reader = SelectedTextRuntimeTestReader()
        let controller = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader,
            permissions: { .init(accessibility: true) }
        )
        let engine = RefinementSequenceEngine(texts: ["Make this shorter.", "A complete new message."], suspendsSecondStart: true)
        let fixture = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "Draft."),
            recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: controller, engine: engine
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let source = try #require(fixture.coordinator.selectedTextReviewSource)
        fixture.coordinator.excludeSelectedTextSource(id: source.id)
        let replacement = Task { try await fixture.coordinator.recordReplacementWithoutSelectedSource(id: source.id) }
        await engine.waitUntilStartSuspended()
        let newID = fixture.coordinator.activeRequestID
        let duplicate = try await fixture.coordinator.recordReplacementWithoutSelectedSource(id: source.id)
        #expect(!duplicate)
        try await fixture.coordinator.reRecord()
        #expect(fixture.coordinator.activeRequestID == newID)
        await engine.resumeStart()
        let started = try await replacement.value
        #expect(started)
        #expect(await reader.readCount == 1)
        await fixture.coordinator.finishRecording()
        #expect(fixture.context.captureCount == 2)
        #expect(fixture.coordinator.literalTranscript == "A complete new message.")
        await fixture.coordinator.cancel()
    }

    @Test
    func delayedSourceControlsCannotRewindAnInsertionAlreadyInProgress() async throws {
        let reader = SelectedTextRuntimeTestReader()
        let controller = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader,
            permissions: { .init(accessibility: true) }
        )
        let fixture = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "Approved draft."),
            recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: controller, engine: StubScribeTranscriptionEngine(text: "Make this shorter.")
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let source = try #require(fixture.coordinator.selectedTextReviewSource)
        let actionID = try #require(fixture.coordinator.activeRequestID)
        await reader.setCaretLocation(3 + "Approved draft.".utf16.count)
        await reader.suspendNextRead()
        let insertion = Task { try await fixture.coordinator.insertReviewedResult() }
        await reader.waitForPendingRead()
        #expect(fixture.coordinator.state == .inserting(requestID: actionID))
        fixture.coordinator.excludeSelectedTextSource(id: source.id)
        #expect(!fixture.coordinator.canInspectSelectedTextSource(id: source.id))
        #expect(!fixture.coordinator.isSelectedTextSourceExcluded)
        #expect(fixture.coordinator.state == .inserting(requestID: actionID))
        await reader.resume()
        try await insertion.value
        #expect(fixture.context.insertedTexts == ["Approved draft."])
        #expect(fixture.coordinator.state == .succeeded(requestID: actionID))
        #expect(fixture.coordinator.selectedTextReviewSource == nil)
    }

    @Test
    func localPreviewIsBoundToTheLiveSourceAndNeverRedraftsOrPosts() async throws {
        let reader = SelectedTextRuntimeTestReader(text: "Review draft_id and renderPreview.")
        let controller = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader,
            permissions: { .init(accessibility: true) }
        )
        let provider = CapturingScribeProvider(resultText: "Review draft_id and renderPreview, please.")
        let fixture = ScribeCoordinatorFixture(
            provider: provider, recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: controller, engine: StubScribeTranscriptionEngine(text: "Make this warmer.")
        )
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let source = try #require(coordinator.selectedTextReviewSource)
        let draft = coordinator.reviewedResult
        #expect(await reader.previews.isEmpty)
        #expect(await coordinator.previewSelectedTextSource(id: UUID(), kind: .code) == nil)
        fixture.context.shouldVerify = false
        #expect(await coordinator.previewSelectedTextSource(id: source.id, kind: .filename) == nil)
        #expect(await reader.previews.isEmpty)
        fixture.context.reviewControlFocusAllowed = true
        let result = await coordinator.previewSelectedTextSource(id: source.id, kind: .code)
        try #require(result?.lines == ["draft_id", "renderPreview"])
        #expect(await reader.previews == [.code])
        await reader.suspendNextRead()
        let late = Task { await coordinator.previewSelectedTextSource(id: source.id, kind: .nearby) }
        await reader.waitForPendingRead()
        coordinator.excludeSelectedTextSource(id: source.id)
        await reader.resume()
        #expect(await late.value == nil)
        #expect(await coordinator.previewSelectedTextSource(id: source.id, kind: .filename) == nil)
        #expect(await reader.previews == [.code, .nearby])
        #expect(coordinator.reviewedResult == draft)
        #expect(await provider.requests.count == 1)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func excludingSelectedSourceKeepsAttributionButDisablesInsertionAndRetry() async throws {
        let text = "Original selected source with Cafe\u{301}."
        let reader = SelectedTextRuntimeTestReader(text: text)
        let controller = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader,
            permissions: { .init(accessibility: true) }
        )
        let provider = CapturingScribeProvider(resultText: "Previous draft.")
        let fixture = ScribeCoordinatorFixture(
            provider: provider, recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: controller, engine: StubScribeTranscriptionEngine(text: "Make this shorter.")
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let source = try #require(fixture.coordinator.selectedTextReviewSource)
        #expect(Data(source.text.utf8) == Data(text.utf8))
        #expect(source.includedUTF8Bytes == text.utf8.count)
        #expect(fixture.coordinator.canInspectSelectedTextSource(id: source.id))
        fixture.coordinator.excludeSelectedTextSource(id: source.id)
        #expect(fixture.coordinator.isSelectedTextSourceExcluded)
        #expect(fixture.coordinator.selectedTextReviewSource?.text == text)
        #expect(fixture.coordinator.selectedTextContextStatus == "Excluded source · Previous draft")
        #expect(fixture.coordinator.reviewedResult?.text == "Previous draft.")
        #expect(!fixture.coordinator.canRetryGeneration)
        #expect(fixture.coordinator.takeReviewedDraftForCopy() == "Previous draft.")
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
        #expect(fixture.coordinator.literalRecoveryTranscript == nil)
        do {
            try await fixture.coordinator.insertReviewedResult()
            Issue.record("Excluded-source draft must not be inserted")
        } catch { #expect(error as? ScribeCoordinatorError == .invalidState) }
        await fixture.coordinator.retryGeneration()
        #expect(await provider.requests.count == 1)
        #expect(await reader.readCount == 1)
        #expect(fixture.context.insertedTexts.isEmpty)
        await fixture.coordinator.cancel()
        #expect(fixture.coordinator.selectedTextReviewSource == nil)
    }

    @Test
    func sourceExclusionInvalidatesAPendingRetryWithoutRelabelingItsOldDraft() async throws {
        let controller = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true), reader: SelectedTextRuntimeTestReader(),
            permissions: { .init(accessibility: true) }
        )
        let provider = SuspendedRefinementProvider()
        let fixture = ScribeCoordinatorFixture(
            provider: provider, recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: controller, engine: StubScribeTranscriptionEngine(text: "Make this shorter.")
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let source = try #require(fixture.coordinator.selectedTextReviewSource)
        let retry = Task { await fixture.coordinator.retryGeneration() }
        await provider.waitForSuspendedRequest()
        fixture.coordinator.excludeSelectedTextSource(id: source.id)
        await provider.completeSuspendedRequest()
        await retry.value
        #expect(fixture.coordinator.reviewedResult?.text == "Initial draft")
        #expect(fixture.coordinator.selectedTextReviewSource?.id == source.id)
        #expect(fixture.coordinator.selectedTextReviewSource?.isExcluded == true)
        #expect(fixture.coordinator.selectedTextSourceProvenance?.sourceSnapshotID == source.id)
        #expect(fixture.context.insertedTexts.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test
    func exclusionIsActionScopedAndRevocationStillClearsItsPreviousDraft() async throws {
        let controller = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true), reader: SelectedTextRuntimeTestReader(),
            permissions: { .init(accessibility: true) }
        )
        let fixture = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "Previous draft."),
            recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: controller, engine: StubScribeTranscriptionEngine(text: "Make this shorter.")
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let old = try #require(fixture.coordinator.selectedTextReviewSource)
        fixture.coordinator.excludeSelectedTextSource(id: UUID())
        #expect(!fixture.coordinator.isSelectedTextSourceExcluded)
        fixture.coordinator.excludeSelectedTextSource(id: old.id)
        await fixture.coordinator.cancel()
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let current = try #require(fixture.coordinator.selectedTextReviewSource)
        #expect(current.id != old.id)
        #expect(!current.isExcluded)
        #expect(!fixture.coordinator.canInspectSelectedTextSource(id: old.id))
        fixture.coordinator.excludeSelectedTextSource(id: old.id)
        #expect(!fixture.coordinator.isSelectedTextSourceExcluded)
        fixture.coordinator.excludeSelectedTextSource(id: current.id)
        controller.updatePreferences(.init())
        #expect(fixture.coordinator.selectedTextReviewSource == nil)
        #expect(fixture.coordinator.takeReviewedDraftForCopy() == nil)
        #expect(fixture.coordinator.reviewedResult == nil)
        await fixture.coordinator.cancel()
    }

    @Test
    func selectedRewritePublishesCompilerProvenanceAndRejectsExpiredCopy() async throws {
        var now = Date()
        let controller = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true), reader: SelectedTextRuntimeTestReader(),
            permissions: { .init(accessibility: true) }, now: { now }
        )
        let fixture = ScribeCoordinatorFixture(
            providerResponses: [.success("Shorter draft.")],
            recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: controller, engine: StubScribeTranscriptionEngine(text: "Make this shorter.")
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let provenance = try #require(fixture.coordinator.selectedTextSourceProvenance)
        #expect(provenance.includedSectionIDs == [1])
        #expect(provenance.omittedSectionIDs.isEmpty)
        #expect(provenance.includedUTF8Bytes == "Selected source".utf8.count)
        #expect(fixture.coordinator.takeReviewedDraftForCopy() == "Shorter draft.")
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
        now += 121
        #expect(fixture.coordinator.takeReviewedDraftForCopy() == nil)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.literalRecoveryTranscript == nil)
        #expect(fixture.coordinator.selectedTextSourceProvenance == nil)
        #expect(fixture.coordinator.failure == .context(.captureCleared))
        #expect(fixture.context.insertedTexts.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test
    func selectedRewriteExpiresDuringProviderWorkAndCannotPublishLateDraft() async throws {
        var now = Date()
        let provider = SuspendedSelectedRewriteProvider()
        let controller = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true), reader: SelectedTextRuntimeTestReader(),
            permissions: { .init(accessibility: true) }, now: { now }
        )
        let fixture = ScribeCoordinatorFixture(
            provider: provider, recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: controller, engine: StubScribeTranscriptionEngine(text: "Make this shorter.")
        )
        try await fixture.coordinator.beginDirectDictation()
        let finish = Task { await fixture.coordinator.finishRecording() }
        await provider.waitForRequest()
        now += 121
        await provider.complete()
        await finish.value
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.failure == .context(.captureCleared))
        #expect(!fixture.coordinator.canRetryGeneration)
        #expect(fixture.coordinator.takeReviewedDraftForCopy() == nil)
        #expect(fixture.context.insertedTexts.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test
    func expiredSelectedRewriteNeverDispatchesAndOversizedOutputCannotBeReviewed() async throws {
        var now = Date()
        let provider = CapturingScribeProvider(resultText: "Unused")
        let controller = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true), reader: SelectedTextRuntimeTestReader(),
            permissions: { .init(accessibility: true) }, now: { now }
        )
        let fixture = ScribeCoordinatorFixture(
            provider: provider, recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: controller, providerDispatchAuthorization: { _ in now += 121; return true },
            engine: StubScribeTranscriptionEngine(text: "Make this shorter.")
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(await provider.requests.isEmpty)
        #expect(fixture.coordinator.failure == .context(.captureCleared))
        await fixture.coordinator.cancel()

        let oversizedController = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true), reader: SelectedTextRuntimeTestReader(),
            permissions: { .init(accessibility: true) }
        )
        let oversized = ScribeCoordinatorFixture(
            providerResponses: [.success(String(repeating: "a", count: 16 * 1_024 + 1))],
            recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: oversizedController, engine: StubScribeTranscriptionEngine(text: "Make this shorter.")
        )
        try await oversized.coordinator.beginDirectDictation()
        await oversized.coordinator.finishRecording()
        #expect(oversized.coordinator.reviewedResult == nil)
        #expect(oversized.coordinator.failure == .provider(.resultTooLarge))
        #expect(oversized.coordinator.literalRecoveryTranscript == nil)
        await oversized.coordinator.cancel()
    }

    @Test
    func savedDefaultsReachSelectedRewriteWithVoicePrecedence() async throws {
        let reader = SelectedTextRuntimeTestReader(text: "Hey, the draft is ready.")
        let context = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader, permissions: { .init(accessibility: true) })
        let provider = CapturingScribeProvider(resultText: "Hello, the draft is ready.")
        let fixture = ScribeCoordinatorFixture(provider: provider, recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []), selectedTextContext: context, globalWritingDefaults: { .init(isEnabled: true, tone: .warm, preferConcise: true) }, engine: StubScribeTranscriptionEngine(text: "Write this formally."))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let input = try #require(await provider.requests.first?.input)
        #expect(input.systemMessage.contains(ScribeWritingDirection.tone(.formal).instruction))
        #expect(input.systemMessage.contains(ScribeWritingDirection.concise.instruction))
        #expect(!input.systemMessage.contains(ScribeWritingDirection.tone(.warm).instruction))
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
        await fixture.coordinator.cancel()
    }

    @Test
    func refinementVoiceOverridesPinnedGlobalTone() async throws {
        let provider = RefinementSequenceProvider(outputs: ["Hi Maya, the draft is ready.", "Maya, the draft is ready for your review."])
        let fixture = ScribeCoordinatorFixture(provider: provider, globalWritingDefaults: { .init(isEnabled: true, tone: .warm, preferConcise: true) }, engine: RefinementSequenceEngine(texts: ["Tell Maya the draft is ready.", "Write this formally."]))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        try await fixture.coordinator.beginRefinement()
        await fixture.coordinator.finishRecording()
        let requests = await provider.requests
        try #require(requests.count == 2)
        #expect(!requests[1].input.systemMessage.contains(ScribeWritingDirection.tone(.warm).instruction))
        #expect(requests[1].input.systemMessage.contains(ScribeWritingDirection.concise.instruction))
        #expect(requests[1].input.userMessage.contains("Write this formally."))
        #expect(fixture.coordinator.literalTranscript == "Tell Maya the draft is ready.")
        await fixture.coordinator.cancel()
    }

    @Test
    func pinnedProfileSurvivesShorterUndoAndTargetChangeThenReleasesItsScope() async throws {
        func profile(_ label: String) throws -> ResolvedScribeGuidance {
            .init(familyID: .general, familyDefinitionVersion: 1, presetID: try ScribePresetID("general.neutral"),
                  presetDefinitionVersion: 1, compiledPresetInstructions: label, customGuidance: nil,
                  resolutionSource: .configuredApplication, preservesExactLiterals: true, literalCapabilities: [])
        }
        let firstProfile = try profile("Use the first reviewed writing style.")
        let secondProfile = try profile("Use the next reviewed writing style.")
        var selected: ResolvedScribeGuidance? = firstProfile
        var appValues: [ComposeWritingPreferenceValue] = [.tone(.formal)]
        var global = ComposeGlobalWritingDefaults(isEnabled: true, tone: .warm, preferConcise: true)
        let spoken = "Tell Alex the project review is ready."
        let original = "Alex, the project review is ready for you."
        let short = "Alex, the review is ready."
        let provider = RefinementSequenceProvider(outputs: [original, short] + Array(repeating: short, count: 6))
        let engine = RefinementSequenceEngine(texts: [
            spoken, "Shorter.", spoken, spoken, spoken + " Keep it casual.", spoken, spoken, spoken
        ])
        var guidanceLookups = 0
        let fixture = ScribeCoordinatorFixture(
            provider: provider, applicationGuidanceResolver: { _, _ in
                guidanceLookups += 1
                return selected
            }, globalWritingDefaults: { global }, applicationWritingDefaults: { _ in appValues }, engine: engine
        )
        let control = fixture.coordinator
        let warm = ScribeWritingDirection.tone(.warm).instruction
        let formal = ScribeWritingDirection.tone(.formal).instruction
        let concise = ScribeWritingDirection.concise.instruction
        func record(_ style: ComposeStyleChoices? = nil) async throws -> ProviderSafeScribeInput {
            try await control.beginDirectDictation(mode: .writing, project: style)
            await control.finishRecording()
            try #require(control.reviewedResult != nil)
            let request = try #require(await provider.requests.last)
            return request.input
        }
        let first = try await record()
        #expect(first.userMessage.contains(firstProfile.compiledPresetInstructions))
        #expect(!first.userMessage.contains(warm) && !first.userMessage.contains(formal) && !first.userMessage.contains(concise))
        #expect(control.resolvedGuidance == firstProfile)
        selected = secondProfile
        try await control.beginRefinement()
        await control.finishRecording()
        #expect(control.reviewedResult?.text == short && control.resolvedGuidance == firstProfile)
        let refinement = try #require(await provider.requests.last?.input)
        #expect(!refinement.userMessage.contains(secondProfile.compiledPresetInstructions))
        #expect(!refinement.userMessage.contains(warm) && !refinement.userMessage.contains(formal))
        control.undoRefinement()
        #expect(control.reviewedResult?.text == original && control.resolvedGuidance == firstProfile)
        #expect(guidanceLookups == 1)
        fixture.context.shouldVerify = false
        await #expect(throws: ScribeContextError.targetChanged) { try await control.insertReviewedResult() }
        #expect(fixture.context.insertedTexts.isEmpty && control.takeReviewedDraftForCopy() == original)
        fixture.context.shouldVerify = true
        await control.cancel()
        let updated = try await record()
        #expect(updated.userMessage.contains(secondProfile.compiledPresetInstructions))
        #expect(!updated.userMessage.contains(firstProfile.compiledPresetInstructions))
        await control.cancel()
        selected = nil
        let app = try await record()
        #expect(control.resolvedGuidance == nil && app.userMessage.contains(formal) && app.userMessage.contains(concise))
        #expect(!app.userMessage.contains(warm))
        await control.cancel()
        let overridden = try await record()
        #expect(overridden.systemMessage.contains(ScribeWritingDirection.tone(.casual).instruction))
        #expect(!overridden.userMessage.contains(formal) && overridden.userMessage.contains(concise))
        await control.cancel()
        let lookupsBeforeProject = guidanceLookups
        let project = try await record(.init(tone: .polite))
        #expect(guidanceLookups == lookupsBeforeProject && control.usesProjectStyle)
        #expect(control.projectStyleNotice?.contains("Polite") == true)
        #expect(project.userMessage.contains(ScribeWritingDirection.tone(.polite).instruction))
        #expect(!project.userMessage.contains(formal) && !project.userMessage.contains(concise))
        await control.cancel()
        appValues = []
        let base = try await record()
        #expect(!control.usesProjectStyle && control.projectStyleNotice == nil)
        #expect(base.userMessage.contains(warm) && base.userMessage.contains(concise))
        await control.cancel()
        global.isEnabled = false
        let removed = try await record()
        #expect(!removed.userMessage.contains(warm) && !removed.userMessage.contains(concise))
        #expect(await provider.requests.count == 8)
        #expect(fixture.context.insertedTexts.isEmpty)
        await control.cancel()
    }

    @Test
    func globalDefaultsPinAtRecordingStartAndRefreshOnlyForNewAction() async throws {
        var defaults = ComposeGlobalWritingDefaults(isEnabled: true, tone: .warm, preferConcise: true)
        let provider = RefinementSequenceProvider(outputs: ["Draft", "Retried draft", "Next draft"])
        let fixture = ScribeCoordinatorFixture(provider: provider, globalWritingDefaults: { defaults })
        try await fixture.coordinator.beginDirectDictation()
        defaults.tone = .formal
        await fixture.coordinator.finishRecording()
        await fixture.coordinator.retryGeneration()
        let first = await provider.requests
        #expect(first.count == 2)
        #expect(first.allSatisfy { $0.input.userMessage.contains(ScribeWritingDirection.tone(.warm).instruction) })
        #expect(first.allSatisfy { !$0.input.userMessage.contains(ScribeWritingDirection.tone(.formal).instruction) })
        #expect(fixture.coordinator.literalTranscript == "Spoken request")
        await fixture.coordinator.cancel()
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let latest = try #require(await provider.requests.last)
        #expect(latest.input.userMessage.contains(ScribeWritingDirection.tone(.formal).instruction))
        await fixture.coordinator.cancel()
    }

    @Test
    func applicationDefaultsLoadAfterAudioStartsAndPinForTheRecording() async throws {
        var appValues: [ComposeWritingPreferenceValue] = [.tone(.formal)]
        var audioAtLookup: StubAudioCaptureService?
        var lookupSawLiveAudio = false
        let provider = CapturingScribeProvider(resultText: "The draft is ready.")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            globalWritingDefaults: {
                .init(isEnabled: true, tone: .warm, preferConcise: true)
            },
            applicationWritingDefaults: { _ in
                lookupSawLiveAudio = audioAtLookup?.isCapturing == true
                return appValues
            }
        )
        audioAtLookup = fixture.audio
        try await fixture.coordinator.beginDirectDictation()
        #expect(lookupSawLiveAudio)
        appValues = [.tone(.polite)]
        await fixture.coordinator.finishRecording()
        let first = try #require(await provider.requests.first?.input)
        #expect(first.userMessage.contains(ScribeWritingDirection.tone(.formal).instruction))
        #expect(first.userMessage.contains(ScribeWritingDirection.concise.instruction))
        #expect(!first.userMessage.contains(ScribeWritingDirection.tone(.warm).instruction))
        #expect(!first.userMessage.contains(ScribeWritingDirection.tone(.polite).instruction))
        await fixture.coordinator.cancel()
    }
    @Test
    func selectedRewriteRequiresItsOwnPinnedCapabilityBeforeDispatch() async throws {
        let reader = SelectedTextRuntimeTestReader()
        let context = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader, permissions: { .init(accessibility: true) })
        let provider = CapturingScribeProvider(resultText: "Never generated")
        let action = ScribeProviderActionSnapshot(provider: provider, destination: .legacyLocal, capabilityProfile: .init(supportedTaskRequirements: [.directDraft], maximumCompiledRequestUTF8Bytes: 12 * 1_024))
        let fixture = ScribeCoordinatorFixture(providerActionResolver: { action }, recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []), selectedTextContext: context, engine: StubScribeTranscriptionEngine(text: "Make this shorter."))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.failure == .capability(.unsupportedTask(.selectedTextRewrite)))
        #expect(await provider.requests.isEmpty)
        #expect(fixture.coordinator.literalRecoveryTranscript == nil)
        #expect(!fixture.coordinator.canRetryGeneration)
        #expect(fixture.coordinator.literalFailureGeneration == nil)
        await fixture.coordinator.cancel()
    }

    @Test
    func unchangedSelectionRemainsReviewableWithHonestNotice() async throws {
        let source = "Maya, the preview is ready for review."
        let reader = SelectedTextRuntimeTestReader(text: source)
        let context = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader, permissions: { .init(accessibility: true) })
        let fixture = ScribeCoordinatorFixture(providerResponses: [.success("  " + source + "\n")], recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []), selectedTextContext: context, engine: StubScribeTranscriptionEngine(text: "Make this shorter."))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.reviewedResult?.text == source)
        #expect(fixture.coordinator.failure == .selectedTextUnchanged)
        #expect(fixture.coordinator.selectedTextReviewSource?.isUnchanged == true)
        #expect(fixture.coordinator.providerFailure == nil)
        #expect(fixture.coordinator.takeReviewedDraftForCopy() == source)
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
        await #expect(throws: ScribeCoordinatorError.invalidState) {
            try await fixture.coordinator.insertReviewedResult()
        }
        #expect(fixture.context.insertedTexts.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test
    func unchangedWarmSelectionPublishesAReviewableLocalEdit() async throws {
        let source = "Maya, the preview is ready for review."
        let reader = SelectedTextRuntimeTestReader(text: source)
        let context = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader,
            permissions: { .init(accessibility: true) }
        )
        let fixture = ScribeCoordinatorFixture(
            providerResponses: [.success(source)],
            recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: context,
            engine: StubScribeTranscriptionEngine(text: "Make this warmer.")
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.reviewedResult?.text == "Hi Maya, the preview is ready for review.")
        #expect(fixture.coordinator.failure == nil)
        #expect(fixture.coordinator.selectedTextReviewSource?.isUnchanged == false)
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
        #expect(fixture.context.insertedTexts.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test
    func actualQuotedSelectionFailureCannotPromoteVoiceInstructionToDraft() async throws {
        // Frozen U9 selected-rewrite baseline: the model returned only the
        // quoted phrase and lost the surrounding request and quote marks.
        let source = "Please include the phrase \"Make it shorter\" in the review note."
        let reader = SelectedTextRuntimeTestReader(text: source)
        let context = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader, permissions: { .init(accessibility: true) })
        let provider = RefinementSequenceProvider(outputs: ["Make it shorter", "Please include \"Make it shorter\" in the review note. Thanks!"])
        let fixture = ScribeCoordinatorFixture(provider: provider, recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []), selectedTextContext: context, engine: StubScribeTranscriptionEngine(text: "Make this warmer."))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.failure == .provider(.invalidResult))
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.literalTranscript == "Make this warmer.")
        #expect(fixture.coordinator.literalRecoveryTranscript == nil)
        #expect(fixture.coordinator.takeUnpolishedDraftForCopy() == nil)
        #expect(fixture.coordinator.unpolishedHistoryDraft() == nil)
        let failedState = fixture.coordinator.state
        fixture.coordinator.useLiteralTranscript()
        #expect(fixture.coordinator.state == failedState)
        #expect(fixture.coordinator.reviewedResult == nil)
        await #expect(throws: ScribeCoordinatorError.invalidState) {
            try await fixture.coordinator.insertUnpolishedResult()
        }
        #expect(fixture.context.insertedTexts.isEmpty)
        let presentation = ScribeNotchPresentation.project(state: failedState, literalTranscript: fixture.coordinator.literalRecoveryTranscript, failureMessage: nil, canRetryGeneration: fixture.coordinator.canRetryGeneration)
        guard case let .failure(_, literal, recovery) = presentation.content else {
            Issue.record("Expected selected rewrite failure recovery")
            return
        }
        #expect(literal == nil)
        #expect(recovery == .retryGeneration)
        await fixture.coordinator.retryGeneration()
        #expect(fixture.coordinator.reviewedResult?.text == "Please include \"Make it shorter\" in the review note. Thanks!")
        #expect(fixture.coordinator.takeUnpolishedDraftForCopy() == nil)
        await #expect(throws: ScribeCoordinatorError.invalidState) {
            try await fixture.coordinator.insertUnpolishedResult()
        }
        await reader.setCaretLocation(3 + "Please include \"Make it shorter\" in the review note. Thanks!".utf16.count)
        try await fixture.coordinator.insertReviewedResult()
        #expect(fixture.context.insertedTexts == ["Please include \"Make it shorter\" in the review note. Thanks!"])
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
    }

    @Test
    func savedInspectionClosesOnFirstExpiryAndOnRevocation() async throws {
        let command = "Cadence, what do you remember for this document?"
        let fixture = ScribeCoordinatorFixture(engine: RefinementSequenceEngine(texts: [command, command]))
        let coordinator = fixture.coordinator
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        coordinator.installPersistentMemoryContext(memory)
        memory.seedSavedFact("The pilot is tentative.")
        memory.seedSavedFact("The client is Nila.", lifetime: 0.25)
        try await coordinator.beginDirectDictation(mode: .savedMemory)
        await coordinator.finishRecording()
        guard case let .memoryNotice(notice) = coordinator.state else {
            Issue.record("Expected saved fact inspection")
            return
        }
        #expect(notice.lifetime?.expiresAt == memory.savedFacts.last?.expiresAt)
        #expect(notice.detail.contains("Nila") && notice.detail.contains("pilot"))
        let deadline = ContinuousClock.now + .seconds(2)
        while case .memoryNotice = coordinator.state, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(coordinator.state == .idle)
        #expect(memory.savedFacts.count == 2)
        memory.savedFacts.removeLast() // Simulate the store pruning the expired record.
        try await coordinator.beginDirectDictation(mode: .savedMemory)
        await coordinator.finishRecording()
        coordinator.sessionMemoryDidInvalidate()
        guard case let .memoryNotice(current) = coordinator.state else {
            Issue.record("Session preferences changed a saved inspection")
            return
        }
        #expect(current.detail.contains("pilot") && !current.detail.contains("Nila"))
        coordinator.persistentMemoryDidInvalidate()
        #expect(coordinator.state == .idle)
        #expect(memory.savedFacts.count == 1 && fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func memoryOnlyRecordingSkipsWritingProviderAndRejectsOrdinarySpeech() async throws {
        let fixture = ScribeCoordinatorFixture(
            providerActionResolver: {
                Issue.record("Unexpected writing provider preflight")
                throw ScribeProviderFailure(phase: .generation, category: .providerUnavailable,
                                            retryDisposition: .changeConfiguration)
            },
            providerDispatchAuthorization: { _ in Issue.record("Unexpected dispatch"); return false },
            engine: RefinementSequenceEngine(texts: [
                "Cadence, what do you remember for this document?",
                "Write a note about this client.",
                "Cadence, forget saved facts for this document."
            ])
        )
        let coordinator = fixture.coordinator
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.seedSavedFact("The client is Nila.")
        coordinator.installPersistentMemoryContext(memory)
        try await coordinator.beginDirectDictation(mode: .savedMemory)
        await coordinator.finishRecording()
        guard case let .memoryNotice(inspection) = coordinator.state else {
            Issue.record("Expected local inspection")
            return
        }
        #expect(inspection.detail.contains("Nila"))
        try await coordinator.beginDirectDictation(mode: .savedMemory)
        await coordinator.finishRecording()
        guard case let .memoryNotice(noCommand) = coordinator.state else {
            Issue.record("Ordinary speech must not become a draft")
            return
        }
        #expect(!noCommand.detail.contains("client"))
        #expect(coordinator.literalRecoveryTranscript == nil && coordinator.reviewedHistoryDraft() == nil)
        try await coordinator.beginDirectDictation(mode: .savedMemory)
        await coordinator.finishRecording()
        guard case let .persistentMemoryForgetProposal(review) = coordinator.state else {
            Issue.record("Expected explicit forget review")
            return
        }
        #expect(!memory.forgotten)
        #expect(coordinator.confirmPersistentMemoryForgetProposal(id: review.proposalID))
        #expect(memory.forgotten && fixture.context.insertedTexts.isEmpty)
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test
    func explicitWordsOnlyRecordingSkipsProviderContextCommandsAndAutomaticInsertion() async throws {
        let reader = SelectedTextRuntimeTestReader()
        let selection = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader,
            permissions: { .init(accessibility: true) }
        )
        var preflights = 0
        let startupID = UUID()
        let missingProvider = ScribeProviderFailure(
            phase: .generation, category: .setupRequired, retryDisposition: .none
        )
        let phrase = "Cadence, remember for later that the client is Nila."
        let fixture = ScribeCoordinatorFixture(
            providerActionResolver: {
                preflights += 1
                throw missingProvider
            },
            recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: selection,
            applicationWritingDefaults: { _ in Issue.record("Unexpected writing defaults"); return [] },
            providerDispatchAuthorization: { _ in Issue.record("Unexpected provider dispatch"); return false },
            engine: RefinementSequenceEngine(texts: [phrase, "literal camel case parse I D end literal"])
        )
        let coordinator = fixture.coordinator
        let session = SessionMemoryLifecycleSpy(audio: fixture.audio)
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        coordinator.installSessionMemoryContext(session)
        coordinator.installPersistentMemoryContext(memory)
        do {
            try await coordinator.beginDirectDictation(actionID: startupID, mode: .writing)
            Issue.record("Missing provider unexpectedly started recording")
        } catch let failure as ScribeProviderFailure {
            let offer = ScribeNotchFailureRecovery.StartupOffer(
                id: startupID, failure: failure, allowsMemory: false
            )
            #expect(offer.action == .setup && offer.id == startupID && !offer.allowsMemory)
        }
        #expect(fixture.audio.startCount == 0)
        try await coordinator.beginDirectDictation(transcriptOnly: true)
        #expect(fixture.audio.isCapturing)
        await coordinator.finishRecording()
        #expect(coordinator.reviewedResult?.text == phrase)
        #expect(coordinator.reviewedHistoryDraft()?.originalText == phrase)
        #expect(coordinator.reviewedHistoryDraft()?.composedText == nil)
        #expect(coordinator.isTranscriptOnly)
        #expect(coordinator.activeProviderKind == nil)
        #expect(!coordinator.canRefineReviewedDraft && !coordinator.canRetryGeneration)
        #expect(coordinator.screenContextReviewCandidate == nil)
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(fixture.arbiter.activeKind == nil)
        try await coordinator.reRecord()
        await coordinator.finishRecording()
        #expect(coordinator.reviewedResult?.text == "literal camel case parse I D end literal")
        #expect(preflights == 1)
        #expect(await reader.readCount == 0)
        #expect(session.startedActionID == nil)
        #expect(memory.prepared == nil)
        try await coordinator.insertReviewedResult()
        #expect(fixture.context.insertedTexts == ["literal camel case parse I D end literal"])
        await #expect(throws: ScribeProviderFailure.self) { try await coordinator.beginDirectDictation() }
        #expect(preflights == 2)
        #expect(!coordinator.isTranscriptOnly)
    }

    @Test(arguments: [ScribeProviderError.offline, .timedOut, .unavailable])
    func choosingYourWordsEndsProviderWorkWithoutSendingOrInsertingAgain(error: ScribeProviderError) async throws {
        let fixture = ScribeCoordinatorFixture(providerResponses: [.failure(error), .success("Unexpected second draft")])
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        #expect(coordinator.failure == .provider(error))
        #expect(coordinator.canReviewLiteralAfterFailure)
        #expect(coordinator.canRetryGeneration)
        coordinator.useLiteralTranscript()
        #expect(!coordinator.canRetryGeneration)
        #expect(!coordinator.canRefineReviewedDraft)
        #expect(coordinator.activeProviderKind == nil)
        await coordinator.retryGeneration()
        #expect(coordinator.reviewedResult?.text == "Spoken request")
        #expect(fixture.context.insertedTexts.isEmpty)
        try await coordinator.insertReviewedResult()
        #expect(fixture.context.insertedTexts == ["Spoken request"])
    }

    @Test
    func useMyWordsDropsDocumentContextBeforeLateCompletion() async throws {
        let speech = "Draft an update for the client."
        let provider = SuspendedSelectedRewriteProvider()
        let fixture = ScribeCoordinatorFixture(provider: provider,
            engine: StubScribeTranscriptionEngine(text: speech), generationTimeout: .seconds(2))
        let coordinator = fixture.coordinator
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The client is Nila.")
        coordinator.installPersistentMemoryContext(memory)
        try await coordinator.beginDirectDictation(historyPermit: UUID())
        let pending = Task { await coordinator.finishRecording() }
        await provider.waitForRequest()
        let attempt = coordinator.literalReviewAttemptID
        let usedFact = await provider.pendingMessageContains("The client is Nila.")
        if let attempt { coordinator.stopDraftingAndReviewWords(attemptID: attempt) }
        let immediate = coordinator.reviewedResult?.text
        await provider.complete()
        await pending.value
        #expect(usedFact && immediate == speech)
        #expect(coordinator.isTranscriptOnly && coordinator.reviewedResult?.text == speech)
        #expect(coordinator.sessionFactsReviewSource == nil && memory.boundActionID == nil)
        #expect(coordinator.reviewedHistoryDraft()?.finalText == speech)
        #expect(coordinator.editableDraft?.source == .originalTranscript)
        #expect(!coordinator.canRetryGeneration && fixture.context.insertedTexts.isEmpty)
    }

    @Test(arguments: [false, true])
    func revokingDocumentAccessDuringPausedReviewRejectsLatePreparation(fails: Bool) async throws {
        let fixture = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "The SwiftUI project is delayed."),
            engine: StubScribeTranscriptionEngine(text: "Write an update about the SwiftUI project."))
        let memory = RecoverableMemorySpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.simulateInterruption = true
        memory.seedSavedFact("The SwiftUI project is delayed.", lifetime: 30)
        let coordinator = fixture.coordinator
        coordinator.installPersistentMemoryContext(memory)
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let handle = try #require(memory.pausedDraft)
        let gate = SuspendedDispatchAuthorization()
        let starts = fixture.audio.startCount
        let captures = fixture.context.captureCount
        fixture.context.beforePreparation = {
            _ = await gate.authorize()
            if fails { throw ScribeContextError.targetChanged }
        }
        let pending = Task { await coordinator.reviewPausedDraft(requestID: handle.id) }
        await gate.waitUntilEntered()
        memory.permitsLocalDraftUse = false
        coordinator.documentAccessibilityRevoked()
        let revision = coordinator.presentationRevision
        #expect(memory.pausedDraft == nil && coordinator.state == .idle)
        fixture.context.beforePreparation = nil
        await gate.resume()
        await pending.value
        #expect(coordinator.state == .idle && coordinator.presentationRevision == revision)
        #expect(!coordinator.isPreparingPausedReview && coordinator.reviewedResult == nil)
        #expect(coordinator.takeReviewedDraftForCopy() == nil && coordinator.activeRequestID == nil)
        #expect(fixture.context.captureCount == captures && fixture.audio.startCount == starts)
        #expect(fixture.context.insertedTexts.isEmpty && fixture.arbiter.activeKind == nil)
    }

    @Test
    func pausedDraftUsesFactDeadlineAndOnlyItsOwnDiscardAction() async throws {
        let fixture = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "The SwiftUI project is delayed."),
            engine: StubScribeTranscriptionEngine(text: "Write an update about the SwiftUI project."))
        let memory = RecoverableMemorySpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.simulateInterruption = true
        memory.seedSavedFact("The SwiftUI project is delayed.", lifetime: 30)
        let coordinator = fixture.coordinator
        coordinator.installPersistentMemoryContext(memory)
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        guard case let .memoryNotice(notice) = coordinator.state else {
            Issue.record("Expected interrupted draft notice")
            return
        }
        #expect(notice.isPausedDraft)
        let expires = try #require(notice.lifetime?.expiresAt)
        let factExpires = try #require(memory.savedFacts.first?.expiresAt)
        #expect(expires == memory.pausedDraft?.expiresAt)
        // The continuous clock may shorten the budget while preparing the draft.
        #expect(expires <= factExpires)
        #expect(factExpires.timeIntervalSince(expires) < 1)
        #expect(!notice.detail.contains("SwiftUI"))
        coordinator.discardPausedDraft(requestID: UUID())
        #expect(memory.heldID == notice.requestID && coordinator.state == .memoryNotice(notice))
        coordinator.discardPausedDraft(requestID: notice.requestID)
        #expect(memory.heldID == nil && coordinator.state == .idle)
        #expect(memory.savedFacts.count == 1 && fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func recoveredEditCannotOutliveItsDocumentFacts() async throws {
        let fixture = ScribeCoordinatorFixture(engine: StubScribeTranscriptionEngine(text: "Cadence, recover my draft."))
        let memory = RecoverableMemorySpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The client is Nila.")
        let coordinator = fixture.coordinator
        coordinator.installPersistentMemoryContext(memory)
        try await coordinator.beginDirectDictation(mode: .savedMemory)
        await coordinator.finishRecording()
        let version = try #require(coordinator.editableDraft)
        #expect(coordinator.authorizeDraftEdit(baseVersionID: version.id))
        memory.savedFacts.removeAll()
        #expect(throws: ScribeContextError.captureCleared) {
            try coordinator.editReviewedDraft("Nila, please send an update.", baseVersionID: version.id)
        }
        #expect(coordinator.draftRevisionSession == nil && coordinator.takeReviewedDraftForCopy() == nil)
        #expect(coordinator.failure == .memoryUnavailable && fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func excludingFactsFromRecoveredDraftNeverReclassifiesPriorSpeech() async throws {
        let fixture = ScribeCoordinatorFixture(provider: CapturingScribeProvider(resultText: "Please share an update."),
            engine: StubScribeTranscriptionEngine(text: "Cadence, recover my draft."))
        let memory = RecoverableMemorySpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The client is Nila.")
        let coordinator = fixture.coordinator
        coordinator.installPersistentMemoryContext(memory)
        try await coordinator.beginDirectDictation(historyPermit: UUID())
        await coordinator.finishRecording()
        let source = try #require(coordinator.sessionFactsReviewSource)
        try #require(await coordinator.regenerateWithoutSessionFacts(id: source.id))
        #expect(coordinator.reviewedResult?.text == "Please share an update.")
        #expect(coordinator.sessionFactsReviewSource == nil)
        #expect(coordinator.literalRecoveryTranscript == nil)
        #expect(coordinator.reviewedHistoryDraft() == nil && coordinator.unpolishedHistoryDraft() == nil)
        #expect(coordinator.takeUnpolishedDraftForCopy() == nil)
        #expect(coordinator.screenContextReviewCandidate == nil)
    }

    @Test
    func useMyWordsWhileDraftingIgnoresLateResultsAndStaleButtons() async throws {
        let provider = SuspendedSelectedRewriteProvider()
        let fixture = ScribeCoordinatorFixture(provider: provider, generationTimeout: .seconds(2))
        let coordinator = fixture.coordinator
        let permit = UUID()
        try await coordinator.beginDirectDictation(historyPermit: permit)
        let first = Task { await coordinator.finishRecording() }
        await provider.waitForRequest()
        let id = try #require(coordinator.literalReviewAttemptID)
        let projected = ScribeNotchPresentation.project(
            state: coordinator.state, literalTranscript: coordinator.literalRecoveryTranscript,
            failureMessage: nil, literalReviewAttemptID: id
        )
        #expect(projected.literalReviewAttemptID == id)
        #expect(!projected.allowsReviewActions)
        coordinator.stopDraftingAndReviewWords(attemptID: id)
        #expect(coordinator.reviewedResult?.text == "Spoken request")
        #expect(coordinator.isTranscriptOnly)
        #expect(coordinator.reviewedHistoryDraft()?.historyPermit == permit)
        #expect(coordinator.activeProviderKind == nil)
        #expect(fixture.context.insertedTexts.isEmpty)
        let original = try #require(coordinator.editableDraft)
        #expect(original.source == .originalTranscript)
        let model = ScribeNotchViewModel()
        model.apply(.project(state: coordinator.state, literalTranscript: original.text,
                             failureMessage: nil, transcriptOnly: true))
        model.updateEditableDraft(original)
        model.beginEditing(original.id)
        #expect(model.editingID == original.id && !model.showsRefinementActions)
        #expect(!model.permitsReviewedInsertion)
        model.onSaveEdit = { id, text in
            do {
                try coordinator.editReviewedDraft(text, baseVersionID: id)
                return true
            } catch { return false }
        }
        let corrected = "Spoken request, revised.\n"
        let saved = model.saveEdit(corrected, id: original.id)
        #expect(saved)
        await provider.complete()
        await first.value
        let edited = try #require(coordinator.editableDraft)
        #expect(coordinator.takeReviewedDraftForCopy() == corrected)
        #expect(coordinator.reviewedHistoryDraft()?.finalText == corrected)
        #expect(coordinator.reviewedHistoryDraft()?.originalText == original.text)
        #expect(coordinator.comparisonOptions?.hasTranscript == true)
        coordinator.undoRefinement()
        #expect(coordinator.reviewedHistoryDraft()?.composedText == nil)
        coordinator.restoreRevision(from: original.id, to: edited.id)
        #expect(coordinator.isTranscriptOnly && !coordinator.canRefineReviewedDraft)
        #expect(coordinator.activeProviderKind == nil && !coordinator.canRetryGeneration)
        #expect(fixture.context.insertedTexts.isEmpty)
        try await coordinator.insertReviewedResult()
        #expect(fixture.context.insertedTexts == [corrected])
        model.resetImmediately()

        try await coordinator.beginDirectDictation()
        let second = Task { await coordinator.finishRecording() }
        await provider.waitForRequest()
        let current = try #require(coordinator.literalReviewAttemptID)
        coordinator.stopDraftingAndReviewWords(attemptID: id)
        #expect(current != id && coordinator.literalReviewAttemptID == current)
        await provider.complete()
        await second.value
        #expect(coordinator.reviewedResult?.text == "Shorter draft.")
    }

    @Test
    func ordinaryComposeFailureStillOffersExplicitLiteralRecovery() async throws {
        let fixture = ScribeCoordinatorFixture(providerResponses: [.failure(.invalidResult)])
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.literalRecoveryTranscript == "Spoken request")
        #expect(fixture.coordinator.takeUnpolishedDraftForCopy() == "Spoken request")
        fixture.coordinator.useLiteralTranscript()
        #expect(fixture.coordinator.reviewedResult?.text == "Spoken request")
        try await fixture.coordinator.insertReviewedResult()
        #expect(fixture.context.insertedTexts == ["Spoken request"])
    }

    @Test(arguments: ["stable", "jump", "rewind"])
    func selectedReplacementChecksProgressAndPreservesUncertainDraft(outcome: String) async throws {
        let reader = SelectedTextRuntimeTestReader()
        await reader.setPendingLocations(outcome == "jump" ? [10] : outcome == "rewind" ? [6, 4, 8] : [5, 6, 8])
        let context = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true),
            reader: reader, permissions: { .init(accessibility: true) })
        let fixture = ScribeCoordinatorFixture(
            recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: context, engine: StubScribeTranscriptionEngine(text: "Make this shorter."))
        fixture.context.simulatedProgress = [3]
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        if outcome == "stable" {
            try await coordinator.insertReviewedResult()
            #expect(fixture.context.insertedTexts == ["Draft"])
            #expect(await reader.rangeReadCount == 3)
        } else {
            await #expect(throws: ScribeContextError.insertionUnconfirmed) {
                try await coordinator.insertReviewedResult()
            }
            #expect(coordinator.insertionOutcomeUncertain)
            #expect(coordinator.takeReviewedDraftForCopy() == "Draft")
            await #expect(throws: ScribeCoordinatorError.insertionAlreadyCompleted) {
                try await coordinator.insertReviewedResult()
            }
            #expect(await reader.rangeReadCount == (outcome == "jump" ? 1 : 2))
        }
        #expect(await reader.readCount == 2)
        #expect(coordinator.reviewedHistoryDraft() == nil)
        await coordinator.cancel()
    }

    @Test
    func partialSelectedReplacementPreservesDraftAndPreventsDuplicatePosting() async throws {
        let reader = SelectedTextRuntimeTestReader()
        await reader.setCaretLocation(6) // Three of five UTF-16 units landed at offset three.
        let context = ComposeSelectedTextContextController(
            preferences: .init(isEnabled: true, textEditAllowed: true),
            reader: reader, permissions: { .init(accessibility: true) })
        let fixture = ScribeCoordinatorFixture(
            recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []),
            selectedTextContext: context, engine: StubScribeTranscriptionEngine(text: "Make this shorter."))
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        await #expect(throws: ScribeContextError.insertionUnconfirmed) {
            try await coordinator.insertReviewedResult()
        }
        #expect(coordinator.insertionOutcomeUncertain)
        #expect(coordinator.takeReviewedDraftForCopy() == "Draft")
        await #expect(throws: ScribeCoordinatorError.insertionAlreadyCompleted) {
            try await coordinator.insertReviewedResult()
        }
        #expect(fixture.context.insertedTexts == ["Draft"])
        #expect(await reader.readCount == 2)
        await coordinator.cancel()
    }

    @Test
    func contextualInsertDoesNotCreateRetainedHistoryBeforeOrAfterInsertion() async throws {
        let reader = SelectedTextRuntimeTestReader()
        let context = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader, permissions: { .init(accessibility: true) })
        let fixture = ScribeCoordinatorFixture(recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []), selectedTextContext: context, engine: StubScribeTranscriptionEngine(text: "Make this shorter."))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.reviewedResult != nil)
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
        fixture.coordinator.onInsertedHistoryDraft = { _, _ in
            Issue.record("A selected-text derivative must stay out of History")
        }
        try await fixture.coordinator.insertReviewedResult()
        #expect(fixture.context.insertedTexts == ["Draft"])
        #expect(fixture.coordinator.completedDelivery == .cursorAdvanced)
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
        #expect(!fixture.coordinator.usesSelectedTextContext)
    }

    @Test
    func contextCancellationClearsCaptureBeforeSuspendedEngineTeardown() async throws {
        let reader = SelectedTextRuntimeTestReader(suspend: true)
        let context = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader, permissions: { .init(accessibility: true) })
        let engine = ControllableScribeEngine(suspendsCancel: true)
        let fixture = ScribeCoordinatorFixture(recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []), selectedTextContext: context, engine: engine)
        try await fixture.coordinator.beginDirectDictation()
        let actionID = try #require(fixture.coordinator.activeRequestID)
        await reader.waitForRead()
        let cancellation = Task { await fixture.coordinator.cancel() }
        await engine.waitForCancel()
        await reader.resume()
        #expect(await context.selectedText(for: actionID) == nil)
        #expect(!fixture.audio.isCapturing)
        await engine.resumeCancel()
        await cancellation.value
    }

    @Test
    func revokedActionsLateAuthorizationDenialCannotMutateNewerDraft() async throws {
        let reader = SelectedTextRuntimeTestReader()
        let context = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader, permissions: { .init(accessibility: true) })
        let authorization = SuspendedDispatchAuthorization(result: false)
        var dispatchCount = 0
        let provider = CapturingScribeProvider(resultText: "Maya, the newer draft is ready.")
        let fixture = ScribeCoordinatorFixture(provider: provider, recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []), selectedTextContext: context, providerDispatchAuthorization: { _ in
            dispatchCount += 1
            return dispatchCount == 1 ? await authorization.authorize() : true
        }, engine: RefinementSequenceEngine(texts: ["Make this shorter.", "Tell Maya the preview is ready."]))
        try await fixture.coordinator.beginDirectDictation()
        let older = Task { await fixture.coordinator.finishRecording() }
        await authorization.waitUntilEntered()
        context.updatePreferences(.init())
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let newerID = try #require(fixture.coordinator.activeRequestID)
        await authorization.resume()
        await older.value
        #expect(fixture.coordinator.reviewedResult?.text == "Maya, the newer draft is ready.")
        #expect(fixture.coordinator.reviewedResult?.requestID == newerID)
        #expect(fixture.coordinator.failure == nil)
        #expect(await provider.requests.count == 1)
        await fixture.coordinator.cancel()
    }
    @Test
    func selectedTextCaptureDoesNotDelayMicrophoneAndUsesOnlyLocalPinnedSource() async throws {
        let reader = SelectedTextRuntimeTestReader(text: "Selected source with extra words.", suspend: true)
        let context = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader, permissions: { .init(accessibility: true) })
        let provider = CapturingScribeProvider(resultText: "Selected source.")
        let fixture = ScribeCoordinatorFixture(provider: provider, recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []), selectedTextContext: context, engine: StubScribeTranscriptionEngine(text: "Make this shorter."))
        try await fixture.coordinator.beginDirectDictation()
        #expect(fixture.audio.isCapturing)
        #expect(fixture.coordinator.state == .listening(requestID: fixture.coordinator.activeRequestID!))
        await reader.waitForRead()
        await reader.resume()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.reviewedResult?.text == "Selected source.")
        #expect(fixture.coordinator.usesSelectedTextContext)
        #expect(fixture.coordinator.selectedTextContextStatus == "Selected text · This Mac")
        #expect(!fixture.coordinator.canRefineReviewedDraft)
        #expect(fixture.coordinator.refinementUnavailableReason != nil)
        #expect(fixture.coordinator.literalTranscript == "Make this shorter.")
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
        #expect(fixture.coordinator.takeReviewedDraftForCopy() == "Selected source.")
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
        let input = try #require(await provider.requests.first?.input)
        #expect(input.userMessage.contains("Selected source with extra words."))
        #expect(!input.systemMessage.contains("Selected source with extra words."))
        #expect(fixture.context.captureCount == 1)
        await fixture.coordinator.cancel()
    }

    @Test
    func approvedCloudSpeechCannotReadOrDispatchMissingSelectedSource() async throws {
        let reader = SelectedTextRuntimeTestReader()
        let context = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader, permissions: { .init(accessibility: true) })
        let provider = CapturingScribeProvider(resultText: "Never dispatch")
        let action = ScribeProviderActionSnapshot(provider: provider, destination: .deepSeek)
        let fixture = ScribeCoordinatorFixture(providerActionResolver: { action }, recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []), selectedTextContext: context, engine: StubScribeTranscriptionEngine(text: "Make this shorter."))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.failure == .missingSource)
        #expect(await reader.readCount == 0)
        #expect(await provider.requests.isEmpty)
        #expect(!fixture.coordinator.usesSelectedTextContext)
        await fixture.coordinator.cancel()
    }

    @Test
    func selectedTextRevocationClearsReviewedDraftAndEveryRevision() async throws {
        let reader = SelectedTextRuntimeTestReader()
        let context = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader, permissions: { .init(accessibility: true) })
        let fixture = ScribeCoordinatorFixture(recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []), selectedTextContext: context, engine: StubScribeTranscriptionEngine(text: "Make this shorter."))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.reviewedResult != nil)
        #expect(fixture.coordinator.draftRevisionSession != nil)
        context.updatePreferences(.init())
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.draftRevisionSession == nil)
        #expect(fixture.coordinator.literalTranscript == nil)
        #expect(fixture.coordinator.takeReviewedDraftForCopy() == nil)
        #expect(fixture.coordinator.reviewedHistoryDraft() == nil)
        #expect(!fixture.coordinator.canRetryGeneration)
        #expect(!fixture.coordinator.usesSelectedTextContext)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func selectedTextRevocationSuppressesUncooperativeLateGeneration() async throws {
        let reader = SelectedTextRuntimeTestReader()
        let context = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader, permissions: { .init(accessibility: true) })
        let provider = CrossActionLateCompletionProvider()
        let fixture = ScribeCoordinatorFixture(provider: provider, recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []), selectedTextContext: context, engine: StubScribeTranscriptionEngine(text: "Make this shorter."))
        try await fixture.coordinator.beginDirectDictation()
        let finish = Task { await fixture.coordinator.finishRecording() }
        await provider.waitForFirstRequest()
        context.updatePreferences(.init())
        await provider.completeFirstRequest()
        await finish.value
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.draftRevisionSession == nil)
        #expect(!fixture.coordinator.usesSelectedTextContext)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func editedSelectionBlocksReplacementButKeepsExplicitCopyRecovery() async throws {
        let reader = SelectedTextRuntimeTestReader()
        let context = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader, permissions: { .init(accessibility: true) })
        let fixture = ScribeCoordinatorFixture(recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []), selectedTextContext: context, engine: StubScribeTranscriptionEngine(text: "Make this shorter."))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        await reader.setText("New user typing")
        await #expect(throws: ScribeContextError.selectionChanged) { try await fixture.coordinator.insertReviewedResult() }
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(fixture.coordinator.reviewedResult?.text == "Draft")
        #expect(fixture.coordinator.takeReviewedDraftForCopy() == "Draft")
        #expect(fixture.context.captureCount == 1)
        await fixture.coordinator.cancel()
    }

    @Test
    func selectedSourceDoesNotAuthorizeRemovalOfItsOwnLiteral() async throws {
        let reader = SelectedTextRuntimeTestReader(text: "Remove --verbose from the command in the example.")
        let context = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader, permissions: { .init(accessibility: true) })
        let fixture = ScribeCoordinatorFixture(providerResponses: [.success("Remove the flag from the example.")], recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []), selectedTextContext: context, engine: StubScribeTranscriptionEngine(text: "Make this shorter."))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.failure == .provider(.invalidResult))
        await fixture.coordinator.cancel()
    }

    @Test
    func selectedSourceCanQuoteInternalMarkerWithoutFalseLeakRejection() async throws {
        let source = "Investigate why Spoken writing request: appears in the output."
        let reader = SelectedTextRuntimeTestReader(text: source)
        let context = ComposeSelectedTextContextController(preferences: .init(isEnabled: true, textEditAllowed: true), reader: reader, permissions: { .init(accessibility: true) })
        let fixture = ScribeCoordinatorFixture(providerResponses: [.success(source)], recognitionSignature: .init(role: "AXTextArea", subrole: nil, identifierAncestry: []), selectedTextContext: context, engine: StubScribeTranscriptionEngine(text: "Make this shorter."))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.reviewedResult?.text == source)
        await fixture.coordinator.cancel()
    }

    @Test(arguments: [ScribeProviderError.inputTooLarge, .unsupportedLanguage, .requestDeclined])
    func providerInputProblemsDoNotOfferOrPerformUnchangedRetry(_ error: ScribeProviderError) async throws {
        let fixture = ScribeCoordinatorFixture(providerResponses: [.failure(error), .success("Should not retry")])
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(!fixture.coordinator.canRetryGeneration)
        await fixture.coordinator.retryGeneration()
        #expect(fixture.coordinator.failure == .provider(error))
        #expect(fixture.coordinator.reviewedResult == nil)
        await fixture.coordinator.cancel()
    }
    @Test
    func missingOrMismatchedPriorFiguresNeverReachTheProviderOrAlterHistory() async throws {
        let first = "The cap is $100 per week."
        let second = "The cap is $300 per month."
        let provider = RefinementSequenceProvider(outputs: [first, second, "Unexpected draft."])
        let engine = RefinementSequenceEngine(texts: [
            "Draft a budget note.", "Restore the figures from the previous draft.",
            "Change the cap to $300 per month.", "Use numbers from the previous version.",
            "Keep the exact numbers from the other version."
        ])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: engine)
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        for step in 1...4 {
            let before = try #require(coordinator.draftRevisionSession)
            try await coordinator.beginRefinement()
            await coordinator.finishRecording()
            if step == 2 {
                #expect(coordinator.reviewedResult?.text == second)
            } else {
                #expect(coordinator.failure == .figuresUnavailable)
                #expect(coordinator.draftRevisionSession == before)
                #expect(coordinator.takeReviewedDraftForCopy() == before.currentVersion.text)
                #expect(coordinator.comparison == nil)
            }
        }
        #expect(await provider.requests.count == 2)
        #expect(fixture.context.insertedTexts.isEmpty)
        await coordinator.cancel()
    }

    @Test
    func numberedFiguresSurviveBranchingWithoutReusingDiscardedDrafts() async throws {
        let provider = RefinementSequenceProvider(outputs: ["Hi Jo. The cap is $500. Thanks."])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: RefinementSequenceEngine(texts: [
            "Draft the terms for Jo.", "Restore the figures from draft two.",
            "Keep the exact numbers from version one, use the shorter opening, and show me what changed."
        ]))
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        func edit(_ text: String) throws {
            let base = try #require(coordinator.editableDraft?.id)
            try coordinator.editReviewedDraft(text, baseVersionID: base)
        }
        try edit("Hi Jo. The cap is $800. Thanks.")
        coordinator.undoRefinement()
        try edit("Hi Jo. The cap is $900. Thanks.")
        let current = "Hello Jo, here is the update. The cap is $950. Please reply."
        try edit(current)
        let branch = try #require(coordinator.draftRevisionSession)
        #expect(branch.versions.map { $0.ordinal + 1 } == [1, 3, 4])
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        #expect(coordinator.failure == .figuresUnavailable)
        #expect(coordinator.draftRevisionSession == branch)
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        let merged = "Hi Jo, here is the update. The cap is $500. Please reply."
        #expect(coordinator.reviewedResult?.text == merged)
        #expect(coordinator.comparison?.previous.map(\.text).joined() == current)
        #expect(coordinator.comparison?.current.map(\.text).joined() == merged)
        coordinator.undoRefinement()
        #expect(coordinator.reviewedResult?.text == current)
        #expect(await provider.requests.count == 1)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func restorePreviousFiguresKeepsShorterOpeningAndCurrentClosingLocally() async throws {
        let original = "Hello Maya, here is the latest update. The cap is $1,250.50 per month. We need 12 seats. Thanks."
        let revised = "Hi Maya. The cap is $900 per month. We need 8 seats. Please reply."
        let merged = "Hi Maya. The cap is $1,250.50 per month. We need 12 seats. Please reply."
        let provider = RefinementSequenceProvider(outputs: [original, revised, "Unexpected provider response."])
        let engine = RefinementSequenceEngine(texts: [
            "Draft an update for Maya.", "Change the cap to $900 and seats to 8. Use a shorter greeting and ask for a reply.",
            "Keep the exact numbers from the last version, use the shorter opening, and show me what changed."
        ])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: engine)
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        for _ in 0..<2 {
            try await coordinator.beginRefinement()
            await coordinator.finishRecording()
        }
        #expect(await provider.requests.count == 2)
        #expect(coordinator.reviewedResult?.text == merged)
        #expect(coordinator.comparison?.previous.map(\.text).joined() == revised)
        #expect(coordinator.comparison?.current.map(\.text).joined() == merged)
        #expect(coordinator.draftRevisionSession?.versions.count == 3)
        #expect(coordinator.takeReviewedDraftForCopy() == merged)
        coordinator.undoRefinement()
        #expect(coordinator.reviewedResult?.text == revised)
        #expect(coordinator.comparison == nil)
        #expect(fixture.context.insertedTexts.isEmpty)
        await coordinator.cancel()
    }

    @Test
    func spokenValueChangeIsLocalUndoableAndScopedToCurrentDraft() async throws {
        let base = "Neela, we might meet Thursday. The cap is $500, with a $500 deposit."
        let edited = "Neela, we might meet Friday. The cap is $500, with a $500 deposit."
        let provider = RefinementSequenceProvider(outputs: [base, "Unexpected rewrite."])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: RefinementSequenceEngine(texts: [
            "Draft a short update.", "Change $500 to $650.", "Change Thursday to Friday.",
            "Change Thursday to Saturday.", "Undo."
        ]))
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let first = try #require(coordinator.draftRevisionSession)
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        #expect(coordinator.failure == .correctionUnavailable)
        #expect(coordinator.draftRevisionSession == first)
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        #expect(coordinator.reviewedResult?.text == edited)
        #expect(coordinator.comparison?.previous.map(\.text).joined() == base)
        #expect(coordinator.comparison?.current.map(\.text).joined() == edited)
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        #expect(coordinator.failure == .correctionUnavailable)
        #expect(coordinator.reviewedResult?.text == edited)
        #expect(coordinator.draftRevisionSession?.versions.count == 2)
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        #expect(coordinator.reviewedResult?.text == base)
        #expect(await provider.requests.count == 1)
        #expect(fixture.context.insertedTexts.isEmpty)
        await coordinator.cancel()
    }

    @Test
    func pausedHistoryCannotBeReauthorizedByTogglingDuringCompose() async throws {
        var retention = TranscriptHistoryRetention(enabled: true)
        let fixture = ScribeCoordinatorFixture(
            provider: RefinementSequenceProvider(outputs: ["The cap is $500."]),
            engine: RefinementSequenceEngine(texts: ["Tell them the cap is $500.", "Change $500 to $650."])
        )
        let coordinator = fixture.coordinator
        let originalPermit = try #require(retention.permit)
        try await coordinator.beginDirectDictation(historyPermit: originalPermit)
        await coordinator.finishRecording()
        retention.setEnabled(false)
        let whilePaused = retention.permit
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        retention.setEnabled(true)
        let draft = try #require(coordinator.reviewedHistoryDraft())
        #expect(draft.historyPermit == originalPermit)
        #expect(draft.finalText == "The cap is $650.")
        let now = ContinuousClock.now
        let save = retention.route(draft.finalText, permit: draft.historyPermit, now: now)
        #expect(!save)
        let temporary = try #require(retention.temporary)
        #expect(retention.words(for: temporary.id, now: now) == draft.finalText)
        #expect(retention.words(for: temporary.id, now: now + .seconds(120)) == nil)
        let savePaused = retention.route("Private dictation", permit: whilePaused, now: now)
        #expect(!savePaused)
        let newer = try #require(retention.temporary)
        retention.forget(temporary.id)
        #expect(retention.words(for: newer.id, now: now) == "Private dictation")
        retention.forget(newer.id)
        #expect(retention.temporary == nil && !retention.usesArchive)
        let current = retention.permit
        let saveNext = retention.route("Next recording", permit: current, now: now)
        #expect(saveNext && retention.usesArchive)
        await coordinator.cancel()
    }

    @Test
    func spokenComparisonNeverDispatchesOrCreatesAnotherVersion() async throws {
        let provider = RefinementSequenceProvider(outputs: ["The cap is $500.", "Wrong draft."])
        let engine = RefinementSequenceEngine(texts: [
            "Tell them the cap is $500.", "Change $500 to $650.", "Show me what changed."
        ])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: engine)
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let first = try #require(coordinator.comparisonOptions)
        #expect(first.hasTranscript && !first.hasPrevious)
        coordinator.toggleComparison(versionID: first.versionID, source: .transcript)
        #expect(coordinator.comparison?.previous.map(\.text).joined() == "Tell them the cap is $500.")
        #expect(coordinator.takeReviewedDraftForCopy() == "The cap is $500.")
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        let accepted = try #require(coordinator.draftRevisionSession)
        #expect(accepted.currentVersion.text == "The cap is $650.")
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        #expect(await provider.requests.count == 1)
        #expect(coordinator.draftRevisionSession == accepted)
        #expect(coordinator.takeReviewedDraftForCopy() == "The cap is $650.")
        #expect(fixture.context.insertedTexts.isEmpty)
        let view = try #require(coordinator.comparison)
        #expect(view.previous.filter(\.changed).map(\.text) == ["500"])
        #expect(view.current.filter(\.changed).map(\.text) == ["650"])
        coordinator.toggleComparison(versionID: accepted.currentVersion.id)
        #expect(coordinator.comparison == nil)
        coordinator.toggleComparison(versionID: accepted.versions[0].id)
        #expect(coordinator.comparison == nil)
        coordinator.toggleComparison(versionID: accepted.currentVersion.id)
        #expect(coordinator.comparison == view)
        coordinator.toggleComparison(versionID: first.versionID, source: .transcript)
        #expect(coordinator.comparison == view)
        coordinator.toggleComparison(versionID: accepted.currentVersion.id, source: .transcript)
        #expect(coordinator.comparison?.previous.map(\.text).joined() == "Tell them the cap is $500.")
        #expect(coordinator.takeReviewedDraftForCopy() == "The cap is $650.")
        #expect(await provider.requests.count == 1)
        try await coordinator.insertReviewedResult()
        #expect(fixture.context.insertedTexts == ["The cap is $650."])
        #expect(coordinator.comparison == nil)
        #expect(coordinator.comparisonOptions?.versionID == nil)
    }

    @Test
    func comparisonRequiresAPreviousAcceptedVersionAndClearsOnUndoAndCancel() async throws {
        let provider = RefinementSequenceProvider(outputs: ["First.", "Second.", "Third."])
        let engine = RefinementSequenceEngine(texts: [
            "Draft a message.", "Show changes.", "Use the second wording.",
            "Compare with the other version.", "Use the third wording."
        ])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: engine)
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        for step in 1...4 {
            try await coordinator.beginRefinement()
            await coordinator.finishRecording()
            if step == 1 || step == 3 {
                #expect(coordinator.failure == .comparisonUnavailable)
                #expect(coordinator.comparison == nil)
                #expect(coordinator.canRefineReviewedDraft)
            }
        }
        #expect(await provider.requests.count == 3)
        let third = try #require(coordinator.comparisonOptions?.versionID)
        coordinator.toggleComparison(versionID: third)
        #expect(coordinator.comparison?.previous.map(\.text).joined() == "Second.")
        coordinator.undoRefinement()
        #expect(coordinator.comparison == nil)
        coordinator.toggleComparison(versionID: third)
        #expect(coordinator.comparison == nil)
        let second = try #require(coordinator.comparisonOptions?.versionID)
        coordinator.toggleComparison(versionID: second)
        #expect(coordinator.comparison?.previous.map(\.text).joined() == "First.")
        #expect(coordinator.comparison?.current.map(\.text).joined() == "Second.")
        await coordinator.cancel()
        #expect(coordinator.comparison == nil)
        #expect(coordinator.comparisonOptions?.versionID == nil)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func compareOlderDraftRestoresOnePassageWithoutDispatchOrLosingNewEdits() async throws {
        let provider = RefinementSequenceProvider(outputs: ["Hi Maya, the budget is $42.50 for Friday."])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: RefinementSequenceEngine(texts: [
            "Write a budget update.", "Compare with the first draft.", "Compare with draft 9."
        ]))
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let first = try #require(coordinator.editableDraft)
        try coordinator.editReviewedDraft("Hi Maya, the budget is $76.25 for Friday.", baseVersionID: first.id)
        let second = try #require(coordinator.editableDraft)
        let latest = "Hello Maya, the budget is $76.25 for Monday."
        try coordinator.editReviewedDraft(latest, baseVersionID: second.id)
        let third = try #require(coordinator.editableDraft)
        let options = try #require(coordinator.comparisonOptions)
        #expect(options.olderDrafts.map(\.id) == [first.id])
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        let comparison = try #require(coordinator.comparison)
        #expect(comparison.source == .revision(first.id))
        let amount = try #require(comparison.changes.first { $0.earlier == "42.50" })
        let proposal = try #require(comparison.restoring([amount.id]))
        #expect(proposal == "Hello Maya, the budget is $42.50 for Monday.")
        #expect(coordinator.takeReviewedDraftForCopy() == latest)
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        #expect(coordinator.failure == .comparisonUnavailable && coordinator.comparison == nil)
        #expect(await provider.requests.count == 1)
        try coordinator.editReviewedDraft(proposal, baseVersionID: third.id)
        coordinator.undoRefinement()
        #expect(coordinator.reviewedResult?.text == latest)
        coordinator.undoRefinement()
        coordinator.toggleComparison(versionID: second.id, source: .revision(third.id))
        #expect(coordinator.comparison == nil && fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func cloudDraftReviewsEarlierNumbersLocallyAcrossReorderedSentences() async throws {
        let first = "Hi Jo. Seats: 12. Price: $1,250.50. Thanks."
        let current = "Hi Jo. Price: $900. Seats: 8. Please reply."
        let merged = "Hi Jo. Price: $1,250.50. Seats: 12. Please reply."
        let provider = RefinementSequenceProvider(outputs: [first])
        let action = ScribeProviderActionSnapshot(provider: provider, destination: .openAIDirect)
        let fixture = ScribeCoordinatorFixture(providerActionResolver: { action })
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let initial = try #require(coordinator.editableDraft)
        try coordinator.editReviewedDraft(current, baseVersionID: initial.id)
        let edited = try #require(coordinator.editableDraft)
        #expect(!coordinator.canRefineReviewedDraft)
        coordinator.toggleComparison(versionID: edited.id)
        let comparison = try #require(coordinator.comparison)
        let model = ScribeNotchViewModel()
        model.setReducedMotion(true)
        model.onBeginEdit = { coordinator.authorizeDraftEdit(baseVersionID: $0) }
        model.onSaveEdit = { id, text in
            do { try coordinator.editReviewedDraft(text, baseVersionID: id); return true }
            catch { return false }
        }
        model.updateEditableDraft(edited)
        model.apply(.project(state: coordinator.state, literalTranscript: coordinator.literalTranscript, failureMessage: nil))
        model.updateComparison(options: coordinator.comparisonOptions, comparison: comparison)
        let price = try #require(comparison.figureChoices.first { $0.current == "Price: $900." })
        #expect(comparison.figureChoices.count == 2)
        #expect(comparison.restoringFigures(selection: []) == nil)
        #expect(comparison.restoringFigures(selection: [price.id, 999]) == nil)
        model.reviewFigures(from: comparison, selection: [price.id])
        #expect(model.proposedEdit == "Hi Jo. Price: $1,250.50. Seats: 8. Please reply.")
        #expect(coordinator.reviewedResult?.text == current)
        model.endEditing(edited.id)
        model.reviewFigures(from: comparison)
        let proposal = try #require(model.proposedEdit)
        #expect(proposal == merged && !model.permitsReviewedInsertion)
        #expect(coordinator.reviewedResult?.text == current)
        #expect(model.saveEdit(proposal, id: edited.id))
        #expect(coordinator.reviewedResult?.text == merged)
        coordinator.undoRefinement()
        #expect(coordinator.reviewedResult?.text == current)
        coordinator.toggleComparison(versionID: edited.id, source: .transcript)
        let transcript = try #require(coordinator.comparison)
        #expect(!transcript.canRestoreFigures)
        model.updateComparison(options: coordinator.comparisonOptions, comparison: transcript)
        model.reviewFigures(from: comparison)
        #expect(model.editingID == nil && model.proposedEdit == nil)
        #expect(await provider.requests.count == 1)
        #expect(fixture.context.insertedTexts.isEmpty)
        model.resetImmediately()
    }

    @Test
    func restoreSelectedChangesPreviewsOnlyTheRequestedAmount() async throws {
        let first = "Hi Maya, the budget is $42.50 for Friday."
        let current = "Hello Maya, the budget is $76.25 for Monday."
        let provider = RefinementSequenceProvider(outputs: [first])
        let fixture = ScribeCoordinatorFixture(provider: provider,
            engine: RefinementSequenceEngine(texts: ["Write a budget update."]))
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let initial = try #require(coordinator.editableDraft)
        try coordinator.editReviewedDraft(current, baseVersionID: initial.id)
        let edited = try #require(coordinator.editableDraft)
        coordinator.toggleComparison(versionID: edited.id)
        let comparison = try #require(coordinator.comparison)
        let amount = try #require(comparison.changes.first { $0.earlier == "42.50" })
        let model = ScribeNotchViewModel()
        model.setReducedMotion(true)
        model.updateEditableDraft(edited)
        model.apply(.project(state: coordinator.state, literalTranscript: coordinator.literalTranscript, failureMessage: nil))
        model.updateComparison(options: coordinator.comparisonOptions, comparison: comparison)
        model.reviewChanges([amount.id], from: comparison)
        let proposed = try #require(model.proposedEdit)
        #expect(proposed == "Hello Maya, the budget is $42.50 for Monday.")
        #expect(!model.permitsReviewedInsertion)
        #expect(coordinator.reviewedResult?.text == current)
        model.endEditing(edited.id)
        #expect(model.proposedEdit == nil)
        coordinator.toggleComparison(versionID: edited.id, source: .transcript)
        model.updateComparison(options: coordinator.comparisonOptions, comparison: coordinator.comparison)
        model.reviewChanges([amount.id], from: comparison)
        #expect(model.editingID == nil)
        try coordinator.editReviewedDraft(proposed, baseVersionID: edited.id)
        #expect(coordinator.reviewedResult?.text == proposed)
        coordinator.undoRefinement()
        #expect(coordinator.reviewedResult?.text == current)
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(await provider.requests.count == 1)
        model.resetImmediately()
    }

    @Test
    func longDraftRestoresDistantChangesWithoutReplacingRepeatedText() throws {
        let origin = ScribeDraftRevisionOrigin(actionID: UUID(), captureID: UUID(),
            target: .init(processIdentifier: 42, bundleIdentifier: "test"), providerActionIdentity: nil)
        let passage = String(repeating: "Keep the $42.50 estimate for Friday.\n", count: 120)
        let before = "Hi Maya,\n" + passage + "Budget $42.50.\n" + passage + "Thanks,\nAlex"
        let after = "Hello Maya,\n" + passage + "Budget $76.25.\n" + passage + "Alex"
        let store = ScribeDraftRevisionStore()
        let first = store.start(origin: origin, originalSpokenRequest: before, initialDraft: before)
        let revised = try store.edit(after, in: first, baseVersionID: first.currentVersion.id)
        let start = ContinuousClock.now
        let projection = ScribeDraftComparison(session: revised, versionID: revised.currentVersion.id)
        let elapsed = start.duration(to: .now)
        print("Synthetic comparison bytes=\(after.utf8.count) elapsed=\(elapsed)")
        let view = try #require(projection)
        #expect(view.highlightsChanges)
        let amount = try #require(view.changes.first { $0.earlier == "42.50" })
        #expect(view.restoring([amount.id]) == after.replacingOccurrences(of: "$76.25", with: "$42.50"))
        let restored = try #require(view.restoring(Set(view.changes.indices)))
        #expect(restored.utf8.elementsEqual(before.utf8))
        let unrelated = String(repeating: "A different passage with new content.\n", count: 240)
        let replaced = try store.edit(unrelated, in: revised, baseVersionID: revised.currentVersion.id)
        let fallback = try #require(ScribeDraftComparison(session: replaced, versionID: replaced.currentVersion.id))
        #expect(!fallback.highlightsChanges && fallback.changes.isEmpty)
        #expect(fallback.current.map(\.text).joined() == unrelated)
    }

    @Test
    func comparisonPreservesGraphemesBytesAndLongDrafts() throws {
        let origin = ScribeDraftRevisionOrigin(actionID: UUID(), captureID: UUID(),
            target: .init(processIdentifier: 42, bundleIdentifier: "test"), providerActionIdentity: nil)
        for (before, after, detailed) in [
            ("Cafe\u{301} 🧑🏽‍💻, 5.\nNext", "Café 🧑🏽‍💻, 8.\nNext", true),
            ("去北京。", "去上海。", true),
            ("a  b", "a b", true),
            (String(repeating: "word ", count: 500), "Short.", false),
            (String(repeating: "x", count: 9000), "Y", false)
        ] {
            let store = ScribeDraftRevisionStore()
            let initial = store.start(origin: origin, originalSpokenRequest: "Test", initialDraft: before)
            #expect(ScribeDraftComparison(session: initial, versionID: initial.currentVersion.id) == nil)
            let token = try store.beginRevision(sessionID: initial.id, origin: origin,
                baseVersionID: initial.currentVersion.id, revisionUtterance: "Edit")
            let revised = try store.completeRevision(token, refinedDraft: after)
            let view = try #require(ScribeDraftComparison(session: revised, versionID: revised.currentVersion.id))
            #expect(view.highlightsChanges == detailed)
            #expect(view.previous.map(\.text).joined().utf8.elementsEqual(before.utf8))
            #expect(view.current.map(\.text).joined().utf8.elementsEqual(after.utf8))
            if detailed {
                #expect(!view.previous.filter(\.changed).isEmpty)
                let restored = try #require(view.restoring(Set(view.changes.indices)))
                #expect(restored.utf8.elementsEqual(before.utf8))
            } else {
                #expect(view.changes.isEmpty)
            }
        }
        #expect(ScribeDraftRefinementPolicy.comparisonCommand("Tell Alex to show changes.") == nil)
        #expect(ScribeDraftRefinementPolicy.comparisonCommand("Write the words what changed.") == nil)
        #expect(ScribeDraftRefinementPolicy.comparisonCommand("What changed?") == .previous)
    }

    @Test
    func unsafeStyleEditLeavesCurrentVersionAvailableForCorrectionAndUndo() async throws {
        let base = "Maya, the pilot budget is at most $500 per month."
        let unsafe = "Maya, the pilot budget is at least $500 per month."
        let correction = "Maya, the pilot budget is at most $650 per month."
        let provider = RefinementSequenceProvider(outputs: [base, unsafe, correction])
        let engine = RefinementSequenceEngine(texts: [
            "Tell Maya the pilot budget is at most $500 per month.",
            "Shorter.", "Change $500 to $650."
        ])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: engine)
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let original = try #require(coordinator.draftRevisionSession)
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        #expect(coordinator.failure == .refinementFactsChanged)
        #expect(coordinator.draftRevisionSession == original)
        #expect(coordinator.takeReviewedDraftForCopy() == base)
        #expect(coordinator.canRefineReviewedDraft)
        #expect(!coordinator.canUndoRefinement)
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        #expect(coordinator.reviewedResult?.text == correction)
        #expect(coordinator.draftRevisionSession?.versions.count == 2)
        let requests = await provider.requests
        #expect(requests.last?.input.userMessage.contains(base) == true)
        #expect(requests.last?.input.userMessage.contains(unsafe) == false)
        coordinator.undoRefinement()
        #expect(coordinator.takeReviewedDraftForCopy() == base)
        #expect(fixture.context.insertedTexts.isEmpty)
        await coordinator.cancel()
    }

    @Test
    func draftLifecycleRejectsAmbiguousNavigationAndFreezesTheAttemptedRevision() async throws {
        let speech = "Tell Maya the preview is ready."
        let formatted = "Maya, the preview is ready."
        let edited = "  Maya, the café preview is ready.\n"
        let warmer = "Hi Maya, the café preview is ready."
        let provider = RefinementSequenceProvider(outputs: [formatted, warmer], timeoutOnAttempt: 2)
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: RefinementSequenceEngine(texts: [
            speech, "Make that warmer.", "Compare with draft one or two.", "Undo that change and redo it."
        ]))
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let first = try #require(coordinator.editableDraft)
        let initialCopy = try #require(coordinator.prepareReviewedCopy())
        #expect(first.text == formatted && coordinator.literalTranscript == speech)
        try coordinator.editReviewedDraft(edited, baseVersionID: first.id)
        let manual = try #require(coordinator.editableDraft)
        #expect(manual.text.utf8.elementsEqual(edited.utf8))
        #expect(!coordinator.stillOwnsCopy(initialCopy))
        #expect(throws: ScribeDraftRevisionError.staleCompletion) {
            try coordinator.editReviewedDraft("Stale edit", baseVersionID: first.id)
        }

        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        try #require(coordinator.failure == .provider(.timedOut))
        let retry = try #require(coordinator.refinementRetryID)
        #expect(!coordinator.canRetryGeneration && coordinator.editableDraft?.id == manual.id)
        await coordinator.retryRefinement(id: retry)
        let revised = try #require(coordinator.editableDraft)
        try #require(revised.text == warmer)
        let attempts = await provider.requests
        try #require(attempts.count == 3)
        #expect(attempts[1].input == attempts[2].input && attempts[1].id != attempts[2].id)
        #expect(fixture.audio.startCount == 2 && fixture.context.captureCount == 1)
        coordinator.restoreRevision(from: revised.id, to: manual.id)
        #expect(coordinator.editableDraft?.text.utf8.elementsEqual(edited.utf8) == true)
        coordinator.restoreRevision(from: manual.id, to: first.id)
        #expect(coordinator.editableDraft?.text == formatted)
        #expect(!coordinator.stillOwnsCopy(initialCopy))
        coordinator.restoreRevision(from: first.id, to: manual.id)
        coordinator.restoreRevision(from: manual.id, to: revised.id)
        let snapshot = try #require(coordinator.draftRevisionSession)
        for expected: ScribeSessionFailure in [.comparisonUnavailable, .revisionUnavailable] {
            try await coordinator.beginRefinement()
            await coordinator.finishRecording()
            #expect(coordinator.failure == expected)
            #expect(coordinator.draftRevisionSession == snapshot && coordinator.refinementRetryID == nil)
        }
        await coordinator.retryRefinement(id: retry)
        #expect(await provider.requests.count == 3)
        #expect(fixture.audio.startCount == 4 && fixture.context.captureCount == 1)
        #expect(coordinator.reviewedHistoryDraft()?.originalText == speech)
        #expect(coordinator.reviewedHistoryDraft()?.finalText == warmer)
        #expect(fixture.context.insertedTexts.isEmpty)
        fixture.context.insertionError = GuardedTextInsertionError.stoppedBetweenBatches(postedUTF16: 9)
        await #expect(throws: ScribeContextError.insertionUnconfirmed) { try await coordinator.insertReviewedResult() }
        let recovery = try #require(coordinator.unsentRecovery)
        #expect(coordinator.unsentTextForCopy(id: recovery.id) == String(warmer.dropFirst(9)))
        #expect(coordinator.revisionNavigation == nil && coordinator.editableDraft == nil)
        coordinator.restoreRevision(from: revised.id, to: manual.id)
        #expect(coordinator.draftRevisionSession == snapshot)
        await #expect(throws: ScribeCoordinatorError.insertionAlreadyCompleted) {
            try await coordinator.insertUnpolishedResult()
        }
        #expect(coordinator.takeReviewedDraftForCopy() == warmer)
        #expect(fixture.arbiter.activeKind == nil)
        await coordinator.cancel()
        #expect(coordinator.unsentTextForCopy(id: recovery.id) == nil)
    }

    @Test
    func inlineCorrectionIsLocalVersionedAndNeverInsertsDuringEditing() async throws {
        let provider = RefinementSequenceProvider(outputs: ["Maya, the preview is ready."])
        let engine = RefinementSequenceEngine(texts: ["Tell Maya the preview is ready."])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: engine)
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let initial = try #require(coordinator.editableDraft)
        #expect(coordinator.reviewLabel == .polished)
        let model = ScribeNotchViewModel()
        model.setReducedMotion(true)
        model.updateEditableDraft(initial)
        model.apply(.project(state: coordinator.state, literalTranscript: coordinator.literalTranscript, failureMessage: nil))
        model.onSaveEdit = { id, text in
            do {
                try coordinator.editReviewedDraft(text, baseVersionID: id)
                return true
            } catch { return false }
        }
        model.beginEditing(initial.id)
        #expect(!model.permitsReviewedInsertion)
        #expect(ScribeReviewKeyboardPolicy.commands(for: model.presentation.content,
                                                   isInspectingSource: model.isInspectingContext).isEmpty)
        let corrected = "  Maya, the revised preview is ready.\n"
        let saved = model.saveEdit(corrected, id: initial.id)
        #expect(saved && model.editingID == nil)
        let edited = try #require(coordinator.editableDraft)
        #expect(edited.source == .manualEdit && edited.revisionInstruction == nil)
        #expect(coordinator.reviewLabel == .edited)
        #expect(coordinator.reviewedHistoryDraft()?.originalText == "Tell Maya the preview is ready.")
        let history = try #require(coordinator.reviewedHistoryDraft())
        #expect(TranscriptHistoryPolicy.historyItem(for: history, existing: [])?.text == corrected)
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(throws: ScribeDraftRevisionError.staleCompletion) {
            try coordinator.editReviewedDraft("Stale", baseVersionID: initial.id)
        }
        coordinator.toggleComparison(versionID: edited.id)
        #expect(coordinator.comparison?.previous.map(\.text).joined() == initial.text)
        coordinator.undoRefinement()
        #expect(coordinator.takeReviewedDraftForCopy() == initial.text)
        coordinator.restoreRevision(from: initial.id, to: edited.id)
        #expect(coordinator.takeReviewedDraftForCopy() == corrected)
        try await coordinator.insertReviewedResult()
        #expect(fixture.context.insertedTexts == [corrected])
        #expect(await provider.requests.count == 1)
        model.resetImmediately()
    }

    @Test
    func voiceRefinementUsesPinnedVersionAndKeepsOriginalSpeechInHistory() async throws {
        let provider = RefinementSequenceProvider(outputs: ["Maya, the preview is ready.", "Hi Maya, the preview is ready whenever you have a moment."])
        let engine = RefinementSequenceEngine(texts: ["Tell Maya the preview is ready.", "Make that warmer."])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: engine)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let initial = try #require(fixture.coordinator.draftRevisionSession)
        try await fixture.coordinator.beginRefinement()
        #expect(fixture.coordinator.isRefining)
        #expect(fixture.arbiter.activeKind == .scribe)
        await fixture.coordinator.finishRecording()
        let revised = try #require(fixture.coordinator.draftRevisionSession)
        #expect(revised.origin == initial.origin)
        #expect(revised.versions.count == 2)
        #expect(revised.currentVersion.revisionInstruction?.utterance == "Make that warmer.")
        #expect(fixture.context.captureCount == 1)
        #expect(fixture.context.clearedCaptureIDs.isEmpty)
        #expect(fixture.coordinator.literalTranscript == "Tell Maya the preview is ready.")
        #expect(fixture.coordinator.reviewedHistoryDraft()?.originalText == "Tell Maya the preview is ready.")
        #expect(fixture.coordinator.reviewedHistoryDraft()?.requestID == initial.origin.actionID)
        #expect(!fixture.coordinator.isRefining)
        #expect(fixture.arbiter.activeKind == nil)
        let requests = await provider.requests
        #expect(requests.count == 2)
        #expect(requests[1].id != requests[0].id)
        #expect(requests[1].input.userMessage.contains("Message to edit:\nMaya, the preview is ready."))
        #expect(!requests[1].input.userMessage.contains(initial.origin.captureID.uuidString))
        #expect(!requests[1].input.systemMessage.contains("no screen, selected text, conversation history, or previous draft"))
        try await fixture.coordinator.insertReviewedResult()
        #expect(fixture.context.insertedTexts == ["Hi Maya, the preview is ready whenever you have a moment."])
        #expect(fixture.coordinator.draftRevisionSession == nil)
    }

    @Test
    func buttonAndSpokenUndoRestoreExactVersionsWithoutGeneration() async throws {
        let first = "Maya, café e\u{301}.\nKeep the spacing."
        let provider = RefinementSequenceProvider(outputs: [first, "Maya, the draft is ready.", "Hello Maya, the draft is ready."])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: RefinementSequenceEngine(texts: ["Tell Maya the draft is ready.", "Make that shorter.", "Make it warmer.", "Undo that change.", "Redo that change.", "Redo."]))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        try await fixture.coordinator.beginRefinement()
        await fixture.coordinator.finishRecording()
        fixture.coordinator.undoRefinement()
        #expect(Array(fixture.coordinator.reviewedResult!.text.utf8) == Array(first.utf8))
        let abandoned = try #require(fixture.coordinator.revisionNavigation)
        let abandonedNext = try #require(abandoned.next)
        #expect(await provider.requests.count == 2)
        try await fixture.coordinator.beginRefinement()
        await fixture.coordinator.finishRecording()
        try await fixture.coordinator.beginRefinement()
        await fixture.coordinator.finishRecording()
        #expect(Array(fixture.coordinator.reviewedResult!.text.utf8) == Array(first.utf8))
        #expect(!fixture.coordinator.canUndoRefinement)
        #expect(fixture.coordinator.revisionNavigation?.next != abandonedNext)
        fixture.coordinator.restoreRevision(from: abandoned.current, to: abandonedNext)
        #expect(fixture.coordinator.reviewedResult?.text == first)
        try await fixture.coordinator.beginRefinement()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.reviewedResult?.text == "Hello Maya, the draft is ready.")
        try await fixture.coordinator.beginRefinement()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.failure == .revisionUnavailable)
        #expect(fixture.coordinator.reviewedResult?.text == "Hello Maya, the draft is ready.")
        #expect(await provider.requests.count == 3)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func unchangedRefinementPreservesInitialReviewAndAllowsAnotherRefinement() async throws {
        let originalSpeech = "Tell Maya the café draft is ready."
        let base = "Maya, the café draft is ready.\nPlease review it."
        let changed = "Hi Maya, the café draft is ready. Please review it when you have a moment."
        let provider = RefinementSequenceProvider(outputs: [base, " \n" + base + "\n ", changed])
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: RefinementSequenceEngine(texts: [originalSpeech, "Make it warmer. Do not edit files.", "Make it more welcoming."])
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let initial = try #require(fixture.coordinator.reviewedResult)
        let session = try #require(fixture.coordinator.draftRevisionSession)
        let literals = fixture.coordinator.exactLiterals

        try await fixture.coordinator.beginRefinement()
        await fixture.coordinator.finishRecording()

        #expect(fixture.coordinator.state == .reviewing(initial))
        #expect(fixture.coordinator.reviewedResult == initial)
        #expect(fixture.coordinator.draftRevisionSession == session)
        #expect(fixture.coordinator.exactLiterals == literals)
        #expect(fixture.coordinator.failure == .refinementUnchanged)
        #expect(fixture.coordinator.providerFailure == nil)
        #expect(fixture.coordinator.literalTranscript == originalSpeech)
        #expect(fixture.coordinator.lastRefinementInstruction == "Make it warmer. Do not edit files.")
        #expect(fixture.coordinator.takeReviewedDraftForCopy() == base)
        #expect(fixture.coordinator.reviewedHistoryDraft()?.composedText == base)
        #expect(!fixture.coordinator.canUndoRefinement)
        #expect(fixture.coordinator.canRefineReviewedDraft)
        #expect(!fixture.coordinator.isRefining)
        #expect(fixture.arbiter.activeKind == nil)

        // A no-op discards its pending token, so the next explicit refinement
        // can create the first real revision against the same accepted draft.
        try await fixture.coordinator.beginRefinement()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.reviewedResult?.text == changed)
        #expect(fixture.coordinator.draftRevisionSession?.versions.count == 2)
        #expect(fixture.coordinator.failure == nil)
        #expect(fixture.coordinator.canUndoRefinement)
        #expect(await provider.requests.count == 3)
    }

    @Test
    func unchangedTimedStatusRefinementPublishesTheBoundedEdit() async throws {
        let speech = "Tell Sam the build is ready and testing starts Tuesday. We will share the test results after testing."
        let base = "Sam, the build is ready, and testing starts Tuesday. We will share the test results after testing."
        let revised = "Sam, the build is ready. Testing starts Tuesday; we'll share results after testing."
        let provider = RefinementSequenceProvider(outputs: [base, base])
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: RefinementSequenceEngine(texts: [speech, "Make it more concise. Keep all the timing."])
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.reviewedResult?.text == base)
        try await fixture.coordinator.beginRefinement()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.reviewedResult?.text == revised)
        #expect(fixture.coordinator.draftRevisionSession?.versions.count == 2)
        #expect(fixture.coordinator.failure == nil)
        #expect(await provider.requests.count == 2)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func unchangedRefinementPreservesExistingUndoWithoutAddingDuplicateVersion() async throws {
        let base = "Maya, the draft is ready."
        let revised = "Hi Maya, the draft is ready when you have a moment."
        let provider = RefinementSequenceProvider(outputs: [base, revised, revised])
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: RefinementSequenceEngine(texts: ["Tell Maya the draft is ready.", "Make it warmer.", "Make it friendlier."])
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        try await fixture.coordinator.beginRefinement()
        await fixture.coordinator.finishRecording()
        let accepted = try #require(fixture.coordinator.reviewedResult)
        let session = try #require(fixture.coordinator.draftRevisionSession)
        #expect(session.versions.count == 2)
        #expect(fixture.coordinator.canUndoRefinement)

        try await fixture.coordinator.beginRefinement()
        await fixture.coordinator.finishRecording()

        #expect(fixture.coordinator.reviewedResult == accepted)
        #expect(fixture.coordinator.draftRevisionSession == session)
        #expect(fixture.coordinator.failure == .refinementUnchanged)
        #expect(fixture.coordinator.canUndoRefinement)
        #expect(fixture.coordinator.canRefineReviewedDraft)
        fixture.coordinator.undoRefinement()
        #expect(fixture.coordinator.reviewedResult?.text == base)
        #expect(!fixture.coordinator.canUndoRefinement)
        #expect(await provider.requests.count == 3)
    }

    @Test
    func retryRefinementReplaysOnlyTheFailedLocalEdit() async throws {
        let provider = RefinementSequenceProvider(outputs: [
            "Nila, the pilot is tentatively planned for Friday.", "Nila, Friday is tentative."
        ], timeoutOnAttempt: 2)
        let fixture = ScribeCoordinatorFixture(provider: provider,
            engine: RefinementSequenceEngine(texts: ["Draft an update for the client.", "Shorter."]))
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The client is Nila and the pilot is tentative.")
        let coordinator = fixture.coordinator
        coordinator.installPersistentMemoryContext(memory)
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        let original = coordinator.reviewedResult
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        #expect(coordinator.failure == .provider(.timedOut))
        #expect(coordinator.reviewedResult == original && !coordinator.canRetryGeneration)
        let id = try #require(coordinator.refinementRetryID)
        await coordinator.retryRefinement(id: id)
        #expect(coordinator.reviewedResult?.text == "Nila, Friday is tentative.")
        #expect(coordinator.refinementRetryID == nil && coordinator.reviewedHistoryDraft() == nil)
        coordinator.undoRefinement()
        await coordinator.retryRefinement(id: id)
        #expect(coordinator.reviewedResult?.text == original?.text)
        let requests = await provider.requests
        try #require(requests.count == 3)
        #expect(requests[1].input == requests[2].input)
        #expect(requests[1].id != requests[2].id && requests[1].resultBinding != requests[2].resultBinding)
        #expect(fixture.audio.startCount == 2 && fixture.context.captureCount == 1)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func failedRefinementRetainsDraftInstructionAndOriginalRecovery() async throws {
        let provider = RefinementSequenceProvider(outputs: ["Inspect the issue. Do not make any changes.", "Inspect the issue."])
        let original = "Inspect the issue. Do not make any changes."
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: RefinementSequenceEngine(texts: [original, "Make that shorter."]))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let baseVersion = fixture.coordinator.draftRevisionSession?.currentVersion
        try await fixture.coordinator.beginRefinement()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.failure == .recipientRestriction)
        #expect(fixture.coordinator.reviewedResult?.text == original)
        #expect(fixture.coordinator.draftRevisionSession?.currentVersion == baseVersion)
        #expect(fixture.coordinator.lastRefinementInstruction == "Make that shorter.")
        #expect(fixture.coordinator.takeUnpolishedDraftForCopy() == original)
        #expect(!fixture.coordinator.canRetryGeneration)
        await fixture.coordinator.retryGeneration()
        #expect(await provider.requests.count == 2)
        #expect(fixture.coordinator.canRefineReviewedDraft)
    }

    @Test
    func cancellingRefinementRecordingPreservesReviewAndReleasesVoiceLease() async throws {
        let fixture = ScribeCoordinatorFixture()
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let initial = fixture.coordinator.reviewedResult
        try await fixture.coordinator.beginRefinement()
        await fixture.coordinator.cancelRefinement()
        #expect(fixture.coordinator.reviewedResult == initial)
        #expect(!fixture.coordinator.isRefining)
        #expect(fixture.coordinator.canRefineReviewedDraft)
        #expect(!fixture.audio.isCapturing)
        #expect(fixture.context.captureCount == 1)
        #expect(fixture.context.clearedCaptureIDs.isEmpty)
        let dictationLease = try fixture.arbiter.acquire(for: .dictation)
        fixture.arbiter.release(dictationLease)
    }

    @Test
    func refinementOwnershipIsPublishedBeforeSlowMicrophoneStartup() async throws {
        let engine = RefinementSequenceEngine(texts: ["The preview is ready."], suspendsSecondStart: true)
        let fixture = ScribeCoordinatorFixture(engine: engine)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        var sawRefinementOwnership = false
        fixture.coordinator.onStateChange = { _ in
            sawRefinementOwnership = sawRefinementOwnership || fixture.coordinator.isRefining
        }
        let start = Task { try await fixture.coordinator.beginRefinement() }
        await engine.waitUntilStartSuspended()
        #expect(sawRefinementOwnership)
        #expect(!fixture.audio.isCapturing)
        await fixture.coordinator.cancelRefinement()
        await engine.resumeStart()
        await #expect(throws: CancellationError.self) { try await start.value }
        #expect(fixture.coordinator.reviewedResult?.text == "Draft")
        #expect(fixture.coordinator.canRefineReviewedDraft)
        #expect(!fixture.audio.isCapturing)
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test(arguments: [true, false])
    func silentShortcutNeverDraftsAndSilentRefinementKeepsTheCurrentVersion(refine: Bool) async throws {
        let provider = RefinementSequenceProvider(outputs: ["Maya, the preview is ready."])
        let fixture = ScribeCoordinatorFixture(
            provider: provider, engine: RefinementSequenceEngine(texts: ["Tell Maya the preview is ready.", "Unwanted text."])
        )
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        if refine {
            await coordinator.finishRecording()
            try await coordinator.beginRefinement()
        }
        var processing = false
        coordinator.onStateChange = { if case .transcribing = $0 { processing = true } }
        fixture.audio.silentTap = true
        await coordinator.finishRecording()
        #expect(!processing && !fixture.audio.isCapturing && fixture.arbiter.activeKind == nil)
        #expect(fixture.audio.stopCount == (refine ? 2 : 1))
        #expect(await provider.requests.count == (refine ? 1 : 0))
        #expect(coordinator.cloudRefinementPreview == nil && coordinator.failure == nil)
        if refine {
            #expect(coordinator.reviewedResult?.text == "Maya, the preview is ready.")
            #expect(coordinator.canRefineReviewedDraft)
        } else {
            #expect(coordinator.state == .idle && coordinator.reviewedResult == nil)
        }
    }

    @Test(arguments: [false, true])
    func flatInputNeverGeneratesOrReplacesAnAcceptedDraft(refine: Bool) async throws {
        let provider = RefinementSequenceProvider(outputs: ["Maya, the preview is ready."])
        let fixture = ScribeCoordinatorFixture(
            provider: provider, engine: RefinementSequenceEngine(texts: ["Tell Maya the preview is ready.", "Unwanted."]),
            noSpeechFeedbackDuration: .zero
        )
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        if refine {
            await coordinator.finishRecording()
            try await coordinator.beginRefinement()
        }
        fixture.audio.flatInput = true
        var reported = false
        coordinator.onStateChange = { [weak coordinator] _ in
            if coordinator?.failure == .noMicrophoneSignal { reported = true }
        }
        await coordinator.finishRecording()
        #expect(reported)
        #expect(fixture.arbiter.activeKind == nil)
        #expect(await provider.requests.count == (refine ? 1 : 0))
        #expect(coordinator.cloudRefinementPreview == nil)
        if refine {
            #expect(coordinator.reviewedResult?.text == "Maya, the preview is ready.")
            #expect(coordinator.canRefineReviewedDraft)
        } else {
            #expect(coordinator.state == .idle && coordinator.reviewedResult == nil)
        }
    }

    @Test
    func silentRefinementRestoresPreviousDraftWithoutProviderCall() async throws {
        let provider = RefinementSequenceProvider(outputs: ["Original accepted draft"])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: RefinementSequenceEngine(texts: ["The preview is ready.", "   "]))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        try await fixture.coordinator.beginRefinement()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.failure == .transcriptionEmpty)
        #expect(fixture.coordinator.reviewedResult?.text == "Original accepted draft")
        #expect(fixture.coordinator.literalTranscript == "The preview is ready.")
        #expect(await provider.requests.count == 1)
        #expect(fixture.coordinator.canRefineReviewedDraft)
        #expect(fixture.arbiter.activeKind == nil)
    }

    private func openAIReview(
        provider: RefinementSequenceProvider, instructions: [String] = ["Make it warmer."],
        authorize: @escaping @MainActor (ScribeProviderActionSnapshot) async -> Bool = { _ in true }
    ) async throws -> ScribeCoordinatorFixture {
        let action = ScribeProviderActionSnapshot(
            provider: provider, destination: .openAIDirect,
            configurationID: UUID(), libraryRevision: 1, consentReceiptID: UUID(),
            selectedModelID: "gpt-review-fixture",
            credentialReference: .init(domain: .candidate, opaqueReference: .init(rawValue: "fake-key-reference"))
        )
        let fixture = ScribeCoordinatorFixture(
            providerActionResolver: { action }, providerDispatchAuthorization: authorize,
            engine: RefinementSequenceEngine(texts: ["Tell Maya the preview is ready."] + instructions)
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.canRefineReviewedDraft)
        #expect(fixture.coordinator.refinementUnavailableReason == nil)
        try await fixture.coordinator.beginRefinement()
        await fixture.coordinator.finishRecording()
        return fixture
    }

    @Test
    func openAIRefinementSendsOnlyThePreviewOnceAndPreservesUndo() async throws {
        let provider = RefinementSequenceProvider(outputs: ["Maya, the preview is ready.", "Hi Maya, the preview is ready."])
        let fixture = try await openAIReview(provider: provider)
        let coordinator = fixture.coordinator
        let preview = try #require(coordinator.cloudRefinementPreview)
        #expect(preview.modelID == "gpt-review-fixture")
        #expect(preview.input.userMessage == "Requested change\nMake it warmer.\n\nCurrent draft\nMaya, the preview is ready.")
        #expect(preview.input.preparedDraft == nil)
        #expect(!preview.input.systemMessage.contains("Tell Maya"))
        #expect(!preview.input.systemMessage.contains("fake-key-reference"))
        #expect(!fixture.audio.isCapturing && fixture.arbiter.activeKind == nil)
        #expect(coordinator.prepareReviewedCopy() == nil)
        await #expect(throws: ScribeCoordinatorError.invalidState) { try await coordinator.insertReviewedResult() }
        await coordinator.respondToCloudRefinement(id: UUID(), send: true)
        #expect(await provider.requests.count == 1)
        #expect(coordinator.cloudRefinementPreview == preview)
        await coordinator.respondToCloudRefinement(id: preview.id, send: true)
        await coordinator.respondToCloudRefinement(id: preview.id, send: true)
        let requests = await provider.requests
        try #require(requests.count == 2)
        #expect(requests[1].input == preview.input)
        #expect(requests[1].resultBinding?.modelID == preview.modelID)
        #expect(requests[1].id == preview.id)
        #expect(coordinator.cloudRefinementPreview == nil)
        #expect(coordinator.reviewedResult?.text == "Hi Maya, the preview is ready.")
        #expect(coordinator.canUndoRefinement)
        coordinator.undoRefinement()
        #expect(coordinator.reviewedResult?.text == "Maya, the preview is ready.")
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(coordinator.literalTranscript == "Tell Maya the preview is ready.")
    }

    @Test
    func keepingTheDraftRetiresTheDecisionAndCannotApproveANewerEdit() async throws {
        let provider = RefinementSequenceProvider(outputs: ["Maya, the preview is ready."])
        let fixture = try await openAIReview(provider: provider, instructions: ["Make it warmer.", "Make it shorter."])
        let coordinator = fixture.coordinator
        let first = try #require(coordinator.cloudRefinementPreview)
        await coordinator.respondToCloudRefinement(id: first.id, send: false)
        #expect(coordinator.cloudRefinementPreview == nil && coordinator.canRefineReviewedDraft)
        #expect(coordinator.reviewedResult?.text == "Maya, the preview is ready.")
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        let next = try #require(coordinator.cloudRefinementPreview)
        #expect(next.id != first.id)
        await coordinator.respondToCloudRefinement(id: first.id, send: true)
        #expect(coordinator.cloudRefinementPreview == next)
        await coordinator.cancelRefinement()
        await coordinator.respondToCloudRefinement(id: next.id, send: true)
        #expect(coordinator.cloudRefinementPreview == nil)
        #expect(coordinator.reviewedResult?.text == "Maya, the preview is ready.")
        #expect(await provider.requests.count == 1)
    }

    @Test(arguments: [true, false])
    func reviewedCloudEditRechecksAuthorizationAndTargetBeforeSending(revoked: Bool) async throws {
        let provider = RefinementSequenceProvider(outputs: ["Maya, the preview is ready."])
        var authorized = true
        let fixture = try await openAIReview(provider: provider, authorize: { _ in authorized })
        let coordinator = fixture.coordinator
        let preview = try #require(coordinator.cloudRefinementPreview)
        if revoked { authorized = false } else { fixture.context.shouldVerify = false }
        await coordinator.respondToCloudRefinement(id: preview.id, send: true)
        #expect(coordinator.cloudRefinementPreview == nil)
        #expect(coordinator.reviewedResult?.text == "Maya, the preview is ready.")
        #expect(coordinator.failure != nil && coordinator.refinementRetryID == nil)
        #expect(await provider.requests.count == 1)
    }

    @Test
    func cancellationDuringCloudAuthorizationFencesDuplicateSends() async throws {
        let provider = RefinementSequenceProvider(outputs: ["Maya, the preview is ready."])
        let gate = RefinementDispatchGate()
        let fixture = try await openAIReview(provider: provider, authorize: { _ in await gate.authorize() })
        let coordinator = fixture.coordinator
        let preview = try #require(coordinator.cloudRefinementPreview)
        let task = Task { await coordinator.respondToCloudRefinement(id: preview.id, send: true) }
        await gate.waitUntilSuspended()
        #expect(coordinator.cloudRefinementPreview == nil)
        await coordinator.respondToCloudRefinement(id: preview.id, send: true)
        await coordinator.cancelRefinement()
        await gate.resume()
        await task.value
        #expect(await provider.requests.count == 1)
        #expect(coordinator.reviewedResult?.text == "Maya, the preview is ready.")
    }

    @Test
    func failedOpenAIEditDoesNotOfferAnUnreviewedRetry() async throws {
        let provider = RefinementSequenceProvider(outputs: ["Maya, the preview is ready."], timeoutOnAttempt: 2)
        let fixture = try await openAIReview(provider: provider)
        let coordinator = fixture.coordinator
        let preview = try #require(coordinator.cloudRefinementPreview)
        await coordinator.respondToCloudRefinement(id: preview.id, send: true)
        #expect(coordinator.reviewedResult?.text == "Maya, the preview is ready.")
        #expect(coordinator.refinementRetryID == nil && coordinator.canRefineReviewedDraft)
        await coordinator.retryRefinement(id: preview.id)
        #expect(await provider.requests.count == 2)
    }

    @Test
    func cloudDraftWithoutCurrentCredentialsCannotRefineOrSendPriorDraft() async throws {
        let provider = RefinementSequenceProvider(outputs: ["Cloud draft"])
        let action = ScribeProviderActionSnapshot(provider: provider, destination: .openAIDirect)
        let fixture = ScribeCoordinatorFixture(providerActionResolver: { action })
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(!fixture.coordinator.canRefineReviewedDraft)
        #expect(fixture.coordinator.refinementUnavailableReason?.contains("Cloud") == true)
        await #expect(throws: ScribeCoordinatorError.invalidState) { try await fixture.coordinator.beginRefinement() }
        #expect(await provider.requests.count == 1)
        #expect(fixture.context.captureCount == 1)
        #expect(!fixture.audio.isCapturing)
    }

    @Test
    func targetChangeBlocksRefinementWithoutCapturingNewTarget() async throws {
        let fixture = ScribeCoordinatorFixture()
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        fixture.context.shouldVerify = false
        await #expect(throws: ScribeContextError.targetChanged) { try await fixture.coordinator.beginRefinement() }
        #expect(fixture.coordinator.reviewedResult?.text == "Draft")
        #expect(fixture.context.captureCount == 1)
        #expect(fixture.coordinator.failure == .context(.targetChanged))
        #expect(!fixture.coordinator.isRefining)
    }

    @Test
    func targetChangeDuringRefinementAuthorizationPreventsDispatch() async throws {
        let provider = RefinementSequenceProvider(outputs: ["Initial draft", "Must not dispatch"])
        let gate = RefinementDispatchGate()
        let fixture = ScribeCoordinatorFixture(
            provider: provider, providerDispatchAuthorization: { _ in await gate.authorize() },
            engine: RefinementSequenceEngine(texts: ["The preview is ready.", "Make that warmer."])
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        try await fixture.coordinator.beginRefinement()
        let finish = Task { await fixture.coordinator.finishRecording() }
        await gate.waitUntilSuspended()
        fixture.context.shouldVerify = false
        await gate.resume()
        await finish.value
        #expect(await provider.requests.count == 1)
        #expect(fixture.coordinator.reviewedResult?.text == "Initial draft")
        #expect(fixture.coordinator.failure == .context(.targetChanged))
    }

    @Test
    func oversizedRefinementKeepsDraftWithoutGenerationFlash() async throws {
        let provider = RefinementSequenceProvider(outputs: ["Initial draft", "Must not dispatch"])
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: RefinementSequenceEngine(texts: ["The preview is ready.", String(repeating: "Make this warmer. ", count: 1000)]))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        var states: [ScribeSessionState] = []
        fixture.coordinator.onStateChange = { states.append($0) }
        try await fixture.coordinator.beginRefinement()
        await fixture.coordinator.finishRecording()
        #expect(await provider.requests.count == 1)
        #expect(fixture.coordinator.reviewedResult?.text == "Initial draft")
        guard case .capability(.inputTooLarge) = fixture.coordinator.failure else {
            Issue.record("Expected bounded compiled refinement input")
            return
        }
        #expect(!states.contains { if case .generating = $0 { return true }; return false })
    }

    @Test
    func refinementRespectsExistingVoiceLeaseWithoutLosingReview() async throws {
        let fixture = ScribeCoordinatorFixture()
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let lease = try fixture.arbiter.acquire(for: .dictation)
        await #expect(throws: VoiceSessionArbiterError.busy(.dictation)) { try await fixture.coordinator.beginRefinement() }
        #expect(fixture.arbiter.activeKind == .dictation)
        #expect(fixture.coordinator.reviewedResult?.text == "Draft")
        #expect(fixture.coordinator.failure == .voiceSessionBusy(.dictation))
        #expect(fixture.coordinator.canRefineReviewedDraft)
        fixture.arbiter.release(lease)
    }

    @Test
    func lateRefinementCannotOverwriteNewerAcceptedVersion() async throws {
        let provider = SuspendedRefinementProvider()
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: RefinementSequenceEngine(texts: ["The preview is ready.", "Make that warmer.", "Make that shorter."]))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        try await fixture.coordinator.beginRefinement()
        let oldFinish = Task { await fixture.coordinator.finishRecording() }
        await provider.waitForSuspendedRequest()
        await fixture.coordinator.cancelRefinement()
        try await fixture.coordinator.beginRefinement()
        await fixture.coordinator.finishRecording()
        let acceptedVersion = fixture.coordinator.draftRevisionSession?.currentVersion
        await provider.completeSuspendedRequest()
        await oldFinish.value
        #expect(fixture.coordinator.reviewedResult?.text == "Newer accepted draft")
        #expect(fixture.coordinator.draftRevisionSession?.currentVersion == acceptedVersion)
        #expect(fixture.context.captureCount == 1)
    }

    @Test
    func synchronousDictationInterruptionFenceRejectsCompletionBeforeCleanup() async throws {
        let provider = SuspendedRefinementProvider()
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: RefinementSequenceEngine(texts: ["The preview is ready.", "Make that warmer."]))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        try await fixture.coordinator.beginRefinement()
        let finish = Task { await fixture.coordinator.finishRecording() }
        await provider.waitForSuspendedRequest()
        let dictationLease = try fixture.arbiter.acquire(for: .dictation)
        fixture.coordinator.invalidateRefinementCompletion()
        await provider.completeSuspendedRequest()
        await finish.value
        #expect(fixture.coordinator.reviewedResult?.text == "Initial draft")
        await fixture.coordinator.cancelRefinement()
        #expect(fixture.coordinator.reviewedResult?.text == "Initial draft")
        #expect(fixture.coordinator.lastRefinementInstruction == "Make that warmer.")
        #expect(fixture.arbiter.activeKind == .dictation)
        fixture.arbiter.release(dictationLease)
    }

    @Test
    func newDictationActionCannotInheritPendingRefinement() async throws {
        let provider = SuspendedRefinementProvider()
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: RefinementSequenceEngine(texts: ["The preview is ready.", "Make that warmer.", "The report is ready."]))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let oldOrigin = try #require(fixture.coordinator.draftRevisionSession?.origin)
        try await fixture.coordinator.beginRefinement()
        let oldFinish = Task { await fixture.coordinator.finishRecording() }
        await provider.waitForSuspendedRequest()
        await fixture.coordinator.cancel()
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        await provider.completeSuspendedRequest()
        await oldFinish.value
        #expect(fixture.coordinator.reviewedResult?.text == "Newer accepted draft")
        #expect(fixture.coordinator.draftRevisionSession?.origin != oldOrigin)
        #expect(fixture.coordinator.draftRevisionSession?.versions.count == 1)
        #expect(fixture.coordinator.literalTranscript == "The report is ready.")
        #expect(fixture.context.captureCount == 2)
        #expect(fixture.coordinator.lastRefinementInstruction == nil)
    }

    @Test
    func droppedRecipientRestrictionCannotBecomeAnInsertionReadyDraft() async throws {
        let spoken = "Ask the coding agent why the login fails. Do not make any changes."
        let provider = CapturingScribeProvider(resultText: "Ask the coding agent why the login fails.")
        let fixture = ScribeCoordinatorFixture(
            provider: provider, engine: StubScribeTranscriptionEngine(text: spoken)
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.failure == .recipientRestriction)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.literalTranscript == spoken)
        #expect(fixture.coordinator.takeUnpolishedDraftForCopy() == spoken)
        #expect(fixture.context.insertedTexts.isEmpty)
        await #expect(throws: ScribeCoordinatorError.invalidState) {
            try await fixture.coordinator.insertReviewedResult()
        }
        let offer = try #require(fixture.coordinator.literalFailureGeneration)
        fixture.coordinator.reviewFailedRecording(generation: offer)
        #expect(fixture.coordinator.reviewedResult?.text == spoken)
        #expect(await provider.requests.count == 1)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func droppedNamedRecipientCannotBecomeAnInsertionReadyDraft() async throws {
        let spoken = "Make this upbeat and brief. Tell Nora the rehearsal starts at nine."
        let fixture = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: "Rehearsal starts at nine."),
            engine: StubScribeTranscriptionEngine(text: spoken)
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.failure == .provider(.invalidResult))
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.literalTranscript == spoken)
        #expect(fixture.coordinator.takeUnpolishedDraftForCopy() == spoken)
        #expect(fixture.context.insertedTexts.isEmpty)
        await #expect(throws: ScribeCoordinatorError.invalidState) {
            try await fixture.coordinator.insertReviewedResult()
        }
    }

    @Test
    func supportedRestrictionParaphraseRemainsReviewable() async throws {
        let spoken = "Ask the coding agent why the login fails. Do not make any changes."
        let draft = "Investigate why the login fails. Make no changes."
        let fixture = ScribeCoordinatorFixture(
            provider: CapturingScribeProvider(resultText: draft),
            engine: StubScribeTranscriptionEngine(text: spoken)
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.reviewedResult?.text == draft)
        #expect(fixture.coordinator.failure == nil)
    }

    @Test
    func immediateLocalDraftMovesFromTranscriptionStraightToReview() async throws {
        let spoken = "Can you send me the report by Friday?"
        let provider = CapturingScribeProvider(resultText: spoken)
        let action = ScribeProviderActionSnapshot(
            provider: provider, destination: .legacyLocal,
            selectedModelID: "local"
        )
        let fixture = ScribeCoordinatorFixture(
            providerActionResolver: { action },
            engine: StubScribeTranscriptionEngine(text: spoken)
        )
        var states: [ScribeSessionState] = []
        fixture.coordinator.onStateChange = { states.append($0) }

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()

        let sent = await provider.requests
        #expect(sent.count == 1)
        #expect(sent.first?.input.preparedDraft == spoken)
        #expect(fixture.coordinator.reviewedResult?.text == spoken)
        #expect(states.contains { if case .transcribing = $0 { return true }; return false })
        #expect(states.contains { if case .reviewing = $0 { return true }; return false })
        #expect(!states.contains { if case .generating = $0 { return true }; return false })
        #expect(!states.contains { if case .generatingSlow = $0 { return true }; return false })
    }

    @Test
    func performanceRecorderCapturesLifecycleWithoutContent() async throws {
        let sink = ScribePerformanceSampleBuffer()
        let recorder = ScribePerformanceRecorder(clock: CoordinatorPerformanceClock(), sink: sink)
        let fixture = ScribeCoordinatorFixture(performanceRecorder: recorder)

        let id = UUID()
        try await fixture.coordinator.beginDirectDictation(actionID: id)
        for _ in 0..<100 {
            if recorder.elapsedNanoseconds(for: .firstAudioFrame, actionID: id) != nil { break }
            await Task.yield()
        }
        await fixture.coordinator.finishRecording()
        try await fixture.coordinator.insertReviewedResult()

        #expect(sink.samples.count == 1)
        let sample = try #require(sink.samples.first)
        #expect(sample.terminalOutcome == .completed)
        #expect(sample.stages.map(\.stage) == [
            .targetPinned, .listening, .firstAudioFrame, .stopRequested, .transcriptionFinished,
            .generationStarted, .reviewReady, .insertionAttempted
        ])
        #expect(sink.timing(for: .stopToReview).sampleCount == 1)
        #expect(sink.timing(for: .startup).sampleCount == 1)
    }

    @Test
    func composeTimingsExcludeSpeechAndMissingMilestones() {
        let buffer = ScribePerformanceSampleBuffer()
        for index in 1...20 {
            let stop = UInt64(index * 10_000)
            buffer.record(.init(actionID: UUID(), stages: [
                .init(stage: .stopRequested, elapsedNanoseconds: stop),
                .init(stage: .transcriptionFinished, elapsedNanoseconds: stop + 1),
                .init(stage: .reviewReady, elapsedNanoseconds: stop + UInt64(index))
            ], terminalOutcome: .cancelled, totalElapsedNanoseconds: stop + 90_000))
        }
        buffer.record(.init(actionID: UUID(), stages: [], terminalOutcome: .failed, totalElapsedNanoseconds: 0))
        #expect(buffer.timing(for: .stopToReview) == .init(sampleCount: 20, p50Nanoseconds: 10, p95Nanoseconds: 19))
        #expect(buffer.timing(for: .transcription).p95Nanoseconds == 1)
        #expect(buffer.timing(for: .draftPreparation).p50Nanoseconds == 9)
        #expect(buffer.timing(for: .startup).sampleCount == 0)
        buffer.clear()
        #expect(buffer.timing(for: .stopToReview).sampleCount == 0)
    }

    @Test
    func externallyStartedPerformanceActionIncludesCoordinatorAcquisition() async throws {
        let sink = ScribePerformanceSampleBuffer()
        let recorder = ScribePerformanceRecorder(clock: CoordinatorPerformanceClock(), sink: sink)
        let fixture = ScribeCoordinatorFixture(performanceRecorder: recorder)
        let actionID = UUID()
        recorder.begin(actionID: actionID)
        recorder.mark(.permissionsChecked, actionID: actionID)
        recorder.mark(.providerPreflightCompleted, actionID: actionID)
        recorder.mark(.transcriptionConfigured, actionID: actionID)

        try await fixture.coordinator.beginDirectDictation(actionID: actionID)
        await fixture.coordinator.finishRecording()
        await fixture.coordinator.cancel()

        let sample = try #require(sink.samples.first)
        #expect(sample.actionID == actionID)
        #expect(sample.stages.prefix(5).map(\.stage) == [
            .permissionsChecked, .providerPreflightCompleted, .transcriptionConfigured,
            .targetPinned, .listening
        ])
    }

    @Test
    func missingSourceFailsBeforeGenerationPerformanceStage() async throws {
        let sink = ScribePerformanceSampleBuffer()
        let recorder = ScribePerformanceRecorder(clock: CoordinatorPerformanceClock(), sink: sink)
        let fixture = ScribeCoordinatorFixture(
            engine: StubScribeTranscriptionEngine(text: "Make this shorter."),
            performanceRecorder: recorder
        )

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()

        #expect(sink.samples.count == 1)
        let sample = try #require(sink.samples.first)
        #expect(sample.terminalOutcome == .failed)
        #expect(!sample.stages.contains { $0.stage == .generationStarted })
    }

    @Test
    func missingBulletSourceDoesNotReachTheProvider() async throws {
        let provider = CapturingScribeProvider(resultText: "Must remain unused")
        let speech = "Put this in three bullets."
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: StubScribeTranscriptionEngine(text: speech))
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.failure == .missingSource)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.literalRecoveryTranscript == speech)
        #expect(await provider.requests.isEmpty)
        #expect(fixture.context.insertedTexts.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test
    func sourceFreeSummaryDoesNotDispatchOrReviewTheCommand() async throws {
        let provider = CapturingScribeProvider(resultText: "Summarize this in one sentence.")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text: "Summarize this in one sentence.")
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.failure == .missingSource)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(await provider.requests.isEmpty)
        await fixture.coordinator.cancel()
    }

    @Test(arguments: [
        "Please include https://status.example.org/incidents/9 in the update.",
        "Use the exact phrase \"waiting for verification\" in the update."
    ])
    func sourceFreeLiteralUpdateModifierDoesNotDispatchOrReview(speech: String) async throws {
        let provider = CapturingScribeProvider(resultText: "A bare string must not be reviewed")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text: speech)
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.failure == .missingSource)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(await provider.requests.isEmpty)
        await fixture.coordinator.cancel()
    }
    @Test
    func oversizedRequestRetainsSpeechAndNeverDispatchesOrFlashesGenerating() async throws {
        let spoken = "Tell Alex " + String(repeating: "synthetic detail ", count: 900) + "end."
        let provider = CapturingScribeProvider(resultText: "Unexpected generation")
        let fixture = ScribeCoordinatorFixture(
            provider: provider, engine: StubScribeTranscriptionEngine(text: spoken)
        )
        var states: [ScribeSessionState] = []
        fixture.coordinator.onStateChange = { states.append($0) }
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        guard case .capability(.inputTooLarge) = fixture.coordinator.failure else {
            Issue.record("Expected an explicit request-size recovery outcome")
            return
        }
        #expect(fixture.coordinator.literalTranscript == spoken)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(await provider.requests.isEmpty)
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(!fixture.coordinator.canRetryGeneration)
        #expect(!states.contains { if case .generating = $0 { return true }; return false })
        let offer = try #require(fixture.coordinator.literalFailureGeneration)
        fixture.coordinator.reviewFailedRecording(generation: offer)
        let original = try #require(fixture.coordinator.editableDraft)
        #expect(original.text.utf8.elementsEqual(spoken.utf8))
        try fixture.coordinator.editReviewedDraft("Alex, please review the details.", baseVersionID: original.id)
        #expect(fixture.coordinator.reviewedResult?.text == "Alex, please review the details.")
        #expect(fixture.coordinator.isTranscriptOnly && fixture.coordinator.activeProviderKind == nil)
        #expect(await provider.requests.isEmpty)
        #expect(fixture.audio.startCount == 1 && fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func actionCapabilityOverrideBlocksBeforeProviderDispatch() async throws {
        let provider = CapturingScribeProvider(resultText: "Unexpected generation")
        let action = ScribeProviderActionSnapshot(
            provider: provider, destination: .legacyLocal,
            capabilityProfile: .init(availability: .unavailable, maximumCompiledRequestUTF8Bytes: 12_288)
        )
        let fixture = ScribeCoordinatorFixture(providerActionResolver: { action })
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.failure == .capability(.unavailable))
        #expect(fixture.coordinator.literalTranscript == "Spoken request")
        #expect(await provider.requests.isEmpty)
        let first = try #require(fixture.coordinator.literalFailureGeneration)
        await fixture.coordinator.retryGeneration()
        let second = try #require(fixture.coordinator.literalFailureGeneration)
        #expect(second != first)
        fixture.coordinator.reviewFailedRecording(generation: first)
        #expect(fixture.coordinator.reviewedResult == nil)
        fixture.coordinator.reviewFailedRecording(generation: second)
        #expect(fixture.coordinator.reviewedResult?.text == "Spoken request")
        #expect(await provider.requests.isEmpty)
    }

    @Test(arguments: ["Make this shorter.", "Please rewrite this formally.", "Make this friendlier.", "Keep it brief.", "Could you make this more formal?", "Turn this into two bullet points.", "Turn this into bullet points."])
    func sourceDependentDirectionKeepsSpeechAndMakesNoProviderCall(spoken: String) async throws {
        let provider = CapturingScribeProvider(resultText: "Invented source")
        let fixture = ScribeCoordinatorFixture(
            provider: provider, engine: StubScribeTranscriptionEngine(text: spoken)
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.failure == .missingSource)
        #expect(fixture.coordinator.literalTranscript == spoken)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(!fixture.coordinator.canRetryGeneration)
        #expect(await provider.requests.isEmpty)
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(fixture.coordinator.takeUnpolishedDraftForCopy() == spoken)
        await fixture.coordinator.retryGeneration()
        #expect(await provider.requests.isEmpty)
        try await fixture.coordinator.beginDirectDictation()
        if case .listening = fixture.coordinator.state {} else {
            Issue.record("Missing source must allow a new recording")
        }
        await fixture.coordinator.cancel()
    }

    @Test
    func sourceFreeReplyStopsBeforeProviderDispatch() async throws {
        let spoken = "Reply to this."
        let provider = CapturingScribeProvider(resultText: "Invented reply")
        let fixture = ScribeCoordinatorFixture(
            provider: provider, engine: StubScribeTranscriptionEngine(text: spoken)
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.failure == .missingConversationSource)
        #expect(fixture.coordinator.literalTranscript == spoken)
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(!fixture.coordinator.canRetryGeneration)
        #expect(await provider.requests.isEmpty)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func sourceFreeReplyCanOfferExplicitScreenRecoveryOnTheSamePinnedAction() async throws {
        let provider = CapturingScribeProvider(resultText: "Unexpected ordinary draft")
        let action = ScribeProviderActionSnapshot(
            provider: provider, destination: .legacyLocal,
            configurationID: UUID(), libraryRevision: 1,
            selectedModelID: "local"
        )
        let fixture = ScribeCoordinatorFixture(
            providerActionResolver: { action },
            engine: StubScribeTranscriptionEngine(text: "Reply to this.")
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let candidate = try #require(fixture.coordinator.screenContextReviewCandidate)
        #expect(candidate.request.spokenTranscript == "Reply to this.")
        #expect(candidate.request.id == fixture.coordinator.activeRequestID)
        #expect(candidate.capture.id == candidate.capture.applicationTarget.id)
        #expect(fixture.coordinator.screenContextReviewIsCurrent(candidate))
        #expect(await provider.requests.isEmpty)
        fixture.context.shouldVerify = false
        #expect(!fixture.coordinator.screenContextReviewIsCurrent(candidate))
        await fixture.coordinator.cancel()
        #expect(fixture.coordinator.screenContextReviewCandidate == nil)
    }

    @Test
    func recipientRewriteRequestDoesNotRequireComposeSource() async throws {
        let spoken = "Ask Alex to make this shorter."
        let provider = CapturingScribeProvider(resultText: "Alex, please make this shorter.")
        let fixture = ScribeCoordinatorFixture(
            provider: provider, engine: StubScribeTranscriptionEngine(text: spoken)
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(await provider.requests.count == 1)
        #expect(fixture.coordinator.reviewedResult != nil)
        #expect(fixture.coordinator.failure == nil)
    }

    @Test
    func spokenWritingDirectionsReachProviderAndReviewWithoutAutoInsertion() async throws {
        let spoken = "Tell Alex I will be ten minutes late. Keep it casual."
        let draft = "Hey Alex, I'll be ten minutes late."
        let provider = CapturingScribeProvider(resultText: draft)
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text: spoken)
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()

        let first = try #require(await provider.requests.first)
        #expect(first.input.systemMessage.contains("Rewrite the spoken message"))
        #expect(first.input.userMessage.contains("Spoken message:\nAlex, I will be ten minutes late."))
        #expect(first.input.systemMessage.contains("Use casual, natural wording."))
        #expect(fixture.coordinator.literalTranscript == spoken)
        #expect(fixture.coordinator.reviewedResult?.text == draft)
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(fixture.coordinator.reviewedHistoryDraft()?.originalText == spoken)
        #expect(fixture.coordinator.reviewedHistoryDraft()?.composedText == draft)

        try await fixture.coordinator.insertReviewedResult()
        #expect(fixture.context.insertedTexts == [draft])
    }

    @Test(arguments: [0, 1, 2])
    func emptyRecordingGivesBriefFeedbackThenReturnsToIdleWithoutGenerating(outcome: Int) async throws {
        let provider = CapturingScribeProvider(resultText: "Should not generate")
        let error: WhisperEngineError? = outcome == 1 ? .emptyAudio : outcome == 2 ? .noTranscript : nil
        let fixture = ScribeCoordinatorFixture(provider: provider, engine: StubScribeTranscriptionEngine(text: "  ", failure: error), noSpeechFeedbackDuration: .zero)
        var sawNoSpeech = false
        fixture.coordinator.onStateChange = { state in
            if case .failed(_, .emptyResult) = state { sawNoSpeech = true }
        }
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(sawNoSpeech)
        #expect(fixture.coordinator.state == .idle)
        #expect(fixture.coordinator.activeRequestID == nil)
        #expect(fixture.coordinator.failure == nil)
        #expect(await provider.requests.isEmpty)
        try await fixture.coordinator.beginDirectDictation()
        if case .listening = fixture.coordinator.state {} else { Issue.record("A new recording must work immediately") }
        await fixture.coordinator.cancel()
    }

    @Test
    func noSpeechExpiryCannotDismissANewerRecording() async throws {
        let fixture = ScribeCoordinatorFixture(engine: StubScribeTranscriptionEngine(text: ""))
        try await fixture.coordinator.beginDirectDictation()
        let finishing = Task { await fixture.coordinator.finishRecording() }
        while fixture.coordinator.failure != .transcriptionEmpty { await Task.yield() }
        try await fixture.coordinator.beginDirectDictation()
        let newID = fixture.coordinator.activeRequestID
        await finishing.value
        #expect(fixture.coordinator.activeRequestID == newID)
        if case .listening = fixture.coordinator.state {} else { Issue.record("Old feedback dismissed the new recording") }
        await fixture.coordinator.cancel()
    }

    @Test
    func modelFailureRemainsRecoverableInsteadOfBeingDismissedAsSilence() async throws {
        let fixture = ScribeCoordinatorFixture(engine: StubScribeTranscriptionEngine(text: "", failure: .contextInitializationFailed), noSpeechFeedbackDuration: .zero)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.failure == .transcription)
        if case .failed = fixture.coordinator.state {} else { Issue.record("Real model errors must remain available") }
    }
    @Test
    func v2ControllerRevocationBetweenSnapshotAndDispatchMakesZeroTransportRequests() async throws {
        let library = U5LibraryStore()
        let vault = U5Vault()
        let authority = ScribeProviderConsentAuthority()
        let reconciler = ScribeCredentialReconciler(
            libraryStore: library,
            legacyStore: U5LegacyStore(),
            ledgerStore: U5LedgerStore(),
            vault: vault
        )
        let receipt = ScribeProviderConsentIssuer.issue(
            providerKind: .openAIDirect,
            recipientOrigin: "https://api.openai.com",
            routingPolicy: .directSingleModel,
            retentionPolicy: .requestStorageDisabled,
            dataPolicy: .providerPolicyApplies,
            disclosureRevision: ScribeProviderDisclosure.version(for: .openAIDirect),
            acceptedAt: Date(timeIntervalSince1970: 10)
        )
        let reference = ScribeStoredCredentialReference(
            domain: .candidate, opaqueReference: .init(rawValue: "coordinator-v2")
        )
        let configuration = try U5Fixtures.configuration(
            kind: .openAIDirect, model: "gpt-test", receipt: receipt, reference: reference
        )
        let configured = ScribeProviderLibrary(
            revision: 2, configurations: [configuration], activeConfigurationID: configuration.id
        )
        library.result = .valid(configured)
        await vault.insert(reference)
        await authority.bootstrap(from: configured)
        let transport = U4RecordingTransport(results: [])
        let controller = ScribeProviderV2Controller(
            libraryStore: library,
            vault: vault,
            consentAuthority: authority,
            reconciler: reconciler,
            transport: transport
        )
        let fixture = ScribeCoordinatorFixture(
            providerActionResolver: { try await controller.actionForNewRequest() },
            providerDispatchAuthorization: { action in
                await controller.authorizeDispatch(action.actionIdentity)
            }
        )

        try await fixture.coordinator.beginDirectDictation()
        await authority.revoke(receipt.id)
        await fixture.coordinator.finishRecording()

        #expect(await transport.requests.isEmpty)
        if case .failed = fixture.coordinator.state {
            // Expected exact V2 checkpoint rejection before transport.
        } else {
            Issue.record("Expected fail-closed recovery after consent revocation")
        }
    }

    @Test
    func defaultsNotificationInvalidationCancelsActiveCoordinatorAndStopsProvider() async throws {
        let runtime = try AdaptiveRuntimeFixture()
        defer { runtime.cleanUp() }
        let provider = CapturingScribeProvider(resultText: "Must not run")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            providerDispatchAuthorization: { _ in runtime.monitor.authorizeProviderDispatch() }
        )
        var cancellation: Task<Void, Never>?
        runtime.monitor.onInvalidation = {
            fixture.coordinator.invalidateProviderWork()
            cancellation = Task { @MainActor in await fixture.coordinator.cancel() }
        }
        runtime.monitor.start()
        #expect(runtime.monitor.revalidate())
        try await fixture.coordinator.beginDirectDictation()

        try runtime.gateStore.save(.allDisabled)
        runtime.notificationCenter.post(
            name: UserDefaults.didChangeNotification,
            object: runtime.defaults
        )
        for _ in 0..<1_000 where cancellation == nil { await Task.yield() }
        await cancellation?.value
        await fixture.coordinator.finishRecording()

        if case .cancelled = fixture.coordinator.state {
            // Expected invalidation cleanup.
        } else {
            Issue.record("Expected notification-triggered cancellation")
        }
        #expect(await provider.requests.isEmpty)
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test
    func preDispatchCheckpointRejectsGateMutationWithoutWaitingForNotification() async throws {
        let runtime = try AdaptiveRuntimeFixture()
        defer { runtime.cleanUp() }
        let provider = CapturingScribeProvider(resultText: "Must not run")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            providerDispatchAuthorization: { _ in runtime.monitor.authorizeProviderDispatch() }
        )
        try await fixture.coordinator.beginDirectDictation()
        try runtime.gateStore.save(.allDisabled)

        await fixture.coordinator.finishRecording()

        #expect(await provider.requests.isEmpty)
        if case .failed = fixture.coordinator.state {
            // Checkpoint cancelled before provider dispatch.
        } else {
            Issue.record("Expected checkpoint recovery")
        }
    }

    @Test
    func appModelGateInvalidationCancelsReachableCoordinatorBeforeRemoteWork() async throws {
        let provider = CapturingScribeProvider(resultText: "Must not run")
        let fixture = ScribeCoordinatorFixture(provider: provider)
        try await fixture.coordinator.beginDirectDictation()
        var cancellation: Task<Void, Never>?
        var setupPresented = false

        let allowed = AppModel.enforceAdaptiveScribeEntry(
            availability: .setupRequired,
            cancelActiveCoordinator: {
                cancellation = Task { @MainActor in
                    await fixture.coordinator.cancel()
                }
            },
            presentSetup: { setupPresented = true }
        )
        await cancellation?.value

        #expect(!allowed)
        #expect(setupPresented)
        if case .cancelled = fixture.coordinator.state {
            // Expected terminal cancellation before generation.
        } else {
            Issue.record("Expected coordinator cancellation")
        }
        #expect(await provider.requests.isEmpty)
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test
    func voiceSessionArbiterRejectsOverlappingPipelines() throws {
        let arbiter = VoiceSessionArbiter()
        let dictation = try arbiter.acquire(for: .dictation)

        #expect(arbiter.activeKind == .dictation)
        #expect(throws: VoiceSessionArbiterError.busy(.dictation)) {
            try arbiter.acquire(for: .scribe)
        }

        arbiter.release(dictation)
        #expect(arbiter.activeKind == nil)
        #expect(try arbiter.acquire(for: .meeting).kind == .meeting)
    }

    @Test
    func voiceSessionKindsKeepInternalScribeIdentityOutOfUserFacingErrors() {
        #expect(VoiceSessionKind.dictation.displayName == "dictation")
        #expect(VoiceSessionKind.scribe.displayName == "Compose")
        #expect(VoiceSessionKind.meeting.displayName == "meeting")
        #expect(VoiceSessionKind.microphoneCheck.displayName == "microphone check")
    }

    @Test
    func composeRunsThroughReviewAndInsertsExactlyOnce() async throws {
        let fixture = ScribeCoordinatorFixture(providerResponses: [.success("A polished update.")])

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()

        #expect(fixture.coordinator.reviewedResult?.text == "A polished update.")
        #expect(fixture.coordinator.reviewedHistoryDraft()?.originalText == "Spoken request")
        #expect(fixture.coordinator.reviewedHistoryDraft()?.composedText == "A polished update.")
        #expect(fixture.arbiter.activeKind == nil)

        var deliveries: [ScribeCoordinator.DeliveryEvidence] = []
        fixture.coordinator.onInsertedHistoryDraft = { draft, evidence in
            #expect(draft.composedText == "A polished update.")
            deliveries.append(evidence)
        }
        try await fixture.coordinator.insertReviewedResult()
        #expect(fixture.context.insertedTexts == ["A polished update."])
        #expect(fixture.context.clearedCaptureIDs.count == 1)
        #expect(deliveries == [.eventsPosted])
        #expect(fixture.coordinator.completedDelivery == .eventsPosted)

        await #expect(throws: ScribeCoordinatorError.insertionAlreadyCompleted) {
            try await fixture.coordinator.insertReviewedResult()
        }
    }

    @Test
    func simultaneousInsertActionsPostOnlyOneDraft() async throws {
        let fixture = ScribeCoordinatorFixture(providerResponses: [.success("A polished update.")])
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        fixture.context.suspendInsertion = true

        let firstInsertion = Task { try await fixture.coordinator.insertReviewedResult() }
        await fixture.context.waitForInsertionStart()
        await #expect(throws: ScribeCoordinatorError.insertionAlreadyCompleted) {
            try await fixture.coordinator.insertReviewedResult()
        }
        await #expect(throws: ScribeCoordinatorError.insertionAlreadyCompleted) {
            try await fixture.coordinator.insertUnpolishedResult()
        }

        fixture.context.resumeInsertion()
        try await firstInsertion.value
        #expect(fixture.context.insertedTexts == ["A polished update."])
    }

    @Test(arguments: [true, false])
    func copyUnsentUsesTheAttemptedVersionAndExpiresWithReview(original: Bool) async throws {
        let speech = "Draft an update for the client."
        let draft = "Nila, the pilot is tentative."
        let fixture = ScribeCoordinatorFixture(provider: CapturingScribeProvider(resultText: draft),
            engine: StubScribeTranscriptionEngine(text: speech))
        let memory = PersistentMemoryLifecycleSpy(audio: fixture.audio)
        memory.permitsLocalDraftUse = true
        memory.seedSavedFact("The client is Nila.")
        let coordinator = fixture.coordinator
        coordinator.installPersistentMemoryContext(memory)
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        fixture.context.insertionError = GuardedTextInsertionError.stoppedBetweenBatches(postedUTF16: 16)
        await #expect(throws: ScribeContextError.insertionUnconfirmed) {
            if original { try await coordinator.insertUnpolishedResult() }
            else { try await coordinator.insertReviewedResult() }
        }
        let recovery = try #require(coordinator.unsentRecovery)
        #expect(recovery.usedOriginalWords == original)
        #expect(coordinator.unsentTextForCopy(id: UUID()) == nil)
        let remainder = try #require(coordinator.unsentTextForCopy(id: recovery.id))
        let attempted = original ? speech : draft
        #expect(String(attempted.prefix(16)) + remainder == attempted)
        #expect(coordinator.takeReviewedDraftForCopy() == draft)
        #expect(coordinator.reviewedHistoryDraft() == nil)
        if original { await coordinator.cancel() }
        else { memory.permitsLocalDraftUse = false }
        #expect(coordinator.unsentTextForCopy(id: recovery.id) == nil)
        #expect(coordinator.unsentRecovery == nil)
    }

    @Test(arguments: [true, false])
    func recoveryCopiesKeepTheBoundaryOnlyOnTheAttemptedVersion(original: Bool) async throws {
        let speech = "Draft an update for the client."
        let polished = "A polished update for the client."
        let fixture = ScribeCoordinatorFixture(provider: CapturingScribeProvider(resultText: polished),
            engine: StubScribeTranscriptionEngine(text: speech))
        let coordinator = fixture.coordinator
        try await coordinator.beginDirectDictation()
        await coordinator.finishRecording()
        fixture.context.insertionError = GuardedTextInsertionError.stoppedBetweenBatches(postedUTF16: 16)
        await #expect(throws: ScribeContextError.insertionUnconfirmed) {
            if original { try await coordinator.insertUnpolishedResult() }
            else { try await coordinator.insertReviewedResult() }
        }
        let raw = try #require(coordinator.unpolishedHistoryDraft())
        let edited = try #require(coordinator.prepareReviewedCopy()?.history)
        let attempted = try #require(TranscriptHistoryPolicy.historyItem(for: original ? raw : edited, existing: []))
        let other = try #require(TranscriptHistoryPolicy.historyItem(for: original ? edited : raw, existing: []))
        #expect(attempted.deliveryNotice == .checkEditor)
        #expect(other.deliveryNotice == .checkEditor)
        #expect(other.unsentText == nil)
        let expected = String((original ? speech : polished).dropFirst(16))
        #expect(attempted.unsentText?.remainder == expected)
        var retention = TranscriptHistoryRetention(enabled: false)
        _ = retention.route(attempted.text, permit: nil, sourceID: attempted.id,
                            notice: attempted.deliveryNotice, stoppedAfterUTF16: attempted.stoppedAfterUTF16)
        let id = try #require(retention.temporary?.id)
        #expect(retention.unsentText(for: id)?.remainder == expected)
    }

    @Test
    func eventEmitterFailureRetainsReviewedDraftAndExplainsUncertainInsertion() async throws {
        let fixture = ScribeCoordinatorFixture(providerResponses: [.success("A polished update.")])
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let result = try #require(fixture.coordinator.reviewedResult)
        fixture.context.insertionError = GuardedTextInsertionError.uncertainPartialInsertion

        await #expect(throws: ScribeContextError.insertionUnconfirmed) {
            try await fixture.coordinator.insertReviewedResult()
        }
        #expect(fixture.coordinator.state == .insertionRecovery(result))
        #expect(fixture.coordinator.failure == .context(.insertionUnconfirmed))
        #expect(fixture.coordinator.unsentRecovery == nil)
        #expect(fixture.coordinator.insertionOutcomeUncertain)
        #expect(!fixture.coordinator.canRetryGeneration)
        #expect(!fixture.coordinator.canRefineReviewedDraft)
        #expect(fixture.coordinator.takeReviewedDraftForCopy() == result.text)
        #expect(fixture.context.insertedTexts.isEmpty)
        let warning = ScribeContextError.insertionUnconfirmed.userMessage
        #expect(warning.contains("Some text may already be in the editor"))
        #expect(warning.contains("Check it before copying or pasting"))
        #expect(warning.contains("won’t retry automatically"))
        await #expect(throws: ScribeCoordinatorError.insertionAlreadyCompleted) {
            try await fixture.coordinator.insertReviewedResult()
        }
        await #expect(throws: ScribeCoordinatorError.insertionAlreadyCompleted) {
            try await fixture.coordinator.insertUnpolishedResult()
        }
    }

    @Test
    func copiedFormalDirectionCannotBecomeAReviewedDraft() async throws {
        let spoken = "Hey, how's it going? Write this formally."
        let fixture = ScribeCoordinatorFixture(
            providerResponses: [.success("Hello, how are you? Write this formally.")],
            engine: StubScribeTranscriptionEngine(text: spoken)
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.failure == .provider(.invalidResult))
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.literalRecoveryTranscript == spoken)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func codingAgentCompletionClaimStaysOutOfReviewAndInsertion() async throws {
        let spoken = "Ask Codex to investigate the crash without changing code."
        let fixture = ScribeCoordinatorFixture(
            providerResponses: [.success("I fixed the crash.")],
            engine: StubScribeTranscriptionEngine(text: spoken)
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.failure == .provider(.invalidResult))
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.literalRecoveryTranscript == spoken)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test(arguments: [
        ("Inspect src/Auth.swift.bak with --no-cache without editing files.", false),
        ("Inspect src/Auth.swift without editing files.", false),
        ("Inspect src/Auth.swift with --no-cache without editing files.", true)
    ])
    func codingAgentPromptKeepsWrittenTargetAndFlagBeforeReview(
        draft: String, accepted: Bool
    ) async throws {
        let spoken = "Ask Codex to inspect `src/Auth.swift` with --no-cache without editing files."
        let fixture = ScribeCoordinatorFixture(
            providerResponses: [.success(draft)],
            engine: StubScribeTranscriptionEngine(text: spoken)
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(fixture.coordinator.exactLiterals.map(\.value) == ["src/Auth.swift", "--no-cache"])
        if accepted {
            #expect(fixture.coordinator.reviewedResult?.text == draft)
        } else {
            #expect(fixture.coordinator.failure == .provider(.invalidResult))
            #expect(fixture.coordinator.reviewedResult == nil)
            #expect(fixture.coordinator.literalRecoveryTranscript == spoken)
        }
    }

    @Test(arguments: [
        ("Rename it to src/Login.swift.", false),
        ("Rename src/Auth.swift to src/Login.swift.", true)
    ])
    func codingEditPromptKeepsBothFileTargetsBeforeReview(
        draft: String, accepted: Bool
    ) async throws {
        let spoken = "Ask Codex to rename src/Auth.swift to src/Login.swift."
        let fixture = ScribeCoordinatorFixture(
            providerResponses: [.success(draft)],
            engine: StubScribeTranscriptionEngine(text: spoken)
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.exactLiterals.map(\.value) == ["src/Auth.swift", "src/Login.swift"])
        #expect(fixture.context.insertedTexts.isEmpty)
        if accepted {
            #expect(fixture.coordinator.reviewedResult?.text == draft)
        } else {
            #expect(fixture.coordinator.failure == .provider(.invalidResult))
            #expect(fixture.coordinator.reviewedResult == nil)
        }
    }

    @Test(arguments: [
        ("The draft is ready.", false),
        ("I believe the draft is ready.", true)
    ])
    func formalUncertaintyIsCheckedBeforeReviewAndInsertion(draft: String, accepted: Bool) async throws {
        let spoken = "I think the draft is ready. Write this formally."
        let fixture = ScribeCoordinatorFixture(
            providerResponses: [.success(draft)],
            engine: StubScribeTranscriptionEngine(text: spoken)
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.context.insertedTexts.isEmpty)
        if accepted {
            #expect(fixture.coordinator.reviewedResult?.text == draft)
            try await fixture.coordinator.insertReviewedResult()
            #expect(fixture.context.insertedTexts == [draft])
        } else {
            #expect(fixture.coordinator.failure == .provider(.invalidResult))
            #expect(fixture.coordinator.reviewedResult == nil)
            #expect(fixture.coordinator.literalRecoveryTranscript == spoken)
            await #expect(throws: ScribeCoordinatorError.invalidState) {
                try await fixture.coordinator.insertReviewedResult()
            }
            #expect(fixture.context.insertedTexts.isEmpty)
        }
    }

    @Test
    func directDictationNeverReadsOrSendsSelectedText() async throws {
        let provider = CapturingScribeProvider(resultText: "A reviewed draft")
        let fixture = ScribeCoordinatorFixture(provider: provider, selectedText: "private selected content")

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()

        let request = try #require(await provider.requests.first)
        #expect(!request.input.userMessage.contains("private selected content"))
        #expect(!request.input.userMessage.contains("com.apple.TextEdit"))
        #expect(request.resultBinding != nil)
    }

    @Test
    func mismatchedAttemptBindingCannotReplaceReviewedDraft() async throws {
        let fixture = ScribeCoordinatorFixture(provider: MismatchedBindingScribeProvider())
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()

        #expect(fixture.coordinator.failure == .provider(.invalidResult))
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.literalTranscript == "Spoken request")
    }

    @Test
    func directDictationNeverSendsSelectedTextToProvider() async throws {
        let provider = CapturingScribeProvider(resultText: "Result")
        let fixture = ScribeCoordinatorFixture(provider: provider, selectedText: "Selected context")

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()

        let request = await provider.requests.first
        #expect(request?.input.userMessage.contains("Selected context") == false)
        #expect(request?.input.userMessage.contains("com.apple.TextEdit") == false)
    }

    @Test
    func composeRechecksShortcutPermissionAfterPreparationAndBeforeDispatch() async throws {
        let suite = "ShortcutAtDispatch." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PersonalizationStore(defaults: defaults)
        let speech = "Quick note"
        let template = "Private project update"
        try store.save(.init(shortcuts: [.init(trigger: speech, template: template)], styleProfiles: []))
        let provider = CapturingScribeProvider(resultText: "Draft for review")
        for enabled in [false, true, false] {
            let fixture = ScribeCoordinatorFixture(provider: provider, personalizationStore: store,
                                                   engine: StubScribeTranscriptionEngine(text: speech))
            let coordinator = fixture.coordinator
            try await coordinator.beginDirectDictation()
            #expect(coordinator.reviewedResult == nil && coordinator.literalTranscript == nil)
            let before = await provider.requests.count
            PersonalizationStore(defaults: defaults).setSpokenShortcutsEnabled(enabled)
            await coordinator.finishRecording()
            let calls = await provider.requests
            try #require(calls.count == before + 1)
            let message = calls[before].input
            #expect(message.userMessage.contains(template) == enabled)
            #expect(message.userMessage.contains(speech) != enabled)
            #expect(!message.systemMessage.contains(template))
            #expect(coordinator.literalTranscript == speech)
            #expect(fixture.context.insertedTexts.isEmpty)
            await coordinator.cancel()
        }
    }

    @Test
    func disabledSpokenShortcutDoesNotExpandIntoComposeProviderInput() async throws {
        let suite = "ScribeShortcuts.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PersonalizationStore(defaults: defaults)
        try store.save(PersonalizationLibrary(shortcuts: [
            PersonalShortcut(trigger: "Spoken request", template: "Private expansion")
        ], styleProfiles: []))
        store.setSpokenShortcutsEnabled(false)
        let provider = CapturingScribeProvider(resultText: "Result")
        let fixture = ScribeCoordinatorFixture(provider: provider, personalizationStore: store)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let request = try #require(await provider.requests.first)
        #expect(request.input.userMessage.contains("Spoken request"))
        #expect(!request.input.userMessage.contains("Private expansion"))
    }

    @Test
    func requestAppliesLocalShortcutButDoesNotMapLegacyStyleIntoEnvironment() async throws {
        let suiteName = "ScribePersonalization.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = PersonalizationStore(defaults: defaults)
        try store.save(PersonalizationLibrary(
            shortcuts: [PersonalShortcut(trigger: "Spoken request", template: "Expanded locally")],
            styleProfiles: [WritingStyleProfile(
                name: "TextEdit profile",
                appBundleIdentifier: "com.apple.TextEdit",
                tone: .direct,
                length: .concise,
                punctuation: .minimal,
                formatting: .plainText
            )]
        ))
        let provider = CapturingScribeProvider(resultText: "Result")
        let fixture = ScribeCoordinatorFixture(provider: provider, personalizationStore: store)

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()

        let request = await provider.requests.first
        #expect(request?.input.userMessage.contains("Expanded locally") == true)
        #expect(request?.input.userMessage.contains("Write a clear, concise draft") == true)
        #expect(request?.input.userMessage.contains("TextEdit profile") == false)
    }

    @Test
    func providerTimeoutRetainsLiteralTranscriptForRetryAndFallback() async throws {
        let fixture = ScribeCoordinatorFixture(
            providerResponses: [
                .delayedSuccess("Too late", .seconds(10)),
                .success("Recovered draft")
            ],
            generationTimeout: .milliseconds(10)
        )

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()

        #expect(fixture.coordinator.literalTranscript == "Spoken request")
        #expect(fixture.coordinator.failure == .provider(.timedOut))
        let timedOutAttempt = fixture.coordinator.activeAttemptID

        await fixture.coordinator.retryGeneration()
        #expect(fixture.coordinator.reviewedResult?.text == "Recovered draft")
        #expect(fixture.coordinator.activeAttemptID != timedOutAttempt)
    }

    @Test
    func providerAuthorizationPrecedesSelectionCapture() async {
        let fixture = ScribeCoordinatorFixture(
            providerActionResolver: {
                throw ScribeProviderFailure(
                    phase: .generation,
                    category: .configurationInvalid,
                    retryDisposition: .reconnect
                )
            }
        )

        await #expect(throws: ScribeProviderFailure.self) {
            try await fixture.coordinator.beginDirectDictation()
        }
        #expect(fixture.context.captureCount == 0)
    }

    @Test
    func actionResolvedAtBeginPinsRecipientAndProviderUntilTheSessionEnds() async throws {
        let firstProvider = CapturingScribeProvider(resultText: "First result")
        let replacementProvider = CapturingScribeProvider(resultText: "Replacement result")
        var selectedAction = ScribeProviderActionSnapshot(
            provider: firstProvider,
            destination: .deepSeek
        )
        let fixture = ScribeCoordinatorFixture(
            provider: firstProvider,
            providerActionResolver: { selectedAction }
        )

        try await fixture.coordinator.prepareTarget()
        selectedAction = ScribeProviderActionSnapshot(
            provider: replacementProvider,
            destination: .advanced(
                origin: "https://replacement.example",
                disclosureVersion: ScribeProviderDisclosure.version(for: .advanced)
            )
        )
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()

        #expect(await firstProvider.requests.isEmpty)
        #expect(await replacementProvider.requests.count == 1)
        #expect(fixture.coordinator.reviewedResult?.text == "Replacement result")
    }

    @Test
    func targetChangeBeforeEgressMakesZeroProviderCalls() async throws {
        let provider = CapturingScribeProvider(resultText: "Must not run")
        let fixture = ScribeCoordinatorFixture(provider: provider)
        try await fixture.coordinator.beginDirectDictation()
        fixture.context.shouldVerify = false

        await fixture.coordinator.finishRecording()

        #expect(await provider.requests.isEmpty)
        #expect(fixture.coordinator.failure == .context(.targetChanged))
        #expect(fixture.coordinator.literalTranscript == "Spoken request")
    }

    @Test
    func slowGenerationMovesToCalmSoftWaitBeforeTheHardDeadline() async throws {
        let fixture = ScribeCoordinatorFixture(
            providerResponses: [.delayedSuccess("Draft", .milliseconds(100))],
            generationTimeout: .seconds(1),
            generationSoftWait: .milliseconds(5)
        )
        try await fixture.coordinator.beginDirectDictation()

        let finishing = Task { await fixture.coordinator.finishRecording() }
        for _ in 0..<1_000 {
            if case .generatingSlow = fixture.coordinator.state { break }
            await Task.yield()
        }

        if case .generatingSlow = fixture.coordinator.state {
            // Expected calm soft-wait state.
        } else {
            Issue.record("Expected generation to enter the soft-wait state")
        }
        await finishing.value
        #expect(fixture.coordinator.reviewedResult?.text == "Draft")
    }

    @Test
    func targetChangePreventsInsertionAndKeepsDraftAvailable() async throws {
        let fixture = ScribeCoordinatorFixture(providerResponses: [.success("Draft")])
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        fixture.context.shouldVerify = false

        await #expect(throws: ScribeContextError.targetChanged) {
            try await fixture.coordinator.insertReviewedResult()
        }

        #expect(fixture.context.insertedTexts.isEmpty)
        #expect(fixture.coordinator.reviewedResult?.text == "Draft")
        #expect(fixture.coordinator.reviewedResult?.text == "Draft")
    }

    @Test
    func unpolishedInsertionNeverOverwritesTheRetainedPolishedDraft() async throws {
        let fixture = ScribeCoordinatorFixture(providerResponses: [.success("Polished draft")])
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        fixture.context.shouldVerify = false

        await #expect(throws: ScribeContextError.targetChanged) {
            try await fixture.coordinator.insertUnpolishedResult()
        }

        #expect(fixture.coordinator.reviewedResult?.text == "Polished draft")
        #expect(fixture.coordinator.literalTranscript == "Spoken request")
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func copyRoutesReturnTheirOwnBytesWithoutClosingTheReview() async throws {
        let polished = ScribeCoordinatorFixture(providerResponses: [.success("Polished draft")])
        try await polished.coordinator.beginDirectDictation()
        await polished.coordinator.finishRecording()
        #expect(polished.coordinator.takeReviewedDraftForCopy() == "Polished draft")
        #expect(polished.coordinator.reviewedHistoryDraft()?.originalText == "Spoken request")
        #expect(polished.coordinator.reviewedHistoryDraft()?.composedText == "Polished draft")
        #expect(polished.coordinator.reviewedResult?.text == "Polished draft")
        #expect(polished.coordinator.literalTranscript == "Spoken request")
        if case .reviewing = polished.coordinator.state {} else {
            Issue.record("Copy must keep the polished review visible")
        }

        let unpolished = ScribeCoordinatorFixture(providerResponses: [.failure(.offline)])
        try await unpolished.coordinator.beginDirectDictation()
        await unpolished.coordinator.finishRecording()
        #expect(unpolished.coordinator.takeUnpolishedDraftForCopy() == "Spoken request")
        #expect(unpolished.coordinator.unpolishedHistoryDraft()?.originalText == "Spoken request")
        #expect(unpolished.coordinator.unpolishedHistoryDraft()?.composedText == nil)
        #expect(unpolished.coordinator.unpolishedHistoryDraft()?.finalText == "Spoken request")
        #expect(unpolished.coordinator.literalTranscript == "Spoken request")
        if case .failed = unpolished.coordinator.state {} else {
            Issue.record("Copy must keep the recovery review visible")
        }
    }

    @Test
    func failedRetryKeepsPriorPolishedDraftVisibleWithRetryAvailable() async throws {
        let fixture = ScribeCoordinatorFixture(provider: FailingRetryScribeProvider())
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        #expect(fixture.coordinator.reviewedResult?.text == "Initial polished draft")

        await fixture.coordinator.retryGeneration()

        #expect(fixture.coordinator.reviewedResult?.text == "Initial polished draft")
        #expect(fixture.coordinator.failure == .provider(.offline))
        #expect(fixture.coordinator.canRetryGeneration)
        if case .reviewing = fixture.coordinator.state {} else {
            Issue.record("A failed retry must retain a visible reviewing state")
        }
    }

    @Test
    func requestCarriesImmutableResolvedEnvironmentAndProtectedLiterals() async throws {
        let casual = WritingEnvironmentPreference(
            environmentID: .slack,
            isEnabled: true,
            selectedBehaviorID: .casual,
            definitionVersion: 1
        )
        let provider = CapturingScribeProvider(resultText: "Update `parseID`.")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            writingEnvironmentPreferences: { .valid([casual]) },
            engine: StubScribeTranscriptionEngine(
                text: "literal camel case parse capital I capital D end literal"
            )
        )

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()

        let request = try #require(await provider.requests.first)
        #expect(request.input.userMessage.contains("Use relaxed, direct wording") == true)
        #expect(request.input.userMessage.contains("parseID") == true)
        #expect(request.input.userMessage.contains("Slack · Casual") == false)
    }

    @Test
    func malformedLiteralStopsBeforeProviderDispatch() async throws {
        let provider = CapturingScribeProvider(resultText: "Should not run")
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            engine: StubScribeTranscriptionEngine(text: "literal camel case parse I D")
        )

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()

        #expect(fixture.coordinator.failure == .literalRepair)
        #expect(await provider.requests.isEmpty)
        #expect(fixture.coordinator.canReviewLiteralAfterFailure)
    }

    @Test
    func targetChangeDuringSuspendedDispatchAuthorizationMakesZeroProviderCalls() async throws {
        let provider = CapturingScribeProvider(resultText: "Must not run")
        let authorization = SuspendedDispatchAuthorization()
        var fixture: ScribeCoordinatorFixture!
        fixture = ScribeCoordinatorFixture(
            provider: provider,
            providerDispatchAuthorization: { _ in
                await authorization.authorize()
            }
        )
        try await fixture.coordinator.beginDirectDictation()

        let finish = Task { @MainActor in
            await fixture.coordinator.finishRecording()
        }
        await authorization.waitUntilEntered()

        // The authorization closure is an async egress boundary. A target
        // mutation while it is suspended must be caught by the production
        // checkpoint immediately after authorization resumes.
        fixture.context.shouldVerify = false
        await authorization.resume()
        await finish.value

        #expect(await provider.requests.isEmpty)
        #expect(fixture.coordinator.failure == .context(.targetChanged))
        #expect(fixture.coordinator.literalTranscript == "Spoken request")
    }

    @Test
    func coordinatorRejectsWrongRemoteAuthorityAndUnexpectedCancellation() async throws {
        let wrongIdentity = ScribeCoordinatorFixture(provider: WrongIdentityScribeProvider())
        try await wrongIdentity.coordinator.beginDirectDictation()
        await wrongIdentity.coordinator.finishRecording()
        #expect(wrongIdentity.coordinator.failure == .provider(.invalidResult))

        let unexpectedCancellation = ScribeCoordinatorFixture(
            provider: UnexpectedCancellationScribeProvider()
        )
        try await unexpectedCancellation.coordinator.beginDirectDictation()
        await unexpectedCancellation.coordinator.finishRecording()
        #expect(unexpectedCancellation.coordinator.providerFailure?.category == .transportUnavailable)
        #expect(unexpectedCancellation.coordinator.failure == .provider(.offline))
    }

    @Test
    func generationBudgetIncludesTimeSpentWaitingToRun() async throws {
        let provider = CapturingScribeProvider(resultText: "A timely draft")
        let request = ScribeProviderRequest(
            id: UUID(), input: .init(systemMessage: "system", userMessage: "user")
        )
        let start = ContinuousClock.now
        for budget in [Duration.zero, .seconds(30)] {
            await #expect(throws: ScribeProviderError.timedOut) {
                _ = try await ScribeCoordinator.generate(
                    request, provider: provider, timeout: budget, startedAt: start.advanced(by: .zero - budget)
                )
            }
        }
        #expect(await provider.requests.isEmpty)
        let accepted = try await ScribeCoordinator.generate(
            request, provider: provider, timeout: .seconds(30), startedAt: start.advanced(by: .seconds(-1))
        )
        #expect(accepted.text == "A timely draft")
        #expect(await provider.requests.count == 1)
    }

    @Test
    func hardDeadlineReturnsEvenWhenProviderIgnoresCancellation() async throws {
        let fixture = ScribeCoordinatorFixture(
            provider: NonCooperativeScribeProvider(),
            generationTimeout: .milliseconds(10)
        )

        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()

        #expect(fixture.coordinator.failure == .provider(.timedOut))
        #expect(fixture.coordinator.state == .failed(
            requestID: fixture.coordinator.activeRequestID,
            error: .timedOut
        ))
    }

    @Test
    func confirmedInsertionClearsAllSessionContent() async throws {
        let fixture = ScribeCoordinatorFixture(providerResponses: [.success("Draft")])
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        try await fixture.coordinator.insertReviewedResult()

        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.coordinator.literalTranscript == nil)
        #expect(fixture.coordinator.activeRequestID == nil)
        #expect(fixture.coordinator.resolvedEnvironment == nil)
        #expect(fixture.coordinator.exactLiterals.isEmpty)
    }

    @Test
    func fiftyInjectedProviderCyclesLeaveNoContentBearingSessionState() async throws {
        let fixture = ScribeCoordinatorFixture()

        for _ in 0..<50 {
            try await fixture.coordinator.beginDirectDictation()
            await fixture.coordinator.finishRecording()
            try await fixture.coordinator.insertReviewedResult()

            #expect(fixture.coordinator.activeRequestID == nil)
            #expect(fixture.coordinator.reviewedResult == nil)
            #expect(fixture.coordinator.literalTranscript == nil)
            #expect(fixture.coordinator.exactLiterals.isEmpty)
        }

        #expect(fixture.context.clearedCaptureIDs.count == 50)
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test
    func cancellationDuringGenerationIgnoresLateCompletionAndClearsTransientState() async throws {
        let fixture = ScribeCoordinatorFixture(
            providerResponses: [.delayedSuccess("Late", .seconds(10))],
            generationTimeout: .seconds(20)
        )
        try await fixture.coordinator.beginDirectDictation()

        let finishing = Task { await fixture.coordinator.finishRecording() }
        await Task.yield()
        await fixture.coordinator.cancel()
        await finishing.value

        if case .cancelled = fixture.coordinator.state {
            // Expected terminal state.
        } else {
            Issue.record("Expected cancellation to remain terminal")
        }
        #expect(fixture.coordinator.reviewedResult == nil)
        #expect(fixture.context.clearedCaptureIDs.count == 1)
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test
    func lateCompletionFromPriorActionCannotReplaceNewActionReview() async throws {
        let provider = CrossActionLateCompletionProvider()
        let fixture = ScribeCoordinatorFixture(
            provider: provider,
            generationTimeout: .seconds(20)
        )

        try await fixture.coordinator.beginDirectDictation()
        let firstFinish = Task { @MainActor in
            await fixture.coordinator.finishRecording()
        }
        await provider.waitForFirstRequest()

        // Cancelling action N and recording action N+1 must create a fresh
        // binding. A non-cooperative transport can still finish action N
        // afterwards, but it has no authority over the new review state.
        await fixture.coordinator.cancel()
        await firstFinish.value
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()

        #expect(fixture.coordinator.reviewedResult?.text == "New action draft")
        await provider.completeFirstRequest()
        for _ in 0..<20 { await Task.yield() }

        #expect(fixture.coordinator.reviewedResult?.text == "New action draft")
        if case let .reviewing(result) = fixture.coordinator.state {
            #expect(result.text == "New action draft")
        } else {
            Issue.record("A late prior-action completion must not leave review")
        }
    }

    @Test
    func cancelledTargetPreparationCannotStartALateRecording() async throws {
        let fixture = ScribeCoordinatorFixture()
        let gate = SuspendedDispatchAuthorization()
        fixture.context.beforePreparation = { _ = await gate.authorize() }
        let coordinator = fixture.coordinator
        let start = Task { try await coordinator.beginDirectDictation(mode: .wordsOnly) }
        await gate.waitUntilEntered()
        fixture.context.beforePreparation = nil
        await #expect(throws: ScribeCoordinatorError.invalidState) {
            try await coordinator.beginDirectDictation(mode: .wordsOnly)
        }
        await coordinator.cancel()
        await gate.resume()
        await #expect(throws: CancellationError.self) { try await start.value }
        #expect(fixture.audio.startCount == 0 && fixture.context.captureCount == 0)
        #expect(fixture.arbiter.activeKind == nil && coordinator.activeRequestID == nil)
        #expect(coordinator.state == .cancelled(requestID: nil))
        try await coordinator.beginDirectDictation(mode: .wordsOnly)
        #expect(fixture.audio.startCount == 1)
        await coordinator.cancel()
    }

    @Test(arguments: ["microphone", "accessibility", "inputMonitoring"])
    func permissionLossWhileComposeLoadsStopsBeforeOpeningAudio(_ permission: String) async throws {
        let engine = ControllableScribeEngine(suspendsStart: true)
        let fixture = ScribeCoordinatorFixture(engine: engine)
        let start = Task { try await fixture.coordinator.beginDirectDictation(mode: .wordsOnly) }
        await engine.waitForStartCount(1)
        fixture.permissions.microphoneGranted = permission != "microphone"
        fixture.permissions.accessibilityGranted = permission != "accessibility"
        fixture.permissions.inputMonitoringGranted = permission != "inputMonitoring"
        await engine.resumeStart()
        await #expect(throws: ScribeRecordingPermissionChanged.self) { try await start.value }
        #expect(fixture.audio.startCount == 0 && fixture.arbiter.activeKind == nil)
        #expect(fixture.coordinator.activeRequestID == nil)
        #expect(fixture.context.clearedCaptureIDs.count == 1 && fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func permissionLossDuringRefinementRetainsThePreviouslyReviewedDraft() async throws {
        let engine = RefinementSequenceEngine(texts: ["The preview is ready."], suspendsSecondStart: true)
        let fixture = ScribeCoordinatorFixture(engine: engine)
        try await fixture.coordinator.beginDirectDictation()
        await fixture.coordinator.finishRecording()
        let start = Task { try await fixture.coordinator.beginRefinement() }
        await engine.waitUntilStartSuspended()
        fixture.permissions.microphoneGranted = false
        await engine.resumeStart()
        await #expect(throws: ScribeRecordingPermissionChanged.self) { try await start.value }
        #expect(fixture.coordinator.reviewedResult?.text == "Draft")
        #expect(fixture.coordinator.canRefineReviewedDraft)
        #expect(!fixture.audio.isCapturing && fixture.audio.startCount == 1)
        #expect(fixture.arbiter.activeKind == nil && fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func cancelledStartupTaskStopsBeforeMicrophoneEvenWhenEngineIgnoresCancellation() async throws {
        let engine = ControllableScribeEngine(suspendsStart: true)
        let fixture = ScribeCoordinatorFixture(engine: engine)
        let id = UUID()
        let start = Task { try await fixture.coordinator.beginDirectDictation(actionID: id, mode: .wordsOnly) }
        await engine.waitForStartCount(1)
        start.cancel()
        await engine.resumeStart()
        await #expect(throws: CancellationError.self) { try await start.value }
        #expect(fixture.audio.startCount == 0 && fixture.arbiter.activeKind == nil)
        #expect(fixture.coordinator.state == .cancelled(requestID: id))
        #expect(fixture.coordinator.activeRequestID == nil)
        #expect(fixture.context.clearedCaptureIDs.count == 1)
        #expect(fixture.context.insertedTexts.isEmpty)
    }

    @Test
    func concurrentBeginIsRejectedWhileEngineIsStarting() async throws {
        let engine = ControllableScribeEngine(suspendsStart: true)
        let fixture = ScribeCoordinatorFixture(engine: engine)
        let firstBegin = Task { try await fixture.coordinator.beginDirectDictation() }
        await engine.waitForStartCount(1)

        await #expect(throws: ScribeCoordinatorError.invalidState) {
            try await fixture.coordinator.beginDirectDictation()
        }

        await engine.resumeStart()
        try await firstBegin.value
        await fixture.coordinator.cancel()
        #expect(fixture.arbiter.activeKind == nil)
    }

    @Test
    func repeatedStopRunsOnlyOneFinalTranscription() async throws {
        let engine = ControllableScribeEngine(suspendsFinish: true)
        let fixture = ScribeCoordinatorFixture(engine: engine)
        try await fixture.coordinator.beginDirectDictation()

        let firstStop = Task { await fixture.coordinator.finishRecording() }
        await engine.waitForFinishCount(1)
        await fixture.coordinator.finishRecording()

        let finishCount = await engine.finishCount
        #expect(finishCount == 1)
        await engine.resumeFinish()
        await firstStop.value
    }

    @Test
    func cancellingIntentPickerDiscardsPinnedTarget() async throws {
        let fixture = ScribeCoordinatorFixture()
        try await fixture.coordinator.prepareTarget()

        await fixture.coordinator.cancel()

        #expect(fixture.context.discardPreparedTargetCount == 1)
    }

    @Test
    func runtimeTargetPinsOnCaptureAndCancelClearsExactCaptureToken() async throws {
        let process = ApplicationProcessIdentity(
            processIdentifier: 42, bundleIdentifier: "com.openai.codex",
            bundleURL: URL(fileURLWithPath: "/Applications/Codex.app"), incarnation: UUID()
        )
        let target = ApplicationTargetCapture(
            process: process, identityRevision: 1, captureRevision: 1,
            source: .scribeAccessibility, displayName: "Codex"
        )
        let fixture = ScribeCoordinatorFixture(applicationTarget: target)
        var pins: [UUID] = []
        var clears: [UUID] = []
        fixture.coordinator.onTargetPin = { capture, _ in pins.append(capture.id) }
        fixture.coordinator.onTargetClear = { clears.append($0) }

        try await fixture.coordinator.beginDirectDictation()
        #expect(pins == [target.id])
        await fixture.coordinator.cancel()
        #expect(clears == [target.id])
    }

    @Test
    func panelCloseAwaitsCoordinatorCleanupBeforeReturningToIdle() async throws {
        let process = ApplicationProcessIdentity(
            processIdentifier: 43,
            bundleIdentifier: "com.openai.codex",
            bundleURL: URL(fileURLWithPath: "/Applications/Codex.app"),
            incarnation: UUID(),
            launchDate: Date(timeIntervalSince1970: 2)
        )
        let target = ApplicationTargetCapture(
            process: process,
            identityRevision: 1,
            captureRevision: 1,
            source: .scribeAccessibility,
            displayName: "Codex"
        )
        let fixture = ScribeCoordinatorFixture(applicationTarget: target)
        var clears: [UUID] = []
        fixture.coordinator.onTargetClear = { clears.append($0) }
        try await fixture.coordinator.beginDirectDictation()

        await fixture.coordinator.dismissPanel()

        #expect(fixture.coordinator.state == .idle)
        #expect(clears == [target.id])
        #expect(fixture.context.clearedCaptureIDs.count == 1)
    }
}

@MainActor
private final class RecoverableMemorySpy: PersistentMemoryLifecycleSpy, InterruptedDocumentDraftServing {
    var simulateInterruption = false
    private(set) var pausedDraft: PausedDraftHandle?
    var heldID: UUID? { pausedDraft?.id }
    func holdIfInterrupted(_ draft: InterruptedDocumentDraft, capture: ScribeContextSnapshot) -> Date? {
        guard simulateInterruption, let deadline = draft.recoveryDeadline(at: .now) else { return nil }
        pausedDraft = .init(id: draft.request.id, expiresAt: deadline)
        return deadline
    }

    func discardPausedDraft(requestID: UUID) {
        if heldID == requestID { pausedDraft = nil }
    }

    func recover(actionID: UUID, capture: ScribeContextSnapshot) -> InterruptedDocumentDraft? {
        let speech = "Draft an update for the client."
        guard let facts = try? draftFacts(for: speech, actionID: actionID, capture: capture,
                                          destination: .legacyLocal) else { return nil }
        return .init(request: .directDictation(processedDictation: speech),
                     text: "Nila, can you share an update?", facts: facts)
    }
}

@MainActor
private class PersistentMemoryLifecycleSpy: ComposePersistentMemoryContextServing {
    private let audio: StubAudioCaptureService
    var acceptsExplicitSaves = true
    private(set) var microphoneWasLiveAtBegin = false
    private(set) var prepared: ScribePersistentMemorySaveProposal?
    private(set) var confirmed: ScribePersistentMemorySaveProposal?
    private(set) var confirmationCount = 0
    private(set) var clearedActionIDs: [UUID] = []
    private(set) var forgotten = false
    var savedFacts: [ScribeSessionMemoryRecord] = []
    var permitsLocalDraftUse = false
    private let localUseRevision = UUID()
    private(set) var draftFactsCallCount = 0
    private(set) var boundActionID: UUID?

    init(audio: StubAudioCaptureService) { self.audio = audio }

    func seedSavedFact(_ text: String, lifetime: TimeInterval = 30 * 24 * 60 * 60) {
        let now = Date.now
        savedFacts.append(.init(
            id: UUID(), scopeKey: ScribeConversationMemoryKey(opaqueValue: "synthetic-memory-scope"),
            text: text, topics: ["general"], provenance: .explicitUser(statementID: UUID()),
            origin: .init(actionID: UUID(), captureID: UUID()),
            createdAt: now, expiresAt: now.addingTimeInterval(lifetime),
            supersedesRecordID: nil
        ))
    }

    func begin(actionID: UUID, capture: ScribeContextSnapshot) -> Bool {
        microphoneWasLiveAtBegin = audio.startCount > 0
        if acceptsExplicitSaves { boundActionID = actionID }
        return acceptsExplicitSaves
    }

    func rebindAction(
        from oldActionID: UUID, to newActionID: UUID,
        capture: ScribeContextSnapshot
    ) -> Bool {
        guard acceptsExplicitSaves, boundActionID == oldActionID else { return false }
        boundActionID = newActionID
        return true
    }

    func prepareSaveExplicitFact(
        _ text: String, actionID: UUID, capture: ScribeContextSnapshot
    ) throws -> ScribePersistentMemorySaveProposal {
        guard acceptsExplicitSaves else { throw ComposePersistentMemoryRuntimeError.unavailable }
        let scopeKey = ScribeConversationMemoryKey(opaqueValue: "synthetic-memory-scope")
        let now = Date.now
        let proposal = ScribePersistentMemorySaveProposal(
            token: .init(id: UUID(), storeID: UUID(), storeIncarnation: UUID(),
                         revision: 0, scopeKey: scopeKey),
            record: .init(
                id: UUID(), scopeKey: scopeKey, text: text, topics: ["general"],
                provenance: .explicitUser(statementID: UUID()),
                origin: .init(actionID: actionID, captureID: capture.id),
                createdAt: now, expiresAt: now.addingTimeInterval(30 * 24 * 60 * 60),
                supersedesRecordID: nil
            )
        )
        prepared = proposal
        return proposal
    }

    func completeSave(
        _ proposal: ScribePersistentMemorySaveProposal,
        decision: ScribePersistentMemorySaveDecision,
        actionID: UUID, capture: ScribeContextSnapshot
    ) throws {
        guard acceptsExplicitSaves, decision == .confirmedByUser,
              prepared == proposal,
              proposal.record.origin.actionID == actionID,
              proposal.record.origin.captureID == capture.id else {
            throw ComposePersistentMemoryRuntimeError.noCurrentAction
        }
        confirmed = proposal
        confirmationCount += 1
    }

    func prepareCorrection(
        oldFact: String, newFact: String, actionID: UUID, capture: ScribeContextSnapshot
    ) throws -> (previous: ScribeSessionMemoryRecord, proposal: ScribePersistentMemorySaveProposal) {
        guard let previous = savedFacts.first(where: { $0.text == oldFact }) else {
            throw ScribePersistentMemoryError.invalidCorrection
        }
        let proposal = try prepareSaveExplicitFact(newFact, actionID: actionID, capture: capture)
        return (previous, proposal)
    }

    func inspect(actionID: UUID, capture: ScribeContextSnapshot) throws -> [ScribeSessionMemoryRecord] {
        guard acceptsExplicitSaves else { throw ComposePersistentMemoryRuntimeError.unavailable }
        return savedFacts
    }

    func draftFacts(
        for spokenRequest: String, actionID: UUID, capture: ScribeContextSnapshot,
        destination: ScribeEgressDestination
    ) throws -> ComposeSessionMemoryDraftFacts? {
        draftFactsCallCount += 1
        guard acceptsExplicitSaves, permitsLocalDraftUse,
              destination == .legacyLocal else { return nil }
        let relevant = ComposeSessionMemoryRelevance.select(savedFacts, for: spokenRequest)
        guard !relevant.isEmpty else { return nil }
        return .init(records: relevant, kind: .saved, localUseRevision: localUseRevision)
    }

    func prepareForgetCurrentDocument(
        matching fact: String?, actionID: UUID, capture: ScribeContextSnapshot
    ) throws -> ScribePersistentMemoryForgetProposal {
        guard acceptsExplicitSaves, fact == nil else { throw ComposePersistentMemoryRuntimeError.unavailable }
        return .init(token: .init(
            id: UUID(), storeID: UUID(), storeIncarnation: UUID(), revision: 0,
            scopeKey: ScribeConversationMemoryKey(opaqueValue: "synthetic-memory-scope")
        ), activeFactCount: savedFacts.count)
    }

    func confirmForgetCurrentDocument(
        _ proposal: ScribePersistentMemoryForgetProposal,
        actionID: UUID, capture: ScribeContextSnapshot
    ) throws {
        guard acceptsExplicitSaves else { throw ComposePersistentMemoryRuntimeError.unavailable }
        savedFacts.removeAll()
        forgotten = true
    }

    func clear(actionID: UUID?) {
        if let actionID { clearedActionIDs.append(actionID) }
        if actionID == nil || actionID == boundActionID { boundActionID = nil }
        prepared = nil
    }
}

@MainActor
private final class SessionMemoryLifecycleSpy: ComposeSessionMemoryContextServing {
    private let audio: StubAudioCaptureService
    private(set) var startedActionID: UUID?
    private(set) var microphoneWasLiveAtBegin = false
    private(set) var clearedActionIDs: [UUID] = []
    var acceptsExplicitCommands = false
    var draftFactsToReturn: ComposeSessionMemoryDraftFacts?
    var draftFactsError: ComposeSessionMemoryContextError?
    private(set) var draftFactsCallCount = 0
    private(set) var performedCommand: ComposeSessionMemoryCommand?
    private(set) var performedNotice: ComposeSessionMemoryNotice?
    private(set) var chosenDraftSelections: [ScribeSessionMemoryDraftSelection] = []

    init(audio: StubAudioCaptureService) { self.audio = audio }

    func begin(actionID: UUID, capture: ScribeContextSnapshot, destination: ScribeEgressDestination) {
        startedActionID = actionID
        microphoneWasLiveAtBegin = audio.startCount > 0
    }

    func rebindAction(
        from oldActionID: UUID, to newActionID: UUID,
        capture: ScribeContextSnapshot, destination: ScribeEgressDestination
    ) -> Bool {
        guard destination == .legacyLocal, startedActionID == oldActionID else { return false }
        startedActionID = newActionID
        return true
    }

    func draftFacts(
        for spokenRequest: String, actionID: UUID, capture: ScribeContextSnapshot,
        destination: ScribeEgressDestination
    ) throws -> ComposeSessionMemoryDraftFacts? {
        draftFactsCallCount += 1
        if let draftFactsError { throw draftFactsError }
        return destination == .legacyLocal ? draftFactsToReturn : nil
    }

    func clear(actionID: UUID?) {
        if let actionID { clearedActionIDs.append(actionID) }
    }

    func rememberChosenDraft(
        _ text: String, draftID: UUID, selection: ScribeSessionMemoryDraftSelection,
        actionID: UUID, capture: ScribeContextSnapshot, destination: ScribeEgressDestination
    ) -> Bool {
        chosenDraftSelections.append(selection)
        return true
    }

    func perform(
        _ command: ComposeSessionMemoryCommand, actionID: UUID,
        capture: ScribeContextSnapshot, destination: ScribeEgressDestination
    ) throws -> ComposeSessionMemoryNotice {
        guard acceptsExplicitCommands, destination == .legacyLocal else {
            throw ComposeSessionMemoryContextError.unavailable
        }
        performedCommand = command
        let notice = ComposeSessionMemoryNotice(
            requestID: actionID, title: "Remembered for this session", detail: "Saved locally"
        )
        performedNotice = notice
        return notice
    }
}

@MainActor
private final class ScribeCoordinatorFixture {
    let arbiter = VoiceSessionArbiter()
    let context: StubScribeContextService
    let audio = StubAudioCaptureService()
    let permissions = DictationPermissionsFake()
    let engine: any TranscriptionEngine
    let coordinator: ScribeCoordinator

    init(
        providerResponses: [MockScribeProvider.Response] = [.success("Draft")],
        provider: (any ScribeProvider)? = nil,
        providerActionResolver: (@MainActor () async throws -> ScribeProviderActionSnapshot)? = nil,
        selectedText: String = "Selected context",
        bundleIdentifier: String = "com.apple.TextEdit",
        recognitionSignature: TargetRecognitionSignature? = nil,
        selectedTextContext: (any ComposeSelectedTextContextServing)? = nil,
        personalizationStore: PersonalizationStore = PersonalizationStore(),
        environmentRecognizer: WritingEnvironmentRecognizer = WritingEnvironmentRecognizer(),
        applicationGuidanceResolver: @escaping @MainActor (ApplicationTargetCapture, TargetRecognitionSignature?) -> ResolvedScribeGuidance? = { _, _ in nil },
        writingEnvironmentPreferences: @escaping () -> WritingEnvironmentPreferenceLoadResult = { .absent },
        globalWritingDefaults: @escaping () -> ComposeGlobalWritingDefaults = { .init() },
        applicationWritingDefaults: @escaping @MainActor (ApplicationTargetCapture) -> [ComposeWritingPreferenceValue] = { _ in [] },
        providerDispatchAuthorization: @escaping @MainActor (ScribeProviderActionSnapshot) async -> Bool = { _ in true },
        engine: (any TranscriptionEngine)? = nil,
        generationTimeout: Duration = .seconds(5),
        generationSoftWait: Duration = .seconds(8),
        applicationTarget: ApplicationTargetCapture? = nil,
        performanceRecorder: ScribePerformanceRecorder? = nil,
        noSpeechFeedbackDuration: Duration = .milliseconds(1500)
    ) {
        context = StubScribeContextService(
            selectedText: selectedText,
            bundleIdentifier: bundleIdentifier,
            recognitionSignature: recognitionSignature,
            applicationTarget: applicationTarget
        )
        self.engine = engine ?? StubScribeTranscriptionEngine(text: "Spoken request")
        coordinator = ScribeCoordinator(
            audioCaptureService: audio,
            recordingPermissions: permissions,
            transcriptionEngine: self.engine,
            provider: provider ?? MockScribeProvider(responses: providerResponses),
            providerActionResolver: providerActionResolver,
            contextService: context,
            sessionArbiter: arbiter,
            selectedTextContext: selectedTextContext,
            personalizationStore: personalizationStore,
            environmentRecognizer: environmentRecognizer,
            applicationGuidanceResolver: applicationGuidanceResolver,
            writingEnvironmentPreferences: writingEnvironmentPreferences,
            globalWritingDefaults: globalWritingDefaults,
            applicationWritingDefaults: applicationWritingDefaults,
            providerDispatchAuthorization: providerDispatchAuthorization,
            performanceRecorder: performanceRecorder,
            generationTimeout: generationTimeout,
            generationSoftWait: generationSoftWait,
            noSpeechFeedbackDuration: noSpeechFeedbackDuration
        )
    }
}

private struct CoordinatorPerformanceClock: ScribePerformanceClock {
    func nowNanoseconds() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
}

@MainActor
private final class AdaptiveRuntimeFixture {
    let suite: String
    let defaults: UserDefaults
    let notificationCenter = NotificationCenter()
    let gateStore: AdaptiveScribeFeatureGateStore
    let monitor: AdaptiveScribeReaderMonitor

    init() throws {
        suite = "CadenceTests.AdaptiveRuntime.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
        let providerStore = ScribeProviderLibraryStore(defaults: defaults, key: "provider")
        let appStore = ApplicationConfigurationStore(defaults: defaults, key: "apps")
        let presetStore = ScribePresetCatalogStateStore(defaults: defaults, key: "presets")
        let settingsStore = SettingsPresentationStore(defaults: defaults, key: "settings")
        gateStore = AdaptiveScribeFeatureGateStore(defaults: defaults, key: "gates")
        let markers = AdaptiveScribeMigrationMarkerStore(defaults: defaults, keyPrefix: "markers")
        let configuration = try ScribeProviderLibraryConfiguration(
            id: UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!,
            kind: .openAIDirect,
            displayName: "OpenAI",
            normalizedOrigin: "https://api.openai.com",
            baseURL: URL(string: "https://api.openai.com")!,
            requestURL: URL(string: "https://api.openai.com/v1/responses")!,
            selectedModelID: "gpt-test",
            catalogID: nil,
            disclosureVersion: 2,
            acceptedAt: Date(timeIntervalSince1970: 10),
            lastValidatedAt: Date(timeIntervalSince1970: 20),
            credentialReference: .init(rawValue: "credential"),
            isEnabled: true
        )
        try providerStore.save(.init(
            revision: 1,
            configurations: [configuration],
            activeConfigurationID: configuration.id
        ))
        try appStore.save(.init(revision: 1, configurations: []))
        try presetStore.save(.generalNeutral)
        try settingsStore.save(.init(selectedCategory: .general, isAdvancedExpanded: false))
        try gateStore.save(.allEnabled)
        for domain in AdaptiveScribeMigrationDomain.allCases { try markers.markComplete(domain) }
        monitor = AdaptiveScribeReaderMonitor(
            defaults: defaults,
            notificationCenter: notificationCenter,
            readerService: AdaptiveScribeLiveReaderService(
                providerStore: providerStore,
                applicationStore: appStore,
                presetStore: presetStore,
                settingsStore: settingsStore,
                featureGateStore: gateStore,
                markerStore: markers,
                polishedDictationRuntimeAvailable: true
            )
        )
    }

    func cleanUp() {
        defaults.removePersistentDomain(forName: suite)
    }
}

private actor ControllableScribeEngine: TranscriptionEngine {
    private let suspendsStart: Bool
    private let suspendsFinish: Bool
    private let suspendsCancel: Bool
    private var startContinuation: CheckedContinuation<Void, Never>?
    private var finishContinuation: CheckedContinuation<Void, Never>?
    private var cancelContinuation: CheckedContinuation<Void, Never>?
    private(set) var startCount = 0
    private(set) var finishCount = 0

    init(suspendsStart: Bool = false, suspendsFinish: Bool = false, suspendsCancel: Bool = false) {
        self.suspendsStart = suspendsStart
        self.suspendsFinish = suspendsFinish
        self.suspendsCancel = suspendsCancel
    }

    func updateConfiguration(_ configuration: TranscriptionConfiguration) async throws {}
    func isPrepared() async -> Bool { true }
    func prepare() async throws {}
    func startSession() async throws {
        startCount += 1
        if suspendsStart {
            await withCheckedContinuation { startContinuation = $0 }
        }
    }
    func appendAudio(_ chunk: AudioChunk) async {}
    func previewTranscript() async -> PreviewTranscript? { nil }
    func finishSession(metrics: AudioCaptureSessionMetrics) async throws -> FinalTranscript {
        finishCount += 1
        if suspendsFinish {
            await withCheckedContinuation { finishContinuation = $0 }
        }
        return FinalTranscript(rawText: "Spoken request", cleanedText: "Spoken request", duration: metrics.duration)
    }
    func cancelSession() async {
        if suspendsCancel { await withCheckedContinuation { cancelContinuation = $0 } }
    }
    func statusSummary() async -> String { "Ready" }

    func waitForStartCount(_ expected: Int) async {
        while startCount < expected { await Task.yield() }
    }

    func waitForFinishCount(_ expected: Int) async {
        while finishCount < expected { await Task.yield() }
    }

    func resumeStart() {
        startContinuation?.resume()
        startContinuation = nil
    }

    func resumeFinish() {
        finishContinuation?.resume()
        finishContinuation = nil
    }

    func waitForCancel() async { while cancelContinuation == nil { await Task.yield() } }
    func resumeCancel() { cancelContinuation?.resume(); cancelContinuation = nil }
}

@MainActor
private final class StubScribeContextService: ScribeContextServing {
    var simulatesFinalCursor = false
    func observedInsertionProgress(for capture: ScribeContextSnapshot) -> Bool {
        simulatesFinalCursor && !insertedTexts.isEmpty
    }
    private let selectedText: String
    private let bundleIdentifier: String
    private let recognitionSignature: TargetRecognitionSignature?
    private let applicationTarget: ApplicationTargetCapture
    var shouldVerify = true
    var reviewControlFocusAllowed = false
    var insertionError: Error?
    var simulatedProgress: [Int] = []
    var beforeProgress: ((Int) -> Void)?
    var afterPosting: (() -> Void)?
    private(set) var observedProgress: [Int] = []
    var beforeSelectedTextPreflight: (() -> Void)?
    var waitBeforePreflight: (@MainActor () async -> Void)?
    var suspendInsertion = false
    private var insertionStartContinuation: CheckedContinuation<Void, Never>?
    private var insertionGate: CheckedContinuation<Void, Never>?
    private(set) var clearedCaptureIDs: [UUID] = []
    private(set) var insertedTexts: [String] = []
    private(set) var discardPreparedTargetCount = 0
    private(set) var captureCount = 0
    private(set) var verificationCount = 0
    private(set) var contextRestoreCount = 0

    init(
        selectedText: String,
        bundleIdentifier: String,
        recognitionSignature: TargetRecognitionSignature?,
        applicationTarget: ApplicationTargetCapture? = nil
    ) {
        self.selectedText = selectedText
        self.bundleIdentifier = bundleIdentifier
        self.recognitionSignature = recognitionSignature
        self.applicationTarget = applicationTarget ?? ApplicationTargetCapture(
            process: ApplicationProcessIdentity(
                processIdentifier: 42,
                bundleIdentifier: bundleIdentifier,
                bundleURL: bundleIdentifier == ComposeTextEditApplicationIdentity.bundleIdentifier
                    ? ComposeTextEditApplicationIdentity.bundleURL
                    : URL(fileURLWithPath: "/Applications/Test.app"),
                incarnation: UUID(),
                launchDate: Date(timeIntervalSince1970: 1)
            ),
            identityRevision: 1,
            captureRevision: 1,
            source: .scribeAccessibility,
            displayName: "Test"
        )
    }

    var beforePreparation: (@MainActor () async throws -> Void)?
    func prepareTarget() async throws { try await beforePreparation?() }

    func capture() throws -> ScribeContextSnapshot {
        captureCount += 1
        let captureID = captureCount == 1 ? applicationTarget.id : UUID()
        let boundApplicationTarget = ApplicationTargetCapture(
            id: captureID, process: applicationTarget.process,
            identityRevision: applicationTarget.identityRevision,
            captureRevision: applicationTarget.captureRevision,
            capturedAt: applicationTarget.capturedAt,
            source: applicationTarget.source,
            displayName: applicationTarget.displayName
        )
        return ScribeContextSnapshot(
            id: captureID,
            target: ScribeTargetIdentity(processIdentifier: 42, bundleIdentifier: bundleIdentifier),
            scope: .none,
            selectedText: "",
            verificationToken: "window-a",
            recognitionSignature: recognitionSignature,
            applicationTarget: boundApplicationTarget
        )
    }

    func restoreTargetForContextRefresh(_ capture: ScribeContextSnapshot) async throws {
        contextRestoreCount += 1
        guard shouldVerify else { throw ScribeContextError.targetChanged }
    }

    func verifyTarget(for capture: ScribeContextSnapshot) throws -> Bool {
        verificationCount += 1
        guard shouldVerify else { throw ScribeContextError.targetChanged }
        return true
    }

    func verifyTargetAllowingComposeReviewFocus(for capture: ScribeContextSnapshot) throws -> Bool {
        verificationCount += 1
        guard shouldVerify || reviewControlFocusAllowed else {
            throw ScribeContextError.targetChanged
        }
        return true
    }

    func insert(_ text: String, for capture: ScribeContextSnapshot) async throws -> Bool {
        guard try verifyTarget(for: capture) else { return false }
        if suspendInsertion {
            await withCheckedContinuation { continuation in
                insertionGate = continuation
                insertionStartContinuation?.resume()
                insertionStartContinuation = nil
            }
        }
        if let insertionError { throw insertionError }
        insertedTexts.append(text)
        return true
    }

    func waitForInsertionStart() async {
        if insertionGate != nil { return }
        await withCheckedContinuation { insertionStartContinuation = $0 }
    }

    func resumeInsertion() {
        insertionGate?.resume()
        insertionGate = nil
    }

    func insert(_ text: String, for capture: ScribeContextSnapshot,
                selectedTextPreflight: @escaping @MainActor () async -> Bool,
                checkingProgress: (@MainActor (Int) async -> Bool)?) async throws -> Bool {
        guard try verifyTarget(for: capture) else { return false }
        await waitBeforePreflight?()
        beforeSelectedTextPreflight?()
        guard await selectedTextPreflight() else { throw ScribeContextError.selectionChanged }
        for posted in simulatedProgress {
            observedProgress.append(posted)
            beforeProgress?(posted)
            if let checkingProgress, !(await checkingProgress(posted)) {
                throw GuardedTextInsertionError.uncertainPartialInsertion
            }
        }
        let inserted = try await insert(text, for: capture)
        afterPosting?()
        return inserted
    }

    func clear(_ capture: ScribeContextSnapshot) {
        clearedCaptureIDs.append(capture.id)
    }

    func discardPreparedTarget() { discardPreparedTargetCount += 1 }
}

private final class StubAudioCaptureService: AudioCaptureServing, CaptureInterruptionObserving {
    var interrupt: (@Sendable () -> Void)?
    func observeCaptureInterruption(_ handler: @escaping @Sendable () -> Void) {
        interrupt = handler
    }

    var chunkCount = 1
    var silentTap = false
    var flatInput = false
    private(set) var stopCount = 0
    private(set) var isCapturing = false
    private(set) var startCount = 0

    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) throws {
        startCount += 1
        isCapturing = true
        for _ in 0..<chunkCount {
            chunkHandler(AudioChunk(samples: [0.1], frameCount: 1, sampleRate: 16_000), 0.1)
        }
    }

    func stopCapture() -> AudioCaptureSessionMetrics {
        isCapturing = false
        stopCount += 1
        if flatInput {
            return .init(duration: 6, frameCount: 96_000, sampleRate: 16_000,
                         speechDetected: false, speechFrameCount: 0, peakLevel: 0)
        }
        if silentTap {
            return .init(duration: 0.25, frameCount: 4_000, sampleRate: 16_000,
                         speechDetected: false, speechFrameCount: 0, peakLevel: 0.06)
        }
        return AudioCaptureSessionMetrics(
            duration: 1,
            frameCount: 16_000,
            sampleRate: 16_000,
            speechDetected: true,
            speechFrameCount: 16_000,
            peakLevel: 0.5
        )
    }
}

private actor StubScribeTranscriptionEngine: TranscriptionEngine {
    let text: String
    let failure: WhisperEngineError?

    init(text: String, failure: WhisperEngineError? = nil) {
        self.text = text
        self.failure = failure
    }
    func updateConfiguration(_ configuration: TranscriptionConfiguration) async throws {}
    func isPrepared() async -> Bool { true }
    func prepare() async throws {}
    func startSession() async throws {}
    func appendAudio(_ chunk: AudioChunk) async {}
    func previewTranscript() async -> PreviewTranscript? { nil }
    func finishSession(metrics: AudioCaptureSessionMetrics) async throws -> FinalTranscript {
        if let failure { throw failure }
        return FinalTranscript(rawText: text, cleanedText: text, duration: metrics.duration)
    }
    func cancelSession() async {}
    func statusSummary() async -> String { "Ready" }
}

private actor SuspendedDispatchAuthorization {
    private let result: Bool
    private var entered = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var resumeContinuation: CheckedContinuation<Void, Never>?

    init(result: Bool = true) { self.result = result }

    func authorize() async -> Bool {
        entered = true
        let waiters = entryWaiters
        entryWaiters.removeAll()
        waiters.forEach { $0.resume() }
        await withCheckedContinuation { resumeContinuation = $0 }
        return result
    }

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { entryWaiters.append($0) }
    }

    func resume() {
        resumeContinuation?.resume()
        resumeContinuation = nil
    }
}

private actor SuspendedSelectedRewriteProvider: ScribeProvider {
    func pendingMessageContains(_ phrase: String) -> Bool {
        pending?.0.input.userMessage.contains(phrase) == true
    }

    nonisolated let capabilities = ScribeProviderCapabilities.mock
    private var pending: (ScribeProviderRequest, CheckedContinuation<ScribeResult, Never>)?
    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        await withCheckedContinuation { pending = (request, $0) }
    }
    func waitForRequest() async { while pending == nil { await Task.yield() } }
    func complete() {
        guard let (request, continuation) = pending else { return }
        pending = nil
        continuation.resume(returning: .init(requestID: request.id, text: "Shorter draft.", binding: request.resultBinding))
    }
}

private actor CapturingScribeProvider: ScribeProvider {
    nonisolated let capabilities = ScribeProviderCapabilities.mock
    private(set) var requests: [ScribeProviderRequest] = []
    let resultText: String

    init(resultText: String) { self.resultText = resultText }

    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        requests.append(request)
        return ScribeResult(requestID: request.id, text: resultText, binding: request.resultBinding)
    }
}

private struct WrongIdentityScribeProvider: ScribeProvider {
    let capabilities = ScribeProviderCapabilities.mock

    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        ScribeResult(requestID: UUID(), text: "Wrong authority")
    }
}

private struct MismatchedBindingScribeProvider: ScribeProvider {
    let capabilities = ScribeProviderCapabilities.mock

    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        let expected = try #require(request.resultBinding)
        return ScribeResult(
            requestID: request.id,
            text: "Wrong attempt",
            binding: .init(
                requestID: expected.requestID,
                actionRevision: expected.actionRevision,
                attemptRevision: expected.attemptRevision + 1,
                providerKind: expected.providerKind,
                modelID: expected.modelID
            )
        )
    }
}

private struct UnexpectedCancellationScribeProvider: ScribeProvider {
    let capabilities = ScribeProviderCapabilities.mock

    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        throw CancellationError()
    }
}

private struct NonCooperativeScribeProvider: ScribeProvider {
    let capabilities = ScribeProviderCapabilities.mock

    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
                continuation.resume(returning: ScribeResult(
                    requestID: request.id,
                    text: "Late ignored result",
                    binding: request.resultBinding
                ))
            }
        }
    }
}

private actor CrossActionLateCompletionProvider: ScribeProvider {
    nonisolated let capabilities = ScribeProviderCapabilities.mock
    private var requestCount = 0
    private var firstRequestWaiters: [CheckedContinuation<Void, Never>] = []
    private var firstResultContinuation: CheckedContinuation<ScribeResult, Never>?

    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        requestCount += 1
        guard requestCount == 1 else {
            return ScribeResult(
                requestID: request.id,
                text: "New action draft",
                binding: request.resultBinding
            )
        }

        let waiters = firstRequestWaiters
        firstRequestWaiters.removeAll()
        waiters.forEach { $0.resume() }
        return await withCheckedContinuation { continuation in
            firstResultContinuation = continuation
        }
    }

    func waitForFirstRequest() async {
        guard requestCount == 0 else { return }
        await withCheckedContinuation { firstRequestWaiters.append($0) }
    }

    func completeFirstRequest() {
        guard let firstResultContinuation else { return }
        firstResultContinuation.resume(returning: ScribeResult(
            requestID: UUID(),
            text: "Late old action draft"
        ))
        self.firstResultContinuation = nil
    }
}

private actor FailingRetryScribeProvider: ScribeProvider {
    nonisolated let capabilities = ScribeProviderCapabilities.mock
    private var attempts = 0

    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        attempts += 1
        guard attempts == 1 else { throw ScribeProviderError.offline }
        return ScribeResult(
            requestID: request.id,
            text: "Initial polished draft",
            binding: request.resultBinding
        )
    }
}

private actor RefinementSequenceEngine: TranscriptionEngine {
    private var texts: [String]
    private let suspendsSecondStart: Bool
    private var startCount = 0
    private var startContinuation: CheckedContinuation<Void, Never>?
    init(texts: [String], suspendsSecondStart: Bool = false) {
        self.texts = texts
        self.suspendsSecondStart = suspendsSecondStart
    }
    func updateConfiguration(_ configuration: TranscriptionConfiguration) async throws {}
    func isPrepared() async -> Bool { true }
    func prepare() async throws {}
    func startSession() async throws {
        startCount += 1
        if suspendsSecondStart && startCount == 2 {
            await withCheckedContinuation { startContinuation = $0 }
        }
    }
    func appendAudio(_ chunk: AudioChunk) async {}
    func previewTranscript() async -> PreviewTranscript? { nil }
    func finishSession(metrics: AudioCaptureSessionMetrics) async throws -> FinalTranscript {
        let text = texts.isEmpty ? "" : texts.removeFirst()
        return FinalTranscript(rawText: text, cleanedText: text, duration: metrics.duration)
    }
    func cancelSession() async {}
    func statusSummary() async -> String { "Ready" }
    func waitUntilStartSuspended() async {
        while startContinuation == nil { await Task.yield() }
    }
    func resumeStart() {
        startContinuation?.resume()
        startContinuation = nil
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
private struct SignedReopenFixtureKey: ScribePersistentMemorySecurityBackend {
    // A fixed, disposable fixture value. No real Keychain operation is available.
    func copy(_ query: [String: Any]) -> ScribePersistentMemorySecurityDataResult {
        .init(status: errSecSuccess, data: Data(repeating: 91, count: 32))
    }
    func add(_ attributes: [String: Any]) -> OSStatus { errSecDuplicateItem }
    func delete(_ query: [String: Any]) -> OSStatus { errSecInteractionNotAllowed }
    func randomKeyData() -> ScribePersistentMemorySecurityDataResult {
        .init(status: errSecInteractionNotAllowed, data: nil)
    }
}

@available(macOS 26.0, *)
private actor RecordedLocalRevisionProvider: ScribeProvider {
    nonisolated let capabilities: ScribeProviderCapabilities = [.semanticGeneration, .cancellation]
    private(set) var requests: [ScribeProviderRequest] = []
    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        requests.append(request)
        return try await FoundationModelsScribeProvider().generate(request)
    }
}

@available(macOS 26.0, *)
private actor PilotRepairProvider: ScribeProvider {
    nonisolated let capabilities: ScribeProviderCapabilities = [.semanticGeneration, .cancellation]
    private(set) var requests: [ScribeProviderRequest] = []
    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        requests.append(request)
        if requests.count == 1 {
            return ScribeResult(
                requestID: request.id, text: "Nila, Thursday is confirmed. rejected-output",
                binding: request.resultBinding
            )
        }
        guard requests.count == 2, request.input.preparedDraft == nil else { throw ScribeProviderError.invalidResult }
        return try await FoundationModelsScribeProvider().generate(request)
    }
}
#endif

private actor DelayedProviderFixture: ScribeProvider {
    nonisolated let capabilities = ScribeProviderCapabilities.mock
    private let failure: ScribeProviderFailure
    private(set) var count = 0
    init(failure: ScribeProviderFailure) { self.failure = failure }
    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        count += 1
        if count == 1 { throw failure }
        return .init(requestID: request.id, text: "Retry by hand", binding: request.resultBinding)
    }
}

private actor PausedCorrectionRepair: ScribeProvider {
    nonisolated let capabilities = ScribeProviderCapabilities.mock
    private(set) var requests = [ScribeProviderRequest]()
    private var gate: CheckedContinuation<Void, Never>?
    var waiting: Bool { gate != nil }
    private var released = false
    func release() { released = true; gate?.resume(); gate = nil }
    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        requests.append(request)
        switch requests.count {
        case 1: return .init(requestID: request.id, text: "Mira, Tuesday. Spend at most $650. rejected-proposal.",
                             binding: request.resultBinding)
        case 2: throw ScribeProviderError.timedOut
        case 3:
            if !released { await withCheckedContinuation { gate = $0 } }
            return .init(requestID: request.id, text: "Mira, the call is Friday. Spend at most $650.",
                         binding: request.resultBinding)
        default: throw ScribeProviderError.invalidResult
        }
    }
}

private actor RefinementSequenceProvider: ScribeProvider {
    nonisolated let capabilities = ScribeProviderCapabilities.mock
    private var outputs: [String]
    private(set) var requests: [ScribeProviderRequest] = []
    private var hook: (@MainActor @Sendable () -> Void)?
    func beforeFirstResult(_ action: @escaping @MainActor @Sendable () -> Void) { hook = action }
    private let timeoutOnAttempt: Int?
    init(outputs: [String], timeoutOnAttempt: Int? = nil) {
        self.outputs = outputs
        self.timeoutOnAttempt = timeoutOnAttempt
    }
    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        if requests.isEmpty { await hook?() }
        requests.append(request)
        if requests.count == timeoutOnAttempt { throw ScribeProviderError.timedOut }
        guard !outputs.isEmpty else { throw ScribeProviderError.offline }
        return ScribeResult(requestID: request.id, text: outputs.removeFirst(), binding: request.resultBinding)
    }
}

private actor SuspendedRefinementProvider: ScribeProvider {
    nonisolated let capabilities = ScribeProviderCapabilities.mock
    private var count = 0
    private var pending: (ScribeProviderRequest, CheckedContinuation<ScribeResult, Never>)?
    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        count += 1
        if count == 2 {
            return await withCheckedContinuation { pending = (request, $0) }
        }
        return ScribeResult(requestID: request.id, text: count == 1 ? "Initial draft" : "Newer accepted draft", binding: request.resultBinding)
    }
    func waitForSuspendedRequest() async {
        while pending == nil { await Task.yield() }
    }
    func completeSuspendedRequest() {
        guard let (request, continuation) = pending else { return }
        pending = nil
        continuation.resume(returning: .init(requestID: request.id, text: "Stale refinement", binding: request.resultBinding))
    }
}

private actor SuspendedMemoryDraftProvider: ScribeProvider {
    nonisolated let capabilities = ScribeProviderCapabilities.mock
    private var pending: (ScribeProviderRequest, CheckedContinuation<ScribeResult, Never>)?

    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        await withCheckedContinuation { pending = (request, $0) }
    }

    var hasPendingRequest: Bool { pending != nil }

    func waitForRequest() async {
        while pending == nil { await Task.yield() }
    }

    func complete() {
        guard let (request, continuation) = pending else { return }
        pending = nil
        continuation.resume(returning: .init(
            requestID: request.id, text: "Could you share an update on the refund?",
            binding: request.resultBinding
        ))
    }
}

private actor RefinementDispatchGate {
    private var count = 0
    private var continuation: CheckedContinuation<Void, Never>?
    func authorize() async -> Bool {
        count += 1
        if count == 2 { await withCheckedContinuation { continuation = $0 } }
        return true
    }
    func waitUntilSuspended() async {
        while continuation == nil { await Task.yield() }
    }
    func resume() {
        continuation?.resume()
        continuation = nil
    }
}

/// Only the Accessibility observation is simulated. The file identity, adapter,
/// encrypted store, consent checks and request compiler are production code.
@MainActor
private final class SavedDocumentReader: ScribeTextEditDocumentIdentityReading {
    var focused = true
    var trusted = true
    var elapsed: TimeInterval = 0
    var url: URL? {
        didSet { window = UUID() }
    }
    private var window = UUID()
    private let revision = UUID()

    func changeFileInCurrentWindow(to newURL: URL?) {
        let retained = window
        url = newURL
        window = retained
    }

    func capture(process: ApplicationProcessIdentity) -> ScribeTextEditDocumentObservation? {
        guard let url, let id = SystemScribeTextEditDocumentIdentityReader.stableDocumentID(
            documentURLString: url.absoluteString
        ) else { return nil }
        return .init(process: process, windowIncarnation: window,
                     navigationRevision: revision, documentID: id)
    }

    func refresh(for binding: ScribeConversationActionBinding) -> ScribeTextEditDocumentObservation? {
        capture(process: binding.process)
    }
}
