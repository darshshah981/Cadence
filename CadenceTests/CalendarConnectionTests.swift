import Foundation
import Testing
@testable import Cadence

/// The authorization callback goes to the app's own loopback receiver.
/// All token, calendar and meeting-link traffic is intercepted in process.
@Suite(.serialized)
@MainActor
struct CalendarConnectionTests {
    private let configuration = GoogleCalendarOAuthConfiguration(clientID: "fixture.apps.googleusercontent.com")

    @Test
    func signInRefreshReconnectAndDisconnectUseOnlyTheCurrentInvitation() async throws {
        let account = CalendarAccountFixture()
        let channel = URLSessionConfiguration.ephemeral
        channel.protocolClasses = [CalendarFixtureProtocol.self]
        let session = URLSession(configuration: channel)
        CalendarFixtureProtocol.install(account)
        defer { session.invalidateAndCancel(); CalendarFixtureProtocol.install(nil) }
        var callbacks = 0
        var allowBrowser = true
        let service = GoogleCalendarService(tokenStore: account, urlSession: session) { url in
            guard allowBrowser, url.host == "accounts.google.com",
                  let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                  let state = query.first(where: { $0.name == "state" })?.value, !state.isEmpty,
                  let callback = query.first(where: { $0.name == "redirect_uri" })?.value.flatMap(URL.init(string:)),
                  callback.scheme == "http", callback.host == "127.0.0.1", callback.path == "/oauth2redirect",
                  let port = callback.port else { return false }
            callbacks += 1
            let path = "/oauth2redirect?code=fixture-\(callbacks)&state=\(state)"
            let response = try? CadenceTests().sendLoopbackCallback(port: port, path: path)
            return response?.contains("200 OK") == true
        }

        let generation = UUID()
        let date = ISO8601DateFormatter().date(from: "2034-01-01T12:00:00Z")!
        try await service.signIn(configuration: configuration)
        let first = service.connectionState(configuration: configuration)
        let scope = try #require(first.cacheScope)
        #expect(first.isConnected && callbacks == 1)
        let original = try #require(try await service.upcomingEvents(now: date).first).presented(in: scope)
        #expect(original.isCurrent(in: [original], connection: first, generation: generation, at: date))
        #expect(original.startsWithin(300, from: date))
        account.setTitle("Updated review")
        let updated = try #require(try await service.upcomingEvents(now: date).first).presented(in: scope)
        #expect(updated.title == "Updated review")
        #expect(!original.isCurrent(in: [updated], connection: first, generation: generation, at: date))
        #expect(!updated.isCurrent(in: [updated], connection: first, generation: generation, at: updated.endDate))

        allowBrowser = false
        await #expect(throws: (any Error).self) { try await service.signIn(configuration: configuration) }
        #expect(service.connectionState(configuration: configuration) == first)
        allowBrowser = true
        try await service.signIn(configuration: configuration)
        let second = service.connectionState(configuration: configuration)
        let other = try #require(second.cacheScope)
        #expect(other != scope && callbacks == 2 && account.exchanges == 2)
        let identical = try #require(try await service.upcomingEvents(now: date).first).presented(in: other)
        #expect(updated.presented(in: other) == identical)
        #expect(!updated.isCurrent(in: [identical], connection: second, generation: generation, at: date))
        #expect(identical.isCurrent(in: [identical], connection: second, generation: generation, at: date))

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("calendar-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = CalendarEventCacheStore(directoryURL: directory)
        try cache.save(.init(generatedAt: date, windowStart: date, windowEnd: date.addingTimeInterval(3600),
                             events: [updated], connectionScope: scope))
        let reloaded = try #require(try cache.load()?.events.first)
        #expect(reloaded == updated.presented(in: nil))
        #expect(cache.currentEvents(for: first, now: date)?.count == 1)
        #expect(cache.currentEvents(for: second, now: date) == nil)

        for boundary in [CalendarAccountFixture.Boundary.list, .event, .refresh] {
            account.arrangeReplacement(at: boundary)
            let oldCount = account.eventCalls
            await #expect(throws: CancellationError.self) {
                _ = try await service.upcomingEvents(now: date, configuration: configuration)
            }
            #expect(account.eventCalls - oldCount == (boundary == .event ? 1 : 0))
            #expect(account.loadTokenSet()?.accessToken == "replacement")
        }
        account.arrangeReplacement(at: .refresh)
        await #expect(throws: CancellationError.self) { try await service.signIn(configuration: configuration) }
        #expect(account.loadTokenSet()?.accessToken == "replacement" && callbacks == 3)
        try service.signOut()
        #expect(!service.connectionState(configuration: configuration).isConnected)
        #expect(try await service.upcomingEvents(now: date).isEmpty)
        #expect(account.loadTokenSet() == nil)
        try cache.delete()
        #expect(try cache.load() == nil)
    }

    @Test
    func interceptedActionsKeepRecordingAndOpeningLinksSeparate() throws {
        var event = GoogleCalendarEvent(
            id: "same", title: "Project review", startDate: .now, endDate: .now.addingTimeInterval(120),
            meetingURL: URL(string: "https://meet.google.com/abc-defg-hij"),
            calendarURL: URL(string: "https://calendar.google.com/event"), attendeeEmails: []
        )
        let note = MeetingNote()
        var openings = [URL](), recordings = [UUID](), prepared = 0
        var canOpen = true, canPrepare = true
        func perform(_ action: GoogleCalendarEvent.Action) -> GoogleCalendarEvent.ActionResult {
            event.perform(action, open: { openings.append($0); return canOpen },
                          prepare: { prepared += 1; return canPrepare ? note : nil },
                          start: { recordings.append($0.id) })
        }
        #expect(perform(.join) == .opened)
        #expect(openings == [event.meetingURL!] && recordings.isEmpty && prepared == 0)
        #expect(perform(.openCalendar) == .opened)
        #expect(openings == [event.meetingURL!, event.calendarURL!] && recordings.isEmpty && prepared == 0)
        #expect(perform(.record) == .recording(note))
        #expect(recordings == [note.id] && openings.count == 2 && prepared == 1)
        #expect(perform(.joinAndRecord) == .recording(note))
        #expect(recordings == [note.id, note.id] && openings.count == 3 && prepared == 2)
        canOpen = false
        #expect(perform(.joinAndRecord) == .linkFailed)
        #expect(recordings.count == 2 && openings.count == 4)
        canPrepare = false
        #expect(perform(.joinAndRecord) == .unavailable)
        #expect(recordings.count == 2 && openings.count == 4)
        event.meetingURL = URL(string: "https://unrelated.invalid/meeting")
        event.calendarURL = URL(string: "file:///tmp/invalid")
        #expect(perform(.join) == .unavailable)
        #expect(perform(.openCalendar) == .unavailable)
        #expect(perform(.joinAndRecord) == .unavailable)
        #expect(recordings.count == 2 && openings.count == 4)
    }
}

private final class CalendarAccountFixture: GoogleCalendarTokenStoring, @unchecked Sendable {
    enum Boundary { case list, event, refresh }
    private let lock = NSLock()
    private var requestedReplacement: Boundary?
    private var title = "Review"
    private var token: GoogleCalendarTokenSet?
    private var tokens = 0
    private var events = 0
    var exchanges: Int { lock.withLock { tokens } }
    var eventCalls: Int { lock.withLock { events } }
    func setTitle(_ value: String) { lock.withLock { title = value } }
    func loadTokenSet() -> GoogleCalendarTokenSet? { lock.withLock { token } }
    func saveTokenSet(_ tokenSet: GoogleCalendarTokenSet) { lock.withLock { token = tokenSet } }
    func deleteTokenSet() { lock.withLock { token = nil } }

    func arrangeReplacement(at boundary: Boundary) {
        lock.withLock {
            token = .init(accessToken: "original", refreshToken: "fixture",
                          expiresAt: boundary == .refresh ? .distantPast : .distantFuture,
                          idToken: nil, cacheScope: UUID())
            requestedReplacement = boundary
        }
    }

    func reply(_ url: URL) throws -> String {
        try lock.withLock {
            let boundary: Boundary
            let result: String
            if url.host == "oauth2.googleapis.com" {
                tokens += 1
                boundary = .refresh
                result = #"{"access_token":"fixture-\#(tokens)","refresh_token":"fixture","expires_in":3600}"#
            } else if url.host == "www.googleapis.com", url.path.hasSuffix("/calendarList") {
                boundary = .list
                result = requestedReplacement == .event
                    ? #"{"items":[{"id":"primary@example.invalid"},{"id":"secondary@example.invalid"}]}"#
                    : #"{"items":[{"id":"primary@example.invalid"}]}"#
            } else if url.host == "www.googleapis.com", url.path.hasSuffix("/events") {
                events += 1
                boundary = .event
                result = #"{"items":[{"id":"same","summary":"\#(title)","hangoutLink":"https://meet.google.com/abc-defg-hij","htmlLink":"https://calendar.google.com/event","start":{"dateTime":"2034-01-01T12:03:00Z"},"end":{"dateTime":"2034-01-01T12:30:00Z"}}]}"#
            } else { throw URLError(.unsupportedURL) }
            if requestedReplacement == boundary {
                token = .init(accessToken: "replacement", refreshToken: nil,
                              expiresAt: .distantFuture, idToken: nil, cacheScope: UUID())
                requestedReplacement = nil
            }
            return result
        }
    }
}

private final class CalendarFixtureProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var owner: CalendarAccountFixture?
    static func install(_ value: CalendarAccountFixture?) { lock.withLock { owner = value } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let url = request.url, let owner = Self.lock.withLock({ Self.owner }),
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                 headerFields: ["Content-Type": "application/json"])
            else { throw URLError(.badServerResponse) }
            let body = try owner.reply(url)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
