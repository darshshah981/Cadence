import Foundation
import Testing
@testable import Cadence

struct ScribeActionPolicyTests {
    @Test
    func everyRuntimeStateHasOneSafeHierarchy() {
        let requestID = UUID()
        let result = ScribeResult(requestID: requestID, text: "Draft")
        let states: [ScribeSessionState] = [
            .idle,
            .idle,
            .listening(requestID: requestID),
            .transcribing(requestID: requestID),
            .generating(requestID: requestID),
            .reviewing(result),
            .insertionRecovery(result),
            .inserting(requestID: requestID),
            .succeeded(requestID: requestID),
            .cancelled(requestID: requestID),
            .failed(requestID: requestID, error: .offline)
        ]

        for state in states {
            let actions = ScribeActionPolicy.actions(
                for: state,
                hasLiteralTranscript: true,
                canRetryGeneration: true
            )
            #expect(ScribeActionPolicy.isValid(actions))
        }
    }

    @MainActor
    @Test
    func forgettingSavedFactsRequiresAChoiceBoundToTheReviewedProposal() {
        for selected: String? in [nil, "The draft is tentative."] {
            let proposal = ComposePersistentMemoryForgetReview(
                requestID: UUID(), proposalID: UUID(), factCount: 2, selectedFact: selected
            )
            var approvals: [UUID] = []
            let button = CadenceActionButton(forgetting: proposal, accessibilityIdentifier: "forget") {
                approvals.append($0)
            }
            #expect(button.title == (selected == nil ? "Forget facts" : "Forget fact"))
            #expect(button.role == .destructive)
            #expect(button.keyboardShortcut == .none)
            #expect(approvals.isEmpty)
            button.action()
            #expect(approvals == [proposal.proposalID])
        }
    }

    @Test
    func insertionRecoveryNeverRegeneratesAndKeepsDraftActions() {
        let result = ScribeResult(requestID: UUID(), text: "Draft")
        let actions = ScribeActionPolicy.actions(
            for: .insertionRecovery(result),
            hasLiteralTranscript: true,
            canRetryGeneration: true
        )

        #expect(actions.map(\.title) == [
            "Discard draft", "Copy unpolished", "Insert unpolished", "Copy polished",
            "Return to original app and insert polished"
        ])
        #expect(!actions.contains { $0.title.localizedCaseInsensitiveContains("again") })
    }
}
