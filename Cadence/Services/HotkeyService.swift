import Carbon
import AppKit
import Foundation
import OSLog

private let hotkeyLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Cadence",
    category: "Hotkey"
)
private let cadenceHotKeySignature = OSType(0x4653_5441) // FSTA

protocol HotkeyServing: AnyObject {
    /// Available only during the synchronous callback for a recognized
    /// dictation shortcut. Never infer a recording from the last key event.
    var currentRecognitionDelay: UInt64? { get }
    var onPress: ((HotkeyAction) -> Void)? { get set }
    var onRelease: ((HotkeyAction) -> Void)? { get set }
    var onQuickTap: ((HotkeyAction) -> Void)? { get set }
    var onDoublePress: ((HotkeyAction) -> Void)? { get set }
    var onAnyKeyPress: (() -> Void)? { get set }
    var onObservedKeyEvent: ((ObservedKeyEvent) -> Void)? { get set }
    var onDiagnosticsEvent: ((String, [String: String]) -> Void)? { get set }
    func updateBindings(_ bindings: [HotkeyBinding])
    func setPaused(_ paused: Bool)
}

extension HotkeyServing {
    var currentRecognitionDelay: UInt64? { nil }
}

struct ObservedKeyEvent: Sendable {
    let keyCode: UInt16
    let modifiers: NSEvent.ModifierFlags

    var isDeleteOrUndo: Bool {
        keyCode == 51 || keyCode == 117 || (keyCode == 6 && modifiers.contains(.command))
    }
}

enum HotkeyAnyKeyPressPolicy {
    static func matchesManagedShortcut(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        activeModifierKeyCodes: Set<UInt16>,
        bindings: [HotkeyBinding]
    ) -> Bool {
        let flags = modifiers.intersection([.command, .option, .control, .shift, .function])
        return bindings.contains { binding in
            guard binding.isEnabled,
                  binding.action == .holdToTalk || binding.action == .tapToStartStop,
                  !binding.shortcut.isModifierOnly else {
                return false
            }
            return binding.shortcut.matches(
                keyCode: keyCode,
                modifiers: flags,
                activeModifierKeyCodes: activeModifierKeyCodes
            )
        }
    }
}

enum ModifierOnlyGestureEffect: Equatable, Sendable {
    case schedule(HotkeyAction)
    case cancelScheduled(HotkeyAction)
    case press(HotkeyAction)
    case release(HotkeyAction)
    case quickTap(HotkeyAction)
    case doublePress(HotkeyAction)
}

struct ModifierOnlyGestureEngine: Sendable {
    private static let doublePressInterval: TimeInterval = 0.38
    private(set) var pendingActions = Set<HotkeyAction>()
    private(set) var activeActions = Set<HotkeyAction>()
    private(set) var blockedActions = Set<HotkeyAction>()
    private var lastQuickTapTimes: [HotkeyAction: TimeInterval] = [:]

    mutating func flagsChanged(
        bindings: [HotkeyBinding],
        flags: NSEvent.ModifierFlags,
        activeModifierKeyCodes: Set<UInt16>,
        releasedKeyCode: UInt16?,
        at time: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> [ModifierOnlyGestureEffect] {
        var effects: [ModifierOnlyGestureEffect] = []

        for binding in bindings where binding.isEnabled && binding.shortcut.isModifierOnly {
            let action = binding.action
            if blockedActions.contains(action) {
                // A chord stays suppressed while a constituent key remains
                // down (e.g. Fn during Fn + Control). An unrelated modifier
                // must not keep it suppressed if the final all-up is lost.
                if binding.shortcut.carbonModifiers & HotkeyConfiguration.carbonModifiers(for: flags) == 0 {
                    blockedActions.remove(action)
                }
                continue
            }
            let matches = binding.shortcut.matches(
                modifiers: flags,
                activeModifierKeyCodes: activeModifierKeyCodes
            )

            if matches && !activeActions.contains(action) && !pendingActions.contains(action) {
                if action.supportsHoldAndLockGesture,
                   consumesDoublePress(for: action, at: time) {
                    blockedActions.insert(action)
                    effects.append(.doublePress(action))
                } else {
                    pendingActions.insert(action)
                    effects.append(.schedule(action))
                }
            } else if !matches && pendingActions.remove(action) != nil {
                effects.append(.cancelScheduled(action))
                if Self.isRelease(releasedKeyCode, flags: flags) {
                    if action.supportsHoldAndLockGesture {
                        lastQuickTapTimes[action] = time
                        effects.append(.quickTap(action))
                    } else {
                        effects.append(.press(action))
                    }
                } else {
                    blockedActions.insert(action)
                }
            } else if !matches && activeActions.remove(action) != nil {
                effects.append(.release(action))
            }
        }

        return effects
    }

    /// A snapshot can only retire a gesture. It must never start a recording,
    /// synthesize a tap, or turn a missing key-up into a double press.
    mutating func reconcileHeldKeys(
        bindings: [HotkeyBinding], flags: NSEvent.ModifierFlags, activeModifierKeyCodes: Set<UInt16>
    ) -> [ModifierOnlyGestureEffect] {
        var effects = [ModifierOnlyGestureEffect]()
        for binding in bindings where binding.isEnabled && binding.shortcut.isModifierOnly {
            let action = binding.action
            if binding.shortcut.carbonModifiers & HotkeyConfiguration.carbonModifiers(for: flags) == 0 {
                blockedActions.remove(action)
            }
            guard !binding.shortcut.matches(modifiers: flags, activeModifierKeyCodes: activeModifierKeyCodes)
            else { continue }
            if pendingActions.remove(action) != nil { effects.append(.cancelScheduled(action)) }
            if activeActions.remove(action) != nil { effects.append(.release(action)) }
        }
        return effects
    }

    mutating func activationDelayElapsed(for action: HotkeyAction) -> ModifierOnlyGestureEffect? {
        guard pendingActions.remove(action) != nil else { return nil }
        lastQuickTapTimes[action] = nil
        activeActions.insert(action)
        return .press(action)
    }

    mutating func reset() {
        pendingActions.removeAll()
        activeActions.removeAll()
        blockedActions.removeAll()
        lastQuickTapTimes.removeAll()
    }

    mutating func cancelPending() {
        pendingActions.removeAll()
    }

    private mutating func consumesDoublePress(
        for action: HotkeyAction,
        at time: TimeInterval
    ) -> Bool {
        guard let previousTime = lastQuickTapTimes[action] else { return false }
        lastQuickTapTimes[action] = nil
        let interval = time - previousTime
        return interval >= 0 && interval <= Self.doublePressInterval
    }

    private static func isRelease(
        _ keyCode: UInt16?,
        flags: NSEvent.ModifierFlags
    ) -> Bool {
        guard let keyCode,
              let flag = HotkeyConfiguration.modifierFlag(forKeyCode: keyCode) else {
            return flags.isEmpty
        }
        return !flags.contains(flag)
    }
}

enum ModifierOnlyActivationTiming {
    static let standardDelay: TimeInterval = 0.24
    static let defaultScribeDelay: TimeInterval = 0.16

    static func delay(for action: HotkeyAction, bindings: [HotkeyBinding]) -> TimeInterval {
        if action == .scribe,
           bindings.contains(where: { $0.isEnabled && $0.action == .scribe
               && $0.shortcut == .defaultScribe }) {
            return defaultScribeDelay
        }
        return standardDelay
    }
}

/// One coarse status per action for the menu. Never persisted or sent to analytics.
enum ShortcutReceiptState: String {
    case tapped = "Tap detected. Hold a little longer."
    case pressed = "Press detected"
    case released = "Press and release detected"
    case locked = "Double press detected"
    case interrupted = "Hold interrupted"
    case otherSide = "Check the left and right keys"
}

final class HotkeyService: HotkeyServing {
    var onShortcutReceipt: ((HotkeyAction, ShortcutReceiptState) -> Void)?
    // Only elapsed time for recognized dictation shortcuts leaves this service.
    var onRecognitionDelay: ((_ release: Bool, _ nanoseconds: UInt64) -> Void)?

    private(set) var currentRecognitionDelay: UInt64?

    private func recognize(_ action: HotkeyAction, release: Bool, timestamp: TimeInterval) {
        let delay = ProcessInfo.processInfo.systemUptime - timestamp
        let valid = action != .scribe && timestamp > 0 && delay.isFinite && (0...30).contains(delay)
        let elapsed = valid ? UInt64(delay * 1_000_000_000) : nil
        let previous = currentRecognitionDelay
        currentRecognitionDelay = elapsed
        onShortcutReceipt?(action, release ? (timestamp > 0 ? .released : .interrupted) : .pressed)
        if release { onRelease?(action) } else { onPress?(action) }
        currentRecognitionDelay = previous
        if let elapsed { onRecognitionDelay?(release, elapsed) }
    }

    var onPress: ((HotkeyAction) -> Void)?
    var onRelease: ((HotkeyAction) -> Void)?
    var onQuickTap: ((HotkeyAction) -> Void)?
    var onDoublePress: ((HotkeyAction) -> Void)?
    var onAnyKeyPress: (() -> Void)?
    var onObservedKeyEvent: ((ObservedKeyEvent) -> Void)?
    var onDiagnosticsEvent: ((String, [String: String]) -> Void)?

    private var bindings: [HotkeyBinding]
    private var hotKeyRefs: [HotkeyAction: EventHotKeyRef] = [:]
    private var eventHandler: EventHandlerRef?
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var globalKeyUpMonitor: Any?
    private var localKeyUpMonitor: Any?
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var modifierTap: CFMachPort?
    private var modifierSource: CFRunLoopSource?
    private var awaitingFirstModifier = true
    private var latestModifier: (time: TimeInterval, key: UInt16, flags: NSEvent.ModifierFlags)?
    private var desktopSuspended = false
    private var activeSideSpecificActions = Set<HotkeyAction>()
    private var activeModifierKeyCodes = Set<UInt16>()
    private struct PendingModifier {
        let id: UUID
        let pressedAt: TimeInterval
        let work: DispatchWorkItem
    }
    private var pendingModifierOnlyWorkItems: [HotkeyAction: PendingModifier] = [:]
    private var modifierOnlyGestureEngine = ModifierOnlyGestureEngine()
    private var isPaused = false
    private var releaseCheck: Timer?
    private var readHeldModifiers: (() -> NSEvent.ModifierFlags)? = {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        return NSEvent.ModifierFlags(rawValue: UInt(flags.rawValue))
    }

    #if DEBUG
    private var isolated = false

    var isIsolatedFromDesktop: Bool {
        isolated && hotKeyRefs.isEmpty && eventHandler == nil
            && globalKeyMonitor == nil && localKeyMonitor == nil
            && globalKeyUpMonitor == nil && localKeyUpMonitor == nil
            && globalFlagsMonitor == nil && localFlagsMonitor == nil
            && modifierTap == nil && modifierSource == nil
    }
    #endif

    init(bindings: [HotkeyBinding]) {
        self.bindings = bindings
        #if DEBUG
        // Installation previously happened before AppModel could opt a
        // synthetic journey out of desktop work. Isolate from birth, even
        // when a settings fixture later edits or restores a binding.
        if ScribeLaunchFixtures.usesIsolatedRuntimeStorage {
            readHeldModifiers = nil
            isolated = true
            return
        }
        #endif
        register()
    }

    #if DEBUG
    /// Replay process-local events through the production recognition path.
    /// No monitor or Carbon registration is installed on the user's desktop.
    init(replaying bindings: [HotkeyBinding], heldModifiers: (() -> NSEvent.ModifierFlags)? = nil) {
        self.bindings = bindings
        readHeldModifiers = heldModifiers
        isolated = true
    }

    // Process-local shortcut fixtures never post an event or attach a listener.
    func replayModifier(_ event: CGEvent, type: CGEventType = .flagsChanged) {
        precondition(isIsolatedFromDesktop)
        handleModifierEvent(type, event: event)
    }

    func replay(_ event: NSEvent) {
        precondition(isIsolatedFromDesktop)
        switch event.type {
        case .flagsChanged: handleModifierFlagsChanged(event)
        case .keyDown: handleAnyKeyPress(event)
        case .keyUp: handleKeyRelease(event)
        default: break
        }
    }
    #endif

    deinit {
        releaseCheck?.invalidate()
        unregisterHotKeys()
        removeMonitors()

        if let eventHandler {
            RemoveEventHandler(eventHandler)
        }
    }

    func updateBindings(_ bindings: [HotkeyBinding]) {
        guard bindings != self.bindings else { return }
        finishInterruptedShortcuts()
        self.bindings = bindings
        unregisterHotKeys()
        #if DEBUG
        guard !isolated else { return }
        #endif
        registerHotKeys()
    }

    func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        if paused { finishInterruptedShortcuts() }
    }

    /// Reacquire the original bindings without changing defaults or prompting for permissions.
    @discardableResult
    func reconnect(accessGranted: Bool) -> Bool {
        guard !isPaused, !desktopSuspended else { return false }
        finishInterruptedShortcuts()
        #if DEBUG
        guard !isolated else { return false }
        #endif
        unregisterHotKeys()
        removeMonitors()
        register()
        refreshModifierMonitor(accessGranted: accessGranted)
        let tapConnected = modifierTap.map { CFMachPortIsValid($0) && CGEvent.tapIsEnabled(tap: $0) } ?? false
        let hasModifiers = tapConnected || (globalFlagsMonitor != nil && localFlagsMonitor != nil)
        return accessGranted && bindings.filter { $0.isEnabled && !$0.shortcut.isEmpty }.allSatisfy { binding in
            if binding.shortcut.isModifierOnly { return hasModifiers }
            if binding.shortcut.requiresSpecificModifierSides {
                return hasModifiers && globalKeyMonitor != nil && localKeyMonitor != nil
                    && globalKeyUpMonitor != nil && localKeyUpMonitor != nil
            }
            return eventHandler != nil && hotKeyRefs[binding.action] != nil
        }
    }

    private func register() {
        installHandlerIfNeeded()
        registerHotKeys()
        installMonitorsIfNeeded()
    }

    private func installHandlerIfNeeded() {
        guard eventHandler == nil else { return }

        var eventSpec = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let userData else { return OSStatus(eventNotHandledErr) }
                let service = Unmanaged<HotkeyService>.fromOpaque(userData).takeUnretainedValue()
                let kind = GetEventKind(event)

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
                      hotKeyID.signature == cadenceHotKeySignature,
                      let action = HotkeyAction(eventHotKeyID: hotKeyID.id) else {
                    return OSStatus(eventNotHandledErr)
                }

                guard !service.isPaused, !service.desktopSuspended else {
                    return noErr
                }

                service.cancelPendingModifierOnlyActions()

                switch kind {
                case UInt32(kEventHotKeyPressed):
                    hotkeyLogger.info("Hotkey pressed action=\(action.displayName, privacy: .public)")
                    service.recognize(action, release: false, timestamp: GetEventTime(event))
                case UInt32(kEventHotKeyReleased):
                    hotkeyLogger.info("Hotkey released action=\(action.displayName, privacy: .public)")
                    service.recognize(action, release: true, timestamp: GetEventTime(event))
                default:
                    break
                }

                return noErr
            },
            2,
            &eventSpec,
            UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque()),
            &eventHandler
        )

        if status == noErr {
            hotkeyLogger.info("Installed Carbon hotkey event handler")
        } else {
            hotkeyLogger.error("Failed to install Carbon hotkey event handler status=\(status, privacy: .public)")
            onDiagnosticsEvent?(
                "hotkey_registration_failed",
                [
                    "stage": "eventHandler",
                    "status": String(status)
                ]
            )
        }
    }

    private func registerHotKeys() {
        for binding in bindings
            where binding.isEnabled &&
            !binding.shortcut.isEmpty &&
            !binding.shortcut.isModifierOnly &&
            !binding.shortcut.requiresSpecificModifierSides {
            var hotKeyRef: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(
                signature: cadenceHotKeySignature,
                id: binding.action.eventHotKeyID
            )

            let status = RegisterEventHotKey(
                binding.shortcut.keyCode,
                binding.shortcut.carbonModifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &hotKeyRef
            )

            if let hotKeyRef {
                hotKeyRefs[binding.action] = hotKeyRef
                hotkeyLogger.info(
                    "Registered hotkey action=\(binding.action.displayName, privacy: .public)"
                )
            } else {
                hotkeyLogger.error(
                    "Failed to register hotkey action=\(binding.action.displayName, privacy: .public) status=\(status, privacy: .public)"
                )
                onDiagnosticsEvent?(
                    "hotkey_registration_failed",
                    [
                        "stage": "registerHotKey",
                        "action": binding.action.rawValue,
                        "status": String(status)
                    ]
                )
            }
        }
    }

    private func unregisterHotKeys() {
        for hotKeyRef in hotKeyRefs.values {
            UnregisterEventHotKey(hotKeyRef)
        }
        hotKeyRefs.removeAll()
    }

    private func installMonitorsIfNeeded() {
        guard globalKeyMonitor == nil else { return }

        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleAnyKeyPress(event)
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleAnyKeyPress(event)
            return event
        }
        globalKeyUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyUp) { [weak self] event in
            self?.handleKeyRelease(event)
        }
        localKeyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            self?.handleKeyRelease(event)
            return event
        }
        if globalKeyMonitor == nil || localKeyMonitor == nil {
            onDiagnosticsEvent?("hotkey_registration_failed", ["stage": "keyMonitor"])
        }
        installAppKitModifierMonitors()
    }

    private func installAppKitModifierMonitors() {
        #if DEBUG
        guard !isolated else { return }
        #endif
        if globalFlagsMonitor == nil {
            globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                self?.handleModifierFlagsChanged(event)
            }
        }
        if localFlagsMonitor == nil {
            localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                self?.handleModifierFlagsChanged(event)
                return event
            }
        }
        if globalFlagsMonitor == nil || localFlagsMonitor == nil {
            hotkeyLogger.error("Modifier monitor unavailable")
            onDiagnosticsEvent?("hotkey_registration_failed", ["stage": "modifierMonitor"])
        }
    }

    /// Called on the main thread after the permission snapshot, including
    /// return from System Settings. This observer cannot suppress an event
    /// or see letters, text, key-down or key-up events.
    func refreshModifierMonitor(accessGranted: Bool) {
        guard !desktopSuspended else { return }
        #if DEBUG
        guard !isolated else { return }
        #endif
        guard accessGranted else {
            if modifierTap != nil {
                removeModifierTap()
                finishInterruptedModifiers()
            }
            installAppKitModifierMonitors()
            return
        }
        if let tap = modifierTap, CFMachPortIsValid(tap), CGEvent.tapIsEnabled(tap: tap) { return }
        if modifierTap != nil {
            removeModifierTap()
            finishInterruptedModifiers()
        }
        let mask = CGEventMask(1) << CGEventType.flagsChanged.rawValue
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: mask, callback: { _, type, event, context in
                if let context {
                    let service = Unmanaged<HotkeyService>.fromOpaque(context).takeUnretainedValue()
                    service.handleModifierEvent(type, event: event)
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            hotkeyLogger.notice("Using AppKit for modifier shortcuts")
            installAppKitModifierMonitors()
            return
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            installAppKitModifierMonitors()
            return
        }
        modifierTap = tap
        modifierSource = source
        awaitingFirstModifier = true
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        // Keep AppKit as a second delivery route even if the port reports
        // enabled. Both sources feed the same ordered, deduplicated engine.
        hotkeyLogger.notice("Modifier shortcut listener connected")
    }

    private func handleModifierEvent(_ type: CGEventType, event: CGEvent) {
        switch type {
        case .flagsChanged:
            let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            handleModifierFlagsChanged(flags: NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue)),
                                       keyCode: code, timestamp: Double(event.timestamp) / 1_000_000_000)
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            finishInterruptedModifiers()
            if type == .tapDisabledByTimeout, let tap = modifierTap, CFMachPortIsValid(tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
                if CGEvent.tapIsEnabled(tap: tap) { return }
            }
            removeModifierTap()
            installAppKitModifierMonitors()
        default:
            break
        }
    }

    /// Workspace sleep and fast user switching can lose the entire release
    /// sequence without disabling the tap. A fresh session gets a fresh port.
    func suspendForDesktopSession() {
        guard !desktopSuspended else { return }
        desktopSuspended = true
        finishInterruptedShortcuts()
        removeModifierTap()
    }

    func resumeDesktopSession() {
        desktopSuspended = false
    }

    private func finishInterruptedShortcuts() {
        let direct = activeSideSpecificActions
        activeSideSpecificActions.removeAll()
        finishInterruptedModifiers()
        for action in direct { recognize(action, release: true, timestamp: 0) }
    }

    private func finishInterruptedModifiers() {
        releaseCheck?.invalidate()
        releaseCheck = nil
        latestModifier = nil
        let active = modifierOnlyGestureEngine.activeActions
        cancelPendingModifierOnlyActions()
        modifierOnlyGestureEngine.reset()
        activeModifierKeyCodes.removeAll()
        for action in active { recognize(action, release: true, timestamp: 0) }
    }

    private func removeModifierTap() {
        if let source = modifierSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap = modifierTap { CFMachPortInvalidate(tap) }
        modifierSource = nil
        modifierTap = nil
    }

    private func removeMonitors() {
        removeModifierTap()
        [globalKeyMonitor, localKeyMonitor, globalKeyUpMonitor, localKeyUpMonitor, globalFlagsMonitor, localFlagsMonitor].forEach { monitor in
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
        globalKeyMonitor = nil
        localKeyMonitor = nil
        globalKeyUpMonitor = nil
        localKeyUpMonitor = nil
        globalFlagsMonitor = nil
        localFlagsMonitor = nil
        modifierOnlyGestureEngine.reset()
        activeSideSpecificActions.removeAll()
        activeModifierKeyCodes.removeAll()
        cancelPendingModifierOnlyActions()
    }

    private func handleAnyKeyPress(_ event: NSEvent? = nil) {
        guard !isPaused, !desktopSuspended else { return }
        cancelPendingModifierOnlyActions()
        if let event {
            activeModifierKeyCodes = HotkeyConfiguration.updatedActiveModifierKeyCodes(
                activeModifierKeyCodes, flags: event.modifierFlags, changedKeyCode: nil
            )
            onObservedKeyEvent?(ObservedKeyEvent(keyCode: event.keyCode, modifiers: event.modifierFlags))
            handleSideSpecificKeyPress(event)
            if HotkeyAnyKeyPressPolicy.matchesManagedShortcut(
                keyCode: event.keyCode,
                modifiers: event.modifierFlags,
                activeModifierKeyCodes: activeModifierKeyCodes,
                bindings: bindings
            ) {
                return
            }
        }
        onAnyKeyPress?()
    }

    private func handleSideSpecificKeyPress(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift, .function])
        for binding in bindings
            where binding.isEnabled &&
            binding.shortcut.requiresSpecificModifierSides &&
            !binding.shortcut.isModifierOnly &&
            binding.shortcut.matches(
                keyCode: event.keyCode,
                modifiers: flags,
                activeModifierKeyCodes: activeModifierKeyCodes
            ) {
            let action = binding.action
            guard !activeSideSpecificActions.contains(action) else { continue }
            activeSideSpecificActions.insert(action)
            hotkeyLogger.info("Side-specific hotkey pressed action=\(action.displayName, privacy: .public)")
            recognize(action, release: false, timestamp: event.timestamp)
        }
    }

    private func handleKeyRelease(_ event: NSEvent) {
        guard !isPaused, !desktopSuspended else { return }

        for action in Array(activeSideSpecificActions) {
            guard let binding = bindings.first(where: { $0.action == action }),
                  binding.shortcut.keyCode == UInt32(event.keyCode) else {
                continue
            }
            activeSideSpecificActions.remove(action)
            hotkeyLogger.info("Side-specific hotkey released action=\(action.displayName, privacy: .public)")
            recognize(action, release: true, timestamp: event.timestamp)
        }
    }

    private func handleModifierFlagsChanged(_ event: NSEvent) {
        handleModifierFlagsChanged(flags: event.modifierFlags, keyCode: event.keyCode, timestamp: event.timestamp)
    }

    private func handleModifierFlagsChanged(flags rawFlags: NSEvent.ModifierFlags, keyCode: UInt16,
                                           timestamp: TimeInterval) {
        guard !isPaused, !desktopSuspended else { return }
        // CGEvent timestamps are nanoseconds since boot. AppKit presents
        // the same instant in seconds. A late copy of a press must not
        // restart a released hold, or count as the next tap in a double press.
        if timestamp > 0, timestamp.isFinite {
            if let previous = latestModifier {
                let delta = timestamp - previous.time
                if delta < -0.000_001 { return }
                if abs(delta) <= 0.000_001, previous.key == keyCode, previous.flags == rawFlags { return }
            }
            latestModifier = (timestamp, keyCode, rawFlags)
        }
        if awaitingFirstModifier {
            awaitingFirstModifier = false
            hotkeyLogger.notice("Modifier shortcut listener receiving events")
        }
        let flags = rawFlags.intersection([.command, .option, .control, .shift, .function])
        activeModifierKeyCodes = HotkeyConfiguration.updatedActiveModifierKeyCodes(
            activeModifierKeyCodes, flags: rawFlags, changedKeyCode: keyCode
        )

        // Surface a side mismatch only for a complete saved chord. Never
        // treat the opposite side as consent to start recording.
        let carbon = HotkeyConfiguration.carbonModifiers(for: flags)
        if carbon != 0 {
            let candidates = bindings.filter {
                $0.isEnabled && $0.shortcut.isModifierOnly && $0.shortcut.carbonModifiers == carbon
            }
            if !candidates.contains(where: {
                $0.shortcut.matches(modifiers: flags, activeModifierKeyCodes: activeModifierKeyCodes)
            }) {
                for candidate in candidates where candidate.shortcut.requiresSpecificModifierSides
                    && activeModifierKeyCodes.count >= candidate.shortcut.sidedModifierKeyCodes.count {
                    onShortcutReceipt?(candidate.action, .otherSide)
                }
            }
        }

        let effects = modifierOnlyGestureEngine.flagsChanged(
            bindings: bindings,
            flags: flags,
            activeModifierKeyCodes: activeModifierKeyCodes,
            releasedKeyCode: keyCode
        )
        applyModifierOnlyEffects(effects, timestamp: timestamp)
    }

    // There is no idle polling. Check only while a hold is active or an
    // interrupted chord is waiting to clear. Ordinary keys are never queried.
    private func updateReleaseCheck() {
        guard readHeldModifiers != nil, !isPaused,
              !modifierOnlyGestureEngine.activeActions.isEmpty || !modifierOnlyGestureEngine.blockedActions.isEmpty
        else {
            releaseCheck?.invalidate()
            releaseCheck = nil
            return
        }
        guard releaseCheck == nil else { return }
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            self?.reconcileHeldModifiers()
        }
        timer.tolerance = 0.02
        releaseCheck = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func reconcileHeldModifiers() {
        guard let raw = readHeldModifiers?(), !isPaused else { return }
        let current = HotkeyConfiguration.updatedActiveModifierKeyCodes(
            activeModifierKeyCodes, flags: raw, changedKeyCode: nil
        )
        let effects = modifierOnlyGestureEngine.reconcileHeldKeys(
            bindings: bindings, flags: raw, activeModifierKeyCodes: current
        )
        applyModifierOnlyEffects(effects, timestamp: 0)
    }

    private func applyModifierOnlyEffects(_ effects: [ModifierOnlyGestureEffect], timestamp: TimeInterval) {
        defer { updateReleaseCheck() }
        // A short tap can cancel the scheduled hold and immediately emit
        // a press in this same batch. Attribute it to the original key-down.
        var cancelledPresses = [HotkeyAction: TimeInterval]()
        for effect in effects {
            switch effect {
            case let .schedule(action):
                let id = UUID()
                let workItem = DispatchWorkItem { [weak self] in
                    guard let self, !self.isPaused,
                          self.pendingModifierOnlyWorkItems[action]?.id == id else { return }
                    // A lost release during the hold delay must not open the microphone.
                    self.reconcileHeldModifiers()
                    guard self.pendingModifierOnlyWorkItems[action]?.id == id else { return }
                    self.pendingModifierOnlyWorkItems[action] = nil
                    guard self.modifierOnlyGestureEngine.activationDelayElapsed(for: action) != nil else { return }
                    self.updateReleaseCheck()
                    hotkeyLogger.info("Modifier-only hotkey pressed action=\(action.displayName, privacy: .public)")
                    self.recognize(action, release: false, timestamp: timestamp)
                }
                pendingModifierOnlyWorkItems[action]?.work.cancel()
                pendingModifierOnlyWorkItems[action] = PendingModifier(id: id, pressedAt: timestamp, work: workItem)
                let delay = ModifierOnlyActivationTiming.delay(for: action, bindings: bindings)
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
            case let .cancelScheduled(action):
                if let pending = pendingModifierOnlyWorkItems.removeValue(forKey: action) {
                    pending.work.cancel()
                    cancelledPresses[action] = pending.pressedAt
                }
            case let .quickTap(action):
                onShortcutReceipt?(action, .tapped)
                onQuickTap?(action)
            case let .doublePress(action):
                onShortcutReceipt?(action, .locked)
                onDoublePress?(action)
            case let .press(action):
                if action != .holdToTalk {
                    cancelPendingModifierOnlyActions()
                }
                recognize(action, release: false, timestamp: cancelledPresses[action] ?? timestamp)
            case let .release(action):
                if action != .holdToTalk {
                    cancelPendingModifierOnlyActions()
                }
                hotkeyLogger.info("Modifier-only hotkey released action=\(action.displayName, privacy: .public)")
                recognize(action, release: true, timestamp: timestamp)
            }
        }
    }

    private func cancelPendingModifierOnlyActions() {
        for pending in pendingModifierOnlyWorkItems.values {
            pending.work.cancel()
        }
        pendingModifierOnlyWorkItems.removeAll()
        modifierOnlyGestureEngine.cancelPending()
    }

}

private extension HotkeyAction {
    var supportsHoldAndLockGesture: Bool {
        self == .holdToTalk || self == .scribe
    }

    var eventHotKeyID: UInt32 {
        switch self {
        case .holdToTalk:
            return 1
        case .tapToStartStop:
            return 2
        case .scribe:
            return 3
        }
    }

    init?(eventHotKeyID: UInt32) {
        switch eventHotKeyID {
        case 1:
            self = .holdToTalk
        case 2:
            self = .tapToStartStop
        case 3:
            self = .scribe
        default:
            return nil
        }
    }
}
