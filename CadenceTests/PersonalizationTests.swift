import Foundation
import Testing
@testable import Cadence

struct PersonalizationTests {
    @Test
    func storeRoundTripsVersionedPersonalizationWithoutLegacyData() throws {
        let suiteName = "CadenceTests.Personalization.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = PersonalizationStore(defaults: defaults, key: "personalization")
        let shortcut = PersonalShortcut(trigger: "weekly update", template: "Wins:\nRisks:\nNext:")
        let profile = WritingStyleProfile(
            name: "Mail",
            appBundleIdentifier: "com.apple.mail",
            tone: .professional,
            length: .concise
        )

        try store.save(PersonalizationLibrary(shortcuts: [shortcut], styleProfiles: [profile]))
        let loaded = store.load()

        #expect(loaded.schemaVersion == PersonalizationLibrary.currentSchemaVersion)
        #expect(loaded.shortcuts == [shortcut])
        #expect(loaded.styleProfiles == [profile])
    }

    @Test
    func malformedOrFuturePersistenceFailsClosedToEmptyLibrary() {
        let suiteName = "CadenceTests.Personalization.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = PersonalizationStore(defaults: defaults, key: "personalization")

        defaults.set(Data("not-json".utf8), forKey: "personalization")
        #expect(store.load() == .empty)

        let future = PersonalizationLibrary(schemaVersion: 999, shortcuts: [], styleProfiles: [])
        defaults.set(try? JSONEncoder().encode(future), forKey: "personalization")
        #expect(store.load() == .empty)
    }

    @Test
    func spokenShortcutsMasterPreferenceDefaultsOnAndPersists() {
        let suiteName = "CadenceTests.Personalization.enabled.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = PersonalizationStore(defaults: defaults, key: "personalization")

        #expect(store.areSpokenShortcutsEnabled())
        store.setSpokenShortcutsEnabled(false)
        #expect(!store.areSpokenShortcutsEnabled())
    }

    @Test
    func shortcutExpansionUsesAppScopeLongestMatchAndTokenBoundaries() {
        let global = PersonalShortcut(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            trigger: "update",
            template: "GLOBAL"
        )
        let longer = PersonalShortcut(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
            trigger: "weekly update",
            template: "WEEKLY"
        )
        let mail = PersonalShortcut(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
            trigger: "update",
            template: "MAIL",
            scope: .application("com.apple.mail")
        )

        let result = ShortcutExpansionService.expand(
            "weekly update, then update; updater stays.",
            bundleIdentifier: "com.apple.mail",
            shortcuts: [global, longer, mail]
        )

        #expect(result == "WEEKLY, then MAIL; updater stays.")
    }

    @Test
    func shortcutExpansionIgnoresDisabledAndMalformedEntries() {
        let shortcuts = [
            PersonalShortcut(trigger: "brb", template: "be right back", isEnabled: false),
            PersonalShortcut(trigger: "", template: "invalid"),
            PersonalShortcut(trigger: "x", template: "")
        ]

        #expect(ShortcutExpansionService.expand("brb x", bundleIdentifier: nil, shortcuts: shortcuts) == "brb x")
    }

    @Test
    func styleProfilesPreferExactAppAndPreserveDeterministicFallback() {
        let general = WritingStyleProfile(name: "Default", tone: .natural, length: .balanced)
        let code = WritingStyleProfile(
            name: "Code",
            appBundleIdentifier: "com.apple.dt.Xcode",
            tone: .natural,
            length: .balanced,
            punctuation: .literal,
            formatting: .plainText,
            preservesCodeLiterals: true
        )

        #expect(StyleProfileResolver.resolve(
            bundleIdentifier: "com.apple.dt.Xcode",
            profiles: [general, code]
        ) == code)
        #expect(StyleProfileResolver.resolve(
            bundleIdentifier: "com.unknown.app",
            profiles: [general, code]
        ) == general)
        #expect(StyleProfileResolver.resolve(bundleIdentifier: nil, profiles: []) == nil)
    }
}

extension PersonalizationTests {
    @Test
    func shortcutAndProfileEditsCannotWidenTheirApplicationOrResurrectStaleRows() throws {
        let source = PersonalShortcut(trigger: "weekly note", template: "Original", isEnabled: false,
                                      scope: .application("com.apple.mail"))
        let style = WritingStyleProfile(name: "Project", appBundleIdentifier: "com.apple.TextEdit")
        let library = PersonalizationLibrary(shortcuts: [source], styleProfiles: [style])
        var draft = source
        draft.scope = .global
        draft.template = "Updated"
        let first = try #require(library.editingShortcut(draft, replacing: source))
        #expect(first.shortcuts.first?.scope == source.scope)
        #expect(first.shortcuts.first?.isEnabled == false)
        #expect(first.editingShortcut(draft, replacing: source) == nil)
        #expect(library.editingShortcut(draft, replacing: nil) == nil)
        #expect(PersonalizationLibrary.empty.editingShortcut(draft, replacing: source) == nil)
        var duplicate = library
        duplicate.shortcuts.append(source)
        #expect(duplicate.editingShortcut(draft, replacing: source) == nil)
        draft.isEnabled = true
        let enabled = try #require(first.editingShortcut(draft, replacing: first.shortcuts.first))
        for app in ["com.apple.mail", "com.apple.TextEdit", "unknown"] {
            let text = ShortcutExpansionService.expand("weekly note", bundleIdentifier: app, shortcuts: enabled.shortcuts)
            #expect(text == (app == "com.apple.mail" ? "Updated" : "weekly note"))
        }
        var editor = style
        editor.name = "Team status"
        editor.appBundleIdentifier = nil
        let renamed = try #require(enabled.editingProfile(editor, replacing: style))
        #expect(renamed.styleProfiles.first?.appBundleIdentifier == style.appBundleIdentifier)
        #expect(renamed.styleProfiles.first?.name == editor.name)
        #expect(renamed.shortcuts == enabled.shortcuts)
        #expect(renamed.editingProfile(editor, replacing: style) == nil)
        #expect(PersonalizationLibrary.empty.editingProfile(editor, replacing: style) == nil)
    }

    @Test
    func settingsWritePreservesNewerMalformedAndChangedLibrariesIncludingUnicode() throws {
        let suiteName = "CadenceTests.Personalization.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let key = "personalization"
        let store = PersonalizationStore(defaults: defaults, key: key)
        let source = PersonalShortcut(trigger: "mail", template: "café", scope: .application("com.apple.mail"))
        let first = try #require(PersonalizationLibrary.empty.editingShortcut(source, replacing: nil))
        try store.save(first, replacing: .empty)
        #expect(store.load() == first)
        var replacement = source
        replacement.template = "cafe\u{301}"
        #expect(!source.matchesEditSource(replacement))
        let changed = try #require(first.editingShortcut(replacement, replacing: source))
        try store.save(changed, replacing: first)
        let originalBytes = defaults.data(forKey: key)
        #expect(throws: PersonalizationStore.UpdateError.changed) { try store.save(.empty, replacing: first) }
        #expect(defaults.data(forKey: key) == originalBytes)
        #expect(store.load().shortcuts.first?.template.utf8.elementsEqual(replacement.template.utf8) == true)
        defaults.removeObject(forKey: key)
        #expect(throws: PersonalizationStore.UpdateError.changed) { try store.save(changed, replacing: first) }
        #expect(defaults.object(forKey: key) == nil)
        let future = PersonalizationLibrary(schemaVersion: 99, shortcuts: [source], styleProfiles: [])
        for bytes in [Data("incomplete".utf8), try JSONEncoder().encode(future)] {
            defaults.set(bytes, forKey: key)
            #expect(throws: PersonalizationStore.UpdateError.unreadable) { try store.save(first, replacing: .empty) }
            #expect(defaults.data(forKey: key) == bytes)
        }
        defaults.set("unexpected type", forKey: key)
        #expect(throws: PersonalizationStore.UpdateError.unreadable) { try store.save(first, replacing: .empty) }
        #expect(defaults.string(forKey: key) == "unexpected type")
    }
}
