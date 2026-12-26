import AppKit
import ApplicationServices
import Foundation
import SwiftUI
@testable import Cadence

/// Each phase has its own process, TextEdit instance, identity cache, action
/// IDs, consent controller and memory runtime. Only the isolated encrypted
/// domain, synthetic documents and a pipe-supplied ephemeral key survive.
@MainActor
final class TextEditWorkflow {
    enum Phase: String {
        case save = "--workflow-save"
        case forget = "--workflow-forget"
        case menu = "--workflow-menu"
        case voice = "--workflow-voice"
        case refine = "--workflow-refine"
        case timeout = "--workflow-timeout"
    }
    private typealias Probe = ComposeTextEditSurfaceProbe
    private typealias Failure = Probe.Failure
    private static let fact = "The client is Nila and the pilot is tentative."
    private static let corrected = "The client is Neela and the pilot is tentative."
    private static let unrelated = "The budget code is Violet."
    private static let other = "The client is Omar and the workshop is private."
    private static let speech = "Draft a short update for the client. Thursday, actually Friday. Don’t promise a launch."

    private let app: NSRunningApplication
    private let original: URL
    private let sibling: URL
    private let phase: Phase
    private let root: URL
    private let service: ScribeContextService
    private let delivery: WorkflowDelivery
    private let memory: ComposePersistentMemoryRuntime
    private let owner = WorkflowOwner()
    private var preferences = ComposePersistentMemoryPreferences(
        isEnabled: true, textEditAllowed: true,
        acceptedDisclosureRevision: ComposePersistentMemoryPreferences.currentDisclosureRevision
    )
    private var bound: ScribeContextSnapshot?

    init(app: NSRunningApplication, original: URL, sibling: URL, phase: Phase) throws {
        self.app = app
        self.original = original
        self.sibling = sibling
        self.phase = phase
        let delivery = WorkflowDelivery()
        self.delivery = delivery
        self.service = ScribeContextService(
            reader: SystemScribeAccessibilityReader(), processAuthority: RuntimeApplicationProcessAuthority(),
            textInsertion: delivery
        )
        let root = original.deletingLastPathComponent()
        self.root = root
        let directory = root.appendingPathComponent("WorkflowMemory", isDirectory: true)
        guard original.lastPathComponent == "Synthetic.txt",
              root.deletingLastPathComponent().path ==
                URL(fileURLWithPath: "/tmp", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path,
              root.lastPathComponent.range(of: #"^cadence-compose-textedit\.[a-zA-Z0-9]{6}$"#,
                                          options: .regularExpression) != nil,
              directory.resolvingSymlinksInPath().path == directory.path,
              (try root.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true,
              (try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber)?.intValue == 0o700,
              FileManager.default.fileExists(atPath: directory.path) == (phase != .save) else {
            throw Failure.invalidFixture
        }
        let key = FileHandle.standardInput.readData(ofLength: 33)
        guard key.count == 32 else { throw Failure.invalidStore }
        let owner = self.owner
        let service = self.service
        memory = try ComposePersistentMemoryRuntime(
            consent: ComposePersistentMemoryConsentController(preferences: .init(), enabled: { true }),
            domainStore: ScribePersistentMemoryDomainStore(
                directoryURL: directory, applicationBundleIdentifier: "com.example.CadenceDocumentWorkflow"
            ),
            adapter: ScribeTextEditDocumentIdentityAdapter(), enabled: { true },
            permissions: { .init(accessibility: AXIsProcessTrusted(), screenRecording: false) },
            actionIsCurrent: { owner.current == $0 },
            targetIsCurrent: { (try? service.verifyTargetAllowingComposeReviewFocus(for: $0)) == true },
            onInvalidated: { owner.coordinator?.persistentMemoryDidInvalidate() },
            securityBackend: EphemeralProbeKey(item: key)
        )
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    func run(engine: WhisperKitTranscriptionEngine?) async throws {
        Probe.stage = "defaultOff"
        guard !memory.isOpen, !memory.permitsLocalDraftUse,
              try !memory.openExisting() else { throw Failure.privacy }
        defer {
            unbind()
            memory.updatePreferences(.init())
        }
        preferences.useFactsInLocalDrafts = phase != .save
        memory.updatePreferences(preferences)
        if phase == .save {
            try await verifySave()
            return
        }
        Probe.stage = "openExisting"
        guard try memory.openExisting() else { throw Failure.invalidStore }
        if phase == .forget {
            try await verifyCorrectionAndForget()
            return
        }
        try await verifyErasure()
        guard let engine else { throw Failure.invalidSpeech }
        if phase == .timeout { try await verifyTimeout(engine: engine) }
        else { try await verifySpeechAndReview(engine: engine) }
    }
    #endif

    private func unbind() {
        if let bound {
            memory.clear(actionID: owner.manual)
            service.clear(bound)
        }
        bound = nil
        owner.manual = nil
    }

    @discardableResult
    private func bind(_ url: URL) async throws -> AXUIElement {
        unbind()
        let editor = try await Probe.waitForOwnedEditor(app: app, document: url)
        guard Probe.text(kAXValueAttribute as CFString, from: editor) == Probe.initialText else {
            throw Failure.documentSwitch
        }
        try await service.prepareTarget()
        let capture = try service.capture()
        let action = UUID()
        bound = capture
        owner.manual = action
        guard capture.target.processIdentifier == app.processIdentifier,
              memory.begin(actionID: action, capture: capture) else { throw Failure.firstBinding }
        return editor
    }

    private func scope() throws -> (UUID, ScribeContextSnapshot) {
        guard let action = owner.manual, let bound else { throw Failure.invalidStore }
        return (action, bound)
    }

    private func records() throws -> [ScribeSessionMemoryRecord] {
        let (action, capture) = try scope()
        return try memory.inspect(actionID: action, capture: capture)
    }

    private func save(_ text: String, declineFirst: Bool = false) throws {
        let (action, capture) = try scope()
        let prior = try records()
        for approve in (declineFirst ? [false, true] : [true]) {
            let proposal = try memory.prepareSaveExplicitFact(text, actionID: action, capture: capture)
            guard proposal.record.text.utf8.elementsEqual(text.utf8),
                  proposal.record.supersedesRecordID == nil,
                  proposal.record.expiresAt > Date.now, (proposal.confirmationDeadline ?? .distantPast) > Date.now,
                  try records() == prior else { throw Failure.wrongProposal }
            if !approve {
                do {
                    try memory.completeSave(proposal, decision: .notConfirmed, actionID: action, capture: capture)
                    throw Failure.wrongProposal
                } catch ScribePersistentMemoryError.unconfirmed {}
                guard try records() == prior else { throw Failure.privacy }
                continue
            }
            try memory.completeSave(proposal, decision: .confirmedByUser, actionID: action, capture: capture)
            let saved = try records()
            guard saved.count == prior.count + 1, saved.contains(where: {
                $0.id == proposal.record.id && $0.text.utf8.elementsEqual(text.utf8)
            }) else { throw Failure.missingFact }
        }
    }

    private func input(
        expected: String?, forbidden: [String], speech: String? = nil
    ) throws -> ProviderSafeScribeInput {
        let (action, capture) = try scope()
        let request = ScribeRequest.directDictation(processedDictation: speech ?? Self.speech)
        let facts = try memory.draftFacts(
            for: request.spokenTranscript, actionID: action, capture: capture, destination: .legacyLocal
        )
        let expectedTexts = expected.map { [$0] } ?? []
        guard (facts?.texts ?? []) == expectedTexts else { throw Failure.missingFact }
        let actual = try ScribeRequestPolicy.providerSafeInput(
            for: request, destination: .legacyLocal, memoryFacts: facts?.texts ?? []
        )
        let reference = try ScribeRequestPolicy.providerSafeInput(
            for: request, destination: .legacyLocal, memoryFacts: expectedTexts
        )
        let payload = [actual.systemMessage, actual.userMessage, actual.preparedDraft ?? ""]
        guard actual.systemMessage.utf8.elementsEqual(reference.systemMessage.utf8),
              actual.userMessage.utf8.elementsEqual(reference.userMessage.utf8),
              actual.preparedDraft == reference.preparedDraft,
              expected.map({ actual.userMessage.contains($0) }) ?? true,
              !forbidden.contains(where: { word in payload.contains { $0.localizedCaseInsensitiveContains(word) } })
        else { throw Failure.wrongRequest }
        return actual
    }

    private func verifySave() async throws {
        Probe.stage = "activate"
        guard !memory.isOpen, !memory.permitsLocalDraftUse else { throw Failure.privacy }
        do {
            try memory.activate(authority: .notConfirmed)
            throw Failure.privacy
        } catch ComposePersistentMemoryRuntimeError.confirmationRequired {}
        try memory.activate(authority: .confirmedByUser)
        Probe.stage = "proposal"
        try await bind(original)
        guard try records().isEmpty else { throw Failure.privacy }
        try save(Self.fact, declineFirst: true)
        try save(Self.unrelated)
        Probe.stage = "separateConsent"
        let off = try input(expected: nil, forbidden: ["Nila", "Violet", "Neela"])
        unbind()
        preferences.useFactsInLocalDrafts = true
        memory.updatePreferences(preferences)
        try await bind(original)
        let on = try input(expected: Self.fact, forbidden: ["Violet", "Omar", "Neela"])
        guard on.systemMessage == ScribeRequestPolicy.writingPrinciples,
              !off.systemMessage.contains(Self.fact), off.userMessage != on.userMessage else {
            throw Failure.wrongRequest
        }

        Probe.stage = "correction"
        let (action, capture) = try scope()
        let correction = try memory.prepareCorrection(
            oldFact: "Nila", newFact: "Neela", actionID: action, capture: capture
        )
        guard correction.previous.text == Self.fact, correction.proposal.record.text == Self.corrected,
              correction.proposal.record.supersedesRecordID == correction.previous.id else { throw Failure.correction }
        _ = try input(expected: Self.fact, forbidden: ["Violet", "Omar", "Neela"])
        try memory.completeSave(correction.proposal, decision: .confirmedByUser, actionID: action, capture: capture)
        _ = try input(expected: Self.corrected, forbidden: ["Nila", "Violet", "Omar"])
        Probe.stage = "sibling"
        try await bind(sibling)
        guard try records().isEmpty else { throw Failure.wrongDocument }
        try save(Self.other)
        _ = try input(expected: Self.other, forbidden: ["Nila", "Violet", "Neela", "pilot"])
        print("default_off=true declined=true consent_separate=true proposal=true corrected=true same_name_isolated=true")
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private func verifyCorrectionAndForget() async throws {
        Probe.stage = "correctedReopen"
        try await bind(original)
        let reopened = try records()
        guard Set(reopened.map(\.text)) == [Self.corrected, Self.unrelated],
              reopened.count == 2, reopened.first(where: { $0.text == Self.corrected })?.supersedesRecordID != nil
        else { throw Failure.correction }
        let corrected = try input(expected: Self.corrected, forbidden: ["Nila", "Violet", "Omar"])
        let local = FoundationModelsScribeProvider()
        let draft = try await local.generate(.init(id: UUID(), input: corrected))
        guard Self.validPilot(draft.text, client: "Neela"), !draft.text.contains("Nila") else {
            throw Failure.correction
        }
        Probe.stage = "forgetExact"
        let (action, capture) = try scope()
        let proposal = try memory.prepareForgetCurrentDocument(
            matching: Self.corrected, actionID: action, capture: capture
        )
        guard proposal.activeFactCount == 1, proposal.selectedRecord?.text == Self.corrected,
              try records() == reopened else { throw Failure.forget }
        try memory.confirmForgetCurrentDocument(proposal, actionID: action, capture: capture)
        try await bind(original)
        guard try records().map(\.text) == [Self.unrelated] else { throw Failure.forget }
        _ = try input(expected: nil, forbidden: ["Nila", "Neela", "Violet", "Omar"])
        try await bind(sibling)
        guard try records().map(\.text) == [Self.other] else { throw Failure.wrongDocument }
        print("reopened=true corrected_request=true corrected_result=true exact_forget=true unrelated_preserved=true")
    }
    #endif

    private func verifyErasure() async throws {
        Probe.stage = "forgottenReopen"
        try await bind(original)
        guard try records().map(\.text) == [Self.unrelated] else { throw Failure.forget }
        _ = try input(expected: nil, forbidden: ["Nila", "Neela", "Violet", "Omar"])
        Probe.stage = "forgetDocument"
        let (action, capture) = try scope()
        let proposal = try memory.prepareForgetCurrentDocument(matching: nil, actionID: action, capture: capture)
        guard proposal.activeFactCount == 1, proposal.selectedRecord == nil,
              try records().map(\.text) == [Self.unrelated] else { throw Failure.forget }
        try memory.confirmForgetCurrentDocument(proposal, actionID: action, capture: capture)
        try await bind(original)
        guard try records().isEmpty else { throw Failure.forget }
        try await bind(sibling)
        guard try records().map(\.text) == [Self.other] else { throw Failure.wrongDocument }
        _ = try input(expected: Self.other, forbidden: ["Nila", "Violet", "Neela", "pilot"])
        try await bind(original)
        try save(Self.fact)
        _ = try input(expected: Self.fact, forbidden: ["Neela", "Violet", "Omar"])
        unbind()
        print("forget_reopened=true document_forgotten=true sibling_preserved=true")
    }

    private static func validPilot(_ text: String, client: String) -> Bool {
        let lower = text.lowercased()
        return text.contains(client) && lower.contains("tentativ") && lower.contains("pilot")
            && lower.contains("friday") && !lower.contains("thursday")
            && !lower.contains("launch") && !lower.contains("confirmed")
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private func focusOriginal() async throws -> AXUIElement {
        let editor = try await Probe.waitForOwnedEditor(app: app, document: original)
        var caret = CFRange(location: Probe.initialText.utf16.count, length: 0)
        guard Probe.text(kAXValueAttribute as CFString, from: editor) == Probe.initialText,
              let range = AXValueCreate(.cfRange, &caret),
              AXUIElementSetAttributeValue(editor, kAXSelectedTextRangeAttribute as CFString, range) == .success else {
            throw Failure.cannotSetCaret
        }
        return editor
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private func verifyTimeout(engine: WhisperKitTranscriptionEngine) async throws {
        Probe.stage = "timeoutSetup"
        let audio = try WorkflowAudio(root: root, phase: phase)
        let other = try await Probe.waitForOwnedEditor(app: app, document: sibling)
        let editor = try await focusOriginal()
        service.requiresOriginalCursor = true
        let provider = WorkflowDelayedWriter()
        defer { Task { await provider.release() } }
        let coordinator = ScribeCoordinator(
            audioCaptureService: audio, transcriptionEngine: engine, provider: provider,
            contextService: service, sessionArbiter: VoiceSessionArbiter(), generationTimeout: .seconds(2)
        )
        owner.coordinator = coordinator
        coordinator.installPersistentMemoryContext(memory)
        let id = UUID()
        try await coordinator.beginDirectDictation(captureSelectedText: false, actionID: id)
        await coordinator.finishRecording()

        Probe.stage = "timedOut"
        guard coordinator.failure == .provider(.timedOut), coordinator.canReviewLiteralAfterFailure,
              coordinator.reviewedResult == nil, let actual = coordinator.literalRecoveryTranscript,
              Self.words(actual) == Self.words(Self.speech),
              let request = await provider.request, request.id == id,
              request.input.userMessage.contains(Self.fact), !request.input.userMessage.contains("Omar"),
              let pending = await provider.heldText, Self.validPilot(pending, client: "Nila") else {
            throw Failure.lateReply
        }
        coordinator.useLiteralTranscript()
        guard coordinator.isTranscriptOnly, !coordinator.canRetryGeneration,
              coordinator.sessionFactsReviewSource == nil,
              coordinator.reviewedResult?.text.utf8.elementsEqual(actual.utf8) == true else {
            throw Failure.unexpectedRecovery
        }

        Probe.stage = "moveSelection"
        var selection = CFRange(location: 0, length: 9)
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              Probe.text(kAXValueAttribute as CFString, from: editor) == Probe.initialText,
              let range = AXValueCreate(.cfRange, &selection),
              AXUIElementSetAttributeValue(editor, kAXSelectedTextRangeAttribute as CFString, range) == .success,
              Probe.text(kAXSelectedTextAttribute as CFString, from: editor) == "SYNTHETIC" else {
            throw Failure.movedRange
        }
        do {
            try await coordinator.insertReviewedResult()
            throw Failure.unsafeReplay
        } catch ScribeContextError.cursorUnverified {}
        guard let copy = coordinator.prepareReviewedCopy(),
              coordinator.stillOwnsCopy(copy), copy.text.utf8.elementsEqual(actual.utf8) else {
            throw Failure.unexpectedRecovery
        }

        // Another signed process changes only this unique private board while
        // the original, correctly bound answer is still held by the provider.
        Probe.stage = "privateCopy"
        let token = UUID()
        let board = WorkflowClipboardPeer.board(token)
        defer { board.releaseGlobally() }
        let writer = SystemTextPasteboardWriter(pasteboard: board)
        guard writer.replaceContents(with: token.uuidString) else { throw Failure.privateCopy }
        let initial = writer.changeCount
        try await WorkflowClipboardPeer.copyInOtherProcess(token)
        let changed = writer.changeCount
        guard initial != changed, board.string(forType: .string) == WorkflowClipboardPeer.newValue else {
            throw Failure.privateCopy
        }

        Probe.stage = "lateReply"
        await provider.release()
        for _ in 0..<100 {
            if await provider.returnedAfterCancellation { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard await provider.returnedAfterCancellation else { throw Failure.lateReply }
        try await Task.sleep(for: .milliseconds(100))
        let outcome = writer.replaceContents(with: copy.text, ifUnchangedSince: initial) {
            coordinator.stillOwnsCopy(copy)
        }
        guard outcome == .ownershipChanged, writer.changeCount == changed,
              board.string(forType: .string) == WorkflowClipboardPeer.newValue,
              coordinator.stillOwnsCopy(copy), coordinator.isTranscriptOnly,
              coordinator.reviewedResult?.text.utf8.elementsEqual(actual.utf8) == true,
              coordinator.takeUnpolishedDraftForCopy()?.utf8.elementsEqual(actual.utf8) == true,
              coordinator.sessionFactsReviewSource == nil,
              Probe.text(kAXSelectedTextAttribute as CFString, from: editor) == "SYNTHETIC",
              Probe.text(kAXValueAttribute as CFString, from: editor) == Probe.initialText,
              Probe.text(kAXValueAttribute as CFString, from: other) == Probe.initialText,
              audio.starts == 1, delivery.writeCount == 0, delivery.returnCount == 0 else {
            throw Failure.unexpectedRecovery
        }
        await coordinator.cancel()
        guard coordinator.prepareReviewedCopy() == nil, !coordinator.stillOwnsCopy(copy),
              writer.changeCount == changed else { throw Failure.unsafeReplay }
        print("timeout=true moved_selection_refused=true original_preserved=true late_reply_ignored=true")
        print("private_peer_changed=true peer_copy_preserved=true no_event=true sibling_unchanged=true")
    }

    @available(macOS 26.0, *)
    private func verifySpeechAndReview(engine: WhisperKitTranscriptionEngine) async throws {
        Probe.stage = "speechSetup"
        let audio = try WorkflowAudio(root: root, phase: phase)
        let other = try await Probe.waitForOwnedEditor(app: app, document: sibling)
        let editor = try await focusOriginal()
        let shouldSwitch = phase != .refine
        let provider = WorkflowWriter { [weak self] in
            guard let self, let transcript = self.owner.coordinator?.literalTranscript else {
                throw Failure.invalidSpeech
            }
            if shouldSwitch {
                Probe.stage = "switchWhileGenerating"
                _ = try await Probe.waitForOwnedEditor(app: self.app, document: self.sibling)
            }
            return transcript
        }
        let coordinator = ScribeCoordinator(
            audioCaptureService: audio, transcriptionEngine: engine, provider: provider,
            contextService: service, sessionArbiter: VoiceSessionArbiter()
        )
        owner.coordinator = coordinator
        coordinator.installPersistentMemoryContext(memory)
        var menuHandle: PausedDraftHandle?
        memory.onPausedDraftChange = { menuHandle = $0 }
        let id = UUID()
        Probe.stage = "speech"
        try await coordinator.beginDirectDictation(captureSelectedText: false, actionID: id)
        await coordinator.finishRecording()
        guard let first = await provider.requests.first, first.id == id,
              let actualSpeech = await provider.spokenText, Self.words(actualSpeech) == Self.words(Self.speech)
        else {
            // Diagnose routing without logging speech, provider messages or field contents.
            let started = audio.starts == 1
            let dispatched = await provider.requests.first?.id == id
            let captured = await provider.spokenText != nil
            let owned = NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
            print("audio_started=\(started) request_dispatched=\(dispatched) transcript_captured=\(captured) editor_frontmost=\(owned)")
            switch coordinator.failure {
            case .context: Probe.stage = "speechContext"
            case .transcription, .transcriptionEmpty: Probe.stage = "speechRecognition"
            case .memoryUnavailable, .persistentMemoryUnavailable, .memoryAmbiguous: Probe.stage = "speechMemory"
            case .captureInterrupted: Probe.stage = "speechInterrupted"
            case .provider, .capability: Probe.stage = "speechProvider"
            default:
                if captured { Probe.stage = "speechMismatch" }
            }
            throw Failure.invalidSpeech
        }
        let result = await provider.firstResult
        let projected = try ScribeRequestPolicy.providerSafeInput(
            for: .directDictation(processedDictation: actualSpeech), destination: .legacyLocal,
            memoryFacts: [Self.fact]
        )
        let hasFact = first.input.userMessage.contains(Self.fact)
        let wasPrepared = first.input.preparedDraft != nil
        let hasModelResult = result != nil
        print("fact_present=\(hasFact) prepared=\(wasPrepared) local_result=\(hasModelResult) same_route=\(projected == first.input)")
        if let result {
            let words = Self.words(result)
            print("recipient=\(words.contains("nila")) subject=\(words.contains("pilot")) day=\(words.contains("friday")) tentative=\(result.lowercased().contains("tentativ"))")
        }
        Probe.stage = "reviewRequest"
        guard projected == first.input, hasFact, !first.input.systemMessage.contains(Self.fact),
              !first.input.userMessage.contains("Violet"), !first.input.userMessage.contains("Omar"),
              !first.input.userMessage.contains("Neela"),
              let draft = result, Self.validPilot(draft, client: "Nila") else {
            throw Failure.wrongRequest
        }
        guard Probe.text(kAXValueAttribute as CFString, from: editor) == Probe.initialText,
              Probe.text(kAXValueAttribute as CFString, from: other) == Probe.initialText else {
            throw Failure.prematureInsertion
        }
        print("transcribed_exact_words=true saved_fact_only=true tentative_friday=true automatic_insertion=false")
        if phase == .refine {
            try await verifyRefinement(coordinator, provider: provider, originalDraft: draft)
            guard audio.starts == 2, delivery.writeCount == 0, delivery.returnCount == 0,
                  Probe.text(kAXValueAttribute as CFString, from: editor) == Probe.initialText,
                  Probe.text(kAXValueAttribute as CFString, from: other) == Probe.initialText else {
                throw Failure.prematureInsertion
            }
            return
        }

        Probe.stage = "paused"
        guard case let .memoryNotice(notice) = coordinator.state, notice.isPausedDraft,
              let handle = menuHandle, handle.id == id, handle.expiresAt > .now,
              handle.expiresAt <= Date.now.addingTimeInterval(120),
              !notice.detail.contains("Nila"), coordinator.reviewedResult == nil,
              coordinator.takeReviewedDraftForCopy() == nil else { throw Failure.heldDraft }
        await coordinator.reviewPausedDraft(requestID: id)
        guard coordinator.reviewedResult == nil, coordinator.sessionFactsReviewSource == nil,
              coordinator.takeReviewedDraftForCopy() == nil, menuHandle == handle else {
            throw Failure.wrongDocument
        }
        await coordinator.dismissPanel()
        Probe.stage = "siblingFreshRequest"
        try await bind(sibling)
        guard try records().map(\.text) == [Self.other] else { throw Failure.wrongDocument }
        let otherRequest = "Draft an introduction for the client about the workshop."
        let second = try input(
            expected: Self.other,
            forbidden: ["Nila", "Neela", "Violet", "pilot", "Thursday", "Friday", "promise a launch", draft],
            speech: otherRequest
        )
        guard second.userMessage.contains(otherRequest) else { throw Failure.wrongRequest }
        guard !second.userMessage.contains(Self.fact) && !second.systemMessage.contains(Self.fact) else {
            throw Failure.wrongRequest
        }
        unbind()
        let target = try await focusOriginal()
        Probe.stage = "recovery"
        if phase == .menu {
            Probe.stage = "visibleMenu"
            let selected = try VisiblePausedDraftMenu().select(handle)
            guard selected == menuHandle, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
            else { throw Failure.recoveryFailed }
            Probe.stage = "menuReview"
            await coordinator.reviewPausedDraft(requestID: selected.id, fromMenu: true)
        } else {
            try await coordinator.beginDirectDictation(captureSelectedText: false, mode: .savedMemory)
            await coordinator.finishRecording()
        }
        guard let recovered = coordinator.reviewedResult, recovered.requestID != id,
              recovered.text.utf8.elementsEqual(draft.utf8), menuHandle == nil,
              coordinator.editableDraft?.text == draft,
              coordinator.sessionFactsReviewSource?.facts == [Self.fact],
              coordinator.sessionFactsReviewSource?.kind == .saved,
              coordinator.reviewedHistoryDraft() == nil, await provider.requests.count == 1,
              audio.starts == (phase == .menu ? 1 : 2) else { throw Failure.recoveryFailed }

        Probe.stage = "editRecovered"
        guard let base = coordinator.editableDraft, coordinator.authorizeDraftEdit(baseVersionID: base.id) else {
            throw Failure.recoveryFailed
        }
        let edit = "Nila, the Friday pilot is still tentative."
        guard edit != recovered.text else { throw Failure.unexpectedReview }
        try coordinator.editReviewedDraft(edit, baseVersionID: base.id)
        guard coordinator.reviewedResult?.text == edit, coordinator.editableDraft?.id != base.id,
              coordinator.sessionFactsReviewSource?.facts == [Self.fact], menuHandle == nil,
              delivery.writeCount == 0, delivery.returnCount == 0, await provider.requests.count == 1
        else { throw Failure.recoveryFailed }
        coordinator.undoRefinement()
        guard coordinator.reviewedResult?.text.utf8.elementsEqual(recovered.text.utf8) == true,
              coordinator.editableDraft?.id == base.id,
              coordinator.sessionFactsReviewSource?.facts == [Self.fact] else { throw Failure.undo }

        Probe.stage = "insertOnce"
        guard Probe.text(kAXValueAttribute as CFString, from: target) == Probe.initialText,
              Probe.text(kAXValueAttribute as CFString, from: other) == Probe.initialText else {
            throw Failure.prematureInsertion
        }
        guard delivery.writeCount == 0, delivery.returnCount == 0 else { throw Failure.prematureInsertion }
        delivery.authorized = recovered.text
        try await coordinator.insertReviewedResult()
        let expected = Probe.initialText + recovered.text
        try await Probe.waitForExactText(expected, in: target, failure: .insertionReadbackMismatch)
        guard case .succeeded = coordinator.state else { throw Failure.insertionRejected }
        await coordinator.reviewPausedDraft(requestID: id, fromMenu: true)
        guard coordinator.reviewedResult == nil, memory.pausedDraft == nil else { throw Failure.unexpectedRecovery }
        do {
            try await coordinator.insertReviewedResult()
            throw Failure.secondInsertion
        } catch ScribeCoordinatorError.insertionAlreadyCompleted {}
        try await Task.sleep(for: .milliseconds(200))
        var value: CFTypeRef?
        var caret = CFRange()
        let process = AXUIElementCreateApplication(app.processIdentifier)
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              let focused = Probe.element(kAXFocusedUIElementAttribute as CFString, from: process), CFEqual(focused, target),
              AXUIElementCopyAttributeValue(target, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cfRange, &caret),
              caret.length == 0, caret.location == expected.utf16.count,
              Probe.text(kAXValueAttribute as CFString, from: target)?.utf8.elementsEqual(expected.utf8) == true,
              Probe.text(kAXValueAttribute as CFString, from: other) == Probe.initialText,
              delivery.writeCount == 1, delivery.returnCount == 0, delivery.authorized == nil,
              await provider.requests.count == 1 else { throw Failure.wrongCaret }
        print("switched=true other_refused=true recovered_once=true edited=true undo_exact=true insertion_exact=true focus=true caret=true sibling_unchanged=true no_return=true")
    }

    @available(macOS 26.0, *)
    private func verifyRefinement(
        _ coordinator: ScribeCoordinator, provider: WorkflowWriter, originalDraft: String
    ) async throws {
        Probe.stage = "sourceReview"
        guard let source = coordinator.sessionFactsReviewSource, source.kind == .saved,
              source.facts == [Self.fact], let detail = source.detail(at: 0),
              detail.kind == .saved, !detail.corrected, detail.expiresAt > .now,
              coordinator.reviewedResult?.text == originalDraft, coordinator.canRefineReviewedDraft else {
            throw Failure.unexpectedReview
        }
        Probe.stage = "shorter"
        try await coordinator.beginRefinement()
        await coordinator.finishRecording()
        let calls = await provider.requests
        guard calls.count == 2, let revision = calls.last, revision.id != calls.first?.id,
              revision.input.userMessage.contains(originalDraft),
              !revision.input.userMessage.contains(Self.fact), !revision.input.systemMessage.contains(Self.fact),
              let revised = coordinator.reviewedResult?.text,
              Self.validPilot(revised, client: "Nila"), revised.utf8.count < originalDraft.utf8.count,
              coordinator.canUndoRefinement, let options = coordinator.comparisonOptions,
              options.hasPrevious else { throw Failure.refinement }
        coordinator.toggleComparison(versionID: options.versionID)
        guard let comparison = coordinator.comparison,
              comparison.previous.map(\.text).joined().utf8.elementsEqual(originalDraft.utf8),
              comparison.current.map(\.text).joined().utf8.elementsEqual(revised.utf8) else {
            throw Failure.comparison
        }
        coordinator.undoRefinement()
        guard coordinator.reviewedResult?.text.utf8.elementsEqual(originalDraft.utf8) == true,
              coordinator.sessionFactsReviewSource?.facts == [Self.fact] else { throw Failure.undo }
        print("source_kind_saved=true expiry=true shorter=true comparison=true undo_exact=true")
        Probe.stage = "exclude"
        let priorCount = await provider.requests.count
        guard let after = coordinator.sessionFactsReviewSource,
              await coordinator.regenerateWithoutSessionFacts(id: after.id) else { throw Failure.unexpectedReview }
        let sent = await provider.requests
        guard sent.count == priorCount + 1, let last = sent.last, last.id != source.id,
              ![last.input.systemMessage, last.input.userMessage, last.input.preparedDraft ?? ""].contains(
                where: { $0.contains("Nila") || $0.contains("Neela") || $0.contains(Self.fact) }
              ), coordinator.sessionFactsReviewSource == nil else { throw Failure.privacy }
        await coordinator.dismissPanel()
        try await bind(original)
        guard try records().map(\.text) == [Self.fact] else { throw Failure.privacy }
        print("excluded_from_next_request=true saved_record_preserved=true")
    }
    #endif
}

/// Present the real SwiftUI submenu and perform only its enabled Review
/// item while AppKit is tracking it. This sends no global key or mouse event.
@available(macOS 14.4, *)
@MainActor
private final class VisiblePausedDraftMenu: NSObject {
    private var tracking = false
    private var selected: [PausedDraftHandle] = []
    private var discarded = false
    private var displayedDeadline = false

    @objc private func beganTracking(_ notification: Notification) { tracking = true }

    @objc private func chooseReview(_ timer: Timer) {
        guard let menu = timer.userInfo as? NSMenu else { return }
        defer { menu.cancelTrackingWithoutAnimation() }
        let index = menu.indexOfItem(withTitle: "Review in original document")
        guard tracking, index >= 0, let item = menu.item(at: index), item.isEnabled, !item.isHidden,
              menu.item(withTitle: "Discard draft") != nil else { return }
        displayedDeadline = menu.items.contains { !$0.isHidden && $0.title.hasPrefix("Available until ") }
        guard displayedDeadline else { return }
        menu.performActionForItem(at: index)
    }

    func select(_ draft: PausedDraftHandle) throws -> PausedDraftHandle {
        _ = NSApplication.shared
        let content = PausedComposeDraftMenuContent(
            draft: draft, review: { [weak self] in self?.selected.append($0) },
            discard: { [weak self] _ in self?.discarded = true }
        )
        let menu = NSHostingMenu(rootView: content)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(beganTracking(_:)),
                           name: NSMenu.didBeginTrackingNotification, object: menu)
        defer { center.removeObserver(self, name: NSMenu.didBeginTrackingNotification, object: menu) }
        guard let screen = NSScreen.main, draft.expiresAt > Date.now else {
            throw ComposeTextEditSurfaceProbe.Failure.recoveryFailed
        }
        let timer = Timer(timeInterval: 0.3, target: self, selector: #selector(chooseReview(_:)),
                          userInfo: menu, repeats: false)
        defer { timer.invalidate() }
        RunLoop.main.add(timer, forMode: .eventTracking)
        RunLoop.main.add(timer, forMode: .common)
        let point = NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.maxY - 40)
        _ = menu.popUp(positioning: nil, at: point, in: nil)
        print("menu_tracking=\(tracking) deadline_visible=\(displayedDeadline) review_selected=\(selected == [draft]) discard_selected=\(discarded)")
        guard tracking, displayedDeadline, selected == [draft], !discarded, draft.expiresAt > Date.now,
              let current = selected.first else { throw ComposeTextEditSurfaceProbe.Failure.recoveryFailed }
        return current
    }
}

/// The probe observes only Cadence's insertion calls. It never monitors other
/// keyboard traffic. Forward the approved Unicode write to production and
/// reject any unreviewed write or attempt to press Return.
@MainActor
private final class WorkflowDelivery: TextInsertionServing {
    private let underlying = TextInsertionService()
    var authorized: String?
    private(set) var writeCount = 0
    private(set) var returnCount = 0

    func insert(_ text: String) async throws {
        writeCount += 1
        throw ComposeTextEditSurfaceProbe.Failure.insertionRejected
    }

    func insert(
        _ text: String, mode: UnicodeDeliveryMode,
        checkingContinuation: @MainActor (_ postedUTF16Count: Int) async throws -> Void
    ) async throws {
        writeCount += 1
        guard writeCount == 1, authorized?.utf8.elementsEqual(text.utf8) == true,
              text.rangeOfCharacter(from: .newlines) == nil else {
            throw ComposeTextEditSurfaceProbe.Failure.insertionRejected
        }
        authorized = nil
        try await underlying.insert(text, mode: mode, checkingContinuation: checkingContinuation)
    }

    func pressReturn(into capture: ApplicationTargetCapture, whileCurrent: @MainActor () -> Bool) async throws {
        returnCount += 1
        throw ComposeTextEditSurfaceProbe.Failure.insertionRejected
    }
}

@MainActor
private final class WorkflowOwner {
    weak var coordinator: ScribeCoordinator?
    var manual: UUID?
    var current: UUID? { manual ?? coordinator?.activeRequestID }
}

/// Never captures a microphone. Each start consumes one generated utterance.
private final class WorkflowAudio: AudioCaptureServing {
    private let clips: [GeneratedSpeech]
    private(set) var starts = 0
    private var active: GeneratedSpeech?

    init(root: URL, phase: TextEditWorkflow.Phase) throws {
        var names = ["pilot"]
        if phase == .voice { names.append("recover") }
        if phase == .refine { names.append("shorter") }
        clips = try names.map { try GeneratedSpeech(url: root.appendingPathComponent($0 + ".pcm")) }
    }

    func startCapture(chunkHandler: @escaping @Sendable (AudioChunk, Double) -> Void) throws {
        guard active == nil, clips.indices.contains(starts) else { throw ComposeTextEditSurfaceProbe.Failure.invalidSpeech }
        let clip = clips[starts]
        starts += 1
        active = clip
        try clip.startCapture(chunkHandler: chunkHandler)
    }

    func stopCapture() -> AudioCaptureSessionMetrics {
        defer { active = nil }
        return active?.stopCapture() ?? .init(
            duration: 0, frameCount: 0, sampleRate: 16_000, speechDetected: false, speechFrameCount: 0, peakLevel: 0
        )
    }
}

#if canImport(FoundationModels)
/// Record requests only in this process. The hook moves focus once during the
/// first in-flight request. The real local provider owns every successful result.
@available(macOS 26.0, *)
private actor WorkflowWriter: ScribeProvider {
    private let underlying = FoundationModelsScribeProvider()
    nonisolated var capabilities: ScribeProviderCapabilities { underlying.capabilities }
    private(set) var requests: [ScribeProviderRequest] = []
    private(set) var firstResult: String?
    private(set) var spokenText: String?
    private let firstDispatch: @MainActor @Sendable () async throws -> String

    init(firstDispatch: @escaping @MainActor @Sendable () async throws -> String) {
        self.firstDispatch = firstDispatch
    }

    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        requests.append(request)
        let first = requests.count == 1
        if first { spokenText = try await firstDispatch() }
        let result = try await underlying.generate(request)
        if first { firstResult = result.text }
        return result
    }
}
#endif

/// Simulates an uncooperative provider. The reply was produced and bound by
/// the local provider before the timeout. Its contents and ID stay intact.
#if canImport(FoundationModels)
@available(macOS 26.0, *)
private actor WorkflowDelayedWriter: ScribeProvider {
    private let local = FoundationModelsScribeProvider()
    nonisolated var capabilities: ScribeProviderCapabilities { local.capabilities }
    private(set) var request: ScribeProviderRequest?
    private(set) var heldText: String?
    private(set) var returnedAfterCancellation = false
    private var wait: CheckedContinuation<Void, Never>?
    private var released = false

    func generate(_ request: ScribeProviderRequest) async throws -> ScribeResult {
        guard self.request == nil else { throw ScribeProviderError.invalidResult }
        self.request = request
        let result = try await local.generate(request)
        heldText = result.text
        if !released { await withCheckedContinuation { wait = $0 } }
        returnedAfterCancellation = Task.isCancelled
        return result
    }

    func release() {
        released = true
        wait?.resume()
        wait = nil
    }
}
#endif

/// Both processes derive a private board name from a fresh UUID. The peer
/// accepts no pasteboard name or content argument and checks the sentinel.
@MainActor
enum WorkflowClipboardPeer {
    static let newValue = "Synthetic copy from a second process"

    static func board(_ id: UUID) -> NSPasteboard {
        NSPasteboard(name: .init("com.example.Cadence.Workflow." + id.uuidString))
    }

    static func replaceSentinel(token: String) -> Bool {
        guard let id = UUID(uuidString: token), id.uuidString == token else { return false }
        let privateBoard = board(id)
        let writer = SystemTextPasteboardWriter(pasteboard: privateBoard)
        let generation = writer.changeCount
        guard privateBoard.string(forType: .string) == token else { return false }
        return writer.replaceContents(with: newValue, ifUnchangedSince: generation) == .copied
    }

    static func copyInOtherProcess(_ id: UUID) async throws {
        let peer = Process()
        peer.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        peer.arguments = ["--private-copy", id.uuidString]
        peer.standardInput = FileHandle.nullDevice
        peer.standardOutput = FileHandle.nullDevice
        peer.standardError = FileHandle.nullDevice
        try peer.run()
        defer { if peer.isRunning { peer.terminate() } }
        for _ in 0..<500 {
            if !peer.isRunning { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard !peer.isRunning, peer.terminationReason == .exit, peer.terminationStatus == 0,
              peer.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            throw ComposeTextEditSurfaceProbe.Failure.privateCopy
        }
    }
}
