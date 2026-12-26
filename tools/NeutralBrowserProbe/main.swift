import AppKit
import ApplicationServices
import Foundation
@testable import Cadence

enum ProbeFailure: String, Error {
    case preflight, noHost, launch, ownership, activation, noFields, focus, wrongField
    case missingSignature, nonNeutral, leakedSecure, unsecuredRole, read, termination, scope
}

#if !CADENCE_STABLE_EDITOR_STUDY
@main
#endif
@MainActor
struct HostProbe {
    // Scan only windows of a new profile. Each synthetic DOM control has a
    // launch-specific name. Never read page content to find a target.
    static func attr(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func belongs(_ element: AXUIElement, to pid: pid_t) -> Bool {
        var owner: pid_t = 0
        return AXUIElementGetPid(element, &owner) == .success && owner == pid
    }

    static func pause(_ millis: Int) async {
        try? await Task.sleep(for: .milliseconds(millis))
    }

    static func active(_ host: NSRunningApplication) -> Bool {
        !host.isTerminated && NSWorkspace.shared.frontmostApplication?.processIdentifier == host.processIdentifier
    }

    static func getFocus(_ host: NSRunningApplication) -> AXUIElement? {
        let pid = host.processIdentifier
        guard active(host), let focused = attr(AXUIElementCreateApplication(pid), "AXFocusedUIElement"),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let item = focused as! AXUIElement
        return belongs(item, to: pid) ? item : nil
    }

    static func check(_ host: NSRunningApplication, _ field: AXUIElement,
                      kind: String, secure: Bool = false, unsupported: Bool = false) throws {
        guard let focused = getFocus(host), CFEqual(focused, field),
              let url = host.bundleURL, let bundle = Bundle(url: url),
              let bundleID = host.bundleIdentifier, bundle.bundleIdentifier == bundleID else { throw ProbeFailure.ownership }
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let descriptor = InstalledApplicationDescriptor(
            bundleURL: url, bundleIdentifier: bundleID, displayName: host.localizedName ?? "Browser",
            version: version, build: build, isInstalled: true, isRunning: true
        )
        let pid = host.processIdentifier
        let process = ApplicationProcessIdentity(processIdentifier: pid, bundleIdentifier: bundleID,
                                                bundleURL: url, incarnation: UUID(), launchDate: host.launchDate)
        let capture = ApplicationTargetCapture(process: process, identityRevision: 1, captureRevision: 1,
                                               source: .dictation)
        let capability = SystemDictationTargetCapabilityService()
        let assessment = capability.assessFocusedElement(for: capture)
        let reader = SystemScribeAccessibilityReader()
        defer { reader.clearPinnedTarget() }
        guard active(host) else { throw ProbeFailure.activation }
        try reader.pinFocusedTarget()
        if secure {
            guard case .secure = capability.inspectField(for: capture),
                  assessment == .notEditable(.secureTextRole) else { throw ProbeFailure.unsecuredRole }
            for pinned in [true, false] {
                do {
                    _ = try pinned ? reader.readPinnedSnapshot() : reader.readCurrentFocusSnapshot()
                    throw ProbeFailure.leakedSecure
                } catch ScribeContextError.secureField { }
            }
            guard let current = getFocus(host), CFEqual(current, field) else { throw ProbeFailure.focus }
            print("fixture=\(kind) secure_rejected=true readers=2 capability=blocked")
            return
        }
        let snapshot = try reader.readPinnedSnapshot()
        guard let signature = snapshot.recognitionSignature,
              snapshot.target.processIdentifier == pid, snapshot.target.bundleIdentifier == bundleID,
              snapshot == (try reader.readCurrentFocusSnapshot()),
              let current = getFocus(host), CFEqual(current, field),
              attr(field, "AXRole") as? String == signature.role else { throw ProbeFailure.missingSignature }
        guard signature.identifierAncestry.isEmpty else { throw ProbeFailure.read }
        let environment = WritingEnvironmentRecognizer().recognize(target: snapshot.target, signature: signature)
        let guidance = ScribeGuidanceResolver.resolve(
            application: .exact(descriptor), adaptationEnabled: true, configurationLoadResult: .absent,
            presetState: .valid(.generalNeutral), targetSignature: signature
        )
        guard environment == .global, guidance.familyID == .general else { throw ProbeFailure.nonNeutral }
        if unsupported, case .editable = assessment { throw ProbeFailure.wrongField }
        let safeRoles = ["AXTextArea", "AXTextField", "AXGroup", "AXButton", "AXWebArea", "AXComboBox", "AXUnknown"]
        let role = safeRoles.first(where: { $0 == signature.role }) ?? "other"
        print("fixture=\(kind) role=\(role) recognition=neutral guidance=general capability=\(assessment.reason.rawValue)")
    }

    static func verifyDelivery(_ host: NSRunningApplication, field: AXUIElement, kind: String) async throws {
        let blocked = kind == "password" || kind == "button"
        let text = "Test " + String(UUID().uuidString.prefix(5))
        var calls = 0
        // Keep production Unicode batching, but address the child PID only.
        // Reject even an attempted post to the inert or protected control.
        let delivery = TextInsertionService(postEvent: { event in
            try MainActor.assumeIsolated {
                calls += 1
                guard !blocked, let focused = getFocus(host), CFEqual(focused, field) else { throw ProbeFailure.focus }
                event.postToPid(host.processIdentifier)
            }
        })
        let service = ScribeContextService(reader: SystemScribeAccessibilityReader(),
                                           processAuthority: RuntimeApplicationProcessAuthority(), textInsertion: delivery)
        defer { service.discardPreparedTarget() }
        guard let current = getFocus(host), CFEqual(current, field) else { throw ProbeFailure.ownership }
        if !blocked {
            guard (attr(field, "AXValue") as? String)?.isEmpty == true else { throw ProbeFailure.wrongField }
        }
        var accepted = false
        var refusal = "none"
        var duplicateRejected = false
        do {
            try await service.prepareTarget()
            let capture = try service.capture()
            defer { service.clear(capture) }
            guard capture.target.processIdentifier == host.processIdentifier else { throw ProbeFailure.ownership }
            accepted = try await service.insert(text, for: capture)
            if accepted && !blocked {
                let before = calls
                do { duplicateRejected = !(try await service.insert(text, for: capture)) }
                catch is ScribeContextError { duplicateRejected = true }
                guard duplicateRejected, before == calls else { throw ProbeFailure.read }
            }
        } catch let failure as ScribeContextError {
            refusal = failure.rawValue
        }
        await pause(195)
        guard let focused = getFocus(host), CFEqual(field, focused) else { throw ProbeFailure.focus }
        if blocked {
            print("fixture=\(kind) blocked=\(!accepted) attempts=\(calls) category=\(refusal)")
            let expected: ScribeContextError = kind == "password" ? .secureField : .unsupportedSelection
            guard !accepted, calls == 0, refusal == expected.rawValue else { throw ProbeFailure.leakedSecure }
        } else {
            let matched = attr(field, "AXValue") as? String == text
            print("fixture=\(kind) accepted=\(accepted) events=\(calls) readback=\(matched) duplicate_refused=\(duplicateRejected) category=\(refusal)")
            guard accepted, calls > 0, matched, duplicateRejected else { throw ProbeFailure.read }
        }
    }

    static func browserFields(in host: NSRunningApplication, prefix: String) -> [String: AXUIElement] {
        let pid = host.processIdentifier
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.6)
        var result = [String: AXUIElement]()
        var count = 0
        func visit(_ e: AXUIElement, depth: Int, inside: Bool) {
            guard depth < 36, count < 1400, belongs(e, to: pid) else { return }
            count += 1
            let role = attr(e, "AXRole") as? String
            let page = inside || role == "AXWebArea"
            if page {
                for property in ["AXDescription", "AXTitle", "AXDOMIdentifier"] {
                    if let label = attr(e, property) as? String, label.hasPrefix(prefix),
                       ["AXTextField", "AXTextArea", "AXButton", "AXComboBox", "AXSecureTextField"].contains(role) {
                        result[String(label.dropFirst(prefix.count))] = e
                        break
                    }
                }
            }
            for child in attr(e, "AXChildren") as? [AXUIElement] ?? [] {
                visit(child, depth: depth + 1, inside: page)
            }
        }
        for w in attr(root, "AXWindows") as? [AXUIElement] ?? [] { visit(w, depth: 0, inside: false) }
        return result
    }

    static func exerciseBrowser(_ host: NSRunningApplication, _ prefix: String) async throws {
        let cases = ["generic", "search", "editor", "diff", "settings", "button", "password"]
        var fields = [String: AXUIElement]()
        _ = AXUIElementSetAttributeValue(AXUIElementCreateApplication(host.processIdentifier),
                                       "AXManualAccessibility" as CFString, kCFBooleanTrue)
        for _ in 0..<20 {
            guard !host.isTerminated else { throw ProbeFailure.launch }
            guard active(host) else { throw ProbeFailure.activation }
            fields = browserFields(in: host, prefix: prefix)
            if cases.allSatisfy({ fields[$0] != nil }) { break }
            await pause(235)
        }
        print("named_fields=\(cases.filter { fields[$0] != nil }.joined(separator: ","))")
        guard cases.allSatisfy({fields[$0] != nil}) else { throw ProbeFailure.noFields }
        guard active(host) else { throw ProbeFailure.activation }
        for kind in cases {
            guard active(host), let el = fields[kind], belongs(el, to: host.processIdentifier) else {
                throw ProbeFailure.ownership
            }
            _ = AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            await pause(225)
            guard let focused = getFocus(host), CFEqual(focused, el) else { throw ProbeFailure.focus }
            try check(host, el, kind: kind, secure: kind == "password", unsupported: kind == "button")
            try await verifyDelivery(host, field: el, kind: kind)
        }
    }

    static func page(at root: URL, prefix: String) throws -> URL {
        let page = root.appendingPathComponent("fields.html")
        let source = """
        <!doctype html><html lang="en"><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; form-action 'none'">
        <title>Offline Cadence field check</title>
        <style>body{font:16px system-ui;padding:2em}input,textarea,div,button{display:block;margin:12px;width:340px;padding:4px;border:1px solid #888}</style>
        <h1>Offline field check</h1>
        <input id="\(prefix)generic" aria-label="\(prefix)generic" autofocus>
        <input type="search" id="\(prefix)search" aria-label="\(prefix)search">
        <div contenteditable="true" role="textbox" aria-multiline="true" id="\(prefix)editor" aria-label="\(prefix)editor"></div>
        <textarea id="\(prefix)diff" aria-label="\(prefix)diff"></textarea>
        <input id="\(prefix)settings" aria-label="\(prefix)settings">
        <button id="\(prefix)button" aria-label="\(prefix)button" type="button">No action</button>
        <input type="password" autocomplete="off" id="\(prefix)password" aria-label="\(prefix)password">
        </html>
        """
        try source.write(to: page, atomically: true, encoding: .utf8)
        return page
    }

    static func run(_ mode: String,
                    exercise: (@MainActor (NSRunningApplication, String) async throws -> Void)? = nil) async throws {
        guard AXIsProcessTrusted(), !NSWorkspace.shared.isVoiceOverEnabled else { throw ProbeFailure.preflight }
        let appURL: URL, bundleID: String
        switch mode {
        case "--chrome":
            appURL = URL(fileURLWithPath: "/Applications/Google Chrome.app")
            bundleID = "com.google.Chrome"
        case "--chrome-beta":
            appURL = URL(fileURLWithPath: "/Applications/Google Chrome Beta.app")
            bundleID = "com.google.Chrome.beta"
        default: throw ProbeFailure.scope
        }
        guard let bundle = Bundle(url: appURL), bundle.bundleIdentifier == bundleID,
              bundle.executableURL != nil else { throw ProbeFailure.noHost }
        let prefix = "cadence-" + UUID().uuidString + "-"
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("cadence-host-" + UUID().uuidString, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var mayClean = true
        defer { if mayClean { try? fm.removeItem(at: root) } }
        let home = root.appendingPathComponent("home", isDirectory: true)
        let profile = root.appendingPathComponent("profile", isDirectory: true)
        let temp = root.appendingPathComponent("temp", isDirectory: true)
        for url in [home, profile, temp] {
            try fm.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        let pageURL = try page(at: root, prefix: prefix)
        let old = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier))
        let appArgs = [
            "--user-data-dir=" + profile.path, "--no-first-run", "--no-default-browser-check",
            "--disable-sync", "--disable-background-networking", "--disable-default-apps",
            "--disable-extensions", "--disable-component-update", "--disable-breakpad",
            "--use-mock-keychain", "--no-service-autorun", "--force-renderer-accessibility",
            "--host-resolver-rules=MAP * ~NOTFOUND", "--proxy-server=http://127.0.0.1:1", "--window-size=720,690", pageURL.absoluteString
        ]
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = true
        config.arguments = appArgs
        config.environment = ["HOME": home.path, "CFFIXED_USER_HOME": home.path, "TMPDIR": temp.path + "/",
                              "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"]
        let host = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        mayClean = false
        let pid = host.processIdentifier
        guard !old.contains(pid), host.bundleIdentifier == bundleID, !host.isTerminated,
              host.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() == appURL.standardizedFileURL.resolvingSymlinksInPath()
        else { throw ProbeFailure.ownership }
        print("new_instance=true isolated_profile=true version=\(bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown") launched=\(host.launchDate != nil)")
        var result: Error?
        do {
            await pause(700)
            if let exercise { try await exercise(host, prefix) }
            else { try await exerciseBrowser(host, prefix) }
        } catch { result = error }
        if !host.isTerminated { _ = host.terminate() }
        for _ in 0..<65 where !host.isTerminated { await pause(90) }
        guard host.isTerminated else { throw ProbeFailure.termination }
        mayClean = true
        // Let per-profile helpers finish closing their files.
        await pause(650)
        try fm.removeItem(at: root)
        mayClean = false
        print("closed_own_process=true disposable_profile_removed=true")
        if let result { throw result }
        print("neutral_host=pass")
    }

    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard CommandLine.arguments.count == 2 else { exit(2) }
        do { try await run(CommandLine.arguments[1]) }
        catch {
            print("neutral_host=failed reason=\((error as? ProbeFailure)?.rawValue ?? "system")")
            exit(1)
        }
    }
}
