#if DEBUG
import AppKit
import Foundation
import Security

enum ScribeLaunchFixture: String {
    case setup
    case settings
    case history
    case directReady = "direct-ready"
    case listening
    case transcribing
    case generating
    case generatingSlow = "generating-slow"
    case slackReview
    case claudeReview = "claude-review"
    case insertionRecovery
    case literalFailure = "literal-failure"
    case retryableFailure = "retryable-failure"
    case nonRetryableFailure = "nonretryable-failure"
    case success
    case controlSemantics = "control-semantics"
    case factsReview = "facts-review"
}

enum ScribeLaunchFixtures {
    /// Exercise the actual staging and ownership checks without publishing
    /// fixture text to the system clipboard or inspecting the user's copy.
    @MainActor static let reviewPasteboard: (any PasteboardPublication)? = {
        guard current != nil, ProcessInfo.processInfo.arguments.contains("--isolated-copy-review") else { return nil }
        return ReviewPasteboard()
    }()

    @MainActor private final class ReviewPasteboard: PasteboardPublication {
        private(set) var changeCount = 0
        private var item: NSPasteboardItem?

        func clearContents() -> Int {
            item = nil
            changeCount += 1
            return changeCount
        }

        func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
            guard objects.count == 1, let staged = objects.first as? NSPasteboardItem,
                  staged.string(forType: .string)?.isEmpty == false else { return false }
            item = staged
            return true
        }
    }


    static let supportedPanelWidths: [CGFloat] = [420, 520, 559, 560, 720]

    static var current: ScribeLaunchFixture? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--scribe-fixture"),
              arguments.indices.contains(index + 1) else {
            return nil
        }
        return ScribeLaunchFixture(rawValue: arguments[index + 1])
    }

    // A standalone review process hosts views without opening Cadence's
    // windows. Never reuse the ordinary app's storage, account or devices.
    static var offscreenReview: Bool {
        guard let id = meetingJourneyID else { return false }
        let arguments = ProcessInfo.processInfo.arguments
        let review = ["--scribe-fixture", "settings", "--recording-journey", id.uuidString,
                      "--meeting-review", "--offscreen-review"]
        return arguments.dropFirst().elementsEqual(review)
            || arguments.dropFirst().elementsEqual(review + ["--disable-scribe"])
    }

    static var settingsContentWidth: CGFloat? {
        guard !offscreenReview, current == .settings || current == .setup else { return nil }
        return panelWidth ?? 720
    }

    static var disablesLegacyProvider: Bool {
        current == .setup
    }

    static var usesIsolatedRuntimeStorage: Bool { current != nil || usesServiceTestHost }

    static var usesServiceTestHost: Bool {
        guard current == nil else { return false }
        return NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil
    }

    // A single isolated suite may survive the explicit onboarding relaunch.
    // Never accept a defaults domain or a path from the command line.
    static var onboardingJourneyID: UUID? {
        let args = ProcessInfo.processInfo.arguments
        guard current == .settings, let flag = args.firstIndex(of: "--onboarding-journey"),
              args.indices.contains(flag + 1) else { return nil }
        return UUID(uuidString: args[flag + 1])
    }

    static var recordingJourneyID: UUID? {
        let args = ProcessInfo.processInfo.arguments
        guard current == .settings || current == .history, onboardingJourneyID == nil,
              let flag = args.firstIndex(of: "--recording-journey"), args.indices.contains(flag + 1) else { return nil }
        return UUID(uuidString: args[flag + 1])
    }

    static var meetingJourneyID: UUID? {
        guard current == .settings, ProcessInfo.processInfo.arguments.contains("--meeting-review") else { return nil }
        return recordingJourneyID
    }

    static func runtimeDefaults() -> UserDefaults {
        guard usesIsolatedRuntimeStorage else { return .standard }
        let suffix = onboardingJourneyID.map { "journey." + $0.uuidString }
            ?? recordingJourneyID.map { "recording." + $0.uuidString }
            ?? current?.rawValue ?? "unit-test-host"
        let suiteName = "com.darshshah.Cadence.debug.\(suffix)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            preconditionFailure("Cadence could not create isolated debug defaults")
        }
        if onboardingJourneyID == nil, meetingJourneyID == nil { defaults.removePersistentDomain(forName: suiteName) }
        return defaults
    }

    /// The V2 reconciler enumerates staged keys at startup. Every store
    /// used with disposable defaults must have the same lifetime, including
    /// the credential enumeration and provider discovery paths.
    static func providerDependencies() -> (vault: any ScribeCredentialVaulting, transport: any ScribeHTTPTransporting) {
        if usesIsolatedRuntimeStorage {
            return (KeychainScribeCredentialVault(executor: VolatileScribeCredentialStore()), OfflineFixtureTransport())
        }
        return (KeychainScribeCredentialVault(), ScribeHTTPTransport())
    }

    static func prepareEmptyProviderLibrary(in defaults: UserDefaults) throws {
        // The normal migration seeds Apple Intelligence on first use. Setup
        // represents the supported state after the last provider was removed.
        try ScribeProviderLibraryStore(defaults: defaults).save(
            .init(revision: 1, configurations: [], activeConfigurationID: nil)
        )
        try AdaptiveScribeMigrationMarkerStore(defaults: defaults).markComplete(.providerLibrary)
    }

    static var appearance: AppearancePreference? {
        let arguments = ProcessInfo.processInfo.arguments
        guard current != nil, let index = arguments.firstIndex(of: "--scribe-fixture-appearance"),
              arguments.indices.contains(index + 1) else { return nil }
        return AppearancePreference(rawValue: arguments[index + 1])
    }

    static var panelWidth: CGFloat? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--scribe-fixture-width"),
              arguments.indices.contains(index + 1),
              let width = Double(arguments[index + 1]),
              supportedPanelWidths.contains(CGFloat(width)) else {
            return nil
        }
        return CGFloat(width)
    }

    static var accessibilityOverride: CadenceAccessibilityPreferences? {
        let arguments = Set(ProcessInfo.processInfo.arguments)
        let preferences = CadenceAccessibilityPreferences(
            reduceMotion: arguments.contains("--scribe-fixture-reduce-motion"),
            reduceTransparency: arguments.contains("--scribe-fixture-reduce-transparency"),
            differentiateWithoutColor: arguments.contains("--scribe-fixture-differentiate-without-color"),
            increasedContrast: arguments.contains("--scribe-fixture-increased-contrast")
        )
        return preferences == .standard ? nil : preferences
    }

    static var usesLargeText: Bool {
        ProcessInfo.processInfo.arguments.contains("--scribe-fixture-large-text")
    }

    static var showsActionFocusProbe: Bool {
        ProcessInfo.processInfo.arguments.contains("--scribe-fixture-focus-probe")
    }

    static var usesNotchPresentation: Bool {
        ProcessInfo.processInfo.arguments.contains("--scribe-notch-presentation")
    }

    /// Inert local review data for the actual panel and notch renderers.
    /// Only a synthetic review fixture can select one of these screens.
    struct LocalReview {
        let state: ScribeSessionState
        var facts: ScribeSessionFactsReviewSource?
        var selection: ScribeSelectedTextReviewSource?
    }

    static func reviewExample(id: UUID) -> LocalReview? {
        let args = ProcessInfo.processInfo.arguments
        guard current == .slackReview, let i = args.firstIndex(of: "--local-review"),
              args.indices.contains(i + 1) else { return nil }
        let deadline = Date.now.addingTimeInterval(90)
        switch args[i + 1] {
        case "save":
            return LocalReview(state: .persistentMemoryProposal(.init(requestID: id, proposalID: UUID(),
                fact: "The design review is tentatively scheduled for Friday.", confirmationDeadline: deadline)))
        case "forget":
            return LocalReview(state: .persistentMemoryForgetProposal(.init(requestID: id, proposalID: UUID(), factCount: 1,
                selectedFact: "The design review is tentatively scheduled for Friday.",
                confirmationDeadline: deadline)))
        case "facts":
            let result = ScribeResult(requestID: id, text: "The workshop starts Friday. The review is confirmed for Monday.")
            let ids = [UUID(), UUID(), UUID()]
            let source = ScribeSessionFactsReviewSource(
                id: id, facts: ["The review might start Friday.", "The workshop starts Monday.",
                               "The workshop budget is at most $400."],
                recordIDs: ids, kind: .mixed, reviewedText: result.text,
                versionID: UUID(), details: [
                    ids[0]: .init(kind: .saved, expiresAt: deadline, corrected: true),
                    ids[1]: .init(kind: .session, expiresAt: deadline, corrected: false),
                    ids[2]: .init(kind: .session, expiresAt: deadline, corrected: false)
                ]
            )
            return LocalReview(state: .reviewing(result), facts: source)
        case "selection":
            let words = "The workshop begins on Friday."
            let source = ScribeSelectedTextReviewSource(
                id: UUID(), text: words, includedUTF8Bytes: words.utf8.count, isExcluded: false
            )
            return LocalReview(state: .reviewing(.init(requestID: id, text: "The workshop starts Friday.")),
                               selection: source)
        default: return nil
        }
    }

    static var transcriptHistory: [TranscriptHistoryItem] {
        guard current == .history else { return [] }
        if recordingJourneyID != nil, ProcessInfo.processInfo.arguments.contains("--ending-review") {
            let time = Date(timeIntervalSince1970: 1_722_000_000)
            var item = TranscriptHistoryItem(id: UUID(uuidString: "68EB8B8E-B3DC-42FA-9450-4B78CB526D95")!,
                                             text: "We can deliver on Friday.", createdAt: time)
            item.deliveryNotice = .interrupted
            return [item] + (1...28).map {
                TranscriptHistoryItem(text: "Local rehearsal \($0).", createdAt: time.addingTimeInterval(-Double($0)))
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--delivery-review") {
            let states: [DictationDeliveryNotice] = [
                .cursorAdvanced, .eventsPosted, .checkEditor, .notInserted, .clipboardOnly
            ]
            return states.enumerated().map { index, notice in
                var item = TranscriptHistoryItem(
                    id: UUID(uuidString: "7D260ACB-8416-4E74-AD9A-8474A279066\(index)")!,
                    text: "Review example \(index + 1). Check this ending.",
                    createdAt: Date(timeIntervalSince1970: 1_722_000_000 - Double(index))
                )
                item.deliveryNotice = notice
                return item
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--remainder-review") {
            var item = TranscriptHistoryItem(
                id: UUID(uuidString: "E6A927B0-6045-4413-972D-5C0B621F5D57")!,
                text: "First Jo sends the note. Then Jo checks the café schedule 👩🏽‍💻.",
                createdAt: Date(timeIntervalSince1970: 1_722_000_000)
            )
            item.deliveryNotice = .checkEditor
            return [item]
        }
        return [
            TranscriptHistoryItem(
                id: UUID(uuidString: "A3416A3E-8332-4EFF-A8DA-72DC81C72DE7")!,
                text: "The composed fixture result.",
                createdAt: Date(timeIntervalSince1970: 1_722_000_000),
                composeOriginalText: "The original spoken fixture."
            ),
            TranscriptHistoryItem(
                id: UUID(uuidString: "692A27CF-7AE0-4867-9CCA-7BF9790508CC")!,
                text: "An earlier composed fixture result.",
                createdAt: Date(timeIntervalSince1970: 1_721_999_500),
                composeOriginalText: "An earlier spoken fixture."
            ),
            TranscriptHistoryItem(
                id: UUID(uuidString: "EBC64F07-8BAE-4DBB-A392-522622FA8045")!,
                text: "An earlier plain dictation.",
                createdAt: Date(timeIntervalSince1970: 1_721_999_000)
            ),
        ]
    }

    static func apply(to defaults: UserDefaults) {
        guard current != nil else { return }
        defaults.removeObject(forKey: ScribeProviderConfigurationStore.defaultKey)
        if current == .setup {
            do { try prepareEmptyProviderLibrary(in: defaults) }
            catch { preconditionFailure("Could not create the isolated provider setup fixture") }
        }
        defaults.removeObject(forKey: WritingEnvironmentStore.defaultKey)
        defaults.removeObject(forKey: AdaptiveScribeMigrationService.ledgerKey)
        if onboardingJourneyID == nil {
            try? OnboardingProgressStore(defaults: defaults).save(OnboardingProgress(
                stepIndex: OnboardingStep.allCases.count - 1,
                isComplete: true,
                wasSkipped: false
            ))
        }
        if current == .settings,
           ProcessInfo.processInfo.arguments.contains("--scribe-fixture-profiles") {
            // Synthetic profiles only, written into the isolated fixture suite.
            let configurations = [false, true].map { customized in
                try! ApplicationConfiguration(
                    id: UUID(uuidString: customized
                        ? "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"
                        : "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!,
                    application: ApplicationReference(
                        bundleIdentifier: customized ? "example.fixture.custom" : "example.fixture.builtin",
                        lastKnownBundleURL: URL(fileURLWithPath: customized
                            ? "/Applications/Fixture Custom.app" : "/Applications/Fixture Builtin.app"),
                        lastKnownDisplayName: customized ? "Fixture Custom" : "Fixture Builtin"
                    ),
                    isEnabled: true,
                    familyID: .messaging,
                    presetSelection: .familyDefault,
                    customGuidance: nil,
                    promptOverride: customized ? try! ScribeCustomGuidance("Keep fixture messages brief.") : nil,
                    revision: 1
                )
            }
            try! ApplicationConfigurationStore(defaults: defaults).save(
                .init(revision: 1, configurations: configurations)
            )
        }
        defaults.set(true, forKey: "Cadence.scribeEnabled")
        defaults.set(true, forKey: AdaptiveScribeMigrationService.adaptationEnabledKey)
    }
}

private actor VolatileScribeCredentialStore: ScribeSecurityItemExecuting {
    private var values: [String: [String: Data]] = [:]

    func add(service: String, account: String, value: Data) throws {
        guard values[service]?[account] == nil else {
            throw ScribeCredentialStoreError.keychain(errSecDuplicateItem)
        }
        values[service, default: [:]][account] = value
    }

    func load(service: String, account: String) -> Data? {
        values[service]?[account]
    }

    func delete(service: String, account: String) {
        values[service]?.removeValue(forKey: account)
    }

    func accounts(service: String) -> Set<String> {
        Set(values[service, default: [:]].keys)
    }
}

private struct OfflineFixtureTransport: ScribeHTTPTransporting {
    func send(_ request: URLRequest, deadline: Duration) async throws -> ScribeHTTPResponse {
        throw ScribeHTTPTransportError.url(.notConnectedToInternet)
    }
}

/// Match the disclosure and invalidation behavior in both renderers without
/// reading an editor, recording, or starting a provider in a static fixture.
@MainActor
protocol SelectionFixtureModel: AnyObject {
    var selectedTextReviewSource: ScribeSelectedTextReviewSource? { get }
    var onInspectSelectedTextSource: ((UUID) -> Bool)? { get set }
    var onExcludeSelectedTextSource: ((UUID) -> Void)? { get set }
    var onRecordWithoutSelectedSource: ((UUID) -> Void)? { get set }
    var onRefreshSelectedTextSource: ((UUID) -> Void)? { get set }
    var onPreviewSelectedTextSource: ComposeReviewPreviewAction? { get set }
    func updateSelectedTextReviewSource(_ source: ScribeSelectedTextReviewSource?)
}

extension ScribeNotchViewModel: SelectionFixtureModel {}
extension ScribePanelViewModel: SelectionFixtureModel {}

extension SelectionFixtureModel {
    func installFixtureSelection(_ source: ScribeSelectedTextReviewSource) {
        onInspectSelectedTextSource = { $0 == source.id }
        onRecordWithoutSelectedSource = nil
        onRefreshSelectedTextSource = nil
        onPreviewSelectedTextSource = nil
        onExcludeSelectedTextSource = { [weak self] id in
            guard id == source.id, self?.selectedTextReviewSource?.id == id else { return }
            self?.updateSelectedTextReviewSource(.init(
                id: id, text: source.text, includedUTF8Bytes: source.includedUTF8Bytes, isExcluded: true
            ))
        }
        updateSelectedTextReviewSource(source)
    }
}
#endif
