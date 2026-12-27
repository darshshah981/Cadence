import AppKit
import SwiftUI

struct OnboardingView: View {
    @ObservedObject var appModel: AppModel
    @ObservedObject private var microphoneMonitor: OnboardingMicrophoneMonitor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(appModel: AppModel) {
        self.appModel = appModel
        self.microphoneMonitor = appModel.onboardingMicrophoneMonitor
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                onboardingRail
                    .frame(width: 218)
                Divider()
                stepContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .id(appModel.currentOnboardingStep)
                    .transition(reduceMotion ? .identity : .opacity)
            }

            Divider()
            footer
        }
        .frame(width: 820, height: 560)
        .background(FlowTheme.background)
        .preferredColorScheme(appModel.appearancePreference.colorScheme)
        .interactiveDismissDisabled()
        .modifier(CadenceProviderSetupSheet(appModel: appModel, inOnboarding: true))
        .animation(FlowMotion.enabled(FlowMotion.section, reduceMotion: reduceMotion), value: appModel.currentOnboardingVisibleIndex)
        .onChange(of: appModel.currentOnboardingStep) { _, step in
            if step != .microphone { microphoneMonitor.stop() }
        }
        .onDisappear {
            microphoneMonitor.stop()
        }
    }

    private var onboardingRail: some View {
        let current = appModel.currentOnboardingVisibleIndex
        let steps = appModel.availableOnboardingSteps
        return VStack(alignment: .leading, spacing: 0) {
            CadenceWordmark().padding(.bottom, 28)
            Text("Step \(current + 1) of \(steps.count)")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(FlowTheme.textSecondary)
                .padding(.bottom, 12)
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                let active = index == current
                HStack(spacing: 11) {
                    ZStack {
                        VStack(spacing: 0) {
                            Rectangle().fill(index == 0 ? Color.clear : FlowTheme.borderStrong)
                            Rectangle().fill(index + 1 == steps.count ? Color.clear : FlowTheme.borderStrong)
                        }
                        .frame(width: 1)
                        Circle()
                            .fill(active ? FlowTheme.brand : FlowTheme.subtle)
                            .frame(width: 19, height: 19)
                            .overlay {
                                if active {
                                    Circle().fill(FlowTheme.background).frame(width: 7, height: 7)
                                } else {
                                    Circle().strokeBorder(index < current ? FlowTheme.brand : FlowTheme.borderStrong,
                                                          lineWidth: 1.5)
                                        .frame(width: 10, height: 10)
                                }
                            }
                    }
                    .frame(width: 19)
                    Text(stepName(step))
                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? FlowTheme.brand : FlowTheme.textSecondary)
                }
                .frame(height: 37)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(stepName(step))
                .accessibilityValue(active ? "Current" : index < current ? "Visited" : "Upcoming")
                .accessibilityAddTraits(active ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 25)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(FlowTheme.subtle)
    }

    private func stepName(_ step: OnboardingStep) -> String {
        switch step {
        case .welcome: "Welcome"
        case .privacy: "Privacy"
        case .permissions: "Mac permissions"
        case .microphone: "Microphone"
        case .dictation: "Dictation"
        case .scribe: "Compose"
        case .personalization: "Personalization"
        case .ready: "Review"
        }
    }

    private var stepContent: some View {
        let step = appModel.currentOnboardingStep
        return ScrollView {
            VStack(alignment: .leading, spacing: 21) {
                if step == .welcome {
                    CadenceRibbon()
                        .stroke(FlowTheme.coral, lineWidth: 1.1)
                        .frame(height: 81)
                        .mask(LinearGradient(colors: [.clear, .black, .black, .clear],
                                             startPoint: .leading, endPoint: .trailing))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 12) {
                        if step != .welcome {
                            CadenceFeatureIconView(icon: stepIcon(step), size: 24)
                                .foregroundStyle(FlowTheme.brand)
                                .frame(width: 39, height: 39)
                                .background(FlowTheme.brandWash, in: RoundedRectangle(cornerRadius: 12))
                        }
                        CadencePageTitle(title: stepTitle(step))
                    }
                    Text(stepDetail(step))
                        .font(.system(size: 14))
                        .lineSpacing(2)
                        .foregroundStyle(FlowTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                stepSpecificContent
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 36)
            .padding(.vertical, 30)
        }
    }

    @ViewBuilder
    private var stepSpecificContent: some View {
        switch appModel.currentOnboardingStep {
        case .welcome:
            featureRows(welcomeFeatures)
        case .privacy:
            featureRows(privacyFeatures)
        case .permissions:
            VStack(alignment: .leading, spacing: 12) {
                PermissionSetupCard(appModel: appModel)
                if !appModel.permissions.allRequiredGranted {
                    Text("Cadence checks access after you allow each permission. You can finish later in Settings.")
                        .font(.system(size: 12))
                        .foregroundStyle(FlowTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if appModel.featureFlags.granolaEnabled {
                    Text("Screen Recording is requested later only if you capture system audio in a meeting.")
                        .font(.system(size: 11))
                        .foregroundStyle(FlowTheme.textTertiary)
                }
            }
        case .microphone:
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 4) {
                    ForEach(0..<12, id: \.self) { index in
                        Capsule()
                            .fill(Double(index) / 12 < microphoneMonitor.level ? FlowTheme.brand : FlowTheme.borderStrong)
                            .frame(width: 10, height: CGFloat(10 + index * 2))
                    }
                }
                .frame(height: 36, alignment: .bottom)
                .accessibilityHidden(true)
                Text(microphoneMonitor.isListening ? "Checking input levels…" : "Microphone check is off.")
                    .font(.system(size: 12))
                    .foregroundStyle(FlowTheme.textSecondary)
                CadenceActionButton(
                    title: microphoneMonitor.isListening ? "Stop microphone check" : "Check microphone",
                    role: microphoneMonitor.isListening ? .secondary : .primary
                ) {
                    microphoneMonitor.isListening ? microphoneMonitor.stop() : microphoneMonitor.start()
                }
                if let error = microphoneMonitor.errorMessage {
                    Text(error).font(.system(size: 11)).foregroundStyle(FlowTheme.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .dictation:
            SpeechModelSetupRow(appModel: appModel, model: appModel.transcriptionConfiguration.model.recognitionModel)
                .cadenceSurface()
            ForEach(Array(dictationShortcuts.enumerated()), id: \.offset) { _, shortcut in
                shortcutCard(shortcut)
            }
        case .scribe:
            VStack(alignment: .leading, spacing: 12) {
                shortcutCard(.compose(appModel.scribeBinding))
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Writing provider")
                            .font(.system(size: 13, weight: .semibold))
                        Text(appModel.scribeProviderReadiness == .setupRequired
                             ? "Choose where to create drafts. You can keep using Dictation without a provider."
                             : appModel.scribeProviderStatus)
                            .font(.system(size: 12))
                            .foregroundStyle(FlowTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    switch appModel.scribeProviderReadiness {
                    case .ready:
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(FlowTheme.success)
                            .accessibilityLabel("Provider connected")
                    case .validating:
                        ProgressView().controlSize(.small).accessibilityLabel("Checking provider")
                    default:
                        CadenceActionButton(title: "Set up", role: .secondary) {
                            appModel.presentScribeProviderSetup()
                        }
                        .accessibilityLabel("Set up Compose provider")
                        .accessibilityIdentifier("onboarding-provider-setup")
                    }
                }
                .padding(14)
                .cadenceSurface()
            }
        case .personalization:
            featureRows(personalizationFeatures)
        case .ready:
            SpeechModelSetupRow(appModel: appModel, model: appModel.transcriptionConfiguration.model.recognitionModel)
                .cadenceSurface()
            featureRows(readyFeatures)
        }
    }

    private var welcomeFeatures: [(CadenceFeatureIcon, String, String)] {
        var features = [
            (
                CadenceFeatureIcon.system(CadenceIconography.dictation),
                "Dictation",
                "Speak where you would normally type. Cadence transcribes on this Mac."
            )
        ]
        if appModel.featureFlags.scribeEnabled {
            features.append((
                .compose,
                "Compose",
                "Describe a message, review the draft, then decide whether to insert it."
            ))
        }
        if appModel.featureFlags.granolaEnabled {
            features.append((
                .system("person.2.wave.2"),
                "Meeting capture",
                "Record a meeting with permission and revisit the transcript with your notes."
            ))
        }
        return features
    }

    private var privacyFeatures: [(CadenceFeatureIcon, String, String)] {
        var features = [
            (
                CadenceFeatureIcon.system("lock.shield"),
                "Local transcription",
                "Cadence transcribes microphone audio on this Mac."
            )
        ]
        if appModel.featureFlags.scribeEnabled {
            features.append(contentsOf: [
                (
                    .system("network"),
                    "Optional cloud drafting",
                    "If you choose a cloud provider, Compose sends it text to draft your response. Review what it receives during setup."
                ),
                (
                    .system("checkmark.circle"),
                    "Review before insert",
                    "Generated drafts never replace text until you approve them."
                )
            ])
        } else {
            features.append((
                .system("eye.slash"),
                "Private by default",
                "You decide whether to save dictation history on this Mac."
            ))
        }
        return features
    }

    private var dictationShortcuts: [OnboardingShortcut] {
        OnboardingShortcut.dictation(hold: appModel.holdToTalkBinding, toggle: appModel.tapToStartStopBinding)
    }

    private var readyFeatures: [(CadenceFeatureIcon, String, String)] {
        var features = [
            (
                CadenceFeatureIcon.system(
                    appModel.permissions.allRequiredGranted
                        ? "checkmark.circle.fill"
                        : "exclamationmark.circle"
                ),
                appModel.permissions.allRequiredGranted
                    ? "Core permissions ready"
                    : "Permissions still need attention",
                appModel.setupProgressLabel
            ),
            (
                .system(CadenceIconography.dictation),
                "Dictation shortcuts",
                dictationShortcuts.map { $0.title + " · " + $0.spokenKeys }.joined(separator: "\n")
            )
        ]
        if appModel.featureFlags.scribeEnabled {
            features.append((
                .compose,
                "Compose shortcut",
                OnboardingShortcut.compose(appModel.scribeBinding).spokenKeys
            ))
        }
        return features
    }

    private var personalizationFeatures: [(CadenceFeatureIcon, String, String)] {
        var features = [
            (
                CadenceFeatureIcon.system("text.badge.plus"),
                "Spoken shortcuts",
                "Turn a short phrase into a longer reusable response."
            )
        ]
        if appModel.featureFlags.scribeEnabled {
            features.append((
                .system("textformat"),
                "Writing profiles",
                "Set tone, length, punctuation, and formatting globally or per app."
            ))
        }
        features.append((
            .system("character.book.closed"),
            "Custom words",
            "Teach Cadence names and phrases without sending them away."
        ))
        return features
    }

    private var footer: some View {
        HStack {
            CadenceActionButton(title: "Skip for now", role: .quiet) { appModel.skipOnboarding() }
            Spacer()
            if appModel.currentOnboardingVisibleIndex > 0 {
                CadenceActionButton(title: "Back", role: .secondary) { appModel.moveBackInOnboarding() }
            }
            CadenceActionButton(
                title: appModel.currentOnboardingStep == .ready ? "Start using Cadence" : "Continue",
                role: .primary,
                keyboardShortcut: .defaultAction
            ) {
                appModel.advanceOnboarding()
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    private func featureRows(_ rows: [(CadenceFeatureIcon, String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { Divider().padding(.leading, 49) }
                HStack(alignment: .top, spacing: 13) {
                    CadenceFeatureIconView(icon: row.0, size: 21)
                        .foregroundStyle(FlowTheme.brand)
                        .frame(width: 36, height: 36)
                        .background(FlowTheme.brandWash, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.1)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(FlowTheme.textPrimary)
                        Text(row.2)
                            .font(.system(size: 12.5))
                            .lineSpacing(2)
                            .foregroundStyle(FlowTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func shortcutCard(_ shortcut: OnboardingShortcut) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(shortcut.title).font(.system(size: 14, weight: .semibold))
                Spacer()
                CadenceKeycap(shortcut: shortcut)
            }
            Text(shortcut.directions).font(.system(size: 12)).foregroundStyle(FlowTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .cadenceSurface()
    }

    private func stepTitle(_ step: OnboardingStep) -> String {
        switch step {
        case .welcome: return "Meet Cadence"
        case .privacy: return "Your voice stays yours"
        case .permissions: return "Connect only what is needed"
        case .microphone: return "Check your microphone"
        case .dictation: return "Speak anywhere"
        case .scribe: return "Draft with Compose"
        case .personalization: return "Make it sound like you"
        case .ready: return "Review your setup"
        }
    }

    private func stepDetail(_ step: OnboardingStep) -> String {
        switch step {
        case .welcome:
            return "Write with your voice. We’ll help you set up your microphone, shortcuts, and local speech model."
        case .privacy:
            return appModel.featureFlags.scribeEnabled
                ? "See what stays on this Mac and when text can leave it."
                : "Review how Cadence handles audio and dictation history."
        case .permissions:
            return "Allow microphone access to hear you, Accessibility to insert text, and Input Monitoring to recognize shortcuts."
        case .microphone:
            return "Speak at your normal volume and watch the meter. This check doesn’t save audio or create a transcript."
        case .dictation:
            return "Download a speech model, then try a shortcut in a text field."
        case .scribe:
            return "Say what you want to write. You can edit, copy, or insert the draft after you review it."
        case .personalization:
            return "Open Settings any time to add your own words and phrases."
        case .ready:
            return "Check your permissions, speech model, and shortcuts. You can finish any remaining steps in Settings."
        }
    }

    private func stepIcon(_ step: OnboardingStep) -> CadenceFeatureIcon {
        switch step {
        case .welcome: return .system("waveform.and.mic")
        case .privacy: return .system("lock.shield.fill")
        case .permissions: return .system("checkmark.seal")
        case .microphone: return .system("mic.fill")
        case .dictation: return .system(CadenceIconography.dictation)
        case .scribe: return .compose
        case .personalization: return .system("person.crop.circle.badge.checkmark")
        case .ready: return .system("checklist")
        }
    }
}
