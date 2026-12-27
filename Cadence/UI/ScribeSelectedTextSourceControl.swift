import AppKit
import SwiftUI

typealias ComposeReviewPreviewAction = @MainActor (UUID, ComposeReviewPreview.Kind) async -> ComposeReviewPreview?

/// Opening the inspector only shows the frozen selection. Additional reads
/// require a separate button press and cannot change the draft or its source.
struct ScribeSelectedTextSourceControl: View {
    let source: ScribeSelectedTextReviewSource
    let identifier: String
    let canInspect: () -> Bool
    let onExclude: (UUID) -> Void
    let onRecordNewMessage: (UUID) -> Void
    let onRefresh: (UUID) -> Void
    let onPresentationChange: (Bool) -> Void
    var onPreview: ComposeReviewPreviewAction? = nil
    @State private var isPresented = false
    @FocusState private var triggerFocused: Bool

    var body: some View {
        Button {
            guard canInspect() else { return }
            onPresentationChange(true)
            isPresented = true
        } label: {
            HStack(spacing: 4) {
                Text(source.status).lineLimit(1)
                Image(systemName: "info.circle")
            }
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(FlowTheme.textSecondary)
        }
        .buttonStyle(.cadencePlain)
        .focused($triggerFocused)
        .help("Inspect the selection used by this draft")
        .accessibilityLabel("Inspect selected-text source")
        .accessibilityValue(source.status)
        .accessibilityHint("Opens the selection used for this draft. Escape returns to the draft.")
        .accessibilityIdentifier(identifier)
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            ScribeSelectedTextSourceInspector(source: source, identifier: identifier,
                onDone: { isPresented = false }, onExclude: onExclude,
                onRecordNewMessage: { id in isPresented = false; onRecordNewMessage(id) },
                onRefresh: { id in isPresented = false; onRefresh(id) }, onPreview: onPreview)
        }
        .onChange(of: isPresented) { _, open in
            onPresentationChange(open)
            if !open { triggerFocused = true }
        }
        .onChange(of: source.id) { _, _ in isPresented = false }
        .onDisappear { onPresentationChange(false) }
    }
}


/// Shared content keeps the native popover and offscreen layout fixtures on the
/// same view. Offscreen rendering does not certify WindowServer focus behavior.
struct ScribeSelectedTextSourceInspector: View {
    let source: ScribeSelectedTextReviewSource
    let identifier: String
    let onDone: () -> Void
    let onExclude: (UUID) -> Void
    let onRecordNewMessage: (UUID) -> Void
    let onRefresh: (UUID) -> Void

    var onPreview: ComposeReviewPreviewAction? = nil
    @State private var showsChecks = false

    private struct Replacement {
        enum Action { case record, refresh }
        let action: Action
        let sourceID: UUID
    }
    @State private var replacement: Replacement?
    @FocusState private var doneFocused: Bool

    var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Source for this draft").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done", action: onDone)
                        .focused($doneFocused)
                        .keyboardShortcut(.cancelAction)
                }
                if showsChecks, !source.isExcluded, let onPreview {
                    ScribeLocalPreviewPane(sourceID: source.id, identifier: identifier, preview: onPreview) {
                        showsChecks = false
                        doneFocused = true
                    }.id(source.id)
                } else {
                    Text(source.isExcluded ? source.exclusionMessage : "This complete selection was processed on this Mac. It is not saved to history.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        Text(verbatim: source.text)
                            .privacySensitive()
                            .font(.body)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier(identifier + "-source")
                    }
                    .frame(maxHeight: 180)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Complete selection")
                            .font(.caption2).foregroundStyle(.secondary)
                        if source.isExcluded {
                            Button("Record new message") { replacement = Replacement(action: .record, sourceID: source.id) }
                                .help("Discard this draft and record the complete replacement message. This recording will not read selected text.")
                                .accessibilityHint("Discards this draft. Selected-text capture is off for the new recording.")
                                .accessibilityIdentifier(identifier + "-record-new-message")
                        } else {
                            Button("Exclude from request") { onExclude(source.id) }
                                .accessibilityIdentifier(identifier + "-exclude")
                        }
                    }
                    if !source.isExcluded {
                        Button("Refresh selection") { replacement = Replacement(action: .refresh, sourceID: source.id) }
                            .help("Discard this draft, read the current selection in the original field, and apply the same spoken edit again.")
                            .accessibilityHint("Discards this draft and creates a new draft from the current selection. Does not record your voice.")
                            .accessibilityIdentifier(identifier + "-refresh")
                    }
                    if !source.isExcluded, onPreview != nil {
                        Button("Check more on this Mac…") { showsChecks = true }
                            .accessibilityHint("Choose what to preview. Opening these options reads nothing.")
                            .accessibilityIdentifier(identifier + "-checks")
                    }
                }
            }
            .padding(16)
            .frame(minWidth: 300, idealWidth: 340, maxWidth: 420)
            .buttonStyle(.cadenceBordered)
            .onAppear { doneFocused = true }
            .onChange(of: source.id) { _, _ in replacement = nil; showsChecks = false }
            .onChange(of: source.isExcluded) { _, _ in replacement = nil; showsChecks = false }
            .alert("Replace this draft?", isPresented: Binding(
                get: { replacement != nil }, set: { if !$0 { replacement = nil } }
            ), presenting: replacement) { choice in
                Button("Keep draft", role: .cancel) { doneFocused = true }
                Button(choice.action == .record ? "Record new message" : "Refresh selection", role: .destructive) {
                    guard choice.sourceID == source.id else { return }
                    switch choice.action {
                    case .record where source.isExcluded: onRecordNewMessage(choice.sourceID)
                    case .refresh where !source.isExcluded: onRefresh(choice.sourceID)
                    default: return
                    }
                }
            } message: { choice in
                Text(choice.action == .record
                     ? "This discards the current draft and starts recording without selected text."
                     : "This discards the current draft and reads the selection in the original field again.")
            }
    }
}

/// This is the only owner of the result. Leaving this pane cancels the
/// current read, and changing categories immediately drops the prior text.
struct ScribeLocalPreviewPane: View {
    let sourceID: UUID
    let identifier: String
    let preview: ComposeReviewPreviewAction
    let onBack: () -> Void

    private struct Request: Equatable {
        let id = UUID()
        let kind: ComposeReviewPreview.Kind
    }
    @State private var request: Request?
    @State private var result: ComposeReviewPreview?
    @State private var unavailable = false
    @FocusState private var backFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button("Back to selection", systemImage: "chevron.left") { clear(); onBack() }
                .focused($backFocused)
                .accessibilityIdentifier(identifier + "-back")
            Text("Each choice checks TextEdit once. Previews stay here for 30 seconds. They aren’t saved or sent to a model.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            choice(.nearby, "Nearby text", "Up to 80 characters on either side")
            choice(.filename, "File name", "Read the document URL to show only the name")
            choice(.code, "Code identifiers", "Find up to 12 names in the selection")
            choice(.application, "Source app", "Verify its name and app identifier")
            if let request {
                HStack {
                    Text(result == nil && !unavailable ? "Checking…" : "Local preview")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Button("Hide", action: clear)
                }
                if let result {
                    ScribeLocalPreviewContent(result: result)
                        .accessibilityIdentifier(identifier + "-preview-" + request.kind.rawValue)
                } else if unavailable {
                    Text("Nothing to show. Check the selection and access in TextEdit.")
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear { backFocused = true }
        .task(id: request) {
            guard let frozen = request else { return }
            let value = await preview(sourceID, frozen.kind)
            guard !Task.isCancelled, request == frozen else { return }
            result = value
            unavailable = value == nil
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            if request == frozen { clear() }
        }
        .onDisappear(perform: clear)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)) { _ in clear() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in clear() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in clear() }
    }

    private func choice(_ kind: ComposeReviewPreview.Kind, _ title: String, _ detail: String) -> some View {
        Button {
            clear()
            request = Request(kind: kind)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text(title + ". " + detail))
        .accessibilityIdentifier(identifier + "-check-" + kind.rawValue)
    }

    private func clear() {
        request = nil
        result = nil
        unavailable = false
    }
}

struct ScribeLocalPreviewContent: View {
    let result: ComposeReviewPreview

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                if result.kind == .nearby {
                    ForEach(result.lines.indices, id: \.self) { index in
                        Text(index == 0 ? "Before selection" : "After selection")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: result.lines[index].isEmpty ? "—" : result.lines[index])
                    }
                } else {
                    Text(verbatim: result.lines.joined(separator: " · "))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .privacySensitive()
        }
        .frame(maxHeight: 96)
    }
}

/// Shows only the frozen fact set that was supplied to the local model for the
/// current draft. It has no save, lookup, or provider side effects.
struct ScribeSessionFactsControl: View {
    let source: ScribeSessionFactsReviewSource
    let identifier: String
    let onRegenerate: (ScribeSessionFactsReviewSource.Exclusion) -> Void
    let onPresentationChange: (Bool) -> Void
    @State private var isPresented = false
    @FocusState private var triggerFocused: Bool

    private var needsReview: Bool { !source.factReviewReasons.isEmpty }
    private var hint: String {
        needsReview
            ? source.status + ". Check the draft for changed wording, subjects or limits."
            : "Inspect the facts supplied for this draft"
    }

    var body: some View {
        Button {
            onPresentationChange(true)
            isPresented = true
        } label: {
            HStack(spacing: 4) {
                Text(needsReview ? "Check facts · This Mac" : source.status).lineLimit(1)
                Image(systemName: needsReview ? "exclamationmark.triangle" : "info.circle")
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(needsReview ? FlowTheme.textPrimary : FlowTheme.textSecondary)
        }
        .buttonStyle(.cadencePlain)
        .focused($triggerFocused)
        .help(hint)
        .accessibilityLabel("Inspect facts supplied for this draft")
        .accessibilityValue(needsReview ? hint : source.status)
        .accessibilityIdentifier(identifier)
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            ScribeSessionFactsInspector(
                source: source, identifier: identifier,
                onDone: { isPresented = false },
                onRegenerate: { selection in
                    isPresented = false
                    onRegenerate(selection)
                }
            )
            .id(source.versionID)
        }
        .onChange(of: isPresented) { _, open in
            onPresentationChange(open)
            if !open { triggerFocused = true }
        }
        .onChange(of: source.id) { _, _ in isPresented = false }
        .onDisappear { onPresentationChange(false) }
    }
}

struct ScribeSessionFactsInspector: View {
    let source: ScribeSessionFactsReviewSource
    let identifier: String
    let onDone: () -> Void
    let onRegenerate: (ScribeSessionFactsReviewSource.Exclusion) -> Void

    private enum Focus: Hashable { case done, keepDrafts, selectedFacts, noFacts }
    @FocusState private var keyboardFocus: Focus?
    @State private var previousAction: Focus = .done
    @State private var restoreAfterKeep = false
    @AccessibilityFocusState private var focusedWarning: Int?
    @State private var lastWarning: Int?
    @State private var excluded: Set<UUID> = []
    @State private var pendingExclusion: ScribeSessionFactsReviewSource.Exclusion?

    private func requestRegeneration(_ ids: Set<UUID>, from action: Focus) {
        let selection = source.exclusion(ids)
        if source.retainedVersionCount > 1 {
            previousAction = action
            pendingExclusion = selection
        } else {
            onRegenerate(selection)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Facts supplied for this draft").font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Done", action: onDone)
                    .focused($keyboardFocus, equals: .done)
                    .keyboardShortcut(.cancelAction)
            }
            Text(source.kind == .saved
                 ? "Cadence used these saved facts from this TextEdit document to draft locally."
                 : "Cadence used facts from this TextEdit document to draft locally. Session facts expire when you quit Cadence.")
                .font(.caption)
                .foregroundStyle(FlowTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(identifier + "-document-scope")
            if source.facts.count > 3 {
                Text("\(source.facts.count) facts included. Scroll to inspect each one.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if source.facts.count == 1,
                      source.facts[0].utf8.count > 500 {
                Text("Scroll to read the full fact.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            ScrollViewReader { proxy in
                VStack(alignment: .leading, spacing: 8) {
                    let warnings = source.factReviewReasons.keys.filter { source.facts.indices.contains($0) }.sorted()
                    if let first = warnings.first {
                        let upcoming = warnings.first(where: { $0 > (lastWarning ?? -1) }) ?? first
                        Button {
                            // The registered key equivalent can outlive this rendering.
                            // Read the current position when the shortcut actually fires.
                            let next = warnings.first(where: { $0 > (lastWarning ?? -1) }) ?? first
                            proxy.scrollTo(next, anchor: .top)
                            lastWarning = next
                            // Move the accessibility cursor after SwiftUI lays
                            // out the newly scrolled row, including an offscreen one.
                            focusedWarning = nil
                            DispatchQueue.main.async {
                                guard lastWarning == next else { return }
                                focusedWarning = next
                            }
                        } label: {
                            Label(warnings.count == 1 ? "Show detail to check" : "Next detail to check (\(warnings.count) total)",
                                  systemImage: "exclamationmark.triangle")
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityValue(lastWarning.map { "Showing fact \($0 + 1) of \(source.facts.count)" } ?? "")
                        .accessibilityHint("Go to fact \(upcoming + 1) of \(source.facts.count)")
                        .accessibilityIdentifier(identifier + "-next-warning")
                        .keyboardShortcut(.defaultAction)
                        .disabled(pendingExclusion != nil)
                        .help("Press Return to review the next flagged fact.")
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(source.facts.enumerated()), id: \.offset) { index, fact in
                                VStack(alignment: .leading, spacing: 4) {
                                    if let detail = source.detail(at: index) {
                                        let scope = detail.kind == .saved ? "Saved" : "Session"
                                        let origin = detail.corrected ? scope + " · Corrected" : scope + " · Original"
                                        let expiry = detail.expiresAt.formatted(date: .abbreviated, time: .shortened)
                                        Text("\(origin) · Expires \(expiry)")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(FlowTheme.textSecondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .accessibilityIdentifier(identifier + "-expiry-\(index)")
                                    }
                                    if let reason = source.factReviewReasons[index] {
                                        let cue: String = switch reason {
                                        case .firmerWording: "The draft may sound more certain. Check the wording."
                                        case .unclearSubject: "A value matches, but it may refer to a different subject. Check what it describes."
                                        case .noClearMatch: "Couldn’t match this tentative detail. It may be omitted or rephrased."
                                        case .unmatchedLimit: "Couldn’t find the same limit in the draft. Check the amount and whether it’s a minimum or maximum."
                                        }
                                        Label(cue, systemImage: "exclamationmark.triangle")
                                            .font(.caption.weight(.medium))
                                            .fixedSize(horizontal: false, vertical: true)
                                            .padding(4)
                                            .background(lastWarning == index ? Color.accentColor.opacity(0.12) : .clear,
                                                        in: RoundedRectangle(cornerRadius: 5))
                                            .accessibilityIdentifier(identifier + "-certainty-\(index)")
                                            .accessibilityLabel("Fact \(index + 1) of \(source.facts.count). \(cue)")
                                            .accessibilityFocused($focusedWarning, equals: index)
                                    }
                                    Text(verbatim: fact)
                                        .privacySensitive()
                                        .font(.body)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .accessibilityIdentifier(identifier + "-fact-\(index)")
                                    if source.allowsRegeneration, source.facts.count > 1 {
                                        let group = source.matchingRecordIDs(at: index)
                                        Toggle(group.count > 1 ? "Leave out identical copies" : "Leave out of next draft",
                                               isOn: Binding(
                                                get: { excluded.contains(source.recordIDs[index]) },
                                                set: { omit in
                                                    pendingExclusion = nil
                                                    if omit { excluded.formUnion(group) }
                                                    else { excluded.subtract(group) }
                                                }
                                               ))
                                            .toggleStyle(.cadenceCheckbox)
                                            .font(.caption)
                                            .accessibilityLabel("Leave out fact \(index + 1) and any identical copies")
                                            .accessibilityIdentifier(identifier + "-exclude-fact-\(index)")
                                    }
                                }
                                .id(index)
                            }
                        }
                    }
                    .frame(maxHeight: 180)
                }
            }
            if source.allowsRegeneration {
                let remaining = source.recordIDs.count - excluded.count
                if let pendingExclusion {
                    let kept = source.recordIDs.count - pendingExclusion.recordIDs.count
                    Text("Regenerating from your original speech discards all \(source.retainedVersionCount) draft versions, including edits. You can’t undo this. Stored facts stay unchanged.")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Keep my drafts") {
                        restoreAfterKeep = true
                        self.pendingExclusion = nil
                    }
                        .focused($keyboardFocus, equals: .keepDrafts)
                        .onAppear { keyboardFocus = .keepDrafts }
                        .accessibilityIdentifier(identifier + "-keep-versions")
                    Button(role: .destructive) {
                        self.pendingExclusion = nil
                        onRegenerate(pendingExclusion)
                    } label: {
                        Text(kept == 0 ? "Discard versions and use no facts"
                             : "Discard versions and use \(kept) \(kept == 1 ? "fact" : "facts")")
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(identifier + "-discard-versions")
                } else {
                    Text("Regenerating replaces this draft using your original speech. Stored facts stay unchanged.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !excluded.isEmpty, remaining > 0 {
                        Button("Regenerate with \(remaining) \(remaining == 1 ? "fact" : "facts")") {
                            requestRegeneration(excluded, from: .selectedFacts)
                        }
                        .focused($keyboardFocus, equals: .selectedFacts)
                        .accessibilityIdentifier(identifier + "-regenerate-selected")
                    }
                    Button("Regenerate without facts") {
                        requestRegeneration(Set(source.recordIDs), from: .noFacts)
                    }
                    .focused($keyboardFocus, equals: .noFacts)
                    .help("Discard this draft and write a new one from the same speech without these facts.")
                    .accessibilityIdentifier(identifier + "-regenerate-without-facts")
                }
            }
        }
        .padding(16)
        .frame(width: 340)
        .buttonStyle(.cadenceBordered)
        .onAppear { keyboardFocus = .done }
        .onChange(of: pendingExclusion != nil) { wasPending, isPending in
            guard wasPending, !isPending, restoreAfterKeep else { return }
            restoreAfterKeep = false
            keyboardFocus = previousAction
        }
    }
}

#if DEBUG
/// Uses the production inspector and its real confirmation and focus handling.
/// No storage, recording or provider is attached to the exclusion callback.
struct ScribeFactsReviewFixture: View {
    @State private var source: ScribeSessionFactsReviewSource = {
        let saved = UUID(), temporary = UUID()
        let versions = [UUID(), UUID()]
        return .init(
            id: UUID(),
            facts: ["The client is Neela and the pilot is tentative.", "The workshop needs a projector."],
            recordIDs: [saved, temporary], kind: .mixed, versionID: versions.last,
            retainedVersionIDs: versions, details: [
                saved: .init(kind: .saved, expiresAt: .now.addingTimeInterval(86_400), corrected: true),
                temporary: .init(kind: .session, expiresAt: .now.addingTimeInterval(900), corrected: false)
            ]
        )
    }()
    @State private var accepted = 0
    @State private var excluded = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Review draft").font(.headline)
            ScribeSessionFactsControl(
                source: source, identifier: "fixture-facts",
                onRegenerate: { selection in
                    guard selection.sourceID == source.id, selection.versionID == source.versionID,
                          selection.retainedVersionIDs == source.retainedVersionIDs,
                          selection.recordIDs.isSubset(of: Set(source.recordIDs)) else { return }
                    accepted += 1
                    excluded = selection.recordIDs.count
                },
                onPresentationChange: { _ in }
            )
            Text("Accepted \(accepted) · Excluded \(excluded)")
                .accessibilityIdentifier("fixture-facts-result")
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FlowTheme.elevated)
    }
}
#endif
