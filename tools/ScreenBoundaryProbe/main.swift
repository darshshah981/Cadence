import AppKit
import ScreenCaptureKit
@testable import Cadence

private enum Failure: Error { case permission, identity, binding, extraction, storage, revocation }

@main @MainActor
private final class ScreenProbe: NSObject, NSApplicationDelegate {
    private static let identity = "com.example.Cadence.ScreenBoundaryProbe"
    private var window: NSWindow?
    private static var folder: URL { Bundle.main.bundleURL.deletingLastPathComponent() }

    static func main() async {
        guard CommandLine.arguments.count == 2, Bundle.main.bundleIdentifier == identity,
              folder.lastPathComponent.hasPrefix("cadence-screen.") else { exit(2) }
        switch CommandLine.arguments[1] {
        case "--window":
            launchWindow()
        case "--capture":
            do { try await capture(); print("screen_boundary=pass") }
            catch let error as Failure { print("screen_boundary_failed=\(error)"); exit(1) }
            catch { print("screen_boundary_failed_class=\(type(of: error))"); exit(1) }
        default: exit(2)
        }
    }

    private static func launchWindow() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = ScreenProbe()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let subject = NSWindow(contentRect: .init(x: 0, y: 0, width: 480, height: 104),
                               styleMask: [.titled], backing: .buffered, defer: false)
        window = subject
        subject.title = "Cadence window check"
        subject.isReleasedWhenClosed = false
        subject.backgroundColor = .white
        let label = NSTextField(labelWithString: "Orchid Falcon Sapphire")
        label.font = .systemFont(ofSize: 30, weight: .semibold)
        label.textColor = .black
        label.frame = .init(x: 24, y: 22, width: 438, height: 55)
        subject.contentView?.addSubview(label)
        subject.center()
        subject.orderFrontRegardless()
        let token = "\(ProcessInfo.processInfo.processIdentifier) \(subject.windowNumber)"
        do { try Data(token.utf8).write(to: Self.folder.appendingPathComponent("owner"), options: .withoutOverwriting) }
        catch { exit(1) }
        // A crash or failed preflight must not leave a test window behind.
        Task { @MainActor in
            for _ in 0..<250 {
                if FileManager.default.fileExists(atPath: Self.folder.appendingPathComponent("done").path) { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            subject.orderOut(nil)
            NSApplication.shared.terminate(nil)
        }
    }

    private static func capture() async throws {
        _ = NSApplication.shared
        guard CGPreflightScreenCaptureAccess() else { throw Failure.permission }
        let token = try String(contentsOf: folder.appendingPathComponent("owner"), encoding: .utf8).split(separator: " ")
        guard token.count == 2, let pid = Int32(token[0]), pid > 1, let id = UInt32(token[1]), id > 0,
              let process = NSRunningApplication(processIdentifier: pid),
              process.bundleIdentifier == identity, let url = process.bundleURL, let launch = process.launchDate,
              url.resolvingSymlinksInPath() == Bundle.main.bundleURL.resolvingSymlinksInPath() else {
            throw Failure.identity
        }
        // Resolve only the newly created window of our companion process.
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let exact = content.windows.first(where: {
            $0.windowID == id && $0.isOnScreen && $0.owningApplication?.processID == pid
                && $0.owningApplication?.bundleIdentifier == Self.identity
        }) else { throw Failure.binding }
        let owner = ApplicationProcessIdentity(processIdentifier: pid, bundleIdentifier: identity,
            bundleURL: url, incarnation: UUID(), launchDate: launch)
        let target = ComposeScreenWindowIdentity(windowID: id, processIdentifier: pid, bundleIdentifier: identity,
            processIdentity: owner, expectedFrame: exact.frame)
        var permitted = false
        let capture = SystemComposeScreenCaptureAdapter(authority: { candidate in
            permitted && candidate == target && !process.isTerminated
        })
        func refuse() async throws {
            do {
                _ = try await capture.capture(window: target, timeoutMilliseconds: 2_000)
                throw Failure.revocation
            } catch ComposeScreenPlatformFailure.targetUnavailable {}
        }
        try await refuse()
        let before = UserDefaults.standard.persistentDomain(forName: identity) ?? [:]
        permitted = true
        let image = try await capture.capture(window: target, timeoutMilliseconds: 2_000)
        permitted = false
        guard image.width > 0 && image.height > 0 && image.cgImage != nil else { throw Failure.extraction }
        print("exact_window_pixels=\(image.width)x\(image.height) other_windows=0")
        try await refuse()
        let result = try await VisionComposeScreenOCRAdapter().recognize(
            image: image, maximumLines: 10, timeoutMilliseconds: 10_000
        )
        let joined = result.lines.map(\.text).joined(separator: " ").lowercased()
        guard !result.isClipped, joined.contains("orchid falcon sapphire") else { throw Failure.extraction }
        let after = UserDefaults.standard.persistentDomain(forName: identity) ?? [:]
        guard NSDictionary(dictionary: before).isEqual(to: after) else { throw Failure.storage }
        print("revoked_before_and_after=true expected_ocr=true defaults_unchanged=true")
    }
}
