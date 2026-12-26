import Foundation
import OSLog

private let personalizationLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Cadence",
    category: "Personalization"
)

final class PersonalizationStore {
    private static let spokenShortcutsEnabledKey = "Cadence.spokenShortcutsEnabled"
    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = "Cadence.personalizationLibrary") {
        self.defaults = defaults
        self.key = key
    }

    func load() -> PersonalizationLibrary {
        guard let data = defaults.data(forKey: key) else { return .empty }
        return Self.decode(data)
    }

    private static func decode(_ data: Data) -> PersonalizationLibrary {
        guard let library = try? JSONDecoder().decode(PersonalizationLibrary.self, from: data),
              library.schemaVersion == PersonalizationLibrary.currentSchemaVersion else {
            personalizationLogger.error("Personalization library could not be loaded")
            return .empty
        }
        return library
    }

    func save(_ library: PersonalizationLibrary) throws {
        let normalized = PersonalizationLibrary(
            shortcuts: library.shortcuts,
            styleProfiles: library.styleProfiles
        )
        defaults.set(try JSONEncoder().encode(normalized), forKey: key)
    }

    enum UpdateError: Error, Equatable { case unreadable, changed, writeFailed }

    /// Loading for expansion is fail-closed. Saving must distinguish a truly
    /// empty library from an unreadable or newer record before any mutation.
    func save(_ next: PersonalizationLibrary, replacing expected: PersonalizationLibrary) throws {
        let raw = defaults.object(forKey: key)
        let current: PersonalizationLibrary
        if let raw {
            guard let bytes = raw as? Data,
                  let decoded = try? JSONDecoder().decode(PersonalizationLibrary.self, from: bytes),
                  decoded.schemaVersion == PersonalizationLibrary.currentSchemaVersion
            else { throw UpdateError.unreadable }
            current = decoded
        } else {
            current = .empty
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard try encoder.encode(expected) == encoder.encode(current),
              next.schemaVersion == PersonalizationLibrary.currentSchemaVersion
        else { throw UpdateError.changed }
        let data = try encoder.encode(next)
        // Recheck the actual stored representation after preparing the write.
        let latest = defaults.object(forKey: key)
        guard (raw == nil && latest == nil) || (raw is Data && (raw as? Data) == (latest as? Data))
        else { throw UpdateError.changed }
        defaults.set(data, forKey: key)
        guard defaults.data(forKey: key) == data else { throw UpdateError.writeFailed }
    }

    func areSpokenShortcutsEnabled() -> Bool {
        (defaults.object(forKey: Self.spokenShortcutsEnabledKey) as? Bool) ?? true
    }

    func setSpokenShortcutsEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.spokenShortcutsEnabledKey)
    }

    /// One recording owns this work. Only the caller holding the same
    /// preparation can reuse it, and only while its source still matches.
    @MainActor
    final class ShortcutPreparation {
        fileprivate let source: Data
        fileprivate let bundleIdentifier: String?
        fileprivate var matcher: ShortcutExpansionService.Matcher?
        private var work: Task<Void, Never>?

        fileprivate init(source: Data, bundleIdentifier: String?) {
            self.source = source
            self.bundleIdentifier = bundleIdentifier
            work = Task.detached(priority: .utility) { [weak self] in
                guard !Task.isCancelled else { return }
                let matcher = ShortcutExpansionService.Matcher(
                    shortcuts: PersonalizationStore.decode(source).shortcuts,
                    bundleIdentifier: bundleIdentifier, cancellable: true
                )
                guard !Task.isCancelled else { return }
                await self?.publish(matcher)
            }
        }

        private func publish(_ result: ShortcutExpansionService.Matcher) { matcher = result }
        deinit { work?.cancel() }
    }

    @MainActor
    func prepareShortcuts(for bundleIdentifier: String?) -> ShortcutPreparation? {
        guard areSpokenShortcutsEnabled(), let source = defaults.data(forKey: key) else { return nil }
        return ShortcutPreparation(source: source, bundleIdentifier: bundleIdentifier)
    }

    /// Captions never compile shortcuts on the main actor. If a settings
    /// edit supersedes the prepared matchers, keep the raw caption this time.
    @MainActor
    func captionMatcher(for bundleIdentifier: String?, prepared: inout ShortcutPreparation?) -> ShortcutExpansionService.Matcher? {
        guard areSpokenShortcutsEnabled(), let source = defaults.data(forKey: key) else {
            prepared = nil
            return .init(shortcuts: [], bundleIdentifier: bundleIdentifier)
        }
        if prepared?.bundleIdentifier != bundleIdentifier || prepared?.source != source {
            prepared = ShortcutPreparation(source: source, bundleIdentifier: bundleIdentifier)
        }
        return prepared?.matcher
    }

    @MainActor
    func shortcutMatcher(for bundleIdentifier: String?, prepared: ShortcutPreparation?) -> ShortcutExpansionService.Matcher {
        guard areSpokenShortcutsEnabled(), let source = defaults.data(forKey: key) else {
            return .init(shortcuts: [], bundleIdentifier: bundleIdentifier)
        }
        if let prepared, prepared.bundleIdentifier == bundleIdentifier,
           prepared.source == source, let matcher = prepared.matcher { return matcher }
        // A fast stop or settings edit must work without waiting on an old job.
        return .init(shortcuts: Self.decode(source).shortcuts, bundleIdentifier: bundleIdentifier)
    }
}
