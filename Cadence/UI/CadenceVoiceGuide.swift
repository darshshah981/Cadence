import SwiftUI

/// Prefer live capture and delivery over setup hints. In particular, starting
/// an audio session isn't evidence that a microphone has started recording.
enum CadenceVoiceStatus: Equatable {
    case live(String)
    case progress(String)
    case permissions
    case model
    case shortcuts
    case available

    static func resolve(activity: String?, starting: Bool, session: DictationSessionState,
                        permissionsGranted: Bool, model: ModelReadinessSummary.Tone,
                        hasShortcut: Bool, hasConflict: Bool) -> Self {
        if let activity { return .live(activity) }
        switch session {
        case .finalizing: return .progress("Transcribing on this Mac")
        case .inserting: return .progress("Inserting text")
        case .listening: return .progress("Preparing audio")
        case .idle, .error: break
        }
        if starting { return .progress("Preparing audio") }
        if !permissionsGranted { return .permissions }
        if model != .ready { return .model }
        if !hasShortcut || hasConflict { return .shortcuts }
        return .available
    }
}

struct CadenceVoiceGuide: View {
    @ObservedObject var appModel: AppModel
    let openSettings: (SettingsCategoryID) -> Void
    @State private var hoveredCategory: SettingsCategoryID?

    private var status: CadenceVoiceStatus {
        if appModel.dictationDestination != nil, appModel.recordingActivity == nil {
            return .progress("Choose where to insert your dictation")
        }
        let bindings = [appModel.holdToTalkBinding, appModel.tapToStartStopBinding]
        return .resolve(
            activity: appModel.recordingActivity, starting: appModel.startingDictationID != nil,
            session: appModel.state, permissionsGranted: appModel.permissions.allRequiredGranted,
            model: appModel.modelReadinessSummary.tone,
            hasShortcut: bindings.contains { $0.isEnabled && !$0.shortcut.isEmpty },
            hasConflict: appModel.hotkeyConflictMessage != nil
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            banner(status)
            VStack(alignment: .leading, spacing: 0) {
                shortcutRow(
                    title: "Dictation", icon: .system(CadenceIconography.dictation),
                    shortcuts: OnboardingShortcut.dictation(
                        hold: appModel.holdToTalkBinding, toggle: appModel.tapToStartStopBinding
                    ),
                    category: .dictation
                )
                if appModel.featureFlags.scribeEnabled {
                    Divider()
                    shortcutRow(title: "Compose", icon: .compose, shortcuts: [.compose(appModel.scribeBinding)],
                                category: .scribe)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 3)
        }
        .cadenceSurface(radius: 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home-voice-guide")
    }

    private func banner(_ state: CadenceVoiceStatus) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                switch state {
                case let .live(activity):
                    Label(activity, systemImage: "record.circle.fill")
                        .foregroundStyle(FlowTheme.error)
                    detail("Finish this session before starting another.")
                case let .progress(title):
                    Text(title)
                    detail("Keep the destination app open.")
                case .permissions:
                    Text("Set up dictation")
                    if let permission = appModel.permissionSetup.next(in: appModel.permissions) {
                        detail(permission.purpose)
                    }
                    settingsLink("Review permissions", .general)
                case .model:
                    let summary = appModel.modelReadinessSummary
                    Text(summary.title)
                    detail(summary.detail)
                    settingsLink("Speech model settings", .dictation)
                case .shortcuts:
                    Text("Set up a shortcut")
                    detail(appModel.hotkeyConflictMessage ?? "Choose a shortcut to start dictating in any text field.")
                    settingsLink("Edit shortcuts", .dictation)
                case .available:
                    Text("Ready to dictate")
                    detail("Place your cursor in a text field, then use a shortcut below.")
                }
            }
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(FlowTheme.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 21)
            .padding(.vertical, 19)
            .accessibilityElement(children: .contain)
            Color.clear.frame(width: 184, height: 80)
                .accessibilityHidden(true)
        }
        .background(alignment: .trailing) {
            CadenceRibbon()
                .stroke(FlowTheme.coral.opacity(0.72), lineWidth: 1.1)
                .frame(width: 183, height: 83)
                .mask(LinearGradient(colors: [.clear, .black, .black],
                                     startPoint: .leading, endPoint: .trailing))
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
        .background(
            LinearGradient(colors: [FlowTheme.brandWash.opacity(0.62), FlowTheme.brandWash],
                           startPoint: .leading, endPoint: .trailing)
        )
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 0,
                                         bottomTrailingRadius: 0, topTrailingRadius: 16, style: .continuous))
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .lineSpacing(2)
            .foregroundStyle(FlowTheme.textSecondary)
    }

    private func settingsLink(_ title: String, _ category: SettingsCategoryID) -> some View {
        Button { openSettings(category) } label: {
            HStack(spacing: 5) {
                Text(title)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(FlowTheme.brand)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.cadencePlain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("home-setup-" + category.rawValue)
    }

    private func shortcutRow(title: String, icon: CadenceFeatureIcon, shortcuts: [OnboardingShortcut],
                             category: SettingsCategoryID) -> some View {
        let highlighted = hoveredCategory == category
        let hint = category == .scribe ? composeHint : nil
        var spoken = shortcuts.map { $0.title + ", " + $0.spokenKeys }
        if let hint, hint != shortcuts.first?.title { spoken.append(hint) }
        return Button { openSettings(category) } label: {
            HStack(spacing: 10) {
                CadenceFeatureIconView(icon: icon, size: 18).foregroundStyle(FlowTheme.textSecondary)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
                Spacer(minLength: 0)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) { shortcutsLabel(shortcuts, hint: hint) }.fixedSize()
                    VStack(alignment: .trailing, spacing: 6) { shortcutsLabel(shortcuts, hint: hint) }
                }
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(highlighted ? FlowTheme.brand : FlowTheme.textSecondary)
                    .frame(width: 26, height: 26)
            }
            .padding(.vertical, 10)
            .background {
                if highlighted {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(FlowTheme.accentSubtle)
                        .padding(.horizontal, -10)
                        .padding(.vertical, 3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.cadencePlain)
        .onHover { inside in
            if inside { hoveredCategory = category }
            else if hoveredCategory == category { hoveredCategory = nil }
        }
        .accessibilityLabel("Edit \(title) settings")
        .accessibilityValue(spoken.joined(separator: ". "))
        .accessibilityHint(shortcuts.map(\.directions).joined(separator: " "))
        .accessibilityIdentifier("home-shortcuts-" + category.rawValue)
        .help(shortcuts.map(\.directions).joined(separator: "\n") + "\nEdit \(title) settings")
    }

    private func shortcutsLabel(_ shortcuts: [OnboardingShortcut], hint: String?) -> some View {
        ForEach(Array(shortcuts.enumerated()), id: \.offset) { _, shortcut in
            HStack(spacing: 7) {
                Text(hint ?? shortcut.title)
                CadenceKeycap(shortcut: shortcut)
            }
            .font(.system(size: 12))
            .foregroundStyle(FlowTheme.textSecondary)
        }
    }

    private var composeHint: String {
        guard appModel.scribeBinding.isEnabled, !appModel.scribeBinding.shortcut.isEmpty else {
            return "Compose shortcut"
        }
        return switch appModel.scribeProviderReadiness {
        case .ready: "Draft and review"
        case .validating: "Checking provider"
        case .setupRequired, .removed: "Choose a provider"
        case .disabled: "Provider off"
        case .temporarilyUnavailable: "Provider unavailable"
        case .configurationInvalid, .needsAttention, .deprecated: "Check provider"
        }
    }
}
