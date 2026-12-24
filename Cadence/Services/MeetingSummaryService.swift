import Foundation

protocol SummaryProvider: Sendable {
    func generateSummary(for note: MeetingNote) -> MeetingSummary
}

struct MeetingSummaryService: Sendable {
    private let provider: any SummaryProvider

    init(configuration: MeetingSummaryConfiguration = MeetingSummaryConfiguration()) {
        self.provider = Self.provider(for: configuration.provider)
    }

    init(provider: any SummaryProvider) {
        self.provider = provider
    }

    func generateSummary(for note: MeetingNote) -> MeetingSummary {
        provider.generateSummary(for: note)
    }

    private static func provider(for option: MeetingSummaryProviderOption) -> any SummaryProvider {
        switch option {
        case .localHeuristic:
            return LocalHeuristicSummaryProvider()
        }
    }
}

struct LocalHeuristicSummaryProvider: SummaryProvider {
    func generateSummary(for note: MeetingNote) -> MeetingSummary {
        let noteLines = Self.cleanedLines(from: note.userNotes)
        let transcriptLines = Self.collapsedTranscriptSegments(note.transcriptSegments)
            .flatMap { Self.cleanedLines(from: $0.text) }
        let allLines = noteLines + transcriptLines

        let overview = Self.overview(title: note.displayTitle, noteLines: noteLines, transcriptLines: transcriptLines)
        let decisions = Self.extractLines(from: allLines, prefixes: ["decision:", "decided:", "decisions:"])
        let actionItems = Self.extractLines(from: allLines, prefixes: ["action:", "todo:", "follow up:", "follow-up:"])
            .map(Self.actionItem)
        let openQuestions = Self.extractQuestions(from: allLines)
        let followUpDraft = Self.followUpDraft(title: note.displayTitle, overview: overview, actionItems: actionItems)

        return MeetingSummary(
            overview: overview,
            decisions: decisions,
            actionItems: actionItems,
            openQuestions: openQuestions,
            followUpDraft: followUpDraft
        )
    }

    private static func overview(title: String, noteLines: [String], transcriptLines: [String]) -> String {
        if let firstNote = noteLines.first {
            return firstNote
        }

        if let firstTranscript = transcriptLines.first {
            return firstTranscript
        }

        return "\(title) has no meeting content yet."
    }

    private static func extractLines(from lines: [String], prefixes: [String]) -> [String] {
        lines.compactMap { line in
            let lowercased = line.lowercased()
            guard let prefix = prefixes.first(where: { lowercased.hasPrefix($0) }) else { return nil }
            return line.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        .filter { !$0.isEmpty }
    }

    private static func extractQuestions(from lines: [String]) -> [String] {
        lines.filter { line in
            let lowercased = line.lowercased()
            return line.hasSuffix("?") ||
                lowercased.hasPrefix("question:") ||
                lowercased.hasPrefix("open question:")
        }
        .map { line in
            line.replacingOccurrences(of: "question:", with: "", options: [.caseInsensitive, .anchored])
                .replacingOccurrences(of: "open question:", with: "", options: [.caseInsensitive, .anchored])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        .filter { !$0.isEmpty }
    }

    private static func actionItem(from line: String) -> MeetingActionItem {
        let components = line.components(separatedBy: " - ")
        if components.count >= 2 {
            return MeetingActionItem(
                text: components.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespacesAndNewlines),
                owner: components[0].trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        return MeetingActionItem(text: line)
    }

    private static func followUpDraft(title: String, overview: String, actionItems: [MeetingActionItem]) -> String {
        var lines = [
            "Subject: \(title) follow-up",
            "",
            "Hi all,",
            "",
            overview,
            ""
        ]

        if !actionItems.isEmpty {
            lines.append("Next steps:")
            lines += actionItems.map { item in
                if let owner = item.owner, !owner.isEmpty {
                    return "- \(owner): \(item.text)"
                }
                return "- \(item.text)"
            }
            lines.append("")
        }

        lines.append("Thanks,")
        return lines.joined(separator: "\n")
    }

    private static func cleanedLines(from text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .flatMap { $0.components(separatedBy: ". ") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func collapsedTranscriptSegments(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        var collapsed = [TranscriptSegment]()

        for segment in segments {
            if let lastIndex = collapsed.indices.last,
               shouldMergeAdjacentTranscript(collapsed[lastIndex], with: segment) {
                collapsed[lastIndex].endTime = max(collapsed[lastIndex].endTime, segment.endTime)
            } else {
                collapsed.append(segment)
            }
        }

        return collapsed
    }

    private static func shouldMergeAdjacentTranscript(_ previous: TranscriptSegment, with next: TranscriptSegment) -> Bool {
        normalizedTranscriptText(previous.text) == normalizedTranscriptText(next.text) &&
            !normalizedTranscriptText(previous.text).isEmpty &&
            previous.speaker == next.speaker &&
            previous.captureSource == next.captureSource &&
            previous.effectiveOrigin == next.effectiveOrigin &&
            previous.recordingID == next.recordingID
    }

    private static func normalizedTranscriptText(_ text: String) -> String {
        text
            .lowercased()
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum MeetingMarkdownFormatter {
    static func markdown(for note: MeetingNote) -> String {
        var lines = [
            "# \(note.displayTitle)",
            "",
            "Created: \(note.createdAt.formatted(date: .abbreviated, time: .shortened))",
            "Updated: \(note.updatedAt.formatted(date: .abbreviated, time: .shortened))",
            ""
        ]

        if let summary = note.summary {
            lines += [
                "## Summary",
                "",
                summary.overview,
                ""
            ]

            lines += section("Decisions", items: summary.decisions)
            lines += section("Action Items", items: summary.actionItems.map { item in
                if let owner = item.owner, !owner.isEmpty {
                    return "\(owner): \(item.text)"
                }
                return item.text
            })
            lines += section("Open Questions", items: summary.openQuestions)

            if !summary.followUpDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines += [
                    "## Follow-up Draft",
                    "",
                    summary.followUpDraft,
                    ""
                ]
            }
        }

        if !note.userNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines += [
                "## Notes",
                "",
                note.userNotes,
                ""
            ]
        }

        if !note.transcriptSegments.isEmpty {
            lines += [
                "## Transcript",
                ""
            ]
            lines += collapsedTranscriptSegments(note.transcriptSegments).map { segment in
                "- [\(timestamp(segment.startTime))] \(transcriptLine(for: segment, in: note))"
            }
            lines.append("")
        }

        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    private static func section(_ title: String, items: [String]) -> [String] {
        guard !items.isEmpty else { return [] }
        return [
            "## \(title)",
            ""
        ] + items.map { "- \($0)" } + [""]
    }

    private static func timestamp(_ seconds: TimeInterval) -> String {
        let totalSeconds = max(Int(seconds.rounded()), 0)
        return String(format: "%02d:%02d", totalSeconds / 60, totalSeconds % 60)
    }

    private static func transcriptLine(for segment: TranscriptSegment, in note: MeetingNote) -> String {
        // Prefer a user-assigned Speaker identity; fall back to the capture-source
        // proxy label. If neither is present, emit the text with no speaker prefix.
        let label: String?
        if let speakerID = segment.speakerID,
           let speaker = note.effectiveSpeakers.first(where: { $0.id == speakerID }) {
            label = speaker.displayName
        } else {
            label = segment.speakerDisplayName
        }
        guard let label, !label.isEmpty else {
            return segment.text
        }
        return "\(label): \(segment.text)"
    }

    private static func collapsedTranscriptSegments(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        var collapsed = [TranscriptSegment]()

        for segment in segments {
            if let lastIndex = collapsed.indices.last,
               shouldMergeAdjacentTranscript(collapsed[lastIndex], with: segment) {
                collapsed[lastIndex].endTime = max(collapsed[lastIndex].endTime, segment.endTime)
            } else {
                collapsed.append(segment)
            }
        }

        return collapsed
    }

    private static func shouldMergeAdjacentTranscript(_ previous: TranscriptSegment, with next: TranscriptSegment) -> Bool {
        normalizedTranscriptText(previous.text) == normalizedTranscriptText(next.text) &&
            !normalizedTranscriptText(previous.text).isEmpty &&
            previous.speaker == next.speaker &&
            previous.captureSource == next.captureSource &&
            previous.effectiveOrigin == next.effectiveOrigin &&
            previous.recordingID == next.recordingID
    }

    private static func normalizedTranscriptText(_ text: String) -> String {
        text
            .lowercased()
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// An ephemeral, verbatim source for one follow-up. This never consumes the
/// generated summary, nearby speech, user notes or another recording's draft.
struct MeetingFollowUpSource: Sendable {
    let noteID: UUID
    let segmentID: UUID
    let passages: [String]
    private let blockReference: String
    private(set) var speakerName: String?
    var attribution: String { speakerName.map { "labeled " + $0 } ?? "speaker unconfirmed" }
    var citation: String { blockReference + " · " + attribution }
    private var segment: TranscriptSegment
    private let passageRanges: [Range<Int>]

    init?(note: MeetingNote, segmentID: UUID) {
        guard let segment = Self.uniqueSegment(in: note, id: segmentID),
              let reference = Self.reference(for: segment, in: note) else { return nil }
        var passages = [String]()
        var ranges = [Range<Int>]()
        let text = segment.text
        text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .substringNotRequired]) { _, range, _, _ in
            for line in text[range].split(whereSeparator: \.isNewline) {
                guard let first = line.firstIndex(where: { !$0.isWhitespace }),
                      let last = line.lastIndex(where: { !$0.isWhitespace }) else { continue }
                let passage = line[first...last]
                let start = text.utf8.distance(from: text.startIndex, to: first)
                ranges.append(start..<(start + passage.utf8.count))
                passages.append(String(passage))
            }
        }
        self.passageRanges = ranges
        guard !passages.isEmpty else { return nil }
        self.noteID = note.id
        self.segmentID = segmentID
        self.segment = segment
        self.passages = passages
        self.blockReference = reference
        self.speakerName = Self.speakerName(for: segment, in: note)
    }

    private static func uniqueSegment(in note: MeetingNote, id: UUID) -> TranscriptSegment? {
        let matches = note.transcriptSegments.lazy.filter { $0.id == id }.prefix(2)
        return matches.count == 1 ? matches.first : nil
    }

    private static func reference(
        for segment: TranscriptSegment, in note: MeetingNote, window: ClosedRange<TimeInterval>? = nil
    ) -> String? {
        guard segment.startTime.isFinite, segment.endTime.isFinite, segment.startTime >= 0,
              segment.endTime >= segment.startTime, segment.endTime < Double(Int32.max) else { return nil }
        func time(_ seconds: TimeInterval) -> String {
            let total = Int(seconds)
            return String(format: "%02d:%02d", total / 60, total % 60)
        }
        let start = time((window?.lowerBound ?? segment.startTime).rounded(.down))
        let end = time((window?.upperBound ?? segment.endTime).rounded(.up))
        var parts = [String]()
        if let id = segment.recordingID {
            let recordings = note.effectiveAudioRecordings
            guard let index = recordings.firstIndex(where: { $0.id == id }),
                  recordings.lastIndex(where: { $0.id == id }) == index else { return nil }
            parts.append("Recording \(index + 1)")
            if note.retainedLiveDraftByRecording?[id.uuidString] != nil {
                parts.append("transcript versions differ")
            }
        } else {
            parts.append("Transcript block \((note.transcriptSegments.firstIndex { $0.id == segment.id } ?? 0) + 1)")
        }
        let label = window == nil ? "block" : "audio window"
        parts.append("\(label) \(start)–\(end)")
        if segment.origin == .liveDraft { parts.append("live draft") }
        return parts.joined(separator: " · ")
    }

    private static func speakerName(for segment: TranscriptSegment, in note: MeetingNote) -> String? {
        guard let id = segment.speakerID else { return nil }
        let matches = note.effectiveSpeakers.filter { $0.id == id }
        guard matches.count == 1 else { return nil }
        let name = matches[0].displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name.contains(where: \.isNewline) ? nil : name
    }

    /// Retain the exact byte offsets, audio windows and recording reference.
    /// A new label is the only change the reviewer can approve in place.
    private func matchingEvidence(in note: MeetingNote) -> TranscriptSegment? {
        guard note.id == noteID, let current = Self.uniqueSegment(in: note, id: segmentID),
              current.text.utf8.elementsEqual(segment.text.utf8),
              Self.reference(for: current, in: note) == blockReference else { return nil }
        var expected = segment
        expected.speakerID = current.speakerID
        return current == expected ? current : nil
    }

    func isCurrent(in note: MeetingNote) -> Bool {
        guard let current = matchingEvidence(in: note), current.speakerID == segment.speakerID else { return false }
        let label = Self.speakerName(for: current, in: note)
        return (label ?? "").utf8.elementsEqual((speakerName ?? "").utf8)
    }

    func updatingSpeaker(in note: MeetingNote) -> Self? {
        guard let current = matchingEvidence(in: note),
              let name = Self.speakerName(for: current, in: note),
              !name.utf8.elementsEqual((speakerName ?? "").utf8) else { return nil }
        var updated = self
        updated.segment = current
        updated.speakerName = name
        return updated
    }

    func passageIndices(matching search: String) -> [Int] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return Array(passages.indices) }
        let matches = passages.indices.filter { passages[$0].localizedCaseInsensitiveContains(query) }
        // The transcript search can also have matched a speaker or source.
        return matches.isEmpty ? Array(passages.indices) : matches
    }

    // Validate persisted offsets again. Missing, invalid or partial maps
    // fall back to the source block. Equal sentences are located by range.
    private func audioWindow(for passage: Range<Int>) -> ClosedRange<TimeInterval>? {
        guard segment.origin == .final, segment.recordingID != nil,
              let windows = segment.audioWindows, windows.count > 1 else { return nil }
        let bytes = segment.text.utf8
        var offset = 0
        var time = segment.startTime
        var lower: TimeInterval?
        var upper: TimeInterval?
        for window in windows {
            guard window.startUTF8 == offset, window.endUTF8 > offset, window.endUTF8 <= bytes.count,
                  window.startTime >= time, window.endTime > window.startTime,
                  window.endTime <= segment.endTime else { return nil }
            if window.endUTF8 < bytes.count,
               bytes[bytes.index(bytes.startIndex, offsetBy: window.endUTF8)] != 32 { return nil }
            if (offset..<window.endUTF8).contains(passage.lowerBound) { lower = window.startTime }
            if (offset..<window.endUTF8).contains(passage.upperBound - 1) { upper = window.endTime }
            time = window.endTime
            offset = window.endUTF8 + 1
        }
        guard offset == bytes.count + 1, let lower, let upper, lower < upper else { return nil }
        return lower...upper
    }

    func excerpt(at index: Int, in note: MeetingNote) -> MeetingAudioExcerpt? {
        guard passages.indices.contains(index), isCurrent(in: note), let recordingID = segment.recordingID,
              let range = audioWindow(for: passageRanges[index]) else { return nil }
        return .init(noteID: noteID, recordingID: recordingID, range: range)
    }

    func quote(at index: Int, in note: MeetingNote) -> String? {
        guard passages.indices.contains(index), isCurrent(in: note),
              let reference = Self.reference(for: segment, in: note, window: audioWindow(for: passageRanges[index]))
        else { return nil }
        return "“\(passages[index])”\n\n\(reference) · \(attribution)"
    }

    func draft(at index: Int, in note: MeetingNote) -> String? {
        guard let quote = quote(at: index, in: note) else { return nil }
        return Self.question + "\n\n" + quote
    }

    static let question = "Could you confirm where we landed on this point and whether anything is still open?"
}

/// Transient quotes in the user’s chosen order. Every section must still be valid
/// at copy time. Silently dropping a qualification could reverse the meaning.
struct MeetingFollowUpDraft {
    struct Item: Identifiable {
        let id = UUID()
        let source: MeetingFollowUpSource
        let index: Int

        func quote(in note: MeetingNote) -> String? { source.quote(at: index, in: note) }
    }

    static let limit = 6
    private(set) var items: [Item] = []

    var customOpening: String?

    var question: String {
        customOpening ?? (items.count == 1 ? MeetingFollowUpSource.question
            : "Could you confirm where we landed on these points and what remains open?")
    }

    var openingWarning: String? {
        guard let customOpening else { return nil }
        if customOpening.utf8.count > 4096 { return "Shorten the opening to 4 KB or less." }
        if customOpening.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Write an opening or restore the suggested question."
        }
        return nil
    }

    mutating func move(_ id: UUID, earlier: Bool) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let destination = index + (earlier ? -1 : 1)
        guard items.indices.contains(destination) else { return }
        items.swapAt(index, destination)
    }

    func contains(_ source: MeetingFollowUpSource, index: Int) -> Bool {
        items.contains { $0.source.segmentID == source.segmentID && $0.index == index }
    }

    mutating func add(_ source: MeetingFollowUpSource, index: Int, in note: MeetingNote) -> Bool {
        guard items.count < Self.limit, !contains(source, index: index),
              items.allSatisfy({ $0.source.noteID == note.id }),
              source.quote(at: index, in: note) != nil else { return false }
        items.append(Item(source: source, index: index))
        return true
    }

    mutating func acceptSpeaker(for id: UUID, reviewed: MeetingFollowUpSource, in note: MeetingNote) -> Bool {
        guard let position = items.firstIndex(where: { $0.id == id }) else { return false }
        let item = items[position]
        guard reviewed.segmentID == item.source.segmentID, reviewed.isCurrent(in: note),
              let updated = item.source.updatingSpeaker(in: note) else { return false }
        items[position] = Item(source: updated, index: item.index)
        return true
    }

    mutating func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        if items.isEmpty { customOpening = nil }
    }

    func text(in note: MeetingNote) -> String? {
        guard !items.isEmpty, openingWarning == nil else { return nil }
        var sections = [question]
        for item in items {
            guard let quote = item.quote(in: note) else { return nil }
            sections.append(quote)
        }
        return sections.joined(separator: "\n\n")
    }
}
