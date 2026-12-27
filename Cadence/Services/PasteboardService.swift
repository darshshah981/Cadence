import AppKit

@MainActor
protocol TextPasteboardWriting {
    @discardableResult
    func replaceContents(with text: String) -> Bool
}

enum PasteboardWriteOutcome: Equatable {
    case copied, ownershipChanged, failed
}

@MainActor
protocol DictationPasteboardWriting: TextPasteboardWriting {
    // Metadata only. Automatic backup never reads the prior clipboard payload.
    var changeCount: Int { get }
    func replaceContents(with text: String, ifUnchangedSince generation: Int,
                         authorized: @MainActor () -> Bool) -> PasteboardWriteOutcome
    func replaceContents(with text: String, ifUnchangedSince generation: Int) -> PasteboardWriteOutcome
}

extension DictationPasteboardWriting {
    func replaceContents(with text: String, ifUnchangedSince generation: Int,
                         authorized: @MainActor () -> Bool) -> PasteboardWriteOutcome {
        guard authorized() else { return .ownershipChanged }
        return replaceContents(with: text, ifUnchangedSince: generation)
    }

    func replaceContents(with text: String, ifUnchangedSince generation: Int) -> PasteboardWriteOutcome {
        guard changeCount == generation else { return .ownershipChanged }
        return replaceContents(with: text) ? .copied : .failed
    }
}

/// The writer needs only the board's revision and a two-step publish operation.
/// Keeping this boundary narrow also makes ownership changes between steps observable.
@MainActor
protocol PasteboardPublication: AnyObject {
    var changeCount: Int { get }
    func clearContents() -> Int
    func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool
}

extension NSPasteboard: PasteboardPublication {}

@MainActor
struct SystemTextPasteboardWriter: DictationPasteboardWriting {
    private let namedBoard: (any PasteboardPublication)?

    init(pasteboard: (any PasteboardPublication)? = nil) { namedBoard = pasteboard }

    private var board: any PasteboardPublication {
        if let namedBoard { return namedBoard }
        #if DEBUG
        if let isolated = ScribeLaunchFixtures.reviewPasteboard { return isolated }
        #endif
        return NSPasteboard.general
    }
    var changeCount: Int { board.changeCount }

    @discardableResult
    func replaceContents(with text: String) -> Bool {
        replaceContents(with: text, ifUnchangedSince: changeCount) == .copied
    }

    func replaceContents(with text: String, ifUnchangedSince generation: Int) -> PasteboardWriteOutcome {
        replaceContents(with: text, ifUnchangedSince: generation, authorized: { true })
    }

    func replaceContents(with text: String, ifUnchangedSince generation: Int,
                         authorized: @MainActor () -> Bool) -> PasteboardWriteOutcome {
        guard !text.isEmpty else { return .failed }
        let pasteboard = board
        guard pasteboard.changeCount == generation else { return .ownershipChanged }
        // Stage the item before relinquishing the existing clipboard. Never
        // read or replay another application's payload as a recovery action.
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string) else { return .failed }
        guard authorized(), !Task.isCancelled, pasteboard.changeCount == generation else { return .ownershipChanged }
        let claimed = pasteboard.clearContents()
        // Clearing may re-enter AppKit. The board can still be ours even if
        // the source expired, the user cancelled, or a newer draft took over.
        // Recheck the claim last because the authorization may itself re-enter.
        guard pasteboard.changeCount == claimed, !Task.isCancelled, authorized(),
              !Task.isCancelled, pasteboard.changeCount == claimed else { return .ownershipChanged }
        return pasteboard.writeObjects([item]) ? .copied : .failed
    }
}

@MainActor
enum TranscriptCopyCommit {
    /// The process can re-enter while AppKit stages data. Recheck the
    /// source version and its retention deadline before claiming the board.
    @discardableResult
    static func copyCurrent(_ text: String, using pasteboard: (any DictationPasteboardWriting)? = nil,
                            authorized: @MainActor () -> Bool, onSuccess: () -> Void = {}) -> Bool {
        let board = pasteboard ?? SystemTextPasteboardWriter()
        guard board.replaceContents(with: text, ifUnchangedSince: board.changeCount,
                                    authorized: authorized) == .copied else { return false }
        onSuccess()
        return true
    }

    /// A search result can become stale while AppKit prepares the item.
    /// Resolve it again from the live source before claiming the clipboard.
    static func copyResolved(
        using pasteboard: (any DictationPasteboardWriting)? = nil,
        _ resolve: @MainActor () -> String?
    ) -> Bool {
        let board = pasteboard ?? SystemTextPasteboardWriter()
        let generation = board.changeCount
        guard let text = resolve() else { return false }
        return board.replaceContents(with: text, ifUnchangedSince: generation) {
            guard let current = resolve() else { return false }
            return current.utf8.elementsEqual(text.utf8)
        } == .copied
    }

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
