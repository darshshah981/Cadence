import Foundation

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
        let finalText = draft.finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        let originalText = draft.originalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalText.isEmpty, !originalText.isEmpty else { return nil }

        return TranscriptHistoryItem(
            id: draft.requestID,
            text: finalText,
            createdAt: history.first(where: { $0.id == draft.requestID })?.createdAt ?? createdAt,
            analyticsSessionID: nil,
            composeOriginalText: draft.composedText == nil ? nil : originalText
        )
    }

    static func initialVisibleCount(totalCount: Int) -> Int {
        min(max(totalCount, 0), initialPreviewCount)
    }

    static func expandedVisibleCount(totalCount: Int) -> Int {
        min(max(totalCount, 0), expandedPreviewCount)
    }
}

enum TranscriptHistoryMarkdownFormatter {
    static func markdown(
        for history: [TranscriptHistoryItem],
        exportedAt: Date = .now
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
                sections.append(contentsOf: ["**\(notice.title)**", ""])
            }
            if let originalText = item.composeOriginalText {
                sections.append(contentsOf: [
                    "**Compose result**",
                    "",
                    item.text,
                    "",
                    "**Original dictation**",
                    "",
                    originalText,
                ])
            } else {
                sections.append(item.text)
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

        func includes(_ item: TranscriptHistoryItem) -> Bool {
            switch self {
            case .all: return true
            case .compose: return item.isComposeResult
            case .clipboard: return item.deliveryNotice == .clipboardOnly
            case .review:
                guard let notice = item.deliveryNotice else { return false }
                return notice != .clipboardOnly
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

    var isActive: Bool { !text.isEmpty || scope != .all }

    func find(in history: [TranscriptHistoryItem]) throws -> [Match] {
        var results = [Match]()
        for item in history {
            try Task.checkCancellation()
            guard scope.includes(item) else { continue }
            if text.isEmpty {
                results.append(.init(item: item, excerpt: nil, inOriginal: false))
            } else if let excerpt = excerpt(in: item.text) {
                results.append(.init(item: item, excerpt: excerpt, inOriginal: false))
            } else if let original = item.composeOriginalText, let excerpt = excerpt(in: original) {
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
        guard let original = item.composeOriginalText else { return [final] }
        let spoken = Section(id: .original, text: original, hit: firstHit(in: original))
        return final.hit == nil && spoken.hit != nil ? [spoken, final] : [final, spoken]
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
