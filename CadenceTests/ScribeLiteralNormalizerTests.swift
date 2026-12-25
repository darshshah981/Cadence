import Foundation
import Testing
@testable import Cadence

struct ScribeLiteralNormalizerTests {
    @Test(arguments: [
        ("DASH DASH verbose", "--verbose"), ("DOUBLE DASH verbose", "--verbose"),
        ("src SLASH app", "src/app"), ("a UNDERSCORE b", "a_b"),
        ("a DASH b", "a-b"), ("a COLON b", "a:b"), ("a EQUALS b", "a=b"),
        ("app DOT swift", "app.swift"), ("--verbose", "--verbose"), ("a.swift", "a.swift")
    ])
    func signalSearchPreservesTrailingCodeAfterTextAndEmbeddedNulls(speech: String, expected: String) {
        for prefix in ["", "Résumé 👋 ", "plain words\0 ", String(repeating: "plain words ", count: 120)] {
            let result = ScribeLiteralNormalizer.normalize(prefix + speech, environmentID: .claudeCode)
            #expect(result.text == prefix + expected)
            #expect(result.exactLiterals.map(\.value) == [expected])
        }
    }

    @Test
    func exactNamesMustRemainWholeWhenAnotherLiteralSharesTheirPrefix() throws {
        let name = "parseID"
        let related = "parseID_v2"
        let speech = "Please compare parseID and parseID_v2 without changing either name."
        let literals = [name, related].enumerated().map {
            ScribeExactLiteral(id: $0.offset, value: $0.element, source: .alreadyExact)
        }
        let valid = "Compare \(related) with \(name)."
        #expect(try ScribeRequestPolicy.validateOutput(
            valid, requiredLiterals: literals, spokenRequest: speech
        ) == valid)
        for output in [
            "Compare parseID_v2.", "Compare parseId with parseID_v2.",
            "Compare parseIDé with parseID_v2.", "Compare éparseID with parseID_v2.",
            "Compare parseID\u{0301} with parseID_v2.", "Compare parseID with parseID_v20."
        ] {
            #expect(throws: ScribeProviderError.invalidResult) {
                try ScribeRequestPolicy.validateOutput(output, requiredLiterals: literals, spokenRequest: speech)
            }
        }
    }

    @Test
    func protectedUnicodeLiteralsRequireExactBytesRatherThanVisualEquivalence() throws {
        let decomposed = "src/cafe\u{0301}.swift"
        let composed = "src/café.swift"
        // Swift's normal String equality treats these spellings as equivalent.
        #expect(decomposed == composed)
        #expect(Array(decomposed.utf8) != Array(composed.utf8))
        let literals = [ScribeExactLiteral(id: 1, value: decomposed, source: .alreadyExact)]
        let spoken = "Inspect \(decomposed)."
        let valid = try ScribeRequestPolicy.validateOutput(
            spoken, requiredLiterals: literals, spokenRequest: spoken
        )
        #expect(Array(valid.utf8) == Array(spoken.utf8))
        #expect(throws: ScribeProviderError.invalidResult) {
            try ScribeRequestPolicy.validateOutput(
                "Inspect \(composed).", requiredLiterals: literals, spokenRequest: spoken
            )
        }
    }

    @Test(arguments: [
        ("literal camel case parse capital I capital D end literal", "parseID"),
        ("literal pascal case capital A capital P capital I client dot swift end literal", "APIClient.swift"),
        ("literal flag verbose end literal", "--verbose"),
        ("literal snake case user capital I capital D end literal", "user_id"),
        ("literal lower case src slash auth dot swift end literal", "src/auth.swift")
    ])
    func explicitLiteralGrammarProducesExactValues(spoken: String, expected: String) throws {
        let normalized = ScribeLiteralNormalizer.normalize(
            spoken,
            environmentID: .claudeCode
        )

        #expect(normalized.parseStatus == .clean)
        #expect(normalized.text == expected)
        #expect(normalized.exactLiterals.map(\.value) == [expected])
    }

    @Test
    func malformedLiteralGrammarFailsLocallyWithoutGuessing() {
        for spoken in [
            "literal camel case parse I D",
            "literal end literal",
            "literal literal parse end literal end literal",
            "literal camel case end literal",
            "literal mystery parse end literal",
            "literal lower case dot swift end literal",
            "literal lower case foo dot end literal",
            "literal lower case foo open bracket end literal"
        ] {
            let normalized = ScribeLiteralNormalizer.normalize(
                spoken,
                environmentID: .claudeCode
            )
            #expect(normalized.parseStatus == .needsLocalRepair)
            #expect(normalized.text == spoken)
            #expect(normalized.exactLiterals.isEmpty)
        }
    }

    @Test(arguments: [
        ("literal kebab case feature branch end literal", "feature-branch"),
        ("literal upper case api two end literal", "API2"),
        ("literal lower case foo open parenthesis close parenthesis end literal", "foo()"),
        ("literal verbatim git status --short end literal", "git status --short")
    ])
    func remainingClosedGrammarModesAndPairsAreDeterministic(spoken: String, expected: String) {
        let normalized = ScribeLiteralNormalizer.normalize(spoken, environmentID: .claudeCode)
        #expect(normalized.parseStatus == .clean)
        #expect(normalized.text == expected)
        #expect(normalized.exactLiterals.map(\.value) == [expected])
    }

    @Test
    func automaticPatternsAreConservativeAndCodingOnly() {
        let claude = ScribeLiteralNormalizer.normalize(
            "run dash dash verbose against config dot json",
            environmentID: .claudeCode
        )
        #expect(claude.text == "run --verbose against config.json")
        #expect(claude.exactLiterals.map(\.value) == ["--verbose", "config.json"])

        for environmentID in [WritingEnvironmentID.slack, .global] {
            let nonCoding = ScribeLiteralNormalizer.normalize(
                "run dash dash verbose against config dot json",
                environmentID: environmentID
            )
            #expect(nonCoding.text == "run dash dash verbose against config dot json")
            #expect(nonCoding.exactLiterals.isEmpty)
        }

        let ambiguous = ScribeLiteralNormalizer.normalize(
            "change parse ID in API client",
            environmentID: .claudeCode
        )
        #expect(ambiguous.text == "change parse ID in API client")
        #expect(ambiguous.exactLiterals.isEmpty)

        let path = ScribeLiteralNormalizer.normalize(
            "open src slash auth underscore service dot swift with dash dash verbose",
            environmentID: .claudeCode
        )
        #expect(path.text == "open src/auth_service.swift with --verbose")
        #expect(path.exactLiterals.map(\.value) == ["src/auth_service.swift", "--verbose"])

        let alreadyExact = ScribeLiteralNormalizer.normalize(
            "inspect src/Auth.swift with --verbose",
            environmentID: .claudeCode
        )
        #expect(alreadyExact.text == "inspect src/Auth.swift with --verbose")
        #expect(alreadyExact.exactLiterals.map(\.value) == ["src/Auth.swift", "--verbose"])
    }

    @Test
    func explicitLiteralGrammarWorksInEveryFamilyAndPolicyOnlyEgressesDictation() throws {
        for environmentID in WritingEnvironmentID.allCases {
            let normalized = ScribeLiteralNormalizer.normalize(
                "literal camel case parse capital I capital D end literal",
                environmentID: environmentID
            )
            #expect(normalized.parseStatus == .clean)
            #expect(normalized.exactLiterals.map(\.value) == ["parseID"])
        }
        let environment = WritingEnvironmentResolver.resolve(
            recognizedEnvironmentID: .slack,
            adaptationEnabled: true,
            preferenceLoadResult: .absent,
            catalog: .releaseOne
        )
        let request = ScribeRequest(
            intent: .compose,
            spokenTranscript: "Decline politely",
            resolvedEnvironment: environment,
            exactLiterals: []
        )

        let input = try ScribeRequestPolicy.providerSafeInput(
            for: request,
            destination: .deepSeek
        )

        #expect(input.systemMessage == ScribeRequestPolicy.systemMessage)
        #expect(input.userMessage.contains("Spoken writing request:\nDecline politely"))
        #expect(input.userMessage.contains("Decline politely"))
        #expect(!input.userMessage.contains("<context>"))
        #expect(input.userMessage.contains("Write a message that can be pasted into a conversational team chat."))
        #expect(!input.userMessage.contains("com.tinyspeck"))
        #expect(!input.userMessage.contains("Slack · Neutral"))
    }

    @Test
    func requestPolicyRejectsAllContextBeforeProviderEgress() {
        let request = ScribeRequest(
            intent: .compose,
            spokenTranscript: "Make this concise",
            context: Self.authorizedContext(
                selectedText: "Fixture selection",
                destination: .deepSeek
            )
        )
        #expect(throws: ScribeProviderError.invalidResult) {
            try ScribeRequestPolicy.providerSafeInput(for: request, destination: .deepSeek)
        }
    }

    @Test
    func outputValidationRejectsMutatedRequiredLiteral() throws {
        let literal = ScribeExactLiteral(id: 1, value: "parseID", source: .explicitGrammar)

        #expect(throws: ScribeProviderError.invalidResult) {
            try ScribeRequestPolicy.validateOutput(
                "Update parseId to reject empty strings.",
                requiredLiterals: [literal],
                spokenRequest: "change parseID to reject empty strings"
            )
        }
        #expect(try ScribeRequestPolicy.validateOutput(
            "Update `parseID` to reject empty strings.",
            requiredLiterals: [literal],
            spokenRequest: "change parseID to reject empty strings"
        ) == "Update `parseID` to reject empty strings.")

        #expect(throws: ScribeProviderError.invalidResult) {
            try ScribeRequestPolicy.validateOutput(
                "Remove filler from this draft.",
                requiredLiterals: [literal],
                spokenRequest: "remove filler and keep parseID unchanged"
            )
        }
        #expect(try ScribeRequestPolicy.validateOutput(
            "Rename this identifier.",
            requiredLiterals: [literal],
            spokenRequest: "rename the identifier parseID"
        ) == "Rename this identifier.")
    }


    private static func authorizedContext(
        selectedText: String,
        destination: ScribeEgressDestination
    ) -> ScribeRequestContext {
        let captureID = UUID()
        let target = ScribeTargetIdentity(
            processIdentifier: 42,
            bundleIdentifier: "com.fixture.Editor"
        )
        let verificationToken = "fixture-target"
        return ScribeRequestContext(
            artifact: .explicitSelection(ScribeExplicitSelectionArtifact(
                captureID: captureID,
                target: target,
                verificationToken: verificationToken,
                text: selectedText
            )),
            authorization: ScribeContextAuthorization(
                scope: .selectedText,
                providerKind: destination.providerKind,
                recipientOrigin: destination.recipientOrigin,
                disclosureVersion: destination.disclosureVersion,
                captureID: captureID,
                target: target,
                verificationToken: verificationToken
            )
        )
    }
}
