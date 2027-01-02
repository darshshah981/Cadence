import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Cadence

@MainActor
struct ShortcutFeedbackTests {
    @Test
    func remainderSelectionUsesExactOverlappingUnicodeBoundariesAndEightChoiceLimit() throws {
        let suffix = " e\u{301} 👩🏽‍💻\r\nTail"
        let text = "ababa" + suffix
        let preview = DictationRemainder.preview(after: "aba", in: text, occurrence: nil)
        #expect(preview.choices.map(\.id) == [3, 5])
        #expect(preview.result == .repeated)
        for (id, expected) in [(3, "ba" + suffix), (5, suffix)] {
            let answer = DictationRemainder.find(after: "aba", in: text, occurrence: id)
            guard case let .found(recovered) = answer else {
                Issue.record("An overlapping match was not selectable")
                return
            }
            #expect(recovered.utf8.elementsEqual(expected.utf8))
        }
        #expect(DictationRemainder.find(after: "é", in: text) == .missing)
        #expect(DictationRemainder.find(after: "e", in: text) == .missing)
        #expect(DictationRemainder.find(after: "\u{301}", in: text) == .missing)
        #expect(DictationRemainder.find(after: "👩🏽", in: text) == .missing)
        #expect(DictationRemainder.find(after: "e\u{301}", in: text) == .found(" 👩🏽‍💻\r\nTail"))
        #expect(DictationRemainder.find(after: "👩🏽‍💻", in: text) == .found("\r\nTail"))
        let eight = String(repeating: "👩🏽‍💻 ", count: 8) + "complete"
        let allowed = DictationRemainder.preview(after: "👩🏽‍💻", in: eight, occurrence: nil)
        let eighth = try #require(allowed.choices.last?.id)
        #expect(allowed.choices.count == 8)
        #expect(DictationRemainder.find(after: "👩🏽‍💻", in: eight, occurrence: eighth) == .found(" complete"))
        let many = eight + String(repeating: " 👩🏽‍💻", count: 20)
        let blocked = DictationRemainder.preview(after: "👩🏽‍💻", in: many, occurrence: eighth)
        #expect(blocked.choices.count == 9)
        #expect(blocked.result == .missing)
        #expect(DictationRemainder.find(after: "👩🏽‍💻", in: many, occurrence: eighth) == .missing)
    }

    @Test
    func privateRemainderCopyPreservesEveryCompetingClipboardOwner() throws {
        final class Publication: PasteboardPublication {
            enum Event { case none, afterClear, failedWrite }
            let board = NSPasteboard.withUniqueName()
            var event = Event.none
            var writes = 0
            var changeCount: Int { board.changeCount }
            func takeOver() {
                board.clearContents()
                #expect(board.setString("Competing owner", forType: .string))
            }
            func clearContents() -> Int {
                let claimed = board.clearContents()
                if event == .afterClear { takeOver() }
                return claimed
            }
            func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
                writes += 1
                if event == .failedWrite { takeOver(); return false }
                return board.writeObjects(objects)
            }
        }
        let publication = Publication()
        defer { publication.board.releaseGlobally() }
        let observer = NSPasteboard(name: publication.board.name)
        let writer = SystemTextPasteboardWriter(pasteboard: publication)
        let suffix = " e\u{301} 👩🏽‍💻\r\nRemain"
        let archive = TranscriptHistoryArchive(items: [])
        let start = ContinuousClock.now
        var history = TranscriptHistoryRetention(enabled: false)
        _ = history.route("ababa" + suffix, permit: nil, notice: .checkEditor, now: start)
        let source = InterruptedDictationSource.temporary(try #require(history.temporary?.id))
        func resolve(_ now: ContinuousClock.Instant) -> String? {
            source.remainder(after: "aba", occurrence: 5, archive: archive, retention: history, now: now)
        }
        var lookups = 0
        #expect(!TranscriptCopyCommit.copyResolved(using: writer) {
            lookups += 1
            if lookups == 2 { publication.takeOver() }
            return resolve(start)
        })
        #expect(lookups == 2 && publication.writes == 0)
        #expect(observer.string(forType: .string) == "Competing owner")
        let prior = observer.changeCount
        lookups = 0
        #expect(!TranscriptCopyCommit.copyResolved(using: writer) {
            lookups += 1
            return resolve(start + .seconds(lookups == 1 ? 119 : 120))
        })
        #expect(observer.changeCount == prior)
        publication.event = .afterClear
        #expect(!TranscriptCopyCommit.copyResolved(using: writer) { resolve(start) })
        #expect(publication.writes == 0)
        #expect(observer.string(forType: .string) == "Competing owner")
        publication.event = .failedWrite
        #expect(!TranscriptCopyCommit.copyResolved(using: writer) { resolve(start) })
        #expect(publication.writes == 1)
        #expect(observer.string(forType: .string) == "Competing owner")
        publication.event = .none
        #expect(TranscriptCopyCommit.copyResolved(using: writer) { resolve(start) })
        let recovered = try #require(observer.string(forType: .string))
        #expect(recovered.utf8.elementsEqual(suffix.utf8))
        #expect(publication.writes == 2)
    }

    @Test
    func clearingTheBoardCannotPublishARetiredSource() async {
        final class Publication: PasteboardPublication {
            var changeCount = 20
            var writes = 0
            var onClear: () -> Void = {}
            func clearContents() -> Int {
                changeCount += 1
                let claim = changeCount
                onClear()
                return claim
            }
            func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
                writes += 1
                return true
            }
        }
        let board = Publication()
        let writer = SystemTextPasteboardWriter(pasteboard: board)
        var current = true
        var confirmations = 0
        board.onClear = { current = false }
        let copied = TranscriptCopyCommit.copyCurrent("Temporary words", using: writer,
                                                       authorized: { current }) { confirmations += 1 }
        #expect(!copied && board.writes == 0 && confirmations == 0)

        board.onClear = { withUnsafeCurrentTask { $0?.cancel() } }
        let result = await Task { @MainActor in
            writer.replaceContents(with: "Cancelled", ifUnchangedSince: board.changeCount, authorized: { true })
        }.value
        #expect(result == .ownershipChanged && board.writes == 0)

        board.onClear = {}
        var checks = 0
        let changed = writer.replaceContents(with: "Stale", ifUnchangedSince: board.changeCount) {
            checks += 1
            if checks == 2 { board.changeCount += 1 }
            return true
        }
        #expect(changed == .ownershipChanged && board.writes == 0 && checks == 2)
        #expect(writer.replaceContents(with: "Current", ifUnchangedSince: board.changeCount) == .copied)
        #expect(board.writes == 1)
    }

    @Test
    func localRecordingMenuProtectsReviewsAndStopsOnlyTheDisplayedRecording() {
        func actions(_ state: ScribeSessionState, idle: Bool = true, local: Bool = false,
                     memory: Bool = false) -> [LocalRecordingMenuAction] {
            LocalRecordingMenuAction.available(in: state, canStart: idle, localRecording: local,
                                               memoryAvailable: memory)
        }
        let id = UUID()
        #expect(actions(.idle) == [.recordWords])
        #expect(actions(.idle, memory: true) == [.recordWords, .recordMemory])
        #expect(actions(.idle, idle: false).isEmpty)
        #expect(actions(.failed(requestID: nil, error: .offline)) == [.recordWords])
        #expect(actions(.failed(requestID: id, error: .offline)).isEmpty)
        #expect(actions(.reviewing(.init(requestID: id, text: "Keep this."))).isEmpty)
        let pending = LocalRecordingMenuAction.available(
            in: .idle, canStart: false, localRecording: false, memoryAvailable: false, starting: id
        )
        #expect(pending == [.cancelStart(id)] && !pending.contains(.cancelStart(UUID())))
        let recording = ScribeSessionState.listening(requestID: id)
        #expect(actions(recording, idle: false, local: true) == [.stop(id)])
        #expect(actions(recording, idle: false).isEmpty)
        #expect(!actions(.listening(requestID: UUID()), idle: false, local: true).contains(.stop(id)))
    }

    @Test
    func privateBoardRecoveryRequiresTheDisplayedRevisionAndAnExactEnding() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let writer = SystemTextPasteboardWriter(pasteboard: board)
        let observer = NSPasteboard(name: board.name)
        let model = HUDViewModel()
        model.reduceMotionProvider = { true }
        model.apply(.logoIdle)
        let prefix = "Meet Jo at noon.\n"
        let suffix = "Bring Jo the 👩🏽‍💻 notes."
        var item = TranscriptHistoryItem(text: prefix + suffix)
        item.deliveryNotice = .checkEditor
        item.stoppedAfterUTF16 = prefix.utf16.count
        var archive = TranscriptHistoryArchive(items: [item])
        let retained = TranscriptHistoryRetention(enabled: false)
        let source = InterruptedDictationSource.saved(item)
        model.updateCopyTarget(id: item.id, hasUnsentText: true, notice: .checkEditor)
        let target = try #require(model.copyTarget)
        var results: [Bool] = []
        model.onCopyRecovery = { [weak model] displayed, choice in
            guard let model else { return }
            let copied = HUDCopyLastAction.perform(history: archive.items, displayedID: displayed.id) { snapshot in
                TranscriptCopyCommit.copyResolved(using: writer) {
                    guard model.canCopy(choice, from: displayed), archive.containsCurrent(snapshot) else { return nil }
                    return choice == .full ? snapshot.text : snapshot.unsentText?.remainder
                }
            }
            results.append(copied)
        }
        model.requestCopy(.unsent, from: target)
        #expect(observer.string(forType: .string) == suffix)
        model.requestCopy(.full, from: target)
        #expect(observer.string(forType: .string) == prefix + suffix)
        #expect(results == [true, true])

        let preview = DictationRemainder.preview(after: "Jo", in: item.text, occurrence: nil)
        try #require(preview.result == .repeated && preview.choices.count == 2)
        let originalCount = observer.changeCount
        func manualCopy(_ occurrence: Int?) -> Bool {
            TranscriptCopyCommit.copyResolved(using: writer) {
                source.remainder(after: "Jo", occurrence: occurrence, archive: archive, retention: retained)
            }
        }
        #expect(!manualCopy(nil) && !manualCopy(-1))
        #expect(observer.changeCount == originalCount)
        #expect(manualCopy(preview.choices[0].id))
        #expect(observer.string(forType: .string) == " at noon.\n" + suffix)
        #expect(manualCopy(preview.choices[1].id))
        #expect(observer.string(forType: .string) == " the 👩🏽‍💻 notes.")

        // Re-entry while the old item is still present in History, including
        // an updated presentation of that very same history item.
        let latest = observer.changeCount
        let rejected = TranscriptCopyCommit.copyCurrent(item.text, using: writer, authorized: {
            model.updateCopyTarget(id: item.id, hasUnsentText: true, notice: .checkEditor)
            return model.canCopy(.full, from: target) && archive.containsCurrent(item)
        })
        #expect(!rejected && observer.changeCount == latest)
        model.requestCopy(.unsent, from: target)
        #expect(results == [true, true])
        let revised = try #require(model.copyTarget)
        let newItem = TranscriptHistoryItem(text: "New transcript")
        archive.prepend(newItem)
        model.updateCopyTarget(id: newItem.id, hasUnsentText: false)
        #expect(archive.containsCurrent(item))
        model.requestCopy(.full, from: revised)
        #expect(results == [true, true] && observer.changeCount == latest)
        model.requestCopy(.full, from: model.copyTarget)
        #expect(observer.string(forType: .string) == newItem.text)
        let current = observer.changeCount
        archive = try #require(archive.removing(item))
        #expect(!manualCopy(preview.choices[1].id))
        #expect(observer.changeCount == current && observer.string(forType: .string) == newItem.text)
        var resolutions = 0
        #expect(!TranscriptCopyCommit.copyResolved(using: writer) {
            resolutions += 1
            return resolutions == 1 ? "e\u{301}" : "é"
        })
        #expect(resolutions == 2 && observer.changeCount == current)
    }

    @Test
    func interruptedDictationMenuPinsBothChoicesToTheDisplayedResult() throws {
        let model = HUDViewModel()
        model.reduceMotionProvider = { true }
        model.apply(.logoIdle)
        let id = UUID()
        var copies: [HUDViewModel.RecoveryCopy] = []
        model.onCopyRecovery = { _, choice in copies.append(choice) }
        model.updateCopyTarget(id: id, hasUnsentText: false)
        let ordinary = try #require(model.copyTarget)
        #expect(!ordinary.requiresReview)
        model.requestCopy(.full, from: ordinary)
        #expect(model.recordCopyResult(true, choice: .full, for: ordinary) == .copied)
        model.updateCopyTarget(id: id, hasUnsentText: false, notice: .checkEditor)
        let uncertain = try #require(model.copyTarget)
        #expect(!model.showCopyConfirmation && uncertain.requiresReview)
        #expect(model.recordCopyResult(true, choice: .full, for: ordinary) == nil)
        #expect(model.recordCopyResult(true, choice: .full, for: uncertain) == .review)
        #expect(model.recordCopyResult(false, choice: .full, for: uncertain) == .failed)
        #expect(!model.showCopyConfirmation)
        model.requestCopy(.full, from: ordinary)
        model.requestCopy(.unsent, from: uncertain)
        #expect(copies == [.full])
        model.requestCopy(.full, from: uncertain)
        model.updateCopyTarget(id: id, hasUnsentText: true, notice: .checkEditor)
        let partial = try #require(model.copyTarget)
        model.requestCopy(.unsent, from: partial)
        #expect(model.recordCopyResult(true, choice: .unsent, for: partial) == .unsent)
        model.requestCopy(.full, from: partial)
        #expect(copies == [.full, .full, .unsent, .full])
        model.updateCopyTarget(id: id, hasUnsentText: false, notice: .interrupted)
        let interrupted = try #require(model.copyTarget)
        #expect(interrupted.requiresReview && interrupted.copyLabel == "Copy partial transcript")
        model.requestCopy(.unsent, from: interrupted)
        model.updateCopyTarget(id: UUID(), hasUnsentText: false, notice: .notInserted)
        model.requestCopy(.full, from: interrupted)
        let moved = try #require(model.copyTarget)
        #expect(!moved.requiresReview)
        model.requestCopy(.full, from: partial)
        model.updateCopyTarget(id: nil, hasUnsentText: false)
        model.requestCopy(.full, from: moved)
        #expect(copies.count == 4 && !model.canCopyLast)
    }

    @Test
    func statusReplacementNeverDipsBetweenLabels() {
        let duration = HUDActiveContentTransition.duration
        for elapsed in stride(from: 0.0, through: duration, by: 0.001) {
            let outgoing = HUDStatusContentTransition.outgoingOpacity(elapsed: elapsed)
            let incoming = HUDStatusContentTransition.incomingOpacity(elapsed: elapsed)
            #expect(abs(outgoing + incoming - 1) < 0.000_001)
        }
        #expect(HUDStatusContentTransition.incomingOpacity(elapsed: 0) == 0)
        #expect(HUDStatusContentTransition.incomingOpacity(elapsed: duration) == 1)
    }

    @Test(arguments: [60, 120])
    func statusLinesNeverOverprintOrReverseDirection(refreshRate: Int) {
        let duration = HUDActiveContentTransition.duration
        for retiringMeter in [false, true] {
            var previous: CGFloat = 0
            let count = Int(ceil(duration * Double(refreshRate)))
            for frame in 0...count {
                let pair = HUDStatusContentTransition.offsets(
                    elapsed: Double(frame) / Double(refreshRate), retiringMeter: retiringMeter
                )
                #expect(pair.outgoing <= previous && pair.incoming >= 0)
                #expect(pair.incoming - pair.outgoing >= (retiringMeter ? 21.99 : 17.99))
                #expect(previous - pair.outgoing < (retiringMeter ? 3.2 : 2.6))
                if frame == 0 { #expect(pair.outgoing == 0) }
                if frame == count { #expect(pair.incoming == 0) }
                previous = pair.outgoing
            }
        }
    }

    @Test
    func retiredMeterSettlesWithoutReplayingTheLastSpeechOrHidingItsDestination() {
        let active = HUDVisualState.recording(triggerMode: .holdToTalk, showsHint: false)
        let model = makeModel(active)
        model.apply(recording(active, level: 0.85))
        for _ in 0..<20 { _ = model.advanceWaveform(deltaTime: 1 / 60) }
        let captured = model.displayBars
        #expect(captured.contains { $0 > 0.5 })
        let next = recording(.transcribing, level: 0.85)
        model.retireCaptureIfNeeded(before: next)
        #expect(model.liveWaveformDrawing == nil)
        for _ in 0..<6 { _ = model.advanceWaveform(deltaTime: 1 / 60) }
        let settled = model.displayBars
        #expect(zip(settled, captured).allSatisfy { $0 < $1 })
        model.apply(next)
        for _ in 0..<48 { _ = model.advanceWaveform(deltaTime: 1 / 60) }
        #expect(model.displayBars.allSatisfy { $0 == 0 })
        #expect(!model.hasPendingWaveformAnimation)
        #expect(HUDApplicationCueTransition.usesStableStatusContainer(current: .transcribing, previous: active))
    }

    @Test
    func everyStatusPairKeepsItsContainerAndFootprintThroughCompletion() {
        let statuses: [HUDVisualState] = [
            .preparingModel, .transcribing, .scribeTranscribing, .scribed,
            .inserting, .copying, .copied, .keysSent, .returnSent, .success, .cancelled,
            .error(message: "No speech"), .error(message: "Try again")
        ]
        for from in statuses {
            for to in statuses {
                let model = HUDViewModel()
                model.reduceMotionProvider = { false }
                model.apply(recording(from, level: 0))
                let previous = model.presentation
                let width = model.renderedWidth
                model.apply(recording(to, level: 0))
                model.beginMorph(from: previous, startWidth: width)
                for progress in [0.0, 0.25, 0.5, 0.75, 1.0] {
                    model.setMorphProgress(progress, elapsed: progress * HUDActiveContentTransition.duration)
                    #expect(HUDApplicationCueTransition.usesStableStatusContainer(
                        current: model.presentation.visualState,
                        previous: model.previousPresentation?.visualState
                    ))
                    #expect(model.renderedWidth == width)
                }
                model.finishMorph()
                #expect(HUDApplicationCueTransition.usesStableStatusContainer(
                    current: model.presentation.visualState,
                    previous: model.previousPresentation?.visualState
                ))
                #expect(model.renderedWidth == width)
            }
        }
    }

    @Test
    func statusContainerPreservesRecordingAndRestingMicrophoneHandoffs() {
        #expect(!HUDApplicationCueTransition.usesStableStatusContainer(current: .idle, previous: .success))
        #expect(!HUDApplicationCueTransition.usesStableStatusContainer(current: .transcribing, previous: .idle))
        #expect(HUDApplicationCueTransition.usesStableStatusContainer(current: .transcribing, previous: .scribeRecording))
        #expect(HUDApplicationCueTransition.usesStableStatusContainer(current: .success, previous: nil))
    }

    @Test
    func speechQualityRestoresSearchEffortIndependentlyOfTheModel() throws {
        let suite = "CadenceSpeechQuality.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for model in WhisperModelOption.allCases {
            defaults.set(model.rawValue, forKey: "FlowState.whisperModel")
            for depth in WhisperDecodingMode.allCases {
                defaults.set(depth.rawValue, forKey: "FlowState.decodingMode")
                let settings = AppModel.loadConfiguration(defaults: defaults)
                #expect(settings.model == model)
                #expect(settings.decodingMode.productLabel == (depth == .beamSearch ? "Accurate" : "Fast"))
                let options = WhisperKitTranscriptionEngine.decodeOptions(for: settings, sampleCount: 24_000)
                #expect(options.temperature == 0)
                #expect(options.temperatureFallbackCount == (depth == .beamSearch ? 2 : 0))
                #expect(defaults.string(forKey: "FlowState.whisperModel") == model.rawValue)
            }
        }
    }

    @Test
    func optimizedMelIsLimitedToSpokenBaseEnglish() {
        for model in WhisperModelOption.allCases {
            let spoken = WhisperKitTranscriptionEngine.warmCompute(for: model, spoken: true)
            let meeting = WhisperKitTranscriptionEngine.warmCompute(for: model, spoken: false)
            #if arch(arm64)
            if model == .baseEnglish {
                #expect(spoken.melCompute == .cpuOnly)
            } else {
                #expect(spoken.melCompute == meeting.melCompute)
            }
            #else
            #expect(spoken.melCompute == meeting.melCompute)
            #endif
            #expect(spoken.audioEncoderCompute == meeting.audioEncoderCompute)
            #expect(spoken.textDecoderCompute == meeting.textDecoderCompute)
        }
    }

    @Test
    func aPartialOrRedirectedCacheCannotReplaceTheDownload() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let original = root.appendingPathComponent("openai_whisper-base.en")
        let candidate = root.appendingPathComponent(BaseEnglishDecoderCache.relativePath)
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func selected() -> URL? { BaseEnglishDecoderCache.verifiedFolder(in: root, original: original) }
        #expect(selected() == nil)
        let decoder = candidate.appendingPathComponent("TextDecoder.mlmodelc")
        try fm.createDirectory(at: decoder.appendingPathComponent("weights"), withIntermediateDirectories: true)
        for component in ["AudioEncoder.mlmodelc", "MelSpectrogram.mlmodelc", "config.json", "generation_config.json"] {
            let item = original.appendingPathComponent(component)
            try Data([1]).write(to: item)
            try fm.createSymbolicLink(at: candidate.appendingPathComponent(component), withDestinationURL: item)
        }
        for path in ["coremldata.bin", "model.mil", "weights/weight.bin"] {
            try Data([1]).write(to: decoder.appendingPathComponent(path))
        }
        #expect(selected() == nil)
        let linked = candidate.appendingPathComponent("AudioEncoder.mlmodelc")
        try fm.removeItem(at: linked)
        try fm.createSymbolicLink(at: linked, withDestinationURL: original.appendingPathComponent("config.json"))
        #expect(selected() == nil)
        #expect(try Data(contentsOf: original.appendingPathComponent("AudioEncoder.mlmodelc")) == Data([1]))
    }


    @Test
    func aPartialOrRedirectedTurboEncoderLeavesOriginalWeightsAlone() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let original = root.appendingPathComponent("openai_whisper-large-v3-v20240930_626MB")
        let candidate = root.appendingPathComponent(TurboEncoderCache.relativePath)
        let path = "AudioEncoder.mlmodelc/weights"
        try fm.createDirectory(at: original.appendingPathComponent(path), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let weights = original.appendingPathComponent(path + "/weight.bin")
        try Data([1, 2, 3]).write(to: weights)
        func selected() -> URL? { TurboEncoderCache.verifiedFolder(in: root, original: original) }
        #expect(selected() == nil)
        for name in TurboEncoderCache.sections {
            let section = candidate.appendingPathComponent(name)
            try fm.createDirectory(at: section.appendingPathComponent("weights"), withIntermediateDirectories: true)
            try fm.createDirectory(at: section.appendingPathComponent("analytics"), withIntermediateDirectories: true)
            try Data(repeating: 0, count: 243).write(to: section.appendingPathComponent("analytics/coremldata.bin"))
            for file in ["model.mil", "metadata.json", "coremldata.bin"] {
                try Data([1]).write(to: section.appendingPathComponent(file))
            }
            try fm.createSymbolicLink(at: section.appendingPathComponent("weights/weight.bin"), withDestinationURL: weights)
        }
        let link = candidate.appendingPathComponent(path + "/weight.bin")
        #expect(selected() == nil)
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("other.bin"))
        #expect(selected() == nil)
        #expect(try Data(contentsOf: weights) == Data([1, 2, 3]))
    }

    @Test(arguments: [160, 3_096, 4_712, 6_328, 7_849, 15_999, 16_000])
    func shortAudioReachesTheWhisperDecoder(_ sampleCount: Int) {
        let options = WhisperKitTranscriptionEngine.decodeOptions(
            for: TranscriptionConfiguration(), sampleCount: sampleCount
        )
        // WhisperKit only enters decoding when content extends past this cutoff.
        // Checking the production options needs no model load or microphone.
        #expect(sampleCount > Int(options.windowClipTime * 16_000))
        #expect(options.noSpeechThreshold == 0.6)
    }

    @Test
    func trimmedSingleWordStillReachesTheWhisperDecoder() {
        let samples = Array(repeating: Float(0), count: 16_000)
            + Array(repeating: Float(0.1), count: 3_200)
            + Array(repeating: Float(0), count: 16_000)
        let configuration = TranscriptionConfiguration()
        let processed = TranscriptionAudioPreprocessor.preprocess(samples, configuration: configuration)
        #expect(processed.count < 16_000)
        let options = WhisperKitTranscriptionEngine.decodeOptions(
            for: configuration, sampleCount: processed.count
        )
        #expect(processed.count > Int(options.windowClipTime * 16_000))
    }

    @Test
    func longerRecordingsKeepTheTrailingSilenceGuard() {
        let options = WhisperKitTranscriptionEngine.decodeOptions(
            for: TranscriptionConfiguration(), sampleCount: 32_000
        )
        #expect(options.windowClipTime == 1)
    }

    @Test
    func recordingActivityUsesOnlyLiveSources() {
        #expect(RecordingIndicator.supplemental(ending: false, checking: false, microphone: false, systemAudio: false) == nil)
        #expect(RecordingIndicator.supplemental(ending: true, checking: false, microphone: false, systemAudio: false) == .ending)
        #expect(RecordingIndicator.supplemental(ending: false, checking: true, microphone: false, systemAudio: false) == .microphoneCheck)
        let routes: [(Bool, Bool, MeetingCaptureSource, String)] = [
            (true, false, .microphone, "Microphone"),
            (false, true, .systemAudio, "System audio"),
            (true, true, .microphoneAndSystemAudio, "Microphone and system audio")
        ]
        for (mic, system, source, description) in routes {
            let indicator = RecordingIndicator.supplemental(ending: false, checking: false, microphone: mic, systemAudio: system)
            #expect(indicator == .meeting(source))
            #expect(indicator?.title == "Recording meeting · " + description)
        }
        let primary: [RecordingIndicator] = [.dictation, .compose, .revision, .memoryCommand, .transcriptOnly]
        #expect(Set(primary.map(\.title)).count == primary.count)
        #expect(primary.allSatisfy { $0.barTitle == nil })
    }

    @Test(arguments: HUDPosition.allCases)
    func recordingBadgeStaysCenteredAndRetiresWhenHidden(_ position: HUDPosition) throws {
        let model = HUDViewModel()
        model.position = position
        var overlay = HUDRecordingOverlay()
        let indicators: [RecordingIndicator] = [.ending, .microphoneCheck, .meeting(.microphone),
            .meeting(.systemAudio), .meeting(.microphoneAndSystemAudio)]
        for indicator in indicators {
            let next = overlay.set(indicator)
            model.apply(try #require(next))
            let image = try renderBadge(model)
            // Read the actual red symbol inside the outline. The original
            // right-anchored row landed against the lower edge at y = 37.
            var red = [NSPoint]()
            var bright = [NSPoint]()
            for y in 6..<(image.pixelsHigh - 6) {
                for x in 8..<(image.pixelsWide - 8) {
                    guard let pixel = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          pixel.alphaComponent > 0.6 else { continue }
                    let point = NSPoint(x: x, y: y)
                    if pixel.redComponent > 0.8, pixel.greenComponent < 0.42, pixel.blueComponent < 0.42 {
                        red.append(point)
                    } else if min(pixel.redComponent, pixel.greenComponent, pixel.blueComponent) > 0.7 {
                        bright.append(point)
                    }
                }
            }
            let left = try #require(red.map(\.x).min())
            let right = try #require(bright.map(\.x).max())
            let midY = CGFloat(image.pixelsHigh - 1) / 2
            #expect(abs((left + right) / 2 - CGFloat(image.pixelsWide - 1) / 2) <= 3)
            #expect(abs(red.map(\.y).reduce(0, +) / CGFloat(red.count) - midY) <= 2)
            #expect(abs(bright.map(\.y).reduce(0, +) / CGFloat(bright.count) - midY) <= 3)
        }
        let hidden = overlay.set(nil)
        model.apply(try #require(hidden))
        let retired = try renderBadge(model)
        #expect(retired.colorAt(x: retired.pixelsWide / 2, y: retired.pixelsHigh / 2)?.alphaComponent == 0)
    }

    private func renderBadge(_ model: HUDViewModel) throws -> NSBitmapImageRep {
        let content = HUDView(model: model)
            .frame(width: model.renderedWidth, height: HUDMetrics.panelHeight)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 1
        return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
    }

    @Test
    func supplementalRecordingRestoresOnlyTheLatestUnderlyingState() throws {
        var overlay = HUDRecordingOverlay()
        #expect(overlay.submit(.logoIdle) == .logoIdle)
        let endingState = overlay.set(.ending)
        let ending = try #require(endingState)
        #expect(ending.isVisible && ending.recordingIndicator == .ending)
        #expect(ending.waveformLevels.isEmpty && ending.subtitle.isEmpty && ending.level == 0)
        #expect(overlay.set(.ending) == nil)
        let progress = recording(.transcribing, level: 0)
        #expect(overlay.submit(progress) == nil)
        #expect(overlay.submit(.idle) == nil)
        let meetingState = overlay.set(.meeting(.microphone))
        let meeting = try #require(meetingState)
        #expect(meeting.recordingIndicator == .meeting(.microphone))
        let both = overlay.set(.meeting(.microphoneAndSystemAudio))
        #expect(both?.visualState == meeting.visualState)
        #expect(both?.recordingIndicator?.barTitle == "Recording · Mic + System")
        #expect(both?.recordingIndicator?.title != meeting.recordingIndicator?.title)
        #expect(overlay.set(nil) == .idle)
        #expect(overlay.set(nil) == nil)
        #expect(overlay.submit(progress) == progress)
        let checkState = overlay.set(.microphoneCheck)
        let check = try #require(checkState)
        #expect(check.recordingIndicator == .microphoneCheck)
        #expect(overlay.set(nil) == progress)
    }

    @Test(arguments: [HUDVisualState.recording(triggerMode: .holdToTalk, showsHint: false), .scribeRecording])
    func recordingRetiresBeforeDelayedProgressAndCanRestart(_ state: HUDVisualState) {
        let model = makeModel(state)
        model.retireCaptureIfNeeded(before: recording(state, level: 0.6))
        #expect(!model.captureEnded)
        model.retireCaptureIfNeeded(before: recording(.transcribing, level: 0))
        #expect(model.captureEnded)
        #expect(model.state.visualState == state)
        model.apply(recording(state, level: 0.2))
        #expect(!model.captureEnded)
        model.retireCaptureIfNeeded(before: .idle)
        #expect(model.captureEnded)
        model.apply(.idle)
        #expect(!model.captureEnded)
    }

    @Test
    func fastNoSpeechResultNeverDisplaysTranscribing() async {
        let clock = HUDGateTestClock()
        var states: [HUDVisualState] = []
        let gate = HUDTransientStateGate(wait: { await clock.wait() }) { states.append($0.visualState) }
        gate.submit(recording(.recording(triggerMode: .holdToTalk, showsHint: false), level: 0))
        gate.submit(recording(.transcribing, level: 0))
        await clock.untilWaiting()
        gate.submit(recording(.error(message: "No speech"), level: 0))
        clock.resume()
        for _ in 0..<20 { await Task.yield() }
        #expect(states == [.recording(triggerMode: .holdToTalk, showsHint: false), .error(message: "No speech")])
    }

    @Test
    func slowProcessingShowsLatestStageWithoutRestartingDeadline() async {
        let clock = HUDGateTestClock()
        var states: [HUDVisualState] = []
        let gate = HUDTransientStateGate(wait: { await clock.wait() }) { states.append($0.visualState) }
        gate.submit(recording(.scribeTranscribing, level: 0))
        await clock.untilWaiting()
        gate.submit(recording(.preparingModel, level: 0))
        gate.submit(recording(.preparingModel, level: 0))
        #expect(states.isEmpty)
        #expect(clock.waitCount == 1)
        clock.resume()
        for _ in 0..<1_000 where states.isEmpty { await Task.yield() }
        #expect(states == [.preparingModel])
        gate.submit(recording(.success, level: 0))
        #expect(states.last == .success)
    }

    @Test
    func newRecordingAndHiddenHUDCancelPendingProgress() async {
        for replacement in [recording(.scribeRecording, level: 0.5), HUDState.idle] {
            let clock = HUDGateTestClock()
            var states: [HUDState] = []
            let gate = HUDTransientStateGate(wait: { await clock.wait() }) { states.append($0) }
            gate.submit(recording(.copying, level: 0))
            await clock.untilWaiting()
            gate.submit(replacement)
            clock.resume()
            for _ in 0..<20 { await Task.yield() }
            #expect(states == [replacement])
        }
    }

    @Test(arguments: [HUDVisualState.recording(triggerMode: .holdToTalk, showsHint: false), .scribeRecording])
    func liveAudioInterruptsAnEntranceAlreadyInProgress(_ visualState: HUDVisualState) {
        let quiet = makeModel(visualState)
        let voiced = makeModel(visualState)
        // Audio can arrive after the flourish has already become visible.
        for _ in 0..<20 {
            _ = quiet.advanceWaveform(deltaTime: 1 / 60)
            _ = voiced.advanceWaveform(deltaTime: 1 / 60)
        }
        #expect(quiet.displayBars == voiced.displayBars)
        voiced.apply(recording(visualState, level: 0.8))
        _ = quiet.advanceWaveform(deltaTime: 1 / 60)
        _ = voiced.advanceWaveform(deltaTime: 1 / 60)
        #expect(zip(quiet.displayBars, voiced.displayBars).contains { abs($0 - $1) > 0.05 })
    }

    @Test(arguments: [HUDVisualState.recording(triggerMode: .holdToTalk, showsHint: false), .scribeRecording])
    func openingRecordingChangesTheFirstLayoutWithoutJumpingInterruptedMotion(_ state: HUDVisualState) {
        let resting = HUDPresentation(visualState: .idle, isExpanded: false)
        let expanded = HUDPresentation(visualState: .idle, isExpanded: true)
        let active = HUDPresentation(visualState: state, isExpanded: false)
        let preparing = HUDPresentation(visualState: .preparingModel, isExpanded: false)
        let start = HUDMetrics.idleHitSize.width
        let first = HUDPanelTransition.openingWidth(from: resting, to: active, rendered: start, target: 208)
        #expect(first > start && first < 208)
        #expect(HUDPanelTransition.openingWidth(from: expanded, to: active, rendered: start, target: 208) == start)
        #expect(HUDPanelTransition.openingWidth(from: resting, to: preparing, rendered: start, target: 208) == start)
        #expect(HUDPanelTransition.openingWidth(from: resting, to: active, rendered: 123, target: 208) == 123)
        #expect(HUDPanelTransition.openingWidth(from: resting, to: active, rendered: start, target: start + 1) == start + 1)
    }

    @Test(arguments: [HUDVisualState.recording(triggerMode: .holdToTalk, showsHint: false), .scribeRecording])
    func aQuietMeterRespondsBeforeItsDisplayLinkWakesWithoutIntegratingDuplicateSamples(_ state: HUDVisualState) {
        for elapsed in [0, 20, 90] {
            let model = makeModel(state)
            for _ in 0..<elapsed { _ = model.advanceWaveform(deltaTime: 1.0 / 60) }
            model.apply(recording(state, level: 0.8))
            let first = model.displayBars
            #expect(first.allSatisfy { $0 > 0 && $0 < 0.8 })
            for _ in 0..<5 { model.apply(recording(state, level: 0.8)) }
            #expect(model.displayBars == first)
            #expect(model.advanceWaveform(deltaTime: 1.0 / 120))
            #expect(zip(first, model.displayBars).allSatisfy { $0 < $1 })
            model.apply(recording(state, level: 0))
            for _ in 0..<120 { _ = model.advanceWaveform(deltaTime: 1.0 / 120) }
            #expect(!model.hasPendingWaveformAnimation)
            model.apply(recording(state, level: 0.8))
            #expect(model.displayBars == first)
        }
    }

    @Test(arguments: [HUDVisualState.recording(triggerMode: .holdToTalk, showsHint: false), .scribeRecording])
    func aMeterTickDoesNotInvalidateTheWholeRecordingBar(_ state: HUDVisualState) {
        let model = makeModel(state)
        model.apply(recording(state, level: 0.8))
        let initial = model.displayBars
        var invalidations = 0
        var motionReads = 0
        model.reduceMotionProvider = { motionReads += 1; return false }
        let observation = model.objectWillChange.sink { invalidations += 1 }
        defer { observation.cancel() }
        model.apply(recording(state, level: 0.9))
        #expect(motionReads == 1)
        #expect(model.state.level == 0.9)
        #expect(model.advanceWaveform(deltaTime: 1.0 / 60))
        #expect(model.displayBars != initial)
        #expect(invalidations == 0)
        model.apply(.logoIdle)
        #expect(invalidations > 0)
    }

    @Test
    func firstRecordingFrameReusesTheMicrophoneAndRetiresItsActions() throws {
        let model = HUDViewModel()
        model.reduceMotionProvider = { false }
        model.apply(.logoIdle)
        let prior = model.presentation
        let host = NSHostingView(rootView: HUDView(model: model))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: model.targetSize(for: prior))
        let panel = NSPanel(contentRect: host.bounds, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = host
        defer {
            panel.contentView = nil
            panel.close()
        }
        func microphone(in view: NSView) -> HUDLogoInteractionView? {
            if let surface = view as? HUDLogoInteractionView { return surface }
            for child in view.subviews {
                if let found = microphone(in: child) { return found }
            }
            return nil
        }

        host.layoutSubtreeIfNeeded()
        let original = try #require(microphone(in: host))
        var interactions = 0
        model.onLogoInteraction = { _ in interactions += 1 }
        original.onEvent?(.clicked)
        #expect(interactions == 1)
        model.apply(recording(.recording(triggerMode: .holdToTalk, showsHint: false), level: 0))
        let target = model.targetSize(for: model.presentation)
        let opening = HUDPanelTransition.openingWidth(from: prior, to: model.presentation,
                                                     rendered: host.bounds.width, target: target.width)
        model.beginMorph(from: prior, startWidth: opening)
        panel.setContentSize(target)
        host.layoutSubtreeIfNeeded()
        #expect(microphone(in: host) === original)
        original.onEvent?(.clicked)
        #expect(interactions == 1)
        model.finishMorph()
        host.needsLayout = true
        host.layoutSubtreeIfNeeded()
        #expect(microphone(in: host) == nil)
        #expect(!panel.isVisible)
    }

    @Test
    func meterDrawsOnlyTheBoundRecordingAndStopsObservingAfterRemoval() throws {
        let visual = HUDVisualState.recording(triggerMode: .holdToTalk, showsHint: false)
        let first = makeModel(visual)
        let second = makeModel(visual)
        let view = HUDWaveformSurface(frame: NSRect(x: 0, y: 0, width: 112, height: 28))
        let pixels = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 112, pixelsHigh: 28,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: pixels))
        func paint() -> Int {
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = context
            context.cgContext.clear(view.bounds)
            view.draw(view.bounds)
            return (0..<28).filter { (pixels.colorAt(x: 10, y: $0)?.alphaComponent ?? 0) > 0.5 }.count
        }
        view.bind(first, revealed: true)
        let silent = paint()
        #expect(silent > 0)
        var pulse = recording(visual, level: 0.8)
        let marker = LiveWaveformDrawing()
        pulse.waveformDrawing = marker
        view.bind(second, revealed: false)
        first.apply(pulse)
        #expect(paint() == silent)
        second.apply(pulse)
        #expect(paint() > silent)
        #expect(marker.elapsed(since: 0) == nil)
        view.bind(second, revealed: true)
        #expect(paint() > silent)
        #expect(marker.elapsed(since: 0) != nil)
        view.unbind()
        _ = second.advanceWaveform(deltaTime: 1.0 / 60)
        #expect(paint() == 0)
    }

    @Test
    func onlyAnUnchangedLiveRecordingSurfaceCanUpdateItsMeterInPlace() {
        let hold = HUDVisualState.recording(triggerMode: .holdToTalk, showsHint: false)
        let initial = recording(hold, level: 0)
        let voiced = recording(hold, level: 0.7)
        #expect(initial.canUpdateMeterInPlace(with: voiced))
        let compose = recording(.scribeRecording, level: 0.5)
        #expect(compose.canUpdateMeterInPlace(with: recording(.scribeRecording, level: 0.4)))
        var badge = compose
        badge.recordingIndicator = .meeting(.microphone)
        #expect(!badge.canUpdateMeterInPlace(with: compose))
        #expect(!compose.canUpdateMeterInPlace(with: badge))
        let caption = HUDState(visualState: hold, subtitle: "New preview", level: 0.2,
                               waveformLevels: [], isVisible: true, showsSubtitle: true)
        let hidden = HUDState(visualState: hold, subtitle: "", level: 0, waveformLevels: [],
                              isVisible: false, showsSubtitle: false)
        let tap = recording(.recording(triggerMode: .tapToStartStop, showsHint: false), level: 0.4)
        for state in [HUDState.logoIdle, .idle, caption, hidden, tap, compose, recording(.transcribing, level: 0)] {
            #expect(!voiced.canUpdateMeterInPlace(with: state))
            #expect(!state.canUpdateMeterInPlace(with: voiced))
        }
    }

    @Test
    func returningToIdleDoesNotDelayAudioInTheNextSession() {
        let state = HUDVisualState.recording(triggerMode: .holdToTalk, showsHint: false)
        let model = makeModel(state)
        model.apply(recording(state, level: 0.8))
        _ = model.advanceWaveform(deltaTime: 1 / 120)
        model.apply(.logoIdle)
        model.apply(recording(state, level: 0.6))
        _ = model.advanceWaveform(deltaTime: 1 / 120)
        #expect(model.displayBars.allSatisfy { $0 > 0 })
        // Response remains smoothed instead of jumping straight to full level.
        #expect(model.displayBars.allSatisfy { $0 < 0.6 })
    }

    @Test
    func silentStartRetainsEntranceAndHiddenHUDStopsAnimating() {
        let model = makeModel(.scribeRecording)
        for _ in 0..<20 { _ = model.advanceWaveform(deltaTime: 1 / 60) }
        #expect(model.displayBars.contains { $0 > 0 })
        model.apply(.idle)
        #expect(!model.advanceWaveform(deltaTime: 1 / 60))
        #expect(model.displayBars.allSatisfy { $0 == 0 })
    }

    private func envelope(_ samples: [Float], level: Double = 0.68) throws -> HUDWaveformEnvelope {
        try #require(HUDWaveformEnvelope(
            chunk: AudioChunk(samples: samples, frameCount: samples.count, sampleRate: 16_000),
            level: level
        ))
    }

    @Test
    func waveformUsesOnlyFiniteLiveEnergyWithoutKeepingTheMicrophoneBuffer() throws {
        var chunk = AudioChunk(samples: [0.4, 0.2], frameCount: 2, sampleRate: 16_000)
        chunk.isPreroll = true
        #expect(HUDWaveformEnvelope(chunk: chunk, level: 0.4) == nil)
        chunk.isPreroll = false
        #expect(HUDWaveformEnvelope(chunk: chunk, level: .nan) == nil)
        let empty = AudioChunk(samples: [], frameCount: 0, sampleRate: 16_000)
        #expect(HUDWaveformEnvelope(chunk: empty, level: 1) == nil)
        let quiet = try envelope(Array(repeating: 0, count: 800) + Array(repeating: .infinity, count: 800))
        #expect(quiet.liveLevel == 0 && quiet.levels.allSatisfy { $0 == 0 })
        let pulse = try envelope(Array(repeating: 0, count: 800) + Array(repeating: 0.4, count: 800))
        #expect(pulse.duration == 0.1 && pulse.levels.count == 12)
        #expect(pulse.levels.prefix(6).allSatisfy { $0 == 0 })
        #expect(pulse.levels.suffix(6).allSatisfy { $0 > 0.68 && $0 <= 1 })
    }

    @Test(arguments: [60, 120])
    func displayClockMovesTheHistoryBetweenHundredMillisecondTaps(refreshRate: Int) throws {
        let voiced = try envelope((0..<1600).map { i -> Float in
            let phase = 2 * Double.pi * Double(i) / 16_000
            return Float((0.55 + 0.45 * sin(10 * phase)) * sin(180 * phase))
        })
        var history = HUDWaveformHistory()
        let ticks = refreshRate / 10
        for _ in 0..<9 {
            history.receive(voiced)
            for _ in 0..<ticks { history.advance(by: 1 / Double(refreshRate)) }
        }
        history.receive(voiced)
        let start = history.bars
        #expect(start.count == 16 && start.last == voiced.liveLevel)
        var previous = start
        for _ in 0..<ticks {
            history.advance(by: 1 / Double(refreshRate))
            let current = history.bars
            #expect(current != previous)
            #expect(current.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
            previous = current
        }
        #expect(zip(start, previous).allSatisfy { abs($0 - $1) < 0.000_001 })
        history.advance(by: 0.13)
        #expect(!history.isActive && history.bars.allSatisfy { $0 == 0 })
    }

    @Test(arguments: [HUDVisualState.recording(triggerMode: .holdToTalk, showsHint: false), .scribeRecording])
    func theLiveMeterMovesBetweenCallbacksWithoutChangingTheRestOfThePill(_ state: HUDVisualState) throws {
        let model = makeModel(state)
        var current = recording(state, level: 0.7)
        let samples = (0..<1_600).map { Float(0.025 + 0.2 * Double($0) / 1_600) }
        current.waveformEnvelope = try envelope(samples, level: 0.7)
        model.apply(current)
        #expect(model.displayBars.last ?? 0 > 0)
        var invalidations = 0
        let token = model.objectWillChange.sink { invalidations += 1 }
        defer { token.cancel() }
        var changes = 0
        for _ in 0..<10 {
            model.apply(current)
            for _ in 0..<12 {
                let before = model.displayBars
                #expect(model.advanceWaveform(deltaTime: 1 / 120))
                if before != model.displayBars { changes += 1 }
            }
        }
        #expect(changes == 120 && invalidations == 0)
        model.retireCaptureIfNeeded(before: recording(.transcribing, level: 0))
        for _ in 0..<100 { _ = model.advanceWaveform(deltaTime: 1 / 120) }
        #expect(model.displayBars.allSatisfy { $0 == 0 } && !model.hasPendingWaveformAnimation)
        model.apply(recording(state, level: 0))
        #expect(model.displayBars.allSatisfy { $0 == 0 })
        model.setReducedMotion(true)
        model.apply(current)
        #expect(model.displayBars == HUDMotion.characterizedWaveformLevels(current.waveformLevels))
        #expect(!model.hasPendingWaveformAnimation && !model.advanceWaveform(deltaTime: 1 / 120))
    }

    @Test
    func aLateFrameCatchesUpToLiveAudioWithoutJumpingToFullHeight() throws {
        let state = HUDVisualState.scribeRecording
        let model = makeModel(state)
        let samples = Array(repeating: Float(0.1), count: 1_600)
        var quiet = recording(state, level: 0.01)
        quiet.waveformEnvelope = try envelope(samples, level: 0.01)
        model.apply(quiet)
        for _ in 0..<12 { _ = model.advanceWaveform(deltaTime: 1.0 / 120) }
        let before = try #require(model.displayBars.last)
        var loud = recording(state, level: 1)
        loud.waveformEnvelope = try envelope(samples, level: 1)
        model.apply(loud)
        #expect(model.advanceWaveform(deltaTime: 1.0 / 15))
        let after = try #require(model.displayBars.last)
        #expect(after - before > 0.1 && after - before < 0.45)
        // Over 50 ms has passed, so the prior bar must already have new
        // audio. Limiting the playhead instead of the visual step would lag.
        #expect(model.displayBars[14] > 0.1)
        #expect(model.advanceWaveform(deltaTime: 1.0 / 120))
        #expect(model.displayBars.last ?? 0 > after)
    }

    private func makeModel(_ state: HUDVisualState) -> HUDViewModel {
        let model = HUDViewModel()
        model.reduceMotionProvider = { false }
        model.apply(.logoIdle)
        model.apply(recording(state, level: 0))
        return model
    }

    private func recording(_ state: HUDVisualState, level: Double) -> HUDState {
        HUDState(visualState: state, subtitle: "", level: level,
                 waveformLevels: Array(repeating: level, count: 16),
                 isVisible: true, showsSubtitle: false)
    }
}

@MainActor
private final class HUDGateTestClock {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var waitCount = 0

    func wait() async {
        waitCount += 1
        await withCheckedContinuation { continuation = $0 }
    }

    func untilWaiting() async {
        while continuation == nil { await Task.yield() }
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}
