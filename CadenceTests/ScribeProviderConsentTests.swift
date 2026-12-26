import Foundation
import Testing
@testable import Cadence

struct ScribeProviderConsentTests {
    @Test
    func currentDisclosureVersionInvalidatesPriorConsentReceiptsFailClosed() async throws {
        #expect(ScribeProviderDisclosure.version(for: .openAIDirect) == 2)
        let authority = ScribeProviderConsentAuthority()
        let stale = ScribeProviderConsentIssuer.issue(
            providerKind: .openAIDirect,
            recipientOrigin: "https://api.openai.com",
            routingPolicy: .directSingleModel,
            retentionPolicy: .requestStorageDisabled,
            dataPolicy: .providerPolicyApplies,
            disclosureRevision: ScribeProviderDisclosure.version(for: .openAIDirect) - 1,
            acceptedAt: Date(timeIntervalSince1970: 10)
        )
        let configuration = try U5Fixtures.configuration(
            kind: .openAIDirect,
            model: "gpt-test",
            receipt: stale
        )

        await authority.bootstrap(from: .init(
            revision: 1,
            configurations: [configuration],
            activeConfigurationID: configuration.id
        ))
        #expect(!(await authority.verify(stale)))
    }

    @Test
    func retentionChangesRequireOnlyAffectedProvidersToReconnect() async throws {
        let cases: [(ScribeProviderKind, String, ScribeProviderRoutingPolicy,
                     ScribeProviderRetentionPolicy, ScribeProviderDataPolicy, Int)] = [
            (.deepSeek, "https://api.deepseek.com", .providerControlledSingleModel,
             .providerControlled, .providerControlled, 3),
            (.openRouter, "https://openrouter.ai", .zeroDataRetentionSingleModel,
             .zeroDataRetentionRequired, .collectionDenied, 3),
            (.openAIDirect, "https://api.openai.com", .directSingleModel,
             .requestStorageDisabled, .providerPolicyApplies, 2),
            (.advanced, "https://custom.example", .providerControlledSingleModel,
             .providerControlled, .providerControlled, 2)
        ]
        for (kind, origin, routing, retention, data, required) in cases {
            let authority = ScribeProviderConsentAuthority()
            let model = kind == .deepSeek ? "deepseek-flash" : "test-model"
            let old = ScribeProviderConsentIssuer.issue(
                providerKind: kind, recipientOrigin: origin, routingPolicy: routing,
                retentionPolicy: retention, dataPolicy: data, disclosureRevision: 2,
                acceptedAt: Date(timeIntervalSince1970: 10)
            )
            let saved = try U5Fixtures.configuration(kind: kind, model: model, receipt: old)
            #expect(ScribeProviderLibraryConfigurationValidator.isValid(saved))
            #expect(saved.requiresProviderReview == (required == 3))
            await authority.bootstrap(from: .init(
                revision: 1, configurations: [saved], activeConfigurationID: saved.id
            ))
            #expect(await authority.verify(old) == (required == 2))

            let replacement = await authority.issueEphemeral(
                providerKind: kind, recipientOrigin: origin, routingPolicy: routing,
                retentionPolicy: retention, dataPolicy: data, acceptedAt: Date(timeIntervalSince1970: 10)
            )
            #expect(replacement.disclosureRevision == required)
            let current = try U5Fixtures.configuration(kind: kind, model: model, receipt: replacement)
            #expect(!current.requiresProviderReview)
            let afterLaunch = ScribeProviderConsentAuthority()
            await afterLaunch.bootstrap(from: .init(
                revision: 2, configurations: [current], activeConfigurationID: current.id
            ))
            #expect(await afterLaunch.verify(replacement))
            #expect(!(await afterLaunch.verify(old)))
        }
        #expect(ScribeEgressDestination.deepSeek.disclosureVersion == 3)
        #expect(ScribeEgressDestination.openRouter.disclosureVersion == 3)
        #expect(ScribeEgressDestination.openAIDirect.disclosureVersion == 2)
        #expect(ScribeEgressDestination.legacyLocal.disclosureVersion == 2)
    }

    @Test
    func opaqueReceiptRequiresAuthorityAndRevocationIsImmediate() async {
        let authority = ScribeProviderConsentAuthority()
        let receipt = await authority.issueEphemeral(
            providerKind: .openRouter,
            recipientOrigin: "https://openrouter.ai",
            routingPolicy: .zeroDataRetentionSingleModel,
            retentionPolicy: .zeroDataRetentionRequired,
            dataPolicy: .collectionDenied,
            acceptedAt: Date(timeIntervalSince1970: 10)
        )
        #expect(await authority.verify(receipt))
        #expect(await authority.commit(receipt))
        #expect(await authority.verify(receipt))
        await authority.revoke(receipt.id)
        #expect(!(await authority.verify(receipt)))
    }

    @Test
    func materialDriftInvalidatesButModelIsOutsideConsent() throws {
        let receipt = ScribeProviderConsentIssuer.issue(
            providerKind: .openAIDirect,
            recipientOrigin: "https://api.openai.com",
            routingPolicy: .directSingleModel,
            retentionPolicy: .requestStorageDisabled,
            dataPolicy: .providerPolicyApplies,
            disclosureRevision: ScribeProviderDisclosure.version(for: .openAIDirect),
            acceptedAt: Date(timeIntervalSince1970: 10)
        )
        let one = try U5Fixtures.configuration(kind: .openAIDirect, model: "gpt-one", receipt: receipt)
        let two = try U5Fixtures.configuration(kind: .openAIDirect, model: "gpt-two", receipt: receipt)
        #expect(receipt.materiallyMatches(one))
        #expect(receipt.materiallyMatches(two))
        #expect(!receipt.materiallyMatches(one.withOrigin("https://wrong.example")))
    }

    @Test @MainActor
    func setupDismissAndProviderSwitchClearSecretAndFenceLateCallbacks() async {
        let authority = ScribeProviderConsentAuthority()
        let session = ScribeProviderSetupSession(consentAuthority: authority)
        session.begin(providerKind: .openAIDirect, credential: "secret") { _, _, fence in
            try? await Task.sleep(for: .milliseconds(50))
            #expect(!(await fence()))
        }
        let revision = session.attemptRevision
        await session.providerSwitched(to: .openRouter)
        #expect(session.credentialBuffer.isEmpty)
        #expect(!session.acceptsCallback(revision: revision))

        session.begin(providerKind: .openRouter, credential: "second") { _, _, _ in }
        let secondRevision = session.attemptRevision
        await session.dismiss()
        #expect(session.credentialBuffer.isEmpty)
        #expect(session.providerKind == nil)
        #expect(session.disclosureAuthorization == nil)
        #expect(!session.acceptsCallback(revision: secondRevision))
    }

    @Test @MainActor
    func setupSearchStateIsEphemeralAlongsideCredentialState() async {
        let session = ScribeProviderSetupSession(consentAuthority: ScribeProviderConsentAuthority())
        _ = session.prepareAttempt(providerKind: .openRouter, credential: "secret")
        session.setModelSearchQuery("claude")
        session.selectModel("anthropic/claude")
        #expect(session.modelSearchQuery == "claude")
        #expect(session.selectedModelID == "anthropic/claude")

        await session.dismiss()
        #expect(session.credentialBuffer.isEmpty)
        #expect(session.modelSearchQuery.isEmpty)
        #expect(session.selectedModelID == nil)
    }
}
