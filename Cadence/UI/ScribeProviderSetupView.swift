import SwiftUI

enum ScribeProviderSetupChoice: Equatable, Sendable {
    case deepSeek
    case openAI
    case openRouter
    case advanced
}

enum ScribeProviderSetupStage: Equatable, Sendable {
    case chooseProvider
    case advancedConfiguration
    case disclosure
    case credential
    case validating
    case ready
    case practicing
    case practice
}

@MainActor
final class ScribeProviderSetupModel: ObservableObject {
    @Published private(set) var stage: ScribeProviderSetupStage = .chooseProvider
    @Published private(set) var choice: ScribeProviderSetupChoice?
    @Published var advancedBaseURL = ""
    @Published var advancedModel = ""
    @Published var credential = ""
    @Published var selectedModel = ""
    @Published var modelSearchQuery = ""
    @Published var disclosureAccepted = false
    @Published private(set) var discoveredModels: [ScribeSearchableModelEntry] = []
    @Published private(set) var normalizedAdvancedEndpoint: AdvancedScribeEndpoint?
    @Published private(set) var failureMessage: String?
    @Published private(set) var practiceDraft: String?

    func choose(_ choice: ScribeProviderSetupChoice) {
        clearCandidate()
        self.choice = choice
        failureMessage = nil
        stage = choice == .advanced ? .advancedConfiguration : .disclosure
    }

    func submitAdvancedConfiguration() {
        do {
            normalizedAdvancedEndpoint = try AdvancedScribeEndpoint(advancedBaseURL)
            _ = try ScribeModelIdentifier(advancedModel)
            failureMessage = nil
            stage = .disclosure
        } catch let error as ScribeProviderConfigurationError {
            failureMessage = error.setupMessage
        } catch {
            failureMessage = "Enter a valid HTTPS API base URL and model identifier."
        }
    }

    func acceptDisclosure() {
        failureMessage = nil
        stage = .credential
    }

    func beginValidation() -> Bool {
        guard !credential.isEmpty else {
            failureMessage = "Enter an API key to continue."
            return false
        }
        failureMessage = nil
        stage = .validating
        return true
    }

    func disclosureFailed() {
        clearCandidate()
        failureMessage = "Cadence could not confirm the disclosure. Review the provider details and try again."
        stage = .disclosure
    }

    func validationFailed(_ message: String) {
        failureMessage = message
        stage = .credential
    }

    func validationSucceeded() {
        credential = ""
        failureMessage = nil
        stage = .ready
    }

    func beginPractice() {
        failureMessage = nil
        practiceDraft = nil
        stage = .practicing
    }

    func practiceSucceeded(_ draft: String) {
        practiceDraft = draft
        failureMessage = nil
        stage = .practice
    }

    func practiceFailed(_ message: String) {
        failureMessage = message
        stage = .ready
    }

    func goBack() {
        failureMessage = nil
        switch stage {
        case .chooseProvider:
            break
        case .advancedConfiguration:
            choice = nil
            stage = .chooseProvider
        case .disclosure:
            stage = choice == .advanced ? .advancedConfiguration : .chooseProvider
            if choice != .advanced { choice = nil }
        case .credential:
            clearCandidate()
            stage = .disclosure
        case .practice:
            practiceDraft = nil
            stage = .ready
        case .validating, .ready, .practicing:
            break
        }
    }

    func clearCandidate() {
        credential = ""
        selectedModel = ""
        modelSearchQuery = ""
        discoveredModels = []
        disclosureAccepted = false
    }

    func resetDiscovery() {
        discoveredModels = []
        selectedModel = ""
        failureMessage = nil
    }

    func setDiscoveredModels(_ models: [ScribeSearchableModelEntry]) {
        discoveredModels = models
        selectedModel = ""
        failureMessage = models.isEmpty ? "No matching models found. Check the key, connection and search terms." : nil
    }
}

/// macOS presents a sheet from the frontmost window in a sheet stack.
/// The workspace and onboarding share one request, one provider session,
/// and one dismissal path. Only the current presenter may consume it.
struct CadenceProviderSetupSheet: ViewModifier {
    @ObservedObject var appModel: AppModel
    let inOnboarding: Bool

    func body(content: Content) -> some View {
        let presented = Binding(
            get: { appModel.isScribeProviderSetupPresented && appModel.isOnboardingPresented == inOnboarding },
            set: { show in
                if !show, appModel.isOnboardingPresented == inOnboarding {
                    appModel.isScribeProviderSetupPresented = false
                }
            }
        )
        return content.sheet(isPresented: presented, onDismiss: appModel.dismissScribeProviderSetup) {
            ScribeProviderSetupView(
                onDeviceUnavailableReason: appModel.onDeviceScribeUnavailableReason,
                onSelectOnDevice: { try await appModel.selectOnDeviceScribeProvider() },
                onConnectDeepSeek: { try await appModel.connectDeepSeekForScribe(credential: $0) },
                onConnectOpenAI: { try await appModel.connectOpenAIForScribe(model: $0, credential: $1) },
                onConnectOpenRouter: { try await appModel.connectOpenRouterForScribe(model: $0, credential: $1) },
                onAcceptDisclosure: { provider, advancedBaseURL in
                    try await appModel.acceptScribeProviderSetupDisclosure(
                        for: provider,
                        advancedBaseURL: advancedBaseURL
                    )
                },
                onDiscoverModels: { provider, credential, accepted, query in
                    await appModel.discoverScribeModels(
                        for: provider,
                        credential: credential,
                        disclosureAccepted: accepted,
                        matching: query
                    )
                },
                onConnectAdvanced: {
                    try await appModel.connectAdvancedScribeProvider(
                        baseURL: $0,
                        model: $1,
                        credential: $2
                    )
                },
                onGeneratePractice: { try await appModel.generateScribePracticeDraft() },
                onSwitchProvider: appModel.switchScribeProviderSetup,
                onDismiss: appModel.dismissScribeProviderSetup
            )
        }
    }
}

struct ScribeProviderSetupView: View {
    @StateObject var model = ScribeProviderSetupModel()
    @State private var validationTask: Task<Void, Never>?
    @State private var operationID = UUID()
    @State private var selectedOnDevice = false
    @State private var localFailure: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let onDeviceUnavailableReason: String?
    let onSelectOnDevice: () async throws -> Void
    let onConnectDeepSeek: (String) async throws -> Void
    let onConnectOpenAI: (String, String) async throws -> Void
    let onConnectOpenRouter: (String, String) async throws -> Void
    let onAcceptDisclosure: (ScribeProviderKind, String?) async throws -> Void
    let onDiscoverModels: (ScribeProviderKind, String, Bool, String) async -> [ScribeSearchableModelEntry]
    let onConnectAdvanced: (String, String, String) async throws -> Void
    let onGeneratePractice: () async throws -> String
    let onSwitchProvider: (ScribeProviderKind) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            Divider()
            ScrollView {
                content.frame(maxWidth: .infinity, alignment: .leading)
            }
                .id(model.stage)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity.combined(with: .offset(x: 8)),
                            removal: .opacity
                        )
                )
            Spacer(minLength: 0)
            actions
        }
        .padding(24)
        .frame(
            minWidth: 520,
            idealWidth: 620,
            minHeight: 480,
            idealHeight: 560,
            maxHeight: 560
        )
        .background(FlowTheme.background)
        .animation(
            reduceMotion ? nil : .easeOut(duration: 0.18),
            value: model.stage
        )
        .onExitCommand { dismiss() }
        .onDisappear {
            retireOperation()
            model.clearCandidate()
        }
    }

    private var header: some View {
        HStack(spacing: 13) {
            CadenceComposeIcon(size: 23)
                .foregroundStyle(FlowTheme.brand)
                .frame(width: 42, height: 42)
                .background(FlowTheme.brandWash, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.stage {
        case .chooseProvider:
            providerChoice.disabled(validationTask != nil)
        case .advancedConfiguration:
            advancedConfiguration
        case .disclosure:
            disclosure
        case .credential:
            credentialEntry
        case .validating:
            validating
        case .ready:
            ready
        case .practicing:
            practicing
        case .practice:
            practice
        }
    }

    private var providerChoice: some View {
        VStack(alignment: .leading, spacing: 7) {
            providerCard(
                title: "Apple Intelligence · Built in",
                onDevice: true,
                detail: onDeviceUnavailableReason ?? "No API key or account. Your draft stays on this Mac.",
                action: selectOnDevice
            )
            .disabled(onDeviceUnavailableReason != nil || validationTask != nil)
            .accessibilityIdentifier("scribe-provider-on-device")
            if let localFailure { setupError(localFailure) }
            providerCard(
                title: "DeepSeek",
                detail: "Draft with DeepSeek Flash at api.deepseek.com.",
                action: {
                    onSwitchProvider(.deepSeek)
                    model.choose(.deepSeek)
                }
            )
            providerCard(title: "OpenAI Direct", detail: "Connect your OpenAI account with an API key.") {
                onSwitchProvider(.openAIDirect); model.choose(.openAI)
            }
            providerCard(title: "OpenRouter", detail: "Review routing and retention before choosing a model.") {
                onSwitchProvider(.openRouter); model.choose(.openRouter)
            }
            providerCard(
                title: "Advanced OpenAI-compatible",
                detail: "Use a custom HTTPS Chat Completions endpoint.",
                action: {
                    onSwitchProvider(.advanced)
                    model.choose(.advanced)
                }
            )
        }
    }

    private var advancedConfiguration: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Enter an API base URL and model. Cadence derives one /chat/completions endpoint; it does not discover models or contact the server yet.")
                .foregroundStyle(FlowTheme.textSecondary)
            CadenceFieldRow(
                title: "API base URL",
                placeholder: "https://provider.example/v1",
                text: $model.advancedBaseURL,
                accessibilityIdentifier: "scribe-advanced-base-url"
            )
            CadenceFieldRow(
                title: "Model identifier",
                placeholder: "Provider model ID",
                text: $model.advancedModel,
                accessibilityIdentifier: "scribe-advanced-model"
            )
            if let failureMessage = model.failureMessage {
                setupError(failureMessage)
            }
        }
    }

    private var disclosure: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let failure = model.failureMessage { setupError(failure) }
                Text(disclosureText)
                    .font(.body)
                    .foregroundStyle(FlowTheme.textSecondary)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("scribe-provider-disclosure")
                if model.choice == .deepSeek {
                    if let entry = ScribeProviderCatalog.releaseOne.deepSeekEntries.first {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.displayName)
                                .font(.headline)
                            Text("Bundled DeepSeek model · source reviewed \(entry.documentationReviewedOn)")
                                .font(.caption)
                                .foregroundStyle(FlowTheme.textTertiary)
                        }
                        .padding(10)
                        .background(FlowTheme.subtle, in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityElement(children: .combine)
                    }
                    Link("Review the DeepSeek Open Platform Terms", destination: ScribeProviderDisclosure.deepSeekPlatformTermsURL)
                    Link(
                        "Review the DeepSeek Privacy Policy",
                        destination: ScribeProviderDisclosure.deepSeekPrivacyPolicyURL
                    )
                } else if model.choice == .openAI || model.choice == .openRouter {
                    if model.choice == .openAI {
                        Link("Review OpenAI API data controls", destination: ScribeProviderDisclosure.openAIDataControlsURL)
                    } else {
                        Link("Review OpenRouter retention exceptions", destination: ScribeProviderDisclosure.openRouterRetentionURL)
                    }
                    Text("After you continue, Search models uses your key to request the provider’s model list. Cadence filters it locally. Choose a model before connecting.")
                        .font(.caption).foregroundStyle(FlowTheme.textSecondary)
                } else if let endpoint = model.normalizedAdvancedEndpoint {
                    Text("Recipient: \(endpoint.normalizedOrigin)\nRequest endpoint: \(endpoint.requestURL.absoluteString)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(FlowTheme.textPrimary)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private var credentialEntry: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("The candidate key stays in memory until the synthetic compatibility check succeeds. Cadence then stores it in this Mac's non-synchronizing Keychain.")
                .foregroundStyle(FlowTheme.textSecondary)
            CadenceSecureFieldRow(
                title: "API key",
                placeholder: "API key",
                text: Binding(get: { model.credential }, set: {
                    retireOperation()
                    model.resetDiscovery()
                    model.credential = $0
                }),
                accessibilityIdentifier: "scribe-provider-api-key"
            )
            if model.choice == .openAI || model.choice == .openRouter {
                CadenceFieldRow(title: "Search models", detail: "Search is consent-gated and is not saved.", placeholder: "Model name", text: Binding(get: { model.modelSearchQuery }, set: {
                    retireOperation()
                    model.resetDiscovery()
                    model.modelSearchQuery = $0
                }), accessibilityIdentifier: "scribe-provider-model-search")
                CadenceActionButton(title: validationTask == nil ? "Search models" : "Searching…", role: .secondary, accessibilityIdentifier: "scribe-provider-model-discover") { discoverModels() }
                    .disabled(validationTask != nil || model.credential.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if !model.discoveredModels.isEmpty {
                    CadenceDiscretePicker(title: "Model", selection: $model.selectedModel) {
                        Text("Choose a model").tag("")
                        ForEach(model.discoveredModels, id: \.modelID) { entry in Text(entry.displayName).tag(entry.modelID) }
                    }
                    .modifier(CadenceMenuActivation(identifier: "scribe-provider-model-picker"))
                }
            }
            Text("Validation sends only “Return only OK.” and “Cadence provider compatibility check.”")
                .font(.caption)
                .foregroundStyle(FlowTheme.textTertiary)
            if let failureMessage = model.failureMessage {
                setupError(failureMessage)
            }
        }
    }

    private var validating: some View {
        CadenceLoadingRow(
            title: "Validating compatibility…",
            detail: "Network checks share a 15-second limit. Cadence won’t retry automatically.",
            accessibilityIdentifier: "scribe-provider-loading"
        )
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                CadenceComposeIcon(size: 22)
                Text("Compose is ready")
            }
                .font(.title3.weight(.semibold))
                .foregroundStyle(FlowTheme.success)
            Text(selectedOnDevice
                ? "Apple Intelligence is available on this Mac. Compose runs on device without an API key or cloud account."
                : "Connection test succeeded. Cadence received one compatible, non-streaming text completion from this endpoint and model configuration.")
                .foregroundStyle(FlowTheme.textSecondary)
            Text(selectedOnDevice
                ? "Best for short messages and everyday rewrites. Review drafts carefully; complex instructions may work better with a cloud provider."
                : "Review every draft before inserting it. A successful check does not certify provider privacy, security, model quality, or permanent availability.")
                .font(.caption)
                .foregroundStyle(FlowTheme.textTertiary)
        }
    }

    private var practicing: some View {
        CadenceLoadingRow(
            title: "Drafting a synthetic practice update…",
            detail: "This sends no selected app text and never inserts the result.",
            accessibilityIdentifier: "scribe-practice-loading"
        )
    }

    private var practice: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Practice draft", systemImage: "doc.text.magnifyingglass")
                .font(.headline)
            Text("Review only. This synthetic draft was not inserted or copied anywhere.")
                .font(.caption)
                .foregroundStyle(FlowTheme.textSecondary)
            ScrollView {
                Text(model.practiceDraft ?? "")
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(FlowTheme.subtle, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 10) {
            if model.stage != .chooseProvider
                && model.stage != .validating
                && model.stage != .ready
                && model.stage != .practicing {
                CadenceActionButton(title: "Back", role: .quiet) {
                    retireOperation()
                    if model.stage != .practice, let choice = model.choice {
                        onSwitchProvider(providerKind(for: choice))
                    }
                    model.goBack()
                }
            }
            if model.stage != .validating && model.stage != .ready && model.stage != .practicing {
                CadenceActionButton(title: "Not now", role: .quiet, keyboardShortcut: .cancelAction) { dismiss() }
            }
            Spacer()
            switch model.stage {
            case .chooseProvider:
                EmptyView()
            case .advancedConfiguration:
                CadenceActionButton(title: "Review recipient and data use", role: .primary, isDefault: true) {
                    model.submitAdvancedConfiguration()
                }
            case .disclosure:
                CadenceActionButton(title: "I understand", role: .primary) {
                    acceptDisclosure()
                }
                .disabled(validationTask != nil)
            case .credential:
                CadenceActionButton(title: connectTitle, role: .primary) {
                    connect()
                }
                .disabled(validationTask != nil || ((model.choice == .openAI || model.choice == .openRouter) && model.selectedModel.isEmpty))
            case .validating:
                CadenceActionButton(title: "Cancel validation", role: .destructive) { dismiss() }
            case .ready:
                CadenceActionButton(title: "Try a practice draft", role: .quiet) { practiceDraft() }
                CadenceActionButton(title: "Done", role: .primary, isDefault: true) { dismiss() }
            case .practicing:
                CadenceActionButton(title: "Cancel practice", role: .quiet) { dismiss() }
            case .practice:
                CadenceActionButton(title: "Done", role: .primary, isDefault: true) { dismiss() }
            }
        }
    }

    private func providerCard(title: String, onDevice: Bool = false, detail: String, action: @escaping () -> Void) -> some View {
        let unavailable = onDevice && onDeviceUnavailableReason != nil
        return Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: onDevice ? "laptopcomputer" : "cloud")
                    .foregroundStyle(unavailable ? FlowTheme.textTertiary : FlowTheme.brand)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(FlowTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: unavailable ? "minus.circle" : "chevron.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(ProviderChoiceCardButtonStyle())
        .modifier(CadenceButtonActivation(activate: action))
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }

    private func setupError(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(FlowTheme.error)
            .accessibilityElement(children: .combine)
    }

    private func providerKind(for choice: ScribeProviderSetupChoice) -> ScribeProviderKind {
        switch choice {
        case .deepSeek: return .deepSeek
        case .openAI: return .openAIDirect
        case .openRouter: return .openRouter
        case .advanced: return .advanced
        }
    }

    private func retireOperation() {
        operationID = UUID()
        validationTask?.cancel()
        validationTask = nil
    }

    private func runOperation(validation: Bool = false, _ work: @escaping @MainActor () async -> Void) {
        retireOperation()
        let id = operationID
        let deadline = validation ? ContinuousClock().now.advanced(by: ScribeValidationBudget.duration) : nil
        validationTask = Task { @MainActor in
            guard !Task.isCancelled, operationID == id else { return }
            await ScribeValidationBudget.$deadline.withValue(deadline) { await work() }
            if operationID == id { validationTask = nil }
        }
    }

    private func selectOnDevice() {
        localFailure = nil
        runOperation {
            do {
                try await onSelectOnDevice()
                guard !Task.isCancelled else { return }
                selectedOnDevice = true
                model.validationSucceeded()
            } catch {
                guard !Task.isCancelled else { return }
                localFailure = "Apple Intelligence could not be selected. Check its availability in System Settings and try again."
            }
        }
    }

    private func connect() {
        guard model.beginValidation(), let choice = model.choice else { return }
        let key = model.credential
        runOperation(validation: true) {
            do {
                switch choice {
                case .deepSeek:
                    try await onConnectDeepSeek(key)
                case .openAI:
                    guard !model.selectedModel.isEmpty else { model.validationFailed("Search for and choose an OpenAI model before connecting."); return }
                    try await onConnectOpenAI(model.selectedModel, key)
                case .openRouter:
                    guard !model.selectedModel.isEmpty else { model.validationFailed("Search for and choose an OpenRouter model before connecting."); return }
                    try await onConnectOpenRouter(model.selectedModel, key)
                case .advanced:
                    try await onConnectAdvanced(model.advancedBaseURL, model.advancedModel, key)
                }
                guard !Task.isCancelled else { return }
                model.validationSucceeded()
            } catch let failure as ScribeProviderFailure {
                guard !Task.isCancelled else { return }
                model.validationFailed(failure.userMessage)
            } catch let configuration as ScribeProviderConfigurationError {
                guard !Task.isCancelled else { return }
                model.validationFailed(configuration.setupMessage)
            } catch {
                guard !Task.isCancelled else { return }
                model.validationFailed("Cadence could not validate this provider. Check the connection details and try again.")
            }
        }
    }

    private func acceptDisclosure() {
        guard let choice = model.choice else { return }
        let provider = providerKind(for: choice)
        let advancedBaseURL = choice == .advanced ? model.advancedBaseURL : nil
        runOperation {
            do {
                try await onAcceptDisclosure(provider, advancedBaseURL)
                guard !Task.isCancelled else { return }
                model.disclosureAccepted = true
                model.acceptDisclosure()
            } catch {
                guard !Task.isCancelled else { return }
                model.disclosureFailed()
            }
        }
    }

    private func discoverModels() {
        guard let provider: ScribeProviderKind = model.choice == .openAI ? .openAIDirect : (model.choice == .openRouter ? .openRouter : nil) else { return }
        let credential = model.credential
        model.resetDiscovery()
        runOperation(validation: true) {
            let entries = await onDiscoverModels(provider, credential, model.disclosureAccepted, model.modelSearchQuery)
            guard !Task.isCancelled else { return }
            model.setDiscoveredModels(entries)
        }
    }

    private func practiceDraft() {
        model.beginPractice()
        runOperation {
            do {
                let draft = try await onGeneratePractice()
                guard !Task.isCancelled else { return }
                model.practiceSucceeded(draft)
            } catch let failure as ScribeProviderFailure {
                guard !Task.isCancelled else { return }
                model.practiceFailed(failure.userMessage)
            } catch {
                guard !Task.isCancelled else { return }
                model.practiceFailed("Cadence could not create the practice draft. You can finish setup and try Compose later.")
            }
        }
    }

    private func dismiss() {
        retireOperation()
        model.clearCandidate()
        onDismiss()
    }

    private var title: String {
        switch model.stage {
        case .chooseProvider: return "Set up Compose"
        case .advancedConfiguration: return "Configure an Advanced provider"
        case .disclosure:
            if model.choice == .deepSeek { return ScribeProviderDisclosure.deepSeekTitle }
            if model.choice == .openAI { return "Connect to OpenAI" }
            if model.choice == .openRouter { return "Connect to OpenRouter" }
            let origin = model.normalizedAdvancedEndpoint?.normalizedOrigin ?? "the configured provider"
            return "Connect to \(origin)"
        case .credential: return "Connect Compose"
        case .validating: return "Check provider compatibility"
        case .ready: return "Compose ready"
        case .practicing: return "Try Compose safely"
        case .practice: return "Practice complete"
        }
    }

    private var subtitle: String {
        switch model.stage {
        case .chooseProvider: return "Choose where to draft. Review data use before connecting."
        case .advancedConfiguration: return "No network request occurs on this step"
        case .disclosure: return "Review before any validation request"
        case .credential: return "Cadence saves your key only after the connection succeeds."
        case .validating: return "Synthetic request only"
        case .ready: return "Provider configuration saved on this Mac"
        case .practicing: return "Synthetic request only · no insertion"
        case .practice: return "Review-only setup result"
        }
    }

    private var connectTitle: String {
        if model.choice == .deepSeek { return "Connect and validate with DeepSeek" }
        if model.choice == .openAI { return "Connect and validate with OpenAI" }
        if model.choice == .openRouter { return "Connect and validate with OpenRouter" }
        let host = model.normalizedAdvancedEndpoint?.requestURL.host ?? "provider"
        return "Connect and validate \(host)"
    }

    private var disclosureText: String {
        if model.choice == .deepSeek {
            return ScribeProviderDisclosure.deepSeek
        }
        if model.choice == .openAI { return ScribeProviderDisclosure.openAIDirect }
        if model.choice == .openRouter { return ScribeProviderDisclosure.openRouter }
        let origin = model.normalizedAdvancedEndpoint?.normalizedOrigin ?? "the configured endpoint"
        return ScribeProviderDisclosure.advanced(origin: origin)
    }


}

private struct ProviderChoiceCardButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? FlowTheme.textPrimary : FlowTheme.textSecondary)
            .cadenceSurface(fill: isEnabled ? (configuration.isPressed ? FlowTheme.brandWash : FlowTheme.elevated) : FlowTheme.subtle,
                            border: isEnabled && hovered ? FlowTheme.brand : FlowTheme.border)
            .onHover { hovered = $0 }
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .animation(
                reduceMotion ? nil : .easeOut(duration: 0.12),
                value: configuration.isPressed
            )
    }
}

private extension ScribeProviderConfigurationError {
    var setupMessage: String {
        switch self {
        case .invalidBaseURL: return "Enter an absolute HTTPS API base URL with a host."
        case .insecureBaseURL: return "Compose provider URLs must use HTTPS."
        case .embeddedCredentials: return "Remove the username or password from the URL. Enter the API key separately."
        case .queryOrFragment: return "Enter an API base URL without a query or fragment."
        case .unsafePath: return "The API base path contains an unsafe or ambiguous segment."
        case .requestURLInsteadOfBase: return "Enter the API base prefix, not a URL ending in /chat/completions."
        case .invalidModel: return "Enter a model identifier up to 256 bytes with no control characters."
        }
    }
}
