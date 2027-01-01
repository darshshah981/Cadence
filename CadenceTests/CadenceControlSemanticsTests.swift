import Foundation
import SwiftUI
import Testing
@testable import Cadence

struct CadenceControlSemanticsTests {
    @Test @MainActor
    func clickFocusIsQuietAndTabNavigationRestoresTheFocusRing() {
        let appearance = CadenceFocusAppearance()
        #expect(!appearance.showsKeyboardFocus)
        for pointer in [NSEvent.EventType.leftMouseDown, .otherMouseDown, .rightMouseDown] {
            appearance.receive(.keyDown, keyCode: 48)
            #expect(appearance.showsKeyboardFocus)
            appearance.receive(pointer)
            #expect(!appearance.showsKeyboardFocus)
            appearance.receive(.keyDown, keyCode: 0)
            #expect(!appearance.showsKeyboardFocus)
            appearance.receive(.keyDown, keyCode: 124)
            #expect(appearance.showsKeyboardFocus)
        }
    }

    @Test
    func composeReadingSizeRespectsLocalAndAccessibilityMinimums() throws {
        let domain = "cadence-reading-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        #expect(ComposeReadingSize.stored(in: defaults) == .standard)
        let categories: [DynamicTypeSize] = [
            .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge,
            .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5
        ]
        for size in ComposeReadingSize.allCases {
            size.save(in: defaults)
            let reopened = try #require(UserDefaults(suiteName: domain))
            #expect(ComposeReadingSize.stored(in: reopened) == size)
            let points = categories.map { size.points(for: $0) }
            #expect(points == points.sorted())
            #expect(size.points(for: .accessibility2) == 20)
            #expect(size.points(for: .accessibility5) == 30)
        }
        #expect(ComposeReadingSize.allCases.map { $0.points(for: .large) } == [12, 15, 18])
        #expect(ComposeReadingSize.standard.points(for: .large, minimum: 13) == 13)
        defaults.set("future-size", forKey: "Cadence.composeReadingSize")
        #expect(ComposeReadingSize.stored(in: defaults) == .standard)
        #expect(defaults.string(forKey: "Cadence.composeReadingSize") == "future-size")
    }

    @MainActor @Test
    func captionsAndStatusTextRemainLegibleInBothAppearances() {
        let text = [FlowTheme.textPrimary, FlowTheme.textSecondary, FlowTheme.textTertiary,
                    FlowTheme.placeholder, FlowTheme.success, FlowTheme.error, FlowTheme.brand, FlowTheme.brandPressed]
        let surfaces = [FlowTheme.background, FlowTheme.elevated, FlowTheme.subtle,
                        FlowTheme.accentSubtle, FlowTheme.successSubtle, FlowTheme.errorSubtle, FlowTheme.brandWash]
        for scheme in [ColorScheme.light, .dark] {
            var environment = EnvironmentValues()
            environment.colorScheme = scheme
            func luminance(_ color: Color) -> Double {
                let value = color.resolve(in: environment)
                return 0.2126 * Double(value.linearRed) + 0.7152 * Double(value.linearGreen)
                    + 0.0722 * Double(value.linearBlue)
            }
            let panel = luminance(FlowTheme.elevated)
            #expect(scheme == .dark ? panel < 0.1 : panel > 0.9)
            for foreground in text {
                for surface in surfaces {
                    let (a, b) = (luminance(foreground), luminance(surface))
                    let contrast = (max(a, b) + 0.05) / (min(a, b) + 0.05)
                    #expect(contrast >= 4.5, "Insufficient caption contrast in \(scheme) with \(foreground) on \(surface)")
                }
            }
        }
    }

    @Test
    func homeVoiceGuideDistinguishesSetupFromActivityAndDelivery() {
        func status(_ activity: String? = nil, starting: Bool = false, session: DictationSessionState = .idle,
                    permissions: Bool = true, model: ModelReadinessSummary.Tone = .ready,
                    shortcut: Bool = true, conflict: Bool = false) -> CadenceVoiceStatus {
            .resolve(activity: activity, starting: starting, session: session, permissionsGranted: permissions,
                     model: model, hasShortcut: shortcut, hasConflict: conflict)
        }
        #expect(status() == .available)
        #expect(status(permissions: false, model: .attention) == .permissions)
        #expect(status(model: .working) == .model)
        #expect(status(model: .attention, shortcut: false) == .model)
        #expect(status(shortcut: false) == .shortcuts)
        #expect(status(conflict: true) == .shortcuts)
        #expect(status(starting: true) == .progress("Preparing audio"))
        #expect(status(session: .listening) == .progress("Preparing audio"))
        #expect(status("Recording dictation", starting: true, permissions: false) == .live("Recording dictation"))
        #expect(status(session: .finalizing) == .progress("Transcribing on this Mac"))
        #expect(status(session: .inserting) == .progress("Inserting text"))
    }

    @Test
    func actionDescriptorsHaveStableIdentityAndSafeKeyboardRoles() {
        let result = ScribeResult(requestID: UUID(), text: "Selectable draft")
        let actions = ScribeActionPolicy.actions(
            for: .reviewing(result),
            hasLiteralTranscript: true,
            canRetryGeneration: true,
            targetDisplayName: "Slack"
        )

        #expect(actions.map(\.id.rawValue) == [
            "scribe.copy-polished",
            "scribe.insert-polished",
            "scribe.copy-unpolished",
            "scribe.insert-unpolished",
            "scribe.record-again",
            "scribe.retry-polish",
            "scribe.discard-draft"
        ])
        #expect(actions.first(where: \.isDefault)?.title == "Insert polished into Slack")
        #expect(actions.last?.role == .destructive)
        #expect(actions.filter { $0.keyboardShortcut == .defaultAction }.count == 1)
        #expect(!actions.contains {
            $0.role == .destructive && $0.keyboardShortcut != .none
        })
        #expect(ScribeActionPolicy.isValid(actions))
    }

    @Test
    func recoveryKeepsDraftAndNeverOffersDraftAgain() {
        let result = ScribeResult(requestID: UUID(), text: "Selectable draft")
        let actions = ScribeActionPolicy.actions(
            for: .insertionRecovery(result),
            hasLiteralTranscript: true,
            canRetryGeneration: true,
            targetDisplayName: "Claude"
        )

        #expect(actions.map(\.id.rawValue) == [
            "scribe.copy-polished",
            "scribe.insert-polished",
            "scribe.copy-unpolished",
            "scribe.insert-unpolished",
            "scribe.discard-draft"
        ])
        #expect(actions.first(where: \.isDefault)?.title == "Return to Claude and insert polished")
        #expect(actions.last?.role == .destructive)
        #expect(!actions.contains { $0.id.rawValue == "scribe.record-again" })
        #expect(ScribeActionPolicy.requiresDiscardConfirmation(
            for: .insertionRecovery(result),
            hasRecoverableContent: true
        ))
    }

    @Test
    func environmentCueAppearsExactlyDuringReviewAndRecovery() {
        let requestID = UUID()
        let result = ScribeResult(requestID: requestID, text: "Draft")
        let states: [ScribeSessionState] = [
            .idle,
            .listening(requestID: requestID),
            .transcribing(requestID: requestID),
            .generating(requestID: requestID),
            .generatingSlow(requestID: requestID),
            .reviewing(result),
            .insertionRecovery(result),
            .inserting(requestID: requestID),
            .succeeded(requestID: requestID),
            .failed(requestID: requestID, error: .offline)
        ]

        #expect(states.filter(ScribeActionPolicy.showsEnvironmentCue).count == 2)
        #expect(ScribeActionPolicy.showsEnvironmentCue(.reviewing(result)))
        #expect(ScribeActionPolicy.showsEnvironmentCue(.insertionRecovery(result)))
    }

    @Test
    func semanticControlsPreserveNativeInteractionKinds() {
        #expect(CadenceControlSemantics.quality.interaction == .segmentedSelector)
        #expect(CadenceControlSemantics.meetingCaptureSource.interaction == .segmentedSelector)
        #expect(CadenceControlSemantics.searchDepth.interaction == .segmentedSelector)
        #expect(CadenceControlSemantics.fillerWords.interaction == .segmentedSelector)
        #expect(CadenceControlSemantics.recognitionModel.interaction == .discreteMenu)
        #expect(CadenceControlSemantics.slackBehavior.interaction == .discreteMenu)
        #expect(CadenceControlSemantics.waveformSensitivity.interaction == .continuousSlider)
        #expect(CadenceControlSemantics.waveformSensitivity.isAccessibilityAdjustable)
    }

    @Test
    func disclosureAndResponsiveMetricsAreFrozen() {
        #expect(CadenceDesignMetrics.disclosureHitTarget == 24)
        #expect(CadenceDesignMetrics.disclosureChevronFrame == 24)
        #expect(CadenceDesignMetrics.compactActionBreakpoint == 560)
        #expect(ScribeLaunchFixtures.supportedPanelWidths == [420, 520, 559, 560, 720])
    }

    @Test
    func dictationIconNameIsStable() {
        #expect(CadenceIconography.dictation == "mic.fill")
    }

    @Test(arguments: [false, true])
    func disclosureChevronIsCenteredForOneAndTwoLineRows(isExpanded: Bool) {
        for labelHeight in [17.0, 34.0] {
            let geometry = CadenceDisclosureLayoutGeometry(
                labelHeight: labelHeight,
                isExpanded: isExpanded
            )
            #expect(geometry.isExpanded == isExpanded)
            #expect(geometry.chevronMidY == geometry.rowMidY)
            #expect(geometry.chevronFrame.height == CadenceDesignMetrics.disclosureChevronFrame)
        }
    }

    @Test
    func scribeActionAccessibilityIdentifiersFollowSourceOrder() {
        let result = ScribeResult(requestID: UUID(), text: "Draft")
        let actions = ScribeActionPolicy.actions(
            for: .reviewing(result),
            hasLiteralTranscript: true,
            canRetryGeneration: true,
            targetDisplayName: "Slack"
        )

        #expect(actions.map { CadenceActionGroup.actionAccessibilityIdentifier($0.id) } == [
            "scribe-action-copy-polished",
            "scribe-action-insert-polished",
            "scribe-action-copy-unpolished",
            "scribe-action-insert-unpolished",
            "scribe-action-record-again",
            "scribe-action-retry-polish",
            "scribe-action-discard-draft"
        ])
    }

    @Test
    func accessibilityPreferencesHonorDebugOverrides() {
        let system = CadenceAccessibilityPreferences(
            reduceMotion: false,
            reduceTransparency: false,
            differentiateWithoutColor: false,
            increasedContrast: false
        )
        let override = CadenceAccessibilityPreferences(
            reduceMotion: true,
            reduceTransparency: true,
            differentiateWithoutColor: true,
            increasedContrast: true
        )

        #expect(system.resolving(debugOverride: override) == override)
    }

    @Test
    func recoverableContentDrivesDiscardConfirmationIncludingFailures() {
        let requestID = UUID()
        let failed = ScribeSessionState.failed(requestID: requestID, error: .offline)
        #expect(ScribeActionPolicy.hasRecoverableContent(
            in: failed,
            literalTranscript: "retained spoken words"
        ))
        #expect(ScribeActionPolicy.requiresDiscardConfirmation(
            for: failed,
            hasRecoverableContent: true
        ))
        #expect(!ScribeActionPolicy.requiresDiscardConfirmation(
            for: failed,
            hasRecoverableContent: false
        ))

        let actions = ScribeActionPolicy.actions(
            for: failed,
            hasLiteralTranscript: true,
            canRetryGeneration: true
        )
        #expect(actions.first?.route == .copyUnpolished)
        #expect(actions.last?.title == "Discard draft")
        #expect(actions.last?.role == .destructive)
    }

    @Test
    func disabledAndLoadingActionsCannotOwnNativeActivation() {
        let descriptor = CadenceActionDescriptor(
            id: CadenceActionID(rawValue: "test.loading"),
            title: "Working",
            role: .primary,
            keyboardShortcut: .defaultAction,
            isEnabled: true,
            isLoading: true,
            route: .close
        )
        #expect(descriptor.isLoading)
        #expect(!descriptor.canActivate)
        #expect(descriptor.keyboardShortcut == .defaultAction)
        #expect(ScribeActionPolicy.isValid([descriptor]))
    }
}
