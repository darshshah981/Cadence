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
    func recoveryAndReviewLeadWithNonDestructiveChoices() {
        let result = ScribeResult(requestID: UUID(), text: "Reviewed draft")
        for hasLiteral in [true, false] {
            for retry in [true, false] {
                for state in [ScribeSessionState.reviewing(result), .insertionRecovery(result),
                              .failed(requestID: result.requestID, error: .offline)] {
                    let actions = ScribeActionPolicy.actions(
                        for: state, hasLiteralTranscript: hasLiteral, canRetryGeneration: retry
                    )
                    #expect(ScribeActionPolicy.isValid(actions))
                    #expect(actions.last?.role == .destructive && actions.last?.keyboardShortcut == CadenceActionKeyboardShortcut.none)
                    #expect(actions.filter(\.isDefault).count == 1)
                    if case .failed = state {
                        #expect(actions.first?.route == (hasLiteral ? .copyUnpolished : .retry))
                    } else {
                        #expect(actions.prefix(2).map(\.route) == [.copyPolished, .insert])
                    }
                }
            }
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
            "Copy polished", "Return to original app and insert polished",
            "Copy unpolished", "Insert unpolished", "Discard draft"
        ])
        #expect(!actions.contains { $0.title.localizedCaseInsensitiveContains("again") })
    }
}
