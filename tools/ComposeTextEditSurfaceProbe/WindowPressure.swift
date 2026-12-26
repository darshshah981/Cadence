import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
@testable import Cadence

extension ComposeTextEditSurfaceProbe {
    /// A no-content stress check. Only command shortcuts are posted, always to
    /// the newly launched TextEdit PID and only while its fixture has focus.
    @MainActor
    static func verifyWindowPressure(document: URL, sibling: URL, pressure: Bool) async throws {
        let fm = FileManager.default
        let root = document.deletingLastPathComponent()
        let generated = root.appendingPathComponent("Pressure-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: generated, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var files = [document, sibling]
        for slot in 3..<(pressure ? 18 : 3) {
            let url = generated.appendingPathComponent("Slot-\(slot).txt")
            try Data(initialText.utf8).write(to: url, options: .withoutOverwriting)
            files.append(url)
        }

        let adapter = ScribeTextEditDocumentIdentityAdapter()
        func launch(_ urls: [URL]) async throws -> NSRunningApplication {
            let bundle = ScribeTextEditDocumentIdentityAdapter.bundleIdentifier
            let previous = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundle).map(\.processIdentifier))
            let options = NSWorkspace.OpenConfiguration()
            options.createsNewApplicationInstance = true
            options.activates = true
            options.arguments = ["-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO",
                                 "-AppleWindowTabbingMode", "manual"]
            let app = try await NSWorkspace.shared.open(urls, withApplicationAt: applicationURL, configuration: options)
            guard !previous.contains(app.processIdentifier), app.bundleIdentifier == bundle,
                  app.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() == applicationURL else {
                throw Failure.wrongApplication
            }
            return app
        }
        let first = try await launch(files)
        let previous: ScribeConversationActionBinding
        do {
            previous = try await exercisePressure(app: first, files: files, adapter: adapter)
        } catch {
            if !(await closeOwnedInstance(first, documents: files)) { print("fixture_closed=false") }
            throw error
        }
        guard await closeOwnedInstance(first, documents: files) else { throw Failure.cleanup }
        stage = "relaunch"
        let reopened = try await launch([document, sibling])
        do {
            let editor = try await waitForOwnedEditor(app: reopened, document: document)
            let process = try RuntimeApplicationProcessAuthority().capture(
                processIdentifier: reopened.processIdentifier,
                expectedBundleIdentifier: ScribeTextEditDocumentIdentityAdapter.bundleIdentifier
            ).identity
            guard process != previous.process, adapter.evidence(for: previous) == nil,
                  !adapter.isSelectedInHost(previous),
                  let current = adapter.captureBinding(actionID: UUID(), process: process),
                  current.windowIncarnation != previous.windowIncarnation,
                  let newIdentity = adapter.evidence(for: current)?.conversationID,
                  newIdentity == SystemScribeTextEditDocumentIdentityReader.stableDocumentID(
                    documentURLString: document.absoluteString),
                  text(kAXValueAttribute as CFString, from: editor) == initialText else { throw Failure.wrongDocument }
        } catch {
            if !(await closeOwnedInstance(reopened, documents: [document, sibling])) { print("fixture_closed=false") }
            throw error
        }
        guard await closeOwnedInstance(reopened, documents: [document, sibling]) else { throw Failure.cleanup }
        for url in files.dropFirst(2) {
            guard try Data(contentsOf: url) == Data(initialText.utf8) else { throw Failure.wrongDocument }
            try fm.removeItem(at: url)
        }
        if try fm.contentsOfDirectory(atPath: generated.path).isEmpty { try fm.removeItem(at: generated) }
    }

    @MainActor
    private static func exercisePressure(
        app: NSRunningApplication, files: [URL], adapter: ScribeTextEditDocumentIdentityAdapter
    ) async throws -> ScribeConversationActionBinding {
        let process = try RuntimeApplicationProcessAuthority().capture(
            processIdentifier: app.processIdentifier,
            expectedBundleIdentifier: ScribeTextEditDocumentIdentityAdapter.bundleIdentifier
        ).identity
        let application = AXUIElementCreateApplication(app.processIdentifier)
        func windows() -> [AXUIElement] {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value) == .success
            else { return [] }
            return value as? [AXUIElement] ?? []
        }
        func ownedURL(_ window: AXUIElement) -> URL? {
            guard let raw = text(kAXDocumentAttribute as CFString, from: window),
                  let url = URL(string: raw)?.standardizedFileURL.resolvingSymlinksInPath(),
                  files.contains(url) else { return nil }
            return url
        }
        func fresh() -> ScribeConversationActionBinding? {
            adapter.captureBinding(actionID: UUID(), process: process)
        }
        func requireOwnedFocus() throws {
            guard !app.isTerminated, app.isActive, NSWorkspace.shared.frontmostApplication == app,
                  let focused = element(kAXFocusedWindowAttribute as CFString, from: application),
                  ownedURL(focused) != nil else { throw Failure.wrongApplication }
        }
        func shortcut(_ key: CGKeyCode, flags: CGEventFlags) async throws {
            try requireOwnedFocus()
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else {
                    throw Failure.documentSwitch
                }
                event.flags = flags
                event.postToPid(app.processIdentifier)
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        func select(_ index: Int) async throws -> AXUIElement {
            let editor = try await waitForOwnedEditor(app: app, document: files[index])
            guard text(kAXValueAttribute as CFString, from: editor) == initialText,
                  let window = element(kAXWindowAttribute as CFString, from: editor),
                  ownedURL(window) == files[index] else { throw Failure.noFocusedEditor }
            return window
        }
        func milliseconds(_ start: UInt64) -> Double {
            Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        }
        stage = "opening"
        for _ in 0..<120 {
            let open = windows()
            if open.count == files.count && Set(open.compactMap(ownedURL)) == Set(files) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let open = windows()
        guard open.count == files.count, Set(open.compactMap(ownedURL)) == Set(files) else {
            print("visible_count=\(open.count)")
            throw Failure.documentSwitch
        }
        var bindings = [ScribeConversationActionBinding]()
        var observed = Set<ScribeConversationStableID>()
        var timings = [Double]()
        for slot in 0..<min(files.count, 16) {
            stage = "binding-\(slot + 1)"
            _ = try await select(slot)
            let start = DispatchTime.now().uptimeNanoseconds
            guard let binding = fresh(), let identity = adapter.evidence(for: binding)?.conversationID,
                  adapter.isSelectedInHost(binding) else { throw Failure.identityRejected }
            timings.append(milliseconds(start))
            guard observed.insert(identity).inserted,
                  identity == SystemScribeTextEditDocumentIdentityReader.stableDocumentID(
                    documentURLString: files[slot].absoluteString),
                  bindings.allSatisfy({ !adapter.isSelectedInHost($0) }) else { throw Failure.wrongDocument }
            bindings.append(binding)
        }
        if files.count == 17 {
            stage = "overflow"
            _ = try await select(16)
            let start = DispatchTime.now().uptimeNanoseconds
            guard fresh() == nil else { throw Failure.identityRejected }
            print(String(format: "bindings=16 overflow=refused median_ms=%.2f maximum_ms=%.2f refusal_ms=%.2f",
                         timings.sorted()[7], timings.max()!, milliseconds(start)))
        }
        let first = bindings[0]
        let firstWindow = try await select(0)
        guard fresh()?.windowIncarnation == first.windowIncarnation else { throw Failure.wrongDocument }

        stage = "minimized"
        guard AXUIElementSetAttributeValue(firstWindow, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
        else { throw Failure.documentSwitch }
        try await Task.sleep(for: .milliseconds(600))
        let selectedWhenMinimized = adapter.isSelectedInHost(first)
        guard AXUIElementSetAttributeValue(firstWindow, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success
        else { throw Failure.documentSwitch }
        guard !selectedWhenMinimized else { throw Failure.wrongDocument }
        _ = try await select(0)
        guard fresh()?.windowIncarnation == first.windowIncarnation else { throw Failure.identityRejected }
        print("minimized_refused=true restored=true")

        stage = "find"
        try await shortcut(3, flags: .maskCommand)
        guard let field = element(kAXFocusedUIElementAttribute as CFString, from: application),
              text(kAXRoleAttribute as CFString, from: field) == "AXTextField",
              fresh() == nil, !adapter.isSelectedInHost(first) else { throw Failure.wrongDocument }
        try await shortcut(53, flags: [])
        _ = try await select(0)
        guard adapter.isSelectedInHost(first) else { throw Failure.noFocusedEditor }
        print("find_refused=true returned=true")

        stage = "reviewFocus"
        let local = NSApplication.shared
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 210, height: 52),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let button = NSButton(title: "Review synthetic draft", target: nil, action: nil)
        button.frame = NSRect(x: 12, y: 10, width: 186, height: 32)
        panel.contentView?.addSubview(button)
        panel.center()
        defer { panel.orderOut(nil) }
        func focusControl() async throws {
            panel.makeKeyAndOrderFront(nil)
            local.activate(ignoringOtherApps: true)
            panel.orderFrontRegardless()
            _ = panel.makeFirstResponder(button)
            for _ in 0..<50 {
                if local.isActive && panel.isKeyWindow && !app.isActive { return }
                try await Task.sleep(for: .milliseconds(30))
            }
            print("control_active=\(local.isActive) control_key=\(panel.isKeyWindow) editor_active=\(app.isActive)")
            throw Failure.documentSwitch
        }
        try await focusControl()
        guard adapter.isSelectedInHost(first), fresh() == nil else { throw Failure.wrongDocument }
        stage = "reviewBackgroundWindow"
        guard let other = windows().first(where: { ownedURL($0) == files[1] }),
              AXUIElementSetAttributeValue(other, kAXMainAttribute as CFString, kCFBooleanTrue) == .success else {
            throw Failure.documentSwitch
        }
        try await Task.sleep(for: .milliseconds(200))
        stage = "controlAfterSwitch"
        try await focusControl()
        guard !adapter.isSelectedInHost(first), adapter.isSelectedInHost(bindings[1]) else { throw Failure.wrongDocument }
        // This explicit return from our own key panel is the only place a
        // running TextEdit process needs an activation request.
        guard local.isActive, panel.isKeyWindow,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        else { throw Failure.documentSwitch }
        panel.orderOut(nil)
        if !app.isActive { _ = app.activate() }
        _ = try await select(0)
        guard adapter.isSelectedInHost(first) else { throw Failure.noFocusedEditor }
        print("review_control=true switched_document_refused=true original_restored=true")

        stage = "timeout"
        try requireOwnedFocus()
        guard windows().count == files.count, Set(windows().compactMap(ownedURL)) == Set(files),
              app.processIdentifier == process.processIdentifier, app.launchDate == process.launchDate else {
            throw Failure.wrongApplication
        }
        // Scope the deliberate AX timeout to this new fixture. Always resume
        // before throwing, requesting cleanup or interacting with another app.
        let duration: Double
        let refused: Bool
        do {
            guard kill(app.processIdentifier, SIGSTOP) == 0 else { throw Failure.documentSwitch }
            defer { _ = kill(app.processIdentifier, SIGCONT) }
            let paused = DispatchTime.now().uptimeNanoseconds
            refused = fresh() == nil && adapter.evidence(for: first) == nil && !adapter.isSelectedInHost(first)
            duration = milliseconds(paused)
        }
        guard refused else { throw Failure.identityRejected }
        try await Task.sleep(for: .milliseconds(250))
        _ = try await select(0)
        guard fresh()?.windowIncarnation == first.windowIncarnation else { throw Failure.identityRejected }
        print(String(format: "unresponsive_refused=true three_calls_ms=%.2f recovered=true", duration))

        if files.count == 17 {
            stage = "replacement"
            _ = try await select(15)
            let replaced = bindings[15]
            guard let old = adapter.evidence(for: replaced)?.conversationID else { throw Failure.identityRejected }
            try Data(initialText.utf8).write(to: files[15], options: .atomic)
            guard let changed = SystemScribeTextEditDocumentIdentityReader.stableDocumentID(
                documentURLString: files[15].absoluteString), old != changed,
                  adapter.evidence(for: replaced) == nil, !adapter.isSelectedInHost(replaced) else {
                throw Failure.wrongDocument
            }
            try await Task.sleep(for: .milliseconds(250))
            guard adapter.evidence(for: replaced) == nil, fresh() == nil else { throw Failure.wrongDocument }
            print("replacement_refused=true old_binding_retired=true")

            stage = "reuse"
            let retiring = try await select(14)
            guard let close = element(kAXCloseButtonAttribute as CFString, from: retiring),
                  AXUIElementPerformAction(close, kAXPressAction as CFString) == .success else { throw Failure.cleanup }
            try await Task.sleep(for: .milliseconds(350))
            _ = try await select(16)
            guard let promoted = fresh(), let identity = adapter.evidence(for: promoted)?.conversationID,
                  identity == SystemScribeTextEditDocumentIdentityReader.stableDocumentID(
                    documentURLString: files[16].absoluteString),
                  adapter.evidence(for: bindings[14]) == nil,
                  !bindings.contains(where: { $0.windowIncarnation == promoted.windowIncarnation }) else {
                throw Failure.identityRejected
            }
            print("closed_slot_reused=true stale_editor_refused=true")

        }
        stage = "tabs"
        _ = try await select(0)
        try requireOwnedFocus()
        func children(_ element: AXUIElement) -> [AXUIElement] {
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &raw) == .success else { return [] }
            return raw as? [AXUIElement] ?? []
        }
        guard let menu = element(kAXMenuBarAttribute as CFString, from: application),
              let windowItem = children(menu).first(where: { text(kAXTitleAttribute as CFString, from: $0) == "Window" }),
              let submenu = children(windowItem).first,
              let merge = children(submenu).first(where: { text(kAXTitleAttribute as CFString, from: $0) == "Merge All Windows" }),
              AXUIElementPerformAction(merge, kAXPressAction as CFString) == .success else {
            throw Failure.documentSwitch
        }
        try await Task.sleep(for: .milliseconds(650))
        guard let before = element(kAXFocusedWindowAttribute as CFString, from: application),
              let beforeURL = ownedURL(before) else { throw Failure.noFocusedEditor }
        try await shortcut(48, flags: .maskControl)
        guard let after = element(kAXFocusedWindowAttribute as CFString, from: application),
              let afterURL = ownedURL(after), beforeURL != afterURL, let slot = files.firstIndex(of: afterURL) else {
            throw Failure.documentSwitch
        }
        for (index, binding) in bindings.enumerated() where index != slot {
            guard !adapter.isSelectedInHost(binding) else { throw Failure.wrongDocument }
        }
        if let now = fresh() {
            guard let id = adapter.evidence(for: now)?.conversationID,
                  id == SystemScribeTextEditDocumentIdentityReader.stableDocumentID(documentURLString: afterURL.absoluteString)
            else { throw Failure.wrongDocument }
            print("tab_switched=true wrong_document=false tab_available=true")
        } else {
            print("tab_switched=true wrong_document=false tab_available=false")
        }
        return first
    }
}
