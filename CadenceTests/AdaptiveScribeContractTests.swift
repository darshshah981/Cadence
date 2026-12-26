import Foundation
import Testing
@testable import Cadence

struct AdaptiveScribeContractTests {
    @Test
    func privacyDocumentationContainsCanonicalRecipientAndDeletionTruth() throws {
        let privacy = try String(
            contentsOf: repositoryRoot.appendingPathComponent("docs/privacy.md"),
            encoding: .utf8
        )

        #expect(privacy.contains("Cadence does not send audio, selected text, window titles, nearby text"))
        #expect(privacy.contains("Local removal does not revoke a key at the provider"))
        #expect(privacy.contains("Release one sends no remote Compose telemetry"))
        #expect(privacy.contains("setup-only consent receipt"))
        #expect(privacy.contains("**Search models** uses the key"))
        #expect(privacy.contains("discovery can precede the compatibility check"))
        #expect(!privacy.contains("A network request begins only after you choose"))
        #expect(privacy.contains("normalized Custom guidance"))
        #expect(privacy.contains("### OpenAI Direct") || privacy.contains("api.openai.com"))
        #expect(privacy.contains("### OpenRouter") || privacy.contains("openrouter.ai"))
        #expect(ScribeProviderDisclosure.deepSeek.contains("directly to DeepSeek at api.deepseek.com"))
        #expect(ScribeProviderDisclosure.removal(provider: "DeepSeek").contains("does not revoke the key"))
    }

    @Test
    func releaseCorpusIsVersionedSyntheticBalancedAndComplete() throws {
        let data = try Data(contentsOf: repositoryRoot.appendingPathComponent(
            "CadenceTests/Fixtures/AdaptiveScribe/quality-corpus.json"
        ))
        let manifestData = try Data(contentsOf: repositoryRoot.appendingPathComponent(
            "CadenceTests/Fixtures/AdaptiveScribe/quality-corpus-manifest.json"
        ))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let manifest = try #require(try JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        let cases = try #require(object["cases"] as? [[String: Any]])
        let ids = cases.compactMap { $0["id"] as? String }

        #expect(object["schemaVersion"] as? Int == 2)
        #expect(object["syntheticOnly"] as? Bool == true)
        #expect(manifest["schemaVersion"] as? Int == 2)
        let collectorManifest = try Data(contentsOf: repositoryRoot.appendingPathComponent(
            "CadenceTests/Fixtures/AdaptiveScribe/manifest.json"
        ))
        #expect(collectorManifest == manifestData)
        #expect(object["corpusRevision"] as? String == "3")
        #expect(manifest["corpusRevision"] as? String == object["corpusRevision"] as? String)
        #expect(manifest["releaseScoringRunsPerCase"] as? Int == 3)
        #expect(manifest["criticalInvariantPassRequired"] as? Bool == true)
        #expect(manifest["readyUnchangedThreshold"] as? Double == 0.8)
        #expect(manifest["readyOrLightEditThreshold"] as? Double == 0.95)
        #expect(manifest["syntheticOnly"] as? Bool == true)
        #expect(manifest["dictationOnly"] as? Bool == true)
        #expect(manifest["caseCount"] as? Int == 24)
        #expect(cases.count == 24)
        #expect(Set(ids).count == 24)
        #expect(cases.filter { $0["family"] as? String == "general" }.count == 8)
        #expect(cases.filter { $0["family"] as? String == "messaging" }.count == 8)
        #expect(cases.filter { $0["family"] as? String == "coding" }.count == 8)
        #expect(cases.allSatisfy { $0["selection"] == nil && $0["intent"] == nil })
        #expect(cases.allSatisfy { ($0["spoken"] as? String)?.contains("CANARY") != true })
    }

    @Test
    func releasePromptsSupplyTheFactsTheyAskTheReviewerToProtect() throws {
        let url = repositoryRoot.appendingPathComponent("CadenceTests/Fixtures/AdaptiveScribe/quality-corpus.json")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let cases = try #require(object["cases"] as? [[String: Any]])
        for item in cases {
            let id = try #require(item["id"] as? String)
            let spoken = try #require(item["spoken"] as? String)
            let required = try #require(item["critical"] as? [String])
            try #require(!required.isEmpty)
            let environment: WritingEnvironmentID
            switch item["family"] as? String {
            case "coding": environment = .claudeCode
            case "messaging": environment = .slack
            default: environment = .global
            }
            // These prompts carry no selection or ambient context. An omitted
            // requirement would reward a provider for inventing a fact.
            let transcript = ScribeLiteralNormalizer.normalize(spoken, environmentID: environment)
            #expect(transcript.parseStatus == .clean)
            let source = transcript.text.lowercased()
                .replacingOccurrences(of: "four pm", with: "4 pm")
            for value in required {
                let literal = NSRegularExpression.escapedPattern(for: value.lowercased())
                let pattern = #"(?<![\p{L}\p{N}_])"# + literal + #"(?![\p{L}\p{N}_])"#
                #expect(!value.isEmpty && source.range(of: pattern, options: .regularExpression) != nil,
                        "A required fact has no source in \(id)")
            }
        }
    }

    @Test
    func evidenceCollectorKeepsReleaseOnlyGatesExplicitlyNotRun() throws {
        let collector = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "scripts/collect_adaptive_scribe_evidence.sh"
            ),
            encoding: .utf8
        )
        let snapshot = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "scripts/cadence_evidence_snapshot.py"
            ),
            encoding: .utf8
        )
        let runbook = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "docs/adaptive-scribe-release-evidence.md"
            ),
            encoding: .utf8
        )

        #expect(collector.contains("Refusing evidence collection from a dirty worktree"))
        #expect(collector.contains("hdiutil attach"))
        #expect(collector.contains("CFBundleIdentifier"))
        #expect(collector.contains("from cadence_evidence_snapshot import"))
        #expect(collector.contains("digest = seal("))
        #expect(snapshot.contains("evidenceArtifacts=records"))
        #expect(collector.contains("\"finalDecision\": \"NOT_RUN\""))
        #expect(runbook.contains("a green PR is never substituted"))
        #expect(runbook.contains("Five-Workday Dogfood"))
    }

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}
