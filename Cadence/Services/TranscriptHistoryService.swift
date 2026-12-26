import Foundation

/// A repair belongs to exactly one interrupted dictation. It has no
/// destination, provider or persistence path. Recheck at clipboard commit.
enum InterruptedDictationSource {
    case saved(TranscriptHistoryItem)
    case temporary(UUID)

    private func currentWords(archive: TranscriptHistoryArchive, retention: TranscriptHistoryRetention,
                              now: ContinuousClock.Instant) -> (String, DictationDeliveryNotice)? {
        switch self {
        case .saved(let item):
            guard let notice = item.deliveryNotice, (!item.isComposeResult || notice == .checkEditor || notice == .eventsPosted),
                  archive.containsCurrent(item) else { return nil }
            return (item.text, notice)
        case .temporary(let id):
            guard let notice = retention.temporary?.notice,
                  let text = retention.words(for: id, now: now) else { return nil }
            return (text, notice)
        }
    }

    func isCurrent(archive: TranscriptHistoryArchive, retention: TranscriptHistoryRetention,
                   now: ContinuousClock.Instant = .now) -> Bool {
        currentWords(archive: archive, retention: retention, now: now)?.1 == .interrupted
    }

    func remainder(after ending: String, occurrence: Int? = nil, archive: TranscriptHistoryArchive, retention: TranscriptHistoryRetention,
                   now: ContinuousClock.Instant = .now) -> String? {
        guard let (text, notice) = currentWords(archive: archive, retention: retention, now: now),
              notice.offersRemainder,
              case let .found(tail) = DictationRemainder.find(after: ending, in: text, occurrence: occurrence) else { return nil }
        return tail
    }

    func reviewedText(_ edit: String, archive: TranscriptHistoryArchive, retention: TranscriptHistoryRetention,
                      now: ContinuousClock.Instant = .now) -> String? {
        guard isCurrent(archive: archive, retention: retention, now: now) else { return nil }
        return try? ScribeOutputPolicy.validatedManualEdit(edit)
    }
}

/// Offsets are relative to a single snapshot. Never persist a search or
/// accept a cut that was not returned for the current text and exact query.
enum DictationRemainder: Equatable {
    case missing, repeated, complete, found(String)

    struct Occurrence: Identifiable {
        let id: Int
        let before: String
        let after: String
    }

    static let previewLimit = 8

    // Advance by one UTF-16 unit from the beginning of each hit to include
    // overlaps. Only publish ends that are also Swift character boundaries.
    private static func matches(_ ending: String, in text: String, limit: Int) -> [Range<String.Index>] {
        guard ending.contains(where: { !$0.isWhitespace }) else { return [] }
        let source = text as NSString
        var start = 0
        var hits: [Range<String.Index>] = []
        while start < source.length && hits.count < limit {
            let result = source.range(of: ending, options: .literal,
                                      range: NSRange(location: start, length: source.length - start))
            guard result.location != NSNotFound, result.length > 0 else { break }
            start = result.location + 1
            guard let range = Range(result, in: text),
                  String.Index(range.lowerBound, within: text) != nil,
                  String.Index(range.upperBound, within: text) != nil else { continue }
            hits.append(range)
        }
        return hits
    }

    struct Preview {
        let choices: [Occurrence]
        let result: DictationRemainder
    }

    static func preview(after ending: String, in text: String, occurrence: Int?) -> Preview {
        let hits = matches(ending, in: text, limit: previewLimit + 1)
        let choices = hits.map { match in
            Occurrence(id: match.upperBound.utf16Offset(in: text),
                       before: String(text[..<match.lowerBound].suffix(44)),
                       after: String(text[match.upperBound...].prefix(44)))
        }
        return Preview(choices: choices, result: resolve(hits, in: text, occurrence: occurrence))
    }

    static func find(after ending: String, in text: String, occurrence: Int? = nil) -> Self {
        let hits = matches(ending, in: text, limit: occurrence == nil ? 2 : previewLimit + 1)
        return resolve(hits, in: text, occurrence: occurrence)
    }

    private static func resolve(_ hits: [Range<String.Index>], in text: String, occurrence: Int?) -> Self {
        guard let first = hits.first else { return .missing }
        let upper: String.Index
        if let occurrence {
            guard hits.count <= previewLimit,
                  let chosen = hits.first(where: { $0.upperBound.utf16Offset(in: text) == occurrence })
            else { return .missing }
            upper = chosen.upperBound
        } else {
            guard hits.count == 1 else { return .repeated }
            upper = first.upperBound
        }
        let tail = text[upper...]
        guard !tail.isEmpty else { return .complete }
        return .found(String(tail))
    }
}

/// A one-time copy uses only the proposed spelling, never the saved dictionary.
struct HistorySpellingPreview {
    struct Mention: Identifiable {
        let id: Int
        let range: Range<String.Index>
        let replacement: String
    }

    let item: TranscriptHistoryItem
    let mentions: [Mention]
    private(set) var selected: Set<Int>

    func context(for mention: Mention) -> String {
        let source = item.text
        let before = source[..<mention.range.lowerBound].suffix(28)
        let after = source[mention.range.upperBound...].prefix(28)
        return "\(before)〔\(source[mention.range])〕\(after)"
    }

    mutating func setIncluded(_ included: Bool, id: Int) {
        guard mentions.indices.contains(id) else { return }
        if included { selected.insert(id) } else { selected.remove(id) }
    }

    mutating func selectAll(_ included: Bool) {
        selected = included ? Set(mentions.indices) : []
    }

    var text: String {
        let source = item.text
        var result = ""
        var cursor = source.startIndex
        for mention in mentions where selected.contains(mention.id) {
            result += source[cursor..<mention.range.lowerBound]
            result += mention.replacement
            cursor = mention.range.upperBound
        }
        result += source[cursor...]
        return result
    }

    init?(item: TranscriptHistoryItem, spelling: String, spoken: String) throws {
        guard !item.isComposeResult, item.text.utf8.count <= 32_768,
              !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              spoken.utf8.count <= 256, spelling.utf8.count <= 256 else { return nil }
        let rule = try VocabularyEntry.adding(spelling: spelling, spoken: spoken, applicationID: nil, to: "")
        let matcher = VocabularyPostProcessor.VocabularyMatcher(VocabularyEntry.parseList(from: rule))
        let source = item.text
        var matches = [Mention]()
        var cursor = 0
        // Keep original ranges so skipping one occurrence never shifts the next.
        let end = NSRange(location: source.utf16.count, length: 0)
        for literal in SpokenLiteralSpans.ranges(in: source) + [end] {
            guard Range(literal, in: source) != nil else { return nil }
            let prose = NSRange(location: cursor, length: literal.location - cursor)
            matcher.forEachReplacement(in: source, within: prose) { range, name in
                guard !source[range].utf8.elementsEqual(name.utf8) else { return }
                matches.append(Mention(id: matches.count, range: range, replacement: name))
            }
            cursor = NSMaxRange(literal)
        }
        guard !matches.isEmpty else { return nil }
        self.item = item
        mentions = matches
        selected = Set(matches.indices)
        guard text.utf8.count <= 65_536 else { return nil }
    }
}

/// Serialize the read/compare/write window across cooperating Cadence processes.
/// The lock contains no history. Never block a keystroke behind another writer.
enum TranscriptHistoryCommit {
    enum Result: Equatable { case saved, conflict, busy, unconfirmed }

    static var directory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("Cadence", isDirectory: true)
    }

    static func save(_ data: Data, replacing baseline: Data?, in folder: URL? = directory,
                     read: () -> Any?, write: (Data) -> Void) -> Result {
        guard let folder else { return .busy }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { return .busy }
        var parent = stat()
        guard lstat(folder.path, &parent) == 0, parent.st_mode & S_IFMT == S_IFDIR,
              parent.st_uid == getuid() else { return .busy }
        let path = folder.appendingPathComponent(".history-write.lock").path
        let fd = Darwin.open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return .busy }
        defer { Darwin.close(fd) }
        var opened = stat(), named = stat()
        guard flock(fd, LOCK_EX | LOCK_NB) == 0,
              fstat(fd, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
              opened.st_uid == getuid(), opened.st_nlink == 1, lstat(path, &named) == 0,
              opened.st_dev == named.st_dev, opened.st_ino == named.st_ino else { return .busy }
        defer { flock(fd, LOCK_UN) }

        let current = read()
        // A delayed readback can make the intended write visible on retry.
        if current as? Data == data { return .saved }
        guard (current == nil || current is Data), (current as? Data) == baseline else { return .conflict }
        write(data)
        return read() as? Data == data ? .saved : .unconfirmed
    }
}

/// Keep the exact saved and in-memory selection across the modal save panel.
/// An unsaved retry may change membership without changing a single word.
struct TranscriptHistoryExport {
    let entries: [TranscriptHistoryItem]
    private let revision: UUID
    private let unsaved: Set<UUID>
    private let stored: Data?
    private let includeOriginals: Bool

    init?(history: [TranscriptHistoryItem], ids: Set<UUID>?, revision: UUID, unsaved: Set<UUID>,
          stored: Data?, includeOriginals: Bool) {
        let selected = ids.map { wanted in history.filter { wanted.contains($0.id) } } ?? history
        guard !selected.isEmpty, Set(selected.map(\.id)).count == selected.count,
              ids == nil || ids?.count == selected.count else { return nil }
        self.entries = selected
        self.revision = revision
        self.unsaved = unsaved
        self.stored = stored
        self.includeOriginals = includeOriginals
    }

    func markdown(ifRevision current: UUID, unsaved currentUnsaved: Set<UUID>, stored currentStored: Data?,
                  selectionIsCurrent: Bool) -> String? {
        guard selectionIsCurrent, current == revision, unsaved == currentUnsaved, stored == currentStored else {
            return nil
        }
        return TranscriptHistoryMarkdownFormatter.markdown(for: entries, includeOriginals: includeOriginals)
    }
}

/// Keeps the existing JSON array format. Only bytes from a successfully
/// decoded array or our own encoder can become the unchanged suffix.
struct TranscriptHistoryArchive {
    private(set) var items: [TranscriptHistoryItem]
    private(set) var data: Data?
    let unreadable: Bool
    private var headEnd: Int?
    // Compose may still finish an insertion after its saved copy was removed.
    // Only identifiers live here, and only for this process.
    private var removedIDs = Set<UUID>()

    func wasRemoved(_ id: UUID) -> Bool { removedIDs.contains(id) }

    private func currentIndex(for snapshot: TranscriptHistoryItem) -> Int? {
        guard let index = items.firstIndex(where: { $0.id == snapshot.id }) else { return nil }
        let current = items[index]
        guard current == snapshot, current.text.utf8.elementsEqual(snapshot.text.utf8),
              (current.composeOriginalText ?? "").utf8.elementsEqual((snapshot.composeOriginalText ?? "").utf8)
        else { return nil }
        return index
    }

    func containsCurrent(_ snapshot: TranscriptHistoryItem) -> Bool {
        currentIndex(for: snapshot) != nil
    }

    /// Stage an exact deletion before changing the published list. A stale
    /// confirmation must not remove a revised draft or a different recording.
    func removing(_ snapshot: TranscriptHistoryItem) -> Self? {
        guard let index = currentIndex(for: snapshot),
              !items.dropFirst(index + 1).contains(where: { $0.id == snapshot.id }) else { return nil }
        var next = self
        next.items.remove(at: index)
        next.removedIDs.insert(snapshot.id)
        next.rebuild()
        guard next.unreadable || next.data != nil else { return nil }
        return next
    }

    // Synthesized Codable ignores unknown keys. A later delete or revision
    // would then silently strip them from every surviving entry. Inspect the
    // key set during the same decode before accepting an archive for editing.
    private struct StoredEntry: Decodable {
        private struct Key: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { return nil }
        }
        private static let fields: Set<String> = [
            "id", "text", "createdAt", "analyticsSessionID", "composeOriginalText",
            "deliveryNoticeCode", "stoppedAfterUTF16"
        ]
        let item: TranscriptHistoryItem

        init(from decoder: Decoder) throws {
            let keys = try decoder.container(keyedBy: Key.self)
            guard keys.allKeys.allSatisfy({ Self.fields.contains($0.stringValue) }) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                         debugDescription: "Unsupported history fields"))
            }
            item = try TranscriptHistoryItem(from: decoder)
        }
    }

    init(data: Data?) {
        guard let data else {
            self.init(items: [])
            return
        }
        var ids = Set<UUID>()
        guard let records = try? JSONDecoder().decode([StoredEntry].self, from: data),
              records.allSatisfy({ ids.insert($0.item.id).inserted }) else {
            self.init(items: [], unreadable: true)
            return
        }
        self.init(items: records.map(\.item))
        // Alternate encodings and padded documents take the full encode path.
        if data.first == UInt8(ascii: "["), data.last == UInt8(ascii: "]"), !data.contains(0) {
            self.data = data
        }
    }

    init(items: [TranscriptHistoryItem], unreadable: Bool = false) {
        self.items = items
        self.unreadable = unreadable
    }

    mutating func prepend(_ item: TranscriptHistoryItem) {
        guard !wasRemoved(item.id) else { return }
        items.insert(item, at: 0)
        encodeHead(replacing: false)
    }

    mutating func upsert(_ item: TranscriptHistoryItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else {
            prepend(item)
            return
        }
        if index == 0 {
            items[0] = item
            encodeHead(replacing: true)
        } else {
            items = TranscriptHistoryPolicy.upserting(item, into: items)
            rebuild()
        }
    }

    mutating func annotate(at index: Int, notice: DictationDeliveryNotice, stoppedAfterUTF16: Int? = nil) {
        items[index].stoppedAfterUTF16 = stoppedAfterUTF16
        items[index].deliveryNotice = notice
        if index == 0 { encodeHead(replacing: true) } else { rebuild() }
    }

    private mutating func encodeHead(replacing: Bool) {
        guard !unreadable else { return }
        guard let data, !replacing || headEnd != nil,
              let entry = try? JSONEncoder().encode(items[0]) else {
            rebuild()
            return
        }
        var next = Data()
        next.reserveCapacity(data.count + entry.count + 1)
        next.append(UInt8(ascii: "["))
        next.append(entry)
        let end = next.count
        if items.count == 1 {
            next.append(UInt8(ascii: "]"))
        } else if replacing, let headEnd {
            // The known boundary precedes the comma after our last entry.
            next.append(data.dropFirst(headEnd))
        } else {
            next.append(UInt8(ascii: ","))
            next.append(data.dropFirst())
        }
        self.data = next
        headEnd = end
    }

    private mutating func rebuild() {
        headEnd = nil
        guard !unreadable else { return }
        data = try? JSONEncoder().encode(items)
    }
}

enum TranscriptHistoryPolicy {
    static let initialPreviewCount = 20
    static let expandedPreviewCount = 100

    static func inserting(
        _ item: TranscriptHistoryItem,
        into history: [TranscriptHistoryItem]
    ) -> [TranscriptHistoryItem] {
        [item] + history
    }

    static func upserting(
        _ item: TranscriptHistoryItem,
        into history: [TranscriptHistoryItem]
    ) -> [TranscriptHistoryItem] {
        [item] + history.filter { $0.id != item.id }
    }

    static func historyItem(
        for draft: ComposeHistoryDraft,
        existing history: [TranscriptHistoryItem],
        createdAt: Date = .now
    ) -> TranscriptHistoryItem? {
        // Trimming would change the coordinate system of the attempted write.
        let finalText = draft.isManualEdit || draft.recovery != nil
            ? draft.finalText : draft.finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        let originalText = draft.originalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !originalText.isEmpty else { return nil }

        var item = TranscriptHistoryItem(
            id: draft.requestID,
            text: finalText,
            createdAt: history.first(where: { $0.id == draft.requestID })?.createdAt ?? createdAt,
            analyticsSessionID: nil,
            composeOriginalText: draft.composedText == nil ? nil : originalText
        )
        if let recovery = draft.recovery {
            item.deliveryNotice = .checkEditor
            item.stoppedAfterUTF16 = DictationUnsentText(
                text: finalText, postedUTF16: recovery.stoppedAfterUTF16
            )?.postedUTF16
        }
        return item
    }

    static func initialVisibleCount(totalCount: Int) -> Int {
        min(max(totalCount, 0), initialPreviewCount)
    }

    static func expandedVisibleCount(totalCount: Int) -> Int {
        min(max(totalCount, 0), expandedPreviewCount)
    }
}

/// Keep speech and provider text out of Markdown structure. Pick a fence
/// longer than every run in the body, even after a carriage return or spaces.
/// Choosing the shorter of the two delimiters avoids expanding ordinary code.
enum LiteralMarkdown {
    // Reports use this for a single line inside a list. Padding keeps
    // leading and trailing backticks separate from the delimiters.
    static func inline(_ text: String) -> String {
        var longest = 0, run = 0
        for byte in text.utf8 {
            run = byte == 96 ? run + 1 : 0
            longest = max(longest, run)
        }
        let fence = String(repeating: "\u{60}", count: longest + 1)
        return fence + " " + text + " " + fence
    }

    static func block(_ text: String) -> String {
        var ticks = 0, tildes = 0, maxTicks = 2, maxTildes = 2
        for byte in text.utf8 {
            ticks = byte == 96 ? ticks + 1 : 0
            tildes = byte == 126 ? tildes + 1 : 0
            maxTicks = max(maxTicks, ticks)
            maxTildes = max(maxTildes, tildes)
        }
        let fence = String(repeating: maxTicks <= maxTildes ? "\u{60}" : "~", count: min(maxTicks, maxTildes) + 1)
        return fence + "\n" + text + "\n" + fence
    }
}

enum TranscriptHistoryMarkdownFormatter {
    static func markdown(
        for history: [TranscriptHistoryItem],
        exportedAt: Date = .now, includeOriginals: Bool = true
    ) -> String {
        let timestampFormatter = ISO8601DateFormatter()
        timestampFormatter.formatOptions = [.withInternetDateTime]

        var sections = [
            "# Cadence Dictation History",
            "",
            "Exported \(timestampFormatter.string(from: exportedAt))",
            "",
            "\(history.count) dictations",
        ]

        for item in history {
            sections.append(contentsOf: ["", "## \(timestampFormatter.string(from: item.createdAt))", ""])
            if let notice = item.deliveryNotice {
                // Keep the established Markdown heading free of a live UI action.
                let heading = notice == .notInserted ? "Not inserted" : notice.title
                sections.append(contentsOf: ["**\(heading)**", ""])
            }
            if includeOriginals, let originalText = item.composeOriginalText {
                sections.append(contentsOf: [
                    "**Compose result**",
                    "",
                    LiteralMarkdown.block(item.text),
                    "",
                    "**Original dictation**",
                    "",
                    LiteralMarkdown.block(originalText),
                ])
            } else {
                sections.append(LiteralMarkdown.block(item.text))
            }
        }

        return sections.joined(separator: "\n") + "\n"
    }
}

/// An in-memory search over existing history. No persistent index or provider.
struct TranscriptHistorySearch: Hashable, Sendable {
    enum Scope: String, CaseIterable, Sendable {
        case all = "All entries"
        case review = "Needs review"
        case clipboard = "Clipboard only"
        case compose = "Compose"
        case unsaved = "Unsaved"

        func includes(_ item: TranscriptHistoryItem, unsavedIDs: Set<UUID>) -> Bool {
            switch self {
            case .all: return true
            case .compose: return item.isComposeResult
            case .unsaved: return unsavedIDs.contains(item.id)
            case .clipboard: return item.deliveryNotice == .clipboardOnly
            case .review:
                guard let notice = item.deliveryNotice else { return false }
                return notice.needsAttention
            }
        }
    }

    struct Match: Identifiable, Sendable {
        let item: TranscriptHistoryItem
        let excerpt: String?
        let inOriginal: Bool
        var id: UUID { item.id }
    }

    let text: String
    let scope: Scope
    let revision: UUID
    var includesOriginals = true
    var unsavedIDs: Set<UUID> = []

    var isActive: Bool { !text.isEmpty || scope != .all }

    /// Only the active query may publish a snapshot, even if the worker
    /// completed just before cancellation or the filter changed in place.
    @MainActor
    func currentMatches(in history: [TranscriptHistoryItem],
                        current: @MainActor () -> Self) async -> [Match]? {
        guard !Task.isCancelled, self == current() else { return nil }
        let work = Task.detached(priority: .userInitiated) { try self.find(in: history) }
        let result = await withTaskCancellationHandler {
            try? await work.value
        } onCancel: { work.cancel() }
        guard !Task.isCancelled, self == current() else { return nil }
        return result
    }

    func find(in history: [TranscriptHistoryItem]) throws -> [Match] {
        var results = [Match]()
        for item in history {
            try Task.checkCancellation()
            guard scope.includes(item, unsavedIDs: unsavedIDs) else { continue }
            if text.isEmpty {
                results.append(.init(item: item, excerpt: nil, inOriginal: false))
            } else if let excerpt = excerpt(in: item.text) {
                results.append(.init(item: item, excerpt: excerpt, inOriginal: false))
            } else if includesOriginals, let original = item.composeOriginalText, let excerpt = excerpt(in: original) {
                results.append(.init(item: item, excerpt: excerpt, inOriginal: true))
            }
        }
        return results
    }

    struct Section: Identifiable, Sendable {
        enum Kind: String, Sendable { case transcript = "Transcript", draft = "Composed", original = "Original dictation" }
        let id: Kind
        let text: String
        let hit: Range<String.Index>?
    }

    func sections(for item: TranscriptHistoryItem) -> [Section] {
        let final = Section(id: item.isComposeResult ? .draft : .transcript,
                            text: item.text, hit: firstHit(in: item.text))
        guard includesOriginals, let original = item.composeOriginalText else { return [final] }
        let spoken = Section(id: .original, text: original, hit: firstHit(in: original))
        return final.hit == nil && spoken.hit != nil ? [spoken, final] : [final, spoken]
    }

    /// A search can be case- or accent-insensitive. Only offer the actual
    /// matched spelling, and never turn a partial word into an alias.
    func spellingCandidate(in item: TranscriptHistoryItem) -> String? {
        guard !item.isComposeResult, !text.isEmpty, text.utf8.count <= 128,
              let hit = firstHit(in: item.text) else { return nil }
        let match = item.text[hit]
        func word(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }
        guard match.first.map(word) == true, match.last.map(word) == true,
              match.utf8.count <= 128, match.split(separator: " ").count <= 5,
              match.allSatisfy({ word($0) || " -’'".contains($0) }),
              item.text[..<hit.lowerBound].last.map(word) != true,
              item.text[hit.upperBound...].first.map(word) != true else { return nil }
        return String(match)
    }

    private func firstHit(in content: String) -> Range<String.Index>? {
        guard !text.isEmpty else { return nil }
        return content.range(of: text, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive])
    }

    private func excerpt(in content: String) -> String? {
        guard let hit = firstHit(in: content) else { return nil }
        let start = content.index(hit.lowerBound, offsetBy: -32, limitedBy: content.startIndex) ?? content.startIndex
        let end = content.index(hit.lowerBound, offsetBy: 110, limitedBy: content.endIndex) ?? content.endIndex
        let fragment = content[start..<end].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (start == content.startIndex ? "" : "…") + fragment + (end == content.endIndex ? "" : "…")
    }
}

/// The permit belongs to the recording, including retries and revisions.
/// Turning saving off and back on never authorizes an older recording.
struct TranscriptHistoryRetention {
    struct Temporary {
        let id = UUID()
        let deadline: ContinuousClock.Instant
        fileprivate let text: String
        fileprivate let sourceID: UUID?
        fileprivate let dictationSession: String?
        fileprivate(set) var notice: DictationDeliveryNotice?
        fileprivate var stoppedAfterUTF16: Int?
    }

    private(set) var permit: UUID?
    private(set) var temporary: Temporary?
    private(set) var usesArchive: Bool
    var isEnabled: Bool { permit != nil }

    init(enabled: Bool) {
        permit = enabled ? UUID() : nil
        usesArchive = enabled
    }

    mutating func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        permit = enabled ? UUID() : nil
        if !enabled { usesArchive = false }
    }

    /// False means no archive mutation or persistent history side effects.
    mutating func route(_ text: String, permit captured: UUID?, sourceID: UUID? = nil, dictationSession: String? = nil,
                        notice: DictationDeliveryNotice? = nil, stoppedAfterUTF16: Int? = nil,
                        now: ContinuousClock.Instant = .now) -> Bool {
        usesArchive = captured != nil && captured == permit
        temporary = usesArchive ? nil : Temporary(deadline: now + .seconds(120), text: text, sourceID: sourceID,
                                                  dictationSession: dictationSession, notice: notice,
                                                  stoppedAfterUTF16: stoppedAfterUTF16)
        return usesArchive
    }

    /// Delivery can finish after another result takes ownership of Copy Last.
    /// Never extend the recovery window or attach a warning to another entry.
    mutating func annotateTemporary(session: String, notice: DictationDeliveryNotice,
                                    stoppedAfterUTF16: Int? = nil,
                                    now: ContinuousClock.Instant = .now) -> Bool {
        guard let entry = temporary, entry.dictationSession == session, now < entry.deadline else { return false }
        temporary?.notice = notice
        temporary?.stoppedAfterUTF16 = stoppedAfterUTF16
        return true
    }

    func unsentText(for id: UUID, now: ContinuousClock.Instant = .now) -> DictationUnsentText? {
        guard let text = words(for: id, now: now), temporary?.notice == .checkEditor else { return nil }
        return DictationUnsentText(text: text, postedUTF16: temporary?.stoppedAfterUTF16)
    }

    func words(for id: UUID, now: ContinuousClock.Instant = .now) -> String? {
        guard let temporary, temporary.id == id, now < temporary.deadline else { return nil }
        return temporary.text
    }

    mutating func removed(_ id: UUID, wasLatest: Bool) {
        if temporary?.sourceID == id { temporary = nil }
        if wasLatest { usesArchive = false }
    }

    mutating func forget(_ id: UUID) {
        guard temporary?.id == id else { return }
        temporary = nil
        // Copy Last must not silently switch to an older saved recording.
    }
}
