import SwiftUI
import OSLog

private let composeGlobalDefaultsViewLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Cadence", category: "ComposeGlobalDefaultsView")

struct ComposeGlobalWritingDefaultsView: View {
    @ObservedObject var appModel: AppModel
    @State private var draft = ComposeGlobalWritingDefaults()
    @State private var loaded = ComposeGlobalWritingDefaults()
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Use these defaults for Compose", isOn: $draft.isEnabled)
                .toggleStyle(.cadenceCheckbox)
                .disabled(appModel.scribeGlobalWritingDefaultsUnavailable)
                .accessibilityIdentifier("compose-global-defaults-enabled")
            Picker("Tone", selection: $draft.tone) {
                ForEach(ComposeGlobalWritingDefaults.Tone.allCases, id: \.self) { tone in
                    Text(tone.title).tag(tone)
                }
            }
            .modifier(CadenceChoiceNavigation(selection: $draft.tone, choices: ComposeGlobalWritingDefaults.Tone.allCases))
            .disabled(!draft.isEnabled || appModel.scribeGlobalWritingDefaultsUnavailable)
            .accessibilityIdentifier("compose-global-defaults-tone")
            Toggle("Prefer concise drafts", isOn: $draft.preferConcise)
                .toggleStyle(.cadenceCheckbox)
                .disabled(!draft.isEnabled || appModel.scribeGlobalWritingDefaultsUnavailable).accessibilityIdentifier("compose-global-defaults-concise")
            Text("Use this tone and length when an app has no active Compose rule. Your spoken directions take priority for that draft. Dictation stays the same.")
                .font(.caption).foregroundStyle(FlowTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if appModel.scribeGlobalWritingDefaultsUnavailable {
                Text("Saved defaults could not be read. They have been preserved and are not applied.")
                    .font(.caption).accessibilityIdentifier("compose-global-defaults-unavailable")
                Button("Remove unreadable defaults") { perform { try appModel.removeUnreadableScribeGlobalWritingDefaults() } }
                    .accessibilityIdentifier("compose-global-defaults-remove-unreadable")
            }
            if let message { Text(message).font(.caption).accessibilityIdentifier("compose-global-defaults-notice") }
            HStack {
                Button("Reset") { perform { try appModel.resetScribeGlobalWritingDefaults(replacing: loaded) } }
                    .disabled(loaded == .init()).accessibilityIdentifier("compose-global-defaults-reset")
                Spacer()
                Button("Cancel") { draft = loaded; message = nil }
                    .disabled(draft == loaded).accessibilityIdentifier("compose-global-defaults-cancel")
                Button("Save") { perform { try appModel.saveScribeGlobalWritingDefaults(draft, replacing: loaded) } }
                    .disabled(draft == loaded).accessibilityIdentifier("compose-global-defaults-save")
            }.disabled(appModel.scribeGlobalWritingDefaultsUnavailable)
        }
        .padding(12)
        .onAppear {
            appModel.reloadScribeGlobalWritingDefaults()
            loaded = appModel.scribeGlobalWritingDefaults; draft = loaded
        }
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            loaded = appModel.scribeGlobalWritingDefaults; draft = loaded
            message = "Saved for new recordings."
        } catch {
            message = "Defaults changed or could not be saved. Reopen this section before trying again."
        }
    }
}

struct ComposeProjectStylesView: View {
    @ObservedObject var appModel: AppModel
    @State private var loaded: [ComposeProjectStyle] = []
    @State private var draft = ComposeProjectStyle()
    @State private var removal: ComposeProjectStyle?
    @State private var message: String?

    private var proposed: [ComposeProjectStyle] {
        var styles = loaded
        if let index = styles.firstIndex(where: { $0.id == draft.id }) {
            styles[index] = draft
        } else {
            styles.append(draft)
        }
        return styles
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("A project style is a reusable choice of tone and length, like “Client update”. Cadence doesn’t connect it to a folder or workspace.")
                .font(.caption).foregroundStyle(FlowTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Label("Choose “Compose with project style” in the menu bar for one recording. After that, your usual settings return.", systemImage: "menubar.rectangle")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("compose-project-style-scope")
            Text("This skips app rules, defaults, selected text and memory. Spoken directions, your writing provider and History settings still apply.")
                .font(.caption).foregroundStyle(FlowTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if appModel.projectStylesUnavailable {
                Text("Saved styles could not be read. They have been left untouched.")
                Button("Reload styles") { reload() }
            } else {
                ForEach(loaded) { style in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(verbatim: style.name)
                            Text(style.summary).font(.caption).foregroundStyle(FlowTheme.textSecondary)
                        }
                        Spacer()
                        Button("Edit") { draft = style; message = nil }
                            .accessibilityLabel("Edit \(style.name)")
                            .disabled(hasChanges)
                        Button("Remove", role: .destructive) { removal = style }
                            .accessibilityLabel("Remove \(style.name)")
                            .disabled(hasChanges)
                    }
                }
                Divider()
                TextField("Style name, such as Client update", text: $draft.name)
                Picker("Tone", selection: $draft.tone) {
                    ForEach(ComposeGlobalWritingDefaults.Tone.allCases, id: \.self) { tone in
                        Text(tone == .automatic ? "No preferred tone" : tone.title).tag(tone)
                    }
                }
                .modifier(CadenceChoiceNavigation(selection: $draft.tone, choices: ComposeGlobalWritingDefaults.Tone.allCases))
                Toggle("Prefer concise drafts", isOn: $draft.preferConcise)
                    .toggleStyle(.cadenceCheckbox)
                Text("Use a unique name of up to 40 characters and choose a tone or concise drafts. Up to 16 styles. Names are visible in the menu and stay out of writing requests.")
                    .font(.caption).foregroundStyle(FlowTheme.textSecondary)
                HStack {
                    Button("Cancel") { draft = .init(); message = nil }
                    Spacer()
                    Button("Save style") { save(proposed) }
                        .disabled(!hasChanges || !ComposeProjectStyleStore.accepts(proposed))
                }
            }
            if let message { Text(message).font(.caption) }
        }
        .padding(12)
        .onAppear { reload() }
        .alert("Remove project style?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { style in
            Button("Remove", role: .destructive) { save(loaded.filter { $0.id != style.id }) }
            Button("Cancel", role: .cancel) {}
        } message: { style in
            Text("Remove “\(style.name)” from the menu? Existing drafts will stay unchanged.")
        }
    }

    private var hasChanges: Bool {
        if let original = loaded.first(where: { $0.id == draft.id }) { return original != draft }
        return !draft.name.isEmpty || draft.tone != .automatic || draft.preferConcise
    }

    private func reload() {
        appModel.reloadProjectStyles()
        loaded = appModel.projectStyles
        draft = .init()
        message = nil
    }

    private func save(_ styles: [ComposeProjectStyle]) {
        do {
            try appModel.saveProjectStyles(styles, replacing: loaded)
            loaded = styles
            draft = .init()
            message = "Project styles updated."
        } catch {
            message = "Styles changed or could not be saved. Reopen this section to load the latest choices."
        }
    }
}
