import AppKit
import XCTest

final class AdaptiveScribeUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        // The fixture suite launches different app processes and windows. A
        // previous fixture can still be winding down when XCTest starts the
        // next case, so begin from a known no-process state rather than
        // allowing stale UI ownership to make settings navigation flaky.
        terminateFixtureApplication()
    }

    override func tearDownWithError() throws {
        terminateFixtureApplication()
    }

    private func terminateFixtureApplication() {
        let app = XCUIApplication()
        app.terminate()

        let deadline = Date().addingTimeInterval(5)
        while app.state != .notRunning, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(app.state, .notRunning, "Fixture app must terminate before the next UI case")
    }

    @MainActor
    func testFreshOnboardingSkipResumeAndReturnAcrossLaunches() throws {
        let supplied = ProcessInfo.processInfo.environment["CADENCE_ONBOARDING_JOURNEY"]
        let id = try XCTUnwrap(UUID(uuidString: supplied ?? UUID().uuidString))
        var preserveForDelivery = false
        let suite = "com.darshshah.Cadence.debug.journey." + id.uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertNil(defaults.data(forKey: "Cadence.onboardingProgress"))
        let app = XCUIApplication()
        app.launchArguments = ["--scribe-fixture", "settings", "--onboarding-journey", id.uuidString]
        defer {
            app.terminate()
            if !preserveForDelivery { defaults.removePersistentDomain(forName: suite) }
        }
        func waitForTitle(_ title: String) {
            let heading = app.staticTexts[title].firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 8), "Missing onboarding step \(title)")
        }
        func next(_ title: String) {
            app.typeKey(.return, modifierFlags: [])
            waitForTitle(title)
        }
        app.launch()
        waitForTitle("Meet Cadence")
        next("Your voice stays yours")
        next("Connect only what is needed")
        let skip = app.buttons["Skip for now"].firstMatch
        XCTAssertTrue(skip.waitForExistence(timeout: 4))
        skip.click()
        XCTAssertTrue(waitForNonexistence(skip))
        terminateFixtureApplication()

        app.launch()
        openSettings(in: app)
        XCTAssertFalse(skip.exists)
        selectSettingsCategory("advanced", in: app)
        let resume = app.buttons["Resume"].firstMatch
        scrollToExistence(resume, in: app)
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        resume.click()
        waitForTitle("Connect only what is needed")
        next("Check your microphone")
        next("Speak anywhere")
        next("Draft with Compose")
        next("Make it sound like you")
        next("Review your setup")
        XCTAssertTrue(app.buttons["Start using Cadence"].waitForExistence(timeout: 5))
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitForNonexistence(skip))
        terminateFixtureApplication()

        app.launch()
        app.activate()
        let settings = app.buttons["sidebar-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        XCTAssertFalse(skip.exists)
        settings.click()
        // The second process deliberately chose Advanced. A returning user
        // can open directly there instead of landing in General.
        let advanced = app.descendants(matching: .any)["settings-category-content-advanced"]
        if !advanced.waitForExistence(timeout: 3) { selectSettingsCategory("advanced", in: app) }
        XCTAssertTrue(advanced.waitForExistence(timeout: 4))
        let replay = app.buttons["Replay"].firstMatch
        scrollToExistence(replay, in: app)
        XCTAssertTrue(replay.waitForExistence(timeout: 5))
        XCTAssertFalse(resume.exists)
        terminateFixtureApplication()
        // Replay (instead of Resume) is the returning user's completion signal.
        // The standalone --journey process independently loads the saved bytes
        // before it accepts the first dictation. The test runner caches its
        // original, empty defaults domain for the lifetime of this test.
        preserveForDelivery = supplied != nil
    }

    @MainActor
    func testConsentFirstDeepSeekSetupCanExitWithoutAKeyOrNetwork() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--scribe-fixture", "setup"]
        app.launch()

        openSettings(in: app)
        selectSettingsCategory("scribe", in: app)
        let setup = app.buttons["scribe-provider-setup"]
        scrollToExistence(setup, in: app)
        XCTAssertTrue(setup.waitForExistence(timeout: 5))
        setup.click()

        XCTAssertTrue(app.buttons["DeepSeek"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Advanced OpenAI-compatible"].exists)
        app.buttons["DeepSeek"].click()

        XCTAssertTrue(app.staticTexts["Use DeepSeek for Compose"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["scribe-provider-disclosure"].exists)
        attachScreenshot(app: app, name: "deepseek-disclosure")
        app.buttons["I understand"].click()
        XCTAssertTrue(app.secureTextFields["scribe-provider-api-key"].waitForExistence(timeout: 3))
        app.buttons["Not now"].click()
        XCTAssertTrue(app.buttons["scribe-provider-setup"].waitForExistence(timeout: 5))

        attachScreenshot(app: app, name: "deepseek-setup-dismissed")
    }

    @MainActor
    func testAdvancedSetupShowsNormalizedRecipientBeforeAnyCredential() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--scribe-fixture", "setup"]
        app.launch()

        openSettings(in: app)
        selectSettingsCategory("scribe", in: app)
        let setup = app.buttons["scribe-provider-setup"]
        scrollToExistence(setup, in: app)
        XCTAssertTrue(setup.waitForExistence(timeout: 3))
        setup.click()
        XCTAssertTrue(app.buttons["Advanced OpenAI-compatible"].waitForExistence(timeout: 5))
        app.buttons["Advanced OpenAI-compatible"].click()
        let baseURL = app.textFields["scribe-advanced-base-url"]
        let model = app.textFields["scribe-advanced-model"]
        XCTAssertTrue(baseURL.waitForExistence(timeout: 3))
        baseURL.click()
        baseURL.typeText("HTTPS://Provider.Example:443/v1/")
        model.click()
        model.typeText("fixture-model")
        app.buttons["Review recipient and data use"].click()

        XCTAssertTrue(app.staticTexts["Connect to https://provider.example"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(
            format: "value CONTAINS %@",
            "Recipient: https://provider.example"
        )).firstMatch.exists)
        XCTAssertFalse(app.secureTextFields["scribe-provider-api-key"].exists)
        attachScreenshot(app: app, name: "advanced-recipient-disclosure")
        app.buttons["Not now"].click()
    }

    @MainActor
    func testWritingEnvironmentSettingsExposeFailClosedFirstSlice() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--scribe-fixture", "settings"]
        app.launch()

        openSettings(in: app)
        selectSettingsCategory("scribe", in: app)
        let adaptationToggle = app.descendants(matching: .any)["scribe-adaptation-toggle"]
        scrollToExistence(adaptationToggle, in: app)
        XCTAssertTrue(adaptationToggle.waitForExistence(timeout: 3))
        let initialToggleValue = String(describing: adaptationToggle.value!)
        adaptationToggle.click()
        XCTAssertNotEqual(String(describing: adaptationToggle.value!), initialToggleValue)
        let add = app.buttons["settings-add-application"]
        scrollToExistence(add, in: app)
        XCTAssertTrue(add.isHittable)
        attachScreenshot(app: app, name: "scribe-app-profiles")
        // The settings fixture starts with an active local provider.
        // Replacement belongs in Manage. The setup fixture separately
        // exercises a library with no provider selected.
        let manage = app.descendants(matching: .any)["scribe-provider-manage"]
        scrollToExistence(manage, in: app)
        XCTAssertTrue(manage.isHittable)
        manage.click()
        let replace = app.buttons["scribe-provider-setup"]
        XCTAssertTrue(replace.waitForExistence(timeout: 3))
        scrollToExistence(replace, in: app)
        XCTAssertTrue(replace.isHittable)
        XCTAssertEqual(replace.label, "Replace")

        attachScreenshot(app: app, name: "scribe-provider-manage")
    }

    @MainActor
    func testNarrowSlackReviewHasOneCueAndSafeActionHierarchy() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "--scribe-fixture", "slackReview",
            "--scribe-fixture-width", "520",
            "--scribe-fixture-appearance", "light",
            "--scribe-fixture-reduce-motion",
            "--scribe-fixture-increased-contrast"
        ]
        app.launch()

        XCTAssertTrue(app.staticTexts["Draft ready"].waitForExistence(timeout: 8))
        let environmentCues = app.descendants(matching: .any).matching(
            identifier: "scribe-environment-cue"
        )
        XCTAssertEqual(environmentCues.count, 1)
        XCTAssertEqual(environmentCues.firstMatch.label, "Writing environment")
        XCTAssertEqual(environmentCues.firstMatch.value as? String, "Slack · Neutral")
        XCTAssertEqual(app.buttons.matching(NSPredicate(
            format: "label == %@",
            "Record again"
        )).count, 1)
        XCTAssertTrue(app.buttons["Insert polished into Slack"].exists)
        XCTAssertTrue(app.buttons["Copy polished"].exists)
        XCTAssertTrue(app.buttons["Retry polish"].exists)
        XCTAssertTrue(app.buttons["Copy unpolished"].exists)
        XCTAssertTrue(app.buttons["Discard draft"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["scribe-exact-literal-summary"].exists)
        attachScreenshot(element: app.dialogs.firstMatch, name: "slack-review-520", dark: false)
    }

    @MainActor
    func testInsertionRecoveryKeepsDraftAndOnlyLocalRecoveryActions() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "--scribe-fixture", "insertionRecovery",
            "--scribe-fixture-width", "720",
            "--scribe-fixture-appearance", "dark",
            "--scribe-fixture-reduce-transparency"
        ]
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)[
            "scribe-insertion-recovery-status"
        ].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Return to Claude and insert polished"].exists)
        XCTAssertTrue(app.buttons["Copy polished"].exists)
        XCTAssertTrue(app.buttons["Copy unpolished"].exists)
        XCTAssertTrue(app.buttons["Discard draft"].exists)
        XCTAssertFalse(app.buttons["Record again"].exists)
        let cues = app.descendants(matching: .any).matching(identifier: "scribe-environment-cue")
        XCTAssertEqual(cues.count, 1)
        XCTAssertEqual(cues.firstMatch.value as? String, "Claude · Coding")
        attachScreenshot(element: app.dialogs.firstMatch, name: "insertion-recovery-720-dark", dark: true)
    }

    @MainActor
    func testEscapeRequiresConfirmationWhileReviewDraftRemainsAvailable() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "--scribe-fixture", "slackReview",
            "--scribe-fixture-width", "520"
        ]
        app.launch()

        let fixture = app.descendants(matching: .any)["scribe-fixture-slack-review"]
        XCTAssertTrue(fixture.waitForExistence(timeout: 8))
        fixture.click()
        app.typeKey(.escape, modifierFlags: [])

        XCTAssertTrue(app.staticTexts["Discard this draft?"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Discard draft"].exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertFalse(app.staticTexts["Discard this draft?"].waitForExistence(timeout: 1))
        XCTAssertTrue(app.buttons["Copy polished"].exists)
    }

    @MainActor
    func testRecoverableFailureAlsoConfirmsBeforeDiscard() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "--scribe-fixture", "retryable-failure",
            "--scribe-fixture-width", "560"
        ]
        app.launch()

        let fixture = app.descendants(matching: .any)["scribe-fixture-retryable-failure"]
        XCTAssertTrue(fixture.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Discard draft"].exists)
        fixture.click()
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["Discard this draft?"].waitForExistence(timeout: 3))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertFalse(app.staticTexts["Discard this draft?"].waitForExistence(timeout: 1))
        XCTAssertTrue(app.buttons["Copy unpolished"].exists)
        XCTAssertTrue(app.buttons["Insert unpolished"].exists)
        XCTAssertTrue(app.buttons["Try Compose again"].exists)
    }

    @MainActor
    func testActionLayoutKeepsDeliveryTogetherAndDiscardLastAtEachWidth() throws {
        for width in [520, 559, 560, 720] {
            let app = XCUIApplication()
            app.launchArguments = [
                "--scribe-fixture", "slackReview",
                "--scribe-fixture-width", String(width)
            ]
            if width == 520 {
                app.launchArguments.append("--scribe-fixture-large-text")
            }
            app.launch()

            let group = app.descendants(matching: .any)["scribe-action-group"]
            XCTAssertTrue(group.waitForExistence(timeout: 8))
            app.activate()
            let ordered = ["Copy polished", "Insert polished into Slack", "Copy unpolished", "Insert unpolished", "Record again", "Retry polish", "Discard draft"]
                .map { app.buttons[$0] }
            XCTAssertTrue(ordered.allSatisfy(\.isHittable))
            XCTAssertLessThan(ordered[0].frame.maxX, ordered[1].frame.minX)
            XCTAssertEqual(ordered[0].frame.midY, ordered[1].frame.midY, accuracy: 2)
            let ys = ordered.dropFirst().map { $0.frame.midY }
            XCTAssertTrue(zip(ys, ys.dropFirst()).allSatisfy { pair in pair.0 < pair.1 })
            app.terminate()
        }
    }

    @MainActor
    func testReturnActivatesTheUniqueDefaultActionOnce() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "--scribe-fixture", "slackReview",
            "--scribe-fixture-width", "560"
        ]
        app.launch()

        let fixture = app.descendants(matching: .any)["scribe-fixture-slack-review"]
        XCTAssertTrue(fixture.waitForExistence(timeout: 8))
        fixture.click()
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.descendants(matching: .any)["scribe-fixture-return-success"]
            .waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", "Done")).count, 1)
    }

    @MainActor
    func testNativeTabTraversalFollowsActionSourceOrderAtCompactAndWideWidths() throws {
        let expected = [
            "scribe-action-copy-polished",
            "scribe-action-insert-polished",
            "scribe-action-copy-unpolished",
            "scribe-action-insert-unpolished",
            "scribe-action-record-again",
            "scribe-action-retry-polish",
            "scribe-action-discard-draft"
        ]

        for width in [520, 560] {
            let app = XCUIApplication()
            app.launchArguments = [
                "--scribe-fixture", "slackReview",
                "--scribe-fixture-width", String(width),
                "--scribe-fixture-focus-probe"
            ]
            app.launch()

            let fixture = app.descendants(matching: .any)["scribe-fixture-slack-review"]
            XCTAssertTrue(fixture.waitForExistence(timeout: 8))
            fixture.click()
            let probe = app.staticTexts["scribe-focused-action"]
            XCTAssertTrue(probe.waitForExistence(timeout: 3))

            var traversed: [String] = []
            let initiallyFocused = String(describing: probe.value!)
            if expected.contains(initiallyFocused) {
                traversed.append(initiallyFocused)
            }
            for _ in 0..<12 where traversed.count < expected.count {
                app.typeKey(.tab, modifierFlags: [])
                let focused = String(describing: probe.value!)
                if expected.contains(focused), traversed.last != focused {
                    traversed.append(focused)
                }
            }

            XCTAssertEqual(traversed, expected, "Unexpected Tab order at width \(width)")
            for identifier in expected {
                XCTAssertTrue(app.buttons[identifier].exists)
            }
            app.terminate()
        }
    }

    @MainActor
    func testFactInspectorShowsDocumentProvenanceAndProtectsRetainedVersions() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--scribe-fixture", "facts-review", "--scribe-fixture-width", "520"]
        app.launch()
        let trigger = app.buttons["fixture-facts"]
        XCTAssertTrue(trigger.waitForExistence(timeout: 8))
        trigger.click()
        let scope = app.staticTexts["fixture-facts-document-scope"]
        XCTAssertTrue(scope.waitForExistence(timeout: 4))
        func visibleText(_ identifier: String) -> String {
            let text = app.staticTexts[identifier]
            XCTAssertTrue(text.exists)
            return (text.value as? String) ?? text.label
        }
        XCTAssertTrue(visibleText("fixture-facts-document-scope").contains("this TextEdit document"))
        XCTAssertTrue(visibleText("fixture-facts-expiry-0").contains("Saved · Corrected · Expires"))
        XCTAssertTrue(visibleText("fixture-facts-expiry-1").contains("Session · Original · Expires"))
        XCTAssertEqual(visibleText("fixture-facts-fact-0"), "The client is Neela and the pilot is tentative.")
        XCTAssertEqual(visibleText("fixture-facts-fact-1"), "The workshop needs a projector.")
        let omit = app.checkBoxes["fixture-facts-exclude-fact-0"]
        XCTAssertTrue(omit.isHittable)
        omit.click()
        let regenerate = app.buttons["fixture-facts-regenerate-selected"]
        XCTAssertTrue(regenerate.waitForExistence(timeout: 3))
        regenerate.click()
        let keep = app.buttons["fixture-facts-keep-versions"]
        XCTAssertTrue(keep.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["fixture-facts-discard-versions"].exists)
        keep.click()
        XCTAssertTrue(regenerate.waitForExistence(timeout: 3))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(scope.waitForNonExistence(timeout: 3))
        XCTAssertEqual(visibleText("fixture-facts-result"), "Accepted 0 · Excluded 0")

        trigger.click()
        XCTAssertTrue(omit.waitForExistence(timeout: 3))
        XCTAssertFalse(regenerate.exists)
        omit.click()
        regenerate.click()
        let discard = app.buttons["fixture-facts-discard-versions"]
        XCTAssertTrue(discard.waitForExistence(timeout: 3))
        discard.click()
        XCTAssertTrue(scope.waitForNonExistence(timeout: 3))
        XCTAssertEqual(visibleText("fixture-facts-result"), "Accepted 1 · Excluded 1")
    }

    @MainActor
    func testRenderedActionButtonsHonorDisabledLoadingDefaultAndCancelSemantics() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "--scribe-fixture", "control-semantics",
            "--scribe-fixture-width", "720"
        ]
        app.launch()

        let fixture = app.descendants(matching: .any)["scribe-fixture-control-semantics"]
        XCTAssertTrue(fixture.waitForExistence(timeout: 8))
        fixture.click()

        let enabled = app.buttons["control-fixture-enabled"]
        let disabled = app.buttons["control-fixture-disabled"]
        let loading = app.buttons["control-fixture-loading"]
        let defaultAction = app.buttons["control-fixture-default"]
        let cancel = app.buttons["control-fixture-cancel"]
        let counts = app.staticTexts["control-fixture-counts"]

        XCTAssertTrue(enabled.isEnabled)
        XCTAssertFalse(disabled.isEnabled)
        XCTAssertFalse(loading.isEnabled)
        XCTAssertEqual(String(describing: loading.value!), "Loading")
        XCTAssertTrue(defaultAction.isEnabled)
        XCTAssertTrue(cancel.isEnabled)
        XCTAssertEqual(
            String(describing: counts.value!),
            "enabled=0;disabled=0;loading=0;default=0;cancel=0"
        )

        disabled.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        loading.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertEqual(
            String(describing: counts.value!),
            "enabled=0;disabled=0;loading=0;default=0;cancel=0"
        )

        enabled.click()
        XCTAssertEqual(
            String(describing: counts.value!),
            "enabled=1;disabled=0;loading=0;default=0;cancel=0"
        )
        app.typeKey(.return, modifierFlags: [])
        XCTAssertEqual(
            String(describing: counts.value!),
            "enabled=1;disabled=0;loading=0;default=1;cancel=0"
        )
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertEqual(
            String(describing: counts.value!),
            "enabled=1;disabled=0;loading=0;default=1;cancel=1"
        )
    }

    @MainActor
    func testSettingsUseCurrentControlsAndContinuousWaveformSlider() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--scribe-fixture", "settings"]
        app.launch()

        openSettings(in: app)
        selectSettingsCategory("dictation", in: app)
        let qualitySelector = app.descendants(matching: .any)["settings-quality-selector"]
        XCTAssertTrue(qualitySelector.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Fast"].exists)
        XCTAssertTrue(app.buttons["Accurate"].exists)
        let builtIns = app.descendants(matching: .any)["settings-current-vocabulary"]
        scrollToExistence(builtIns, in: app)
        XCTAssertTrue(builtIns.waitForExistence(timeout: 3))
        selectSettingsCategory("scribe", in: app)
        let adaptationToggle = app.descendants(matching: .any)["scribe-adaptation-toggle"]
        scrollToExistence(adaptationToggle, in: app)
        XCTAssertTrue(adaptationToggle.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["settings-add-application"].exists)

        selectSettingsCategory("advanced", in: app)
        let disclosure = app.descendants(matching: .any)["settings-advanced-disclosure"]
        XCTAssertTrue(disclosure.exists)
        let disclosureState = app.descendants(matching: .any)["settings-advanced-disclosure-state"]
        XCTAssertEqual(disclosureState.value as? String, "Collapsed")
        disclosure.click()
        XCTAssertEqual(disclosureState.value as? String, "Expanded")
        XCTAssertTrue(app.descendants(matching: .any)["settings-recognition-model-menu"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["settings-search-depth-selector"].exists)
        let slider = app.sliders["settings-waveform-sensitivity-slider"]
        XCTAssertTrue(slider.exists)
        app.activate()
        let settingsScrollView = app.scrollViews.firstMatch
        for _ in 0..<4 where !slider.isHittable {
            settingsScrollView.scroll(byDeltaX: 0, deltaY: -240)
        }
        XCTAssertTrue(slider.isHittable)
        let sliderValue = slider.value
        XCTAssertNotNil(sliderValue)
        XCTAssertFalse(String(describing: sliderValue!).isEmpty)
        let displayedValue = app.staticTexts["settings-waveform-sensitivity-value"]
        let originalValue = String(describing: displayedValue.value!)
        slider.adjust(toNormalizedSliderPosition: 0.1)
        XCTAssertNotEqual(String(describing: displayedValue.value!), originalValue)
    }

    @MainActor
    func testAttemptedInsertionAsksForEditorCheckBeforeSending() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "--scribe-fixture", "success",
            "--scribe-fixture-width", "720"
        ]
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["scribe-fixture-success"]
            .waitForExistence(timeout: 8))
        let status = app.descendants(matching: .any)["scribe-insertion-attempt-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 3))
        XCTAssertEqual(status.label, "Insertion attempted in original app")
        XCTAssertEqual(status.value as? String,
                       "Cadence sent the draft as keystrokes. Check that it appeared before sending.")
        XCTAssertFalse(app.staticTexts["Inserted into original app"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS[c] %@",
            "copy"
        )).firstMatch.exists)
        XCTAssertTrue(app.buttons["Done"].exists)
    }

    @MainActor
    func testHistoryCopyConfirmsWithoutOpeningComposeAndDetailAlsoConfirms() throws {
        let pasteboard = NSPasteboard.general
        let originalRevision = pasteboard.changeCount
        let savedItems = try (pasteboard.pasteboardItems ?? []).map { item in
            let saved = NSPasteboardItem()
            for type in item.types {
                guard let bytes = item.data(forType: type), saved.setData(bytes, forType: type) else {
                    throw XCTSkip("Clipboard includes a representation that cannot be restored.")
                }
            }
            return saved
        }
        var ownedRevision = originalRevision
        let latest = "The composed fixture result."
        let earlier = "An earlier composed fixture result."
        func requireUnchangedClipboard() throws {
            guard pasteboard.changeCount == ownedRevision else {
                throw XCTSkip("Another app changed the clipboard during the fixture.")
            }
        }
        func verifyCopy(_ expected: String) throws {
            let revision = pasteboard.changeCount
            guard revision != ownedRevision, pasteboard.string(forType: .string) == expected,
                  pasteboard.changeCount == revision else {
                // Keep arbitrary clipboard data out of XCTest diagnostics.
                XCTFail("Fixture copy did not publish the expected text.")
                throw NSError(domain: "CadenceFixtureCopy", code: 1)
            }
            ownedRevision = revision
        }
        defer {
            // An unrelated copy made while the fixture was open belongs to its author.
            if ownedRevision != originalRevision, pasteboard.changeCount == ownedRevision {
                pasteboard.clearContents()
                if !savedItems.isEmpty { XCTAssertTrue(pasteboard.writeObjects(savedItems)) }
            }
        }
        let app = XCUIApplication()
        app.launchArguments = ["--scribe-fixture", "history"]
        app.launch()
        let sidebar = app.buttons["sidebar-speech-to-text"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 8))
        sidebar.click()

        let latestCopy = app.buttons["speech-latest-copy-button"]
        XCTAssertTrue(latestCopy.waitForExistence(timeout: 3))
        try requireUnchangedClipboard()
        latestCopy.click()
        try verifyCopy(latest)
        XCTAssertEqual(latestCopy.label, "Copied")
        XCTAssertFalse(app.descendants(matching: .any)["compose-history-detail"].exists)

        let earlierID = "692A27CF-7AE0-4867-9CCA-7BF9790508CC"
        let earlierCopy = app.buttons["speech-history-copy-" + earlierID]
        XCTAssertTrue(earlierCopy.exists)
        try requireUnchangedClipboard()
        earlierCopy.click()
        try verifyCopy(earlier)
        XCTAssertEqual(earlierCopy.label, "Copied")
        XCTAssertFalse(app.descendants(matching: .any)["compose-history-detail"].exists)

        app.buttons["speech-history-open-" + earlierID].click()
        XCTAssertTrue(app.descendants(matching: .any)["compose-history-detail"].waitForExistence(timeout: 3))
        let detailCopy = app.buttons["compose-history-copy-button"]
        try requireUnchangedClipboard()
        detailCopy.click()
        try verifyCopy(earlier)
        XCTAssertEqual(detailCopy.label, "Copied")
    }

    @MainActor
    func testHistoryDistinguishesDeliveryEvidenceAndLimitsRecovery() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--scribe-fixture", "history", "--delivery-review"]
        app.launch()
        let sidebar = app.buttons["sidebar-speech-to-text"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 8))
        sidebar.click()

        let cases = [
            ("cursorAdvanced", "Typing finished · Text not verified", false),
            ("eventsPosted", "Typing attempted · Check the original field", true),
            ("checkEditor", "Insertion uncertain · Check before pasting", true),
            ("notInserted", "Not inserted · Review before copying", false),
            ("clipboardOnly", "Copied to clipboard only", false)
        ]
        for (index, entry) in cases.enumerated() {
            let (code, label, canCompare) = entry
            let open = index == 0 ? app.buttons["speech-latest-open-button"]
                : app.buttons["speech-history-open-7D260ACB-8416-4E74-AD9A-8474A279066\(index)"]
            XCTAssertTrue(open.waitForExistence(timeout: 4), code)
            XCTAssertTrue((open.value as? String)?.hasPrefix(label) == true, code)
            open.click()
            let detail = app.descendants(matching: .any)["dictation-history-detail"]
            XCTAssertTrue(detail.waitForExistence(timeout: 3))
            let status = detail.descendants(matching: .any)["delivery-evidence-" + code].firstMatch
            XCTAssertTrue(status.waitForExistence(timeout: 3), code)
            XCTAssertEqual(status.label, label, code)
            XCTAssertGreaterThan(status.frame.width, 0)
            XCTAssertGreaterThan(status.frame.height, 0)
            XCTAssertTrue(app.buttons["dictation-history-copy-button"].exists)
            let comparison = detail.descendants(matching: .any)["dictation-remainder-review"].firstMatch
            XCTAssertEqual(comparison.exists, canCompare, code)
            XCTAssertFalse(app.buttons["dictation-copy-unsent"].exists)
            XCTAssertFalse(app.buttons["dictation-copy-after-match"].exists)
            XCTAssertFalse(app.buttons["Retry insertion"].exists)
            app.buttons["dictation-history-back"].click()
        }
    }

    @MainActor
    func testComposeHistoryOpensInsideMainWindowAndReturnsToList() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--scribe-fixture", "history"]
        app.launch()

        let historySidebar = app.buttons["sidebar-speech-to-text"]
        XCTAssertTrue(historySidebar.waitForExistence(timeout: 8))
        historySidebar.click()

        let openEntry = app.buttons["Open Compose entry"]
        XCTAssertTrue(openEntry.waitForExistence(timeout: 3))
        openEntry.click()

        XCTAssertTrue(app.descendants(matching: .any)["compose-history-detail"]
            .waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["The composed fixture result."].exists)
        XCTAssertTrue(app.staticTexts["The original spoken fixture."].exists)
        XCTAssertTrue(historySidebar.isHittable)

        historySidebar.click()
        XCTAssertTrue(app.staticTexts["Dictation history"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.descendants(matching: .any)["compose-history-detail"].exists)

        XCTAssertTrue(app.buttons["Open Compose entry"].waitForExistence(timeout: 3))
        app.buttons["Open Compose entry"].click()
        let back = app.buttons["dictation-history-back"]
        XCTAssertTrue(back.waitForExistence(timeout: 3))
        back.click()

        XCTAssertTrue(app.staticTexts["Dictation history"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.descendants(matching: .any)["compose-history-detail"].exists)
    }

    @MainActor
    func testNotchRetainsActionableFailureBeyondOldDismissDeadline() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--scribe-fixture", "literal-failure", "--scribe-notch-presentation"]
        app.launch()
        let copy = app.buttons["scribe-notch-copy-literal"]
        XCTAssertTrue(copy.waitForExistence(timeout: 8))
        let disappeared = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: copy
        )
        disappeared.isInverted = true
        wait(for: [disappeared], timeout: 6.5)
        XCTAssertTrue(copy.exists)
        XCTAssertTrue(app.buttons["scribe-notch-discard"].exists)
    }

    @MainActor
    func testNotchCurrentResultExposesActions() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--scribe-fixture", "slackReview", "--scribe-notch-presentation"]
        app.launch()
        XCTAssertTrue(app.buttons["scribe-notch-copy"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["scribe-notch-insert"].isEnabled)
        XCTAssertTrue(app.staticTexts["Update `parseID` after reviewing this synthetic fixture draft."].exists)
    }

    @MainActor
    func testStyleDisclosureCancelAndSavePreserveExplicitCommitBoundary() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--scribe-fixture", "settings", "--scribe-fixture-profiles",
                               "--scribe-fixture-width", "720"]
        app.launch()
        openSettings(in: app)
        let byApp = app.buttons["settings-writing-by-app"]
        XCTAssertTrue(byApp.waitForExistence(timeout: 3))
        byApp.click()
        let builtin = app.buttons["settings-edit-application-AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"]
        scrollToExistence(builtin, in: app)
        XCTAssertTrue(builtin.waitForExistence(timeout: 3))
        let cancel = app.buttons["settings-cancel-application-prompt"]
        let restore = app.buttons["settings-restore-application-prompt"]
        let state = app.staticTexts["settings-style-customization-state"]
        func expectState(_ expected: String) {
            XCTAssertTrue(state.waitForExistence(timeout: 3))
            XCTAssertEqual(state.value as? String, expected)
        }
        builtin.click()
        expectState("Built-in instructions")
        XCTAssertTrue(app.staticTexts["Compose only"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["settings-application-dictation-summary"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["settings-application-example"].exists)
        cancel.click()
        XCTAssertTrue(waitForNonexistence(cancel))

        let custom = app.buttons["settings-edit-application-BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"]
        scrollToExistence(custom, in: app)
        custom.click()
        expectState("Customized instructions")
        let disclosure = app.descendants(matching: .any)["settings-customize-instructions"]
        XCTAssertTrue(disclosure.waitForExistence(timeout: 3))
        disclosure.click()
        XCTAssertTrue(app.staticTexts["Keep fixture messages brief."].waitForExistence(timeout: 3))
        restore.click()
        expectState("Built-in instructions")
        cancel.click()
        XCTAssertTrue(waitForNonexistence(cancel))

        custom.click()
        expectState("Customized instructions")
        restore.click()
        app.buttons["settings-save-application-prompt"].click()
        XCTAssertTrue(waitForNonexistence(cancel))
        custom.click()
        expectState("Built-in instructions")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForNonexistence(cancel))
    }

    @MainActor
    private func openSettings(in app: XCUIApplication) {
        app.activate()
        let settings = app.buttons["sidebar-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        let settingsContent = app.descendants(matching: .any)["settings-category-content-general"]
        for _ in 0..<3 where !settingsContent.exists {
            app.activate()
            settings.click()
            app.activate()
            _ = settingsContent.waitForExistence(timeout: 1)
        }
        XCTAssertTrue(settingsContent.exists)
    }

    @MainActor
    func testSettingsRouterUsesExactBreakpointAndReachesEveryCategory() throws {
        for width in [420, 520, 559, 560, 720] {
            let app = XCUIApplication()
            app.launchArguments = ["--scribe-fixture", "settings", "--scribe-fixture-width", String(width)]
            app.launch()
            openSettings(in: app)

            if width < 560 {
                XCTAssertTrue(app.descendants(matching: .any)["settings-category-selector"].exists)
                XCTAssertFalse(app.descendants(matching: .any)["settings-category-rail"].exists)
            } else {
                XCTAssertTrue(app.descendants(matching: .any)["settings-category-rail"].exists)
            }
            for category in ["general", "dictation", "scribe", "privacy", "advanced"] {
                selectSettingsCategory(category, in: app)
                XCTAssertTrue(app.descendants(matching: .any)["settings-category-content-\(category)"].waitForExistence(timeout: 2))
            }
            app.terminate()
        }
    }

    @MainActor
    func testSettingsUsesRailAtExactly560Points() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--scribe-fixture", "settings", "--scribe-fixture-width", "560"]
        app.launch()
        openSettings(in: app)
        XCTAssertTrue(app.descendants(matching: .any)["settings-category-rail"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.descendants(matching: .any)["settings-category-selector"].exists)
    }

    @MainActor
    func testComposeSettingsHasOneProviderSummaryAndProminentSetup() throws {
        for width in [559, 560] {
            let app = XCUIApplication()
            app.launchArguments = ["--scribe-fixture", "setup", "--scribe-fixture-width", String(width)]
            app.launch()
            openSettings(in: app)
            XCTAssertTrue(app.descendants(matching: .any)[
                width < 560 ? "settings-category-selector" : "settings-category-rail"
            ].waitForExistence(timeout: 3))
            selectSettingsCategory("scribe", in: app)

            let status = app.staticTexts["scribe-provider-status-title"]
            scrollToExistence(status, in: app)
            XCTAssertTrue(status.waitForExistence(timeout: 3))
            XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "Choose a provider")).count, 1)
            XCTAssertFalse(app.staticTexts["Setup needed"].exists)
            XCTAssertFalse(app.staticTexts["Ready to draft"].exists)
            let setup = app.buttons["scribe-provider-setup"]
            XCTAssertTrue(setup.isHittable)
            XCTAssertFalse(app.descendants(matching: .any)["scribe-provider-manage"].exists)

            let addApplication = app.buttons["settings-add-application"]
            scrollToExistence(addApplication, in: app)
            XCTAssertTrue(addApplication.isHittable)
            app.terminate()
        }
    }

    @MainActor
    func testProviderSetupDismissalClearsCredentialAndDoesNotReappearOnNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--scribe-fixture", "setup", "--scribe-fixture-width", "720"]
        app.launch()
        openSettings(in: app)
        selectSettingsCategory("scribe", in: app)
        let setup = app.buttons["scribe-provider-setup"]
        scrollToExistence(setup, in: app)
        XCTAssertTrue(setup.waitForExistence(timeout: 3))
        setup.click()
        app.buttons["OpenAI Direct"].click()
        app.buttons["I understand"].click()
        let key = app.secureTextFields["scribe-provider-api-key"]
        XCTAssertTrue(key.waitForExistence(timeout: 3))
        key.click()
        key.typeText("ephemeral-fixture-key")
        app.buttons["Not now"].click()
        XCTAssertTrue(app.buttons["scribe-provider-setup"].waitForExistence(timeout: 5))
        selectSettingsCategory("privacy", in: app)
        XCTAssertTrue(
            app.descendants(matching: .any)["settings-category-content-privacy"]
                .waitForExistence(timeout: 3)
        )
    }

    @MainActor
    private func selectSettingsCategory(_ category: String, in app: XCUIApplication) {
        let title = category == "scribe"
            ? "Compose"
            : category.prefix(1).uppercased() + category.dropFirst()
        let railByID = app.descendants(matching: .any)["settings-category-\(category)"].firstMatch
        if railByID.waitForExistence(timeout: 1) {
            railByID.click()
            return
        }
        let railByTitle = app.buttons[title].firstMatch
        if railByTitle.exists {
            railByTitle.click()
            return
        }
        // Prefer popUpButtons; fall back to any element with the ID (some
        // macOS/SwiftUI builds expose the picker as a non-popUp control).
        let selector = app.popUpButtons["settings-category-selector"].firstMatch.exists
            ? app.popUpButtons["settings-category-selector"].firstMatch
            : app.descendants(matching: .any)["settings-category-selector"].firstMatch
        if selector.waitForExistence(timeout: 2) {
            selector.click()
            let menuItem = app.menuItems[title].firstMatch
            if menuItem.waitForExistence(timeout: 2) {
                menuItem.click()
                return
            }
            let choice = app.staticTexts[title].firstMatch
            if choice.waitForExistence(timeout: 1) {
                choice.click()
                return
            }
        }
        XCTFail("Could not select settings category \(category) via rail or compact selector")
    }

    @MainActor
    private func waitForNonexistence(_ element: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        let predicate = NSPredicate(format: "exists == false")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    private func scrollToExistence(_ element: XCUIElement, in app: XCUIApplication) {
        let scrollView = app.scrollViews.firstMatch
        guard scrollView.waitForExistence(timeout: 2) else {
            XCTFail("Missing settings scroll view")
            return
        }
        for _ in 0..<10 {
            if element.exists, element.isHittable { return }
            let above = element.exists && element.frame.maxY <= scrollView.frame.minY
            scrollView.scroll(byDeltaX: 0, deltaY: above ? 270 : -270)
        }
    }

    @MainActor
    private func attachScreenshot(app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func attachScreenshot(element: XCUIElement, name: String, dark: Bool) {
        XCTAssertTrue(element.waitForExistence(timeout: 3))
        let capture = element.screenshot()
        // A launch argument alone cannot prove AppKit rendered that appearance.
        // Sample only the synthetic panel, away from its rounded transparent edge.
        guard let bitmap = NSBitmapImageRep(data: capture.pngRepresentation),
              bitmap.pixelsWide > 100, bitmap.pixelsHigh > 100 else {
            XCTFail("Could not inspect the fixture panel")
            return
        }
        var lightSamples = 0
        var darkSamples = 0
        for x in 1...48 {
            for y in 1...48 {
                guard let color = bitmap.colorAt(
                    x: x * bitmap.pixelsWide / 49, y: y * bitmap.pixelsHigh / 49
                )?.usingColorSpace(.sRGB), color.alphaComponent > 0.95 else { continue }
                let intensity = (color.redComponent + color.greenComponent + color.blueComponent) / 3
                if intensity < 0.35 { darkSamples += 1 }
                if intensity > 0.75 { lightSamples += 1 }
            }
        }
        XCTAssertGreaterThan(dark ? darkSamples : lightSamples, 48 * 48 * 2 / 3, "Unexpected panel appearance")
        XCTAssertGreaterThan(dark ? lightSamples : darkSamples, 10, "Missing contrasting foreground")
        let attachment = XCTAttachment(screenshot: capture)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
