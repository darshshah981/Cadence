import AppKit
import ApplicationServices
import Foundation
@testable import Cadence

private enum StudyFailure: String, Error {
    case setup, identity, focus, changedField, unsafeRoute, unexpectedKey, readback, sibling
}

/// Reject an unqualified route before the first event. The study never
/// substitutes its own poster, changes a delivery mode or sends a retry.
@MainActor
private final class StudyWriter: TextInsertionServing {
    let application: NSRunningApplication
    let field: AXUIElement
    let expected: String
    let before: String
    private(set) var attempts = 0
    private let production = TextInsertionService()

    init(_ application: NSRunningApplication, _ field: AXUIElement, _ expected: String, _ before: String) {
        self.application = application
        self.field = field
        self.expected = expected
        self.before = before
    }

    func insert(_ text: String) async throws { throw StudyFailure.unsafeRoute }
    func pressReturn(into capture: ApplicationTargetCapture, whileCurrent: @MainActor () -> Bool) async throws { throw StudyFailure.unexpectedKey }

    func insert(_ text: String, into capture: ApplicationTargetCapture, mode: UnicodeDeliveryMode,
                checkingContinuation: @MainActor (_ postedUTF16Count: Int) async throws -> Void) async throws {
        guard attempts == 0, expected.utf8.elementsEqual(text.utf8),
              VerifiedTextDestination.supports(capture.process.bundleIdentifier, mode: mode),
              capture.process.processIdentifier == application.processIdentifier,
              capture.process.bundleIdentifier == application.bundleIdentifier,
              capture.process.launchDate == application.launchDate, application.launchDate != nil,
              capture.process.bundleURL == application.bundleURL?.standardizedFileURL.resolvingSymlinksInPath()
        else { throw StudyFailure.unsafeRoute }
        try StableStudy.requireFocus(application, field)
        guard StableStudy.equals(field, before) else { throw StudyFailure.changedField }
        attempts += 1
        try await production.insert(text, into: capture, mode: mode, checkingContinuation: checkingContinuation)
    }
}

@main @MainActor
private enum StableStudy {
    static func attr(_ element: AXUIElement, _ key: String) -> AnyObject? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
        return result
    }

    static func equals(_ field: AXUIElement, _ expected: String) -> Bool {
        guard let value = attr(field, kAXValueAttribute) as? String else { return false }
        return value.utf8.elementsEqual(expected.utf8)
    }

    static func requireFocus(_ app: NSRunningApplication, _ field: AXUIElement) throws {
        let pid = app.processIdentifier
        var owner: pid_t = 0
        guard !app.isTerminated, NSWorkspace.shared.frontmostApplication == app,
              AXUIElementGetPid(field, &owner) == .success, owner == pid,
              let focus = attr(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute),
              CFGetTypeID(focus) == AXUIElementGetTypeID(), CFEqual(focus, field),
              NSWorkspace.shared.frontmostApplication == app else { throw StudyFailure.focus }
    }

    static func message(_ id: Int, multiline: Bool, empty: Bool) -> String {
        let prefix = (empty ? "" : " ") + String(format: "[S%04d] ", id)
        let cases = ["Move the review to Friday.",
                     "Café 🌿 東京 and नमस्ते.",
                     "Run build --format=json on v2.4.",
                     multiline ? "One item.\nNext item." : "One item, then the next."]
        return prefix + cases[(id - 1) % cases.count]
    }

    static func exercise(_ app: NSRunningApplication, _ field: AXUIElement, role: String,
                         initial: String, ids: ClosedRange<Int>, multiline: Bool) async throws -> String {
        var expected = initial
        try requireFocus(app, field)
        guard equals(field, expected) else { throw StudyFailure.changedField }
        var successes = 0
        for id in ids {
            let text = message(id, multiline: multiline, empty: expected.isEmpty)
            let candidate = expected + text
            let writer = StudyWriter(app, field, text, expected)
            let service = ScribeContextService(reader: SystemScribeAccessibilityReader(),
                                               processAuthority: RuntimeApplicationProcessAuthority(),
                                               textInsertion: writer)
            defer { service.discardPreparedTarget() }
            let began = DispatchTime.now().uptimeNanoseconds
            var phase = "admission"
            var outcome = "incomplete"
            var observed: UInt64 = 0
            var accepted = false
            var reason = "none"
            defer {
                print("trial=\(id) role=\(role) outcome=\(outcome) stage=\(phase) attempts=\(writer.attempts) accepted=\(accepted) readback_ns=\(observed) reason=\(reason)")
            }
            try requireFocus(app, field)
            guard equals(field, expected) else { throw StudyFailure.changedField }
            do {
                phase = "prepare"
                try await service.prepareTarget()
                phase = "capture"
                let capture = try service.capture()
                defer { service.clear(capture) }
                guard capture.target.processIdentifier == app.processIdentifier else { throw StudyFailure.identity }
                phase = "delivery"
                accepted = try await service.insert(text, for: capture)
                if !accepted { reason = "declined" }
            } catch let failure as StudyFailure {
                reason = failure.rawValue
                throw failure
            } catch {
                // The product may have declined or stopped after an event.
                // Read back only the owned field. Never retry a scored ID.
                if let context = error as? ScribeContextError { reason = context.rawValue }
                else if error is GuardedTextInsertionError { reason = "interrupted" }
                else if error is ApplicationTargetAuthorityError { reason = "targetChanged" }
                else { reason = "system" }
                accepted = false
            }
            let stopped = phase
            phase = "readback"
            for _ in 0..<100 {
                try requireFocus(app, field)
                if equals(field, candidate) {
                    observed = DispatchTime.now().uptimeNanoseconds - began
                    break
                }
                if writer.attempts == 0 { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            try await Task.sleep(for: .milliseconds(30))
            try requireFocus(app, field)
            if equals(field, candidate) {
                guard writer.attempts == 1, observed > 0 else { throw StudyFailure.readback }
                expected = candidate
                outcome = accepted ? "exact" : "uncertain"
                if accepted { successes += 1 }
            } else if equals(field, expected) {
                outcome = writer.attempts == 0 && !accepted ? "abstained" : "missing"
            } else {
                outcome = "mismatch"
                throw StudyFailure.readback
            }
            phase = stopped
        }
        try await Task.sleep(for: .milliseconds(150))
        try requireFocus(app, field)
        guard equals(field, expected) else { throw StudyFailure.readback }
        print("block=\(role) count=\(ids.count) exact=\(successes) settled=true")
        return expected
    }

    #if TEXTEDIT_STUDY
    static func native(_ app: NSRunningApplication, _ document: URL, _ sibling: URL) async throws {
        typealias Editor = ComposeTextEditSurfaceProbe
        let other = try await Editor.waitForOwnedEditor(app: app, document: sibling)
        let field = try await Editor.waitForOwnedEditor(app: app, document: document)
        let header = Editor.initialText
        guard !CFEqual(other, field), equals(other, header), equals(field, header) else { throw StudyFailure.identity }
        var caret = CFRange(location: header.utf16.count, length: 0)
        guard let point = AXValueCreate(.cfRange, &caret),
              AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, point) == .success
        else { throw StudyFailure.setup }
        let expected = try await exercise(app, field, role: "native", initial: header, ids: 1...400, multiline: true)
        guard equals(field, expected), equals(other, header) else { throw StudyFailure.sibling }
        print("checked_fields=2 sibling_unchanged=true")
    }

    static func textEdit() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).resolvingSymlinksInPath()
            .appendingPathComponent("cadence-stable-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let second = root.appendingPathComponent("Second", isDirectory: true)
        try fm.createDirectory(at: second, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let doc = root.appendingPathComponent("Synthetic.txt")
        let sibling = second.appendingPathComponent("Synthetic.txt")
        let header = ComposeTextEditSurfaceProbe.initialText
        for url in [doc, sibling] { try Data(header.utf8).write(to: url, options: .withoutOverwriting) }
        try await ComposeTextEditSurfaceProbe.run(documentURL: doc, operation: native)
        // Closed by the fixture owner. Never delete paths on a failed run.
        guard doc.resolvingSymlinksInPath().path == doc.path,
              sibling.resolvingSymlinksInPath().path == sibling.path else { throw StudyFailure.sibling }
        for item in [doc, sibling] {
            let info = try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink == false else { throw StudyFailure.sibling }
        }
        let saved = try String(contentsOf: doc, encoding: .utf8)
        let synthetic = header + (1...400).map { message($0, multiline: true, empty: false) }.joined()
        guard try String(contentsOf: sibling, encoding: .utf8) == header,
              synthetic.utf8.starts(with: saved.utf8), saved.utf8.starts(with: header.utf8)
        else { throw StudyFailure.sibling }
        try fm.removeItem(at: doc)
        try fm.removeItem(at: sibling)
        for folder in [second, root] {
            guard try fm.contentsOfDirectory(atPath: folder.path).isEmpty else { throw StudyFailure.sibling }
            try fm.removeItem(at: folder)
        }
        print("closed_own_process=true disposable_documents_removed=true")
    }
    #else
    static func browser(_ app: NSRunningApplication, _ prefix: String) async throws {
        let names = ["generic", "diff", "editor"]
        let roles = ["input", "textarea", "editable"]
        let base: Int
        switch app.bundleIdentifier {
        case "com.google.Chrome": base = 401
        case "com.google.Chrome.beta": base = 701
        default: throw StudyFailure.identity
        }
        _ = AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier),
                                       "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let checks = names + ["search", "settings"]
        var fields: [String: AXUIElement] = [:]
        for _ in 0..<20 {
            guard HostProbe.active(app) else { throw StudyFailure.focus }
            fields = HostProbe.browserFields(in: app, prefix: prefix)
            if checks.allSatisfy({ fields[$0] != nil }) { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        guard checks.allSatisfy({ fields[$0] != nil }) else { throw StudyFailure.setup }
        var values = Dictionary(uniqueKeysWithValues: checks.map { ($0, "") })
        func checkFields() throws {
            guard HostProbe.active(app) else { throw StudyFailure.focus }
            for (name, expected) in values {
                guard let field = fields[name], HostProbe.belongs(field, to: app.processIdentifier),
                      equals(field, expected) else { throw StudyFailure.sibling }
            }
        }
        try checkFields()
        for (index, name) in names.enumerated() {
            guard HostProbe.active(app), let field = fields[name] else { throw StudyFailure.focus }
            _ = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            try await Task.sleep(for: .milliseconds(220))
            try requireFocus(app, field)
            let start = base + 100 * index
            values[name] = try await exercise(app, field, role: roles[index], initial: "",
                                              ids: start...(start + 99), multiline: name == "diff")
            try checkFields()
        }
        print("checked_fields=5 sibling_unchanged=true")
    }
    #endif

    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let args = CommandLine.arguments
        guard args.count == 3, args[2] == "--allow-desktop-focus", AXIsProcessTrusted(),
              !NSWorkspace.shared.isVoiceOverEnabled,
              let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session["kCGSSessionOnConsoleKey"] as? Int == 1,
              session["kCGSessionLoginDoneKey"] as? Int == 1,
              session["CGSSessionScreenIsLocked"] as? Bool != true else {
            print("study=blocked")
            exit(3)
        }
        do {
            #if TEXTEDIT_STUDY
            guard args[1] == "--textedit" else { throw StudyFailure.setup }
            try await textEdit()
            #else
            guard ["--chrome", "--chrome-beta"].contains(args[1]) else { throw StudyFailure.setup }
            try await HostProbe.run(args[1], exercise: browser)
            #endif
            print("study=complete")
        } catch {
            let reason = (error as? StudyFailure)?.rawValue ?? "host"
            print("study=stopped reason=\(reason)")
            exit(1)
        }
    }
}
