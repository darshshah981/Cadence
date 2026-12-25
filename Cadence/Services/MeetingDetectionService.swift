import Foundation

/// Only these values cross into Notification Center. The provider event
/// identifier, account, attendees and links never become notification metadata.
struct CalendarMeetingReminder: Sendable {
    let identifier = "cadence-meeting-" + UUID().uuidString
    let body: String

    init(event: GoogleCalendarEvent, includeTitle: Bool = false) {
        let title = includeTitle ? event.title.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        body = title.isEmpty ? "Open Cadence to review your upcoming meeting." : title
    }
}

struct MeetingDetectionService: Sendable {
    var promptWindow: TimeInterval = 5 * 60

    func nextPrompt(
        from events: [GoogleCalendarEvent],
        now: Date = Date(),
        promptedEventIDs: Set<String>
    ) -> GoogleCalendarEvent? {
        events
            .filter(\.isMeetingCandidate)
            .filter { $0.startsWithin(promptWindow, from: now) }
            .filter { !promptedEventIDs.contains($0.id) }
            .sorted { $0.startDate < $1.startDate }
            .first
    }
}
