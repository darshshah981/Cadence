import AppKit
import SwiftUI

@MainActor
private final class InstalledApplicationPickerIconCache {
    static let shared = InstalledApplicationPickerIconCache()
    private let cache = NSCache<NSURL, NSImage>()

    private init() { cache.countLimit = 64 }

    func icon(for bundleURL: URL) -> NSImage {
        let key = bundleURL.standardizedFileURL as NSURL
        if let cached = cache.object(forKey: key) { return cached }
        let workspaceIcon = NSWorkspace.shared.icon(forFile: bundleURL.path)
        let icon = (workspaceIcon.copy() as? NSImage) ?? workspaceIcon
        icon.size = NSSize(width: 32, height: 32)
        cache.setObject(icon, forKey: key)
        return icon
    }
}

struct SettingsView: View {
    @ObservedObject var appModel: AppModel
    var maxContentWidth: CGFloat?
    var contentPadding = EdgeInsets()
    private static let appsAnchor = "writing-by-app"
    @State private var revealApps = false
    @State private var textEditExpanded = false
    @State private var newApplication: InstalledApplicationDescriptor?
    @State private var appRuleError: String?
    @State private var pendingApplicationEditor: ApplicationConfiguration?
    @State private var writingCounts = AppWritingCounts()
    @State private var isApplicationPickerPresented = false
    @State private var editingApplicationConfiguration: ApplicationConfiguration?
    @State private var shortcutDraft: PersonalShortcut?
    @State private var editingStyleProfile: WritingStyleProfile?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            // Fixture windows pin an exact content width; prefer that over a
            // GeometryReader that can lag one layout pass behind the outer frame.
            let measuredWidth = fixtureLayoutWidth ?? proxy.size.width
            let compact = measuredWidth < CadenceDesignMetrics.compactActionBreakpoint
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    CadencePageTitle(title: "Settings")
                    Spacer(minLength: 6)
                    if appModel.featureFlags.scribeEnabled {
                        Button {
                            selectCategory(.scribe)
                            revealApps = true
                        } label: {
                            Label("By app", systemImage: "square.grid.2x2")
                                .fixedSize()
                        }
                        .buttonStyle(CadenceActionButtonStyle(role: .secondary))
                        .controlSize(.small)
                        .help("Compare Dictation and Compose in each app")
                        .accessibilityLabel("Writing by app")
                        .accessibilityIdentifier("settings-writing-by-app")
                    }
                    if compact { categorySelector }
                }
                if !compact { settingsRail }
                ScrollViewReader { scroll in
                    settingsContent
                        .id(appModel.settingsPresentationState.selectedCategory)
                        .task(id: revealApps) {
                            guard revealApps, appModel.settingsPresentationState.selectedCategory == .scribe else { return }
                            await Task.yield()
                            guard !Task.isCancelled else { return }
                            scroll.scrollTo(Self.appsAnchor, anchor: .top)
                            revealApps = false
                        }
                }
            }
            .tint(FlowTheme.brand)
            .cadenceFocusAppearance()
            .frame(maxWidth: 750, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .top)
            .padding(contentPadding)
            .frame(maxWidth: maxContentWidth, alignment: .topLeading)
            .frame(width: fixtureLayoutWidth, alignment: .topLeading)
            .animation(FlowMotion.enabled(FlowMotion.control, reduceMotion: reduceMotion), value: appModel.transcriptionConfiguration.decodingMode)
            .sheet(item: $editingStyleProfile) { profile in
                WritingStyleProfileEditor(profile: profile) { draft in
                    let original = profile.name.isEmpty ? nil : profile
                    return appModel.saveWritingStyleProfile(draft, replacing: original) ? nil : appModel.personalizationSaveWarning
                }
            }
            .sheet(isPresented: $isApplicationPickerPresented, onDismiss: {
                guard let editor = pendingApplicationEditor else { return }
                pendingApplicationEditor = nil
                editingApplicationConfiguration = editor
            }) {
                InstalledApplicationPickerSheet(
                    applications: appModel.installedApplications,
                    configurations: appModel.applicationConfigurations,
                    onRefresh: appModel.refreshInstalledApplications,
                    onSelect: addApplication,
                    snapshot: writingSnapshot
                )
            }
            .sheet(item: $editingApplicationConfiguration) { configuration in
                ApplicationPromptEditorSheet(
                    configuration: configuration,
                    adaptsCompose: appModel.scribeAppAdaptationEnabled,
                    cleanup: appModel.transcriptionConfiguration.appAwarePolishingEnabled,
                    onSave: saveApplicationPromptConfiguration
                )
            }
        }
    }

    /// When UI-test fixtures pin a content width, use it for the compact rail
    /// decision so 559/560 breakpoints are deterministic on CI runners.
    private var fixtureLayoutWidth: CGFloat? {
        #if DEBUG
        return ScribeLaunchFixtures.settingsContentWidth
        #else
        return nil
        #endif
    }

    private var categorySelector: some View {
        let selection = Binding(get: { appModel.settingsPresentationState.selectedCategory }, set: selectCategory)
        return Picker("Settings category", selection: selection) {
            ForEach(visibleCategories, id: \.self) { category in
                Text(category.title).tag(category)
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .fixedSize()
        .accessibilityLabel("Settings category")
        .accessibilityIdentifier("settings-category-selector")
        .modifier(CadenceChoiceNavigation(selection: selection, choices: visibleCategories))
    }

    private var visibleCategories: [SettingsCategoryID] {
        SettingsCategoryID.visibleCategories(
            scribeEnabled: appModel.featureFlags.scribeEnabled,
            granolaEnabled: appModel.featureFlags.granolaEnabled
        )
    }

    private var settingsRail: some View {
        HStack(spacing: 4) {
            ForEach(visibleCategories, id: \.self) { category in
                let selected = appModel.settingsPresentationState.selectedCategory == category
                Button { selectCategory(category) } label: {
                    SettingsTabLabel(category: category, selected: selected)
                }
                .buttonStyle(.cadencePlain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("settings-category-\(category.rawValue)")
                .accessibilityLabel(category.title)
            }
        }
        .padding(4)
        .cadenceSurface()
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-category-rail")
    }

    private var settingsContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 21) {
                switch appModel.settingsPresentationState.selectedCategory {
                case .general:
                    if !appModel.permissions.allRequiredGranted {
                        setupSection
                    }
                    generalPreferencesSection
                    personalizationSection
                case .dictation:
                    startStopSection
                    writingStyleSection
                    spokenPhraseSection
                    dictionarySection
                    fillerWordsSection
                case .scribe:
                    if appModel.featureFlags.scribeEnabled {
                        scribeSection
                        appsSection
                        scribeIntegrationsSection
                    }
                case .meetings:
                    if appModel.featureFlags.granolaEnabled {
                        meetingsSection
                    }
                case .apps, .providers:
                    EmptyView()
                case .privacy:
                    privacySection
                    if appModel.featureFlags.scribeEnabled {
                        diagnosticsSection
                    } else {
                        // The Compose category is hidden during rollback.
                        // Keep prior consent withdrawal and removal reachable.
                        if appModel.scribePersistentMemoryPreferences.acceptedDisclosureRevision > 0 {
                            settingsSection(title: "Saved memory") {
                                FlowSectionCard { ScribePersistentMemorySettingsView(appModel: appModel) }
                            }
                        }
                        if !appModel.savedScribeProviders.isEmpty || appModel.savedProviderNotice != nil {
                            settingsSection(title: "Saved writing providers") {
                                FlowSectionCard { ScribeProviderManagementView(appModel: appModel) }
                            }
                        }
                    }
                case .advanced:
                    advancedSection
                }
                versionFooter
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.horizontal, 2)
            .padding(.bottom, 18)
        }
        .accessibilityLabel(appModel.settingsPresentationState.selectedCategory.title)
        .accessibilityIdentifier("settings-category-content-\(appModel.settingsPresentationState.selectedCategory.rawValue)")
    }

    private var scribeIntegrationsSection: some View {
        Group {
            settingsSection(title: "Writing provider") {
                FlowSectionCard {
                    ScribeProviderManagementView(appModel: appModel)
                }
            }
            settingsSection(title: "Default Compose style") {
                FlowSectionCard { ComposeGlobalWritingDefaultsView(appModel: appModel) }
            }
            settingsSection(title: "Project styles for one recording") {
                FlowSectionCard { ComposeProjectStylesView(appModel: appModel) }
            }
            textEditOptions
        }
    }

    private var textEditOptions: some View {
        let showsMemory = appModel.featureFlags.composeMemoryEnabled && appModel.featureFlags.composeAdaptersEnabled
        let saved = appModel.scribeTextEditWritingDefaults.summary
        let memory = showsMemory && appModel.scribeSessionMemoryPreferences.permitsTextEditUse
        let showsSavedFacts = appModel.featureFlags.composePersistentMemoryEnabled
            || appModel.scribePersistentMemoryPreferences.acceptedDisclosureRevision > 0
        let selected = appModel.featureFlags.composeContextEnabled
            && appModel.scribeSelectedTextContextPreferences.permitsTextEditCapture
        return FlowSectionCard {
            DisclosureGroup(isExpanded: $textEditExpanded) {
                ComposeTextEditWritingDefaultsView(appModel: appModel)
                if appModel.featureFlags.composeContextEnabled {
                    insetDivider
                    ScribeSelectedTextContextSettingsView(appModel: appModel)
                }
                if showsMemory {
                    insetDivider
                    Text("Session memory · Preview").font(.headline).padding([.top, .horizontal], 12)
                    ScribeSessionMemorySettingsView(appModel: appModel)
                }
                if showsSavedFacts {
                    insetDivider
                    ScribePersistentMemorySettingsView(appModel: appModel)
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Apple TextEdit only")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(FlowTheme.textPrimary)
                    Text("Optional Compose settings for Apple’s TextEdit app. Other editors and Dictation are unaffected.")
                        .font(.callout).foregroundStyle(FlowTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if appModel.scribeTextEditWritingDefaultsUnavailable {
                        Text("Saved preferences unavailable").font(.caption).foregroundStyle(FlowTheme.error)
                    } else if !saved.isEmpty {
                        Text(appModel.scribeTextEditWritingDefaultsSupersededByProfile
                             ? "Saved but paused by the TextEdit rule · \(saved)"
                             : "Saved for TextEdit · \(saved)")
                            .font(.caption).foregroundStyle(FlowTheme.textSecondary)
                    }
                    if selected {
                        Text("Selected text enabled for Apple Intelligence")
                            .font(.caption).foregroundStyle(FlowTheme.textSecondary)
                    }
                    if memory {
                        Text("Document recognition enabled").font(.caption).foregroundStyle(FlowTheme.textSecondary)
                    }
                    if showsSavedFacts && appModel.scribePersistentMemoryPreferences.permitsTextEditRetention {
                        Text("Saved memory enabled · Manage or forget facts here")
                            .font(.caption).foregroundStyle(FlowTheme.textSecondary)
                    }
                }
            }
            .disclosureGroupStyle(CadenceDisclosureGroupStyle(accessibilityIdentifier: "settings-textedit-only"))
            .padding(12)
        }
    }

    private var writingSnapshot: AppWritingSettingsSnapshot {
        var snapshot = appModel.appWritingSettings
        snapshot.scoped = writingCounts
        return snapshot
    }

    private func refreshWritingCounts() {
        writingCounts = AppWritingCounts(
            vocabulary: appModel.transcriptionConfiguration.vocabularyText,
            activeShortcuts: appModel.spokenShortcutsEnabled ? appModel.personalizationLibrary.shortcuts : []
        )
    }

    private var writingProviderNotice: String? {
        switch appModel.scribeProviderReadiness {
        case .ready: nil
        case .setupRequired, .removed: "Choose a writing provider below to use these Compose styles."
        case .disabled: "Your writing provider is off. Your Compose styles are saved."
        case .validating: "Checking the writing provider for Compose…"
        case .temporarilyUnavailable: "Your writing provider is temporarily unavailable. Your Compose styles are saved."
        case .configurationInvalid, .deprecated, .needsAttention: "Check your writing provider below before using Compose."
        }
    }

    private var appsSection: some View {
        let snapshot = writingSnapshot
        let saved = appModel.applicationConfigurations.sorted {
            $0.application.lastKnownDisplayName.localizedStandardCompare($1.application.lastKnownDisplayName) == .orderedAscending
        }
        let suggestedApps = appModel.installedApplications.filter { application in
            guard application.isInstalled, application.isUserFacing,
                  snapshot.showsInOverview(application) else { return false }
            return ApplicationSettingsConfigurationState.resolve(
                application: application, configurations: saved
            ) == .unconfigured
        }
        return settingsSection(title: "Writing by app") {
            FlowSectionCard {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Dictation types what you say. Compose drafts a message or prompt.", systemImage: "text.bubble")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(FlowTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(snapshot.cleansDictation
                         ? "Dictation adjusts spacing and punctuation at insertion. Compose uses the app where you start speaking."
                         : "App cleanup is off in Dictation. Compose uses the app where you start speaking.")
                        .font(.callout).foregroundStyle(FlowTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                insetDivider
                SettingsToggleRow(
                    title: "Adapt Compose to the app",
                    description: snapshot.adaptsCompose
                        ? "An enabled app rule takes priority over your usual Compose style. The switches below affect Compose only."
                        : "App rules are paused. Your saved rules stay here until you turn this back on.",
                    isOn: scribeAppAdaptationBinding,
                    accessibilityIdentifier: "scribe-adaptation-toggle"
                )
                if let writingProviderNotice {
                    Text(writingProviderNotice)
                        .font(.callout).foregroundStyle(FlowTheme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding([.horizontal, .bottom], 12)
                }
                ForEach(saved) { rule in
                    insetDivider
                    configuredApplicationRow(rule, snapshot: snapshot)
                }
                ForEach(suggestedApps) { app in
                    insetDivider
                    HStack(spacing: 10) {
                        applicationSummary(app, snapshot: snapshot)
                        Button("Customize") { addApplication(app) }
                            .buttonStyle(CadenceActionButtonStyle(role: .secondary))
                            .controlSize(.small)
                            .accessibilityLabel("Customize Compose in \(app.writingDisplayName)")
                    }
                    .padding(12)
                }
                if saved.isEmpty && suggestedApps.isEmpty {
                    insetDivider
                    Text("Choose an app below to see how it handles your words. Saving a rule is optional.")
                        .font(.callout).foregroundStyle(FlowTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                insetDivider
                Button {
                    appModel.refreshInstalledApplications()
                    isApplicationPickerPresented = true
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "plus").frame(width: 20)
                        Text("View or add an app").font(.system(size: 12, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(FlowTheme.textPrimary)
                    .contentShape(Rectangle())
                    .padding(12)
                }
                .buttonStyle(.cadencePlain)
                .accessibilityIdentifier("settings-add-application")
                if let appRuleError {
                    Text(appRuleError).font(.callout).foregroundStyle(FlowTheme.error)
                        .fixedSize(horizontal: false, vertical: true).padding(12)
                }
            }
        }
        .id(Self.appsAnchor)
        .onAppear {
            refreshWritingCounts()
            appModel.refreshInstalledApplications()
        }
        .onChange(of: appModel.transcriptionConfiguration.vocabularyText) { _, _ in refreshWritingCounts() }
        .onChange(of: appModel.personalizationLibrary.shortcuts) { _, _ in refreshWritingCounts() }
        .onChange(of: appModel.spokenShortcutsEnabled) { _, _ in refreshWritingCounts() }
    }

    private func applicationSummary(
        _ app: InstalledApplicationDescriptor, snapshot: AppWritingSettingsSnapshot
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(nsImage: InstalledApplicationPickerIconCache.shared.icon(for: app.bundleURL))
                .resizable().scaledToFit().frame(width: 28, height: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: app.writingDisplayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .lineLimit(2)
                AppWritingSummaryLines(summary: snapshot.summary(for: app))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func configuredApplicationRow(
        _ configuration: ApplicationConfiguration, snapshot: AppWritingSettingsSnapshot
    ) -> some View {
        let reference = configuration.application
        let app = appModel.installedApplications.first {
            $0.bundleIdentifier == reference.bundleIdentifier && $0.bundleURL.standardizedFileURL == reference.lastKnownBundleURL.standardizedFileURL
        } ?? InstalledApplicationDescriptor(
            bundleURL: reference.lastKnownBundleURL, bundleIdentifier: reference.bundleIdentifier,
            displayName: reference.lastKnownDisplayName, version: nil, build: nil,
            isInstalled: appModel.installedApplications.isEmpty, isRunning: false
        )
        return HStack(spacing: 10) {
            applicationSummary(app, snapshot: snapshot)
            Button("Edit") {
                newApplication = nil
                editingApplicationConfiguration = configuration
            }
            .buttonStyle(CadenceActionButtonStyle(role: .secondary))
            .controlSize(.small)
            .accessibilityLabel("Edit Compose instructions for \(app.writingDisplayName)")
            .accessibilityIdentifier("settings-edit-application-\(configuration.id.uuidString)")
            VStack(spacing: 3) {
                ruleSwitch(configuration, name: app.writingDisplayName)
                    .disabled(!snapshot.adaptsCompose)
                Text(ruleStatus(configuration, in: app, adaptsCompose: snapshot.adaptsCompose))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .accessibilityHidden(true)
            }
            .frame(minWidth: 44)
        }
        .padding(12)
        .accessibilityElement(children: .contain)
    }

    private func ruleStatus(
        _ configuration: ApplicationConfiguration, in app: InstalledApplicationDescriptor, adaptsCompose: Bool
    ) -> String {
        guard adaptsCompose else { return "Paused" }
        guard configuration.isEnabled else { return "Off" }
        return app.isInstalled ? "On" : "Saved"
    }

    private func ruleSwitch(_ configuration: ApplicationConfiguration, name: String) -> some View {
        CadenceToggle(
            title: "Use Compose rule for \(name)",
            isOn: Binding(
                get: { configuration.isEnabled },
                set: { enabled in
                    Task { @MainActor in
                        do {
                            _ = try await appModel.setApplicationConfigurationEnabled(configuration.id, enabled: enabled)
                            appRuleError = nil
                        } catch {
                            appRuleError = "Couldn’t change this rule. Your previous setting is still saved."
                        }
                    }
                }
            )
        )
            .labelsHidden()
            .controlSize(.small)
            .help("Use this rule for Compose only. Dictation keeps its own settings.")
    }

    private func addApplication(_ application: InstalledApplicationDescriptor) {
        let selection = ApplicationSettingsConfigurationState.resolve(
            application: application, configurations: appModel.applicationConfigurations
        )
        let configuration: ApplicationConfiguration
        switch selection {
        case .configured(let existing):
            newApplication = nil
            configuration = existing
        case .unconfigured:
            // Looking up an app or cancelling the editor must not install a
            // generic rule over a built-in Slack or coding preset.
            let reference = ApplicationReference(
                bundleIdentifier: application.bundleIdentifier, lastKnownBundleURL: application.bundleURL,
                lastKnownDisplayName: application.displayName
            )
            guard let draft = try? ApplicationConfiguration(
                application: reference, isEnabled: true,
                familyID: ScribeGuidanceResolver.builtInFamily(for: application.bundleIdentifier) ?? .general,
                presetSelection: .familyDefault, customGuidance: nil, revision: 0
            ) else {
                appRuleError = "Couldn’t open this app. Refresh the list and try again."
                return
            }
            configuration = draft
            newApplication = application
        }
        appRuleError = nil
        if isApplicationPickerPresented {
            pendingApplicationEditor = configuration
            isApplicationPickerPresented = false
        } else {
            editingApplicationConfiguration = configuration
        }
    }

    private func saveApplicationPromptConfiguration(
        _ configuration: ApplicationConfiguration, familyID: ScribeEnvironmentFamilyID,
        preset: ScribePresetSelection, notes: ScribeCustomGuidance?, override: ScribeCustomGuidance?
    ) async throws {
        if let newApplication {
            guard ApplicationSettingsConfigurationState.resolve(
                application: newApplication, configurations: appModel.applicationConfigurations
            ) == .unconfigured else { throw ApplicationConfigurationWriterError.staleSnapshot }
            _ = try await appModel.upsertApplicationConfiguration(
                for: newApplication, familyID: familyID, presetSelection: preset,
                customGuidance: notes, promptOverride: override, createOnly: true
            )
        } else {
            _ = try await appModel.updateApplicationConfiguration(
                configuration.id, isEnabled: configuration.isEnabled, familyID: familyID,
                presetSelection: preset, customGuidance: notes, promptOverride: override,
                replacing: configuration
            )
        }
        appRuleError = nil
    }

    private func selectCategory(_ category: SettingsCategoryID) {
        appModel.dismissScribeProviderSetup()
        appModel.selectSettingsCategory(category)
    }

    private var diagnosticsSection: some View {
        settingsSection(title: "Local diagnostics") {
            FlowSectionCard {
                VStack(alignment: .leading, spacing: 8) {
                    DictationTimingReport(buffer: appModel.dictationTimings)
                    Divider()
                    ComposeTimingReport(buffer: appModel.scribePerformanceSamples)
                    Divider()
                    SettingsLabelRow(title: "Compose diagnostics", description: "Content-free local setup and recovery outcomes. Never uploaded automatically.")
                    HStack { CadenceActionButton(title: "Clear", role: .destructive) { appModel.clearScribeDiagnostics() }; CadenceActionButton(title: "Export…", role: .secondary) { appModel.exportScribeDiagnostics() } }
                }.padding(12)
            }
        }
    }

    private func settingsSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(FlowTheme.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, 2)
            content()
        }
    }

    private var setupSection: some View {
        settingsSection(title: "Needs attention") {
            PermissionSetupCard(appModel: appModel)
        }
    }

    private var generalPreferencesSection: some View {
        Group {
            settingsSection(title: "Appearance") {
                FlowSectionCard {
                    AdaptiveSettingsRow(title: "Theme", controlWidth: 248) {
                        AppearanceSlidingSelector(
                            selection: Binding(
                                get: { appModel.appearancePreference },
                                set: { appModel.setAppearancePreference($0) }
                            )
                        )
                        .accessibilityIdentifier("settings-appearance-menu")
                    }
                    .padding(12)
                }
            }

            settingsSection(title: "Feedback") {
                FlowSectionCard {
                    SettingsToggleRow(
                        title: "Start sound",
                        description: nil,
                        isOn: dictationActivationSoundBinding
                    )
                    .help("Play a short chime when Cadence begins listening.")
                    insetDivider
                    SettingsToggleRow(
                        title: "Completion sound",
                        description: nil,
                        isOn: dictationCompletionSoundBinding
                    )
                    .help("Play a short chime after text is inserted or copied.")
                    insetDivider
                    SettingsToggleRow(
                        title: "Shortcut hint",
                        description: nil,
                        isOn: showsShortcutDockBinding
                    )
                    .help("Show a small on-screen reminder for how to stop or release dictation.")
                }
            }
        }
    }

    private var startStopSection: some View {
        settingsSection(title: "Start & Stop") {
            FlowSectionCard {
                shortcutsSection
            }
        }
    }

    private var meetingsSection: some View {
        Group {
            settingsSection(title: "Recording") {
                FlowSectionCard {
                    AdaptiveSettingsRow(title: "Capture source", controlWidth: 330) {
                        FlowSegmentedControl(
                            options: MeetingCaptureSource.allCases,
                            selection: meetingCaptureSourceBinding,
                            title: \.displayName
                        )
                        .accessibilityIdentifier("settings-meeting-capture-source")
                    }
                    .padding(12)
                    insetDivider
                    captureReadinessRow
                }
            }

            settingsSection(title: "Notes") {
                FlowSectionCard {
                    meetingNotesRow
                }
            }

            settingsSection(title: "Calendar context") {
                FlowSectionCard {
                    calendarControls
                    if appModel.googleCalendarConnectionState.isConnected {
                        let scope = appModel.calendarReminderScope
                        insetDivider
                        SettingsToggleRow(
                            title: "Show meeting titles in notifications",
                            description: "Applies to future reminders until you quit Cadence or change connections. Titles may appear on the Lock Screen.",
                            isOn: Binding(get: { appModel.showsCalendarReminderTitles },
                                          set: { appModel.setShowsCalendarReminderTitles($0, for: scope) }),
                            accessibilityIdentifier: "settings-calendar-reminder-titles"
                        )
                        .disabled(appModel.isConnectingGoogleCalendar)
                    }
                }
            }
        }
    }

    private var scribeSection: some View {
        settingsSection(title: "Shortcut and review") {
            FlowSectionCard {
                ShortcutSettingRow(
                    title: "Shortcut",
                    description: nil,
                    hint: nil,
                    isEnabled: scribeEnabledBinding,
                    shortcut: scribeShortcutBinding,
                    onRecordingChange: appModel.setShortcutRecordingActive
                )
                .help("Hold to speak. Double-press to keep listening without holding.")
                insetDivider
                CadenceDropdownRow(
                    title: "Draft text size",
                    detail: "Enlarge the text you review and edit in Compose.",
                    selection: Binding(
                        get: { appModel.composeReadingSize },
                        set: { appModel.setComposeReadingSize($0) }
                    ),
                    accessibilityIdentifier: "scribe-draft-text-size",
                    keyboardChoices: ComposeReadingSize.allCases
                ) {
                    ForEach(ComposeReadingSize.allCases, id: \.self) { size in
                        Text(size.title).tag(size)
                    }
                }
                .padding(12)
                insetDivider
                SettingsToggleRow(
                    title: "Require original cursor",
                    description: "Compare the cursor position and selection length on this Mac. If they change or the app can’t report them, use Copy instead. This check reads no text.",
                    isOn: Binding(
                        get: { appModel.requireComposeCursor },
                        set: { appModel.setRequireComposeCursor($0) }
                    ),
                    accessibilityIdentifier: "scribe-require-original-cursor"
                )
            }
        }
    }

    private var writingStyleSection: some View {
        settingsSection(title: "Speech and cleanup") {
            FlowSectionCard {
                qualityControls
                    .disabled(appModel.installingSpeechModel != nil)
                insetDivider
                SpeechModelSetupRow(appModel: appModel, model: appModel.transcriptionConfiguration.model.recognitionModel)
                if let pending = appModel.installingSpeechModel,
                   pending != appModel.transcriptionConfiguration.model.recognitionModel,
                   !(pending == .baseEnglish && appModel.featureFlags.granolaEnabled) {
                    insetDivider
                    SpeechModelSetupRow(appModel: appModel, model: pending)
                }
                if appModel.featureFlags.granolaEnabled && appModel.transcriptionConfiguration.model.recognitionModel != .baseEnglish {
                    insetDivider
                    SpeechModelSetupRow(appModel: appModel, model: .baseEnglish, forMeetings: true)
                }
                insetDivider
                SettingsToggleRow(
                    title: "Adapt punctuation and spacing",
                    description: "Dictation only. Add punctuation in writing apps and skip the final space in chat and code. Compose instructions never rewrite your dictation.",
                    isOn: appAwarePolishingBinding
                )
                .accessibilityIdentifier("dictation-app-punctuation")
                insetDivider
                Label {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("A sparkle means cleanup or spelling rules may apply. “Polished” means Cadence changed the recognized text.")
                        if appModel.featureFlags.scribeEnabled {
                            Text("To review a transcript before inserting it, choose “Record words only…” from the Cadence menu bar icon.")
                        }
                    }
                } icon: {
                    Image(systemName: "sparkles").foregroundStyle(FlowTheme.brand)
                }
                .font(.callout).foregroundStyle(FlowTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
        }
    }

    private var spokenPhraseSection: some View {
        settingsSection(title: "Spoken phrase") {
            FlowSectionCard {
                SettingsToggleRow(
                    title: "Press Return with a spoken phrase",
                    description: "Return may send a message. If Cadence can’t confirm the cursor position, check the text and press Return yourself.",
                    isOn: pressEnterCommandBinding
                )
                .help("Say the phrase at the end of dictation. Return requires the original editable field and may send a message. Shortcut expansions cannot trigger it.")
                if appModel.transcriptionConfiguration.pressEnterCommandEnabled {
                    insetDivider
                    HStack(alignment: .center, spacing: 12) {
                        Text("Trigger phrase")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(FlowTheme.textPrimary)

                        Spacer(minLength: 16)

                        TextField(
                            DictationCommandPhrase.defaultValue,
                            text: pressEnterCommandPhraseBinding
                        )
                        .textFieldStyle(.plain)
                        .cadenceSettingsFieldChrome()
                        .frame(width: 180)
                        .accessibilityLabel("Return command trigger phrase")
                        .accessibilityIdentifier("press-enter-command-phrase")
                        .help("Use a short phrase that you are unlikely to dictate by accident.")
                    }
                    .padding(12)
                }
            }
        }
    }

    private var dictionarySection: some View {
        settingsSection(title: "Dictionary") {
            FlowSectionCard {
                SettingsToggleRow(
                    title: "Built-in vocabulary",
                    description: "Recognize names like Mercor, Claude Code and ChatGPT, plus newer everyday terms. Your spellings take priority.",
                    isOn: Binding(
                        get: { appModel.transcriptionConfiguration.currentVocabularyEnabled },
                        set: { appModel.setCurrentVocabularyEnabled($0) }
                    ),
                    accessibilityIdentifier: "settings-current-vocabulary"
                )
                .padding(12)
                insetDivider
                DictionarySpellingForm(appModel: appModel)
                insetDivider
                DictionaryScopeEditor(appModel: appModel)
                insetDivider
                vocabularyControls
            }
        }
    }

    private var fillerWordsSection: some View {
        settingsSection(title: "Speech cleanup") {
            FlowSectionCard {
                fillerWordControls
                insetDivider
                SettingsToggleRow(
                    title: "Apply spoken corrections",
                    description: "Say “Thursday, actually Friday” to keep only “Friday”. Works locally for clear corrections to weekdays, times, prices and percentages.",
                    isOn: Binding(
                        get: { appModel.transcriptionConfiguration.resolveSpokenCorrections },
                        set: { appModel.setResolveSpokenCorrections($0) }
                    ),
                    accessibilityIdentifier: "settings-dictation-corrections"
                )
            }
        }
    }

    private var personalizationSection: some View {
        settingsSection(title: "Personalization") {
            if let warning = appModel.personalizationSaveWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("personalization-save-warning")
            }
            FlowSectionCard {
                HStack(spacing: 12) {
                    SettingsLabelRow(
                        title: "Spoken shortcuts",
                        description: appModel.featureFlags.scribeEnabled
                            ? "Expand a phrase in Dictation or Compose."
                            : "Expand a phrase during Dictation."
                    )
                    Spacer()
                    CadenceToggle(
                        title: "Enable spoken shortcuts",
                        isOn: spokenShortcutsEnabledBinding
                    )
                    .labelsHidden()
                    .controlSize(.small)
                }
                .padding(12)

                if appModel.personalizationLibrary.shortcuts.isEmpty {
                    personalizationEmptyRow("No spoken shortcuts yet.")
                } else {
                    ForEach(appModel.personalizationLibrary.shortcuts) { shortcut in
                        insetDivider
                        PersonalShortcutRow(
                            shortcut: shortcut,
                            onEnable: { enabled in
                                var edited = shortcut
                                edited.isEnabled = enabled
                                appModel.savePersonalShortcut(edited, replacing: shortcut)
                            },
                            isEditing: shortcutDraft?.id == shortcut.id,
                            onEdit: { shortcutDraft = shortcut },
                            onDelete: {
                                if appModel.deletePersonalShortcut(shortcut), shortcutDraft?.id == shortcut.id {
                                    shortcutDraft = nil
                                }
                            }
                        )
                        if shortcutDraft?.id == shortcut.id, let shortcutDraft {
                            InlinePersonalShortcutEditor(
                                shortcut: shortcutDraft,
                                onCancel: { self.shortcutDraft = nil },
                                onSave: {
                                    if appModel.savePersonalShortcut($0, replacing: shortcutDraft) {
                                        self.shortcutDraft = nil
                                    }
                                }
                            )
                            .id(shortcutDraft.id)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }

                insetDivider
                Button {
                    shortcutDraft = PersonalShortcut(trigger: "", template: "")
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 18, height: 18)
                        Text("Add shortcut")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(FlowTheme.textPrimary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.cadencePlain)
                .padding(12)
                .accessibilityIdentifier("settings-add-spoken-shortcut")

                if let shortcutDraft, shortcutDraft.trigger.isEmpty,
                   !appModel.personalizationLibrary.shortcuts.contains(where: { $0.id == shortcutDraft.id }) {
                    InlinePersonalShortcutEditor(
                        shortcut: shortcutDraft,
                        onCancel: { self.shortcutDraft = nil },
                        onSave: {
                            if appModel.savePersonalShortcut($0, replacing: nil) {
                                self.shortcutDraft = nil
                            }
                        }
                    )
                    .id(shortcutDraft.id)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if appModel.featureFlags.scribeEnabled && !appModel.personalizationLibrary.styleProfiles.isEmpty {
                    insetDivider
                    DisclosureGroup {
                        Text("Saved for reference. These older profiles don’t affect Dictation or Compose. Use By app for current rules.")
                            .font(.callout).foregroundStyle(FlowTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(appModel.personalizationLibrary.styleProfiles) { profile in
                            insetDivider
                            PersonalizationItemRow(
                                title: profile.name,
                                detail: profile.appBundleIdentifier ?? "All apps",
                                onEdit: { editingStyleProfile = profile },
                                onDelete: { appModel.deleteWritingStyleProfile(id: profile.id) }
                            )
                        }
                    } label: {
                        Text("Older writing profiles · Inactive")
                    }
                    .disclosureGroupStyle(CadenceDisclosureGroupStyle(accessibilityIdentifier: "settings-archived-profiles"))
                    .padding(12)
                }
            }
        }
    }

    private func personalizationEmptyRow(_ message: String) -> some View {
        Text(message)
            .font(.system(size: 11))
            .foregroundStyle(FlowTheme.textTertiary)
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
    }

    private var privacySection: some View {
        settingsSection(title: "Data on this Mac") {
            FlowSectionCard {
                privacyPromiseRow
                insetDivider
                privacyControls
            }
        }
    }

    private var captureReadinessRow: some View {
        HStack(spacing: 10) {
            Image(systemName: appModel.permissions.screenRecordingGranted ? "speaker.wave.2.fill" : "speaker.slash.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(appModel.permissions.screenRecordingGranted ? FlowTheme.success : FlowTheme.textTertiary)
                .frame(width: 20)

            SettingsLabelRow(
                title: "System audio",
                description: appModel.permissions.screenRecordingGranted
                    ? nil
                    : "Permission required"
            )

            Spacer()

            Button("Screen Recording") {
                appModel.requestScreenRecordingAccess()
            }
            .buttonStyle(CadenceActionButtonStyle(role: .secondary))
            .controlSize(.small)
        }
        .padding(12)
    }

    private var meetingNotesRow: some View {
        SettingsActionRow(
            title: "Meeting notes",
            description: nil,
            buttonTitle: "Open"
        ) {
            appModel.showMeetingNotesWindow()
        }
        .help("Open meeting notes, transcripts, and summaries.")
    }

    private var qualityControls: some View {
        AdaptiveSettingsRow(title: "Quality", controlWidth: 220) {
            FlowSegmentedControl(
                options: WhisperDecodingMode.allCases,
                selection: Binding(
                    get: { appModel.transcriptionConfiguration.decodingMode },
                    set: { appModel.setDecodingMode($0) }
                ),
                title: \.productLabel,
                selectedStatus: qualityStatus
            )
            .accessibilityIdentifier("settings-quality-selector")
            .help("Both use the same speech model. Accurate can retry uncertain words and may take longer.")
        }
        .padding(12)
    }

    private var qualityStatus: FlowSegmentedStatus? {
        let summary = appModel.modelReadinessSummary
        switch summary.tone {
        case .ready:
            return nil
        case .working:
            return .working(help: "\(summary.title). \(summary.detail)")
        case .attention:
            return .attention(help: "\(summary.title). \(summary.detail)")
        }
    }

    private var privacyPromiseRow: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(FlowTheme.success)
                .frame(width: 20)

            SettingsLabelRow(
                title: "Private by default",
                description: "Speech recognition runs on this Mac. Cloud Compose sends text to your chosen provider when enabled."
            )
        }
        .padding(12)
    }

    private var advancedSection: some View {
        settingsSection(title: "Speech and audio") {
            FlowSectionCard {
                DisclosureGroup(isExpanded: advancedExpandedBinding) {
                    VStack(alignment: .leading, spacing: 0) {
                        insetDivider
                        advancedModelControls
                        insetDivider
                        advancedAudioControls
                        #if DEBUG
                        insetDivider
                        hudMotionLab
                        #endif
                    }
                    .padding(.top, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                } label: {
                    Text("Recognition and recording options")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(FlowTheme.textPrimary)
                }
                .disclosureGroupStyle(CadenceDisclosureGroupStyle(
                    accessibilityIdentifier: "settings-advanced-disclosure"
                ))
                .padding(12)
                insetDivider
                SettingsActionRow(
                    title: appModel.onboardingProgress.wasSkipped && !appModel.onboardingProgress.isComplete
                        ? "Resume onboarding"
                        : "Replay onboarding",
                    description: nil,
                    buttonTitle: appModel.onboardingProgress.wasSkipped && !appModel.onboardingProgress.isComplete
                        ? "Resume"
                        : "Replay"
                ) {
                    if appModel.onboardingProgress.wasSkipped && !appModel.onboardingProgress.isComplete {
                        appModel.resumeOnboarding()
                    } else {
                        appModel.replayOnboarding()
                    }
                }
            }
        }
    }

    private var advancedModelControls: some View {
        VStack(spacing: 0) {
            AdaptiveSettingsRow(title: "Recognition model", controlWidth: 225) {
                CadenceDiscretePicker(
                    title: "Recognition model",
                    selection: Binding(
                        get: { appModel.transcriptionConfiguration.model.recognitionModel },
                        set: { appModel.setWhisperModel($0) }
                    )
                ) {
                    ForEach(WhisperModelOption.allCases.filter { $0 != .mediumEnglish }) { model in
                        Text("\(model.displayName.replacingOccurrences(of: " English", with: "")) · \(model.approximateSize)")
                            .tag(model)
                    }
                }
                .labelsHidden()
                .disabled(appModel.installingSpeechModel != nil)
                .modifier(CadenceMenuActivation(identifier: "settings-recognition-model-menu"))
            }
            .padding(12)
            .help("Dictation and Compose use this model to recognize speech on this Mac.")
        }
    }

    private var fillerWordControls: some View {
        AdaptiveSettingsRow(title: "Filler words", controlWidth: 220) {
            FlowSegmentedControl(
                options: FillerWordPolicy.allCases,
                selection: fillerWordPolicyBinding,
                title: \.displayName
            )
            .accessibilityIdentifier("settings-filler-words-selector")
        }
        .padding(12)
        .help(appModel.transcriptionConfiguration.fillerWordPolicy.description)
    }

    private var largeSpeechPauseControls: some View {
        let config = appModel.transcriptionConfiguration
        return VStack(alignment: .leading, spacing: 5) {
            AdaptiveSettingsRow(title: "During pauses", controlWidth: 178) {
                CadenceDiscretePicker(
                    title: "During pauses",
                    selection: Binding(
                        get: { appModel.transcriptionConfiguration.speechPauseBehavior },
                        set: { appModel.setSpeechPauseBehavior($0) }
                    )
                ) {
                    ForEach(SpeechPauseBehavior.allCases) { behavior in
                        Text(behavior.title).tag(behavior)
                    }
                }
                .labelsHidden()
                .modifier(CadenceMenuActivation(identifier: "settings-transcribe-during-pauses"))
            }
            Text(pauseExplanation(for: config))
                .font(.system(size: 12))
                .foregroundStyle(FlowTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
    }

    private func pauseExplanation(for config: TranscriptionConfiguration) -> String {
        switch config.speechPauseBehavior {
        case .wait:
            return "Dictation and Compose start transcribing when you finish recording."
        case .prepare where !config.trimSilence:
            return "Turn on Trim silence to prepare words during pauses. Until then, both shortcuts wait until you finish."
        case .prepare:
            return "Dictation and Compose work ahead on this Mac during pauses and longer recordings. Words stay hidden until you finish. May use more battery."
        case .preview:
            return config.trimSilence
                ? "Dictation shows a preview, then recent words after 30 seconds. Compose works ahead privately for the first 30 seconds. May use more battery."
                : "Show a dictation preview. Compose waits until you finish because Trim silence is off."
        }
    }

    private var advancedAudioControls: some View {
        VStack(spacing: 0) {
            SettingsToggleRow(
                title: "Trim silence",
                description: nil,
                isOn: trimSilenceBinding
            )
            .help("Remove quiet gaps before and after speech.")
            insetDivider
            SettingsToggleRow(
                title: "Normalize audio",
                description: nil,
                isOn: normalizeAudioBinding
            )
            .help("Level quiet recordings. Base English can also soften steady background noise in Dictation and Compose.")
            insetDivider
            if appModel.transcriptionConfiguration.model == .largeV3 {
                largeSpeechPauseControls
            } else {
                SettingsToggleRow(
                    title: "Transcribe during pauses",
                    description: "Preview dictation during pauses. After 30 seconds, previews show recent speech. Compose works ahead for the first 30 seconds with silence trimming on. May use more battery.",
                    isOn: Binding(
                        get: { appModel.transcriptionConfiguration.livePreviewEnabled },
                        set: { appModel.setLivePreviewEnabled($0) }
                    ),
                    accessibilityIdentifier: "settings-transcribe-during-pauses"
                )
            }
            insetDivider
            WaveformSensitivityRow(value: waveformSensitivityBinding)
            insetDivider
            SettingsToggleRow(
                title: "Keep context",
                description: nil,
                isOn: keepContextBinding
            )
            .help("Use recent words to improve punctuation in longer dictation.")
            insetDivider
            SettingsToggleRow(
                title: "Stop on next key press",
                description: nil,
                isOn: tapStopsOnNextKeyPressBinding
            )
            .help("Stop recording when you start typing.")
            insetDivider
            SettingsToggleRow(
                title: "Activation sound",
                description: nil,
                isOn: dictationActivationSoundBinding
            )
            .help("Play a short sound when dictation starts.")
        }
    }

    #if DEBUG
    private var hudMotionLab: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsLabelRow(
                title: "HUD motion lab",
                description: nil
            )
            .help("Tune the floating pill in real time. Values stay in this local Debug app.")

            HUDMotionSlider(
                title: "Pill response",
                value: hudMotionBinding(\.pillResponse),
                range: 0.18...0.60
            )
            HUDMotionSlider(
                title: "Mic fade out",
                value: hudMotionBinding(\.micFadeOutDuration),
                range: 0.04...0.30
            )
            HUDMotionSlider(
                title: "App icon fade in",
                value: hudMotionBinding(\.appCueFadeInDuration),
                range: 0.04...0.40
            )
            HUDMotionSlider(
                title: "Waveform fade in",
                value: hudMotionBinding(\.waveformFadeInDuration),
                range: 0.06...0.50
            )

            HStack(spacing: 8) {
                Button("Replay transition") {
                    appModel.previewHUDMotionTransition()
                }
                .buttonStyle(CadenceActionButtonStyle(role: .primary))
                .controlSize(.small)

                Button("Reset") {
                    appModel.resetHUDMotionTuning()
                }
                .buttonStyle(CadenceActionButtonStyle(role: .secondary))
                .controlSize(.small)
            }
        }
        .padding(12)
    }

    private func hudMotionBinding(
        _ keyPath: WritableKeyPath<HUDMotionTuning, TimeInterval>
    ) -> Binding<Double> {
        Binding(
            get: { appModel.hudMotionTuning[keyPath: keyPath] },
            set: { value in
                var tuning = appModel.hudMotionTuning
                tuning[keyPath: keyPath] = value
                appModel.setHUDMotionTuning(tuning)
            }
        )
    }
    #endif

    private var vocabularyControls: some View {
        CadenceTextEditorRow(
            title: "Custom words",
            detail: "Edit or remove saved spellings here. Each line holds one spelling and its spoken forms. Keep the app prefix to limit a spelling to that app.",
            text: vocabularyBinding,
            accessibilityIdentifier: "settings-vocabulary-editor"
        )
        .padding(12)
        .help("Add names, companies, and phrases that Cadence should spell correctly.")
    }

    private var calendarControls: some View {
        HStack(alignment: .center, spacing: 12) {
            Image("GoogleG")
                .resizable()
                .renderingMode(.original)
                .scaledToFit()
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)

            SettingsLabelRow(
                title: "Google Calendar",
                description: calendarDescription
            )

            Spacer(minLength: 12)

            if appModel.googleCalendarConnectionState.isConnected {
                VStack(alignment: .trailing, spacing: 8) {
                    Label("Connected", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(FlowTheme.success)
                        .accessibilityIdentifier("settings-google-calendar-status")

                    CadenceActionButton(
                        title: "Sign Out",
                        role: .secondary,
                        accessibilityIdentifier: "settings-google-sign-out-button"
                    ) {
                        appModel.disconnectGoogleCalendar()
                    }
                    .accessibilityLabel("Sign out of Google Calendar")
                    .help("Disconnect Google Calendar")
                }
            } else {
                GoogleSignInButton(
                    isConnecting: appModel.isConnectingGoogleCalendar,
                    isEnabled: appModel.isGoogleCalendarSignInAvailable,
                    accessibilityIdentifier: "settings-google-sign-in-button",
                    action: appModel.connectGoogleCalendar
                )
                if appModel.isConnectingGoogleCalendar {
                    Button("Cancel sign-in") { appModel.cancelGoogleCalendarSignIn() }
                }
            }
        }
        .padding(12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-google-calendar-account")
    }

    private var privacyControls: some View {
        VStack(spacing: 0) {
            SettingsToggleRow(
                title: "Save dictation history",
                description: "Includes ordinary Compose results. When off, Copy Last keeps the latest result in memory for up to two minutes. Existing history, clipboard, provider and memory settings stay unchanged.",
                isOn: Binding(get: { appModel.savesTranscriptHistory },
                              set: { appModel.setSavesTranscriptHistory($0) }),
                accessibilityIdentifier: "settings-save-dictation-history"
            )
            insetDivider

            SettingsToggleRow(
                title: "Share analytics",
                description: "Sends product events, approximate counts and a random installation ID. Turning this off clears the ID on this Mac. Events already received cannot be recalled.",
                isOn: analyticsEnabledBinding,
                accessibilityIdentifier: "settings-share-analytics"
            )
            .help("Share product health signals. Audio, transcripts, custom words, and shortcuts are never included.")

            insetDivider

            HStack {
                SettingsLabelRow(
                    title: "Privacy details",
                    description: nil
                )

                Spacer()

                Button("Open") {
                    if let url = URL(string: "https://github.com/darshshah981/Cadence/blob/main/docs/privacy.md") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(CadenceActionButtonStyle(role: .secondary))
                .controlSize(.small)
            }
            .padding(12)
            .help("Read the full local-data and analytics policy.")
        }
    }

    private var versionFooter: some View {
        Text("Cadence \(appVersion)")
            .font(.system(size: 11))
            .foregroundStyle(FlowTheme.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 4)
    }

    private var appVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return [short, build].compactMap { $0 }.joined(separator: " • ")
    }

    private var shortcutsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let message = appModel.shortcutValidationMessage ?? appModel.hotkeyConflictMessage {
                ShortcutWarningView(message: message)
                    .padding(12)
                insetDivider
            }

            ShortcutSettingRow(
                title: "Press to dictate",
                description: "Hold, or double-press to lock.",
                hint: nil,
                isEnabled: holdEnabledBinding,
                shortcut: holdShortcutBinding,
                onRecordingChange: appModel.setShortcutRecordingActive
            )

            insetDivider

            ShortcutSettingRow(
                title: "Toggle recording",
                description: nil,
                hint: nil,
                isEnabled: tapEnabledBinding,
                shortcut: tapShortcutBinding,
                onRecordingChange: appModel.setShortcutRecordingActive
            )
            .help("Press once to start and again to stop.")

        }
    }

    private var insetDivider: some View {
        Divider()
            .overlay(FlowTheme.border)
            .padding(.leading, 12)
    }

    private var keepContextBinding: Binding<Bool> {
        Binding(
            get: { appModel.transcriptionConfiguration.keepContext },
            set: { appModel.setKeepContext($0) }
        )
    }

    private var trimSilenceBinding: Binding<Bool> {
        Binding(
            get: { appModel.transcriptionConfiguration.trimSilence },
            set: { appModel.setTrimSilence($0) }
        )
    }

    private var normalizeAudioBinding: Binding<Bool> {
        Binding(
            get: { appModel.transcriptionConfiguration.normalizeAudio },
            set: { appModel.setNormalizeAudio($0) }
        )
    }

    private var waveformSensitivityBinding: Binding<Double> {
        Binding(
            get: { appModel.waveformSensitivity },
            set: { appModel.setWaveformSensitivity($0) }
        )
    }

    private var vocabularyBinding: Binding<String> {
        Binding(
            get: { appModel.transcriptionConfiguration.vocabularyText },
            set: { appModel.setVocabularyText($0) }
        )
    }

    private var fillerWordPolicyBinding: Binding<FillerWordPolicy> {
        Binding(
            get: { appModel.transcriptionConfiguration.fillerWordPolicy },
            set: { appModel.setFillerWordPolicy($0) }
        )
    }

    private var holdShortcutBinding: Binding<HotkeyConfiguration> {
        Binding(
            get: { appModel.holdToTalkBinding.shortcut },
            set: { appModel.setShortcut($0, for: .holdToTalk) }
        )
    }

    private var tapShortcutBinding: Binding<HotkeyConfiguration> {
        Binding(
            get: { appModel.tapToStartStopBinding.shortcut },
            set: { appModel.setShortcut($0, for: .tapToStartStop) }
        )
    }

    private var scribeShortcutBinding: Binding<HotkeyConfiguration> {
        Binding(
            get: { appModel.scribeBinding.shortcut },
            set: { appModel.setShortcut($0, for: .scribe) }
        )
    }

    private var tapStopsOnNextKeyPressBinding: Binding<Bool> {
        Binding(
            get: { appModel.transcriptionConfiguration.tapStopsOnNextKeyPress },
            set: { appModel.setTapStopsOnNextKeyPress($0) }
        )
    }

    private var meetingCaptureSourceBinding: Binding<MeetingCaptureSource> {
        Binding(
            get: { appModel.meetingCaptureSource },
            set: { appModel.setMeetingCaptureSource($0) }
        )
    }

    private var dictationActivationSoundBinding: Binding<Bool> {
        Binding(
            get: { appModel.dictationActivationSoundEnabled },
            set: { appModel.setDictationActivationSoundEnabled($0) }
        )
    }

    private var dictationCompletionSoundBinding: Binding<Bool> {
        Binding(
            get: { appModel.dictationCompletionSoundEnabled },
            set: { appModel.setDictationCompletionSoundEnabled($0) }
        )
    }

    private var spokenShortcutsEnabledBinding: Binding<Bool> {
        Binding(
            get: { appModel.spokenShortcutsEnabled },
            set: { appModel.setSpokenShortcutsEnabled($0) }
        )
    }

    private var appAwarePolishingBinding: Binding<Bool> {
        Binding(
            get: { appModel.transcriptionConfiguration.appAwarePolishingEnabled },
            set: { appModel.setAppAwarePolishingEnabled($0) }
        )
    }

    private var pressEnterCommandBinding: Binding<Bool> {
        Binding(
            get: { appModel.transcriptionConfiguration.pressEnterCommandEnabled },
            set: { appModel.setPressEnterCommandEnabled($0) }
        )
    }

    private var pressEnterCommandPhraseBinding: Binding<String> {
        Binding(
            get: { appModel.transcriptionConfiguration.pressEnterCommandPhrase },
            set: { appModel.setPressEnterCommandPhrase($0) }
        )
    }

    private var analyticsEnabledBinding: Binding<Bool> {
        Binding(
            get: { appModel.analyticsEnabled },
            set: { appModel.setAnalyticsEnabled($0) }
        )
    }

    private var showsShortcutDockBinding: Binding<Bool> {
        Binding(
            get: { appModel.showsShortcutDock },
            set: { appModel.setShowsShortcutDock($0) }
        )
    }

    private var calendarDescription: String? {
        if let error = appModel.googleCalendarConnectionState.errorMessage, !error.isEmpty {
            return error
        }
        if appModel.googleCalendarConnectionState.isConnected {
            return appModel.googleCalendarConnectionState.accountEmail ?? "Calendar is connected."
        }
        if !appModel.isGoogleCalendarSignInAvailable {
            return "Calendar sign-in is not configured in this build."
        }
        return nil
    }

    private var holdEnabledBinding: Binding<Bool> {
        Binding(
            get: { appModel.holdToTalkBinding.isEnabled },
            set: { appModel.setHoldToTalkEnabled($0) }
        )
    }

    private var tapEnabledBinding: Binding<Bool> {
        Binding(
            get: { appModel.tapToStartStopBinding.isEnabled },
            set: { appModel.setTapToStartStopEnabled($0) }
        )
    }

    private var scribeEnabledBinding: Binding<Bool> {
        Binding(
            get: { appModel.scribeBinding.isEnabled },
            set: { appModel.setScribeEnabled($0) }
        )
    }

    private var scribeAppAdaptationBinding: Binding<Bool> {
        Binding(
            get: { appModel.scribeAppAdaptationEnabled },
            set: { appModel.setScribeAppAdaptationEnabled($0) }
        )
    }

    private var advancedExpandedBinding: Binding<Bool> {
        Binding(
            get: { appModel.settingsPresentationState.isAdvancedExpanded },
            set: { newValue in
                withAnimation(FlowMotion.enabled(FlowMotion.section, reduceMotion: reduceMotion)) {
                    appModel.setAdvancedSettingsExpanded(newValue)
                }
            }
        )
    }
}

private struct DictionaryScopeEditor: View {
    @ObservedObject var appModel: AppModel
    @State private var expanded = false
    @State private var query = ""
    @State private var editing: VocabularyScopeRule?
    @State private var choosingApp = false
    @State private var destination: String?
    @State private var issue: String?

    private var dictionary: String { appModel.transcriptionConfiguration.vocabularyText }

    private func scope(_ id: String?) -> String {
        guard let id else { return "All apps and Compose" }
        if let app = appModel.installedApplications.first(where: { $0.bundleIdentifier == id }) {
            return "\(app.displayName) (\(id))"
        }
        return id
    }

    var body: some View {
        DisclosureGroup("Where spellings apply", isExpanded: $expanded) {
            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    if let editing {
                        changeDestination(editing)
                    } else {
                        ruleList
                    }
                    if let issue {
                        Text(verbatim: issue).font(.callout).foregroundStyle(FlowTheme.error)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 8)
            }
        }
        .padding(12)
        .onChange(of: expanded) { _, open in
            if !open { cancel(); query = "" }
        }
        .onChange(of: dictionary) { _, _ in
            if editing != nil {
                cancel()
                issue = VocabularyScopeRule.EditError.stale.localizedDescription
            }
        }
        .sheet(isPresented: $choosingApp) {
            InstalledApplicationPickerSheet(
                applications: appModel.installedApplications, configurations: [],
                onRefresh: appModel.refreshInstalledApplications,
                onSelect: { destination = $0.bundleIdentifier; issue = nil; choosingApp = false },
                forDictionary: true
            )
        }
    }

    @ViewBuilder private var ruleList: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rules = VocabularyScopeRule.rules(in: dictionary).filter {
            search.isEmpty || $0.spelling.localizedCaseInsensitiveContains(search)
                || scope($0.entry.applicationID).localizedCaseInsensitiveContains(search)
        }
        TextField("Search spellings, spoken forms or apps", text: $query)
            .textFieldStyle(.roundedBorder).accessibilityLabel("Search saved spellings")
        if rules.isEmpty {
            Text("No matching spellings. You can also review the original lines in Custom words.")
                .font(.caption).foregroundStyle(FlowTheme.textSecondary)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(rules) { rule in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: rule.spelling)
                                Text(verbatim: scope(rule.entry.applicationID))
                                    .font(.caption).foregroundStyle(FlowTheme.textSecondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("Change…") {
                                editing = rule
                                destination = rule.entry.applicationID
                                issue = nil
                            }
                            .accessibilityLabel("Change where \(rule.entry.canonical) applies")
                        }
                    }
                }
            }
            .frame(maxHeight: 220)
        }
    }

    private func changeDestination(_ rule: VocabularyScopeRule) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: rule.spelling).font(.headline)
            Text(verbatim: "Currently applies to \(scope(rule.entry.applicationID)).")
            HStack {
                Button("Choose one app…") { choosingApp = true }
                Button("Use everywhere") { destination = nil; issue = nil }
            }
            if let destination {
                Text(verbatim: "After saving, this rule will apply only to dictation in \(scope(destination)).")
            } else {
                Text("After saving, all apps and Compose can use this spelling. App-specific rules still take priority.")
            }
            HStack {
                Button("Cancel", action: cancel)
                Spacer()
                Button("Save destination") {
                    do {
                        try appModel.moveVocabularyRule(rule, to: destination)
                        cancel()
                        query = ""
                    } catch { issue = error.localizedDescription }
                }
                .disabled(destination == rule.entry.applicationID)
                .accessibilityIdentifier("dictionary-save-destination")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func cancel() {
        choosingApp = false
        editing = nil
        destination = nil
        issue = nil
    }
}

struct DictionarySpellingForm: View {
    @ObservedObject var appModel: AppModel
    var historySpelling: String? = nil
    var historyItem: TranscriptHistoryItem? = nil
    @State private var preview: HistorySpellingPreview?
    @State private var copied = false
    @State private var expanded = false
    @State private var choosingApp = false
    @State private var destination: InstalledApplicationDescriptor?
    @State private var spelling = ""
    @State private var spoken = ""
    @State private var error: String?
    @State private var savedAdditionID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if expanded {
                Text(historySpelling == nil ? "Add a spelling" : "Teach Cadence a spelling").font(.headline)
                if historySpelling != nil {
                    Text("Preview and copy a correction once, or save a spelling for future recordings. History stays unchanged. Deleting a recording won’t remove a saved spelling.")
                        .font(.caption).foregroundStyle(FlowTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                TextField("Write as, e.g. CShell", text: $spelling)
                    .accessibilityLabel("Preferred spelling")
                    .accessibilityIdentifier("dictionary-preferred-spelling")
                TextField(historySpelling == nil ? "What you say, e.g. sea shell (optional)" : "What Cadence wrote", text: $spoken)
                    .accessibilityLabel(historySpelling == nil ? "Spoken form, optional" : "What Cadence wrote")
                    .accessibilityIdentifier("dictionary-spoken-form")
                if let historyItem {
                    if let preview, preview.item == historyItem {
                        if preview.mentions.count > 1 {
                            mentionChoices(preview)
                        }
                        Text("Full transcript to copy").font(.subheadline.bold())
                        Text(verbatim: preview.text).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        if historyItem.deliveryNotice != nil {
                            Text("Check the original delivery status before pasting the full copy.").font(.caption)
                        }
                        Button(copied ? "Copied" : "Copy corrected text") {
                            copied = appModel.copySpellingPreview(preview)
                            error = copied ? nil : "Couldn’t copy. Reopen the recording and try again."
                        }
                        .disabled(preview.selected.isEmpty)
                    } else {
                        Button("Preview correction") {
                            do {
                                preview = try HistorySpellingPreview(item: historyItem, spelling: spelling, spoken: spoken)
                                error = preview == nil ? "No changes to preview. Check the wording and length." : nil
                            } catch { self.error = error.localizedDescription }
                        }
                        .disabled([spelling, spoken].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                    }
                    Divider()
                    Text("For future recordings").font(.subheadline.bold())
                }
                HStack {
                    Button { choosingApp = true } label: {
                        Label(destination?.displayName ?? "Choose one app", systemImage: "app")
                            .lineLimit(1)
                    }
                    .accessibilityIdentifier("dictionary-choose-app")
                    if destination != nil {
                        Button("Use everywhere") { destination = nil }
                    }
                }
                Text(destination.map { "Only for dictation in \($0.displayName) (\($0.bundleIdentifier))." }
                     ?? "Applies to dictation in all apps and to Compose.")
                    .font(.caption)
                    .foregroundStyle(FlowTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let error {
                    Text(verbatim: error).font(.callout).foregroundStyle(FlowTheme.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Cancel") { reset() }
                    Spacer()
                    Button("Save spelling", action: save)
                        .buttonStyle(CadenceActionButtonStyle(role: .primary))
                        .disabled(spelling.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .disabled(historySpelling != nil && spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("dictionary-save-spelling")
                }
            } else {
                Button {
                    savedAdditionID = nil
                    spoken = historySpelling ?? ""
                    expanded = true
                } label: {
                    Label(historySpelling == nil ? "Add a spelling" : "Teach Cadence a spelling", systemImage: "plus")
                }
                .accessibilityIdentifier("dictionary-add-spelling")
                if let addition = appModel.lastVocabularyChange,
                   historyItem == nil || savedAdditionID == addition.id {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        let scope = addition.applicationID.map { "for \($0) only" } ?? "for all apps and Compose"
                        Text(verbatim: "Saved “\(addition.spelling)” \(scope).")
                            .font(.caption).foregroundStyle(FlowTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("Undo") { appModel.undoVocabularyChange(addition.id) }
                            .accessibilityLabel("Undo last dictionary change")
                            .accessibilityIdentifier("dictionary-undo-addition")
                    }
                }
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(12)
        .onChange(of: spelling) { _, _ in clearPreview() }
        .onChange(of: spoken) { _, _ in clearPreview() }
        .onChange(of: historyItem) { _, _ in savedAdditionID = nil; reset() }
        .onChange(of: destination) { _, _ in error = nil }
        .sheet(isPresented: $choosingApp) {
            InstalledApplicationPickerSheet(
                applications: appModel.installedApplications, configurations: [],
                onRefresh: appModel.refreshInstalledApplications,
                onSelect: { destination = $0; choosingApp = false }, forDictionary: true
            )
        }
    }

    private func mentionChoices(_ snapshot: HistorySpellingPreview) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Change \(snapshot.selected.count) of \(snapshot.mentions.count) mentions")
                    .font(.subheadline.bold())
                Spacer()
                Button(snapshot.selected.isEmpty ? "Select all" : "Clear all") {
                    preview?.selectAll(snapshot.selected.isEmpty)
                    copied = false
                    error = nil
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(snapshot.mentions) { mention in
                        Toggle(isOn: Binding(
                            get: { snapshot.selected.contains(mention.id) },
                            set: { included in
                                preview?.setIncluded(included, id: mention.id)
                                copied = false
                                error = nil
                            }
                        )) {
                            Text(verbatim: snapshot.context(for: mention))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .toggleStyle(.cadenceCheckbox)
                        .accessibilityIdentifier("dictionary-mention-\(mention.id)")
                    }
                }
            }
            .frame(maxHeight: 160)
            Text("Your choices apply to this copy only. Saving a spelling changes every matching mention in its scope.")
                .font(.caption).foregroundStyle(FlowTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func save() {
        do {
            let updated = try VocabularyEntry.adding(spelling: spelling, spoken: spoken,
                applicationID: destination?.bundleIdentifier, to: appModel.transcriptionConfiguration.vocabularyText)
            savedAdditionID = appModel.saveVocabularyAddition(updated, applicationID: destination?.bundleIdentifier)
            reset()
        } catch VocabularyEntry.AdditionError.conflict(let name) where historySpelling != nil {
            error = "That wording already maps to “\(name)”. Edit it in Settings → Dictation → Dictionary."
        } catch { self.error = error.localizedDescription }
    }

    private func clearPreview() {
        preview = nil
        copied = false
        error = nil
    }

    private func reset() {
        clearPreview()
        spelling = ""
        spoken = ""
        destination = nil
        error = nil
        expanded = false
    }
}

private extension InstalledApplicationDescriptor {
    var writingDisplayName: String {
        AppWritingSummary.displayName(displayName, bundleIdentifier: bundleIdentifier)
    }
}

struct InstalledApplicationPickerSheet: View {
    let applications: [InstalledApplicationDescriptor]
    let configurations: [ApplicationConfiguration]
    let onRefresh: () -> Void
    let onSelect: (InstalledApplicationDescriptor) -> Void
    var forDictionary = false
    var snapshot: AppWritingSettingsSnapshot? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var visibleApplications: [InstalledApplicationDescriptor] {
        InstalledApplicationPickerProjection.applications(
            from: applications,
            query: query,
            limit: .max
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(forDictionary ? "Choose a dictation app" : "Writing by app")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
                Spacer()
                Button {
                    onRefresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.cadencePlain)
                .accessibilityLabel("Refresh installed apps")
                Button(forDictionary ? "Cancel" : "Done") { dismiss() }
                    .buttonStyle(CadenceActionButtonStyle(role: .secondary))
                    .controlSize(.small)
            }
            .padding(16)

            TextField("Search applications", text: $query)
                .textFieldStyle(.plain)
                .cadenceSettingsFieldChrome()
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .accessibilityIdentifier("settings-application-picker-search")

            Divider().overlay(FlowTheme.border)

            ScrollView {
                LazyVStack(spacing: 0) {
                    if visibleApplications.isEmpty {
                        Text("No matching applications.")
                            .font(.system(size: 12))
                            .foregroundStyle(FlowTheme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                    ForEach(Array(visibleApplications.enumerated()), id: \.element.id) { index, application in
                        if index > 0 {
                            Rectangle()
                                .fill(FlowTheme.border)
                                .frame(height: 1)
                                .padding(.leading, 56)
                        }
                        applicationRow(application)
                    }
                }
            }
        }
        .frame(width: 500, height: 540)
        .background(FlowTheme.background)
        .onAppear(perform: onRefresh)
        .cadenceFocusAppearance()
        .accessibilityIdentifier("settings-installed-application-picker")
    }

    private func applicationRow(
        _ application: InstalledApplicationDescriptor
    ) -> some View {
        let isConfigured: Bool
        if case .configured = ApplicationSettingsConfigurationState.resolve(
            application: application,
            configurations: configurations
        ) {
            isConfigured = true
        } else {
            isConfigured = false
        }

        let summary = snapshot?.summary(for: application)
        return Button {
            onSelect(application)
        } label: {
            HStack(spacing: 12) {
                Image(nsImage: InstalledApplicationPickerIconCache.shared.icon(
                    for: application.bundleURL
                ))
                .resizable()
                .scaledToFit()
                .frame(width: 30, height: 30)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: application.writingDisplayName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(FlowTheme.textPrimary)
                    if forDictionary {
                        Text(application.bundleIdentifier).font(.caption).foregroundStyle(FlowTheme.textSecondary)
                            .lineLimit(1)
                    } else if let summary {
                        AppWritingSummaryLines(summary: summary)
                    }
                }

                Spacer()

                if isConfigured {
                    Text("Edit")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(FlowTheme.textSecondary)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(FlowTheme.textSecondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, forDictionary ? 0 : 10)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.cadencePlain)
        .accessibilityLabel(
            forDictionary ? "Choose \(application.writingDisplayName), \(application.bundleIdentifier)"
                : (isConfigured ? "Edit \(application.writingDisplayName)" : "View \(application.writingDisplayName)")
        )
        .accessibilityValue(summary.map { value in
            "Dictation, \(value.dictation). Compose, \(value.compose)." + (value.shared.map { " Both, \($0)." } ?? "")
        } ?? "")
    }
}

private struct AppWritingSummaryLines: View {
    let summary: AppWritingSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            line("Dictation", summary.dictation)
            line("Compose", summary.compose)
            if let shared = summary.shared { line("Both", shared) }
        }
    }

    private func line(_ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(FlowTheme.textSecondary)
                .frame(width: 56, alignment: .leading)
            Text(verbatim: detail)
                .font(.system(size: 12))
                .foregroundStyle(FlowTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A draft stays local until Save. Changing the example style never discards
/// a handwritten replacement, extra instructions or a saved explicit preset.
struct ApplicationPromptEditorSheet: View {
    typealias Save = (
        ApplicationConfiguration, ScribeEnvironmentFamilyID,
        ScribePresetSelection, ScribeCustomGuidance?, ScribeCustomGuidance?
    ) async throws -> Void

    let configuration: ApplicationConfiguration
    let adaptsCompose: Bool
    let cleanup: Bool
    let onSave: Save

    @Environment(\.dismiss) private var dismiss
    @State private var draft: AppInstructionDraft
    @State private var isEditing = false
    @FocusState private var promptFocused: Bool
    @State private var showsInstructions = false
    @State private var didResetStyle = false
    @State private var saving = false
    @State private var validationMessage: String?

    init(configuration: ApplicationConfiguration, adaptsCompose: Bool, cleanup: Bool, onSave: @escaping Save) {
        self.configuration = configuration
        self.adaptsCompose = adaptsCompose
        self.cleanup = cleanup
        self.onSave = onSave
        _draft = State(initialValue: AppInstructionDraft(configuration))
    }

    private var appName: String {
        AppWritingSummary.displayName(configuration.application.lastKnownDisplayName,
                                      bundleIdentifier: configuration.application.bundleIdentifier)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 11) {
                Image(nsImage: InstalledApplicationPickerIconCache.shared.icon(
                    for: configuration.application.lastKnownBundleURL
                ))
                .resizable().scaledToFit().frame(width: 34, height: 34)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: appName).font(.system(size: 18, weight: .semibold)).lineLimit(2)
                    Text("Compose only").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(FlowTheme.accent)
                }
                Spacer()
                Text(draft.isCustomized ? "Customized instructions" : "Built-in instructions")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .accessibilityIdentifier("settings-style-customization-state")
            }
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("Dictation").fontWeight(.medium)
                Text(AppWritingSummary.dictation(for: configuration.application.bundleIdentifier, cleanup: cleanup))
                Text("· Unchanged here")
            }
            .font(.callout).foregroundStyle(FlowTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings-application-dictation-summary")
            if !adaptsCompose || !configuration.isEnabled {
                Label(adaptsCompose
                    ? "This rule is off. Turn it on in By app to use your changes."
                    : "App rules are paused. Turn on “Adapt Compose to the app” to use your changes.",
                      systemImage: "pause.circle")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    editorContent
                        .padding(.trailing, 6)
                        .padding(.vertical, 3)
                }
                .onChange(of: showsInstructions) { _, expanded in
                    if expanded { scrollToInstructions(proxy) }
                }
                .onChange(of: isEditing) { _, editing in
                    if editing { scrollToInstructions(proxy) }
                }
            }
            .frame(height: showsInstructions ? 365 : (draft.replacesPreset ? 238 : 315))
            if let validationMessage {
                Text(validationMessage).font(.callout).foregroundStyle(FlowTheme.error)
                    .fixedSize(horizontal: false, vertical: true)
            } else if didResetStyle {
                Text("Save to apply the preset. Cancel keeps your saved instructions.")
                    .font(.caption).foregroundStyle(FlowTheme.textSecondary)
            }
            Divider()
            footer
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .cadenceFocusAppearance()
        .padding(18)
        .frame(width: 522)
        .background(FlowTheme.background)
        .foregroundStyle(FlowTheme.textPrimary)
        .tint(FlowTheme.brand)
    }

    private var footer: some View {
        HStack {
            Button("Restore preset") {
                draft.restorePreset()
                didResetStyle = true
                isEditing = false
                showsInstructions = false
                validationMessage = nil
            }
            .buttonStyle(CadenceActionButtonStyle(role: .quiet))
            .controlSize(.small)
            .accessibilityIdentifier("settings-restore-application-prompt")
            Spacer()
            Button("Cancel") { dismiss() }
                .buttonStyle(CadenceActionButtonStyle(role: .secondary))
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("settings-cancel-application-prompt")
            Button(saving ? "Saving…" : "Save") { save() }
                .buttonStyle(CadenceActionButtonStyle(role: .primary))
                .controlSize(.small)
                .keyboardShortcut(.return, modifiers: .command)
                .help("Save Compose rule (⌘Return)")
                .accessibilityIdentifier("settings-save-application-prompt")
        }
    }

    private var editorContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            FlowSegmentedControl(
                options: ScribeEnvironmentFamilyID.allCases,
                selection: $draft.familyID,
                title: \.settingsDisplayName
            )
            .accessibilityLabel("Compose style")
            if draft.replacesPreset {
                Text("Your own instructions replace the preset. Open Full instructions to edit them. Restore preset clears both fields when you save.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            } else {
                example
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Extra instructions for Compose").font(.system(size: 12, weight: .medium))
                TextField(draft.exampleNote, text: $draft.notes, axis: .vertical)
                    .lineLimit(2...5)
                    .textFieldStyle(.plain)
                    .padding(.vertical, 6)
                    .cadenceSettingsFieldChrome()
                    .accessibilityLabel("Extra instructions for Compose in \(appName)")
                    .accessibilityIdentifier("settings-application-notes")
                Text("Your writing provider receives these instructions when Compose uses this rule.")
                    .font(.caption).foregroundStyle(FlowTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup(isExpanded: $showsInstructions) {
                fullInstructions.id("instructions-body")
            } label: {
                Text("Full instructions · Advanced").font(.system(size: 12, weight: .medium))
            }
            .disclosureGroupStyle(CadenceDisclosureGroupStyle(
                accessibilityIdentifier: "settings-customize-instructions"
            ))
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var example: some View {
        let style = WritingStylePresentation.forFamily(draft.familyID)
        return VStack(alignment: .leading, spacing: 8) {
            if case let .explicit(preset) = draft.preset {
                Text(AppWritingSummary.style(for: draft.familyID, presetID: preset.rawValue))
                    .font(.system(size: 12, weight: .semibold))
            }
            Text(style.description).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                exampleLine("You say", style.before)
                exampleLine("Example draft", style.after)
            }
            .padding(10)
            .background(FlowTheme.subtle, in: RoundedRectangle(cornerRadius: 9))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings-application-example")
        }
    }

    private func exampleLine(_ label: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(FlowTheme.textSecondary)
                .frame(width: 80, alignment: .leading)
            Text(verbatim: text).font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var fullInstructions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Editing this text replaces the preset. Extra instructions still apply.")
                    .font(.callout).foregroundStyle(FlowTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(isEditing ? "Preview" : "Edit") {
                    isEditing.toggle()
                }
                .buttonStyle(CadenceActionButtonStyle(role: .secondary))
                .controlSize(.small)
                .accessibilityIdentifier("settings-application-prompt-pencil")
            }
            Group {
                if isEditing {
                    TextEditor(text: $draft.fullText)
                        .font(.system(size: 12))
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .focused($promptFocused)
                        .accessibilityLabel("Full Compose instructions")
                        .accessibilityHint("Command Return saves. Escape cancels.")
                        .accessibilityIdentifier("settings-application-prompt-editor")
                        .task {
                            await Task.yield()
                            guard !Task.isCancelled else { return }
                            promptFocused = true
                        }
                } else {
                    ScrollView {
                        Text(verbatim: draft.fullText)
                            .font(.system(size: 12))
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .textSelection(.enabled)
                            .padding(10)
                    }
                    .accessibilityIdentifier("settings-application-prompt-preview")
                }
            }
            .frame(height: 160)
            .background(FlowTheme.subtle, in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .stroke(isEditing ? FlowTheme.accent.opacity(0.7) : FlowTheme.border, lineWidth: 1)
            }
        }
    }

    private func scrollToInstructions(_ proxy: ScrollViewProxy) {
        Task { @MainActor in
            await Task.yield()
            if showsInstructions { proxy.scrollTo("instructions-body", anchor: .bottom) }
        }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                let fields = try draft.validated()
                try await onSave(configuration, draft.familyID, draft.preset, fields.notes, fields.replacement)
                dismiss()
            } catch ApplicationConfigurationValidationError.guidanceTooLarge {
                validationMessage = "Each field can hold up to 2,000 bytes. Shorten the instructions and try again."
            } catch is ApplicationConfigurationValidationError {
                validationMessage = "Remove unsupported control characters and try again."
            } catch ApplicationConfigurationWriterError.staleSnapshot, ApplicationConfigurationWriterError.missingConfiguration,
                    ApplicationConfigurationWriterError.concurrentMutation {
                validationMessage = "This rule changed elsewhere. Copy your edits before reopening it. Nothing was overwritten."
            } catch {
                validationMessage = "Couldn’t save this Compose rule. Your edits are still here. Try again."
            }
        }
    }
}


private extension ScribeEnvironmentFamilyID {
    var settingsDisplayName: String {
        switch self {
        case .general: "General"
        case .messaging: "Messaging"
        case .coding: "Coding"
        }
    }
}

private extension SettingsCategoryID {
    var title: String {
        switch self {
        case .general: "General"
        case .dictation: "Dictation"
        case .scribe: "Compose"
        case .meetings: "Meetings"
        case .apps, .providers: "Compose"
        case .privacy: "Privacy"
        case .advanced: "Advanced"
        }
    }

    var description: String {
        switch self {
        case .general:
            "Core behavior and the preferences you change most often."
        case .dictation:
            "Control how recording starts and how Cadence writes."
        case .scribe:
            "Configure reviewable, app-aware drafts when Compose is enabled."
        case .meetings:
            "Choose what Cadence captures and how meeting notes are created."
        case .apps, .providers:
            "Configure Compose's provider and app-specific writing behavior."
        case .privacy:
            "See what Cadence can access and where your data lives."
        case .advanced:
            "Technical controls most people should not need to change."
        }
    }

    var icon: CadenceFeatureIcon {
        switch self {
        case .general: .system("gearshape")
        case .dictation: .system(CadenceIconography.dictation)
        case .scribe: .compose
        case .meetings: .system("person.2.wave.2")
        case .apps, .providers: .compose
        case .privacy: .system("lock")
        case .advanced: .system("slider.horizontal.3")
        }
    }
}

/// Compare the real title and control widths inside the card, including
/// disclosure insets. A fixed-width selector must never squeeze its label
/// out of the row or expand the entire settings window past its viewport.
private struct AdaptiveSettingsRow<Control: View>: View {
    let title: String
    let controlWidth: CGFloat
    @ViewBuilder let control: Control

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                label.fixedSize()
                Spacer(minLength: 0)
                control.frame(width: controlWidth)
            }
            VStack(alignment: .leading, spacing: 8) {
                label
                control.frame(maxWidth: .infinity)
            }
        }
    }

    private var label: some View {
        Text(title)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(FlowTheme.textPrimary)
    }
}

private struct SettingsTabLabel: View {
    let category: SettingsCategoryID
    let selected: Bool
    @State private var hovered = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.cadenceAccessibility) private var accessibility

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        VStack(spacing: 4) {
            CadenceFeatureIconView(icon: category.icon, size: 20)
            Text(category.title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
        }
        .foregroundStyle(selected ? FlowTheme.brand : FlowTheme.textSecondary)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(selected ? FlowTheme.brandWash : (hovered ? FlowTheme.subtle : Color.clear), in: shape)
        .overlay {
            if selected && (contrast == .increased || accessibility.increasedContrast || accessibility.differentiateWithoutColor) {
                shape.strokeBorder(FlowTheme.brand, lineWidth: 1.5)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

private struct FlowInfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(FlowTheme.textPrimary)
            Spacer()
            Text(value)
                .font(.system(size: 13))
                .foregroundStyle(FlowTheme.textSecondary)
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
    }
}

private struct SettingsLabelRow: View {
    let title: String
    let description: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(FlowTheme.textPrimary)

            if let description {
                Text(description)
                    .font(.system(size: 12))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct SettingsActionRow: View {
    let title: String
    let description: String?
    let buttonTitle: String
    let action: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            SettingsLabelRow(title: title, description: description)

            Spacer()

            Button(buttonTitle, action: action)
                .buttonStyle(CadenceActionButtonStyle(role: .secondary))
                .controlSize(.small)
        }
        .padding(12)
    }
}

private struct ShortcutWarningView: View {
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(FlowTheme.error)
                .padding(.top, 1)

            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(FlowTheme.error)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FlowTheme.errorSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(FlowTheme.error.opacity(0.55), lineWidth: 1)
        )
    }
}

private struct TriggerModeSegmentedControl: View {
    @Binding var selection: DictationTriggerMode

    var body: some View {
        FlowSegmentedControl(
            options: Array(DictationTriggerMode.allCases),
            selection: $selection,
            title: { $0.displayName.replacingOccurrences(of: " To ", with: " to ") }
        )
    }
}

private struct AppearanceSlidingSelector: View {
    @Binding var selection: AppearancePreference

    var body: some View {
        FlowSegmentedControl(
            options: AppearancePreference.allCases,
            selection: $selection,
            title: \.displayName
        )
        .accessibilityLabel("Theme")
    }
}

private enum FlowSegmentedStatus {
    case working(help: String)
    case attention(help: String)
}

private struct FlowSegmentedControl<Option: Identifiable & Equatable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var selectedStatus: FlowSegmentedStatus? = nil

    @Namespace private var selectionNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options) { option in
                segmentButton(for: option)
            }
        }
        .padding(4)
        .background(FlowTheme.subtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(FlowTheme.border, lineWidth: 1)
        )
        .animation(FlowMotion.enabled(FlowMotion.control, reduceMotion: reduceMotion), value: selection)
    }

    private func segmentButton(for option: Option) -> some View {
        let isSelected = selection == option

        return Button {
            guard selection != option else { return }
            withAnimation(FlowMotion.enabled(FlowMotion.control, reduceMotion: reduceMotion)) {
                selection = option
            }
        } label: {
            HStack(spacing: 6) {
                Text(title(option))
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? FlowTheme.brand : FlowTheme.textSecondary)

                if isSelected, let selectedStatus {
                    statusView(selectedStatus)
                }
            }
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(FlowTheme.elevated)
                            .matchedGeometryEffect(id: "selected-segment", in: selectionNamespace)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(isSelected ? FlowTheme.borderStrong : Color.clear, lineWidth: 1)
                }
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.cadencePlain)
    }

    @ViewBuilder
    private func statusView(_ status: FlowSegmentedStatus) -> some View {
        switch status {
        case .working(let help):
            ProgressView()
                .controlSize(.mini)
                .frame(width: 12, height: 12)
                .help(help)
                .accessibilityLabel(help)
        case .attention(let help):
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(FlowTheme.error)
                .help(help)
                .accessibilityLabel(help)
        }
    }
}

struct SettingsToggleRow: View {
    let title: String
    let description: String?
    @Binding var isOn: Bool
    var accessibilityIdentifier: String? = nil

    var body: some View {
        HStack(alignment: description == nil ? .center : .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(FlowTheme.textPrimary)
                if let description {
                    Text(description)
                        .font(.system(size: 12))
                        .foregroundStyle(FlowTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer()

            toggle
        }
        .padding(12)
    }

    @ViewBuilder
    private var toggle: some View {
        if let accessibilityIdentifier {
            baseToggle
                .accessibilityIdentifier(accessibilityIdentifier)
        } else {
            baseToggle
        }
    }

    private var baseToggle: some View {
        CadenceToggle(title: title, isOn: $isOn)
            .labelsHidden()
            .controlSize(.small)
    }
}

private struct WaveformSensitivityRow: View {
    @Binding var value: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Waveform sensitivity")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(FlowTheme.textPrimary)

                Spacer()

                Text("\(Int((value * 100).rounded()))%")
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(FlowTheme.textSecondary)
                    .accessibilityLabel("Waveform sensitivity value")
                    .accessibilityValue("\(Int((value * 100).rounded()))%")
                    .accessibilityIdentifier("settings-waveform-sensitivity-value")
            }

            CadenceSensitivitySlider(
                title: "Waveform sensitivity",
                value: $value,
                range: 0.1...1.6,
                step: 0.1,
                minimumLabel: "Calm",
                maximumLabel: "Lively",
                accessibilityIdentifier: "settings-waveform-sensitivity-slider",
                showsTitle: false
            )
        }
        .padding(12)
        .help("Control how strongly microphone input animates the HUD bars.")
    }
}

#if DEBUG
extension SettingsView {
    static func reviewTextEdit(_ model: AppModel) -> Self {
        precondition(ScribeLaunchFixtures.offscreenReview)
        var view = Self(appModel: model)
        view._textEditExpanded = State(initialValue: true)
        return view
    }
}

extension ApplicationPromptEditorSheet {
    static func review(_ configuration: ApplicationConfiguration, expanded: Bool) -> Self {
        precondition(ScribeLaunchFixtures.offscreenReview)
        var view = Self(configuration: configuration, adaptsCompose: true, cleanup: true) { _, _, _, _, _ in
            preconditionFailure("Offscreen review cannot save an app rule")
        }
        view._showsInstructions = State(initialValue: expanded)
        return view
    }
}

private struct HUDMotionSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(FlowTheme.textPrimary)
                Spacer()
                Text("\(Int((value * 1_000).rounded())) ms")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(FlowTheme.textSecondary)
            }
            Slider(value: $value, in: range, step: 0.01)
                .controlSize(.small)
        }
    }
}
#endif

private struct PermissionBadge: View {
    let isGranted: Bool

    var body: some View {
        Image(systemName: isGranted ? "checkmark.circle.fill" : "xmark.circle.fill")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(isGranted ? FlowTheme.success : FlowTheme.error)
            .frame(width: 18, height: 18)
            .accessibilityLabel(isGranted ? "Granted" : "Not granted")
    }
}

private struct ShortcutSettingRow: View {
    let title: String
    let description: String?
    let hint: String?
    @Binding var isEnabled: Bool
    @Binding var shortcut: HotkeyConfiguration
    let onRecordingChange: (Bool) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(FlowTheme.textPrimary)

                if let description {
                    Text(description)
                        .font(.system(size: 12))
                        .foregroundStyle(FlowTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let hint {
                    Text(hint)
                        .font(.system(size: 11))
                        .foregroundStyle(FlowTheme.textTertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 10) {
                ShortcutRecorderField(shortcut: $shortcut, onRecordingChange: onRecordingChange)
                    .frame(width: 154, height: 28)

                CadenceToggle(title: "Enable \(title)", isOn: $isEnabled)
                    .labelsHidden()
            }
            .frame(width: 214, alignment: .trailing)
        }
        .padding(12)
    }
}

struct ShortcutRecorderField: NSViewRepresentable {
    @Binding var shortcut: HotkeyConfiguration
    var onRecordingChange: (Bool) -> Void

    func makeNSView(context: Context) -> ShortcutRecorderContainerView {
        let view = ShortcutRecorderContainerView()
        view.shortcut = shortcut
        view.onShortcutChange = { newShortcut in
            shortcut = newShortcut
        }
        view.onRecordingChange = onRecordingChange
        return view
    }

    func updateNSView(_ nsView: ShortcutRecorderContainerView, context: Context) {
        nsView.shortcut = shortcut
        nsView.onShortcutChange = { newShortcut in
            shortcut = newShortcut
        }
        nsView.onRecordingChange = onRecordingChange
    }
}

final class ShortcutRecorderContainerView: NSView {
    var onShortcutChange: ((HotkeyConfiguration) -> Void)?
    var onRecordingChange: ((Bool) -> Void)?

    var shortcut: HotkeyConfiguration = .defaultHoldToTalk {
        didSet {
            guard !isRecording else { return }
            updateButtonTitle()
        }
    }

    private let recorderButton = NSButton(title: "", target: nil, action: nil)
    private var pendingModifierOnlyShortcut = false
    private var bestModifierOnlyShortcut: HotkeyConfiguration?
    private var activeModifierKeyCodes = Set<UInt16>()
    private var isRecording = false {
        didSet {
            guard isRecording != oldValue else { return }
            recorderButton.contentTintColor = isRecording ? .systemOrange : normalTextColor
            updateButtonTitle()
            onRecordingChange?(isRecording)
            if !isRecording {
                pendingModifierOnlyShortcut = false
                bestModifierOnlyShortcut = nil
                activeModifierKeyCodes.removeAll()
            }
            needsLayout = true
        }
    }

    override var acceptsFirstResponder: Bool {
        true
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.borderWidth = 1

        recorderButton.isBordered = false
        recorderButton.font = .monospacedSystemFont(ofSize: 11.5, weight: .medium)
        recorderButton.alignment = .left
        recorderButton.target = self
        recorderButton.action = #selector(beginRecording)
        addSubview(recorderButton)
        updateLayerColors()
        updateButtonTitle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        recorderButton.frame = bounds.insetBy(dx: 10, dy: 6)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window !== newWindow {
            // Switching categories can detach the field without resigning it.
            // Do not leave both global shortcuts paused or save half a chord.
            isRecording = false
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
            if let newWindow {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(cancelEditing), name: NSWindow.didResignKeyNotification, object: newWindow
                )
            }
        }
        super.viewWillMove(toWindow: newWindow)
    }

    @objc private func cancelEditing(_ note: Notification) {
        isRecording = false
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateLayerColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayerColors()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 154, height: 28)
    }

    private var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private var normalTextColor: NSColor {
        NSColor(hex: isDarkAppearance ? 0xEDEAE0 : 0x1B1B19)
    }

    private func updateLayerColors() {
        layer?.backgroundColor = NSColor(hex: isDarkAppearance ? 0x24241F : 0xF5F3EC).cgColor
        layer?.borderColor = NSColor(hex: isDarkAppearance ? 0x545048 : 0xD6D4CB).cgColor
        recorderButton.contentTintColor = isRecording ? .systemOrange : normalTextColor
    }

    @objc
    private func beginRecording() {
        guard !isRecording, let window, window.makeFirstResponder(self) else { return }
        isRecording = true
    }

    override func resignFirstResponder() -> Bool {
        isRecording = false
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            super.keyDown(with: event)
            return
        }

        if event.keyCode == 53 {
            isRecording = false
            return
        }

        if Self.isModifierOnlyKey(event.keyCode) {
            return
        }

        let modifierFlags = event.modifierFlags.intersection([.command, .option, .control, .shift, .function])
        let sidedModifierKeyCodes = HotkeyConfiguration.activeSidedModifierKeyCodes(
            from: activeModifierKeyCodes,
            modifiers: modifierFlags
        )
        let newShortcut = HotkeyConfiguration.from(
            keyCode: event.keyCode,
            modifiers: modifierFlags,
            characters: event.charactersIgnoringModifiers,
            sidedModifierKeyCodes: sidedModifierKeyCodes
        )
        shortcut = newShortcut
        onShortcutChange?(newShortcut)
        pendingModifierOnlyShortcut = false
        isRecording = false
    }

    override func flagsChanged(with event: NSEvent) {
        guard isRecording else {
            super.flagsChanged(with: event)
            return
        }

        let modifierFlags = event.modifierFlags.intersection([.command, .option, .control, .shift, .function])
        activeModifierKeyCodes = HotkeyConfiguration.updatedActiveModifierKeyCodes(activeModifierKeyCodes, with: event)
        let sidedModifierKeyCodes = HotkeyConfiguration.activeSidedModifierKeyCodes(
            from: activeModifierKeyCodes,
            modifiers: modifierFlags
        )
        let preview = HotkeyConfiguration.symbolModifierDisplayName(
            for: sidedModifierKeyCodes,
            fallback: HotkeyConfiguration.carbonModifiers(for: modifierFlags)
        )
        recorderButton.title = preview.isEmpty ? "Press your shortcut keys…" : "\(preview) …"

        if modifierFlags.isEmpty {
            if pendingModifierOnlyShortcut {
                if let bestModifierOnlyShortcut {
                    shortcut = bestModifierOnlyShortcut
                    onShortcutChange?(bestModifierOnlyShortcut)
                }
                isRecording = false
            }
            return
        }

        if Self.isModifierOnlyKey(event.keyCode) {
            let candidate = HotkeyConfiguration.modifierOnly(
                modifiers: modifierFlags,
                sidedModifierKeyCodes: sidedModifierKeyCodes
            )
            if shouldPromoteModifierOnlyShortcut(candidate) {
                bestModifierOnlyShortcut = candidate
            }
            pendingModifierOnlyShortcut = true
        }
    }

    private func updateButtonTitle() {
        recorderButton.title = isRecording ? "Press your shortcut keys…" : shortcut.symbolDisplayName
        layer?.borderColor = (isRecording ? NSColor.systemOrange : NSColor.separatorColor).cgColor
    }

    private func shouldPromoteModifierOnlyShortcut(_ candidate: HotkeyConfiguration) -> Bool {
        guard let currentBest = bestModifierOnlyShortcut else {
            return true
        }
        return candidate.componentCount >= currentBest.componentCount
    }

    private static func isModifierOnlyKey(_ keyCode: UInt16) -> Bool {
        switch keyCode {
        case 54, 55, 56, 57, 58, 59, 60, 61, 62, 63:
            return true
        default:
            return false
        }
    }
}

private struct PersonalShortcutRow: View {
    let shortcut: PersonalShortcut
    let onEnable: (Bool) -> Void
    private var title: String { shortcut.trigger }
    private var detail: String { shortcut.template }
    let isEditing: Bool
    let onEdit: () -> Void
    let onDelete: () -> Void
    @State private var confirmsDeletion = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            CadenceToggle(title: "Enable \(title)", isOn: Binding(get: { shortcut.isEnabled }, set: onEnable))
                .labelsHidden()
                .controlSize(.small)
                .disabled(isEditing)
                .accessibilityLabel("Enable \(title), \(shortcut.applicationLabel)")
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(FlowTheme.textPrimary)
                Text(shortcut.isEnabled ? shortcut.applicationLabel : "Off · \(shortcut.applicationLabel)")
                    .font(.caption)
                    .foregroundStyle(FlowTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .lineLimit(2)
            }
            Spacer()
            Button(action: onEdit) {
                Image(systemName: "pencil")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isEditing ? FlowTheme.accent : FlowTheme.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(
                        isEditing ? FlowTheme.accentSubtle : Color.clear,
                        in: Circle()
                    )
            }
            .buttonStyle(.cadencePlain)
            .help("Edit \(title)")
            .accessibilityLabel("Edit \(title)")

            Button {
                confirmsDeletion = true
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.cadencePlain)
            .help("Delete \(title)")
            .accessibilityLabel("Delete \(title)")
        }
        .padding(12)
        .confirmationDialog("Delete \(title)?", isPresented: $confirmsDeletion, titleVisibility: .visible) {
            Button("Delete", role: .destructive, action: onDelete)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the shortcut from Cadence on this Mac.")
        }
    }
}

private struct PersonalizationItemRow: View {
    let title: String
    let detail: String
    let onEdit: () -> Void
    let onDelete: () -> Void
    @State private var confirmsDeletion = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(FlowTheme.textPrimary)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .lineLimit(2)
            }
            Spacer()
            Menu {
                Button("Edit", action: onEdit)
                Divider()
                Button("Delete", role: .destructive) { confirmsDeletion = true }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel("Actions for \(title)")
        }
        .padding(12)
        .confirmationDialog("Delete \(title)?", isPresented: $confirmsDeletion, titleVisibility: .visible) {
            Button("Delete", role: .destructive, action: onDelete)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes it from Cadence on this Mac.")
        }
    }
}

private struct InlinePersonalShortcutEditor: View {
    @State private var draft: PersonalShortcut
    private let isNew: Bool
    let onCancel: () -> Void
    let onSave: (PersonalShortcut) -> Void

    init(
        shortcut: PersonalShortcut,
        onCancel: @escaping () -> Void,
        onSave: @escaping (PersonalShortcut) -> Void
    ) {
        _draft = State(initialValue: shortcut)
        self.isNew = shortcut.trigger.isEmpty
        self.onCancel = onCancel
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "Add shortcut" : "Edit shortcut")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(FlowTheme.textPrimary)

            Text(draft.applicationLabel)
                .font(.caption)
                .foregroundStyle(FlowTheme.textSecondary)
            ShortcutEditorField(
                label: "When I say",
                placeholder: "For example, support reply",
                text: $draft.trigger
            )

            ShortcutEditorField(
                label: "Cadence inserts",
                placeholder: "Type the replacement text",
                text: $draft.template
            )

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(CadenceActionButtonStyle(role: .quiet))
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    onSave(draft)
                }
                .buttonStyle(CadenceActionButtonStyle(role: .primary))
                .controlSize(.small)
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.isValid)
            }
        }
        .padding(12)
        .background(
            FlowTheme.subtle.opacity(0.72),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(FlowTheme.border, lineWidth: 1)
        )
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }
}

private struct ShortcutEditorField: View {
    let label: String
    let placeholder: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(FlowTheme.textSecondary)

            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .cadenceSettingsFieldChrome()
                .accessibilityLabel(label)
        }
    }
}

private struct WritingStyleProfileEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: WritingStyleProfile
    private let isNew: Bool
    let onSave: (WritingStyleProfile) -> String?
    @State private var warning: String?

    init(profile: WritingStyleProfile, onSave: @escaping (WritingStyleProfile) -> String?) {
        _draft = State(initialValue: profile)
        self.isNew = profile.name.isEmpty
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isNew ? "Add writing profile" : "Edit archived profile")
                .font(.title2.weight(.semibold))
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Form {
                Text(draft.appBundleIdentifier.map { "Only in \($0)" } ?? "All apps")
                TextField("Profile name", text: $draft.name)
                    .textFieldStyle(.plain)
                    .cadenceSettingsFieldChrome()
                Picker("Tone", selection: $draft.tone) {
                    ForEach(WritingTone.allCases) { Text($0.displayName).tag($0) }
                }
                .modifier(CadenceChoiceNavigation(selection: $draft.tone, choices: WritingTone.allCases))
                Picker("Length", selection: $draft.length) {
                    ForEach(WritingLength.allCases) { Text($0.displayName).tag($0) }
                }
                .modifier(CadenceChoiceNavigation(selection: $draft.length, choices: WritingLength.allCases))
                Picker("Punctuation", selection: $draft.punctuation) {
                    ForEach(WritingPunctuation.allCases) { Text($0.displayName).tag($0) }
                }
                .modifier(CadenceChoiceNavigation(selection: $draft.punctuation, choices: WritingPunctuation.allCases))
                Picker("Formatting", selection: $draft.formatting) {
                    ForEach(WritingFormatting.allCases) { Text($0.displayName).tag($0) }
                }
                .modifier(CadenceChoiceNavigation(selection: $draft.formatting, choices: WritingFormatting.allCases))
                CadenceToggle(title: "Preserve code exactly", isOn: $draft.preservesCodeLiterals)
            }
            .controlSize(.small)
            HStack {
                Button("Cancel") { dismiss() }
                    .buttonStyle(CadenceActionButtonStyle(role: .quiet))
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save profile") {
                    warning = onSave(draft)
                    if warning == nil { dismiss() }
                }
                .buttonStyle(CadenceActionButtonStyle(role: .primary))
                .controlSize(.small)
                .keyboardShortcut(.defaultAction)
                .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 480)
    }
}


private struct ComposeTimingReport: View {
    @ObservedObject var buffer: ScribePerformanceSampleBuffer

    var body: some View {
        DisclosureGroup("Compose speed on this Mac") {
            VStack(alignment: .leading, spacing: 10) {
                if buffer.samples.isEmpty {
                    Text("Timings appear after a Compose request ends.")
                } else {
                    let samples = buffer.samples
                    let failed = samples.filter { $0.terminalOutcome == .failed }.count
                    let cancelled = samples.filter { $0.terminalOutcome == .cancelled }.count
                    Text("\(samples.count) requests · \(failed) failed · \(cancelled) cancelled")
                        .monospacedDigit()
                    ForEach(ScribePerformanceInterval.allCases, id: \.self) { interval in
                        LocalTimingRow(label: title(interval), summary: buffer.timing(for: interval))
                    }
                    Text("Each row counts requests that reached both steps, including drafts later discarded. P95 shows the time 95% finished within, starting at 20 samples.")
                    Text("The first buffer can be silent. Meter input starts after speech detection. Drawing measures the first live bars drawn by Cadence, excluding the entrance animation. The display can show them later.")
                    Text("Stop starts the clock when Compose receives the request to finish recording. Review includes all draft types and providers. These times exclude reading and insertion.")
                    Button("Clear timings") { buffer.clear() }
                        .accessibilityIdentifier("scribe-clear-timings")
                }
                Text("Up to 200 recent requests in memory. Timings contain no text or audio and stay out of diagnostic exports.")
                    .foregroundStyle(FlowTheme.textSecondary)
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 8)
        }
        .accessibilityIdentifier("scribe-local-timings")
    }

    private func title(_ interval: ScribePerformanceInterval) -> String {
        switch interval {
        case .startup: "Start to listening"
        case .firstBuffer: "Start to first audio buffer"
        case .firstAudio: "Listening to meter input"
        case .waveform: "Meter input to waveform request"
        case .signalToDrawing: "First signal to drawing live bars"
        case .transcription: "Stop to transcript"
        case .draftPreparation: "Transcript to review"
        case .stopToReview: "Stop to review"
        }
    }

}

private struct DictationTimingReport: View {
    @ObservedObject var buffer: DictationTimingBuffer

    var body: some View {
        DisclosureGroup("Dictation speed on this Mac") {
            VStack(alignment: .leading, spacing: 10) {
                if !buffer.shortcutPress.isEmpty || !buffer.shortcutRelease.isEmpty {
                    LocalTimingRow(label: "Shortcut press to recognition", summary: .summarize(buffer.shortcutPress))
                    LocalTimingRow(label: "Shortcut release to recognition", summary: .summarize(buffer.shortcutRelease))
                    Text("Shortcut timing starts at the macOS event timestamp and includes modifier hold delays. These events can occur without a recording. Quick taps and double taps are excluded.")
                }
                if buffer.samples.isEmpty {
                    Text("Recording timings appear after you stop a dictation.")
                } else {
                    Text(outcomes).monospacedDigit()
                    let fresh = buffer.samples.filter { $0.reusedPreview == false }.compactMap(\.stablePrefixRetained)
                    let reused = buffer.samples.filter { $0.reusedPreview == true }.compactMap(\.stablePrefixRetained)
                    if !fresh.isEmpty {
                        Text("Fresh final recognition kept the stable opening after formatting in \(fresh.filter { $0 }.count) of \(fresh.count) comparisons.")
                    }
                    if !reused.isEmpty {
                        Text("Reused recognition kept the stable opening after formatting in \(reused.filter { $0 }.count) of \(reused.count) comparisons.")
                    }
                    if !fresh.isEmpty || !reused.isEmpty {
                        Text("Only distinct full previews can establish a stable opening. Changes may include intentional edits.")
                    }
                    ForEach(DictationStopTiming.Interval.allCases, id: \.self) { interval in
                        LocalTimingRow(label: title(interval), summary: buffer.timing(for: interval))
                    }
                    Text("Shortcut totals use the macOS event for that recording, including recognition and dispatch. A recording bar request can precede its appearance on screen.")
                    Text("Start begins when Cadence accepts the request. First audio includes quiet input. The first signal starts both the meter and drawing measurements. Drawing ends when Cadence draws the first live bars. The display can show them later.")
                    Text("Stop starts when Cadence receives the stop request. Preparation includes formatting, checking the target and updating history. Each row counts recordings that reached both steps.")
                    Text("Cursor timing requires the expected cursor movement. It cannot confirm the text itself. The short recording row includes 3–10 seconds of audio with the model ready at finalization.")
                    Text("P95 shows the time 95% finished within, starting at 20 samples.")
                }
                if !buffer.samples.isEmpty || !buffer.shortcutPress.isEmpty || !buffer.shortcutRelease.isEmpty {
                    Button("Clear dictation timings") { buffer.clear() }
                        .accessibilityIdentifier("dictation-clear-timings")
                }
                Text("Up to 200 recordings and 200 events per shortcut phase in memory. No words, keys, audio or app names. These timings stay out of diagnostic exports.")
                    .foregroundStyle(FlowTheme.textSecondary)
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 8)
        }
        .accessibilityIdentifier("dictation-local-timings")
    }

    private var outcomes: String {
        let counts = Dictionary(grouping: buffer.samples, by: \.outcome)
        return DictationStopTiming.Outcome.allCases.compactMap { outcome -> String? in
            guard let count = counts[outcome]?.count else { return nil }
            let name: String = switch outcome {
            case .cursorConfirmed: "cursor confirmed"
            case .unverified: "unverified"
            case .clipboard: "clipboard only"
            case .command: "command only"
            case .failed: "failed"
            case .cancelled: "cancelled"
            }
            return "\(count) \(name)"
        }.joined(separator: " · ")
    }

    private func title(_ interval: DictationStopTiming.Interval) -> String {
        switch interval {
        case .shortcutToRecordingRequest: "Start shortcut to recording bar request"
        case .recordingRequest: "Accepted start to recording bar request"
        case .shortcutStopToCursor: "Stop shortcut to cursor confirmation"
        case .captureStarted: "Start to capture running"
        case .firstAudio: "Start to first audio buffer"
        case .signalToMeter: "First signal to meter request"
        case .signalToDrawing: "First signal to drawing live bars"
        case .drain: "Stop to audio queue drained"
        case .recognition: "Final recognition · includes preview reuse"
        case .transcription: "Stop to transcript"
        case .formatting: "Transcript to formatted text · includes vocabulary"
        case .preparation: "Prepare text and target"
        case .posting: "Delivery start to last text event · includes batch checks"
        case .finalCursorWait: "Last text event to cursor progress"
        case .delivery: "Delivery to cursor confirmation"
        case .stopToCursor: "Stop to cursor confirmation"
        case .readyShortStopToCursor: "Stop to cursor · short, model ready"
        }
    }
}

private struct LocalTimingRow: View {
    let label: String
    let summary: ScribePerformanceTimingSummary

    var body: some View {
        let value = description(summary)
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(label).fixedSize()
                Spacer(minLength: 12)
                Text(value).monospacedDigit().fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                Text(value).monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func description(_ summary: ScribePerformanceTimingSummary) -> String {
        guard let median = summary.p50Nanoseconds else { return "No samples" }
        var result = "Median \(duration(median))"
        if summary.sampleCount >= 20, let p95 = summary.p95Nanoseconds {
            result += " · P95 \(duration(p95))"
        }
        return result + " · n = \(summary.sampleCount)"
    }

    private func duration(_ nanoseconds: UInt64) -> String {
        if nanoseconds < 1_000_000 { return "<1 ms" }
        if nanoseconds < 1_000_000_000 { return "\(nanoseconds / 1_000_000) ms" }
        let seconds = Double(nanoseconds) / 1_000_000_000
        return seconds.formatted(.number.precision(.fractionLength(2))) + " s"
    }
}

struct SpeechModelSetupRow: View {
    @ObservedObject var appModel: AppModel
    let model: WhisperModelOption
    var forMeetings = false
    @State private var localModel: WhisperModelOption?
    @State private var checkedModel: WhisperModelOption?

    var body: some View {
        let active = appModel.installingSpeechModel == model
        let local = localModel == model
        let name = (forMeetings ? "Meetings · " : "") + model.displayName
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name).font(.system(size: 13, weight: .medium))
                Spacer()
                if active {
                    ProgressView().controlSize(.small).accessibilityLabel("Preparing \(name)")
                    Button(appModel.stoppingSpeechDownload ? "Stopping…" : "Cancel") {
                        appModel.cancelSpeechDownload(for: model)
                    }
                    .disabled(appModel.stoppingSpeechDownload)
                } else if checkedModel == model {
                    Button(local ? "Download again" : "Download") {
                        appModel.downloadSpeechModel(model)
                    }
                    .accessibilityLabel("Download \(name), \(model.approximateSize)")
                    .disabled(appModel.installingSpeechModel != nil)
                }
            }
            if active {
                Text("Preparing \(name) on this Mac. You can leave this screen.")
            } else if let notice = appModel.speechModelNotice[model] {
                Text(notice)
            } else {
                Text(checkedModel != model ? "Checking local files…" :
                     local ? "Model files found on this Mac." : "Download before recording.")
            }
            Text("WhisperKit downloads model files from Hugging Face (\(model.approximateSize)). Audio stays on this Mac.")
                .foregroundStyle(FlowTheme.textSecondary)
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .task(id: model.rawValue + (active ? "-active" : "-idle")) {
            guard !active else { return }
            let found = await WhisperKitTranscriptionEngine.hasLocalFiles(for: model)
            guard !Task.isCancelled else { return }
            localModel = found ? model : nil
            checkedModel = model
        }
    }
}
