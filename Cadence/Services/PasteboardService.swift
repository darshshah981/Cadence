import AppKit

@MainActor
protocol TextPasteboardWriting {
    @discardableResult
    func replaceContents(with text: String) -> Bool
}

@MainActor
protocol DictationPasteboardWriting: TextPasteboardWriting {
    // Metadata only. Automatic backup never reads the prior clipboard payload.
    var changeCount: Int { get }
}

@MainActor
struct SystemTextPasteboardWriter: DictationPasteboardWriting {
    var changeCount: Int { NSPasteboard.general.changeCount }

    @discardableResult
    func replaceContents(with text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }
}

@MainActor
enum TranscriptCopyCommit {
    @discardableResult
    static func perform(_ text: String, onSuccess: () -> Void) -> Bool {
        perform(text, using: SystemTextPasteboardWriter(), onSuccess: onSuccess)
    }

    @discardableResult
    static func perform(
        _ text: String,
        using pasteboard: TextPasteboardWriting,
        onSuccess: () -> Void
    ) -> Bool {
        guard pasteboard.replaceContents(with: text) else { return false }
        onSuccess()
        return true
    }
}

@MainActor
enum ComposeCopyCommit {
    @discardableResult
    static func perform(
        _ text: String,
        onCopied: () -> Void,
        onFailure: () -> Void
    ) -> Bool {
        perform(text, using: SystemTextPasteboardWriter(), onCopied: onCopied, onFailure: onFailure)
    }

    @discardableResult
    static func perform(
        _ text: String,
        using pasteboard: TextPasteboardWriting,
        onCopied: () -> Void,
        onFailure: () -> Void
    ) -> Bool {
        guard pasteboard.replaceContents(with: text) else {
            onFailure()
            return false
        }
        onCopied()
        return true
    }
}

enum HUDCopyLastAction {
    @discardableResult
    static func perform(
        history: [TranscriptHistoryItem], displayedID: UUID,
        copy: (TranscriptHistoryItem) -> Bool
    ) -> Bool {
        guard let latest = history.first, latest.id == displayedID else { return false }
        return copy(latest)
    }
}
