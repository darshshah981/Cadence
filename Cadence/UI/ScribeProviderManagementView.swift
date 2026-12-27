import SwiftUI

struct ScribeProviderManagementView: View {
    @ObservedObject var appModel: AppModel
    @State private var pendingRemoval: ScribeSavedProvider?
    @State private var pendingActivation: ScribeSavedProvider?
    @State private var showsManagement = false

    var body: some View {
        let choices = appModel.savedScribeProviders
        let allowsSetup = appModel.featureFlags.scribeEnabled
        VStack(alignment: .leading, spacing: 0) {
            if allowsSetup {
                providerSummary
            } else {
                Text("Compose is off. You can remove saved providers and their local credentials here.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
            }

            if allowsSetup, let active = choices.first(where: { $0.isActive }) {
                activeProvider(active)
            }

            ForEach(choices.filter { !allowsSetup || !$0.isActive }) { choice in
                insetDivider
                VStack(alignment: .leading, spacing: 7) {
                    Text(choice.kind.displayName).font(.headline)
                    Text(allowsSetup ? (choice.isEnabled ? "Saved · Inactive" : "Saved · Disabled") : "Saved · Compose is off")
                        .font(.caption).foregroundStyle(FlowTheme.textSecondary)
                    Text(details(choice))
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        if allowsSetup {
                            if choice.requiresProviderReview {
                                Button("Review and reconnect") { appModel.presentScribeProviderSetup() }
                                    .accessibilityLabel("Review and reconnect \(choice.kind.displayName)")
                            } else {
                                Button("Use provider") { pendingActivation = choice }
                                    .accessibilityLabel("Use \(choice.kind.displayName) for new drafts")
                            }
                        }
                        Spacer()
                        Button("Remove", role: .destructive) { pendingRemoval = choice }
                            .accessibilityLabel("Remove saved \(choice.kind.displayName)")
                            .accessibilityHint(Text(details(choice)))
                    }
                }
                .padding(12)
            }
            if let notice = appModel.savedProviderNotice {
                Label(notice, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
            }
        }
        .disabled(appModel.isUpdatingSavedProvider)
        .confirmationDialog("Use this provider for new drafts?",
                            isPresented: isPresented($pendingActivation), titleVisibility: .visible,
                            presenting: pendingActivation) { choice in
            Button("Use \(choice.kind.displayName)") { appModel.updateSavedProvider(choice, enabled: true) }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            Text(details(choice) + (choice.kind == .legacyLocal
                ? "\nNew drafts use Apple Intelligence on this Mac."
                : "\n" + ScribeProviderDisclosure.directDictationSummary))
        }
        .confirmationDialog("Remove saved provider?",
                            isPresented: isPresented($pendingRemoval), titleVisibility: .visible,
                            presenting: pendingRemoval) { choice in
            Button("Remove \(choice.kind.displayName) from Cadence", role: .destructive) {
                appModel.updateSavedProvider(choice, enabled: nil)
            }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            Text(details(choice) + "\n" + (choice.kind == .legacyLocal
                ? "Removing this choice leaves your Mac’s Apple Intelligence settings unchanged."
                : ScribeProviderDisclosure.removal(provider: choice.kind.displayName)))
        }
    }

    private var providerSummary: some View {
        HStack(alignment: .center, spacing: 10) {
            Group {
                if case .ready = appModel.scribeProviderReadiness {
                    CadenceComposeIcon(size: 20)
                } else {
                    Image(systemName: statusSymbol)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(statusColor)
            VStack(alignment: .leading, spacing: 3) {
                Text(statusTitle)
                    .font(.headline)
                    .accessibilityIdentifier("scribe-provider-status-title")
                Text(statusDetail)
                    .font(.system(size: 12))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if setupPlacement == .summary {
                setupButton
            }
        }
        .padding(12)
    }

    @ViewBuilder
    private func activeProvider(_ active: ScribeSavedProvider) -> some View {
        let kind = active.kind
        insetDivider

        SettingsToggleRow(
            title: "Use \(kind.displayName)",
            description: active.requiresProviderReview
                ? "Review and reconnect this provider before sending a new draft. Your saved settings are still here."
                : "Use this provider for new Compose drafts.",
            isOn: Binding(
                get: { active.isEnabled },
                set: { appModel.updateSavedProvider(active, enabled: $0) }
            )
        )

        insetDivider

        DisclosureGroup(isExpanded: $showsManagement) {
            VStack(alignment: .leading, spacing: 12) {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(kind == .legacyLocal
                            ? "Compose processes your spoken text with Apple Intelligence on this Mac. No API key is stored and no draft text is sent to a cloud provider."
                            : ScribeProviderDisclosure.directDictationSummary)
                        if kind != .legacyLocal, let recipient = appModel.configuredScribeRecipient {
                            Text("Recipient: \(recipient)")
                                .font(.system(.caption, design: .monospaced))
                        }
                        if kind == .deepSeek {
                            Link(
                                "DeepSeek Privacy Policy — reviewed 10 July 2026",
                                destination: URL(string: "https://cdn.deepseek.com/policies/en-US/deepseek-privacy-policy.html")!
                            )
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(FlowTheme.textSecondary)
                    .padding(.top, 8)
                } label: {
                    Text(kind == .legacyLocal ? "On-device processing" : "Data sent to \(kind.displayName)")
                        .accessibilityIdentifier("scribe-provider-data-disclosure")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(FlowTheme.textPrimary)
                }

                HStack(spacing: 8) {
                    if setupPlacement == .management {
                        setupButton
                    }
                    Spacer(minLength: 0)
                    CadenceActionButton(
                        title: "Remove", role: .destructive,
                        accessibilityIdentifier: "scribe-provider-remove"
                    ) { pendingRemoval = active }
                }
            }
            .padding(.top, 12)
        } label: {
            Text("Manage")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(FlowTheme.textPrimary)
        }
        .disclosureGroupStyle(CadenceDisclosureGroupStyle(accessibilityIdentifier: "scribe-provider-manage"))
        .padding(12)
    }

    private func details(_ choice: ScribeSavedProvider) -> String {
        choice.kind == .legacyLocal ? "On this Mac" : "\(choice.recipient)\n\(choice.model)"
    }

    private func isPresented(_ choice: Binding<ScribeSavedProvider?>) -> Binding<Bool> {
        Binding(get: { choice.wrappedValue != nil },
                set: { if !$0 { choice.wrappedValue = nil } })
    }

    private var setupButton: some View {
        CadenceActionButton(
            title: setupPlacement.actionTitle(readiness: appModel.scribeProviderReadiness),
            role: setupPlacement == .summary ? .primary : .secondary,
            accessibilityIdentifier: "scribe-provider-setup"
        ) { appModel.presentScribeProviderSetup() }
    }

    private var setupPlacement: ScribeProviderSetupPlacement {
        ScribeProviderSetupPlacement.resolve(
            hasConfiguredProvider: appModel.savedScribeProviders.contains(where: \.isActive),
            readiness: appModel.scribeProviderReadiness
        )
    }

    private var insetDivider: some View {
        Rectangle()
            .fill(FlowTheme.border)
            .frame(height: 1)
            .padding(.leading, 12)
    }

    private var statusTitle: String {
        switch appModel.scribeProviderReadiness {
        case .ready: return "Provider ready"
        case .validating: return "Checking provider"
        case .disabled: return "Provider disabled"
        case .setupRequired: return "Choose a provider"
        case .temporarilyUnavailable: return "Temporarily unavailable"
        case .configurationInvalid, .needsAttention: return "Provider needs attention"
        case .deprecated: return "Cadence update required"
        case .removed: return "Provider removed"
        }
    }

    private var statusDetail: String {
        switch appModel.scribeProviderReadiness {
        case .setupRequired, .removed:
            return "Dictation works without a writing provider."
        default: return appModel.scribeProviderStatus
        }
    }

    private var statusSymbol: String {
        switch appModel.scribeProviderReadiness {
        case .setupRequired, .removed: "plus.circle"
        case .validating: "clock.arrow.circlepath"
        case .disabled: "pause.circle"
        default: "exclamationmark.triangle"
        }
    }

    private var statusColor: Color {
        switch appModel.scribeProviderReadiness {
        case .ready: FlowTheme.success
        case .setupRequired, .removed: FlowTheme.brand
        case .configurationInvalid, .needsAttention, .deprecated: FlowTheme.error
        default: FlowTheme.textSecondary
        }
    }
}
