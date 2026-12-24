import SwiftUI

struct IdleExpandedTray: View {
    @ObservedObject var model: HUDViewModel

    var body: some View {
        HStack(spacing: 6) {
            if let id = model.recoveryID {
                recoveryMenu(id: id)
            } else {
                copyButton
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

    private func recoveryMenu(id: UUID) -> some View {
        Menu {
            Text("Check the editor before pasting")
            Button("Copy unsent text") { model.requestRecoveryCopy(.unsent, id: id) }
            Button("Copy full transcript") { model.requestRecoveryCopy(.full, id: id) }
        } label: {
            Image(systemName: model.showCopyConfirmation ? "checkmark" : "exclamationmark.triangle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(model.showCopyConfirmation ? FlowTheme.success : FlowTheme.accent)
                .frame(width: 28, height: 28)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 28, height: 28)
        .help("Typing stopped. Choose the unsent text or the full transcript.")
        .accessibilityLabel("Recover interrupted dictation")
        .accessibilityHint("Check the editor before pasting. Choose unsent text or the full transcript.")
        .accessibilityIdentifier("hud-recover-dictation")
    }

    private var copyButton: some View {
        Button(action: model.requestCopyLast) {
            Group {
                if model.showCopyConfirmation {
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
        .help("Copy last transcription")
        .accessibilityLabel("Copy last transcription")
        .accessibilityHint(model.canCopyLast ? "Copies the most recent transcript to clipboard" : "No transcripts available")
    }

    @ViewBuilder
    private var dictionaryButton: some View {
        Button(action: { model.requestAddToDictionary() }) {
            dictionaryButtonContent
        }
        .buttonStyle(HUDControlButtonStyle())
        .disabled(model.dictionaryFeedback == .capturing)
        .accessibilityLabel("Add selected text to dictionary")
        .accessibilityHint("Adds the current selection. Use the actions menu to add copied text instead.")
        .help("Add selected text to dictionary. Right-click to add copied text.")
        .contextMenu {
            Button("Add Clipboard Text to Dictionary") { model.requestAddToDictionary(from: .clipboard) }
        }
        .accessibilityAction(named: "Add clipboard text to dictionary") {
            model.requestAddToDictionary(from: .clipboard)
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
