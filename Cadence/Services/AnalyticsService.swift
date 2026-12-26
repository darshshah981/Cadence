import Foundation
import OSLog

enum AnalyticsValue: Equatable, Sendable, Encodable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value):
            try container.encode(value)
        case let .int(value):
            try container.encode(value)
        case let .double(value):
            try container.encode(value)
        case let .bool(value):
            try container.encode(value)
        }
    }

    var logDescription: String {
        switch self {
        case let .string(value):
            return value
        case let .int(value):
            return String(value)
        case let .double(value):
            return String(format: "%.2f", value)
        case let .bool(value):
            return String(value)
        }
    }
}

struct AnalyticsEvent: Equatable, Sendable {
    let name: String
    let properties: [String: AnalyticsValue]
    let timestamp: Date

    init(_ name: String, properties: [String: AnalyticsValue] = [:], timestamp: Date = .now) {
        self.name = name
        self.properties = properties
        self.timestamp = timestamp
    }
}

protocol AnalyticsSink: Sendable {
    func setEnabled(_ isEnabled: Bool)
    func send(_ event: AnalyticsEvent)
}

extension AnalyticsSink {
    func setEnabled(_ isEnabled: Bool) {}
}

struct NoopAnalyticsSink: AnalyticsSink {
    func send(_ event: AnalyticsEvent) {}
}

struct CompositeAnalyticsSink: AnalyticsSink {
    private let sinks: [any AnalyticsSink]

    init(_ sinks: any AnalyticsSink...) {
        self.sinks = sinks
    }

    func setEnabled(_ isEnabled: Bool) {
        sinks.forEach { $0.setEnabled(isEnabled) }
    }

    func send(_ event: AnalyticsEvent) {
        sinks.forEach { $0.send(event) }
    }
}

// Every production sink applies this boundary even when invoked directly.
// Unknown events and arbitrary strings are never remote or public log data.
private extension AnalyticsEvent {
    static let allowedNames: Set<String> = [
        "analytics_consent_updated", "app_launched", "audio_capture_failed",
        "backspace_or_replace_soon_after_insert", "calendar_event_join_clicked", "calendar_event_opened",
        "calendar_event_record_clicked", "calendar_meeting_detected", "dictation_abandoned",
        "dictation_blocked", "dictation_cancelled", "dictation_completed",
        "dictation_failed", "dictation_started", "dictionary_capture_completed",
        "engine_prepare_completed", "engine_prepare_failed", "engine_prepare_started",
        "first_preview_latency_ms", "first_successful_dictation", "google_calendar_connect_clicked",
        "google_calendar_connect_failed", "google_calendar_connected", "google_calendar_disconnected",
        "google_calendar_events_refresh_failed", "google_calendar_events_refreshed", "google_oauth_credentials_setup_opened",
        "google_oauth_redirect_uri_copied", "hud_visibility_changed", "main_window_opened",
        "manual_copy_after_dictation", "meeting_capture_failed", "meeting_capture_started",
        "meeting_capture_stop_timed_out", "meeting_capture_stopped", "meeting_final_transcription_completed",
        "meeting_final_transcription_failed", "meeting_note_created", "meeting_note_deleted",
        "meeting_note_markdown_copied", "meeting_note_markdown_exported", "meeting_notes_window_opened",
        "meeting_summary_generated", "meeting_transcription_timed_out", "model_load_failed",
        "permission_request_clicked", "permissions_granted_changed", "permissions_setup_opened",
        "recommended_preset_reset", "repeat_dictation_within_10s", "screen_opened",
        "setting_changed", "setup_check_started", "setup_completed",
        "shortcut_changed", "shortcut_conflict_detected", "shortcut_dock_visibility_changed",
        "shortcut_enabled_changed", "shortcut_mode_changed", "shortcut_used",
        "text_insertion_failed", "transcript_copied", "transcript_created",
    ]
    static let allowedValues: [String: Set<String>] = [
        "deliveryEvidence": ["clipboard", "events", "caret"],
        "durationBucket": ["0-2s", "2-10s", "10-30s", "30s+"],
        "speechBucket": ["0-2s", "2-10s", "10-30s", "30s+"],
        "charactersBucket": ["0-49", "50-199", "200-799", "800+"],
        "trigger": ["holdToTalk", "tapToStartStop"],
        "source": ["microphone", "systemAudio", "microphoneAndSystemAudio"],
        "outcome": ["added", "nothingSelected", "failed"],
        "enabled": ["true", "false"]
    ]

    var deliverableProperties: [String: AnalyticsValue] {
        properties.filter { key, value in
            switch value {
            case .string(let category): return Self.allowedValues[key]?.contains(category) == true
            case .bool: return ["enabled", "livePreviewEnabled", "tapStopsOnNextKeyPress", "appAwarePolishingEnabled"].contains(key)
            case .int, .double: return false
            }
        }
    }
}

struct LoggingAnalyticsSink: AnalyticsSink {
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Cadence", category: "Analytics")

    func send(_ event: AnalyticsEvent) {
        guard AnalyticsEvent.allowedNames.contains(event.name) else { return }
        logger.info("analytics event=\(event.name, privacy: .public)")
    }
}

private final class AnalyticsRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class PostHogAnalyticsSink: AnalyticsSink, @unchecked Sendable {
    private enum Configuration {
        static let apiKey = "phc_kt6sLgHbU9jDQLCnjDEKb4Xtt7Ei9oAfWPBFPNPjQvu4"
        static let captureURL = URL(string: "https://us.i.posthog.com/capture/")!
        static let distinctIDDefaultsKey = "Cadence.analyticsDistinctID"
    }

    private struct CaptureRequest: Encodable {
        let api_key: String
        let event: String
        let properties: [String: AnalyticsValue]
        let timestamp: String
    }

    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Cadence",
        category: "PostHog"
    )

    private let session: URLSession
    private let encoder = JSONEncoder()
    private let iso8601Formatter = ISO8601DateFormatter()
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var isEnabled: Bool
    private var outstanding: [UUID: URLSessionDataTask] = [:]

    static func ephemeralConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        return configuration
    }

    init(isEnabled: Bool, session: URLSession? = nil, defaults: UserDefaults = .standard) {
        self.session = session ?? URLSession(configuration: Self.ephemeralConfiguration(),
                                             delegate: AnalyticsRedirectPolicy(), delegateQueue: nil)
        self.isEnabled = isEnabled
        self.defaults = defaults
        // A prior quit can land between saving the opt-out and retiring
        // the old identifier. A disabled launch finishes that cleanup.
        if !isEnabled { defaults.removeObject(forKey: Configuration.distinctIDDefaultsKey) }
    }

    func setEnabled(_ enabled: Bool) {
        let retiring: [URLSessionDataTask] = lock.withLock {
            isEnabled = enabled
            guard !enabled else { return [] }
            defaults.removeObject(forKey: Configuration.distinctIDDefaultsKey)
            let tasks = Array(outstanding.values)
            outstanding.removeAll()
            return tasks
        }
        retiring.forEach { $0.cancel() }
    }

    func send(_ event: AnalyticsEvent) {
        guard AnalyticsEvent.allowedNames.contains(event.name) else { return }
        lock.lock()
        defer { lock.unlock() }
        guard isEnabled else { return }
        let distinctID = Self.loadOrCreateDistinctID(defaults: defaults)
        var properties = event.deliverableProperties
        properties["distinct_id"] = .string(distinctID)
        properties["$process_person_profile"] = .bool(false)

        let requestBody = CaptureRequest(
            api_key: Configuration.apiKey,
            event: event.name,
            properties: properties,
            timestamp: iso8601Formatter.string(from: event.timestamp)
        )

        do {
            var request = URLRequest(url: Configuration.captureURL)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try encoder.encode(requestBody)

            let id = UUID()
            let task = session.dataTask(with: request) { [weak self, logger] _, response, error in
                guard let self, self.lock.withLock({ self.outstanding.removeValue(forKey: id) != nil }) else { return }
                if error != nil {
                    logger.error("Analytics delivery failed")
                    return
                }

                if let httpResponse = response as? HTTPURLResponse,
                   !(200...299).contains(httpResponse.statusCode) {
                    logger.error("posthog send failed status=\(httpResponse.statusCode, privacy: .public)")
                }
            }
            outstanding[id] = task
            task.resume()
        } catch {
            logger.error("Analytics encoding failed")
        }
    }

    private static func loadOrCreateDistinctID(defaults: UserDefaults) -> String {
        let prefix = "cadence-macos-"
        if let existing = defaults.string(forKey: Configuration.distinctIDDefaultsKey),
           existing.hasPrefix(prefix), existing.utf8.count == prefix.utf8.count + 36,
           UUID(uuidString: String(existing.dropFirst(prefix.count))) != nil {
            return existing
        }

        let distinctID = prefix + UUID().uuidString.lowercased()
        defaults.set(distinctID, forKey: Configuration.distinctIDDefaultsKey)
        return distinctID
    }
}

@MainActor
final class AnalyticsService {
    private let sink: AnalyticsSink
    private var isEnabled: Bool

    init(
        isEnabled: Bool,
        sink: AnalyticsSink? = nil
    ) {
        self.isEnabled = isEnabled
        self.sink = sink ?? CompositeAnalyticsSink(
            LoggingAnalyticsSink(),
            PostHogAnalyticsSink(isEnabled: isEnabled)
        )
    }

    func setEnabled(_ isEnabled: Bool) {
        self.isEnabled = isEnabled
        sink.setEnabled(isEnabled)
        track("analytics_consent_updated", properties: ["enabled": String(isEnabled)])
    }

    func track(_ name: String, properties: [String: String] = [:]) {
        guard isEnabled else { return }
        deliver(AnalyticsEvent(name, properties: sanitizedStringProperties(properties)))
    }

    func track(_ name: String, properties: [String: AnalyticsValue]) {
        guard isEnabled else { return }
        deliver(AnalyticsEvent(name, properties: sanitizedProperties(properties)))
    }

    // No sink, including a future diagnostic adapter, receives raw properties.
    private func deliver(_ event: AnalyticsEvent) {
        guard AnalyticsEvent.allowedNames.contains(event.name) else { return }
        sink.send(AnalyticsEvent(event.name, properties: event.deliverableProperties, timestamp: event.timestamp))
    }

    private func sanitizedStringProperties(_ properties: [String: String]) -> [String: AnalyticsValue] {
        properties.reduce(into: [:]) { result, item in
            result[Self.sanitize(item.key)] = .string(Self.sanitize(item.value))
        }
    }

    private func sanitizedProperties(_ properties: [String: AnalyticsValue]) -> [String: AnalyticsValue] {
        properties.reduce(into: [:]) { result, item in
            let sanitizedKey = Self.sanitize(item.key)
            switch item.value {
            case let .string(value):
                result[sanitizedKey] = .string(Self.sanitize(value))
            case .int, .double, .bool:
                result[sanitizedKey] = item.value
            }
        }
    }

    private static func sanitize(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .prefix(80)
            .description
    }
}
