import Darwin
import Foundation
import MachO
@testable import Cadence

private enum Issue: Error {
    case sandbox, input, library, preferences, enabled, payload, cancellation, rotation
    case response, persistence, diagnostics, isolation, timeout
}

// The entire process also runs under an outgoing-IP denial. Nothing here
// registers a protocol globally or delegates a request to a network service.
private final class Capture: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var captures: [Data] = []
    private static var didCancel = false
    private static var cannedResponse = Data()
    private static var composeMarker = Data()
    private static var sawCompose = false
    private var held = false

    static var cancelled: Bool { lock.withLock { didCancel } }
    static var compose: Bool { lock.withLock { sawCompose } }
    static var bodies: [Data] { lock.withLock { captures } }
    static func setMarkers(request: Data, response: Data) {
        lock.withLock {
            composeMarker = request
            cannedResponse = response
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private func readBody() -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var bytes = [UInt8](repeating: 0, count: 1024)
        while result.count <= 16_384 {
            let count = stream.read(&bytes, maxLength: bytes.count)
            guard count >= 0 else { return Data() }
            if count == 0 { return result }
            result.append(contentsOf: bytes.prefix(count))
        }
        return Data()
    }

    override func startLoading() {
        guard let url = request.url, request.httpMethod == "POST",
              request.value(forHTTPHeaderField: "Cookie") == nil,
              request.value(forHTTPHeaderField: "Authorization") == nil,
              ["https://fixture.invalid/compose", "https://us.i.posthog.com/capture/"].contains(url.absoluteString)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let body = readBody()
        let reply = Self.lock.withLock { () -> Data in
            if url.host == "fixture.invalid" {
                Self.sawCompose = body == Self.composeMarker
            } else {
                held = Self.captures.count == 1
                Self.captures.append(body)
            }
            return Self.cannedResponse
        }
        if held { return }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Cache-Control": "public, max-age=3600",
                           "Set-Cookie": "synthetic=\(String(decoding: reply, as: UTF8.self)); Path=/"])
        guard let response else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .allowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        Self.lock.withLock { if held { Self.didCancel = true } }
    }
}

@main
private enum PrivacyBoundaryProbe {
    static func main() async {
        do { try await run() }
        catch let issue as Issue { print("boundary_refused", issue); exit(1) }
        catch { print("boundary_failed", (error as NSError).code); exit(1) }
    }

    static func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Issue.timeout }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    static func configuration(_ settings: URLSessionConfiguration) throws -> URLSessionConfiguration {
        guard settings.urlCache == nil, settings.httpCookieStorage == nil,
              settings.urlCredentialStorage == nil, !settings.httpShouldSetCookies,
              !settings.waitsForConnectivity, settings.requestCachePolicy == .reloadIgnoringLocalCacheData
        else { throw Issue.persistence }
        settings.protocolClasses = [Capture.self]
        return settings
    }

    static func sanitized(_ data: Data, markers: [String]) -> Bool {
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
        return !markers.contains { text.contains($0) }
    }

    static func confirm(_ data: Data, markers: [String], id: String) throws {
        guard sanitized(data, markers: markers),
              let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(body.keys) == ["api_key", "event", "properties", "timestamp"],
              (body["api_key"] as? String)?.hasPrefix("phc_") == true,
              let timestamp = body["timestamp"] as? String, ISO8601DateFormatter().date(from: timestamp) != nil,
              body["event"] as? String == "dictation_completed",
              let props = body["properties"] as? [String: Any],
              Set(props.keys) == ["distinct_id", "$process_person_profile", "durationBucket"],
              props["distinct_id"] as? String == id,
              props["$process_person_profile"] as? Bool == false,
              props["durationBucket"] as? String == "2-10s"
        else { throw Issue.payload }
    }

    @MainActor
    private static func run() async throws {
        let manager = FileManager.default
        let root = URL(fileURLWithPath: manager.currentDirectoryPath, isDirectory: true).resolvingSymlinksInPath()
        let scratch = URL(fileURLWithPath: "/private/tmp", isDirectory: true).resolvingSymlinksInPath()
        guard CommandLine.arguments.count == 2, root.path.hasPrefix(scratch.path + "/"),
              root.lastPathComponent.hasPrefix("privacy-boundary."),
              manager.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == root.appendingPathComponent("home").path
        else { throw Issue.sandbox }
        let loaded = (0..<_dyld_image_count()).compactMap { index -> String? in
            guard let s = _dyld_get_image_name(index) else { return nil }
            let url = URL(fileURLWithPath: String(cString: s)).resolvingSymlinksInPath()
            return url.lastPathComponent == "Cadence Debug.debug.dylib" ? url.path : nil
        }
        guard loaded == [URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath().path]
        else { throw Issue.library }
        let markers = try JSONDecoder().decode([String].self, from: FileHandle.standardInput.readDataToEndOfFile())
        guard Set(markers).count == 12, markers.count == 12, markers.allSatisfy({ $0.utf8.count >= 12 })
        else { throw Issue.input }
        let query = Data(markers[7].utf8), answer = Data(markers[8].utf8)
        Capture.setMarkers(request: query, response: answer)
        let suite = "test.cadence.egress." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw Issue.preferences }
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = URLSession(configuration: try configuration(PostHogAnalyticsSink.ephemeralConfiguration()))
        defer { session.invalidateAndCancel() }
        let key = "Cadence.analyticsDistinctID"
        defaults.set("cadence-macos-" + UUID().uuidString, forKey: key)
        let sink = PostHogAnalyticsSink(isEnabled: false, session: session, defaults: defaults)
        let eventName = "dictation_completed"
        let dangerous = Dictionary(uniqueKeysWithValues: markers.enumerated().map {
            ("extra\($0.offset)", AnalyticsValue.string($0.element))
        })
        var properties = dangerous
        properties["durationBucket"] = .string("2-10s")
        properties["charactersBucket"] = .string(markers[0])
        properties["speechBucket"] = .string(markers[1])
        properties["trigger"] = .string(markers[2])
        properties["outcome"] = .string(markers[3])
        properties["distinct_id"] = .string(markers[4])
        properties["$process_person_profile"] = .bool(true)
        properties["privateLength"] = .int(2468)
        let event = AnalyticsEvent(eventName, properties: properties)
        sink.send(event)
        sink.setEnabled(true)
        sink.send(AnalyticsEvent(markers[7], properties: properties))
        guard defaults.object(forKey: key) == nil, Capture.bodies.isEmpty else { throw Issue.enabled }
        let invalid = "cadence-macos-" + UUID().uuidString + "\0" + markers[1]
        defaults.set(invalid, forKey: key)
        let logging = LoggingAnalyticsSink()
        logging.send(AnalyticsEvent(markers[7], properties: properties))
        let service = AnalyticsService(isEnabled: true, sink: CompositeAnalyticsSink(logging, sink))
        service.track(eventName, properties: properties)
        try await waitUntil { Capture.bodies.count == 1 }
        guard let first = defaults.string(forKey: key), first != invalid,
              first.utf8.count == "cadence-macos-".utf8.count + 36 else { throw Issue.preferences }
        try confirm(Capture.bodies[0], markers: markers, id: first)
        sink.send(event)
        try await waitUntil { Capture.bodies.count == 2 }
        try confirm(Capture.bodies[1], markers: markers, id: first)
        service.setEnabled(false)
        try await waitUntil { Capture.cancelled }
        guard defaults.object(forKey: key) == nil else { throw Issue.cancellation }
        sink.setEnabled(true)
        sink.send(event)
        try await waitUntil { Capture.bodies.count == 3 }
        guard let next = defaults.string(forKey: key), next != first else { throw Issue.rotation }
        try confirm(Capture.bodies[2], markers: markers, id: next)
        sink.setEnabled(false)
        guard defaults.object(forKey: key) == nil else { throw Issue.preferences }
        print("analytics_intercepted=3 named_fields_exact=true unknown_suppressed=true cancelled=true rotated=true")

        let provider = ScribeHTTPTransport(configuration: try configuration(ScribeHTTPTransport.ephemeralConfiguration()))
        var request = URLRequest(url: URL(string: "https://fixture.invalid/compose")!)
        request.httpMethod = "POST"
        request.httpBody = query
        let result = try await provider.send(request, deadline: .seconds(5))
        guard result.data == answer, Capture.compose, Capture.bodies.count == 3 else { throw Issue.response }
        print("provider_intercepted=1 prompt_and_response_in_memory=true cache_cookie_and_credentials_disabled=true")

        let eventFile = root.appendingPathComponent("diagnostics/events.json")
        let storage = FileScribeDiagnosticsStorage(fileURL: eventFile)
        let serviceDiagnostics = ScribeDiagnosticsService(storage: storage)
        await serviceDiagnostics.load()
        await serviceDiagnostics.record(.init(kind: .generationCompleted, phase: .generation,
                                                provider: .openAIDirect, outcome: .success))
        await serviceDiagnostics.flush()
        let output = try await ScribeDiagnosticsExportService.makeExport(
            events: serviceDiagnostics.events(), generatedAt: .now,
            appVersion: markers[4], build: markers[7], macOSMajorVersion: 26, readiness: .ready,
            permissions: .init(microphone: false, accessibility: false, inputMonitoring: false),
            provider: .openAIDirect, appAdaptationEnabled: false)
        guard sanitized(try Data(contentsOf: eventFile), markers: markers),
              sanitized(output, markers: markers) else { throw Issue.diagnostics }
        try output.write(to: root.appendingPathComponent("support-export.json"), options: .withoutOverwriting)
        let meetingDir = root.appendingPathComponent("meetings")
        let store = try MeetingStore(directoryURL: meetingDir)
        let allowed = "Synthetic note " + UUID().uuidString
        let note = MeetingNote(title: "Allowed synthetic record", userNotes: allowed)
        try store.save(note)
        let notes = try MeetingStore(directoryURL: meetingDir).loadNotes()
        guard notes.count == 1, notes[0].userNotes == allowed else { throw Issue.isolation }
        let bytes = try Data(contentsOf: meetingDir.appendingPathComponent(note.id.uuidString + ".json"))
        guard sanitized(bytes, markers: markers) else { throw Issue.isolation }
        print("diagnostics=true export=true separate_meeting_roundtrip=true")
        #if CADENCE_PRIVACY_CRASH_PROBE
        // Compiled only by the separately opted-in private probe. The host
        // application never links this file. Keep test values live at abort.
        guard ProcessInfo.processInfo.environment["CADENCE_SYNTHETIC_CRASH"] == "1" else { throw Issue.sandbox }
        defaults.removePersistentDomain(forName: suite)
        fflush(stdout)
        withExtendedLifetime((markers, query, answer, first, next)) { abort() }
        #endif
    }
}
