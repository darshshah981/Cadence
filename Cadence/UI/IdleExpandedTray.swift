import SwiftUI

struct IdleExpandedTray: View {
    @ObservedObject var model: HUDViewModel

    var body: some View {
        HStack(spacing: 6) {
            if let target = model.copyTarget, target.requiresReview {
                recoveryMenu(target)
            } else {
                copyButton(model.copyTarget)
            }
            dictionaryButton
            DividerView()
            visibilityMenu
            DividerView()
            contractButton
        }
        .padding(.horizontal, 10)
        .frame(height: HUDMetrics.pillHeight)
        .background {
            ZStack {
                trayBackground
                Button(action: model.handleTrayBackgroundTap) {
                    Color.clear
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityHidden(true)
            }
        }
        .overlay(trayStroke.allowsHitTesting(false))
        .frame(height: HUDMetrics.panelHeight)
    }

    private func recoveryMenu(_ target: HUDViewModel.CopyTarget) -> some View {
        let warning: String = switch target.notice {
        case .interrupted: "Recording stopped early. Check for missing words before pasting."
        case .returnSkipped: "Return skipped. Check the original field before pasting."
        case .eventsPosted: "Keys sent. If the words are already there, no paste is needed."
        default: "Typing may be incomplete. Check the editor before pasting."
        }
        return Menu {
            Text(warning)
            if target.hasUnsentText {
                Button("Copy unsent text") { model.requestCopy(.unsent, from: target) }
            }
            Button(target.notice == .interrupted ? "Copy partial transcript" : "Copy full transcript") {
                model.requestCopy(.full, from: target)
            }
        } label: {
            Image(systemName: model.copyFeedback == .failed ? "xmark.circle" :
                    (model.showCopyConfirmation ? "checkmark" : "doc.text.magnifyingglass"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(model.copyFeedback == .failed ? FlowTheme.error :
                    (model.showCopyConfirmation ? FlowTheme.success : FlowTheme.accent))
                .frame(width: 28, height: 28)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 28, height: 28)
        .help(model.copyFeedback?.rawValue ?? warning)
        .accessibilityLabel(target.notice == .interrupted ? "Recover interrupted dictation" : "Review dictation delivery")
        .accessibilityValue(Text(model.copyFeedback?.rawValue ?? ""))
        .accessibilityHint(Text(warning))
        .accessibilityIdentifier("hud-recover-dictation")
    }

    private func copyButton(_ target: HUDViewModel.CopyTarget?) -> some View {
        let label = target?.copyLabel ?? "Copy last transcription"
        return Button(action: { model.requestCopy(.full, from: target) }) {
            Group {
                if model.copyFeedback == .failed {
                    Image(systemName: "xmark.circle")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(FlowTheme.error)
                } else if model.showCopyConfirmation {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(FlowTheme.success)
                } else {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(FlowTheme.textSecondary)
                }
            }
            .frame(width: 28, height: 28)
        }
        .buttonStyle(HUDControlButtonStyle())
        .disabled(!model.canCopyLast)
        .opacity(model.canCopyLast ? 1.0 : 0.4)
        .help(model.copyFeedback?.rawValue ?? label)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(model.copyFeedback?.rawValue ?? ""))
        .accessibilityHint(model.canCopyLast ? "Copies the most recent transcript to clipboard" : "No transcripts available")
    }

    @ViewBuilder
    private var dictionaryButton: some View {
        let undoID = model.dictionaryUndoID
        Button(action: { model.requestAddToDictionary() }) {
            dictionaryButtonContent
        }
        .buttonStyle(HUDControlButtonStyle())
        .disabled(model.dictionaryFeedback == .capturing)
        .accessibilityLabel("Add selected text to dictionary")
        .accessibilityHint(dictionaryHelp)
        .help(dictionaryHelp)
        .contextMenu {
            if let undoID {
                Button("Undo Last Spelling Added Here") { model.onUndoDictionaryAddition?(undoID) }
                Divider()
            }
            Button("Add Selection for This App Only") { model.requestAddToDictionary(from: .currentApp) }
            Button("Add Selection for All Apps") { model.requestAddToDictionary() }
            Divider()
            Button("Add Clipboard Text to Dictionary") { model.requestAddToDictionary(from: .clipboard) }
        }
        .accessibilityAction(named: "Add selection for this app only") {
            model.requestAddToDictionary(from: .currentApp)
        }
        .accessibilityAction(named: "Add clipboard text to dictionary") {
            model.requestAddToDictionary(from: .clipboard)
        }
    }

    private var dictionaryHelp: String {
        switch model.dictionaryFeedback {
        case .idle: return "Add a selected spelling for all apps. Right-click for this app only or to use copied text."
        case .capturing: return "Checking selection"
        case .added: return "Spelling saved. Right-click to undo."
        case .nothingSelected: return "Select a word or phrase first."
        case .failed: return "Couldn’t add this spelling. Check the selection or edit the dictionary in Settings."
        }
    }

    @ViewBuilder
    private var dictionaryButtonContent: some View {
        switch model.dictionaryFeedback {
        case .idle:
            Image(systemName: "text.book.closed")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(FlowTheme.textSecondary)
                .frame(width: 28, height: 28)
        case .capturing:
            HUDSpinnerView()
                .frame(width: 28, height: 28)
        case .added:
            Image(systemName: "checkmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(FlowTheme.success)
                .frame(width: 28, height: 28)
        case .nothingSelected:
            Image(systemName: "text.book.closed")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(FlowTheme.textTertiary)
                .frame(width: 28, height: 28)
        case .failed:
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(FlowTheme.error)
                .frame(width: 28, height: 28)
        }
    }

    private var visibilityMenu: some View {
        Menu {
            ForEach(HUDHideDuration.allCases, id: \.self) { duration in
                Button(duration.displayName) {
                    model.requestHide(duration)
                }
            }
        } label: {
            Image(systemName: "eye.slash")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(FlowTheme.textSecondary)
                .frame(width: 28, height: 28)
        }
        .menuStyle(.borderlessButton)
        .accessibilityLabel("Visibility options")
        .accessibilityHint("Hide the Cadence bar temporarily")
    }

    private var contractButton: some View {
        Button(action: { model.setExpanded(false) }) {
            Image(systemName: "chevron.down")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(FlowTheme.textSecondary)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(HUDControlButtonStyle())
        .accessibilityLabel("Collapse")
        .accessibilityHint("Collapse the action tray back to the logo")
    }

    private var trayBackground: some View {
        HUDAdaptiveShape(position: model.position)
            .fill(FlowTheme.elevated)
    }

    private var trayStroke: some View {
        HUDAdaptiveShape(position: model.position)
            .stroke(FlowTheme.border, lineWidth: 1)
    }
}

private struct DividerView: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 0.5)
            .fill(FlowTheme.border)
            .frame(width: 1, height: 20)
    }
}
