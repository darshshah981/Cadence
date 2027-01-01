import AppKit
import Foundation
import Testing
@testable import Cadence

struct ScribeNotchPresentationTests {
    @Test @MainActor
    func reviewedTextLabelsNeverCallManualEditsOrOriginalWordsPolished() {
        let result = ScribeResult(requestID: UUID(), text: "Please send the invoice.")
        let model = ScribeNotchViewModel()
        model.setReducedMotion(true)
        let original = "ask for the invoice"
        #expect(ScribeDraftLabel.resolve(source: nil, spoken: nil, written: result.text, wordsOnly: false) == nil)
        #expect(ScribeDraftLabel.resolve(source: .originalGeneration, spoken: result.text + " ",
                                         written: result.text, wordsOnly: false) == .yourWords)
        for source in [ScribeDraftRevisionSource.originalGeneration, .manualEdit, .originalTranscript, .voiceRefinement] {
            let label = ScribeDraftLabel.resolve(source: source, spoken: original, written: result.text, wordsOnly: false)
            let expected: ScribeDraftLabel = source == .manualEdit ? .edited : source == .originalTranscript ? .yourWords : .polished
            #expect(label == expected)
            var review = ScribeNotchPresentation.project(state: .reviewing(result), literalTranscript: original, failureMessage: nil)
            review.draftLabel = label
            model.apply(review)
            #expect(model.statusText == expected.title)
            #expect(model.displayedResult == result.text)
            #expect(model.showsDraftActions)
        }
        #expect(ScribeDraftLabel.resolve(source: .originalGeneration, spoken: original,
                                         written: result.text, wordsOnly: true) == .yourWords)
    }

    private let requestID = UUID()

    @Test
    func panelTitleAndSpontaneousSpeechNeverReadContent() throws {
        let secret = "Private-\(UUID())"
        let result = ScribeResult(requestID: requestID, text: secret)
        let states: [ScribeSessionState] = [
            .generatingSlow(requestID: requestID), .reviewing(result), .insertionRecovery(result),
            .failed(requestID: requestID, error: .invalidResult),
            .persistentMemoryProposal(.init(requestID: requestID, proposalID: UUID(), fact: secret, replacingFact: secret)),
            .persistentMemoryForgetProposal(.init(requestID: requestID, proposalID: UUID(), factCount: 1, selectedFact: secret)),
            .memoryNotice(.init(requestID: requestID, title: secret, detail: secret))
        ]
        for state in states {
            let panel = ScribeNotchPresentation.project(state: state, literalTranscript: secret, failureMessage: secret)
            let message = try #require(ScribeReviewSpeech.message(for: state, hasRecoveryWords: true))
            for text in [panel.windowTitle, message] {
                #expect(!text.isEmpty)
                #expect(!text.contains(secret))
                #expect(!text.contains(requestID.uuidString))
            }
        }
    }

    @Test
    func spokenReviewDistinguishesAnEditFromNewWordsAndUnconfirmedDelivery() throws {
        let result = ScribeResult(requestID: requestID, text: "Local draft")
        let review = ScribeSessionState.reviewing(result)
        #expect(ScribeReviewSpeech.literalCount(0) == nil)
        #expect(ScribeReviewSpeech.literalCount(1) == "1 exact literal")
        #expect(ScribeReviewSpeech.literalCount(3) == "3 exact literals")
        let first = try #require(ScribeReviewSpeech.message(for: review, literalCount: 1))
        #expect(first.contains("1 exact literal"))
        #expect(first.contains("Shift Command R"))
        #expect(ScribeReviewSpeech.message(for: review, updatedDraft: true)?.hasPrefix("Draft updated") == true)
        #expect(ScribeReviewSpeech.message(for: review, transcriptOnly: true)?.hasPrefix("Transcript ready") == true)
        let uncertain = try #require(ScribeReviewSpeech.message(for: .insertionRecovery(result), uncertainInsertion: true))
        #expect(uncertain.contains("unconfirmed"))
        #expect(!uncertain.contains("try again"))
        let sent = try #require(ScribeReviewSpeech.message(for: .succeeded(requestID: requestID)))
        #expect(sent.contains("Check the destination"))
        #expect(!sent.contains("Inserted"))
    }

    @Test
    func recordingOwnsCaptureFeedbackAndRecoverableErrorsHaveDistinctMessages() throws {
        let silent: [ScribeSessionState] = [.idle, .listening(requestID: requestID),
            .transcribing(requestID: requestID), .generating(requestID: requestID), .inserting(requestID: requestID)]
        for state in silent { #expect(ScribeReviewSpeech.message(for: state) == nil) }
        let failure = ScribeSessionState.failed(requestID: requestID, error: .invalidResult)
        #expect(ScribeReviewSpeech.message(for: failure, emptySpeech: true)?.contains("No speech") == true)
        #expect(ScribeReviewSpeech.message(for: failure, hasRecoveryWords: true)?.contains("original words") == true)
        #expect(ScribeReviewSpeech.message(for: failure)?.contains("original words") == false)
        let timedOut = ScribeSessionState.failed(requestID: requestID, error: .timedOut)
        #expect(ScribeReviewSpeech.message(for: timedOut)?.contains("timed out") == true)
        let offline = ScribeSessionState.failed(requestID: requestID, error: .offline)
        #expect(ScribeReviewSpeech.message(for: offline)?.contains("offline") == true)
    }

    @Test
    func savedFactReviewSourceIdentifiesDurableFactsAndOffersExplicitExclusion() {
        let source = ScribeSessionFactsReviewSource(
            id: requestID, facts: ["A saved project fact."], recordIDs: [UUID()], kind: .saved
        )
        #expect(source.status == "Saved facts · This Mac")
        #expect(source.allowsRegeneration)
        #expect(source.facts == ["A saved project fact."])
    }

    @Test
    func listeningKeepsTheNotchHiddenAndUsesTheScribePill() {
        let projection = ScribeNotchPresentation.project(
            state: .listening(requestID: requestID),
            literalTranscript: nil,
            failureMessage: nil
        )

        #expect(projection.content == .hidden)
        #expect(projection.pill == .listening)
    }

    @Test
    func transcribingOpensAnEmptyNotchBeforeTextIsAvailable() {
        let projection = ScribeNotchPresentation.project(
            state: .transcribing(requestID: requestID),
            literalTranscript: nil,
            failureMessage: nil
        )

        #expect(projection.content == .transcribing)
        #expect(projection.pill == .transcribing)
        #expect(!projection.allowsReviewActions)
    }

    @Test
    func generationTypesOnlyTheProcessedLocalTranscript() {
        let projection = ScribeNotchPresentation.project(
            state: .generating(requestID: requestID),
            literalTranscript: "Send the revised deck today.",
            failureMessage: nil
        )

        #expect(projection.content == .typingTranscript("Send the revised deck today.", isSlow: false))
        #expect(projection.pill == .transcribing)
        #expect(!projection.allowsReviewActions)
    }

    @Test @MainActor
    func transcriptRecoveryOffersReviewWithoutRepresentingSpeechAsModelOutput() {
        let result = ScribeResult(requestID: requestID, text: "Original spoken words")
        let failure = ScribeNotchPresentation.project(
            state: .failed(requestID: requestID, error: .offline),
            literalTranscript: result.text, failureMessage: "Offline",
            canRetryGeneration: true, literalFailureGeneration: 7
        )
        #expect(failure.literalFailureGeneration == 7)
        let missing = ScribeNotchPresentation.project(
            state: .failed(requestID: requestID, error: .offline),
            literalTranscript: nil, failureMessage: "Offline", literalFailureGeneration: 7
        )
        #expect(missing.literalFailureGeneration == nil)
        let ready = ScribeNotchPresentation.project(
            state: .reviewing(result), literalTranscript: result.text, failureMessage: nil, transcriptOnly: true
        )
        let model = ScribeNotchViewModel()
        model.apply(ready)
        #expect(ready.content == .ready(result))
        #expect(model.statusText == "Your words")
        #expect(model.displayedResult == result.text)
        #expect(!model.showsRefinementActions)
        #expect(model.permitsReviewedInsertion)
    }

    @Test
    func polishedResultMakesReviewActionsImmediatelyAvailable() {
        let result = ScribeResult(
            requestID: requestID,
            text: "I finished the revised deck. We can send it today."
        )
        let projection = ScribeNotchPresentation.project(
            state: .reviewing(result),
            literalTranscript: "finished the revised deck we can send it today",
            failureMessage: nil
        )

        #expect(projection.content == .replacing(
            source: "finished the revised deck we can send it today",
            result: result
        ))
        #expect(projection.pill == .transcribing)
        #expect(projection.allowsReviewActions)
    }

    @Test @MainActor
    func screenDraftReviewDisablesTheOriginalDraftInsertionShortcut() {
        let model = ScribeNotchViewModel()
        let result = ScribeResult(requestID: requestID, text: "Original draft")
        model.apply(.project(
            state: .reviewing(result), literalTranscript: "Original words",
            failureMessage: nil
        ))
        model.updateScreenDraftPhase(.awaitingCaptureApproval)
        #expect(model.isInspectingContext)
        #expect(!model.permitsReviewedInsertion)
        #expect(ScribeReviewKeyboardPolicy.commands(
            for: model.presentation.content,
            isInspectingSource: model.isInspectingContext,
            permitsInsertion: model.permitsReviewedInsertion
        ).isEmpty)
        model.updateScreenDraftPhase(.ready("Copy-only draft"))
        #expect(!model.permitsReviewedInsertion)
        model.updateScreenDraftPhase(.idle)
        #expect(model.permitsReviewedInsertion)
    }

    @Test
    func durableFactProposalShowsExactFactWithoutGlobalInsertShortcut() {
        let proposal = ComposePersistentMemoryReviewProposal(
            requestID: requestID, proposalID: UUID(),
            fact: "The synthetic project uses SwiftUI."
        )
        let projection = ScribeNotchPresentation.project(
            state: .persistentMemoryProposal(proposal),
            literalTranscript: "Cadence, remember for later that the synthetic project uses SwiftUI.",
            failureMessage: nil
        )
        #expect(projection.content == .persistentMemoryProposal(proposal))
        #expect(projection.allowsReviewActions)
        #expect(ScribeReviewKeyboardPolicy.commands(for: projection.content).isEmpty)
        #expect(ScribeActionPolicy.actions(
            for: .persistentMemoryProposal(proposal), hasLiteralTranscript: true,
            canRetryGeneration: false
        ).isEmpty)
    }

    @Test
    func durableForgetProposalOffersReviewWithoutGlobalInsertShortcut() {
        let proposal = ComposePersistentMemoryForgetReview(
            requestID: requestID, proposalID: UUID(), factCount: 2
        )
        let projection = ScribeNotchPresentation.project(
            state: .persistentMemoryForgetProposal(proposal),
            literalTranscript: "Cadence, forget saved facts for this document",
            failureMessage: nil
        )
        #expect(projection.content == .persistentMemoryForgetProposal(proposal))
        #expect(projection.allowsReviewActions)
        #expect(ScribeReviewKeyboardPolicy.commands(for: projection.content).isEmpty)
        #expect(ScribeActionPolicy.actions(
            for: .persistentMemoryForgetProposal(proposal), hasLiteralTranscript: true,
            canRetryGeneration: false
        ).isEmpty)
    }

    @Test
    func terminalStatesCloseTheNotchInsteadOfRetainingContent() {
        for state in [
            ScribeSessionState.succeeded(requestID: requestID),
            .cancelled(requestID: requestID),
            .idle
        ] {
            let projection = ScribeNotchPresentation.project(
                state: state,
                literalTranscript: "must not remain visible",
                failureMessage: nil
            )

            #expect(projection.content == .hidden)
        }
    }

    @Test
    func insertionFailureKeepsThePolishedDraftAndExplainsRecovery() {
        let result = ScribeResult(requestID: requestID, text: "Keep this polished draft.")
        let projection = ScribeNotchPresentation.project(
            state: .insertionRecovery(result),
            literalTranscript: "keep polished draft",
            failureMessage: "Return to the original insertion point."
        )

        #expect(projection.content == .insertionRecovery(
            message: "Return to the original insertion point.",
            result: result
        ))
        #expect(projection.pill == .failed)
        #expect(projection.allowsReviewActions)
    }

    @Test
    func insertingImmediatelyHandsFocusBackToTheCapturedEditor() {
        let projection = ScribeNotchPresentation.project(
            state: .inserting(requestID: requestID),
            literalTranscript: "original words",
            failureMessage: nil
        )

        #expect(projection.requiresImmediateFocusHandoff)
        #expect(!projection.allowsReviewActions)
    }

    @Test
    func failureProjectsWhetherRetryMeansRetryOrRecordAgain() {
        let projection = ScribeNotchPresentation.project(
            state: .failed(requestID: requestID, error: .offline),
            literalTranscript: "retained words",
            failureMessage: "Provider offline.",
            canRetryGeneration: true
        )

        #expect(projection.content == .failure(
            message: "Provider offline.",
            literalTranscript: "retained words",
            recovery: .retryGeneration
        ))
        #expect(projection.allowsReviewActions)
    }

    @Test
    func missingProviderProjectsAContextualSetupAction() {
        let failure = ScribeProviderFailure(
            phase: .generation,
            category: .setupRequired,
            retryDisposition: .none
        )
        let projection = ScribeNotchPresentation.project(
            state: .failed(requestID: requestID, error: .unavailable),
            literalTranscript: nil,
            failureMessage: "Scribe needs an AI provider.",
            failureRecovery: .providerRecovery(for: failure)
        )

        #expect(projection.content == .failure(
            message: "Scribe needs an AI provider.",
            literalTranscript: nil,
            recovery: .setUpProvider
        ))
        #expect(projection.allowsReviewActions)
    }

    @Test
    func providerRecoveryOffersSetupForSavedProviderConfigurationErrors() {
        for category in [
            ScribeProviderFailureCategory.configurationInvalid,
            .credentialRejected
        ] {
            let failure = ScribeProviderFailure(
                phase: .generation,
                category: category,
                retryDisposition: .reconnect
            )

            #expect(
                ScribeNotchFailureRecovery.providerRecovery(for: failure)
                    == .reviewProvider
            )
        }
    }

    @Test
    func providerRecoveryDoesNotReplaceRetryForTransientFailures() {
        let offline = ScribeProviderFailure(
            phase: .generation,
            category: .transportUnavailable,
            retryDisposition: .manualNow
        )

        #expect(ScribeNotchFailureRecovery.providerRecovery(for: nil) == nil)
        #expect(
            ScribeNotchFailureRecovery.providerRecovery(for: offline)
                == .retryGeneration
        )
    }

    @Test
    func contextRecoveryPointsToTheRequiredDestination() {
        #expect(
            ScribeNotchFailureRecovery.contextRecovery(for: .noFocusedTarget)
                == .returnToTargetApp
        )
        #expect(
            ScribeNotchFailureRecovery.contextRecovery(for: .accessibilityDenied)
                == .openPermissions
        )
        #expect(
            ScribeNotchFailureRecovery.contextRecovery(for: .secureField) == nil
        )
        #expect(ScribeNotchFailureRecovery.contextRecovery(for: .captureCleared) == ScribeNotchFailureRecovery.none)
    }

    @Test
    func endedContextDoesNotOfferADeadRetryAction() {
        let presentation = ScribeNotchPresentation.project(
            state: .failed(requestID: UUID(), error: .unavailable), literalTranscript: nil,
            failureMessage: ScribeContextError.captureCleared.userMessage, canRetryGeneration: false,
            failureRecovery: .contextRecovery(for: .captureCleared)
        )
        #expect(presentation.content == .failure(
            message: ScribeContextError.captureCleared.userMessage, literalTranscript: nil, recovery: .none
        ))
    }

    @Test
    func retainedTextAndRecoveryActionsNeverAutoDismiss() {
        for (text, recovery) in [
            ("Keep my words", ScribeNotchFailureRecovery.none),
            (nil, .setUpProvider),
            (nil, .retryGeneration),
            (nil, .openPermissions)
        ] as [(String?, ScribeNotchFailureRecovery)] {
            let presentation = ScribeNotchPresentation(
                content: .failure(message: "Failed", literalTranscript: text, recovery: recovery),
                pill: .failed
            )
            #expect(ScribeNotchAutoDismissPolicy.delay(for: presentation) == nil)
        }
    }

    @Test
    func onlyTerminalAttentionAutoDismisses() {
        let failure = ScribeNotchPresentation(
            content: .failure(
                message: "Provider offline.",
                literalTranscript: nil,
                recovery: .none
            ),
            pill: .failed
        )
        let reviewed = ScribeNotchPresentation(
            content: .ready(
                ScribeResult(requestID: requestID, text: "Keep this draft.")
            ),
            pill: .scribed
        )
        let recovery = ScribeNotchPresentation(
            content: .insertionRecovery(
                message: "Insertion failed.",
                result: ScribeResult(
                    requestID: requestID,
                    text: "Keep this recoverable draft."
                )
            ),
            pill: .failed
        )

        #expect(ScribeNotchAutoDismissPolicy.delay(for: failure) == .seconds(6))
        #expect(ScribeNotchAutoDismissPolicy.delay(for: reviewed) == nil)
        #expect(ScribeNotchAutoDismissPolicy.delay(for: recovery) == nil)
    }
}

struct ScribeNotchGeometryTests {
    @Test
    func hardwareSurfaceUsesOutwardScreenAttachmentShoulders() {
        #expect(ScribeNotchGeometry.hardwareAttachmentShoulderRadius == 13)
        #expect(
            ScribeNotchGeometry.surfaceBottomCornerRadius
                - ScribeNotchGeometry.hardwareAttachmentShoulderRadius
                == 4
        )
        #expect(
            ScribeNotchMotion.canvasSize.width
                == ScribeNotchGeometry.surfaceSize.width + 26
        )
    }

    private let screen = NSRect(x: 0, y: 0, width: 1_512, height: 982)

    @Test
    func hardwareNotchSurfaceIsTopCenteredAndTouchesTheScreenTop() {
        let frame = ScribeNotchGeometry.expandedFrame(
            screenFrame: screen,
            surfaceSize: NSSize(width: 330, height: 176),
            hasHardwareNotch: true
        )

        #expect(frame == NSRect(x: 591, y: 806, width: 330, height: 176))
    }

    @Test
    func nonNotchedDisplayUsesAVisibleFloatingGap() {
        let frame = ScribeNotchGeometry.expandedFrame(
            screenFrame: screen,
            surfaceSize: NSSize(width: 330, height: 176),
            hasHardwareNotch: false
        )

        #expect(frame == NSRect(x: 591, y: 798, width: 330, height: 176))
    }

    @Test
    func oversizedSurfaceIsClampedInsideTheDisplay() {
        let frame = ScribeNotchGeometry.expandedFrame(
            screenFrame: NSRect(x: 100, y: 20, width: 300, height: 220),
            surfaceSize: NSSize(width: 420, height: 260),
            hasHardwareNotch: true
        )

        #expect(frame == NSRect(x: 100, y: 20, width: 300, height: 220))
    }

    @Test
    func reviewSurfaceUsesTrueBlackPixels() {
        #expect(ScribeNotchPalette.surfaceHex == 0x000000)
    }

    @Test
    func hardwareNotchReservesSpaceBeforeTheStatusRow() {
        #expect(ScribeNotchGeometry.hardwareNotchContentInset == 34)
    }

}

struct ScribeNotchTypingCadenceTests {
    @Test
    func shortAndLongDraftsUseAResponsiveBoundedCadence() {
        #expect(
            ScribeNotchMotion.typingDuration(
                characterCount: 12,
                maximumDuration: ScribeNotchMotion.sourceTypingMaximumDuration
            ) == 0.16
        )
        #expect(
            ScribeNotchMotion.typingDuration(
                characterCount: 500,
                maximumDuration: ScribeNotchMotion.sourceTypingMaximumDuration
            ) == 0.68
        )
        #expect(ScribeNotchMotion.maximumTypingUpdates == 40)
    }
}

struct ScribeCopyOutsideDismissalPolicyTests {
    private let panelFrame = NSRect(x: 500, y: 700, width: 356, height: 220)

    @Test
    func clickInsideTheVisibleNotchKeepsReviewAvailable() {
        #expect(!ScribeCopyOutsideDismissalPolicy.shouldDismiss(
            clickLocation: NSPoint(x: 678, y: 810),
            panelFrame: panelFrame
        ))
    }

    @Test
    func clickOutsideTheVisibleNotchDismissesCopiedReview() {
        #expect(ScribeCopyOutsideDismissalPolicy.shouldDismiss(
            clickLocation: NSPoint(x: 100, y: 100),
            panelFrame: panelFrame
        ))
    }

    @Test
    func missingPanelDismissesStaleCopiedReview() {
        #expect(ScribeCopyOutsideDismissalPolicy.shouldDismiss(
            clickLocation: NSPoint(x: 678, y: 810),
            panelFrame: nil
        ))
    }
}

struct ScribeReviewKeyboardPolicyTests {
    @Test
    func recoveryKeysBelongOnlyToTheFocusedPanelAndItsVisibleActions() {
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [],
                 focused: Bool = true, sameWindow: Bool = true,
                 allowed: Set<ScribeReviewKeyboardCommand> = [.copy, .discard]) -> ScribeReviewKeyboardCommand? {
            ScribeReviewKeyboardPolicy.failureCommand(
                keyCode: code, flags: flags, panelIsKey: focused,
                eventBelongsToPanel: sameWindow, allowed: allowed
            )
        }
        #expect(key(8, [.command, .capsLock]) == .copy)
        #expect(key(53) == .discard)
        #expect(key(8, .command, allowed: [.discard]) == nil)
        #expect(key(8, .command, focused: false) == nil)
        #expect(key(53, sameWindow: false) == nil)
        #expect(key(8, [.command, .shift]) == nil)
        #expect(key(53, .option) == nil)
        #expect(key(36, allowed: [.insert]) == nil)
    }

    @Test
    func successfulReviewSupportsReturnCopyAndEscape() {
        let result = ScribeResult(requestID: UUID(), text: "Ready")

        #expect(
            ScribeReviewKeyboardPolicy.commands(for: .ready(result))
                == [.insert, .copy, .discard]
        )
        #expect(
            ScribeReviewKeyboardPolicy.commands(
                for: .replacing(source: "Original", result: result)
            ) == [.insert, .copy, .discard]
        )
    }

    @Test
    func failureOnlyOffersCommandsBackedByVisibleActions() {
        #expect(
            ScribeReviewKeyboardPolicy.commands(
                for: .failure(
                    message: "Offline",
                    literalTranscript: "Keep this",
                    recovery: .retryGeneration
                )
            ) == [.copy, .discard]
        )
        #expect(
            ScribeReviewKeyboardPolicy.commands(
                for: .failure(
                    message: "Offline",
                    literalTranscript: nil,
                    recovery: .retryGeneration
                )
            ) == [.discard]
        )
    }
}

@MainActor
private final class FakeScribeOutsideClickMonitor: ScribeOutsideClickMonitoring {
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private var handler: ((NSPoint) -> Void)?

    func start(handler: @escaping (NSPoint) -> Void) {
        startCount += 1
        self.handler = handler
    }

    func stop() {
        stopCount += 1
        handler = nil
    }

    func emit(_ point: NSPoint) {
        handler?(point)
    }
}

@MainActor
private final class FakeScribeReviewKeyboardMonitor:
    ScribeReviewKeyboardShortcutMonitoring {
    private(set) var commands: Set<ScribeReviewKeyboardCommand> = []
    private(set) var stopCount = 0
    private var handler: ((ScribeReviewKeyboardCommand) -> Void)?

    func start(
        commands: Set<ScribeReviewKeyboardCommand>,
        handler: @escaping (ScribeReviewKeyboardCommand) -> Void
    ) {
        self.commands = commands
        self.handler = handler
    }

    func stop() {
        stopCount += 1
        commands = []
        handler = nil
    }

    func emit(_ command: ScribeReviewKeyboardCommand) {
        handler?(command)
    }
}

@MainActor
struct ScribeNotchCopyInteractionTests {
    @Test
    func outsideClickImmediatelyDismissesCopiedReviewAndRequestsCleanupOnce() {
        let monitor = FakeScribeOutsideClickMonitor()
        let controller = ScribeNotchWindowController(outsideClickMonitor: monitor)
        let result = ScribeResult(requestID: UUID(), text: "Keep this copied review.")
        var cleanupCount = 0
        controller.onOutsideClickAfterCopy = { cleanupCount += 1 }
        controller.viewModel.setReducedMotion(true)
        controller.update(ScribeNotchPresentation(content: .ready(result), pill: .scribed))

        controller.showCopyFeedback("Copied to clipboard")

        #expect(monitor.startCount == 1)

        monitor.emit(NSPoint(x: -100_000, y: -100_000))

        #expect(controller.viewModel.presentation.content == .hidden)
        #expect(cleanupCount == 1)

        monitor.emit(NSPoint(x: -100_000, y: -100_000))
        #expect(cleanupCount == 1)
        controller.close()
    }
}

@MainActor
struct ScribeNotchKeyboardInteractionTests {
    @Test
    func uncertainInsertionLeavesCopyAvailableWithoutAnotherInsertShortcut() {
        let keyboard = FakeScribeReviewKeyboardMonitor()
        let outside = FakeScribeOutsideClickMonitor()
        let controller = ScribeNotchWindowController(outsideClickMonitor: outside, reviewKeyboardMonitor: keyboard)
        defer { controller.close() }
        let result = ScribeResult(requestID: UUID(), text: "Reviewed draft")
        var insertions = 0
        var copies = 0
        controller.viewModel.onInsert = { insertions += 1 }
        controller.viewModel.onCopy = { copies += 1 }
        controller.viewModel.updateInsertionOutcomeUncertain(true)
        controller.update(.init(content: .insertionRecovery(message: "Check original app", result: result), pill: .failed))

        #expect(!controller.viewModel.permitsReviewedInsertion)
        #expect(keyboard.commands == [.copy, .discard])
        keyboard.emit(.insert)
        keyboard.emit(.copy)
        #expect(insertions == 0 && copies == 1)
    }

    @Test
    func staleInspectorCallbacksCannotRestoreShortcutsInANewerInspector() {
        let old = ScribeSelectedTextReviewSource(id: UUID(), text: "Old", includedUTF8Bytes: 3, isExcluded: false)
        let current = ScribeSelectedTextReviewSource(id: UUID(), text: "Current", includedUTF8Bytes: 7, isExcluded: false)
        let notch = ScribeNotchViewModel()
        let panel = ScribePanelViewModel()
        notch.updateSelectedTextReviewSource(old)
        panel.updateSelectedTextReviewSource(old)
        notch.setInspectingSource(true, sourceID: old.id)
        panel.setInspectingSource(true, sourceID: old.id)
        notch.updateSelectedTextReviewSource(current)
        panel.updateSelectedTextReviewSource(current)
        #expect(!notch.isInspectingSource && !panel.isInspectingSource)
        notch.setInspectingSource(true, sourceID: current.id)
        panel.setInspectingSource(true, sourceID: current.id)
        notch.setInspectingSource(false, sourceID: old.id)
        panel.setInspectingSource(false, sourceID: old.id)
        #expect(notch.isInspectingSource && panel.isInspectingSource)
        #expect(!notch.permitsReviewedInsertion)
        notch.updateSelectedTextReviewSource(nil)
        panel.updateSelectedTextReviewSource(nil)
        #expect(!notch.isInspectingSource && !panel.isInspectingSource)
    }

    @Test
    func sourceInspectorOwnsKeyboardAndExcludedDraftCannotInsert() {
        let keyboard = FakeScribeReviewKeyboardMonitor()
        let outside = FakeScribeOutsideClickMonitor()
        let controller = ScribeNotchWindowController(outsideClickMonitor: outside, reviewKeyboardMonitor: keyboard)
        defer { controller.close() }
        let result = ScribeResult(requestID: UUID(), text: "Previous draft")
        let id = UUID()
        let source = ScribeSelectedTextReviewSource(id: id, text: "Source", includedUTF8Bytes: 6, isExcluded: false)
        var insertions = 0
        var copies = 0
        var outsideDismissals = 0
        controller.viewModel.onInsert = { insertions += 1 }
        controller.viewModel.onCopy = { copies += 1 }
        controller.onOutsideClickAfterCopy = { outsideDismissals += 1 }
        controller.update(.init(content: .ready(result), pill: .scribed))
        controller.viewModel.updateSelectedTextReviewSource(source)
        #expect(keyboard.commands.contains(.insert))
        controller.showCopyFeedback("Copied")
        controller.viewModel.setInspectingSource(true)
        #expect(keyboard.commands.isEmpty)
        keyboard.emit(.insert)
        keyboard.emit(.copy)
        outside.emit(NSPoint(x: -100_000, y: -100_000))
        #expect(insertions == 0 && copies == 0 && outsideDismissals == 0)
        #expect(controller.viewModel.presentation.content == .ready(result))
        controller.viewModel.updateSelectedTextReviewSource(.init(id: id, text: source.text, includedUTF8Bytes: 6, isExcluded: true))
        controller.viewModel.setInspectingSource(false)
        #expect(keyboard.commands == [.copy, .discard])
        #expect(!controller.viewModel.permitsReviewedInsertion)
        keyboard.emit(.insert)
        keyboard.emit(.copy)
        #expect(insertions == 0 && copies == 1)
        controller.viewModel.updateSelectedTextReviewSource(.init(id: id, text: source.text, includedUTF8Bytes: 6, isExcluded: false, isUnchanged: true))
        #expect(keyboard.commands == [.copy, .discard])
        #expect(!controller.viewModel.permitsReviewedInsertion)
        keyboard.emit(.insert)
        #expect(insertions == 0)
        controller.viewModel.updateSelectedTextReviewSource(source)
        #expect(keyboard.commands.contains(.insert))
        controller.viewModel.updateSelectedTextReviewSource(nil)
        #expect(controller.viewModel.selectedTextReviewSource == nil)
        #expect(!controller.viewModel.isInspectingSource)
    }

    @Test
    func sessionFactsInspectorSuspendsReviewCommandsAndClearsWithSource() {
        let keyboard = FakeScribeReviewKeyboardMonitor()
        let outside = FakeScribeOutsideClickMonitor()
        let controller = ScribeNotchWindowController(outsideClickMonitor: outside, reviewKeyboardMonitor: keyboard)
        defer { controller.close() }
        let result = ScribeResult(requestID: UUID(), text: "Could you share an update?")
        let source = ScribeSessionFactsReviewSource(id: UUID(), facts: ["The refund is delayed."])
        var insertions = 0
        var copies = 0
        controller.viewModel.onInsert = { insertions += 1 }
        controller.viewModel.onCopy = { copies += 1 }
        controller.update(.init(content: .ready(result), pill: .scribed))
        controller.viewModel.updateSessionFactsReviewSource(source)
        #expect(keyboard.commands.contains(.insert))

        controller.viewModel.setInspectingFacts(true, sourceID: source.id)
        #expect(keyboard.commands.isEmpty)
        #expect(!controller.viewModel.permitsReviewedInsertion)
        keyboard.emit(.insert)
        keyboard.emit(.copy)
        #expect(insertions == 0 && copies == 0)

        let newer = ScribeSessionFactsReviewSource(id: UUID(), facts: ["The refund was approved."])
        controller.viewModel.updateSessionFactsReviewSource(newer)
        #expect(!controller.viewModel.isInspectingFacts)
        controller.viewModel.setInspectingFacts(true, sourceID: newer.id)
        controller.viewModel.setInspectingFacts(false, sourceID: source.id)
        #expect(controller.viewModel.isInspectingFacts)
        controller.viewModel.updateSessionFactsReviewSource(nil)
        #expect(!controller.viewModel.isInspectingFacts)
        #expect(controller.viewModel.sessionFactsReviewSource == nil)
        #expect(keyboard.commands.contains(.insert))
    }

    #if DEBUG
    @Test
    func aServiceHostKeepsRecordingReviewAndCopyFeedbackOffTheDesktop() throws {
        try #require(ScribeLaunchFixtures.usesServiceTestHost)
        let controller = ScribeNotchWindowController()
        defer { controller.close() }
        controller.viewModel.setReducedMotion(true)
        controller.setRecordingIndicator(.dictation)
        #expect(controller.viewModel.recordingIndicator == .dictation)
        #expect(controller.isIsolatedFromDesktop)
        controller.setRecordingIndicator(nil)
        let result = ScribeResult(requestID: UUID(), text: "Fixture")
        controller.update(.init(content: .ready(result), pill: .scribed))
        #expect(controller.viewModel.allowsInteraction)
        #expect(controller.isIsolatedFromDesktop)
        controller.showCopyFeedback("Copied to clipboard")
        #expect(controller.viewModel.feedbackMessage == "Copied to clipboard")
        #expect(controller.isIsolatedFromDesktop)
    }
    #endif

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CADENCE_EVAL_KEY_WINDOW"] == "1"))
    func failureLocalEventsFollowKeyWindowFocusAndStopOnClose() async throws {
        let application = NSApplication.shared
        let previousForegroundApplication = NSWorkspace.shared.frontmostApplication
        try #require(previousForegroundApplication?.activationPolicy == .regular ||
                     previousForegroundApplication == NSRunningApplication.current,
                     "A system panel owns the desktop. Defer the foreground check.")
        let previousKeyWindow = application.keyWindow
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))
        // The service host deliberately launches without the production app
        // delegate. Only this keyboard case needs an activatable app and must
        // restore the prior policy after relinquishing its temporary windows.
        let priorPolicy = application.activationPolicy()
        if priorPolicy != .regular {
            try #require(application.setActivationPolicy(.regular))
        }
        defer {
            if priorPolicy != .regular { _ = application.setActivationPolicy(priorPolicy) }
        }
        let controller = ScribeNotchWindowController(
            outsideClickMonitor: FakeScribeOutsideClickMonitor(),
            reviewKeyboardMonitor: FakeScribeReviewKeyboardMonitor()
        )
        let otherWindow = ScribeKeyboardEventReceivingWindow(
            contentRect: NSRect(x: 100, y: 100, width: 180, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        otherWindow.isReleasedWhenClosed = false
        defer {
            controller.close()
            otherWindow.close()
            previousKeyWindow?.makeKey()
            if application.isActive,
               previousForegroundApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                previousForegroundApplication?.activate()
            }
        }
        var copyCount = 0
        var discardCount = 0
        controller.viewModel.onCopy = { copyCount += 1 }
        controller.viewModel.onDiscard = { discardCount += 1 }
        controller.update(ScribeNotchPresentation(
            content: .failure(message: "Offline", literalTranscript: "Retained", recovery: .retryGeneration),
            pill: .failed
        ))
        let panel = try #require(application.windows.first {
            !existingWindows.contains(ObjectIdentifier($0)) && $0 is NSPanel
        })
        // The hosted test app can be inactive. WindowServer must acknowledge
        // activation/focus before synthetic local key events are meaningful.
        // This simulates explicit user focus, not recovery auto-activation.
        // A nonactivating recovery panel cannot bring the test host forward.
        // Establish ordinary window focus before transferring it to the panel.
        let ordinaryController = NSWindowController(window: otherWindow)
        defer { withExtendedLifetime(ordinaryController) {} }
        if application.isHidden { application.unhide(nil) }
        application.activate()
        ordinaryController.showWindow(nil)
        otherWindow.makeKeyAndOrderFront(nil)
        otherWindow.orderFrontRegardless()
        await Task.yield()
        // AppKit publishes a policy change and its first window asynchronously.
        // Wait for the window to be visible before asking AX for foreground.
        let visibilityDeadline = ContinuousClock.now + .seconds(1)
        while !otherWindow.isVisible && ContinuousClock.now < visibilityDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(otherWindow.isVisible)
        var activation: AXError?
        if !application.isActive {
            // Xcode can launch a hosted bundle without a foreground event.
            // Request focus only for this process, never for another editor.
            activation = AXUIElementSetAttributeValue(
                AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier),
                kAXFrontmostAttribute as CFString, kCFBooleanTrue
            )
        }
        let activationDeadline = ContinuousClock.now + .seconds(4)
        while !application.isActive && ContinuousClock.now < activationDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(application.isActive, "AX \(activation?.rawValue ?? 0), policy \(application.activationPolicy().rawValue), hidden \(application.isHidden), workspace current \(NSWorkspace.shared.frontmostApplication == NSRunningApplication.current)")
        await waitForKeyWindow(otherWindow)
        try #require(otherWindow.isKeyWindow)
        panel.makeKeyAndOrderFront(nil)
        await waitForKeyWindow(panel)
        try #require(panel.isKeyWindow)

        func sendKeys(to window: NSWindow) throws {
            for (keyCode, modifiers, characters) in [
                (UInt16(8), NSEvent.ModifierFlags.command, "c"),
                (UInt16(53), NSEvent.ModifierFlags(), "\u{1b}")
            ] {
                let event = try #require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil,
                    characters: characters, charactersIgnoringModifiers: characters,
                    isARepeat: false, keyCode: keyCode
                ))
                application.sendEvent(event)
            }
        }

        try sendKeys(to: panel)
        #expect(copyCount == 1)
        #expect(discardCount == 1)

        otherWindow.makeKeyAndOrderFront(nil)
        await waitForKeyWindow(otherWindow)
        try #require(otherWindow.isKeyWindow && !panel.isKeyWindow)
        try sendKeys(to: otherWindow)
        #expect(otherWindow.receivedKeyCodes == [8, 53])
        #expect(copyCount == 1)
        #expect(discardCount == 1)

        // Reacquire recovery focus, then tear it down while its monitor is active.
        panel.makeKey()
        await waitForKeyWindow(panel)
        try #require(panel.isKeyWindow)
        controller.close()
        otherWindow.makeKeyAndOrderFront(nil)
        await waitForKeyWindow(otherWindow)
        try #require(otherWindow.isKeyWindow)
        otherWindow.receivedKeyCodes.removeAll()
        try sendKeys(to: otherWindow)
        #expect(otherWindow.receivedKeyCodes == [8, 53])
        #expect(copyCount == 1)
        #expect(discardCount == 1)
    }

    private func waitForKeyWindow(_ window: NSWindow) async {
        let deadline = ContinuousClock.now + .seconds(1)
        while !window.isKeyWindow && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test
    func failureReleasesGlobalReviewShortcutsAndDoesNotReacquireThem() {
        let keyboard = FakeScribeReviewKeyboardMonitor()
        let controller = ScribeNotchWindowController(
            outsideClickMonitor: FakeScribeOutsideClickMonitor(),
            reviewKeyboardMonitor: keyboard
        )
        var copyCount = 0
        controller.viewModel.onCopy = { copyCount += 1 }
        controller.update(ScribeNotchPresentation(
            content: .ready(ScribeResult(requestID: UUID(), text: "Draft")), pill: .scribed
        ))
        controller.update(ScribeNotchPresentation(
            content: .failure(message: "Offline", literalTranscript: "Retained", recovery: .retryGeneration),
            pill: .failed
        ))
        #expect(keyboard.commands.isEmpty)
        keyboard.emit(.copy)
        #expect(copyCount == 0)
        controller.close()
        #expect(keyboard.commands.isEmpty)
    }

    @Test(arguments: [false, true])
    func reviewCommandsInvokeTheSameActionsAsTheVisibleControls(replacing: Bool) {
        let outsideMonitor = FakeScribeOutsideClickMonitor()
        let keyboardMonitor = FakeScribeReviewKeyboardMonitor()
        let controller = ScribeNotchWindowController(
            outsideClickMonitor: outsideMonitor,
            reviewKeyboardMonitor: keyboardMonitor
        )
        let result = ScribeResult(requestID: UUID(), text: "Insert this.")
        var insertCount = 0
        var copyCount = 0
        var discardCount = 0
        controller.viewModel.onInsert = { insertCount += 1 }
        controller.viewModel.onCopy = { copyCount += 1 }
        controller.viewModel.onDiscard = { discardCount += 1 }

        controller.update(
            ScribeNotchPresentation(
                content: replacing ? .replacing(source: "Source", result: result) : .ready(result),
                pill: .scribed
            )
        )

        #expect(keyboardMonitor.commands == [.insert, .copy, .discard])
        keyboardMonitor.emit(.insert)
        keyboardMonitor.emit(.copy)
        keyboardMonitor.emit(.discard)
        #expect(insertCount == 1)
        #expect(copyCount == 1)
        #expect(discardCount == 1)

        controller.update(
            ScribeNotchPresentation(content: .hidden, pill: .hidden)
        )
        keyboardMonitor.emit(.insert)
        #expect(insertCount == 1)
        controller.close()
    }
}

struct ScribeHUDProjectionTests {
    @Test
    func transcriptionFailureUsesTheSameResolvedMessageAsTheNotch() {
        let requestID = UUID()
        let message = "Cadence could not transcribe that request. Try again or use Dictation."

        #expect(ScribeHUDProjection.visualState(
            for: .failed(requestID: requestID, error: .unavailable),
            replacementCompleted: false,
            failureMessage: message
        ) == .error(message: message))
    }

    @Test
    func scribedPillIsReservedForAReadyPolishedResult() {
        let requestID = UUID()
        let result = ScribeResult(requestID: requestID, text: "Polished")

        #expect(ScribeHUDProjection.visualState(
            for: .transcribing(requestID: requestID),
            replacementCompleted: false
        ) == .scribeTranscribing)
        #expect(ScribeHUDProjection.visualState(
            for: .generating(requestID: requestID),
            replacementCompleted: false
        ) == .scribeTranscribing)
        #expect(ScribeHUDProjection.visualState(
            for: .reviewing(result),
            replacementCompleted: false
        ) == .scribeTranscribing)
        #expect(ScribeHUDProjection.visualState(
            for: .reviewing(result),
            replacementCompleted: true
        ) == .scribed)
        #expect(ScribeHUDProjection.visualState(
            for: .failed(requestID: requestID, error: .offline),
            replacementCompleted: true
        ) != .scribed)
        #expect(ScribeHUDProjection.visualState(
            for: .succeeded(requestID: requestID),
            replacementCompleted: true
        ) == .idle)
    }
}

@MainActor
struct ScribeNotchViewModelTests {
    @Test
    func literalSummaryOnlyDescribesTheCurrentDraftAndClearsOnDismissal() {
        let model = ScribeNotchViewModel()
        let literal = ScribeExactLiteral(id: 1, value: "Private.swift", source: .alreadyExact)
        model.updateExactLiterals([literal])
        #expect(model.exactLiteralSummary == "1 exact literal")
        model.updateExactLiterals([])
        #expect(model.exactLiteralSummary == nil)
        model.updateExactLiterals([literal])
        model.resetImmediately()
        #expect(model.exactLiteralSummary == nil)
    }

    @Test
    func recordingBadgesAndDismissalKeepTheReviewSurfaceUnmounted() {
        let model = ScribeNotchViewModel()
        for reduced in [false, true] {
            model.setReducedMotion(reduced)
            model.recordingIndicator = .meeting(.microphone)
            #expect(!model.isVisible)
            #expect(!model.allowsInteraction)
            model.apply(.init(content: .transcribing, pill: .transcribing))
            #expect(model.isVisible)
            model.apply(.init(content: .hidden, pill: .listening))
            #expect(!model.isVisible)
            #expect(!model.allowsInteraction)
            #expect(model.recordingIndicator == .meeting(.microphone))
            model.recordingIndicator = nil
            #expect(!model.isVisible)
            model.resetImmediately()
        }
    }

    @Test
    func retryAvailabilityEditsOnlyTheOpenReviewAndCannotReopenIt() {
        let failed = ScribeSessionState.failed(requestID: UUID(), error: .unavailable)
        let panel = ScribePanelViewModel()
        let notch = ScribeNotchViewModel()
        func present(_ state: ScribeSessionState) {
            let speech = state == .idle ? nil : "Synthetic request."
            panel.apply(state: state, failureMessage: nil, literalTranscript: speech,
                        environmentCue: nil, exactLiterals: [], canRetryGeneration: false)
            notch.apply(.project(state: state, literalTranscript: speech, failureMessage: nil))
        }
        func available() {
            panel.enableProviderRetry(for: failed, message: "Try again")
            notch.enableProviderRetry(message: "Try again", revision: 1)
        }
        present(failed)
        available()
        #expect(panel.state == failed && panel.canRetryGeneration)
        #expect(notch.presentation.content == .failure(message: "Try again", literalTranscript: "Synthetic request.",
                                                        recovery: .retryGeneration))
        present(.idle)
        available()
        #expect(panel.state == .idle && !panel.canRetryGeneration && panel.failureMessage == nil)
        #expect(notch.presentation.content == .hidden && !notch.allowsInteraction)
        notch.resetImmediately()
    }

    @Test
    func sessionMemoryCueAppearsOnlyForTheCurrentReview() {
        let viewModel = ScribeNotchViewModel()
        #expect(viewModel.sessionMemoryContextStatus == nil)
        #expect(viewModel.sessionFactsReviewSource == nil)
        viewModel.updateSessionMemoryContextStatus("Session facts · This Mac")
        let source = ScribeSessionFactsReviewSource(id: UUID(), facts: ["The refund is delayed."])
        viewModel.updateSessionFactsReviewSource(source)
        #expect(viewModel.sessionMemoryContextStatus == "Session facts · This Mac")
        #expect(viewModel.sessionFactsReviewSource == source)
        viewModel.resetImmediately()
        #expect(viewModel.sessionMemoryContextStatus == nil)
        #expect(viewModel.sessionFactsReviewSource == nil)
    }

    @Test
    func panelFactsInspectorIgnoresStaleDismissalAndClearsOnReviewEnd() {
        let panel = ScribePanelViewModel()
        let first = ScribeSessionFactsReviewSource(id: UUID(), facts: ["The refund is delayed."])
        let current = ScribeSessionFactsReviewSource(id: UUID(), facts: ["The refund was approved."])
        panel.updateSessionFactsReviewSource(first)
        panel.setInspectingFacts(true, sourceID: first.id)
        #expect(panel.isInspectingContext)
        panel.updateSessionFactsReviewSource(current)
        #expect(!panel.isInspectingContext)
        panel.setInspectingFacts(true, sourceID: current.id)
        panel.setInspectingFacts(false, sourceID: first.id)
        #expect(panel.isInspectingContext)
        panel.updateSessionFactsReviewSource(nil)
        #expect(!panel.isInspectingContext)
        #expect(panel.sessionFactsReviewSource == nil)
    }

    @Test(arguments: [false, true])
    func resultPublishesFullTextAndActionsSynchronously(reducedMotion: Bool) {
        let viewModel = ScribeNotchViewModel()
        viewModel.setReducedMotion(reducedMotion)
        var completionCount = 0
        viewModel.onReplacementCompleted = { completionCount += 1 }
        let source = String(repeating: "Synthetic source text. ", count: 100)
        viewModel.apply(ScribeNotchPresentation(
            content: .typingTranscript(source, isSlow: true), pill: .transcribing
        ))
        let result = ScribeResult(requestID: UUID(), text: String(repeating: "Finished draft. ", count: 200))
        viewModel.apply(ScribeNotchPresentation(
            content: .replacing(source: source, result: result), pill: .transcribing
        ))
        // No yield or sleep: readiness is the result transition itself.
        #expect(viewModel.displayedSource.isEmpty)
        #expect(viewModel.displayedResult == result.text)
        #expect(viewModel.statusText == "Composed")
        #expect(viewModel.showsReviewActions)
        #expect(viewModel.actionsOpacity == 1)
        #expect(viewModel.contentOpacity == 1)
        #expect(completionCount == 1)
    }

    @Test
    func completionBelongsToTheCurrentResultAndIsNotRepeatedByPresentationChanges() {
        let viewModel = ScribeNotchViewModel()
        var completionCount = 0
        viewModel.onReplacementCompleted = { completionCount += 1 }
        let result = ScribeResult(requestID: UUID(), text: "Finished draft.")
        let ready = ScribeNotchPresentation(content: .ready(result), pill: .scribed)
        viewModel.apply(ScribeNotchPresentation(content: .replacing(source: "source", result: result), pill: .transcribing))
        viewModel.apply(ready)
        viewModel.apply(ready)
        viewModel.apply(ScribeNotchPresentation(content: .insertionRecovery(message: "Return to target", result: result), pill: .failed))
        viewModel.apply(ready)
        #expect(completionCount == 1)
        viewModel.apply(ScribeNotchPresentation(content: .ready(ScribeResult(requestID: UUID(), text: "Next draft.")), pill: .scribed))
        #expect(completionCount == 2)
    }

    @Test
    func cancelledSourceAnimationCannotRestoreTextOrCompletionAfterDismissal() async {
        let viewModel = ScribeNotchViewModel()
        var completionCount = 0
        viewModel.onReplacementCompleted = { completionCount += 1 }
        let source = String(repeating: "Synthetic source. ", count: 100)
        viewModel.apply(ScribeNotchPresentation(content: .typingTranscript(source, isSlow: false), pill: .transcribing))
        try? await Task.sleep(for: .milliseconds(160))
        viewModel.apply(ScribeNotchPresentation(content: .replacing(source: source, result: ScribeResult(requestID: UUID(), text: "Current result")), pill: .transcribing))
        #expect(viewModel.displayedResult == "Current result")
        viewModel.resetImmediately()
        try? await Task.sleep(for: .milliseconds(750))
        #expect(viewModel.displayedSource.isEmpty)
        #expect(viewModel.displayedResult.isEmpty)
        #expect(!viewModel.showsReviewActions)
        #expect(completionCount == 1)
    }

    @Test
    func enablingReducedMotionFinishesAnActiveTypingTransition() async {
        let viewModel = ScribeNotchViewModel()
        let source = String(repeating: "Synthetic source text. ", count: 100)
        viewModel.apply(ScribeNotchPresentation(
            content: .typingTranscript(source, isSlow: false), pill: .transcribing
        ))
        try? await Task.sleep(for: .milliseconds(150))
        #expect(viewModel.displayedSource != source)

        viewModel.setReducedMotion(true)
        #expect(viewModel.surfaceSize == ScribeNotchGeometry.surfaceSize)
        #expect(viewModel.contentOpacity == 1)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(viewModel.displayedSource == source)
        #expect(viewModel.statusText == "Composing")
    }

    @Test
    func enablingReducedMotionCollapsesAnActiveDismissalImmediately() {
        let viewModel = ScribeNotchViewModel()
        viewModel.apply(ScribeNotchPresentation(
            content: .ready(ScribeResult(requestID: UUID(), text: "Ready")), pill: .scribed
        ))
        viewModel.apply(ScribeNotchPresentation(content: .hidden, pill: .hidden))
        viewModel.setReducedMotion(true)

        #expect(viewModel.surfaceSize == ScribeNotchMotion.collapsedHardwareSize)
        #expect(viewModel.contentOpacity == 0)
        #expect(!viewModel.showsReviewActions)
    }

    @Test
    func clipboardFeedbackIsPublishedInsideTheNotchWindowLayer() {
        let viewModel = ScribeNotchViewModel()
        viewModel.setReducedMotion(true)

        viewModel.showFeedback("Copied to clipboard")

        #expect(viewModel.feedbackMessage == "Copied to clipboard")
        #expect(viewModel.feedbackOpacity == 1)

        viewModel.apply(ScribeNotchPresentation(content: .hidden, pill: .listening))
        #expect(viewModel.feedbackMessage.isEmpty)
        #expect(viewModel.feedbackOpacity == 0)
    }
}

struct ScribeHUDRestorationPolicyTests {
    @Test
    func discardingAComposedDraftHidesTheScribePillWithTheReviewSurface() {
        #expect(ScribeHUDRestorationAction.resolve(
            requiredPermissionsGranted: true,
            isDictationIdle: true,
            discardedComposedDraft: true
        ) == .hide)
    }

    @Test
    func activeDictationKeepsOwnershipOfTheHUD() {
        #expect(ScribeHUDRestorationAction.resolve(
            requiredPermissionsGranted: true,
            isDictationIdle: false
        ) == .leaveCurrentHUD)
        #expect(ScribeHUDRestorationAction.resolve(
            requiredPermissionsGranted: true,
            isDictationIdle: false,
            discardedComposedDraft: true
        ) == .leaveCurrentHUD)
    }

    @Test
    func idleDictationRestoresTheAppropriateRestingState() {
        #expect(ScribeHUDRestorationAction.resolve(
            requiredPermissionsGranted: true,
            isDictationIdle: true
        ) == .showReadyLogo)
        #expect(ScribeHUDRestorationAction.resolve(
            requiredPermissionsGranted: false,
            isDictationIdle: true
        ) == .showIdle)
    }
}

/// Receives keys after the application's local monitors, without invoking menus
/// or editing any user document. Handling key equivalents also covers Command-C.
@MainActor
private final class ScribeKeyboardEventReceivingWindow: NSWindow {
    var receivedKeyCodes: [UInt16] = []

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        receivedKeyCodes.append(event.keyCode)
        return true
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            receivedKeyCodes.append(event.keyCode)
            return
        }
        super.sendEvent(event)
    }
}
