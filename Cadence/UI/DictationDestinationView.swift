import AppKit
import SwiftUI

/// A destination decision lives in the same corner as the recording bar.
/// It must not take the text cursor it is asking the user to choose.
@MainActor
struct DictationDestinationView: View {
    let prompt: DictationDestinationPrompt
    let choose: (DictationDestinationPrompt.Action) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(prompt.heading)
                .font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 10)
                .padding(.top, 7)
                .padding(.bottom, 6)
            if let guidance = prompt.guidance {
                Text(guidance)
                    .font(.system(size: 12))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
            }
            if prompt.originalName != nil {
                destination(prompt.originalTitle, icon: "arrow.uturn.backward",
                            detail: prompt.canRestoreCursor ? "Original cursor" : "Place the cursor there",
                            action: .original, id: "original")
            }
            if let title = prompt.currentTitle {
                destination(title, icon: "text.cursor", detail: prompt.currentDetail,
                            action: .current, id: "current")
            }

            Divider().padding(.vertical, 5)
            HStack(spacing: 16) {
                Button { choose(.copy) } label: {
                    Label("Copy text", systemImage: "doc.on.doc")
                        .frame(minHeight: 28).contentShape(Rectangle())
                }
                .foregroundStyle(FlowTheme.brand)
                .accessibilityIdentifier("dictation-destination-copy")
                Spacer()
                Button { choose(.dismiss) } label: {
                    Text("Dismiss").frame(minHeight: 28).contentShape(Rectangle())
                }
                .foregroundStyle(FlowTheme.textSecondary)
                .help("Keep this dictation available through Copy Last.")
                .accessibilityHint("Keep this dictation available through Copy Last.")
                .accessibilityIdentifier("dictation-destination-dismiss")
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 10)
        }
        .buttonStyle(.plain)
        .cadenceFocusAppearance()
        .padding(9)
        .frame(width: 316, alignment: .leading)
        .foregroundStyle(FlowTheme.textPrimary)
        .cadenceSurface(radius: 16, border: FlowTheme.borderStrong)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dictation-destination")
    }

    private func destination(_ title: String, icon: String, detail: String,
                             action: DictationDestinationPrompt.Action, id: String) -> some View {
        Button { choose(action) } label: {
            DestinationRow(title: title, icon: icon, detail: detail)
        }
        .accessibilityLabel(title)
        .accessibilityHint(detail)
        .accessibilityIdentifier("dictation-destination-" + id)
    }

    private struct DestinationRow: View {
        let title: String
        let icon: String
        let detail: String
        @State private var hovered = false

        var body: some View {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(FlowTheme.brand)
                    .frame(width: 19)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                        .lineLimit(2).truncationMode(.middle)
                    Text(detail).font(.system(size: 12)).foregroundStyle(FlowTheme.textSecondary)
                        .lineLimit(2).truncationMode(.middle)
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(FlowTheme.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(hovered ? FlowTheme.brandWash : Color.clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
        }
    }
}

@MainActor
final class DictationDestinationPanel: NSPanel {
    private final class HostingView: NSHostingView<DictationDestinationView> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "Choose a dictation destination"
        isFloatingPanel = true
        setAccessibilitySubrole(.floatingWindow)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }

    func present(_ question: DictationDestinationPrompt, at position: HUDPosition, on screen: NSScreen,
                 respond: @escaping (DictationDestinationPrompt.Action, UUID) -> Void) {
        let host = HostingView(rootView: DictationDestinationView(prompt: question) { action in
            respond(action, question.id)
        })
        let size = host.fittingSize
        contentView = host
        setContentSize(size)
        place(at: position, on: screen)
        orderFrontRegardless()
        if NSWorkspace.shared.isVoiceOverEnabled {
            let spoken = [question.guidance, "Choose a dictation destination in the Cadence menu."]
                .compactMap { $0 }.joined(separator: " ")
            NSAccessibility.post(element: self, notification: .announcementRequested,
                                 userInfo: [.announcement: spoken, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    func place(at position: HUDPosition, on screen: NSScreen) {
        setFrameOrigin(position.origin(screenFrame: screen.frame, visibleFrame: screen.visibleFrame, hudSize: frame.size))
    }
}
