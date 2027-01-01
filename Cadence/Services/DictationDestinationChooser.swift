import Foundation

/// The panel and menu only receive short-lived labels. No recognized words,
/// selected text, window titles or Accessibility objects belong in a view.
struct DictationDestinationPrompt: Equatable, Sendable, Identifiable {
    enum Action: Equatable, Sendable { case original, current, copy, dismiss }
    enum Purpose: Equatable, Sendable { case appSwitch, cursorRecovery }
    let id = UUID()
    let purpose: Purpose
    let originalName: String?
    let canRestoreCursor: Bool
    let currentName: String?
    let guidance: String?

    var originalTitle: String {
        (canRestoreCursor ? "Insert in " : "Return to ") + (originalName ?? "original app")
    }
    var heading: String { purpose == .cursorRecovery ? "Your text is ready" : "Where should this go?" }
    var currentTitle: String? {
        currentName.map { purpose == .cursorRecovery ? "Insert here" : "Insert in " + $0 }
    }
    var currentMenuTitle: String? {
        currentName.map { (purpose == .cursorRecovery ? "Insert at cursor in " : "Insert in ") + $0 }
    }
    var currentDetail: String {
        if purpose == .cursorRecovery, let currentName { return "At the cursor in " + currentName }
        return "Current cursor"
    }
}

@MainActor
struct DictationInsertionTarget {
    let capture: ApplicationTargetCapture
    let fieldIsCurrent: @MainActor () -> Bool
    let selection: DictationSelectionPin?

    var unchanged: Bool { fieldIsCurrent() && selection?.isUnchanged != false }
}

extension DictationTargetCapabilityAssessment {
    /// A role-less control, a password field or a missing field can never
    /// inherit a user-directed insertion. Keep the existing web-editor hint.
    var allowsChosenInsertion: Bool {
        switch self {
        case .editable, .unknown(.webTextCursorHint): return true
        default: return false
        }
    }
}

/// A single, pre-delivery choice. A new question invalidates the preceding
/// panel and open menu. Once any typing begins this service is out of the path.
@MainActor
final class DictationDestinationChooser {
    enum Result {
        case insert(DictationInsertionTarget)
        case copy
        case keep
    }
    typealias Action = DictationDestinationPrompt.Action
    var onChange: ((DictationDestinationPrompt?) -> Void)?
    private(set) var prompt: DictationDestinationPrompt?
    private var displayedProcess: ApplicationProcessIdentity?
    private var continuation: CheckedContinuation<Action?, Never>?
    private var owner: UUID?
    private var deadline: ContinuousClock.Instant?
    private var expiry: Task<Void, Never>?
    private let lifetime: Duration

    init(lifetime: Duration = .seconds(90)) { self.lifetime = lifetime }

    func respond(_ action: Action, to id: UUID) {
        guard let prompt, prompt.id == id,
              action != .original || prompt.originalName != nil,
              action != .current || (prompt.currentName != nil && displayedProcess != nil) else { return }
        resume(current ? action : .dismiss)
    }

    /// Moving on to a third app refreshes the panel without extending its
    /// lifetime. Even a menu still displaying the old label becomes inert.
    func foregroundChanged(to process: ApplicationProcessIdentity?) {
        guard prompt != nil, displayedProcess != process else { return }
        resume(nil)
    }

    private func resume(_ action: Action?) {
        guard let waiting = continuation else { return }
        continuation = nil
        displayedProcess = nil
        prompt = nil
        onChange?(nil)
        waiting.resume(returning: action)
    }

    func cancel() {
        owner = nil
        deadline = nil
        expiry?.cancel()
        expiry = nil
        resume(.dismiss)
    }

    private var current: Bool {
        guard let deadline else { return false }
        return !Task.isCancelled && ContinuousClock.now < deadline
    }

    private func ask(_ question: DictationDestinationPrompt, token: UUID,
                     shown: ApplicationProcessIdentity?) async -> Action? {
        guard owner == token, current, let onChange else { return .dismiss }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                displayedProcess = shown
                prompt = question
                onChange(question)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if self?.owner == token { self?.cancel() }
            }
        }
    }

    func choose(
        original: ApplicationTargetCapture,
        pin: DictationInsertionTarget?,
        authority: any ApplicationTargetAuthorizing,
        capability: any DictationTargetCapabilityServing,
        purpose: DictationDestinationPrompt.Purpose = .appSwitch
    ) async -> Result {
        guard owner == nil, onChange != nil else { return .keep }
        let token = UUID()
        let recovering = purpose == .cursorRecovery
        let end = ContinuousClock.now + (recovering ? min(lifetime, .seconds(30)) : lifetime)
        owner = token
        deadline = end
        expiry = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: end) } catch { return }
            if self?.owner == token { self?.cancel() }
        }
        defer { if owner == token { cancel() } }
        var message: String?
        var mayReturn = !recovering
        let canRestore = !recovering && pin?.selection?.original.length == 0
        while owner == token, current {
            let shown = try? await authority.capture(source: .dictation)
            guard owner == token, current else { return .keep }
            let away = shown?.process != original.process
            let guidance: String?
            if recovering {
                // These words already have the original app's formatting and
                // shortcuts. Never redirect them or activate another app.
                guidance = away
                    ? "Return to " + (original.displayName ?? "the original app") + " to insert, or copy your text."
                    : message ?? "Cadence couldn’t confirm the cursor. Click where you want the text."
            } else if shown == nil {
                guidance = "Click a text field in the app you want to use."
            } else {
                guidance = message ?? (away ? nil : "Place the cursor where you want your words.")
            }
            let question = DictationDestinationPrompt(
                purpose: purpose,
                originalName: away && mayReturn ? original.displayName ?? "original app" : nil,
                canRestoreCursor: canRestore,
                currentName: recovering && away ? nil : shown.map { $0.displayName ?? "current app" },
                guidance: guidance
            )
            guard let action = await ask(question, token: token, shown: shown?.process) else {
                message = nil
                continue
            }
            guard owner == token, current else { return .keep }
            switch action {
            case .dismiss: return .keep
            case .copy: return .copy
            case .original:
                // Only this explicit choice can change the active application.
                // Never force focus to another window, field, or selection.
                guard authority.activate(original) else {
                    mayReturn = false
                    message = "The original app is unavailable. Choose a field or copy your text."
                    continue
                }
                let until = ContinuousClock.now + .milliseconds(650)
                var returned = false
                repeat {
                    guard owner == token, current else { return .keep }
                    if (try? await authority.verify(original)) != nil {
                        returned = true
                        break
                    }
                    do { try await Task.sleep(for: .milliseconds(25)) } catch { return .keep }
                } while ContinuousClock.now < until
                guard owner == token, current else { return .keep }
                guard returned, canRestore, let pin, authority.matchesCurrent(original.process),
                      pin.unchanged, capability.assessFocusedElement(for: original).allowsChosenInsertion,
                      authority.matchesCurrent(original.process) else {
                    message = "Place your cursor in the field you want, then choose Insert."
                    continue
                }
                return .insert(pin)
            case .current:
                // A stale app label cannot authorize a third app. Sample the
                // field only on demand, after the user has placed the cursor.
                guard let shown, let target = try? await authority.capture(source: .dictation),
                      owner == token, current, shown.process == target.process,
                      !recovering || target.process == original.process,
                      authority.matchesCurrent(target.process) else {
                    message = "The active app changed. Confirm the destination."
                    continue
                }
                guard case let .pinned(check, read) = capability.inspectField(for: target),
                      capability.assessFocusedElement(for: target).allowsChosenInsertion else {
                    message = "Click an editable text field or copy your text."
                    continue
                }
                let selection: DictationSelectionPin?
                do { selection = try DictationSelectionPin.capture(read) }
                catch {
                    message = "Place a single cursor in the field and try again."
                    continue
                }
                if recovering && selection == nil {
                    message = "The app still isn’t sharing a cursor. Click in a text field or copy your text."
                    continue
                }
                let selected = DictationInsertionTarget(capture: target, fieldIsCurrent: check, selection: selection)
                guard (selected.selection?.original.length ?? 0) == 0 else {
                    message = "Place the cursor without selecting text to avoid replacing it."
                    continue
                }
                guard owner == token, current, selected.unchanged, authority.matchesCurrent(target.process) else {
                    message = "The field changed. Place the cursor and try again."
                    continue
                }
                return .insert(selected)
            }
        }
        return .keep
    }
}
