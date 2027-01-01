import AppKit
import Carbon
import OSLog
import SwiftUI

private let scribeNotchWindowLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Cadence",
    category: "ScribeNotchWindow"
)

@MainActor
private final class ScribeNotchPanel: NSPanel {
    // A passive recording badge must never take keyboard focus from
    // the review that is recording the ending, including under VoiceOver.
    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override var canBecomeMain: Bool { false }
    var onKeyFocusChanged: (() -> Void)?

    override func becomeKey() {
        super.becomeKey()
        onKeyFocusChanged?()
    }

    override func resignKey() {
        super.resignKey()
        onKeyFocusChanged?()
    }

    override func sendEvent(_ event: NSEvent) {
        // A borderless nonactivating panel must explicitly accept keyboard
        // focus on a click; showing recovery must never steal it from an editor.
        if event.type == .leftMouseDown, !ignoresMouseEvents {
            makeKey()
        }
        super.sendEvent(event)
    }
}

@MainActor
protocol ScribeOutsideClickMonitoring: AnyObject {
    func start(handler: @escaping (NSPoint) -> Void)
    func stop()
}

enum ScribeReviewKeyboardCommand: Hashable, Sendable {
    case insert
    case copy
    case discard
}

enum ScribeReviewKeyboardPolicy {
    static func failureCommand(
        keyCode: UInt16, flags: NSEvent.ModifierFlags, panelIsKey: Bool,
        eventBelongsToPanel: Bool, allowed: Set<ScribeReviewKeyboardCommand>
    ) -> ScribeReviewKeyboardCommand? {
        guard panelIsKey, eventBelongsToPanel else { return nil }
        let modifiers = flags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        switch (keyCode, modifiers) {
        case (8, .command) where allowed.contains(.copy): return .copy
        case (53, []) where allowed.contains(.discard): return .discard
        default: return nil
        }
    }

    static func commands(
        for content: ScribeNotchContent,
        isRefining: Bool = false,
        isInspectingSource: Bool = false,
        permitsInsertion: Bool = true
    ) -> Set<ScribeReviewKeyboardCommand> {
        if isInspectingSource { return [] }
        if isRefining { return [.discard] }
        switch content {
        case .replacing, .ready, .insertionRecovery:
            return permitsInsertion ? [.insert, .copy, .discard] : [.copy, .discard]
        case .memoryNotice:
            return []
        case let .failure(_, literalTranscript, _):
            return literalTranscript == nil ? [.discard] : [.copy, .discard]
        default:
            return []
        }
    }
}

@MainActor
protocol ScribeReviewKeyboardShortcutMonitoring: AnyObject {
    func start(
        commands: Set<ScribeReviewKeyboardCommand>,
        handler: @escaping (ScribeReviewKeyboardCommand) -> Void
    )
    func stop()
}

@MainActor
private final class CarbonScribeReviewKeyboardShortcutMonitor:
    ScribeReviewKeyboardShortcutMonitoring {
    private static let signature = OSType(0x5343_5242) // SCRB

    // Carbon may deliver an old event after a new review registers the same
    // physical key. Do not recycle registration IDs during this process.
    private static var lastRegistrationID: UInt32 = 0
    private var registeredCommands: [UInt32: ScribeReviewKeyboardCommand] = [:]
    private var hotKeyReferences: [ScribeReviewKeyboardCommand: EventHotKeyRef] = [:]
    private var eventHandler: EventHandlerRef?
    private var handler: ((ScribeReviewKeyboardCommand) -> Void)?
    #if DEBUG
    var hasDesktopRegistration: Bool { eventHandler != nil || !hotKeyReferences.isEmpty }
    #endif

    deinit {
        for reference in hotKeyReferences.values {
            UnregisterEventHotKey(reference)
        }
        if let eventHandler {
            RemoveEventHandler(eventHandler)
        }
    }

    func start(
        commands: Set<ScribeReviewKeyboardCommand>,
        handler: @escaping (ScribeReviewKeyboardCommand) -> Void
    ) {
        stop()
        #if DEBUG
        // Review shortcuts have an independent Carbon registration, even
        // when the main HotkeyService has already opted out of desktop input.
        if ScribeLaunchFixtures.usesIsolatedRuntimeStorage { return }
        #endif
        guard !commands.isEmpty else { return }
        self.handler = handler

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let event, let userData else {
                    return OSStatus(eventNotHandledErr)
                }
                let monitor = Unmanaged<CarbonScribeReviewKeyboardShortcutMonitor>
                    .fromOpaque(userData)
                    .takeUnretainedValue()
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr,
                      hotKeyID.signature
                        == CarbonScribeReviewKeyboardShortcutMonitor.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let registrationID = hotKeyID.id
                Task { @MainActor [weak monitor] in
                    guard let monitor, let command = monitor.registeredCommands[registrationID] else { return }
                    monitor.handler?(command)
                }
                return noErr
            },
            1,
            &eventSpec,
            UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque()),
            &eventHandler
        )
        guard installStatus == noErr else {
            scribeNotchWindowLogger.error(
                "Could not install Compose review keyboard handler status=\(installStatus, privacy: .public)"
            )
            self.handler = nil
            return
        }

        for command in commands {
            guard Self.lastRegistrationID < UInt32.max else { break }
            Self.lastRegistrationID += 1
            let registrationID = Self.lastRegistrationID
            let shortcut = command.shortcut
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(
                UInt32(shortcut.keyCode),
                shortcut.modifiers,
                EventHotKeyID(
                    signature: CarbonScribeReviewKeyboardShortcutMonitor.signature,
                    id: registrationID
                ),
                GetApplicationEventTarget(),
                0,
                &reference
            )
            if status == noErr, let reference {
                registeredCommands[registrationID] = command
                hotKeyReferences[command] = reference
            } else {
                scribeNotchWindowLogger.error(
                    "Could not register Compose review shortcut command=\(command.logName, privacy: .public) status=\(status, privacy: .public)"
                )
            }
        }
    }

    func stop() {
        registeredCommands.removeAll()
        for reference in hotKeyReferences.values {
            UnregisterEventHotKey(reference)
        }
        hotKeyReferences.removeAll()
        if let eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
        handler = nil
    }
}

private extension ScribeReviewKeyboardCommand {
    var shortcut: (keyCode: CGKeyCode, modifiers: UInt32) {
        switch self {
        case .insert:
            return (36, 0)
        case .copy:
            return (8, UInt32(cmdKey))
        case .discard:
            return (53, 0)
        }
    }

    var logName: String {
        switch self {
        case .insert: "insert"
        case .copy: "copy"
        case .discard: "discard"
        }
    }
}

@MainActor
private final class AppKitScribeOutsideClickMonitor: ScribeOutsideClickMonitoring {
    private var globalMonitor: Any?
    private var localMonitor: Any?
    #if DEBUG
    var hasDesktopRegistration: Bool { globalMonitor != nil }
    #endif

    deinit {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
    }

    func start(handler: @escaping (NSPoint) -> Void) {
        stop()
        let mask: NSEvent.EventTypeMask = [
            .leftMouseDown,
            .rightMouseDown,
            .otherMouseDown
        ]
        #if DEBUG
        if ScribeLaunchFixtures.usesServiceTestHost { return }
        let observeOtherApps = !ScribeLaunchFixtures.usesIsolatedRuntimeStorage
        #else
        let observeOtherApps = true
        #endif
        if observeOtherApps {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { _ in
                let clickLocation = NSEvent.mouseLocation
                Task { @MainActor in
                    handler(clickLocation)
                }
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: mask
        ) { event in
            let clickLocation = NSEvent.mouseLocation
            Task { @MainActor in
                handler(clickLocation)
            }
            return event
        }
    }

    func stop() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }
}

@MainActor
final class ScribeNotchWindowController {
    let viewModel = ScribeNotchViewModel()
    var onOutsideClickAfterCopy: (() -> Void)?

    private var panel: NSPanel?
    private var screenChangeObserver: NSObjectProtocol?
    private var dismissalTask: Task<Void, Never>?
    private var outsideClickSession: UUID?
    private var keyboardSession: UUID?
    private var failureKeyboardMonitor: Any?
    private let outsideClickMonitor: ScribeOutsideClickMonitoring
    private let reviewKeyboardMonitor: ScribeReviewKeyboardShortcutMonitoring
    private var pinnedDisplayID: CGDirectDisplayID?

    convenience init() {
        self.init(
            outsideClickMonitor: AppKitScribeOutsideClickMonitor(),
            reviewKeyboardMonitor: CarbonScribeReviewKeyboardShortcutMonitor()
        )
    }

    convenience init(outsideClickMonitor: ScribeOutsideClickMonitoring) {
        self.init(
            outsideClickMonitor: outsideClickMonitor,
            reviewKeyboardMonitor: CarbonScribeReviewKeyboardShortcutMonitor()
        )
    }

    init(
        outsideClickMonitor: ScribeOutsideClickMonitoring,
        reviewKeyboardMonitor: ScribeReviewKeyboardShortcutMonitoring
    ) {
        self.outsideClickMonitor = outsideClickMonitor
        self.reviewKeyboardMonitor = reviewKeyboardMonitor
        viewModel.setReducedMotion(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        viewModel.onInteractionAvailabilityChanged = { [weak self] isInteractive in
            guard let self else { return }
            self.panel?.ignoresMouseEvents = !isInteractive
            if isInteractive || self.viewModel.isRefining {
                self.startReviewKeyboardMonitoring()
            } else {
                self.stopReviewKeyboardMonitoring()
            }
        }
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.repositionIfVisible()
            }
        }
    }

    deinit {
        if let failureKeyboardMonitor {
            NSEvent.removeMonitor(failureKeyboardMonitor)
        }
        if let screenChangeObserver {
            NotificationCenter.default.removeObserver(screenChangeObserver)
        }
    }

    private func presentRecordingIfNeeded() -> Bool {
        guard viewModel.recordingIndicator != nil, viewModel.presentation.content == .hidden else { return false }
        let panel = makePanelIfNeeded()
        position(panel)
        panel.ignoresMouseEvents = true
        panel.setAccessibilitySubrole(.floatingWindow)
        panel.title = viewModel.recordingIndicator?.title ?? "Cadence"
        panel.resignKey()
        present(panel)
        return true
    }

    func setRecordingIndicator(_ next: RecordingIndicator?) {
        guard viewModel.recordingIndicator != next else { return }
        viewModel.recordingIndicator = next
        guard viewModel.presentation.content == .hidden, viewModel.feedbackMessage.isEmpty else { return }
        if !presentRecordingIfNeeded() {
            panel?.orderOut(nil)
            pinnedDisplayID = nil
        }
    }

    func update(_ presentation: ScribeNotchPresentation) {
        dismissalTask?.cancel()
        stopOutsideClickDismissalMonitoring()
        // Retire the old shortcuts before applying even another review.
        // A transition may defer interaction until its content is ready.
        stopReviewKeyboardMonitoring()

        if presentation.requiresImmediateFocusHandoff {
            panel?.ignoresMouseEvents = true
            panel?.resignKey()
            panel?.orderOut(nil)
            viewModel.apply(presentation)
            return
        }

        if presentation.content == .hidden {
            viewModel.apply(presentation)
            if viewModel.isRefining {
                // Refinement uses the recording pill while listening. Keep
                // Escape available without a visible review or a new target.
                if !presentRecordingIfNeeded() { panel?.orderOut(nil) }
                startReviewKeyboardMonitoring()
                return
            }
            if presentRecordingIfNeeded() { return }
            dismissalTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(420))
                guard !Task.isCancelled, self?.presentRecordingIfNeeded() != true else { return }
                self?.panel?.orderOut(nil)
                self?.viewModel.resetImmediately()
                self?.pinnedDisplayID = nil
            }
            return
        }

        let panel = makePanelIfNeeded()
        position(panel)
        panel.setAccessibilitySubrole(.dialog)
        panel.title = presentation.windowTitle
        panel.ignoresMouseEvents = !(presentation.allowsReviewActions || viewModel.isRefining
                                     || presentation.literalReviewAttemptID != nil)
        present(panel)
        let presentationChanged = viewModel.presentation != presentation
        viewModel.apply(presentation)
        if !presentationChanged, viewModel.allowsInteraction {
            startReviewKeyboardMonitoring()
        }

        if let delay = ScribeNotchAutoDismissPolicy.delay(for: presentation) {
            dismissalTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: delay)
                guard let self,
                      !Task.isCancelled,
                      self.viewModel.presentation == presentation else { return }
                self.viewModel.apply(
                    ScribeNotchPresentation(content: .hidden, pill: .hidden)
                )
                try? await Task.sleep(for: .milliseconds(420))
                guard !Task.isCancelled, !self.presentRecordingIfNeeded() else { return }
                self.panel?.orderOut(nil)
                self.viewModel.resetImmediately()
                self.pinnedDisplayID = nil
            }
        }
    }

    func showCopyFeedback(_ message: String) {
        showFeedback(message, dismissOnOutsideClick: true)
    }

    func showReviewFeedback(_ message: String) {
        showFeedback(message, dismissOnOutsideClick: false)
    }

    private func showFeedback(_ message: String, dismissOnOutsideClick: Bool) {
        dismissalTask?.cancel()
        stopOutsideClickDismissalMonitoring()
        let panel = makePanelIfNeeded()
        position(panel)
        panel.ignoresMouseEvents = !viewModel.allowsInteraction
        present(panel)
        viewModel.showFeedback(message, needsReview: !dismissOnOutsideClick)
        if dismissOnOutsideClick { startOutsideClickDismissalMonitoring() }
        dismissalTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(dismissOnOutsideClick ? 1_300 : 3_200))
            guard let self, !Task.isCancelled else { return }
            guard self.viewModel.presentation.content == .hidden else {
                self.panel?.ignoresMouseEvents = !self.viewModel.allowsInteraction
                return
            }
            self.stopOutsideClickDismissalMonitoring()
            self.viewModel.resetImmediately()
            guard !self.presentRecordingIfNeeded() else { return }
            self.panel?.orderOut(nil)
            self.pinnedDisplayID = nil
        }
    }

    func close() {
        dismissalTask?.cancel()
        stopOutsideClickDismissalMonitoring()
        stopReviewKeyboardMonitoring()
        viewModel.resetImmediately()
        guard !presentRecordingIfNeeded() else { return }
        panel?.orderOut(nil)
        pinnedDisplayID = nil
    }

    #if DEBUG
    var isIsolatedFromDesktop: Bool {
        panel?.isVisible != true && panel?.isKeyWindow != true
            && (outsideClickMonitor as? AppKitScribeOutsideClickMonitor)?.hasDesktopRegistration != true
            && (reviewKeyboardMonitor as? CarbonScribeReviewKeyboardShortcutMonitor)?.hasDesktopRegistration != true
    }
    #endif

    var canFocusReview: Bool {
        guard let panel else { return false }
        return panel.isVisible && panel.canBecomeKey && viewModel.allowsInteraction
    }

    /// Only an explicit command can move focus away from the original editor.
    /// Never activate a passive meter or reopen a retired review.
    @discardableResult
    func focusReview() -> Bool {
        guard canFocusReview, let panel else { return false }
        panel.makeKeyAndOrderFront(nil)
        return panel.isKeyWindow
    }

    private func present(_ panel: NSPanel) {
        #if DEBUG
        // Unit hosts can construct and lay out a real panel offscreen. The
        // dedicated focus case orders its own test windows explicitly.
        if ScribeLaunchFixtures.usesServiceTestHost { return }
        #endif
        panel.orderFrontRegardless()
    }

    private func makePanelIfNeeded() -> NSPanel {
        if let panel { return panel }

        let panel = ScribeNotchPanel(
            contentRect: NSRect(origin: .zero, size: ScribeNotchMotion.canvasSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.level = .statusBar
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle,
            .fullScreenAuxiliary
        ]
        panel.onKeyFocusChanged = { [weak self] in
            guard let self,
                  case .failure = self.viewModel.presentation.content else { return }
            self.startReviewKeyboardMonitoring()
        }
        panel.acceptsMouseMovedEvents = true
        panel.ignoresMouseEvents = true

        let hostingView = NSHostingView(
            rootView: ScribeNotchView(model: viewModel)
                .cadenceFocusAppearance()
                .environment(\.colorScheme, .dark)
        )
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(origin: .zero, size: ScribeNotchMotion.canvasSize)
        hostingView.autoresizingMask = [.width, .height]
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hostingView

        self.panel = panel
        return panel
    }

    private func repositionIfVisible() {
        guard let panel, panel.isVisible else { return }
        position(panel)
    }

    private func startOutsideClickDismissalMonitoring() {
        let session = UUID()
        outsideClickSession = session
        outsideClickMonitor.start { [weak self] clickLocation in
            guard let self, self.outsideClickSession == session else { return }
            self.dismissCopiedReviewIfOutside(clickLocation)
        }
    }

    private func dismissCopiedReviewIfOutside(_ clickLocation: NSPoint) {
        guard !viewModel.isInspectingContext else { return }
        guard ScribeCopyOutsideDismissalPolicy.shouldDismiss(
            clickLocation: clickLocation,
            panelFrame: panel?.frame
        ) else { return }
        stopOutsideClickDismissalMonitoring()
        update(ScribeNotchPresentation(content: .hidden, pill: .hidden))
        onOutsideClickAfterCopy?()
    }

    private func stopOutsideClickDismissalMonitoring() {
        outsideClickSession = nil
        outsideClickMonitor.stop()
    }

    private func stopReviewKeyboardMonitoring() {
        keyboardSession = nil
        reviewKeyboardMonitor.stop()
        if let failureKeyboardMonitor {
            NSEvent.removeMonitor(failureKeyboardMonitor)
            self.failureKeyboardMonitor = nil
        }
    }

    private func startReviewKeyboardMonitoring() {
        stopReviewKeyboardMonitoring()
        let commands = ScribeReviewKeyboardPolicy.commands(
            for: viewModel.presentation.content,
            isRefining: viewModel.isRefining,
            isInspectingSource: viewModel.isInspectingContext,
            permitsInsertion: viewModel.permitsReviewedInsertion
        )
        guard !commands.isEmpty else { return }
        let session = UUID()
        keyboardSession = session
        if case .failure = viewModel.presentation.content {
            guard panel?.isKeyWindow == true else { return }
            // Local delivery plus window identity prevents recovery from consuming
            // Copy/Escape in a different app or another Cadence window.
            failureKeyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
                [weak self] event in
                guard let self, self.keyboardSession == session, let panel = self.panel,
                      case .failure = self.viewModel.presentation.content,
                      let command = ScribeReviewKeyboardPolicy.failureCommand(
                        keyCode: event.keyCode, flags: event.modifierFlags, panelIsKey: panel.isKeyWindow,
                        eventBelongsToPanel: event.window === panel, allowed: commands
                      ) else { return event }
                self.performReviewCommand(command)
                return nil
            }
            return
        }
        reviewKeyboardMonitor.start(commands: commands) { [weak self] command in
            guard let self, self.keyboardSession == session,
                  ScribeReviewKeyboardPolicy.commands(
                    for: self.viewModel.presentation.content,
                    isRefining: self.viewModel.isRefining,
                    isInspectingSource: self.viewModel.isInspectingContext,
                    permitsInsertion: self.viewModel.permitsReviewedInsertion
                  )
                    .contains(command) else { return }
            // A previously queued global event must not act on a new failure.
            if case .failure = self.viewModel.presentation.content { return }
            self.performReviewCommand(command)
        }
    }

    private func performReviewCommand(_ command: ScribeReviewKeyboardCommand) {
        switch command {
        case .insert:
            guard viewModel.permitsReviewedInsertion else { return }
            viewModel.onInsert?()
        case .copy: viewModel.onCopy?()
        case .discard:
            if viewModel.isRefining {
                viewModel.onCancelRefinement?()
            } else {
                viewModel.onDiscard?()
            }
        }
    }

    private func position(_ panel: NSPanel) {
        guard let screen = pinnedScreen() else { return }
        let hasHardwareNotch = screen.safeAreaInsets.top > 0
        viewModel.configureDisplay(hasHardwareNotch: hasHardwareNotch)

        let size = ScribeNotchMotion.canvasSize
        let origin = NSPoint(
            x: floor(screen.frame.midX - size.width / 2),
            y: floor(
                screen.frame.maxY
                    - size.height
                    - (hasHardwareNotch ? 0 : ScribeNotchGeometry.floatingTopGap)
            )
        )
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    private func pinnedScreen() -> NSScreen? {
        if let pinnedDisplayID,
           let screen = NSScreen.screens.first(where: {
               Self.displayID(for: $0) == pinnedDisplayID
           }) {
            return screen
        }
        guard let screen = WindowPlacement.screen() ?? NSScreen.main else { return nil }
        pinnedDisplayID = Self.displayID(for: screen)
        return screen
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
            .uint32Value
    }
}
