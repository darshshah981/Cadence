import Foundation
import Testing
@testable import Cadence

struct ApplicationConfigurationTests {
    @Test
    func summaryUsesRealAppIdentityAndKeepsComposeSeparateFromDictation() throws {
        let fixture = try ApplicationStoreFixture()
        defer { fixture.cleanUp() }
        let rule = try fixture.configuration().normalized()
        let app = InstalledApplicationDescriptor(
            bundleURL: rule.application.lastKnownBundleURL, bundleIdentifier: rule.application.bundleIdentifier,
            displayName: "Slack", version: nil, build: nil, isInstalled: true, isRunning: true
        )
        let catalog = ApplicationConfigurationLoadResult.valid(.init(revision: 1, configurations: [rule]))
        func snapshot(_ state: ApplicationConfigurationLoadResult, adapt: Bool = true,
                      cleanup: Bool = true) -> AppWritingSettingsSnapshot {
            .init(adaptsCompose: adapt, cleansDictation: cleanup, library: state, presets: .absent,
                  global: .init(isEnabled: true, tone: .warm, preferConcise: true),
                  textEdit: .init(tone: .formal, preferConcise: false))
        }
        let resolved = snapshot(catalog).summary(for: app)
        #expect(resolved.dictation.contains("No space at the end"))
        #expect(resolved.compose == "Formal messages + your instructions")
        #expect(!resolved.compose.contains("British"))
        #expect(!resolved.compose.contains("Warm"))
        let paused = snapshot(catalog, adapt: false).summary(for: app)
        #expect(paused.dictation == resolved.dictation)
        #expect(paused.compose.contains("Warm · Concise"))
        #expect(paused.compose.contains("app rules off"))
        let basic = snapshot(catalog, cleanup: false).summary(for: app)
        #expect(basic.dictation.contains("app cleanup off"))
        #expect(basic.compose == resolved.compose)
        #expect(snapshot(.rejected(.malformed)).summary(for: app).compose.contains("unavailable"))

        func installed(_ id: String, _ path: String) -> InstalledApplicationDescriptor {
            .init(bundleURL: URL(fileURLWithPath: path), bundleIdentifier: id, displayName: "Editor",
                  version: nil, build: nil, isInstalled: true, isRunning: false)
        }
        let otherSlack = installed(app.bundleIdentifier, "/Other/Slack.app")
        #expect(snapshot(catalog).summary(for: otherSlack).compose.contains("Conversational messages"))
        let codex = installed("com.openai.codex", "/Applications/Codex.app")
        #expect(snapshot(.absent).summary(for: codex).compose.contains("Coding prompts"))
        let textEdit = installed("com.apple.TextEdit", "/System/Applications/TextEdit.app")
        let duplicate = installed("com.apple.TextEdit", "/Other/TextEdit.app")
        #expect(snapshot(.absent).summary(for: textEdit).compose.contains("Formal · Concise"))
        #expect(snapshot(.absent).summary(for: duplicate).compose.contains("Warm · Concise"))
        #expect(!snapshot(.absent).summary(for: duplicate).compose.contains("TextEdit"))
        #expect(snapshot(.absent).summary(for: textEdit).dictation.contains("sentence punctuation"))
    }

    @Test
    func byAppIncludesScopedSpellingsAndActiveShortcutsWithoutDisclosingTheirContents() {
        let id = "com.example.Writer"
        let writer = InstalledApplicationDescriptor(
            bundleURL: URL(fileURLWithPath: "/Applications/Example.app"), bundleIdentifier: id,
            displayName: "Writer", version: nil, build: nil, isInstalled: true, isRunning: false
        )
        var view = AppWritingSettingsSnapshot(adaptsCompose: true, cleansDictation: true, library: .absent,
                                              presets: .absent, global: .init(), textEdit: .init())
        #expect(!view.showsInOverview(writer))
        view.scoped = AppWritingCounts(
            vocabulary: "Jo: joe\n[app=com.example.Writer] Mayra: myra\n[app=other.app] Mira: myra",
            activeShortcuts: [.init(trigger: "signed", template: "Private expansion", scope: .application(id)),
                              .init(trigger: "other", template: "Example", isEnabled: false, scope: .application(id)),
                              .init(trigger: "global", template: "Global")]
        )
        let summary = view.summary(for: writer)
        #expect(view.showsInOverview(writer))
        #expect(summary.dictation.contains("1 app spelling"))
        #expect(!summary.dictation.contains("Mayra"))
        #expect(!summary.compose.contains("spelling"))
        #expect(summary.shared == "1 app shortcut")
        #expect(AppWritingSummary.displayName("ChatGPT", bundleIdentifier: "com.openai.codex") == "ChatGPT (Codex)")
        #expect(AppWritingSummary.displayName("ChatGPT", bundleIdentifier: id) == "ChatGPT")
    }

    @Test
    func instructionsKeepNotesPresetAndReplacementIndependentUntilExplicitRestore() throws {
        let fixture = try ApplicationStoreFixture()
        defer { fixture.cleanUp() }
        let prior = try fixture.configuration()
        let rule = try ApplicationConfiguration(
            application: prior.application, isEnabled: false, familyID: prior.familyID,
            presetSelection: prior.presetSelection, customGuidance: prior.customGuidance,
            promptOverride: ScribeCustomGuidance("Keep all references."), revision: 3
        )
        var draft = AppInstructionDraft(rule)
        #expect(draft.isCustomized)
        #expect(draft.fullText == "Keep all references.")
        let unchanged = try draft.validated()
        #expect(unchanged.notes == rule.customGuidance)
        #expect(unchanged.replacement == rule.promptOverride)
        draft.familyID = .coding
        #expect(draft.preset == .familyDefault)
        #expect(draft.fullText == "Keep all references.")
        draft.familyID = .messaging
        #expect(draft.preset == prior.presetSelection)
        draft.notes = String(repeating: "é", count: 1_001)
        #expect(throws: ApplicationConfigurationValidationError.guidanceTooLarge) { try draft.validated() }
        draft.restorePreset()
        #expect(!draft.isCustomized)
        #expect(draft.preset == .familyDefault)
        let reset = try draft.validated()
        #expect(reset.notes == nil && reset.replacement == nil)
        draft.notes = "  Be brief.  "
        let extra = try draft.validated()
        #expect(extra.notes?.rawValue == "Be brief.")
        #expect(extra.replacement == nil)
        #expect(!draft.fullText.contains("Be brief."))
        #expect(rule.promptOverride?.rawValue == "Keep all references.")
    }

    @Test
    func aNewRuleCannotReplaceAnAppThatChangedWhileTheEditorWasOpen() async throws {
        let fixture = try ApplicationStoreFixture()
        defer { fixture.cleanUp() }
        let writer = ApplicationConfigurationWriter(store: fixture.store)
        let app = InstalledApplicationDescriptor(
            bundleURL: URL(fileURLWithPath: "/Applications/Slack.app"),
            bundleIdentifier: "com.tinyspeck.slackmacgap", displayName: "Slack",
            version: nil, build: nil, isInstalled: true, isRunning: false
        )
        _ = try await writer.upsert(application: app, familyID: .messaging, createOnly: true)
        let saved = fixture.store.load()
        await #expect(throws: ApplicationConfigurationWriterError.staleSnapshot) {
            try await writer.upsert(application: app, familyID: .general, createOnly: true)
        }
        #expect(fixture.store.load() == saved)
    }


    @Test
    func styleEducationLeavesCustomAndLegacyGuidanceUntouched() throws {
        let fixture = try ApplicationStoreFixture()
        defer { fixture.cleanUp() }
        let original = try fixture.configuration()
        let exactPrompt = "Keep these exact instructions.\nPreserve NetworkClient.swift."
        let custom = try ApplicationConfiguration(
            id: original.id, application: original.application,
            isEnabled: original.isEnabled, familyID: original.familyID,
            presetSelection: original.presetSelection,
            customGuidance: original.customGuidance,
            promptOverride: ScribeCustomGuidance(exactPrompt), revision: original.revision
        )
        try fixture.store.save(.init(revision: 1, configurations: [custom]))
        let saved = fixture.store.load()
        for family in ScribeEnvironmentFamilyID.allCases {
            let education = WritingStylePresentation.forFamily(family)
            #expect(!education.description.isEmpty)
            #expect(!education.before.isEmpty)
            #expect(!education.after.isEmpty)
            #expect(education.before != education.after)
        }
        #expect(ApplicationPromptProjection.effectiveInstructions(for: custom) == exactPrompt)
        #expect(custom.customGuidance == original.customGuidance)
        #expect(fixture.store.load() == saved)
        #expect(WritingStylePresentation.forFamily(.coding).after.contains("Do not change the code."))
    }

    @Test
    func identityResolutionPrefersExactThenUniqueRebindAndFailsClosedForDuplicates() {
        let saved = ApplicationReference(
            bundleIdentifier: "example.app",
            lastKnownBundleURL: URL(fileURLWithPath: "/Applications/Old.app"),
            lastKnownDisplayName: "Old"
        )
        let exact = InstalledApplicationDescriptor(
            bundleURL: saved.lastKnownBundleURL, bundleIdentifier: "example.app",
            displayName: "Exact", version: nil, build: nil, isInstalled: true, isRunning: false
        )
        let moved = InstalledApplicationDescriptor(
            bundleURL: URL(fileURLWithPath: "/Applications/New.app"), bundleIdentifier: "example.app",
            displayName: "Moved", version: nil, build: nil, isInstalled: true, isRunning: false
        )
        #expect(ApplicationIdentityResolver.resolve(reference: saved, applications: [exact, moved], savedURLExists: true) == .exact(exact))
        #expect(ApplicationIdentityResolver.resolve(reference: saved, applications: [moved], savedURLExists: false) == .uniqueRebind(moved))
        let secondMoved = InstalledApplicationDescriptor(
            bundleURL: URL(fileURLWithPath: "/Applications/Other.app"), bundleIdentifier: "example.app",
            displayName: "Other", version: nil, build: nil, isInstalled: true, isRunning: false
        )
        #expect(ApplicationIdentityResolver.resolve(reference: saved, applications: [moved, secondMoved], savedURLExists: false) == .ambiguous)
        #expect(ApplicationIdentityResolver.resolve(reference: saved, applications: [], savedURLExists: false) == .missing)
        let invalid = ApplicationReference(
            bundleIdentifier: "example.app", lastKnownBundleURL: URL(fileURLWithPath: "/tmp/not-an-app"),
            lastKnownDisplayName: "Invalid"
        )
        #expect(ApplicationIdentityResolver.resolve(reference: invalid, applications: [exact], savedURLExists: false) == .invalid)
    }

    @Test
    func runtimeExactConfigurationRejectsDuplicateExactCopiesRatherThanChoosingByOrder() throws {
        let fixture = try ApplicationStoreFixture()
        defer { fixture.cleanUp() }
        let first = try fixture.configuration()
        let duplicate = try ApplicationConfiguration(
            id: UUID(), application: ApplicationReference(
                id: UUID(), bundleIdentifier: first.application.bundleIdentifier,
                lastKnownBundleURL: first.application.lastKnownBundleURL,
                lastKnownDisplayName: first.application.lastKnownDisplayName
            ), isEnabled: true, familyID: .messaging, presetSelection: .familyDefault,
            customGuidance: nil, revision: 1
        )
        let identity = ActiveApplicationIdentity(
            bundleIdentifier: first.application.bundleIdentifier,
            bundleURL: first.application.lastKnownBundleURL,
            displayName: "Slack", processIdentifier: 10
        )
        #expect(ApplicationIdentityResolver.runtimeExactConfiguration(
            identity: identity,
            library: .init(revision: 1, configurations: [first, duplicate])
        ) == nil)
    }

    @Test
    func guardedRebindPreservesIDsAndFieldsAndRejectsStaleOrAmbiguousRaces() async throws {
        let fixture = try ApplicationStoreFixture()
        defer { fixture.cleanUp() }
        let original = try fixture.configuration()
        try fixture.store.save(.init(revision: 4, configurations: [original]))
        let moved = InstalledApplicationDescriptor(
            bundleURL: URL(fileURLWithPath: "/Applications/Slack New.app"),
            bundleIdentifier: original.application.bundleIdentifier,
            displayName: "Slack New", version: nil, build: nil, isInstalled: true, isRunning: false
        )
        let writer = ApplicationConfigurationWriter(store: fixture.store)
        let committed = try await writer.rebind(
            configurationID: original.id,
            expectedLibraryRevision: 4,
            expectedConfigurationRevision: original.revision,
            expectedReferenceID: original.application.id,
            expectedOldURL: original.application.lastKnownBundleURL,
            snapshot: .init(generation: 9, applications: [moved]),
            newestSnapshot: { .init(generation: 9, applications: [moved]) },
            savedURLExists: { false }
        )
        #expect(committed.application.id == original.application.id)
        #expect(committed.id == original.id)
        #expect(committed.application.lastKnownBundleURL == moved.bundleURL)
        #expect(committed.presetSelection == original.presetSelection)
        #expect(committed.revision == original.revision + 1)
        guard case let .valid(library) = fixture.store.load() else { Issue.record("Expected rebound library"); return }
        #expect(library.revision == 5)

        let next = InstalledApplicationDescriptor(
            bundleURL: URL(fileURLWithPath: "/Applications/Slack Latest.app"),
            bundleIdentifier: original.application.bundleIdentifier,
            displayName: "Slack Latest", version: nil, build: nil, isInstalled: true, isRunning: false
        )
        await #expect(throws: ApplicationConfigurationWriterError.staleSnapshot) {
            _ = try await writer.rebind(
                configurationID: original.id,
                expectedLibraryRevision: 5,
                expectedConfigurationRevision: committed.revision,
                expectedReferenceID: original.application.id,
                expectedOldURL: committed.application.lastKnownBundleURL,
                snapshot: .init(generation: 9, applications: [next]),
                newestSnapshot: { .init(generation: 10, applications: [next]) },
                savedURLExists: { false }
            )
        }
    }

    @Test
    func rebindRollsBackExactBytesWhenCatalogChangesAfterSave() async throws {
        let fixture = try ApplicationStoreFixture()
        defer { fixture.cleanUp() }
        let original = try fixture.configuration()
        try fixture.store.save(.init(revision: 4, configurations: [original]))
        let originalBytes = fixture.store.rawRepresentation()
        let moved = InstalledApplicationDescriptor(
            bundleURL: URL(fileURLWithPath: "/Applications/Slack New.app"),
            bundleIdentifier: original.application.bundleIdentifier,
            displayName: "Slack New", version: nil, build: nil, isInstalled: true, isRunning: false
        )
        let snapshots = RebindSnapshotSequence([
            .init(generation: 9, applications: [moved]),
            .init(generation: 10, applications: [])
        ])
        let writer = ApplicationConfigurationWriter(store: fixture.store)

        await #expect(throws: ApplicationConfigurationWriterError.staleSnapshot) {
            _ = try await writer.rebind(
                configurationID: original.id,
                expectedLibraryRevision: 4,
                expectedConfigurationRevision: original.revision,
                expectedReferenceID: original.application.id,
                expectedOldURL: original.application.lastKnownBundleURL,
                snapshot: .init(generation: 9, applications: [moved]),
                newestSnapshot: { await snapshots.next() },
                savedURLExists: { false }
            )
        }
        #expect(fixture.store.rawRepresentation() == originalBytes)
        #expect(fixture.store.load() == .valid(.init(revision: 4, configurations: [original]).normalized()))
    }

    @Test
    func rebindRollsBackExactBytesWhenCandidateIdentityChangesAfterSave() async throws {
        let fixture = try ApplicationStoreFixture()
        defer { fixture.cleanUp() }
        let original = try fixture.configuration()
        try fixture.store.save(.init(revision: 4, configurations: [original]))
        let originalBytes = fixture.store.rawRepresentation()
        let moved = InstalledApplicationDescriptor(
            bundleURL: URL(fileURLWithPath: "/Applications/Slack New.app"),
            bundleIdentifier: original.application.bundleIdentifier,
            displayName: "Slack New", version: nil, build: nil, isInstalled: true, isRunning: false
        )
        let replacement = InstalledApplicationDescriptor(
            bundleURL: URL(fileURLWithPath: "/Applications/Slack Replacement.app"),
            bundleIdentifier: original.application.bundleIdentifier,
            displayName: "Slack Replacement", version: nil, build: nil, isInstalled: true, isRunning: false
        )
        let snapshots = RebindSnapshotSequence([
            .init(generation: 9, applications: [moved]),
            .init(generation: 9, applications: [replacement])
        ])
        let writer = ApplicationConfigurationWriter(store: fixture.store)

        await #expect(throws: ApplicationConfigurationWriterError.staleSnapshot) {
            _ = try await writer.rebind(
                configurationID: original.id,
                expectedLibraryRevision: 4,
                expectedConfigurationRevision: original.revision,
                expectedReferenceID: original.application.id,
                expectedOldURL: original.application.lastKnownBundleURL,
                snapshot: .init(generation: 9, applications: [moved]),
                newestSnapshot: { await snapshots.next() },
                savedURLExists: { false }
            )
        }
        #expect(fixture.store.rawRepresentation() == originalBytes)
    }

    @Test
    func staleRebindRollbackUsesCASAndPreservesSameWriterMutationDuringPostSaveAwait() async throws {
        let fixture = try ApplicationStoreFixture()
        defer { fixture.cleanUp() }
        let original = try fixture.configuration()
        try fixture.store.save(.init(revision: 4, configurations: [original]))
        let moved = InstalledApplicationDescriptor(
            bundleURL: URL(fileURLWithPath: "/Applications/Slack New.app"),
            bundleIdentifier: original.application.bundleIdentifier,
            displayName: "Slack New", version: nil, build: nil, isInstalled: true, isRunning: false
        )
        let gate = RebindPostSaveSnapshotGate(
            stable: .init(generation: 9, applications: [moved]),
            stale: .init(generation: 10, applications: [])
        )
        let writer = ApplicationConfigurationWriter(store: fixture.store)
        let rebind = Task {
            try await writer.rebind(
                configurationID: original.id,
                expectedLibraryRevision: 4,
                expectedConfigurationRevision: original.revision,
                expectedReferenceID: original.application.id,
                expectedOldURL: original.application.lastKnownBundleURL,
                snapshot: .init(generation: 9, applications: [moved]),
                newestSnapshot: { await gate.next() },
                savedURLExists: { false }
            )
        }
        await gate.waitUntilPostSaveCheck()
        let updated = try await writer.updateCustomGuidance(
            configurationID: original.id,
            input: "Keep the concurrent edit."
        )
        await gate.releasePostSaveCheck()

        await #expect(throws: ApplicationConfigurationWriterError.concurrentMutation) {
            _ = try await rebind.value
        }
        guard case let .valid(library) = fixture.store.load() else {
            Issue.record("Expected concurrent mutation to remain valid")
            return
        }
        #expect(library.configurations.first?.customGuidance == updated.customGuidance)
        #expect(library.configurations.first?.revision == updated.revision)
        #expect(library.revision == 6)
    }
    @Test
    func absentStoreHasSafeFallbackAndValidLibraryRoundTrips() throws {
        let fixture = try ApplicationStoreFixture()
        defer { fixture.cleanUp() }

        #expect(fixture.store.load() == .absent)
        #expect(fixture.store.safeResolution == .generalNeutral)

        let configuration = try fixture.configuration()
        let library = ApplicationConfigurationLibrary(revision: 3, configurations: [configuration])
        try fixture.store.save(library)

        #expect(fixture.store.load() == .valid(library.normalized()))
    }

    @Test
    func appPromptOverrideRoundTripsAndLegacyPayloadDefaultsToNoOverride() throws {
        let fixture = try ApplicationStoreFixture()
        defer { fixture.cleanUp() }

        let original = try fixture.configuration()
        let overridden = try ApplicationConfiguration(
            id: original.id,
            application: original.application,
            isEnabled: original.isEnabled,
            familyID: original.familyID,
            presetSelection: original.presetSelection,
            customGuidance: original.customGuidance,
            promptOverride: try ScribeCustomGuidance("Use a compact status-update format."),
            revision: original.revision
        )
        try fixture.store.save(.init(revision: 2, configurations: [overridden]))
        guard case let .valid(saved) = fixture.store.load() else {
            Issue.record("Expected prompt override to round-trip")
            return
        }
        #expect(
            saved.configurations.first?.promptOverride?.rawValue
                == "Use a compact status-update format."
        )

        let encoded = try JSONEncoder().encode(
            ApplicationConfigurationEnvelope(
                library: .init(revision: 1, configurations: [original])
            )
        )
        let object = try #require(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        fixture.defaults.set(legacyData, forKey: fixture.key)
        guard case let .valid(legacy) = fixture.store.load() else {
            Issue.record("Expected legacy configuration to remain decodable")
            return
        }
        #expect(legacy.configurations.first?.promptOverride == nil)
    }

    @Test
    func malformedFutureDuplicateAndInvalidFieldsRejectWholeEnvelopeAndPreserveBytes() throws {
        let fixture = try ApplicationStoreFixture()
        defer { fixture.cleanUp() }
        let configuration = try fixture.configuration()
        let duplicateReference = try fixture.configuration(
            id: UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!
        )
        let future = try JSONEncoder().encode(ApplicationConfigurationEnvelope(
            schemaVersion: 999,
            library: .init(revision: 1, configurations: [configuration])
        ))
        let duplicateIDs = try JSONEncoder().encode(ApplicationConfigurationEnvelope(
            library: .init(revision: 1, configurations: [configuration, configuration])
        ))
        let duplicateReferences = try JSONEncoder().encode(ApplicationConfigurationEnvelope(
            library: .init(revision: 1, configurations: [configuration, duplicateReference])
        ))

        for (bytes, rejection) in [
            (Data("bad".utf8), ApplicationConfigurationRejection.malformed),
            (future, .futureSchema),
            (duplicateIDs, .duplicateConfigurationID),
            (duplicateReferences, .duplicateApplicationReference)
        ] {
            fixture.defaults.set(bytes, forKey: fixture.key)
            #expect(fixture.store.load() == .rejected(rejection))
            #expect(fixture.store.safeResolution == .generalNeutral)
            #expect(fixture.defaults.data(forKey: fixture.key) == bytes)
        }
    }

    @Test
    func duplicateReferencesAreComparedAfterCanonicalNormalization() throws {
        let fixture = try ApplicationStoreFixture()
        defer { fixture.cleanUp() }
        let first = try fixture.configuration()
        let equivalent = try ApplicationConfiguration(
            id: UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!,
            application: ApplicationReference(
                id: UUID(uuidString: "DDDDDDDD-DDDD-DDDD-DDDD-DDDDDDDDDDDD")!,
                bundleIdentifier: "  com.tinyspeck.slackmacgap  ",
                lastKnownBundleURL: URL(fileURLWithPath: "/Applications/Utilities/../Slack.app"),
                lastKnownDisplayName: "Slack"
            ),
            isEnabled: true,
            familyID: .messaging,
            presetSelection: .familyDefault,
            customGuidance: nil,
            revision: 1
        )
        let bytes = try JSONEncoder().encode(ApplicationConfigurationEnvelope(
            library: .init(revision: 1, configurations: [first, equivalent])
        ))
        fixture.defaults.set(bytes, forKey: fixture.key)

        #expect(fixture.store.load() == .rejected(.duplicateApplicationReference))
        #expect(fixture.defaults.data(forKey: fixture.key) == bytes)
    }

    @Test
    func customGuidanceNormalizesWhitespaceAndEnforcesByteAndControlBoundaries() throws {
        #expect(try ScribeCustomGuidance("  Use British spelling.\n  ").rawValue == "Use British spelling.")
        #expect(try ScribeCustomGuidance(String(repeating: "é", count: 1_000)).rawValue.utf8.count == 2_000)
        #expect(throws: ApplicationConfigurationValidationError.guidanceTooLarge) {
            try ScribeCustomGuidance(String(repeating: "é", count: 1_001))
        }
        #expect(throws: ApplicationConfigurationValidationError.invalidGuidance) {
            try ScribeCustomGuidance("Do this\u{0000}")
        }
    }

    @Test
    func persistedEnvelopeContainsNoRuntimeIdentityOrIconSurface() throws {
        let fixture = try ApplicationStoreFixture()
        defer { fixture.cleanUp() }
        try fixture.store.save(.init(revision: 1, configurations: [try fixture.configuration()]))
        let bytes = try #require(fixture.defaults.data(forKey: fixture.key))
        let text = try #require(String(data: bytes, encoding: .utf8))

        for forbidden in ["processIdentifier", "pid", "icon", "focusRevision", "transcript", "processedDictation"] {
            #expect(!text.contains(forbidden))
        }
    }

    @Test
    func upsertUsesInstalledDescriptorIdentityAndKeepsDuplicateInstallationsDistinct() async throws {
        let fixture = try ApplicationStoreFixture()
        defer { fixture.cleanUp() }
        let writer = ApplicationConfigurationWriter(store: fixture.store)
        let first = InstalledApplicationDescriptor(
            bundleURL: URL(fileURLWithPath: "/Applications/Codex.app"),
            bundleIdentifier: "com.openai.codex",
            displayName: "Codex",
            version: nil, build: nil, isInstalled: true, isRunning: false
        )
        let second = InstalledApplicationDescriptor(
            bundleURL: URL(fileURLWithPath: "/Applications/Codex Beta.app"),
            bundleIdentifier: "com.openai.codex",
            displayName: "Codex Beta",
            version: nil, build: nil, isInstalled: true, isRunning: false
        )
        let firstSaved = try await writer.upsert(application: first, familyID: .coding)
        let secondSaved = try await writer.upsert(application: second, familyID: .coding)
        let updatedFirst = try await writer.upsert(
            application: first,
            familyID: .coding,
            customGuidance: try ScribeCustomGuidance("Keep code blocks exact.")
        )

        #expect(firstSaved.id == updatedFirst.id)
        #expect(updatedFirst.application.id == firstSaved.application.id)
        #expect(secondSaved.id != firstSaved.id)
        guard case let .valid(library) = fixture.store.load() else {
            Issue.record("Expected a valid library")
            return
        }
        #expect(library.configurations.count == 2)
        #expect(library.configurations.map(\.application.lastKnownBundleURL).contains(first.bundleURL))
        #expect(library.configurations.map(\.application.lastKnownBundleURL).contains(second.bundleURL))
    }

    @Test
    func upsertRejectsDescriptorsOutsideInstalledAppCatalog() async throws {
        let fixture = try ApplicationStoreFixture()
        defer { fixture.cleanUp() }
        let writer = ApplicationConfigurationWriter(store: fixture.store)
        let manualBundleIdentifierSurrogate = InstalledApplicationDescriptor(
            bundleURL: URL(fileURLWithPath: "/tmp/not-installed.app"),
            bundleIdentifier: "com.example.manual",
            displayName: "Manual",
            version: nil, build: nil, isInstalled: false, isRunning: false
        )
        await #expect(throws: ApplicationConfigurationWriterError.invalidInstalledApplication) {
            _ = try await writer.upsert(application: manualBundleIdentifierSurrogate, familyID: .general)
        }
    }
}

private actor RebindSnapshotSequence {
    private var snapshots: [InstalledApplicationCatalogSnapshot]
    init(_ snapshots: [InstalledApplicationCatalogSnapshot]) { self.snapshots = snapshots }
    func next() -> InstalledApplicationCatalogSnapshot { snapshots.removeFirst() }
}

private actor RebindPostSaveSnapshotGate {
    private let stable: InstalledApplicationCatalogSnapshot
    private let stale: InstalledApplicationCatalogSnapshot
    private var callCount = 0
    private var postSaveCheckStarted = false
    private var continuation: CheckedContinuation<Void, Never>?
    init(stable: InstalledApplicationCatalogSnapshot, stale: InstalledApplicationCatalogSnapshot) {
        self.stable = stable
        self.stale = stale
    }
    func next() async -> InstalledApplicationCatalogSnapshot {
        callCount += 1
        guard callCount > 1 else { return stable }
        postSaveCheckStarted = true
        await withCheckedContinuation { continuation = $0 }
        return stale
    }
    func waitUntilPostSaveCheck() async {
        while !postSaveCheckStarted { await Task.yield() }
    }
    func releasePostSaveCheck() {
        continuation?.resume()
        continuation = nil
    }
}

private struct ApplicationStoreFixture {
    let suite: String
    let defaults: UserDefaults
    let key = "CadenceTests.applicationLibrary.owned-by-fixture"
    let store: ApplicationConfigurationStore

    init() throws {
        suite = "CadenceTests.ApplicationLibrary.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
        store = ApplicationConfigurationStore(defaults: defaults, key: key)
    }

    func cleanUp() {
        defaults.removePersistentDomain(forName: suite)
    }

    func configuration(
        id: UUID = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
    ) throws -> ApplicationConfiguration {
        try ApplicationConfiguration(
            id: id,
            application: ApplicationReference(
                id: UUID(uuidString: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC")!,
                bundleIdentifier: "com.tinyspeck.slackmacgap",
                lastKnownBundleURL: URL(fileURLWithPath: "/Applications/Slack.app"),
                lastKnownDisplayName: " Slack "
            ),
            isEnabled: true,
            familyID: .messaging,
            presetSelection: .explicit(try ScribePresetID("messaging.formal")),
            customGuidance: ScribeCustomGuidance("Use British spelling."),
            revision: 1
        )
    }
}
