import AppKit
import SwiftUI

extension View {
    /// A direct jump to an action can bypass the text above it.
    @ViewBuilder
    func memoryConfirmationDeadline(_ deadline: Date?) -> some View {
        if let deadline {
            accessibilityValue(Text("Confirm by \(deadline.formatted(date: .omitted, time: .standard))."))
        } else {
            self
        }
    }
}

@MainActor
final class ScribePanelViewModel: ObservableObject {
    @Published var readingSize: ComposeReadingSize = .standard
    @Published private(set) var state = ScribeSessionState.idle
    @Published private(set) var failureMessage: String?
    @Published private(set) var literalTranscript: String?
    @Published var draftLabel: ScribeDraftLabel?
    @Published private(set) var providerStatus = "Private preview"
    @Published private(set) var environmentCue: String?
    @Published private(set) var targetDisplayName = "original app"
    @Published private(set) var exactLiteralSummary: String?
    @Published private(set) var canRetryGeneration = false
    @Published private(set) var fixtureIdentifier: String?
    @Published private(set) var closeRequestRevision = 0
    @Published private(set) var panelWidth = CadenceDesignMetrics.compactActionBreakpoint
    @Published private(set) var isDiscardAlertPresented = false
    @Published private(set) var canRefineReviewedDraft = false
    @Published private(set) var canUndoRefinement = false
    @Published private(set) var refinementUnavailableReason: String?
    @Published private(set) var isRefining = false
    @Published private(set) var lastRefinementInstruction: String?
    @Published private(set) var selectedTextContextStatus: String?
    @Published private(set) var sessionMemoryContextStatus: String?
    @Published private(set) var sessionFactsReviewSource: ScribeSessionFactsReviewSource?
    @Published private(set) var selectedTextReviewSource: ScribeSelectedTextReviewSource?
    @Published private(set) var insertionOutcomeUncertain = false
    @Published var unsentRecovery: ScribeCoordinator.UnsentRecovery?
    @Published var cursorCopyReason: ScribeCursorCopyReason?
    var onCopyUnsent: ((UUID) -> Void)?
    @Published private(set) var isInspectingSource = false
    @Published private(set) var isInspectingFacts = false
    var isInspectingContext: Bool { isInspectingSource || isInspectingFacts }

    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?
    var onRetry: (() -> Void)?
    var onRecordAgainAfterFailure: (() -> Void)?
    var onDismissMemoryNotice: ((UUID) -> Void)?

    func enableProviderRetry(for expected: ScribeSessionState, message: String) {
        guard state == expected else { return }
        failureMessage = message
        canRetryGeneration = true
    }
    var onReRecord: (() -> Void)?
    var onRefine: (() -> Void)?
    var onCloudRefinementDecision: ((UUID, Bool) -> Void)?
    @Published var cloudRefinementPreview: ScribeCloudRefinementPreview?
    @Published var requiresCloudRefinementReview = false
    @Published var revisionNavigation: ScribeDraftRevisionSession.Navigation?
    var onRestoreRevision: ((UUID, UUID) -> Void)?
    var onToggleComparison: ((UUID, ScribeDraftComparison.Source) -> Void)?
    @Published private(set) var comparisonOptions: ScribeDraftComparison.Options?
    @Published private(set) var comparison: ScribeDraftComparison?

    func updateComparison(options: ScribeDraftComparison.Options?, comparison: ScribeDraftComparison?) {
        comparisonOptions = options
        self.comparison = comparison?.versionID == options?.versionID ? comparison : nil
    }

    @Published var refinementRetryID: UUID?
    var onRetryRefinement: ((UUID) -> Void)?
    var onCancelRefinement: (() -> Void)?
    var onUseLiteral: (() -> Void)?
    @Published var literalReviewAttemptID: UUID?
    var onStopDrafting: ((UUID) -> Void)?
    var onInsert: (() -> Void)?
    var onExcludeSelectedTextSource: ((UUID) -> Void)?
    var onInspectSelectedTextSource: ((UUID) -> Bool)?
    var onPreviewSelectedTextSource: ComposeReviewPreviewAction?
    var onRecordWithoutSelectedSource: ((UUID) -> Void)?
    var onRefreshSelectedTextSource: ((UUID) -> Void)?
    var onRegenerateExcludingFacts: ((ScribeSessionFactsReviewSource.Exclusion) -> Void)?
    var onSavePersistentMemory: ((UUID) -> Void)?
    var onConfirmPersistentMemoryForget: ((UUID) -> Void)?
    var onReviewPausedDraft: ((UUID) -> Void)?
    var onDiscardPausedDraft: ((UUID) -> Void)?
    var onInsertUnpolished: (() -> Void)?
    var onCopyPolished: (() -> Void)?
    var onCopyUnpolished: (() -> Void)?
    var onClose: (() -> Void)?

    func requestCloseFromKeyboard() {
        closeRequestRevision &+= 1
    }

    func setPanelWidth(_ width: CGFloat) {
        panelWidth = width
    }

    func setDiscardAlertPresented(_ isPresented: Bool) {
        isDiscardAlertPresented = isPresented
    }

    var refinementHelp: String {
        if let refinementUnavailableReason { return refinementUnavailableReason }
        if requiresCloudRefinementReview {
            return "Say how to change the draft. Review the draft and your instruction before sending them to OpenAI."
        }
        return "Say how to change this draft. Your current draft stays available."
    }

    func updateSelectedTextContextStatus(_ status: String?) {
        selectedTextContextStatus = status
    }

    func updateSessionMemoryContextStatus(_ status: String?) {
        sessionMemoryContextStatus = status
    }

    // Undo can return to the same version. Give each presentation a
    // distinct lifetime so a closing popover cannot release a newer one.
    private(set) var factsPresentationID = UUID()

    func updateSessionFactsReviewSource(_ source: ScribeSessionFactsReviewSource?) {
        guard sessionFactsReviewSource != source else { return }
        factsPresentationID = UUID()
        isInspectingFacts = false
        sessionFactsReviewSource = source
    }

    func setInspectingFacts(_ value: Bool, sourceID: UUID? = nil, presentationID: UUID? = nil) {
        if let presentationID, presentationID != factsPresentationID { return }
        if let sourceID, sessionFactsReviewSource?.id != sourceID { return }
        isInspectingFacts = value && sessionFactsReviewSource != nil
    }

    func updateSelectedTextReviewSource(_ source: ScribeSelectedTextReviewSource?) {
        if selectedTextReviewSource?.id != source?.id { isInspectingSource = false }
        selectedTextReviewSource = source
    }

    func updateInsertionOutcomeUncertain(_ value: Bool) {
        insertionOutcomeUncertain = value
    }

    func setInspectingSource(_ value: Bool, sourceID: UUID? = nil) {
        if let sourceID, selectedTextReviewSource?.id != sourceID { return }
        isInspectingSource = value && selectedTextReviewSource != nil
    }

    func updateRefinement(
        canRefineReviewedDraft: Bool,
        canUndoRefinement: Bool,
        unavailableReason: String?,
        isRefining: Bool,
        lastInstruction: String? = nil
    ) {
        self.canRefineReviewedDraft = canRefineReviewedDraft
        self.canUndoRefinement = canUndoRefinement
        self.refinementUnavailableReason = unavailableReason
        self.isRefining = isRefining
        self.lastRefinementInstruction = lastInstruction
    }

    func apply(
        state: ScribeSessionState,
        failureMessage: String?,
        literalTranscript: String?,
        environmentCue: String?,
        targetDisplayName: String? = nil,
        exactLiterals: [ScribeExactLiteral],
        canRetryGeneration: Bool,
        fixtureIdentifier: String? = nil
    ) {
        self.state = state
        self.failureMessage = failureMessage
        self.literalTranscript = literalTranscript
        self.environmentCue = environmentCue
        let normalizedTarget = targetDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let normalizedTarget, !normalizedTarget.isEmpty {
            self.targetDisplayName = normalizedTarget
        } else {
            self.targetDisplayName = "original app"
        }
        self.exactLiteralSummary = exactLiterals.isEmpty
            ? nil
            : "Exact literals: " + exactLiterals.map { "`\($0.value)`" }.joined(separator: ", ")
        self.canRetryGeneration = canRetryGeneration
        self.fixtureIdentifier = fixtureIdentifier
    }
}

/// A decision about one immutable request. Keep both actions on screen
/// while long drafts and the complete editing instructions scroll.
struct ScribeCloudRefinementReview: View {
    let preview: ScribeCloudRefinementPreview
    let readingPoints: CGFloat
    let decide: (UUID, Bool) -> Void
    @State private var showInstructions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Review for OpenAI")
                    .font(.system(size: 12, weight: .semibold))
                    .fixedSize()
                Spacer(minLength: 0)
                Text(verbatim: preview.modelID)
                    .font(.system(size: 11))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(preview.modelID)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if showInstructions {
                        Text(verbatim: preview.input.systemMessage)
                            .accessibilityIdentifier("scribe-refine-outgoing-instructions")
                        Text(verbatim: "OpenAI · " + preview.modelID + "\nhttps://api.openai.com")
                            .font(.system(size: 11))
                            .foregroundStyle(FlowTheme.textSecondary)
                    } else {
                        Text(verbatim: preview.input.userMessage)
                            .accessibilityIdentifier("scribe-refine-outgoing-text")
                    }
                }
                .font(.system(size: readingPoints))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 5)
            }
            .id(showInstructions)
            .scrollIndicators(.visible)
            .accessibilityLabel(showInstructions ? "Editing instructions" : "Text to send for this revision")
            HStack {
                Button("Keep draft") { decide(preview.id, false) }
                    .help("Cancel this change without sending anything.")
                    .accessibilityIdentifier("scribe-refine-keep-draft")
                Spacer(minLength: 2)
                Button(showInstructions ? "Show text" : "Instructions") { showInstructions.toggle() }
                    .buttonStyle(.cadencePlain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .help(showInstructions ? "Review your draft and requested change." : "Read the exact editing instructions and destination.")
                    .accessibilityIdentifier("scribe-refine-toggle-instructions")
                Spacer(minLength: 2)
                Button("Send to OpenAI") { decide(preview.id, true) }
                    .buttonStyle(.borderedProminent)
                    .tint(FlowTheme.accent)
                    .accessibilityHint("Send this draft, your change and the editing instructions to OpenAI once.")
                    .accessibilityIdentifier("scribe-refine-send-once")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(FlowTheme.textPrimary)
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("scribe-cloud-refinement-review")
    }
}

struct ScribePanelView: View {
    @ObservedObject var model: ScribePanelViewModel
    @Environment(\.dynamicTypeSize) private var textCategory
    private var readingFont: Font { .system(size: model.readingSize.points(for: textCategory, minimum: 13)) }
    @Environment(\.cadenceAccessibility) private var accessibility
    @State private var showsDiscardConfirmation = false

    var body: some View {
        #if DEBUG
        if ScribeLaunchFixtures.current == .controlSemantics {
            CadenceActionControlFixtureView()
        } else if ScribeLaunchFixtures.current == .factsReview {
            ScribeFactsReviewFixture()
        } else {
            panelBody
        }
        #else
        panelBody
        #endif
    }

    private var panelBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let preview = model.cloudRefinementPreview {
                ScribeCloudRefinementReview(
                    preview: preview, readingPoints: model.readingSize.points(for: textCategory, minimum: 13)
                ) { id, send in
                    model.onCloudRefinementDecision?(id, send)
                }
                .id(preview.id)
            } else {
                header
                Divider()
                content
            }
        }
        .buttonStyle(.cadenceBordered)
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cadenceSurface(radius: 14, fill: FlowTheme.background, border: FlowTheme.borderStrong)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(model.fixtureIdentifier ?? "scribe-panel")
        .cadenceAccessibilityPreferences()
        .cadenceFocusAppearance()
        .onChange(of: model.closeRequestRevision) { _, _ in requestClose() }
        .onChange(of: showsDiscardConfirmation) { _, isPresented in
            model.setDiscardAlertPresented(isPresented)
        }
        .alert("Discard this draft?", isPresented: $showsDiscardConfirmation) {
            Button("Discard draft", role: .destructive) {
                model.onCancel?()
            }
            Button("Keep draft", role: .cancel) {}
        } message: {
            Text("The draft is still selectable and can be copied or inserted.")
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 11) {
            CadenceComposeIcon(size: 21)
                .foregroundStyle(FlowTheme.brand)
                .frame(width: 35, height: 35)
                .background(FlowTheme.brandWash, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text("Compose")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(model.providerStatus)
                    .font(.system(size: 12))
                    .foregroundStyle(FlowTheme.textSecondary)
                if showsEnvironmentCue, let environmentCue = model.environmentCue {
                    Text(environmentCue)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(FlowTheme.textSecondary)
                        .accessibilityLabel("Writing environment")
                        .accessibilityValue(environmentCue)
                        .accessibilityIdentifier("scribe-environment-cue")
                }
                if showsEnvironmentCue, let source = model.selectedTextReviewSource {
                    ScribeSelectedTextSourceControl(source: source, identifier: "scribe-selected-text-context",
                        canInspect: { model.onInspectSelectedTextSource?(source.id) ?? false },
                        onExclude: { model.onExcludeSelectedTextSource?($0) },
                        onRecordNewMessage: { model.onRecordWithoutSelectedSource?($0) },
                        onRefresh: { model.onRefreshSelectedTextSource?($0) },
                        onPresentationChange: { model.setInspectingSource($0, sourceID: source.id) },
                        onPreview: model.onPreviewSelectedTextSource)
                } else if showsEnvironmentCue, let status = model.selectedTextContextStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(FlowTheme.textSecondary)
                        .help("This draft used selected text from TextEdit, processed on this Mac.")
                        .accessibilityIdentifier("scribe-selected-text-context")
                }
                if showsEnvironmentCue, let source = model.sessionFactsReviewSource {
                    let presentationID = model.factsPresentationID
                    ScribeSessionFactsControl(
                        source: source, identifier: "scribe-session-memory-context",
                        onRegenerate: { selection in
                            guard model.factsPresentationID == presentationID else { return }
                            model.onRegenerateExcludingFacts?(selection)
                        },
                        onPresentationChange: {
                            model.setInspectingFacts($0, sourceID: source.id, presentationID: presentationID)
                        }
                    )
                    .id(presentationID)
                } else if showsEnvironmentCue, let status = model.sessionMemoryContextStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(FlowTheme.textSecondary)
                        .help("This draft used explicitly saved facts from this TextEdit document on this Mac.")
                        .accessibilityIdentifier("scribe-session-memory-context")
                }
            }
            Spacer()
            CadenceActionButton(title: "Close", role: .secondary, accessibilityIdentifier: "scribe-close") {
                requestClose()
            }
            .accessibilityLabel("Cancel Compose")
            .accessibilityHint(closeAccessibilityHint)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle:
            directDictationStatus
        case .listening:
            listening
        case .transcribing:
            cancellableStatus(
                title: model.isRefining ? "Transcribing refinement…" : "Transcribing request…",
                detail: model.isRefining ? "Your previous draft stays available." : "Your speech stays on this Mac."
            )
        case .generating:
            cancellableStatus(
                title: model.isRefining ? "Refining draft…" : "Drafting…",
                detail: model.isRefining ? "Cancel to return to your previous draft." : "You can cancel generation at any time."
            )
        case .generatingSlow:
            cancellableStatus(
                title: model.isRefining ? "Still refining…" : "Still drafting…",
                detail: model.isRefining ? "Cancel to keep your previous draft." : "The provider is taking longer than usual. You can wait or cancel."
            )
        case let .reviewing(result):
            ScrollView {
                review(result)
            }
        case let .persistentMemoryProposal(proposal):
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(proposal.replacingFact == nil
                         ? "Save this fact for this document?"
                         : "Correct this saved fact?")
                        .font(.headline)
                    if let deadline = proposal.confirmationDeadline {
                        Text("Confirm by \(deadline.formatted(date: .omitted, time: .standard)).")
                            .font(.caption)
                    }
                    Text("Only the exact fact below will be encrypted on this Mac for up to 30 days. It will not be added to Compose history or sent to a writing provider.")
                        .font(.caption)
                        .foregroundStyle(FlowTheme.textSecondary)
                    if let previous = proposal.replacingFact {
                        Text("Replace:")
                            .font(.caption.weight(.semibold))
                        Text(previous)
                            .textSelection(.enabled)
                        Text("With:")
                            .font(.caption.weight(.semibold))
                    }
                    Text(proposal.fact)
                        .textSelection(.enabled)
                    HStack {
                        Button("Discard") { model.onCancel?() }
                            .memoryConfirmationDeadline(proposal.confirmationDeadline)
                            .keyboardShortcut(.cancelAction)
                        Spacer()
                        Button(proposal.replacingFact == nil ? "Save fact" : "Save correction") {
                            model.onSavePersistentMemory?(proposal.proposalID)
                        }
                            .accessibilityIdentifier("scribe-memory-save")
                            .memoryConfirmationDeadline(proposal.confirmationDeadline)
                    }
                }
            }
        case let .persistentMemoryForgetProposal(proposal):
            VStack(alignment: .leading, spacing: 12) {
                Text(proposal.title)
                    .font(.headline)
                if let deadline = proposal.confirmationDeadline {
                    Text("Confirm by \(deadline.formatted(date: .omitted, time: .standard)).")
                        .font(.caption)
                }
                ScrollView {
                    Text(verbatim: proposal.detail)
                        .foregroundStyle(FlowTheme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
                HStack {
                    Button("Keep facts") { model.onCancel?() }
                        .memoryConfirmationDeadline(proposal.confirmationDeadline)
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    CadenceActionButton(
                        forgetting: proposal, accessibilityIdentifier: "scribe-memory-forget-confirm"
                    ) { model.onConfirmPersistentMemoryForget?($0) }
                    .memoryConfirmationDeadline(proposal.confirmationDeadline)
                }
            }
        case let .memoryNotice(notice):
            VStack(alignment: .leading, spacing: 12) {
                statusView(icon: notice.isPausedDraft ? "pause.circle" : "checkmark.circle",
                           title: notice.title, detail: notice.detail)
                HStack {
                    if notice.isPausedDraft {
                        Button("Discard draft") { model.onDiscardPausedDraft?(notice.requestID) }
                            .accessibilityIdentifier("scribe-discard-paused-draft")
                    }
                    if notice.isPausedDraft {
                        Button("Review here") { model.onReviewPausedDraft?(notice.requestID) }
                            .accessibilityIdentifier("scribe-review-paused-draft")
                    }
                    Button(notice.isPausedDraft ? "Keep for recovery" : "Done") {
                        model.onDismissMemoryNotice?(notice.requestID)
                    }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("scribe-memory-done")
                }
            }
        case let .insertionRecovery(result):
            ScrollView {
                insertionRecovery(result)
            }
        case .inserting:
            statusView(icon: "keyboard", title: "Inserting draft…", detail: "Cadence is writing into the original app.")
        case .succeeded:
            successView
        case .cancelled:
            statusView(icon: "xmark.circle", title: "Compose cancelled", detail: "No text was inserted.")
        case .failed:
            failureView
        }
    }

    private var directDictationStatus: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Preparing dictation…")
                .font(.title3.weight(.semibold))
                .foregroundStyle(FlowTheme.textPrimary)
            Text("Cadence transcribes on this Mac. Your writing provider uses the text and your writing preferences to create a draft for review.")
                .font(.body)
                .foregroundStyle(FlowTheme.textSecondary)
        }
    }

    private var listening: some View {
        VStack(alignment: .leading, spacing: 14) {
            statusView(
                icon: "waveform.circle.fill",
                title: model.isRefining ? "Say how to change this draft…" : "Listening…",
                detail: model.isRefining ? "Your previous draft stays available." : "No app text is being read."
            )
            actionGroup
        }
    }

    private func review(_ result: ScribeResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let failureMessage = model.failureMessage {
                statusView(
                    icon: "doc.text",
                    title: "Previous draft kept",
                    detail: failureMessage
                )
                .accessibilityIdentifier("scribe-polish-retry-failure")
                if let retryID = model.refinementRetryID {
                    Button("Retry refinement") { model.onRetryRefinement?(retryID) }
                        .font(.system(size: 12, weight: .semibold))
                        .buttonStyle(.cadencePlain)
                        .foregroundStyle(FlowTheme.accent)
                        .help("Try the same instruction on this draft without recording again")
                        .accessibilityIdentifier("scribe-retry-refinement")
                }
                if let instruction = model.lastRefinementInstruction {
                    Text("Last refinement: \(instruction)")
                        .font(.caption)
                        .foregroundStyle(FlowTheme.textSecondary)
                        .accessibilityIdentifier("scribe-refinement-instruction")
                }
            }
            HStack(spacing: 7) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(FlowTheme.success)
                    .accessibilityHidden(true)
                Text(model.selectedTextReviewSource?.isUnchanged == true ? "No changes made" : "Draft ready")
                    .font(.headline)
                    .foregroundStyle(FlowTheme.textPrimary)
                if let label = model.draftLabel, model.selectedTextReviewSource?.isUnchanged != true {
                    Label(label.title, systemImage: label.symbol)
                        .font(.callout).foregroundStyle(FlowTheme.textSecondary)
                        .accessibilityIdentifier("scribe-draft-label")
                }
            }
            .accessibilityHint("Review the draft before inserting it into the original app.")
            if let exactLiteralSummary = model.exactLiteralSummary {
                Text(exactLiteralSummary)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .accessibilityLabel(exactLiteralSummary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("scribe-exact-literal-summary")
            }

            ScrollView {
                Group {
                    if let options = model.comparisonOptions {
                        ScribeRevisionReview(options: options, comparison: model.comparison,
                                             text: result.text, onToggle: model.onToggleComparison)
                    } else {
                        Text(verbatim: result.text)
                    }
                }
                    .lineSpacing(3)
                    .font(readingFont)
                    .foregroundStyle(FlowTheme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(12)
            }
            .frame(minHeight: 120, maxHeight: 220)
            .cadenceSurface()

            refinementActions
            actionGroup
        }
    }

    private func insertionRecovery(_ result: ScribeResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            statusView(
                icon: "arrow.uturn.backward.circle",
                title: "Check insertion",
                detail: model.failureMessage ?? "Return to the original app and insertion point. Your draft is still here."
            )
            .accessibilityIdentifier("scribe-insertion-recovery-status")
            if let recovery = model.unsentRecovery {
                ScribeCopyUnsentButton(recovery: recovery, onCopy: model.onCopyUnsent)
                    .disabled(model.isInspectingContext)
            }
            ScrollView {
                Text(verbatim: result.text)
                    .lineSpacing(3)
                    .font(readingFont)
                    .foregroundStyle(FlowTheme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(12)
            }
            .frame(minHeight: 100, maxHeight: 200)
            .cadenceSurface()

            refinementActions
            actionGroup
        }
    }

    private var failureView: some View {
        VStack(alignment: .leading, spacing: 12) {
            statusView(
                icon: "info.circle",
                title: "Compose needs attention",
                detail: model.failureMessage ?? "Compose could not finish this request."
            )
            if let recovery = model.unsentRecovery {
                ScribeCopyUnsentButton(recovery: recovery, onCopy: model.onCopyUnsent)
            }
            actionGroup
        }
    }

    private var successView: some View {
        VStack(alignment: .leading, spacing: 12) {
            CadenceStatusRow(
                symbol: "keyboard",
                title: "Insertion attempted in \(model.targetDisplayName)",
                detail: "Cadence sent the draft as keystrokes. Check that it appeared before sending.",
                accessibilityIdentifier: "scribe-insertion-attempt-status"
            )
            actionGroup
        }
    }

    private func statusView(icon: String, title: String, detail: String) -> some View {
        CadenceStatusRow(symbol: icon, title: title, detail: detail)
    }

    private func cancellableStatus(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            CadenceLoadingRow(
                title: title,
                detail: detail,
                accessibilityIdentifier: "scribe-loading-status"
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .cadenceSurface()
            if let attemptID = model.literalReviewAttemptID {
                Button("Use my words") { model.onStopDrafting?(attemptID) }
                    .help("Stop waiting and review the transcript before inserting")
                    .accessibilityIdentifier("scribe-stop-drafting")
            }
            actionGroup
        }
    }

    private var showsEnvironmentCue: Bool {
        ScribeActionPolicy.showsEnvironmentCue(model.state)
    }

    private var refinementActions: some View {
        HStack(spacing: 12) {
            CadenceActionButton(
                title: "Refine",
                role: .quiet,
                accessibilityIdentifier: "scribe-refine"
            ) { model.onRefine?() }
            .disabled(!model.canRefineReviewedDraft)
            .help(model.refinementHelp)
            .accessibilityHint(model.refinementHelp)
            if let navigation = model.revisionNavigation {
                if let previous = navigation.previous {
                    CadenceActionButton(title: "Undo", role: .quiet, accessibilityIdentifier: "scribe-undo-refinement") {
                        model.onRestoreRevision?(navigation.current, previous)
                    }
                    .help("Restore the previous draft")
                }
                if let next = navigation.next {
                    CadenceActionButton(title: "Redo", role: .quiet, accessibilityIdentifier: "scribe-redo-refinement") {
                        model.onRestoreRevision?(navigation.current, next)
                    }
                    .help("Restore the next draft")
                }
            }
        }
    }

    @ViewBuilder
    private var actionGroup: some View {
        if model.isRefining {
            HStack(spacing: 12) {
                CadenceActionButton(
                    title: "Cancel refinement",
                    role: .quiet,
                    accessibilityIdentifier: "scribe-cancel-refinement"
                ) { model.onCancelRefinement?() }
                .help("Keep the previous draft")
                if case .listening = model.state {
                    CadenceActionButton(
                        title: "Stop and refine",
                        role: .primary,
                        keyboardShortcut: .defaultAction,
                        accessibilityIdentifier: "scribe-stop-refinement"
                    ) { model.onStop?() }
                }
            }
        } else {
            if let reason = model.cursorCopyReason {
                Text(reason.message)
                    .font(.caption)
                    .foregroundStyle(FlowTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("scribe-panel-cursor-notice")
            }
            standardActionGroup
        }
    }

    private var standardActionGroup: some View {
        let actions = ScribeActionPolicy.actions(
            for: model.state,
            hasLiteralTranscript: model.literalTranscript?.isEmpty == false,
            canRetryGeneration: model.canRetryGeneration,
            targetDisplayName: model.targetDisplayName
        ).filter { action in
            (!model.insertionOutcomeUncertain && model.cursorCopyReason == nil
             && model.selectedTextReviewSource?.isExcluded != true
             && model.selectedTextReviewSource?.isUnchanged != true)
                || (action.route != .insert && action.route != .insertUnpolished)
        }
        return CadenceActionGroup(
            actions: actions,
            layoutWidth: model.panelWidth,
            perform: perform
        )
        .disabled(model.isInspectingContext)
        // A review can expose seven recovery actions. Keep that ordered
        // control group operable in the compact panel even when surrounding
        // explanatory text honors a larger accessibility category.
        .dynamicTypeSize(...DynamicTypeSize.large)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("scribe-action-group")
        .accessibilityLabel("Draft actions")
        .accessibilityValue(Text("\(actions.filter { $0.canActivate }.count) available"))
    }

    private func perform(_ route: ScribeActionRoute) {
        switch route {
        case .cancel: requestClose()
        case .stop: model.onStop?()
        case .retry:
            if model.canRetryGeneration { model.onRetry?() }
            else { model.onRecordAgainAfterFailure?() }
        case .reRecord: model.onReRecord?()
        case .useLiteral: model.onUseLiteral?()
        case .insert: model.onInsert?()
        case .insertUnpolished: model.onInsertUnpolished?()
        case .copyPolished: model.onCopyPolished?()
        case .copyUnpolished: model.onCopyUnpolished?()
        case .close: model.onClose?()
        }
    }

    private func requestClose() {
        if model.isRefining {
            model.onCancelRefinement?()
            return
        }
        if ScribeActionPolicy.requiresDiscardConfirmation(
            for: model.state,
            hasRecoverableContent: hasRecoverableContent
        ) {
            showsDiscardConfirmation = true
        } else {
            model.onCancel?()
        }
    }

    private var closeAccessibilityHint: String {
        if model.isRefining { return "Cancel refinement and keep the previous draft." }
        return ScribeActionPolicy.requiresDiscardConfirmation(
            for: model.state,
            hasRecoverableContent: hasRecoverableContent
        )
            ? "Ask before discarding this draft."
            : "Cancel this Compose request and close the panel."
    }

    private var hasRecoverableContent: Bool {
        ScribeActionPolicy.hasRecoverableContent(
            in: model.state,
            literalTranscript: model.literalTranscript
        )
    }

}

@MainActor
private final class ScribeNonactivatingPanel: NSPanel {
    var onCancelKey: (() -> Void)?
    var shouldHandleCancelKey: (() -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.keyCode == 53 else {
            return super.performKeyEquivalent(with: event)
        }
        guard shouldHandleCancelKey?() != false else {
            return super.performKeyEquivalent(with: event)
        }
        onCancelKey?()
        return true
    }
}

@MainActor
final class ScribePanelWindowController {
    private enum Metrics {
        static let directReady = NSSize(width: 440, height: 170)
        static let status = NSSize(width: 400, height: 170)
        static let review = NSSize(width: 580, height: 580)
        static let bottomInset: CGFloat = 42
    }

    let viewModel = ScribePanelViewModel()
    private var panel: NSPanel?

    func update(
        state: ScribeSessionState,
        failureMessage: String?,
        literalTranscript: String?,
        environmentCue: String? = nil,
        targetDisplayName: String? = nil,
        exactLiterals: [ScribeExactLiteral] = [],
        canRetryGeneration: Bool = false
    ) {
        viewModel.apply(
            state: state,
            failureMessage: failureMessage,
            literalTranscript: literalTranscript,
            environmentCue: environmentCue,
            targetDisplayName: targetDisplayName,
            exactLiterals: exactLiterals,
            canRetryGeneration: canRetryGeneration
        )
        switch state {
        case .idle:
            show(size: Metrics.directReady)
        case .reviewing, .persistentMemoryProposal, .persistentMemoryForgetProposal, .memoryNotice, .insertionRecovery:
            show(size: Metrics.review)
        default:
            show(size: Metrics.status)
        }
    }

    func close() {
        viewModel.cloudRefinementPreview = nil
        viewModel.revisionNavigation = nil
        viewModel.updateComparison(options: nil, comparison: nil)
        viewModel.updateSelectedTextContextStatus(nil)
        panel?.orderOut(nil)
    }

    #if DEBUG
    func presentFixture(
        state: ScribeSessionState,
        failureMessage: String? = nil,
        literalTranscript: String? = nil,
        environmentCue: String? = nil,
        targetDisplayName: String? = nil,
        exactLiterals: [ScribeExactLiteral] = [],
        canRetryGeneration: Bool = false,
        fixtureIdentifier: String? = nil,
        width: CGFloat? = nil
    ) {
        viewModel.apply(
            state: state,
            failureMessage: failureMessage,
            literalTranscript: literalTranscript,
            environmentCue: environmentCue,
            targetDisplayName: targetDisplayName,
            exactLiterals: exactLiterals,
            canRetryGeneration: canRetryGeneration,
            fixtureIdentifier: fixtureIdentifier
        )
        if case .reviewing = state {
            viewModel.onInsert = { [weak self] in
                guard let self else { return }
                self.viewModel.apply(
                    state: .succeeded(requestID: UUID()),
                    failureMessage: nil,
                    literalTranscript: nil,
                    environmentCue: nil,
                    targetDisplayName: targetDisplayName,
                    exactLiterals: [],
                    canRetryGeneration: false,
                    fixtureIdentifier: "scribe-fixture-return-success"
                )
                self.show(size: NSSize(
                    width: width ?? Metrics.review.width,
                    height: Metrics.status.height
                ))
            }
        }
        let fixtureHeight: CGFloat
        if ScribeLaunchFixtures.usesLargeText {
            // Review now has seven actions. At accessibility text sizes they
            // form a single vertical hierarchy, so preserve enough height for
            // every route to be operable rather than merely present in AX.
            fixtureHeight = 700
        } else if (width ?? Metrics.review.width) < CadenceDesignMetrics.compactActionBreakpoint {
            fixtureHeight = 700
        } else {
            fixtureHeight = 680
        }
        show(size: NSSize(width: width ?? Metrics.review.width, height: fixtureHeight))
    }
    #endif

    private func show(size: NSSize) {
        viewModel.setPanelWidth(size.width)
        let panel = makePanelIfNeeded(size: size)
        panel.setContentSize(size)
        position(panel)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    private func makePanelIfNeeded(size: NSSize) -> NSPanel {
        if let panel { return panel }
        let panel = ScribeNonactivatingPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.onCancelKey = { [weak viewModel] in
            viewModel?.requestCloseFromKeyboard()
        }
        panel.shouldHandleCancelKey = { [weak viewModel] in
            #if DEBUG
            if ScribeLaunchFixtures.current == .controlSemantics || ScribeLaunchFixtures.current == .factsReview {
                return false
            }
            #endif
            return viewModel?.isDiscardAlertPresented != true && viewModel?.isInspectingContext != true
        }

        #if DEBUG
        let rootView = ScribePanelView(model: viewModel)
            .cadenceAccessibilityFixture(ScribeLaunchFixtures.accessibilityOverride)
            .environment(\.dynamicTypeSize, ScribeLaunchFixtures.usesLargeText ? .accessibility2 : .large)
            .cadenceAccessibilityPreferences()
        #else
        let rootView = ScribePanelView(model: viewModel)
            .cadenceAccessibilityPreferences()
        #endif
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = hostingView
        if let contentView = panel.contentView {
            NSLayoutConstraint.activate([
                hostingView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                hostingView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                hostingView.topAnchor.constraint(equalTo: contentView.topAnchor),
                hostingView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
            ])
        }
        self.panel = panel
        return panel
    }

    private func position(_ panel: NSPanel) {
        let frame = WindowPlacement.visibleFrame()
        let origin = NSPoint(
            x: min(max(frame.midX - panel.frame.width / 2, frame.minX), frame.maxX - panel.frame.width),
            y: min(max(frame.minY + Metrics.bottomInset, frame.minY), frame.maxY - panel.frame.height)
        )
        panel.setFrameOrigin(origin)
    }
}

/// Shared by the compact notch and panel. Keep the action inside the scroll
/// content so comparison never displaces Insert or the recovery buttons.
struct ScribeRevisionReview: View {
    let options: ScribeDraftComparison.Options
    let comparison: ScribeDraftComparison?
    let text: String
    let onToggle: ((UUID, ScribeDraftComparison.Source) -> Void)?

    var editableID: UUID? = nil
    var onReview: ((Set<Int>, ScribeDraftComparison) -> Void)? = nil
    var onReviewFigures: ((ScribeDraftComparison, Set<Int>?) -> Void)? = nil

    private var active: ScribeDraftComparison? {
        guard let comparison, comparison.versionID == options.versionID,
              options.allows(comparison.source) else { return nil }
        return comparison
    }

    private func control(_ source: ScribeDraftComparison.Source) -> some View {
        let expanded = active?.source == source
        let transcript = source == .transcript
        let title = transcript ? (expanded ? "Hide transcript" : "Compare with transcript")
                               : (expanded ? "Hide changes" : "Show changes")
        return Button {
            onToggle?(options.versionID, source)
        } label: {
            Label(title, systemImage: expanded ? "chevron.down" : "chevron.right")
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.cadencePlain)
        .help(transcript ? "Compare this draft with the original speech transcript"
                         : "Compare this draft with the previous accepted version")
        .accessibilityIdentifier(transcript ? "scribe-compare-transcript" : "scribe-compare-revisions")
    }

    @ViewBuilder private var controls: some View {
        if options.hasPrevious { control(.previous) }
        if options.hasTranscript { control(.transcript) }
    }

    private func referenceTitle(_ reference: ScribeDraftComparison.Reference) -> String {
        let kind: String
        switch reference.source {
        case .originalGeneration: kind = "First draft"
        case .originalTranscript: kind = "Original words"
        case .manualEdit: kind = "Manual edit"
        case .voiceRefinement: kind = "Voice edit"
        }
        return "Draft \(reference.number) · \(kind)"
    }

    private var olderDrafts: some View {
        DisclosureGroup("Earlier drafts") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(options.olderDrafts) { reference in
                    let source = ScribeDraftComparison.Source.revision(reference.id)
                    let selected = active?.source == source
                    Button {
                        onToggle?(options.versionID, source)
                    } label: {
                        Label(referenceTitle(reference), systemImage: selected ? "checkmark.circle.fill" : "circle")
                    }
                    .buttonStyle(.cadencePlain)
                    .accessibilityHint(selected ? "Hide this comparison" : "Compare with the current draft")
                    .accessibilityIdentifier("scribe-compare-draft-\(reference.number)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
        .font(.caption.weight(.semibold))
        .id(options.versionID)
    }

    private func heading(for source: ScribeDraftComparison.Source) -> String {
        switch source {
        case .transcript: return "Original transcript"
        case .previous: return "Previous draft"
        case .revision(let id):
            return options.olderDrafts.first { $0.id == id }.map(referenceTitle) ?? "Earlier draft"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { controls }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 8) { controls }
            }
            if !options.olderDrafts.isEmpty { olderDrafts }
            if let active {
                if case .revision = active.source {
                    Button("Hide comparison") { onToggle?(options.versionID, active.source) }
                        .buttonStyle(.cadencePlain)
                        .font(.caption.weight(.semibold))
                }
                if active.versionID == editableID, active.canRestoreFigures, let onReviewFigures {
                    Button {
                        onReviewFigures(active, nil)
                    } label: {
                        Label("Review earlier numbers", systemImage: "number")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.cadencePlain)
                    .foregroundStyle(FlowTheme.accent)
                    .help("Preview this draft with the numbers from the compared draft. Other wording stays the same.")
                    .accessibilityHint("Opens a local preview. Save edit to keep the earlier numbers.")
                    .accessibilityIdentifier("scribe-review-earlier-numbers")
                    if active.figureChoices.count > 1 {
                        ScribeFigurePicker(choices: active.figureChoices) { onReviewFigures(active, $0) }
                            .id(active.versionID)
                            .id(active.source)
                    }
                }
                if active.versionID == editableID, !active.changes.isEmpty, let onReview {
                    ScribeChangePicker(comparison: active) { onReview($0, active) }
                        .id(active.versionID)
                        .id(active.source)
                }
                Text("Current draft").font(.caption.bold())
                marked(active.current, removed: false)
                Divider()
                Text(heading(for: active.source)).font(.caption.bold())
                marked(active.previous, removed: true)
                Text(active.highlightsChanges
                     ? "Additions are underlined. Deletions are crossed out. Copy and Insert use the current draft."
                     : "Showing full versions. Copy and Insert use the current draft.")
                    .font(.caption)
                    .foregroundStyle(FlowTheme.textSecondary)
            } else {
                Text(verbatim: text).textSelection(.enabled)
            }
        }
        .foregroundStyle(FlowTheme.textPrimary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func marked(_ runs: [ScribeDraftComparison.Run], removed: Bool) -> some View {
        var value = AttributedString()
        var spoken = ""
        for run in runs {
            var segment = AttributedString(run.text)
            if run.changed {
                if removed { segment.strikethroughStyle = .single }
                else { segment.underlineStyle = .single }
                spoken += removed ? " Removed, " : " Added, "
                spoken += run.text + ". "
            } else {
                spoken += run.text
            }
            value.append(segment)
        }
        return Text(value)
            .textSelection(.enabled)
            .accessibilityLabel(Text(verbatim: spoken))
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ScribeFigurePicker: View {
    let choices: [ScribeFigureRestoration.Choice]
    let review: (Set<Int>) -> Void
    @State private var selected: Set<Int> = []

    var body: some View {
        DisclosureGroup("Choose numbers by sentence") {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(choices) { choice in
                    Toggle(isOn: Binding(get: { selected.contains(choice.id) }, set: { include in
                        if include { selected.insert(choice.id) } else { selected.remove(choice.id) }
                    })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "Current: " + choice.current).foregroundStyle(FlowTheme.textSecondary)
                            Text(verbatim: "Restore: " + choice.earlier)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .toggleStyle(.cadenceCheckbox)
                    .accessibilityIdentifier("scribe-figure-choice-\(choice.id)")
                }
                Button("Review selected numbers") { review(selected) }
                    .buttonStyle(.cadencePlain)
                    .foregroundStyle(FlowTheme.accent)
                    .disabled(selected.isEmpty)
                    .accessibilityHint("Opens an editable preview with the earlier numbers in selected sentences.")
                    .accessibilityIdentifier("scribe-review-selected-numbers")
            }
            .padding(.top, 5)
        }
        .font(.caption)
    }
}
