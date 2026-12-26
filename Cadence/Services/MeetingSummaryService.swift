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

/// Rebuilt from the current note when requested. Never index a generated
/// summary as evidence or persist a second searchable copy of a transcript.
struct MeetingEvidence {
    enum Kind: Hashable { case decision, action, question, passage }

    struct Entry {
        let segmentID: UUID?
        let kind: Kind
        let quote: String
        let body: String
        // A slice of the original logical lines, including indentation,
        // punctuation, and intervening newlines. Never saved in MeetingNote.
        var sourceLines: Substring?
        var lineNumbers: ClosedRange<Int> = 1...1
        // Only the marked line can introduce the optional Owner - Task format.
        var ownerSeparator = false

        var lineLabel: String {
            let start = lineNumbers.lowerBound, end = lineNumbers.upperBound
            return start == end ? "line \(start)" : "lines \(start)–\(end)"
        }
    }

    let blocks: [TranscriptSegment]
    let entries: [Entry]
    // Only IDs unique in the original transcript can identify a displayed
    // block. An overlapping live fragment may extend its time range.
    let uniqueBlockIndices: [UUID: Int]

    private init(blocks: [TranscriptSegment], entries: [Entry], indices: [UUID: Int]) {
        self.blocks = blocks
        self.entries = entries
        uniqueBlockIndices = indices
    }

    init(note: MeetingNote) {
        self = Self.collect(note: note, checkpoint: {})
    }

    static func forSearch(in note: MeetingNote) -> Self? {
        try? collect(note: note) { try Task.checkCancellation() }
    }

    private static func collect(note: MeetingNote, checkpoint: () throws -> Void) rethrows -> Self {
        try checkpoint()
        var result = try entries(in: note.userNotes, segmentID: nil, checkpoint: checkpoint)
        var indices = [UUID: Int]()
        var ambiguous = Set<UUID>()
        let collapsed = try TranscriptSegment.collapsed(note.transcriptSegments) { index, id in
            try checkpoint()
            if indices.updateValue(index, forKey: id) != nil { ambiguous.insert(id) }
        }
        indices.removeAll(keepingCapacity: true)
        for (index, segment) in collapsed.enumerated() {
            try checkpoint()
            if !ambiguous.contains(segment.id) { indices[segment.id] = index }
            result.append(contentsOf: try entries(in: segment.text, segmentID: segment.id, checkpoint: checkpoint))
        }
        try checkpoint()
        return Self(blocks: collapsed, entries: result, indices: indices)
    }

    func blockLabel(for id: UUID, in note: MeetingNote) -> String? {
        guard let index = uniqueBlockIndices[id] else { return nil }
        let block = blocks[index]
        let timing = MeetingFollowUpSource.reference(for: block, in: note, blockNumber: index + 1)
        let speaker = MeetingFollowUpSource.speakerName(for: block, in: note)
        let attribution = speaker.map { "labeled " + $0 } ?? "speaker unconfirmed"
        if let timing { return timing + " · " + attribution }
        var fallback = "Transcript block \(index + 1)"
        if let recordingID = block.recordingID { fallback += " · " + Self.recordingLabel(recordingID, in: note) }
        return fallback + " · timing unavailable · " + attribution
    }

    func citation(for entry: Entry, in note: MeetingNote) -> String? {
        guard let id = entry.segmentID else { return "Notes · " + entry.lineLabel }
        return blockLabel(for: id, in: note).map { $0 + " · " + entry.lineLabel }
    }

    private static let labels: [(String, Kind)] = [
        ("decision:", .decision), ("decided:", .decision), ("decisions:", .decision),
        ("action:", .action), ("todo:", .action), ("follow up:", .action), ("follow-up:", .action),
        ("question:", .question), ("open question:", .question)
    ]

    private static let qualifications = [
        "only if ", "if ", "unless ", "provided ", "subject to ", "pending ", "but ", "except ",
        "only after ", "only when ", "as long as ", "contingent on ", "on condition that ",
        "this depends on ", "this is subject to ", "if and only if ", "not until ", "otherwise "
    ]

    private static func isQualification(_ lowercased: String) -> Bool {
        qualifications.contains { lowercased.hasPrefix($0) }
    }

    private static func entries(
        in text: String, segmentID: UUID?, checkpoint: () throws -> Void
    ) rethrows -> [Entry] {
        var result = [Entry]()
        let lines = try text.split(omittingEmptySubsequences: false) { character in
            if character.isNewline { try checkpoint() }
            return character.isNewline
        }
        for (offset, line) in lines.enumerated() {
            try checkpoint()
            let number = offset + 1
            // Keep qualifiers and terminating punctuation. Split only when
            // the next sentence starts an explicit marker on this same line.
            var parts = [Substring]()
            var start = line.startIndex
            var scan = start
            while let punctuation = line[scan...].firstIndex(where: { ".!?。！？؟".contains($0) }) {
                try checkpoint()
                scan = line.index(after: punctuation)
                guard scan < line.endIndex, line[scan].isWhitespace else { continue }
                let tail = line[scan...].drop(while: \.isWhitespace)
                guard labels.contains(where: { tail.prefix($0.0.count).lowercased() == $0.0 }) else { continue }
                parts.append(line[start..<scan])
                start = tail.startIndex
                scan = start
            }
            parts.append(line[start...])
            for (position, part) in parts.enumerated() {
                try checkpoint()
                let quote = part.trimmingCharacters(in: .whitespaces)
                guard !quote.isEmpty else { continue }
                let lower = quote.lowercased()
                // Split first so a second marker on this line cannot strip
                // a condition from the preceding action or decision.
                if position == 0, let previous = result.last,
                   previous.kind == .decision || previous.kind == .action,
                   isQualification(lower) {
                    let start = previous.lineNumbers.lowerBound
                    result[result.count - 1] = Entry(segmentID: segmentID,
                        kind: quote.contains(where: { "?？؟".contains($0) }) ? .question : previous.kind,
                        quote: previous.quote + " " + quote, body: previous.body + " " + quote,
                        sourceLines: text[lines[start - 1].startIndex..<line.endIndex],
                        lineNumbers: start...number, ownerSeparator: previous.ownerSeparator)
                    continue
                }
                let label = labels.first { lower.hasPrefix($0.0) }
                let body = quote.dropFirst(label?.0.count ?? 0).trimmingCharacters(in: .whitespaces)
                guard !body.isEmpty else { continue }
                var kind = label?.1 ?? .passage
                if quote.contains("?") || quote.contains("？") || quote.contains("؟") {
                    kind = .question
                }
                result.append(Entry(segmentID: segmentID, kind: kind, quote: quote, body: body,
                                    sourceLines: line, lineNumbers: number...number,
                                    ownerSeparator: kind == .action && body.contains(" - ")))
            }
        }
        return result
    }

    static func recordingLabel(_ id: UUID, in note: MeetingNote) -> String {
        let recordings = note.effectiveAudioRecordings
        guard let index = recordings.firstIndex(where: { $0.id == id }),
              recordings.lastIndex(where: { $0.id == id }) == index else {
            return "Recording unconfirmed"
        }
        return "Recording \(index + 1)"
    }

    static func timestamp(_ seconds: TimeInterval) -> String {
        guard seconds >= 0, let total = Int(exactly: seconds.rounded()) else { return "Unknown time" }
        return String(format: "%02lld:%02lld", Int64(total / 60), Int64(total % 60))
    }

    private static func terms(_ text: String) -> Set<String> {
        Set(text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
    }

    struct Query {
        let kind: Kind?
        let keywords: Set<String>
        let numbers: Set<String>
        private let subjects: Set<String>
        // Preserve numeric structure. Splitting on punctuation made 12.50
        // indistinguishable from two unrelated values, 12 and 50.
        private let measures: Set<String>
        private static let measure = try! NSRegularExpression(
            pattern: #"(?<![\p{L}\p{N}_])(?:[$€£¥₹]\h*)?[+-]?\d+(?:[.,:/-]\d+)*(?:\h*[%‰])?(?![\p{L}\p{N}_])"#
        )

        private static func measures(in text: String) -> [String] {
            measure.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
                guard let range = Range(match.range, in: text) else { return nil }
                return String(text[range].filter { !$0.isWhitespace })
            }
        }

        private func matchesMeasure(_ value: String, requested: String) -> Bool {
            if value == requested { return true }
            guard let first = value.first, "$€£¥₹".contains(first) else { return false }
            return value.dropFirst() == requested
        }

        init(_ query: String) {
            let words = MeetingEvidence.terms(query)
            let requested: Kind?
            if !words.isDisjoint(with: ["decision", "decisions", "decided", "decide"]) { requested = .decision }
            else if !words.isDisjoint(with: ["action", "actions", "todo", "todos"]) ||
                words.isSuperset(of: ["next", "steps"]) { requested = .action }
            else if !words.isDisjoint(with: ["questions", "question"]) { requested = .question }
            else { requested = nil }
            var terms = words.subtracting(["a", "an", "the", "find", "show", "me", "about", "are", "did", "do", "does", "for", "in",
                "is", "of", "on", "what", "when", "where", "which", "who", "with", "was", "were", "we", "this", "meeting"])
            switch requested {
            case .decision: terms.subtract(["decision", "decisions", "decided", "decide", "made"])
            case .action: terms.subtract(["action", "actions", "item", "items", "todo", "todos", "next", "steps", "open"])
            case .question: terms.subtract(["question", "questions", "open", "still"])
            case .passage, nil: break
            }
            kind = requested
            keywords = terms
            measures = Set(Self.measures(in: query))
            numbers = terms.filter { $0.contains(where: { $0.isNumber }) }
            subjects = terms.subtracting(numbers).subtracting([
                "how", "much", "many", "any", "there", "mention", "mentioned", "mentions",
                "say", "said", "around", "amount", "date", "time", "at", "to", "and", "or"
            ])
        }

        private func excerpt(_ text: String) -> String {
            var anchor = text.startIndex
            if !keywords.isEmpty {
                var position = text.startIndex
                while position < text.endIndex {
                    guard let token = text.rangeOfCharacter(from: .alphanumerics, range: position..<text.endIndex) else { break }
                    let end = text.rangeOfCharacter(from: .alphanumerics.inverted, range: token.upperBound..<text.endIndex)?.lowerBound ?? text.endIndex
                    if keywords.contains(text[token.lowerBound..<end].lowercased()) {
                        anchor = token.lowerBound
                        break
                    }
                    position = end
                }
            }
            let lower = text.index(anchor, offsetBy: -36, limitedBy: text.startIndex) ?? text.startIndex
            let upper = text.index(lower, offsetBy: 240, limitedBy: text.endIndex) ?? text.endIndex
            return (lower == text.startIndex ? "" : "…") + String(text[lower..<upper]) + (upper == text.endIndex ? "" : "…")
        }

        struct Match {
            let entry: Entry
            let score: Int
            let snippet: String
        }

        func match(_ entry: Entry) -> Match? {
            if let kind, entry.kind != kind { return nil }
            if keywords.isEmpty {
                return kind == nil ? nil : Match(entry: entry, score: 0, snippet: excerpt(entry.quote))
            }
            if !numbers.isEmpty { return numericMatch(entry) }
            let matched = MeetingEvidence.terms(entry.body).intersection(keywords)
            guard !matched.isEmpty else { return nil }
            return Match(entry: entry, score: matched.count, snippet: excerpt(entry.quote))
        }

        // A transcript block can span the whole meeting. Require both the
        // measure and its subject in the actual excerpt the user will see.
        private func numericMatch(_ entry: Entry) -> Match? {
            let text = entry.quote
            guard text.contains(where: \.isNumber) else { return nil }
            var best: Match?

            func consider(_ range: Range<String.Index>) {
                guard !Task.isCancelled, !range.isEmpty else { return }
                guard text[range].contains(where: \.isNumber) else { return }
                let passage = String(text[range])
                // For a long unpunctuated turn, inspect a bounded window at
                // each candidate. Never manufacture a number by slicing a word.
                func check(_ window: Substring) {
                    let value = String(window)
                    let available = MeetingEvidence.terms(value)
                    guard available.isSuperset(of: numbers),
                          subjects.isEmpty || !available.isDisjoint(with: subjects) else { return }
                    let score = available.intersection(keywords).count
                    guard score > (best?.score ?? -1) else { return }
                    if !measures.isEmpty {
                        let values = Self.measures(in: value)
                        guard measures.allSatisfy({ requested in
                            values.contains { matchesMeasure($0, requested: requested) }
                        }) else { return }
                    }
                    let prefix = range.lowerBound == text.startIndex && window.startIndex == passage.startIndex ? "" : "…"
                    let suffix = range.upperBound == text.endIndex && window.endIndex == passage.endIndex ? "" : "…"
                    best = Match(entry: entry, score: score, snippet: prefix + value + suffix)
                }

                guard passage.index(passage.startIndex, offsetBy: 241, limitedBy: passage.endIndex) != nil else {
                    check(passage[...])
                    return
                }
                var scan = passage.startIndex
                while scan < passage.endIndex, !Task.isCancelled, best?.score != keywords.count {
                    guard let digit = passage[scan...].firstIndex(where: \.isNumber) else { return }
                    let afterWord = passage[digit...].firstIndex(where: \.isWhitespace) ?? passage.endIndex
                    scan = afterWord
                    var lower = passage.index(digit, offsetBy: -112, limitedBy: passage.startIndex) ?? passage.startIndex
                    if lower != passage.startIndex {
                        guard let boundary = passage[lower..<digit].firstIndex(where: \.isWhitespace) else { continue }
                        lower = passage.index(after: boundary)
                    }
                    var upper = passage.index(lower, offsetBy: 240, limitedBy: passage.endIndex) ?? passage.endIndex
                    if upper != passage.endIndex {
                        guard upper > digit, let boundary = passage[digit..<upper].lastIndex(where: \.isWhitespace) else { continue }
                        upper = boundary
                    }
                    guard lower <= digit, upper >= afterWord else { continue }
                    check(passage[lower..<upper])
                }
            }

            var pending: Range<String.Index>?
            text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .substringNotRequired]) { _, range, _, stop in
                if Task.isCancelled { stop = true; return }
                if let earlier = pending {
                    let start = text[range].drop(while: \.isWhitespace).prefix(32).lowercased()
                    if MeetingEvidence.isQualification(start) {
                        pending = earlier.lowerBound..<range.upperBound
                        return
                    }
                    consider(earlier)
                    if best?.score == keywords.count { stop = true; return }
                }
                pending = range
            }
            if !Task.isCancelled, best?.score != keywords.count {
                consider(pending ?? (text.startIndex..<text.endIndex))
            }
            return best
        }
    }

    func matches(_ parsed: Query) -> [Query.Match] {
        var best = [Query.Match]()
        for entry in entries {
            if Task.isCancelled { return [] }
            if let id = entry.segmentID, uniqueBlockIndices[id] == nil { continue }
            guard let match = parsed.match(entry) else { continue }
            let index = best.firstIndex { $0.score < match.score } ?? best.count
            guard index < 4 else { continue }
            best.insert(match, at: index)
            if best.count > 4 { best.removeLast() }
        }
        return best
    }

}

extension MeetingSummary {
    /// Compare the actual projection, ignoring regenerated IDs and generation
    /// time. A saved draft from a different title must also be reviewed.
    func reflects(_ note: MeetingNote, evidence: MeetingEvidence) -> Bool {
        matchesProjection(LocalHeuristicSummaryProvider().generateSummary(for: note, evidence: evidence))
    }

    fileprivate func matchesProjection(_ fresh: MeetingSummary) -> Bool {
        func identical(_ lhs: [String], _ rhs: [String]) -> Bool {
            lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { left, right in
                left.utf8.elementsEqual(right.utf8)
            }
        }
        return overview.utf8.elementsEqual(fresh.overview.utf8) && identical(decisions, fresh.decisions)
            && identical(openQuestions, fresh.openQuestions) && followUpDraft.utf8.elementsEqual(fresh.followUpDraft.utf8)
            && actionItems.count == fresh.actionItems.count
            && zip(actionItems, fresh.actionItems).allSatisfy { saved, current in
                saved.text.utf8.elementsEqual(current.text.utf8)
                    && saved.owner.map { Data($0.utf8) } == current.owner.map { Data($0.utf8) }
                    && saved.dueDate == current.dueDate && saved.isComplete == current.isComplete
            }
    }
}

/// Resolve only claims reproduced from the current note, in the same order
/// as the local summary provider. Never search by claim text or guess which
/// of two identical quotes is the source.
struct MeetingRecapSources {
    struct Citation {
        let label: String
        let original: Substring?
    }

    let overview: Citation?
    let byKind: [MeetingEvidence.Kind: [Citation]]

    init?(summary: MeetingSummary, note: MeetingNote) {
        let evidence = MeetingEvidence(note: note)
        guard summary.reflects(note, evidence: evidence) else { return nil }
        var labels = [UUID: String]()
        func resolve(_ entry: MeetingEvidence.Entry) -> Citation {
            guard let id = entry.segmentID else {
                return Citation(label: "Notes · " + entry.lineLabel, original: entry.sourceLines)
            }
            guard let label = labels[id] ?? evidence.blockLabel(for: id, in: note) else {
                return Citation(label: "Source ambiguous", original: nil)
            }
            labels[id] = label
            return Citation(label: label + " · " + entry.lineLabel, original: entry.sourceLines)
        }
        overview = evidence.entries.first.map(resolve)
        var grouped = [MeetingEvidence.Kind: [Citation]]()
        for entry in evidence.entries where entry.kind != .passage {
            grouped[entry.kind, default: []].append(resolve(entry))
        }
        byKind = grouped
    }
}

struct LocalHeuristicSummaryProvider: SummaryProvider {
    func generateSummary(for note: MeetingNote) -> MeetingSummary {
        generateSummary(for: note, evidence: MeetingEvidence(note: note))
    }

    func generateSummary(for note: MeetingNote, evidence: MeetingEvidence) -> MeetingSummary {
        let overview: String
        if let first = evidence.entries.first {
            // Keep explicit decisions and questions with their qualifications.
            if first.kind == .passage, first.quote.count > 400 {
                // A final segment may contain a whole meeting. Mark excerpts
                // visibly rather than presenting a truncated passage as final.
                overview = String(first.quote.prefix(400)) + "…"
            } else {
                overview = first.quote
            }
        } else {
            overview = "\(note.displayTitle) has no meeting content yet."
        }
        let decisions = evidence.entries.filter { $0.kind == .decision }.map(\.body)
        let actionItems = evidence.entries.filter { $0.kind == .action }.map { Self.actionItem(from: $0) }
        let openQuestions = evidence.entries.filter { $0.kind == .question }.map(\.body)
        let followUpDraft = Self.followUpDraft(title: note.displayTitle, overview: overview, actionItems: actionItems)

        return MeetingSummary(
            overview: overview,
            decisions: decisions,
            actionItems: actionItems,
            openQuestions: openQuestions,
            followUpDraft: followUpDraft
        )
    }

    private static func actionItem(from entry: MeetingEvidence.Entry) -> MeetingActionItem {
        let line = entry.body
        guard entry.ownerSeparator else { return MeetingActionItem(text: line) }
        let components = line.components(separatedBy: " - ")
        if components.count >= 2 {
            return MeetingActionItem(
                text: components.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespacesAndNewlines),
                owner: components[0].trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        return MeetingActionItem(text: line)
    }

    static func subject(for title: String) -> String {
        let singleLine = title.split(whereSeparator: \.isNewline).joined(separator: " ")
        return "Subject: \(singleLine) follow-up"
    }

    private static func followUpDraft(title: String, overview: String, actionItems: [MeetingActionItem]) -> String {
        var lines = [
            subject(for: title),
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
}

enum MeetingMarkdownDelivery {
    case copied, exported, cancelled, noteChanged, clipboardChanged, copyFailed, exportFailed

    /// Complete a save-panel request against the current note. A cancelled or
    /// stale review must never open the destination, even if it already exists.
    static func export(reviewed: MeetingNote, current: MeetingNote?, destination: URL?) -> Self {
        guard let destination else { return .cancelled }
        guard current?.matchesReviewedReport(reviewed) == true else { return .noteChanged }
        do {
            try MeetingMarkdownFormatter.markdown(for: reviewed).write(
                to: destination, atomically: true, encoding: .utf8
            )
            return .exported
        } catch {
            return .exportFailed
        }
    }
}

extension MeetingNote {
    /// Swift String equality allows equivalent Unicode spellings. Sharing a
    /// reviewed version must also preserve the bytes of its displayed fields.
    func matchesReviewedReport(_ other: MeetingNote) -> Bool {
        guard id == other.id, updatedAt == other.updatedAt, self == other,
              title.utf8.elementsEqual(other.title.utf8),
              userNotes.utf8.elementsEqual(other.userNotes.utf8),
              zip(transcriptSegments, other.transcriptSegments).allSatisfy({ lhs, rhs in
                  lhs.text.utf8.elementsEqual(rhs.text.utf8)
              }),
              zip(speakers ?? [], other.speakers ?? []).allSatisfy({ lhs, rhs in
                  lhs.displayName.utf8.elementsEqual(rhs.displayName.utf8)
              }) else { return false }
        if let summary, let saved = other.summary {
            return summary.matchesProjection(saved)
        }
        return true
    }
}

enum MeetingMarkdownFormatter {
    static func heading(for note: MeetingNote, report: String? = nil) -> String {
        let title = note.displayTitle
        if title.range(of: #"\A[\p{L}\p{M}\p{N} ,()’'–—-]+\z"#, options: .regularExpression) != nil {
            return "# " + (report.map { $0 + ": " } ?? "") + title
        }
        return "# " + (report ?? "Meeting note") + "\n\n" + LiteralMarkdown.block(title)
    }

    static func markdown(for note: MeetingNote) -> String {
        var lines = [
            heading(for: note),
            "",
            "Created: \(note.createdAt.formatted(date: .abbreviated, time: .shortened))",
            "Updated: \(note.updatedAt.formatted(date: .abbreviated, time: .shortened))",
            ""
        ]

        if let summary = note.summary {
            let sources = MeetingRecapSources(summary: summary, note: note)
            if sources == nil {
                lines += ["**Saved recap needs review.** The summary and follow-up below differ from the current source. Check the original notes and transcript before sharing.", ""]
            }
            lines += [
                "## Summary",
                "",
                LiteralMarkdown.block(summary.overview),
                ""
            ]

            if let first = sources?.overview {
                lines += [LiteralMarkdown.block("Source · " + first.label), ""]
            }
            lines += section("Decisions", items: summary.decisions, citations: sources?.byKind[.decision])
            lines += section("Action Items", items: summary.actionItems.map { item in
                if let owner = item.owner, !owner.isEmpty {
                    return "\(owner): \(item.text)"
                }
                return item.text
            }, citations: sources?.byKind[.action])
            lines += section("Open Questions", items: summary.openQuestions, citations: sources?.byKind[.question])

            if !summary.followUpDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines += [
                    "## Follow-up Draft",
                    "",
                    LiteralMarkdown.block(summary.followUpDraft),
                    ""
                ]
            }
        }

        if !note.userNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines += [
                "## Notes",
                "",
                LiteralMarkdown.block(note.userNotes),
                ""
            ]
        }

        if !note.transcriptSegments.isEmpty {
            lines += [
                "## Transcript",
                ""
            ]
            let counts = note.transcriptSegments.reduce(into: [UUID: Int]()) { $0[$1.id, default: 0] += 1 }
            let transcript = TranscriptSegment.collapsed(note.transcriptSegments).enumerated().map { index, segment in
                guard counts[segment.id] == 1 else { return "- [Source ambiguous] " + segment.text }
                let reference = MeetingFollowUpSource.reference(for: segment, in: note, blockNumber: index + 1)
                    ?? "Source timing unavailable"
                return "- [\(reference)] \(transcriptLine(for: segment, in: note))"
            }.joined(separator: "\n")
            lines += [LiteralMarkdown.block(transcript), ""]
        }

        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    private static func section(
        _ title: String, items: [String], citations: [MeetingRecapSources.Citation]?
    ) -> [String] {
        guard !items.isEmpty else { return [] }
        let content = items.enumerated().map { index, item in
            let claim = "- " + item
            guard let citations, citations.count == items.count else { return claim }
            return claim + "\n  Source · " + citations[index].label
        }
        return ["## \(title)", "", LiteralMarkdown.block(content.joined(separator: "\n")), ""]
    }

    private static func transcriptLine(for segment: TranscriptSegment, in note: MeetingNote) -> String {
        if let name = MeetingFollowUpSource.speakerName(for: segment, in: note) {
            return "\(name): \(segment.text)"
        }
        if segment.speakerID != nil { return "Speaker unconfirmed: " + segment.text }
        guard let source = segment.speakerDisplayName, !source.isEmpty else { return segment.text }
        return "\(source): \(segment.text)"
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
    private let recording: MeetingAudioRecordingMetadata?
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
        self.recording = segment.recordingID.flatMap { id in note.effectiveAudioRecordings.first { $0.id == id } }
        self.speakerName = Self.speakerName(for: segment, in: note)
    }

    private static func uniqueSegment(in note: MeetingNote, id: UUID) -> TranscriptSegment? {
        let matches = note.transcriptSegments.lazy.filter { $0.id == id }.prefix(2)
        return matches.count == 1 ? matches.first : nil
    }

    fileprivate static func reference(
        for segment: TranscriptSegment, in note: MeetingNote, blockNumber: Int? = nil, window: ClosedRange<TimeInterval>? = nil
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
            if recordings[index].hasAudioWriteGap == true { parts.append("audio incomplete") }
            if recordings[index].sourceIsUnknown == true { parts.append("input unknown") }
            if note.retainedLiveDraftByRecording?[id.uuidString] != nil {
                parts.append("transcript versions differ")
            }
        } else {
            let ordinal = blockNumber ?? ((note.transcriptSegments.firstIndex { $0.id == segment.id } ?? 0) + 1)
            parts.append("Transcript block \(ordinal)")
        }
        let label = window == nil ? "block" : "audio window"
        parts.append("\(label) \(start)–\(end)")
        if segment.origin == .liveDraft { parts.append("live draft") }
        return parts.joined(separator: " · ")
    }

    fileprivate static func speakerName(for segment: TranscriptSegment, in note: MeetingNote) -> String? {
        guard let id = segment.speakerID else { return nil }
        let matches = note.effectiveSpeakers.filter { $0.id == id }
        guard matches.count == 1 else { return nil }
        let name = matches[0].displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains(where: \.isNewline),
              note.effectiveSpeakers.filter({
                  $0.displayName.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(name) == .orderedSame
              }).count == 1 else { return nil }
        return name
    }

    /// Retain the exact byte offsets, audio windows and recording reference.
    /// A new label is the only change the reviewer can approve in place.
    private func matchingEvidence(in note: MeetingNote) -> TranscriptSegment? {
        guard note.id == noteID, let current = Self.uniqueSegment(in: note, id: segmentID),
              current.text.utf8.elementsEqual(segment.text.utf8),
              Self.reference(for: current, in: note) == blockReference else { return nil }
        if let recording {
            // Reverting a final pass can legitimately restore the same live
            // passage with a new processing state. Check the recording itself.
            guard let live = note.effectiveAudioRecordings.first(where: { $0.id == recording.id }),
                  live.fileName.utf8.elementsEqual(recording.fileName.utf8),
                  live.createdAt == recording.createdAt, live.source == recording.source,
                  live.duration == recording.duration, live.frameCount == recording.frameCount,
                  live.sampleRate == recording.sampleRate, live.hasAudioWriteGap == recording.hasAudioWriteGap,
                  live.sourceIsUnknown == recording.sourceIsUnknown else { return nil }
        }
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
        guard segment.origin == .final, let recording, recording.hasAudioWriteGap != true,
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

    /// Identical quotes can appear in multiple meetings and even at the same
    /// time. Bind the visible order and source selection as well as the words.
    struct ReviewedCopy: Equatable {
        fileprivate let noteID: UUID
        fileprivate let itemIDs: [UUID]
        let text: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.noteID == rhs.noteID && lhs.itemIDs == rhs.itemIDs && lhs.text.utf8.elementsEqual(rhs.text.utf8)
        }

        @MainActor
        func copy(using board: any DictationPasteboardWriting, currentDraft: () -> MeetingFollowUpDraft,
                  currentNote: () -> MeetingNote?) -> PasteboardWriteOutcome {
            let generation = board.changeCount
            func stillReviewed() -> Bool {
                guard let note = currentNote(), note.id == noteID else { return false }
                return currentDraft().reviewedCopy(in: note) == self
            }
            guard !Task.isCancelled, stillReviewed() else { return .ownershipChanged }
            return board.replaceContents(with: text, ifUnchangedSince: generation, authorized: stillReviewed)
        }
    }

    func reviewedCopy(in note: MeetingNote) -> ReviewedCopy? {
        guard let text = text(in: note) else { return nil }
        return ReviewedCopy(noteID: note.id, itemIDs: items.map(\.id), text: text)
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
