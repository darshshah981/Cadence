import Foundation
import Testing
@testable import Cadence

struct ScribeDraftRefinementPolicyTests {
    @Test
    func reviewWarningsKeepUncertaintyAndExplicitLimitsOnTheRightSubject() {
        typealias Reason = ScribeSpokenCorrections.FactReviewReason
        let scenarios: [(String, String, String, Reason?)] = [
            ("same.event.soft", "The pilot might start Friday.",
             "The pilot may begin Friday.", nil),
            ("same.event.firm", "The pilot might start Friday.",
             "The pilot begins Friday.", .firmerWording),
            ("different.events", "The pilot might start Friday.",
             "The workshop starts Friday.", .unclearSubject),
            ("same.day.two.events", "The pilot might start Friday.",
             "The pilot is tentative for Friday. The workshop starts Friday.", nil),
            ("second.event.soft", "The pilot might start Friday.",
             "The workshop might start Friday. The pilot is confirmed for Friday.", .firmerWording),
            ("both.soft.different", "The pilot might start Friday.",
             "The workshop might start Friday. The pilot may start Monday.", .unclearSubject),
            ("similar.event.label", "The product review might start Friday.",
             "The budget review might start Friday.", .unclearSubject),
            ("same.event.different.names", "The planning workshop might start Friday.",
             "The planning session could begin Friday.", nil),
            ("missing.claim", "The review might start Friday.",
             "The invitation is attached.", .noClearMatch),
            ("different.date", "The review might start Friday.",
             "The review may begin Thursday.", .noClearMatch),
            ("changed.limit", "The pilot might cost at most $400.",
             "The pilot might cost at least $400.", .noClearMatch),
            ("changed.amount", "The pilot might cost at most $400.",
             "The pilot might cost at most $450.", .noClearMatch),
            ("same.cap", "The pilot might cost at most $400.",
             "The pilot could cost at most $400.", nil),
            ("removed.hedge", "The pilot is tentative.",
             "The pilot is no longer tentative.", .firmerWording),
            ("number.and.day", "The pilot might start Friday at 4 PM.",
             "The pilot may start Friday. The workshop may start at 4 PM.", .noClearMatch),
            ("firm.and.tentative.duplicate", "The pilot might start Friday.",
             "The pilot might start Friday. The pilot will start Friday.", .firmerWording),
            ("two.part.omission", "The pilot might start Friday. The review might cost $300.",
             "The pilot may start Friday.", .noClearMatch),
            ("related.generic", "The winter launch might start Friday.",
             "The summer launch is on Friday.", .unclearSubject),
            ("deferred.status", "The workshop is not yet confirmed for Friday.",
             "The workshop remains tentative for Friday.", nil),
            ("unqualified.exact", "The design review starts Friday.",
             "The design review starts Friday.", nil),
            ("firm.limit.changed", "The workshop budget is at most $400.",
             "The workshop budget is at least $400.", .unmatchedLimit),
            ("firm.limit.equivalent", "The review budget is at most $400.",
             "The review budget is up to $400.", nil),
            ("firm.limit.omitted", "The review budget is at least $200.",
             "The review budget is $200.", .unmatchedLimit),
            ("firm.limit.other", "The trial costs at most $200.",
             "The pilot costs at most $200.", .unclearSubject)
        ]
        for (id, fact, draft, expected) in scenarios {
            let actual = ScribeSpokenCorrections.factReviewReasons([fact], draft: draft)
            #expect(actual[0] == expected, "Review cue for \(id)")
        }
        // Reordering the source should move the warning with the fact.
        let facts = ["The product review might start Friday.", "The budget review might start Friday."]
        let draft = "The budget review may start Friday."
        #expect(ScribeSpokenCorrections.factReviewReasons(facts, draft: draft) == [0: .unclearSubject])
        #expect(ScribeSpokenCorrections.factReviewReasons(Array(facts.reversed()), draft: draft) == [1: .unclearSubject])
    }

    @Test
    func sharedWritingPrinciplesReachLocalAndAPIRequests() throws {
        let request = ScribeRequest.directDictation(processedDictation: "Tell Mina the pilot might begin Monday.")
        let inputs = try [
            ScribeRequestPolicy.providerSafeInput(for: request, destination: .deepSeek),
            ScribeRequestPolicy.providerSafeInput(for: request, destination: .legacyLocal),
            ScribeDraftRefinementPolicy.providerSafeInput(for: makeRequest(), destination: .legacyLocal)
        ]
        for input in inputs {
            #expect(input.systemMessage.components(separatedBy: ScribeRequestPolicy.writingPrinciples).count == 2)
            #expect(!input.systemMessage.contains("Mina"))
            #expect(!input.userMessage.contains(ScribeRequestPolicy.writingPrinciples))
        }
    }

    @Test
    func observedLocalDraftsKeepTheirTentativeTerms() throws {
        // Fixed synthetic model outputs captured before the clause check.
        for (speech, output) in [
            ("Tell Priya the hall might be available Sunday, actually Monday. We need the owner’s approval.",
             "Priya, the hall might be available Monday. We need the owner’s approval."),
            ("Tell Omar the repair could cost £180, sorry £210. The inspection fee is £35.",
             "Omar, the repair could cost £210. The inspection fee is £35."),
            ("Tell Mei the transfer is provisionally set for 16:15, actually 17:45. Please do not book travel yet.",
             "Mei, the transfer is provisionally set for 17:45. Please do not book travel yet."),
            ("Tell Caleb the briefing is confirmed for Tuesday. The inspection might move to Thursday, actually Friday.",
             "Caleb, the briefing is confirmed for Tuesday. The inspection might move to Friday."),
            ("Draft a note to Nina. The discount may be 8%, make that 6%. It depends on volume.",
             "Nina,\n\nThe discount may be 6%. It depends on volume."),
            ("Tell Luis the training is tentatively scheduled for Wednesday, actually Saturday. The room is not confirmed.",
             "Luis, the training is tentatively scheduled for Saturday. The room is not confirmed.")
        ] {
            let check = try #require(ScribeSpokenCorrections(speech, protectedValues: []))
            try check.validate(output)
            _ = try check.resolvedSpeech()
        }
    }

    @Test
    func correctedValuesKeepUncertaintyOnTheSameEvent() throws {
        for (speech, good, bad) in [
            ("We might start Monday, actually Friday.", "Friday is possible.", "We will start Friday."),
            ("We might start Monday, actually Friday.", "We may start Friday.", "Friday is no longer tentative."),
            ("The cost could be $40, actually $60.", "The estimate is $60.", "The price is $60."),
            ("Provisionally set for 3 PM, actually 4 PM.", "Tentatively set for 16:00.", "Confirmed for 16:00."),
            ("The call is Tuesday. We might ship Friday, sorry Saturday.",
             "The call is Tuesday. We could ship Saturday.", "The call might be Tuesday. We ship Saturday."),
            ("The discount may be 8%, actually 6%.", "The discount could be 6%.", "The discount is 6%."),
            ("We might ship Monday, actually Friday, but training is Tuesday.",
             "Friday is tentative, but training is Tuesday.", "Friday is confirmed, but training might be Tuesday.")
        ] {
            let check = try #require(ScribeSpokenCorrections(speech, protectedValues: []))
            try check.validate(good)
            #expect(throws: ScribeSpokenCorrections.Mismatch.self) { try check.validate(bad) }
        }
    }

    @Test
    func firstLocalDraftUsesResolvedSpeechWithoutChangingOtherSources() throws {
        for (speech, obsolete, surviving) in [
            ("Tell Kim the rehearsal is Monday, actually Wednesday, sorry Thursday. The show stays Saturday.",
             ["Monday", "Wednesday"], ["Thursday", "Saturday"]),
            ("Tell Max the pilot might start Tuesday, actually Friday. We still need approval.",
             ["Tuesday"], ["might", "Friday", "approval"]),
            ("Write a short note to Ana. The tour is Thursday, actually Saturday at 10 AM. Tickets are £25, sorry £20.",
             ["Thursday", "£25"], ["Ana", "Saturday", "10 AM", "£20"])
        ] {
            let request = ScribeRequest.directDictation(processedDictation: speech)
            let input = try ScribeRequestPolicy.providerSafeInput(for: request, destination: .legacyLocal)
            let delivered = input.preparedDraft ?? input.userMessage
            for term in obsolete { #expect(!delivered.contains(term)) }
            for term in surviving { #expect(delivered.contains(term)) }
            #expect(request.spokenTranscript == speech)
        }
        let speech = "Tell Max the pilot might start Tuesday, actually Friday. We still need approval."
        let request = ScribeRequest.directDictation(processedDictation: speech)
        let cloud = try ScribeRequestPolicy.providerSafeInput(for: request, destination: .openAIDirect)
        #expect(cloud.userMessage.contains("Tuesday"))
        let saved = try ScribeRequestPolicy.providerSafeInput(
            for: request, destination: .legacyLocal, memoryFacts: ["The pilot is tentative."]
        )
        #expect(saved.userMessage.contains(speech))
        #expect(saved.userMessage.contains("The pilot is tentative."))
        let configured = try ScribeRequestPolicy.providerSafeInput(
            for: ScribeRequest(intent: .compose, spokenTranscript: speech, writingDefaults: [.concise]),
            destination: .legacyLocal
        )
        #expect(configured.userMessage.contains("Tuesday"))
        let update = "Draft a short update for the client. Thursday, actually Friday. Don’t promise a launch."
        let short = try ScribeRequestPolicy.providerSafeInput(
            for: .directDictation(processedDictation: update), destination: .legacyLocal
        )
        #expect(short.userMessage.contains("Final day to include: Friday"))
    }

    @Test
    func appointmentChecksAddressTheRecipientAndKeepTheQuestion() throws {
        for (speech, expected) in [
            ("Tell Joel our call is at 14:00, actually 15:30. Ask whether that still works.",
             "Joel, our call is at 15:30. Does that still work for you?"),
            ("Tell Amélie the meeting is at 2 PM, sorry 4:30 PM. Ask if it works.",
             "Amélie, the meeting is at 4:30 PM. Does that work for you?")
        ] {
            for retry in [false, true] {
                let input = try ScribeRequestPolicy.providerSafeInput(
                    for: .directDictation(processedDictation: speech), destination: .legacyLocal,
                    retryCorrection: retry
                )
                #expect(input.preparedDraft == expected)
            }
            try ScribeRequestPolicy.validateDirectDraftRecipient(expected, spokenRequest: speech, protectedValues: [])
        }
        #expect(throws: ScribeProviderError.invalidResult) {
            try ScribeRequestPolicy.validateDirectDraftRecipient("Call Joel at 15:30.",
                spokenRequest: "Tell Joel our call is at 14:00, actually 15:30. Ask whether that still works.",
                protectedValues: [])
        }
        for speech in [
            "Tell Joel our call might be at 15:30. Ask whether that still works.",
            "Tell Joel our call is at 15:30. Ask whether that still works for Maya.",
            "Tell Joel our call is at 25:30. Ask whether that still works."
        ] {
            let input = try ScribeRequestPolicy.providerSafeInput(
                for: .directDictation(processedDictation: speech), destination: .legacyLocal
            )
            #expect(input.preparedDraft == nil)
        }
    }

    @Test
    func askingForAPriceQuoteDoesNotSuppressTheSpendingLimit() throws {
        let speech = "Tell Ravi we can spend at most $700, actually $850 per month. Ask for a quote."
        let check = try #require(ScribeSpokenCorrections(speech, protectedValues: []))
        for retry in [false, true] {
            let input = try ScribeRequestPolicy.providerSafeInput(
                for: .directDictation(processedDictation: speech), destination: .legacyLocal, retryCorrection: retry
            )
            #expect(input.preparedDraft == "Ravi, we can spend at most $850 per month. Could you send a quote?")
        }
        try check.validate("Ravi, can you quote up to $850/month?")
        #expect(throws: ScribeSpokenCorrections.Mismatch.self) {
            try check.validate("Ravi, please quote at least $850/month.")
        }
        #expect(ScribeSpokenCorrections("Quote the words Tuesday, actually Friday.", protectedValues: []) == nil)
    }

    @Test
    func inlineRepairsKeepTheFinalValueAndUnrelatedFacts() throws {
        for (speech, good, bad) in [
            ("The launch was Tuesday, actually Thursday, but rehearsal remains Monday.",
             "The launch was Thursday. Rehearsal remains Monday.", "The launch was Thursday."),
            ("It might be Tuesday, sorry, Wednesday, I mean Friday.",
             "Friday is possible.", "It might be Wednesday."),
            ("The call is at 2 PM. Actually, at 3:30 PM.",
             "The call is at 3:30 p.m.", "The call is at 3:30 AM."),
            ("Pay £1,000, make that £1,250.50. Deposit £200.",
             "Pay £1250.50 with a £200 deposit.", "Pay £200 with a £1,250.50 deposit."),
            ("The fee is 3%, correction: 3.5%.", "The fee is 3.5%.", "The fee is 13.5%."),
            ("The cap is $50, actually $55.", "The cap is $55.", "The cap is $55.95."),
            ("The filing is Monday, actually Friday.", "File Friday.", "File Friday or Monday.")
        ] {
            let corrections = try #require(ScribeSpokenCorrections(speech, protectedValues: []))
            try corrections.validate(good)
            #expect(throws: ScribeSpokenCorrections.Mismatch.self) { try corrections.validate(bad) }
        }
    }

    @Test
    func correctedClockTimesKeepMinutesAndDayPeriod() throws {
        for (speech, good, bad) in [
            ("Meet at 14:00, actually 15:30.", "Meet at 3:30 p.m.", "Meet at 3:30 AM."),
            ("Start at 23:55, make that 00:05.", "Start at 12:05 AM.", "Start at 12:05 PM."),
            ("At 7 PM, sorry 08:15.", "At 8:15 am.", "At 8:15 pm."),
            ("At 9 AM, actually 5:45 PM.", "At 17:45.", "At 17:54."),
            ("Call at 09:00, actually 11:30.", "Call at 11:30.", "Call at 23:30."),
            ("Call at 09:00, actually 11:30.", "Call at 11:30.", "Call at 11:30 AM."),
            ("Send the score at 2 PM, actually 3 PM.", "Score at 15:00.", "Score at 03:00."),
            ("Tuesday, actually Friday at 18:20.", "Friday at 6:20 PM.", "Friday at 6:20 AM.")
        ] {
            let check = try #require(ScribeSpokenCorrections(speech, protectedValues: []))
            try check.validate(good)
            #expect(throws: ScribeSpokenCorrections.Mismatch.self) { try check.validate(bad) }
        }
    }

    @Test
    func clockRepairsRejectMalformedOrEmbeddedTimes() throws {
        for speech in [
            "Meet at 24:10, actually 25:10.", "Meet at 16:66, actually 17:70.",
            "Meet at 15:12 PM, actually 16:10 PM.", "At 01:15:30, actually 02:16:45.",
            "Use /logs/14:00, actually 15:00.", "The ratio is 14:30, actually 15:30.",
            "The timestamp is 14:30, actually 15:30.", "Meet at 3:30, actually 4:30."
        ] {
            #expect(ScribeSpokenCorrections(speech, protectedValues: []) == nil)
        }
        let check = try #require(ScribeSpokenCorrections("At 4 PM, actually 5 PM.", protectedValues: []))
        for bad in ["At 15:05 PM.", "At 17:00 AM.", "At 17:00:23.", "At 05:00."] {
            #expect(throws: ScribeSpokenCorrections.Mismatch.self) { try check.validate(bad) }
        }
    }

    @Test
    func correctionRetryChangesOnlyTheRepairedSpans() throws {
        for (speech, expected) in [
            ("📆 Tell Zoe\u{301} Friday is unchanged. Monday, actually Tuesday, sorry Friday.\nKeep Monday on file.",
             "📆 Tell Zoe\u{301} Friday is unchanged. Friday.\nKeep Monday on file."),
            ("Meet at 2 PM, actually at 3:30 PM. The cap is at most $5, make that $8 per seat. Don’t promise a launch.",
             "Meet at 3:30 PM. The cap is at most $8 per seat. Don’t promise a launch."),
            ("At most 2%, actually over 3%, sorry 4%. Deposit $2.",
             "over 4%. Deposit $2.")
        ] {
            let corrections = try #require(ScribeSpokenCorrections(speech, protectedValues: []))
            let resolved = try corrections.resolvedSpeech()
            #expect(resolved.utf8.elementsEqual(expected.utf8))
        }
    }

    @Test
    func correctedFiguresKeepTheirOwnLimits() throws {
        for (speech, good, bad) in [
            ("Not over $100, actually $150.", "At most $150.", "Over $150."),
            ("No lower than 4%, actually 5%.", "At least 5%.", "Lower than 5%."),
            ("At most $500, actually $650.", "Up to $650.", "At least $650."),
            ("At least £500, actually £550.", "No less than £550.", "£550."),
            ("Under €90, sorry €80.", "Less than €80.", "At most €80."),
            ("Over 2%, actually 3%.", ">3%.", "≥3%."),
            ("No more than 5%, actually 6%.", "≤6%.", "6%."),
            ("About $8, actually $9.", "Approximately $9.", "$9."),
            ("$5, actually at least $7.", ">= $7.", "Up to $7."),
            ("At most $1M, actually over $2M, sorry $3M.", "More than $3 million.", "At most $3M."),
            ("Monday, actually Friday. At least $5 and under $10.", "Friday. ≥$5 and <$10.", "Friday. <$5 and ≥$10."),
            ("$100, sorry $150.", "$150.", "Under $150."),
            ("No more than $5 per seat, actually $8 per seat.", "At most $8/seat.", "More than $8/seat.")
        ] {
            let check = try #require(ScribeSpokenCorrections(speech, protectedValues: []))
            try check.validate(good)
            #expect(throws: ScribeSpokenCorrections.Mismatch.self) { try check.validate(bad) }
        }
    }

    @Test
    func correctedPricesProtectMagnitudeAndRate() throws {
        for (speech, good, bad) in [
            ("Budget $1 million, actually $2 million.", "$2,000,000.", "$2."),
            ("Tuesday, actually Friday. Cap $2 million.", "Friday. Cap $2M.", "Friday. Cap $2."),
            ("Budget £900K, actually £1.25M.", "£1,250,000.", "£1.25 billion."),
            ("€2.40 per seat, sorry, €2.45 per seat.", "€2.45/seat.", "€2.45 per user."),
            ("At $12 per seat per month, actually $15 per seat per month.",
             "$15/month/seat.", "$15 per seat per year."),
            ("At $12 per seat, actually $15 per seat per year.", "$15/seat annually.", "$15/year."),
            ("$1.2bn, actually $1.25bn.", "$1,250 million.", "$1,250 thousand."),
            ("$1, actually $0.00 monthly.", "$0/month.", "$0.01/month."),
            ("At $5, actually $7 per month.", "$7/month.", "$7 per year."),
            ("¥500 per day, actually ¥600 per day.", "¥600 a day.", "¥600."),
            ("$8 an hour, make that $12 an hour.", "$12/hour.", "$12 a week."),
            ("$1.0000000000000000001 billion, actually $1.0000000000000000002 billion.",
             "$1000000000.0000000002.", "$1000000000.0000000001."),
            ("$9, actually $10.", "$10.00.", "$10 million."),
            ("$9, actually $10.", "$10.00.", "$10 per month.")
        ] {
            let check = try #require(ScribeSpokenCorrections(speech, protectedValues: []))
            try check.validate(good)
            #expect(throws: ScribeSpokenCorrections.Mismatch.self) { try check.validate(bad) }
        }
    }

    @Test
    func inlineRepairPreservesOtherSpokenTerms() throws {
        let speech = "Workshop Tuesday, actually Friday at 3 PM. Fee £80, deposit $25 and tax 5%."
        let guardrail = try #require(ScribeSpokenCorrections(speech, protectedValues: []))
        try guardrail.validate("Friday at 3:00 p.m. Fee £80, deposit $25 and tax 5%.")
        try guardrail.validate("Tax 5%. Friday at 3 PM. Fee £80, deposit $25.")
        for bad in [
            "Friday at 3 PM. Fee £80, deposit $25.",
            "Friday at 4 PM. Fee £80, deposit $25 and tax 5%.",
            "Friday at 3 PM. Fee $25, deposit £80 and tax 5%.",
            "Friday at 3 PM. Fee £80, deposit $25 and tax 15%.",
            "Friday at 3 PM. Fee £80, deposit $25 or €25 and tax 5%."
        ] {
            #expect(throws: ScribeSpokenCorrections.Mismatch.self) { try guardrail.validate(bad) }
        }
    }

    @Test
    func priceCorrectionKeepsTheUnchangedAppointmentAndDeposit() throws {
        let speech = "Thursday at 10 AM, fee $95, actually $90. Deposit €20."
        let guardrail = try #require(ScribeSpokenCorrections(speech, protectedValues: []))
        try guardrail.validate("Thursday at 10 a.m. Fee $90, deposit €20.")
        for bad in [
            "Friday at 10 AM. Fee $90, deposit €20.",
            "Thursday at 10 PM. Fee $90, deposit €20.",
            "Thursday at 10 AM. Fee $90, deposit €200.",
            "Thursday at 10 AM. Fee $90, deposit €20 and €20."
        ] {
            #expect(throws: ScribeSpokenCorrections.Mismatch.self) { try guardrail.validate(bad) }
        }
    }

    @Test
    func inlineRepairDoesNotClaimLiteralOrAmbiguousSpeech() {
        for speech in [
            "Use the exact words Thursday, actually Friday.", "Write “Monday, actually Tuesday.”",
            "Say 'Tuesday, actually Wednesday' verbatim.", "Tuesday or Wednesday, actually both.",
            "We met Wednesday. I actually liked Friday.", "Monday, sorry I missed Friday.",
            "The price is $25, actually £30.", "I'm sorry, Friday is fully booked.",
            "Please compare Monday, actually Tuesday, with Friday.", "At 3 PM, actually Friday.",
            "The file is /Monday, actually Friday.", "The label is \u{60}Wednesday, actually Thursday\u{60}."
        ] {
            #expect(ScribeSpokenCorrections(speech, protectedValues: []) == nil)
        }
        #expect(ScribeSpokenCorrections("Wednesday, actually Friday.", protectedValues: ["Wednesday"]) == nil)
    }

    @Test
    func exactValueCorrectionsPreserveAllOtherBytes() throws {
        for (instruction, base, expected) in [
            ("Change thursday to friday.", "Neela, maybe Thursday. Don’t promise a launch.", "Neela, maybe Friday. Don’t promise a launch."),
            ("Replace €1,250.50 with €1,249.99!", "Cafe\u{301} ☕️\nCap: €1,250.50 per month.", "Cafe\u{301} ☕️\nCap: €1,249.99 per month."),
            ("Please switch 5% to 8%, and show me what changed.", "At most 5%, never 15%.", "At most 8%, never 15%."),
            ("Change 12 to 15", "We need 12 seats for $12.50.", "We need 15 seats for $12.50.")
        ] {
            let edit = try #require(ScribeValueCorrection.parse(instruction))
            let output = try #require(edit.applying(to: base, protectedValues: []))
            #expect(output.utf8.elementsEqual(expected.utf8))
        }
    }

    @Test
    func exactCorrectionsDeclineAmbiguousOrProtectedValues() throws {
        let edit = try #require(ScribeValueCorrection.parse("Change 12 to 15."))
        for draft in [
            "12 kits and 12 spares.", "Order 120.", "Pay $12.", "Pay € 12.", "At 12:30.",
            "Use 12.50.", "At 12,000.", "Share 12 %.", "Change -12.", "Build v12.",
            "Open /tmp/12/log.", "Say “order 12 now”.", "Write 'order 12 now'.",
            "Print \"order 12 now\".", "Run \u{60}echo 12 now\u{60}.", "Send 12–16 kits.", "No match."
        ] {
            #expect(edit.applying(to: draft, protectedValues: []) == nil, "Unexpected edit in \(draft)")
        }
        #expect(edit.applying(to: "Order 12 now.", protectedValues: ["Order 12 now"]) == nil)
        for instruction in ["Change $12 to €15.", "Replace 12% with 15.", "Change 12 to Friday.", "Switch 12 for 14."] {
            #expect(ScribeValueCorrection.parse(instruction) == .ambiguous)
        }
        for instruction in ["Write the words change 12 to 15.", "Change 12 to 15 and make it warmer.", "Do not change 12 to 15."] {
            #expect(ScribeValueCorrection.parse(instruction) == nil)
        }
    }

    @Test
    func shorterGreetingKeepsCurrentDecisionAndRestoresOnlyRequestedFigures() {
        let operation = ScribeFigureRestoration.previous(shorterOpening: true)
        let previous = "Hi Jo. The cap is $500."
        let current = "Hello Jo, the pilot was cancelled. The cap is $900."
        #expect(operation.merge(previous: previous, current: current) ==
                "Hi Jo, the pilot was cancelled. The cap is $500.")
    }

    @Test
    func previousFiguresMatchUniqueSentencesAcrossReordering() throws {
        let operation = try #require(ScribeFigureRestoration.parse("Restore the figures from the previous draft."))
        let previous = "Seats: 12. Price: €1,020.75. Delivery in 5 days."
        let current = "New terms. Price: €990.00. Delivery in 3 days.\nSeats: 9."
        #expect(operation.merge(previous: previous, current: current) ==
                "New terms. Price: €1,020.75. Delivery in 5 days.\nSeats: 12.")
        let shorter = ScribeFigureRestoration.previous(shorterOpening: true)
        #expect(shorter.merge(previous: "Hi Jo. Fees are $20.", current: "Hello Jo, here is the update. Fees are $15. Thanks.") ==
                "Hi Jo, here is the update. Fees are $20. Thanks.")
        #expect(operation.merge(previous: "利益は５０円。", current: "利益は７０円。") == nil)
    }

    @Test
    func ambiguousFigureRequestsAndMismatchedScopesRefuseWithoutGuessing() {
        let operation = ScribeFigureRestoration.previous(shorterOpening: false)
        for (before, after) in [
            ("The price is $10.", "The price is €20."),
            ("Allow at least 10 days.", "Allow at most 8 days."),
            ("Hi Ana. Seats: 12.", "Hi Bo. Seats: 9."),
            ("Seats: 12. Seats: 18.", "Seats: 1. Seats: 2."),
            ("Seats: 12. Fee: 8.", "Seats: 1. Seats: 2."),
            ("Seats: 12.", "Seats: 1. Fee: 2."),
            ("Seats: 12. Fee: 8.", "Seats: 1."),
            ("Visit https://example.test/12.", "Visit https://example.test/18."),
            ("Use build_v2.", "Use build_v3."),
            ("The cap is −8%.", "The cap is 4%."),
            ("No figures here.", "None here either."),
            ("Use “12” for review.", "Use “10” for review.")
        ] {
            #expect(operation.merge(previous: before, current: after) == nil)
        }
        #expect(ScribeFigureRestoration.parse("Restore numbers from version two.") == .numbered(2, shorterOpening: false))
        #expect(ScribeFigureRestoration.parse("Restore numbers from the other version.") == .ambiguous)
        #expect(ScribeFigureRestoration.parse("Tell Sam to restore numbers from the previous draft.") == nil)
        #expect(ScribeFigureRestoration.parse("Keep the numbers from the last version and double them.") == .ambiguous)
    }

    @Test
    func aStyleEditRemembersAnOriginalCodingTaskAfterTheWrapperIsRemoved() {
        let request = makeRequest(instruction: "Shorter.", draft: "Please inspect the cache and explain the issue.")
        #expect(throws: ScribeProviderError.invalidResult) {
            try ScribeDraftRefinementPolicy.validateOutput("I fixed the cache.", for: request, reviewingCodingTask: true)
        }
    }

    @Test
    func aCorrectionCannotTurnARequiredApprovalIntoACompletedOne() throws {
        let check = try #require(ScribeSpokenCorrections(
            "Tell Max the pilot might start Tuesday, actually Friday. We still need approval.", protectedValues: []
        ))
        try check.validate("Max, the pilot might start Friday if it is approved.")
        for change in ["The pilot might start Friday.", "The pilot might start Friday. We need no approval.",
                       "The pilot might start Friday. Approval is pending. It is already approved."] {
            #expect(throws: ScribeSpokenCorrections.Mismatch.self) { try check.validate(change) }
        }
    }

    @Test
    func styleRevisionCannotEraseTheBoundSubjectOrRestoreAnExcludedEvent() throws {
        let binding = try #require(ScribeRequestPolicy.tentativeUpdateBinding(
            "Draft a short update for the client. Thursday, actually Friday. Don’t promise a launch.",
            facts: ["The client is Nila and the pilot is tentative."]
        ))
        let original = "Hi Nila, the pilot is tentatively planned for Friday."
        let request = makeRequest(instruction: "Shorter.", draft: original)
        let shorter = "Nila, the pilot is tentative for Friday."
        #expect(try ScribeDraftRefinementPolicy.validateOutput(
            shorter, for: request, tentativeUpdate: binding
        ) == shorter)
        for change in ["Nila, Friday is tentative.", "Nina, the pilot is tentative for Friday.",
                       "Nila, the pilot launch is tentative for Friday."] {
            #expect(throws: ScribeDraftRefinementError.factsChanged) {
                try ScribeDraftRefinementPolicy.validateOutput(change, for: request, tentativeUpdate: binding)
            }
        }
    }

    @Test
    func shorteningRetainsOwnerAndEventForEveryQuantifiedStatement() throws {
        let quote = "Lin, North approved $320 per seat. South is considering $490 per month and has not approved it."
        let schedule = "Remy, the preview is tentative for May 8 at 9 AM PDT. The audit is confirmed for May 9 at 2 PM EDT."
        for (base, wrong) in [
            (quote, "Lin, South approved $320 per seat. North is considering $490 per month and has not approved it."),
            (quote, "Lin, North approved $320 per seat. West is considering $490 per month and has not approved it."),
            (quote, "Kai, North approved $320 per seat. South is considering $490 per month and has not approved it."),
            (quote, "North approved $320 per seat. South is considering $490 per month and has not approved it."),
            (schedule, "Remy, the audit is tentative for May 8 at 9 AM PDT. The preview is confirmed for May 9 at 2 PM EDT."),
            (schedule, "Remy, the preview is tentative for May 8 at 9 AM PDT. The preview is confirmed for May 9 at 2 PM EDT.")
        ] {
            let request = makeRequest(instruction: "Make it shorter.", draft: base)
            #expect(throws: ScribeDraftRefinementError.factsChanged) {
                try ScribeDraftRefinementPolicy.validateOutput(wrong, for: request)
            }
        }
        let formal = "Dear Remy, the preview is tentatively scheduled for May 8 at 9 AM PDT. The audit is confirmed for May 9 at 2 PM EDT."
        let request = makeRequest(instruction: "Make it more formal.", draft: schedule)
        #expect(try ScribeDraftRefinementPolicy.validateOutput(formal, for: request) == formal)
        let explicit = makeRequest(instruction: "Change Lin to Kai.", draft: quote)
        let renamed = quote.replacingOccurrences(of: "Lin,", with: "Kai,")
        #expect(try ScribeDraftRefinementPolicy.validateOutput(renamed, for: explicit) == renamed)
    }

    @Test
    func revisionsKeepTheRecipientAndTheOwnerOfUnnumberedOrJoinedEvents() throws {
        let schedule = "Hi Avery, the preview is tentative for Monday. The audit is confirmed for Friday."
        let handoff = "Mira will send the brief on Monday, but Noah might send the invoice on Friday."
        let budget = "The pilot costs $300 per month; the audit costs $500 per seat."
        let mixed = "Léa, North approved $320 per seat. South is still pending."
        let decisions = "The workshop is confirmed. The interview is tentative."
        let addressee = "Hello Ana María, thank you for reviewing the notes."
        for (base, changed) in [
            (schedule, "Hi Avery, the audit is tentative for Monday. The preview is confirmed for Friday."),
            (schedule, "Hi Riley, the preview is tentative for Monday. The audit is confirmed for Friday."),
            (schedule, "Hi Avery, the preview is tentative for Monday. The preview is confirmed for Friday."),
            (handoff, "Noah will send the brief on Monday, but Mira might send the invoice on Friday."),
            (budget, "The audit costs $300 per month; the pilot costs $500 per seat."),
            (mixed, "Léa, South approved $320 per seat. North is still pending."),
            (decisions, "The interview is confirmed. The workshop is tentative."),
            (addressee, "Dear Ana Marie, thank you for reviewing the notes.")
        ] {
            let request = makeRequest(instruction: "Make it more formal.", draft: base)
            #expect(throws: ScribeDraftRefinementError.factsChanged) {
                try ScribeDraftRefinementPolicy.validateOutput(changed, for: request)
            }
        }
        for (base, revised, instruction) in [
            (schedule, "Dear Avery, the preview is tentatively scheduled for Monday. The audit is confirmed for Friday.", "Make it formal."),
            (handoff, "Mira will send the brief Monday. Noah might send the invoice Friday.", "Shorter."),
            (budget, "Pilot costs $300 per month. Audit costs $500 per seat.", "Shorter."),
            (addressee, "Ana María, thanks for reviewing the notes.", "Make it warmer."),
            (mixed, mixed.replacingOccurrences(of: "Léa,", with: "Sam,"), "Change Léa to Sam.")
        ] {
            let request = makeRequest(instruction: instruction, draft: base)
            #expect(try ScribeDraftRefinementPolicy.validateOutput(revised, for: request) == revised)
        }
    }

    @Test
    func oneRecipientOrOneCommitmentStillBelongsToTheOriginalPerson() throws {
        for (before, changed) in [
            ("Maya, the invoice total is $320.", "Lena, the invoice total is $320."),
            ("Noah, the summary is ready.", "The summary is ready."),
            ("Maya will send the draft Friday.", "Lena will send the draft Friday."),
            ("Maya approved $320.", "Lena approved $320."),
            ("Hana declined the request.", "Ari rejected the request."),
            ("The review is Friday.", "Hi Ella, the review is Friday."),
            ("Maya will send the draft Friday.", "The draft will go out Friday."),
            ("Hi Maya, we will send the draft Friday.", "Hi Maya, you will send the draft Friday."),
            ("We will send the report after review.", "The report will follow approval."),
            ("We will share the report after approval.", "We will share the report before approval.")
        ] {
            let request = makeRequest(instruction: "Shorter.", draft: before)
            #expect(throws: ScribeDraftRefinementError.factsChanged) {
                try ScribeDraftRefinementPolicy.validateOutput(changed, for: request)
            }
        }
        for (before, edited) in [
            ("Thanks, the review is on Friday.", "Thank you! The review is on Friday."),
            ("Noah, the summary is ready.", "Hi Noah, the summary is ready."),
            ("We will share the report after review.", "The report will follow review."),
            ("Maya will send the draft on Friday.", "Maya will send the draft Friday."),
            ("Hana declined the request.", "Hana rejected the request.")
        ] {
            let request = makeRequest(instruction: "Make it clearer.", draft: before)
            #expect(try ScribeDraftRefinementPolicy.validateOutput(edited, for: request) == edited)
        }
    }

    @Test
    func aShortDeliveryNoticeCanPromoteTheDeliverableWithoutChangingTheTerms() throws {
        let base = "Dana, the audit starts Friday. We will share the report after review."
        let request = makeRequest(instruction: "Make it shorter.", draft: base)
        let short = "Dana, the audit starts Friday. The report will follow review."
        #expect(try ScribeDraftRefinementPolicy.validateOutput(short, for: request) == short)
        for changed in [
            "Dana, the audit starts Friday. The report will follow approval.",
            "Dana, the audit starts Friday. Findings will follow review.",
            "Dana, the audit starts Friday. Sam will share the report after review.",
            "Dana, the audit starts Friday. The report might follow review.",
            "Dana, the audit starts Friday. The report will precede review."
        ] {
            #expect(throws: ScribeDraftRefinementError.factsChanged) {
                try ScribeDraftRefinementPolicy.validateOutput(changed, for: request)
            }
        }
        let named = makeRequest(
            instruction: "Make it shorter.", draft: "Dana, the audit starts Friday. Kim will share the report after review."
        )
        #expect(throws: ScribeDraftRefinementError.factsChanged) {
            try ScribeDraftRefinementPolicy.validateOutput(short, for: named)
        }
    }

    @Test
    func unchangedShorteningCanContractUnprotectedNegationsWithoutInventingFacts() throws {
        let base = "Lin, North approved $320 per seat. South is considering $490 per month and has not approved it."
        let request = makeRequest(instruction: "Make it shorter.", draft: base)
        let shorter = ScribeDraftRefinementPolicy.reviseUnchangedOutput(base, for: request)
        #expect(shorter == base.replacingOccurrences(of: "has not", with: "hasn't"))
        #expect(try ScribeDraftRefinementPolicy.validateOutput(shorter, for: request) == shorter)
        for item in [makeRequest(instruction: "Please keep the exact words.", draft: base),
                     makeRequest(instruction: "Shorter.", draft: base, protected: ["has not approved"]),
                     makeRequest(instruction: "Shorter.", draft: "They said “We have not approved it.”"),
                     makeRequest(instruction: "Shorter.", draft: "The field is named \u{60}has not\u{60}.")] {
            #expect(ScribeDraftRefinementPolicy.reviseUnchangedOutput(item.baseDraft, for: item) == item.baseDraft)
        }
    }

    @Test
    func styleEditsCannotChangeQuantitiesOrReverseCommitments() throws {
        let changes = [
            ("The cap is $1,250.50 per month.", "Cap is $12,500.50 per month."),
            ("The cap is $1,250.50 per month.", "Cap is $1,250.50 per year."),
            ("The plan costs $15 per seat per year.", "The plan costs $15 per seat per month."),
            ("The pilot starts June 18.", "The pilot starts July 18."),
            ("The report is due 18 September.", "The report is due 18 November."),
            ("We need the owner’s approval.", "We received the owner’s approval."),
            ("We need Mira’s approval.", "We need Jae’s approval."),
            ("We can ship on Friday.", "We’ll ship on Friday."),
            ("Allow at most 12 hours.", "Allow at least 12 hours."),
            ("Expect −2.5% this quarter.", "Expect 2.5% this quarter."),
            ("We need 8 GB.", "We need 8 MB."),
            ("Meet at 3:30 pm.", "Meet at 3:30 am."),
            ("We need 5 pilots and 8 reviewers.", "We need 8 pilots and 5 reviewers."),
            ("Each group gets 12, then 12 more.", "Each group gets 12."),
            ("Review Monday and deliver Friday.", "Review Friday and deliver Monday."),
            ("The review is pending.", "Review in 2 days."),
            ("We cannot commit to Friday.", "We commit to Friday."),
            ("We might ship Friday.", "We will ship Friday."),
            ("We haven't approved the pilot.", "We approved the pilot."),
            ("Do not sign yet.", "Sign now."),
            ("The pilot is not yet confirmed.", "The pilot is confirmed."),
            ("The pilot is tentative.", "The pilot is no longer tentative.")
        ]
        for instruction in ["Shorter.", "Make this warmer.", "Please make it more concise.",
                            "Shorten it and keep the exact numbers."] {
            for (base, edited) in changes {
                let request = makeRequest(instruction: instruction, draft: base)
                #expect(throws: ScribeDraftRefinementError.factsChanged) {
                    try ScribeDraftRefinementPolicy.validateOutput(edited, for: request)
                }
            }
        }
    }

    @Test
    func safePresentationChangesAndExplicitCorrectionsRemainPossible() throws {
        for (base, edited, instruction) in [
            ("We cannot promise 12 seats.", "We can’t promise 12 seats.", "Make it shorter."),
            ("The charge is $1,250.50 per month.", "Charge is $1,250.50 per month.", "Shorter."),
            ("We may ship on Friday.", "We might ship Friday.", "Make it shorter."),
            ("We will meet on June 18.", "We’ll meet June 18.", "Make it shorter."),
            ("We still need approval.", "Approval is pending.", "Make it shorter."),
            ("We need the owner’s approval.", "We need approval from the owner.", "Make it clearer."),
            ("The limit is 8 GB.", "Limit is 8GB.", "Shorter."),
            ("Please send 8 kits.", "Please send 12 kits.", "Change 8 to 12."),
            ("We cannot accept.", "We can accept.", "Say we can accept now."),
            ("We need 8 kits.", "We need 12 kits.", "Make it shorter and change 8 to 12.")
        ] {
            let request = makeRequest(instruction: instruction, draft: base)
            #expect(try ScribeDraftRefinementPolicy.validateOutput(edited, for: request) == edited)
        }
    }

    @Test
    func shorteningCannotDropDeadlineOrTurnTentativePlansIntoCommitments() throws {
        let request = makeRequest(instruction: "Shorter.", draft: "The workshop is tentatively planned for Monday.")
        for draft in ["The workshop is tentative.", "The workshop is confirmed for Monday."] {
            #expect(throws: ScribeDraftRefinementError.factsChanged) {
                try ScribeDraftRefinementPolicy.validateOutput(draft, for: request)
            }
        }
        #expect(try ScribeDraftRefinementPolicy.validateOutput("Monday is tentative.", for: request) == "Monday is tentative.")
        let reschedule = makeRequest(instruction: "Move it to Tuesday.", draft: "The workshop is on Monday.")
        #expect(try ScribeDraftRefinementPolicy.validateOutput("Tuesday works.", for: reschedule) == "Tuesday works.")
    }

    @Test
    func shortNamedWarmthCueExcludesProtectedOrNegativeDrafts() throws {
        let cue = "open with Hi and the existing recipient name"
        for (instruction, draft) in [
            ("Make it warmer, and keep it brief.", "Maya, the preview is ready for review."),
            ("Make this message warmer. Keep the quoted phrase unchanged.",
             "Alex, please include the phrase \"Make it shorter\" in the review note.")
        ] {
            let input = try ScribeDraftRefinementPolicy.providerSafeInput(
                for: makeRequest(instruction: instruction, draft: draft), destination: .legacyLocal
            )
            #expect(input.systemMessage.contains(cue))
            #expect(input.userMessage.contains(draft))
        }
        for (instruction, draft) in [
            ("Make it shorter.", "Maya, the preview is ready for review."),
            ("Make it warmer.", "Maya, I cannot attend."),
            ("Make it warmer.", "Hi Maya, the preview is ready."),
            ("Make it warmer without a greeting.", "Maya, the preview is ready."),
            ("Make it warmer, but do not add a greeting.", "Maya, the preview is ready."),
            ("Make it warmer.", "Hi, the preview is ready."),
            ("Make it warmer.", "The preview is ready for Maya."),
            ("Make it warmer.", "Maya, the preview is ready.\nReview it today.")
        ] {
            let input = try ScribeDraftRefinementPolicy.providerSafeInput(
                for: makeRequest(instruction: instruction, draft: draft), destination: .legacyLocal
            )
            #expect(!input.systemMessage.contains(cue))
        }
        let protected = try ScribeDraftRefinementPolicy.providerSafeInput(
            for: makeRequest(instruction: "Make it warmer.",
                             draft: "Maya, the preview is ready for review.",
                             protected: ["Maya, the preview is ready for review."]),
            destination: .legacyLocal
        )
        #expect(!protected.systemMessage.contains(cue))
    }

    @Test
    func compilerOnlyAcceptsExactLocalDestinationAndDoesNotSerializeOrigin() throws {
        let request = makeRequest()
        let input = try ScribeDraftRefinementPolicy.providerSafeInput(for: request, destination: .legacyLocal)
        #expect(input.userMessage.contains(request.baseDraft))
        #expect(input.userMessage.contains("Edit request: " + request.token.instruction.utterance))
        #expect(input.userMessage.contains("Message to edit:\n" + request.baseDraft))
        #expect(!input.userMessage.contains(request.token.origin.captureID.uuidString))
        #expect(!input.userMessage.contains("com.example.private-target"))
        let rejected: [ScribeEgressDestination] = [
            .openAIDirect, .openRouter, .deepSeek,
            .init(providerKind: .legacyLocal, recipientOrigin: "https://example.test", disclosureVersion: ScribeProviderDisclosure.version(for: .legacyLocal), isRemote: true),
            .init(providerKind: .legacyLocal, recipientOrigin: "local://this-mac", disclosureVersion: 0, isRemote: false)
        ]
        for destination in rejected {
            #expect(throws: ScribeDraftRefinementError.localProviderRequired) {
                try ScribeDraftRefinementPolicy.providerSafeInput(for: request, destination: destination)
            }
        }
    }

    @Test
    func actualEvaluatedRevisionLeakIsRejectedWithoutStrippingSourceQuotes() throws {
        let base = "Alex, please include the phrase \"Make it shorter\" in the review note."
        let request = makeRequest(
            instruction: "Make this message warmer. Keep the quoted phrase unchanged.",
            draft: base,
            literals: [.init(id: 0, value: "Make it shorter", source: .alreadyExact)]
        )
        #expect(throws: ScribeProviderError.invalidResult) {
            try ScribeDraftRefinementPolicy.validateOutput(base + "\n\nMake this message warmer.", for: request)
        }
        let valid = "Hi Alex, please include \"Make it shorter\" in the review note."
        #expect(try ScribeDraftRefinementPolicy.validateOutput(valid, for: request) == valid)
        let literalSource = makeRequest(instruction: "Make it warmer.", draft: "The phrase is Make it warmer.")
        #expect(try ScribeDraftRefinementPolicy.validateOutput("Hi, the phrase is Make it warmer.", for: literalSource) == "Hi, the phrase is Make it warmer.")
    }

    @Test
    func sampledNearBareLiteralCannotReplaceSubstantiveReviewedMessage() throws {
        let base = "Alex, please include the phrase \"Make it shorter\" in the review note."
        let request = makeRequest(
            instruction: "Make this message warmer. Keep the quoted phrase unchanged.",
            draft: base,
            literals: [.init(id: 0, value: "Make it shorter", source: .alreadyExact)]
        )
        // An actual local-model sample retained the literal but dropped the
        // instruction to include it in the review note.
        #expect(throws: ScribeProviderError.invalidResult) {
            try ScribeDraftRefinementPolicy.validateOutput("Hi Alex,\n\nMake it shorter.", for: request)
        }
        let safe = "Hi Alex, please include \"Make it shorter\" in the review note."
        #expect(try ScribeDraftRefinementPolicy.validateOutput(safe, for: request) == safe)

        let bareBase = makeRequest(
            instruction: "Keep the quoted phrase.", draft: "\"Make it shorter\"",
            literals: [.init(id: 0, value: "Make it shorter", source: .alreadyExact)]
        )
        #expect(try ScribeDraftRefinementPolicy.validateOutput("Make it shorter", for: bareBase) == "Make it shorter")
    }

    @Test
    func protectedFirstSentenceMustSurviveByteForByte() throws {
        let request = makeRequest(instruction: "Keep the first sentence. Make the rest warmer.", draft: "The cafe\u{301} is ready. Please review it.", protected: ["The cafe\u{301} is ready."])
        #expect(try ScribeDraftRefinementPolicy.validateOutput("The cafe\u{301} is ready. Please have a look when you can.", for: request).contains("cafe\u{301}"))
        #expect(throws: ScribeDraftRefinementError.protectedTextChanged) {
            try ScribeDraftRefinementPolicy.validateOutput("The café is ready. Please have a look when you can.", for: request)
        }
    }

    @Test
    func revisionCannotDropRecipientRestrictionsOrLeakCompilerLabels() throws {
        let request = makeRequest(restrictions: [.noChanges])
        #expect(throws: ScribeRecipientRestrictionValidationError.missing(.noChanges)) {
            try ScribeDraftRefinementPolicy.validateOutput("Inspect the issue.", for: request)
        }
        #expect(throws: ScribeProviderError.invalidResult) {
            try ScribeDraftRefinementPolicy.validateOutput("Current draft for revision: Inspect it. Do not make any changes.", for: request)
        }
    }

    @Test
    func exactLiteralsStillApplyToVoiceRevisions() throws {
        let request = makeRequest(draft: "Please take a look at build_flag_v2.",
                                  literals: [.init(id: 0, value: "build_flag_v2", source: .alreadyExact)])
        #expect(throws: ScribeProviderError.invalidResult) {
            try ScribeDraftRefinementPolicy.validateOutput("Please check the build flag.", for: request)
        }
        #expect(try ScribeDraftRefinementPolicy.validateOutput("Please check build_flag_v2.", for: request) == "Please check build_flag_v2.")
    }

    @Test
    func unchangedTechnicalPromptReceivesOnlyItsBoundedConciseEdit() throws {
        let base = "Please inspect src/Auth.swift and use --verbose while you investigate. Do not edit files."
        let request = makeRequest(
            instruction: "Make it more concise without dropping the restriction or changing the path and flag.",
            draft: base, restrictions: [.noFileEdits],
            literals: [
                .init(id: 0, value: "src/Auth.swift", source: .alreadyExact),
                .init(id: 1, value: "--verbose", source: .alreadyExact)
            ]
        )
        let revised = ScribeDraftRefinementPolicy.reviseUnchangedOutput(base, for: request)
        #expect(revised == "Inspect src/Auth.swift with --verbose. Do not edit files.")
        #expect(revised.utf8.count < base.utf8.count)
        #expect(try ScribeDraftRefinementPolicy.validateOutput(revised, for: request) == revised)
        #expect(ScribeDraftRefinementPolicy.reviseUnchangedOutput("Inspect src/Auth.swift using --verbose. Do not edit files.", for: request)
                == "Inspect src/Auth.swift using --verbose. Do not edit files.")
        #expect(ScribeDraftRefinementPolicy.reviseUnchangedOutput(base, for: makeRequest(
            instruction: "Make it warmer.", draft: base, restrictions: [.noFileEdits], literals: request.exactLiterals
        )) == base)
        #expect(ScribeDraftRefinementPolicy.reviseUnchangedOutput(base, for: makeRequest(
            instruction: request.token.instruction.utterance, draft: base,
            restrictions: [.noFileEdits], literals: [.init(id: 0, value: "src/Auth.swift", source: .alreadyExact)]
        )) == base)
        #expect(ScribeDraftRefinementPolicy.reviseUnchangedOutput(base, for: makeRequest(
            instruction: request.token.instruction.utterance, draft: base,
            protected: ["Please inspect src/Auth.swift and use --verbose while you investigate."],
            restrictions: [.noFileEdits], literals: request.exactLiterals
        )) == base)
    }

    @Test
    func unchangedTimedStatusBecomesShorterWithoutMovingResultsEarlier() throws {
        let base = "Sam, the build is ready, and testing starts Tuesday. We will share the test results after testing."
        let request = makeRequest(instruction: "Make it more concise. Keep all the timing.", draft: base)
        let revised = ScribeDraftRefinementPolicy.reviseUnchangedOutput(base, for: request)
        #expect(revised == "Sam, the build is ready. Testing starts Tuesday; we'll share results after testing.")
        #expect(revised.utf8.count < base.utf8.count)
        #expect(try ScribeDraftRefinementPolicy.validateOutput(revised, for: request) == revised)
        for changed in [
            "Sam, the build is ready, and testing starts Tuesday. Test results are ready now.",
            "Sam, the build is ready, and testing starts Wednesday. We will share the test results after testing."
        ] {
            #expect(ScribeDraftRefinementPolicy.reviseUnchangedOutput(changed, for: request) == changed)
        }
        #expect(ScribeDraftRefinementPolicy.reviseUnchangedOutput(base, for: makeRequest(
            instruction: "Make it warmer. Keep all the timing.", draft: base
        )) == base)
        #expect(ScribeDraftRefinementPolicy.reviseUnchangedOutput(base, for: makeRequest(
            instruction: request.token.instruction.utterance, draft: base, protected: ["Sam, the build is ready."]
        )) == base)
    }

    @Test
    func protectedFirstSentenceStaysExactWhileDeclineBecomesWarmerAndShorter() throws {
        let base = "Jo, I cannot attend. Thank you for the invitation, and I hope the event goes well."
        let first = "Jo, I cannot attend."
        let request = makeRequest(
            instruction: "Keep the first sentence unchanged. Make the rest warmer and shorter.",
            draft: base, protected: [first]
        )
        let revised = ScribeDraftRefinementPolicy.reviseUnchangedOutput(base, for: request)
        #expect(revised == "Jo, I cannot attend. Thanks for inviting me; I hope it goes well!")
        #expect(revised.hasPrefix(first))
        #expect(revised.utf8.count < base.utf8.count)
        #expect(try ScribeDraftRefinementPolicy.validateOutput(revised, for: request) == revised)
        #expect(ScribeDraftRefinementPolicy.reviseUnchangedOutput(base, for: makeRequest(
            instruction: request.token.instruction.utterance, draft: base,
            protected: ["Jo, I can't attend."]
        )) == base)
        #expect(ScribeDraftRefinementPolicy.reviseUnchangedOutput(base, for: makeRequest(
            instruction: "Keep the first sentence unchanged. Make the rest formal and shorter.",
            draft: base, protected: [first]
        )) == base)
        #expect(ScribeDraftRefinementPolicy.reviseUnchangedOutput(
            "Jo, I cannot attend. I appreciate the invitation.", for: request
        ) == "Jo, I cannot attend. I appreciate the invitation.")
    }

    @Test
    func sourceDraftCannotAuthorizeLiteralMutationDuringRefinement() throws {
        let literal = ScribeExactLiteral(id: 0, value: "--verbose", source: .alreadyExact)
        let request = makeRequest(instruction: "Make that warmer.", draft: "Remove --verbose from the command.", literals: [literal])
        #expect(throws: ScribeProviderError.invalidResult) {
            try ScribeDraftRefinementPolicy.validateOutput("Please remove the verbosity flag from the command.", for: request)
        }
        let authorized = makeRequest(instruction: "Remove --verbose from this draft.", draft: "Run --verbose to inspect the output.", literals: [literal])
        #expect(try ScribeDraftRefinementPolicy.validateOutput("Inspect the output.", for: authorized) == "Inspect the output.")
    }

    @MainActor @Test
    func builderBindsExactBaseVersionAndDerivesFirstSentenceProtection() throws {
        let origin = makeOrigin()
        let store = ScribeDraftRevisionStore()
        let session = store.start(origin: origin, originalSpokenRequest: "Inspect the issue. Do not make any changes.", initialDraft: "Inspect the issue. Do not make any changes.")
        let token = try store.beginRevision(sessionID: session.id, origin: origin, baseVersionID: session.currentVersion.id, revisionUtterance: "Keep the first sentence. Make that warmer.")
        let original = ScribeRequest.directDictation(id: origin.actionID, processedDictation: session.originalSpokenRequest)
        let request = try ScribeDraftRefinementPolicy.request(token: token, session: session, originalRequest: original)
        #expect(request.baseDraft == session.currentVersion.text)
        #expect(request.protectedText == ["Inspect the issue."])
        #expect(request.recipientRestrictions == [.noChanges])
        let revised = try store.completeRevision(token, refinedDraft: "Please inspect the issue. Do not make any changes.")
        #expect(throws: ScribeDraftRefinementError.invalidOrigin) {
            try ScribeDraftRefinementPolicy.request(token: token, session: revised, originalRequest: original)
        }
    }

    @Test
    func ambiguousNavigationStaysLocalWithoutClaimingOrdinaryWritingDirections() {
        for line in ["Compare with draft one or two.", "Compare versions one and three.",
                     "Compare with version.", "Compare with draft 2 and shorten it.",
                     "Compare with the other draft.", "Compare with an earlier draft.",
                     "Compare with the draft nine.", "Compare with the draft 01.",
                     "Compare with the previous version and then rewrite it."] {
            #expect(ScribeDraftRefinementPolicy.comparisonCommand(line) == .ambiguous)
        }
        #expect(ScribeDraftRefinementPolicy.comparisonCommand("Compare with the draft 3.") == .numbered(3))
        #expect(ScribeDraftRefinementPolicy.comparisonCommand("Compare with Maya’s estimate.") == nil)
        #expect(ScribeDraftRefinementPolicy.comparisonCommand("Compare versions of the proposal.") == nil)
        #expect(ScribeDraftRefinementPolicy.comparisonCommand("Compare with the draft proposal.") == nil)
        #expect(ScribeDraftRefinementPolicy.comparisonCommand("Ask Maya to compare versions one and two.") == nil)
        for line in ["Undo or redo.", "Undo that change, then make it warmer.", "Redo and undo."] {
            #expect(ScribeDraftRefinementPolicy.revisionCommand(line) == .ambiguous)
        }
        #expect(ScribeDraftRefinementPolicy.revisionCommand("Tell Maya to undo and retry.") == nil)
        #expect(ScribeDraftRefinementPolicy.revisionCommand("Write the words redo and undo.") == nil)
    }

    @Test
    func undoRecognitionIsBoundedAndDoesNotConsumeRecipientInstructions() {
        #expect(ScribeDraftRefinementPolicy.isUndoInstruction("Undo that change."))
        #expect(ScribeDraftRefinementPolicy.isUndoInstruction("Undo the last change!"))
        #expect(!ScribeDraftRefinementPolicy.isUndoInstruction("Tell Maya to undo that change."))
        #expect(!ScribeDraftRefinementPolicy.isUndoInstruction("Undo that change and make it warmer."))
        #expect(!ScribeDraftRefinementPolicy.isUndoInstruction("Write the words undo that change."))
    }

    private func makeOrigin() -> ScribeDraftRevisionOrigin {
        .init(actionID: UUID(), captureID: UUID(), target: .init(processIdentifier: 42, bundleIdentifier: "com.example.private-target"), providerActionIdentity: nil)
    }

    @Test
    func approvedShortUpdateUsesOnlyTheReviewedPlanAndOneLengthInstruction() throws {
        let fact = "The manager is Zoë and the rehearsal is provisional."
        let speech = "Write a brief update to the manager. Monday, actually Wednesday. Don't promise delivery."
        let original = ScribeRequest.directDictation(processedDictation: speech)
        let binding = try #require(ScribeRequestPolicy.preparedUpdateBinding(for: original, facts: [fact]))
        let draft = binding.preparedSentence
        let shorter = "Zoë, Wednesday’s rehearsal is provisional."
        for instruction in ["Shorter", "Shorter.", "Please make that more concise.", "Shorten it!"] {
            let request = makeRequest(instruction: instruction, draft: draft)
            let ordinary = try ScribeDraftRefinementPolicy.providerSafeInput(for: request, destination: .legacyLocal)
            let input = try ScribeDraftRefinementPolicy.providerSafeInput(
                for: request, destination: .legacyLocal, preparedUpdate: binding
            )
            #expect(ordinary.preparedDraft == nil && input.preparedDraft == shorter)
            #expect(ordinary.systemMessage == input.systemMessage && ordinary.userMessage == input.userMessage)
            #expect(!input.userMessage.contains(fact) && !input.userMessage.contains("Monday"))
            #expect(try ScribeDraftRefinementPolicy.validateOutput(shorter, for: request, tentativeUpdate: binding) == shorter)
        }
        for request in [
            makeRequest(instruction: "Shorter, and confirm it.", draft: draft),
            makeRequest(instruction: "Shorter?", draft: draft),
            makeRequest(instruction: "Quote: Shorter.", draft: draft),
            makeRequest(instruction: "Shorter", draft: draft + " Wait for approval."),
            makeRequest(instruction: "Shorter", draft: draft.replacingOccurrences(of: "Wednesday", with: "Tuesday")),
            makeRequest(instruction: "Shorter", draft: draft, protected: ["the rehearsal"]),
            makeRequest(instruction: "Shorter", draft: draft, restrictions: [.noFileEdits])
        ] {
            let input = try ScribeDraftRefinementPolicy.providerSafeInput(
                for: request, destination: .legacyLocal, preparedUpdate: binding
            )
            #expect(input.preparedDraft == nil)
        }
        let styled = ScribeRequest(intent: .compose, spokenTranscript: speech, writingDefaults: [.concise])
        #expect(ScribeRequestPolicy.preparedUpdateBinding(for: styled, facts: [fact]) == nil)
        #expect(ScribeRequestPolicy.preparedUpdateBinding(for: original, facts: [fact, fact]) == nil)
        #expect(ScribeRequestPolicy.preparedUpdateBinding(for: original, facts: []) == nil)
    }

    private func makeRequest(
        instruction: String = "Make that shorter.", draft: String = "Inspect the issue. Do not make any changes.",
        protected: [String] = [], restrictions: [ScribeRecipientRestriction] = [], literals: [ScribeExactLiteral] = []
    ) -> ScribeDraftRefinementRequest {
        .init(token: .init(id: UUID(), sessionID: UUID(), baseVersionID: UUID(), origin: makeOrigin(), instruction: .init(id: UUID(), utterance: instruction)), baseDraft: draft, exactLiterals: literals, recipientRestrictions: restrictions, protectedText: protected)
    }
}
