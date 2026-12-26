import Foundation
import Testing
@testable import Cadence

struct ScribeProviderTests {
    @Test
    func startupFailuresExplainTheActualProviderBlocker() {
        let missingProvider = ScribeProviderFailure(
            phase: .generation,
            category: .setupRequired,
            retryDisposition: .reconnect
        )
        let invalidProvider = ScribeProviderFailure(
            phase: .generation,
            category: .configurationInvalid,
            retryDisposition: .reconnect
        )

        #expect(
            missingProvider.userMessage
                == "Compose needs an AI provider. Connect one in Compose settings."
        )
        #expect(
            invalidProvider.userMessage
                == "The saved Compose provider needs attention. Reconnect it in Compose settings."
        )
    }

    @Test
    func allFourCloudDestinationsSerializeOnlyTheAuthorizedInputAndRejectLocalFacts() async throws {
        let endpoint = try AdvancedScribeEndpoint("https://provider.example/openai/v1")
        let advanced = ScribeEgressDestination.advanced(
            origin: endpoint.normalizedOrigin, disclosureVersion: ScribeProviderDisclosure.version(for: .advanced)
        )
        let request = ScribeRequest.directDictation(
            processedDictation: "Tell Priya the cobalt budget is $75 and only a draft.",
            resolvedEnvironment: WritingEnvironmentResolver.resolve(
                recognizedEnvironmentID: .slack, adaptationEnabled: true, preferenceLoadResult: .absent
            )
        )
        let cases: [(ScribeEgressDestination, String, String, Set<String>, ScribeHTTPResponse, String)] = [
            (.deepSeek, "https://api.deepseek.com/chat/completions", "deepseek-flash",
             ["model", "messages", "max_tokens", "temperature", "thinking", "stream"],
             Self.deepSeekResponse(content: "Draft"), ScribeProviderDisclosure.deepSeek),
            (advanced, "https://provider.example/openai/v1/chat/completions", "custom-model",
             ["model", "messages", "max_tokens", "stream"],
             Self.advancedResponse(content: "Draft"), ScribeProviderDisclosure.advanced(origin: endpoint.normalizedOrigin)),
            (.openAIDirect, "https://api.openai.com/v1/responses", "gpt-test",
             ["input", "instructions", "max_output_tokens", "store", "stream", "model"],
             U4Fixtures.response(url: URL(string: "https://api.openai.com/v1/responses")!,
                body: #"{"status":"completed","output":[{"type":"message","status":"completed","role":"assistant","content":[{"type":"output_text","text":"Draft"}]}]}"#),
             ScribeProviderDisclosure.openAIDirect),
            (.openRouter, "https://openrouter.ai/api/v1/chat/completions", "openai/gpt-test",
             ["messages", "model", "max_completion_tokens", "provider", "stream"],
             U4Fixtures.response(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!,
                body: #"{"model":"openai/gpt-test","choices":[{"index":0,"finish_reason":"stop","message":{"role":"assistant","content":"Draft"}}]}"#),
             ScribeProviderDisclosure.openRouter)
        ]
        for (destination, url, model, keys, response, disclosure) in cases {
            let wire = StubScribeHTTPTransport(responses: [.success(response)])
            let provider: any ScribeProvider
            switch destination.providerKind {
            case .advanced:
                provider = OpenAICompatibleScribeProvider(endpoint: endpoint, model: try ScribeModelIdentifier(model),
                    credentialLoader: { "fixture" }, transport: wire)
            case .deepSeek:
                provider = DeepSeekScribeProvider(credentialLoader: { "fixture" }, transport: wire)
            case .openAIDirect:
                provider = OpenAIDirectScribeProvider(model: try ScribeModelIdentifier(model),
                    credentialLoader: { "fixture" }, transport: wire)
            case .openRouter:
                provider = OpenRouterScribeProvider(model: try ScribeModelIdentifier(model),
                    credentialLoader: { "fixture" }, transport: wire)
            case .legacyLocal:
                Issue.record("Local generation cannot use this transport")
                continue
            }
            #expect(throws: (any Error).self) {
                try ScribeRequestPolicy.providerSafeInput(
                    for: request, destination: destination, memoryFacts: ["Only available on this Mac"]
                )
            }
            #expect(await wire.requests.isEmpty)
            let input = try ScribeRequestPolicy.providerSafeInput(for: request, destination: destination)
            let action = ScribeProviderRequest(
                id: request.id, input: input,
                resultBinding: .init(requestID: request.id, actionRevision: 17, attemptRevision: 3,
                                     providerKind: destination.providerKind, modelID: model)
            )
            _ = try await provider.generate(action)
            let requests = await wire.requests
            #expect(requests.count == 1)
            let sent = try #require(requests.first)
            #expect(sent.httpMethod == "POST" && sent.url?.absoluteString == url)
            #expect(sent.allHTTPHeaderFields == ["Authorization": "Bearer fixture", "Content-Type": "application/json"])
            let bytes = try #require(sent.httpBody)
            let body = try Self.json(bytes)
            #expect(Set(body.keys) == keys)
            #expect(body["model"] as? String == model && body["stream"] as? Bool == false)
            if destination == .openAIDirect {
                #expect(body["store"] as? Bool == false)
                #expect(body["instructions"] as? String == input.systemMessage)
                #expect(body["input"] as? String == input.userMessage)
            } else {
                #expect(body["messages"] as? [[String: String]] == [
                    ["role": "system", "content": input.systemMessage],
                    ["role": "user", "content": input.userMessage]
                ])
            }
            if destination == .openRouter {
                let routing = try #require(body["provider"] as? [String: Any])
                #expect(Set(routing.keys) == ["zdr", "data_collection"])
                #expect(routing["zdr"] as? Bool == true && routing["data_collection"] as? String == "deny")
            }
            let serialized = String(decoding: bytes, as: UTF8.self)
            #expect(serialized.contains("cobalt budget"))
            #expect(!serialized.contains(request.id.uuidString))
            #expect(!serialized.contains("Only available on this Mac"))
            #expect(!serialized.contains("com.tinyspeck.slackmacgap"))
            let host = try #require(URL(string: url)?.host)
            #expect(disclosure.contains(host))
            for field in ["Processed dictation", "compiled preset", "Custom guidance", "literal metadata",
                          "app identity", "selected text", "screen content", "meetings", "transcript history"] {
                #expect(disclosure.contains(field) && ScribeProviderDisclosure.directDictationSummary.contains(field))
            }
        }
    }

    @Test
    func deepSeekProductionAndValidationWireProfilesAreExact() async throws {
        let transport = StubScribeHTTPTransport(responses: [
            .success(Self.deepSeekResponse(content: "Draft")),
            .success(Self.deepSeekResponse(content: "OK"))
        ])
        let provider = DeepSeekScribeProvider(
            credentialLoader: { "secret-key" },
            transport: transport
        )
        let request = ScribeRequest(
            intent: .compose,
            spokenTranscript: "Write an update",
            resolvedEnvironment: WritingEnvironmentResolver.resolve(
                recognizedEnvironmentID: .slack,
                adaptationEnabled: true,
                preferenceLoadResult: .absent
            )
        )

        #expect(try await provider.generate(try Self.providerRequest(
            request,
            destination: .deepSeek
        )).text == "Draft")
        try await provider.validateConnection()
        let sent = await transport.requests
        #expect(sent.count == 2)

        let production = try Self.json(sent[0].httpBody)
        #expect(production["model"] as? String == "deepseek-flash")
        #expect(production["stream"] as? Bool == false)
        #expect(production["max_tokens"] as? Int == 1_024)
        #expect(production["temperature"] as? Double == 0.3)
        #expect((production["thinking"] as? [String: Any])?["type"] as? String == "disabled")
        #expect((production["messages"] as? [[String: String]])?.count == 2)
        #expect(production["tools"] == nil)
        #expect(sent[0].value(forHTTPHeaderField: "Authorization") == "Bearer secret-key")

        let validation = try Self.json(sent[1].httpBody)
        #expect(validation["max_tokens"] as? Int == 8)
        #expect(validation["temperature"] as? Double == 0)
        let validationMessages = try #require(validation["messages"] as? [[String: String]])
        #expect(validationMessages[0]["content"] == "Return only OK.")
        #expect(validationMessages[1]["content"] == "Cadence provider compatibility check.")
        #expect(await transport.deadlines == [.seconds(30), .seconds(15)])
    }

    @Test
    func advancedProfileOmitsDeepSeekOnlyFieldsAndUsesDerivedEndpoint() async throws {
        let endpoint = try AdvancedScribeEndpoint("https://provider.example/openai/v1")
        let transport = StubScribeHTTPTransport(responses: [
            .success(Self.advancedResponse(content: "Draft"))
        ])
        let provider = OpenAICompatibleScribeProvider(
            endpoint: endpoint,
            model: try ScribeModelIdentifier("custom-model"),
            credentialLoader: { "advanced-key" },
            transport: transport
        )

        let localRequest = ScribeRequest(
            intent: .compose,
            spokenTranscript: "Write an update"
        )
        _ = try await provider.generate(try Self.providerRequest(
            localRequest,
            destination: .advanced(
                origin: endpoint.normalizedOrigin,
                disclosureVersion: ScribeProviderDisclosure.version(for: .advanced)
            )
        ))
        let request = try #require(await transport.requests.first)
        let body = try Self.json(request.httpBody)

        #expect(request.url?.absoluteString == "https://provider.example/openai/v1/chat/completions")
        #expect(body["model"] as? String == "custom-model")
        #expect(body["max_tokens"] as? Int == 1_024)
        #expect(body["thinking"] == nil)
        #expect(body["temperature"] == nil)
        #expect(body.count == 4)
    }

    @Test(arguments: [
        (401, ScribeProviderFailureCategory.credentialRejected, ScribeProviderRetryDisposition.reconnect),
        (402, .balanceRequired, .manualAfterWait),
        (422, .incompatibleRequest, .updateCadence),
        (429, .rateLimited, .manualAfterWait),
        (500, .providerUnavailable, .manualNow),
        (503, .providerUnavailable, .manualNow)
    ])
    func deepSeekMapsStatusesWithoutReadingProviderBodies(
        status: Int,
        expectedCategory: ScribeProviderFailureCategory,
        expectedRetry: ScribeProviderRetryDisposition
    ) async {
        let transport = StubScribeHTTPTransport(responses: [
            .success(Self.response(status: status, body: Data("provider secret body".utf8)))
        ])
        let provider = DeepSeekScribeProvider(
            credentialLoader: { "key" },
            transport: transport
        )

        do {
            _ = try await provider.generate(try Self.providerRequest(
                ScribeRequest(intent: .compose, spokenTranscript: "Request"),
                destination: .deepSeek
            ))
            Issue.record("Expected provider failure")
        } catch let failure as ScribeProviderFailure {
            #expect(failure.category == expectedCategory)
            #expect(failure.retryDisposition == expectedRetry)
        } catch {
            Issue.record("Unexpected error type")
        }
    }

    @Test(arguments: [
        (400, ScribeProviderFailureCategory.incompatibleRequest, ScribeProviderRetryDisposition.changeConfiguration),
        (404, .endpointNotFound, .changeConfiguration),
        (405, .incompatibleRequest, .changeConfiguration),
        (413, .incompatibleRequest, .changeConfiguration),
        (415, .incompatibleRequest, .changeConfiguration),
        (422, .incompatibleRequest, .changeConfiguration),
        (401, .credentialRejected, .reconnect),
        (408, .rateLimited, .manualAfterWait),
        (500, .providerUnavailable, .manualNow)
    ])
    func advancedMapsItsClosedStatusMatrix(
        status: Int,
        expectedCategory: ScribeProviderFailureCategory,
        expectedRetry: ScribeProviderRetryDisposition
    ) async {
        let transport = StubScribeHTTPTransport(responses: [
            .success(Self.response(status: status, body: Data("ignored".utf8)))
        ])
        let endpoint = try! AdvancedScribeEndpoint("https://provider.example/v1")
        let provider = OpenAICompatibleScribeProvider(
            endpoint: endpoint,
            model: try! ScribeModelIdentifier("model"),
            credentialLoader: { "key" },
            transport: transport
        )
        do {
            _ = try await provider.generate(try Self.providerRequest(
                ScribeRequest(intent: .compose, spokenTranscript: "Request"),
                destination: .advanced(
                    origin: endpoint.normalizedOrigin,
                    disclosureVersion: ScribeProviderDisclosure.version(for: .advanced)
                )
            ))
            Issue.record("Expected provider failure")
        } catch let failure as ScribeProviderFailure {
            #expect(failure.category == expectedCategory)
            #expect(failure.retryDisposition == expectedRetry)
        } catch {
            Issue.record("Unexpected error type")
        }
    }

    @Test
    func retryAfterRejectsMalformedDelaysAndBoundsBothHeaderFormats() {
        let examples: [(String, Int?)] = [
            ("0", 0), ("  17  ", 17), ("009", 9), ("86401", 86_400),
            ("Thu, 01 Jan 1970 00:00:00 GMT", 0), ("Fri, 01 Jan 2100 00:00:00 GMT", 86_400),
            ("", nil), ("+7", nil), ("-0", nil), ("-1", nil), ("4.5", nil), ("12, 13", nil),
            ("tomorrow", nil), ("Sun, 31 Feb 2030 11:12:13 GMT", nil), (String(repeating: "9", count: 128), nil)
        ]
        for (input, expected) in examples {
            let response = Self.response(status: 429, body: Data(), headers: ["Retry-After": input])
            let observed = ScribeProviderFailure.retryAfterSeconds(from: response.response)
            #expect(observed == expected, "Incorrect Retry-After handling for \(input.prefix(40))")
        }
    }

    @Test
    func retryAfterSecondsIsBoundedAndPreserved() async {
        let transport = StubScribeHTTPTransport(responses: [
            .success(Self.response(
                status: 429,
                body: Data("ignored".utf8),
                headers: ["Content-Type": "application/json", "Retry-After": "90000"]
            ))
        ])
        let provider = DeepSeekScribeProvider(
            credentialLoader: { "key" },
            transport: transport
        )
        do {
            _ = try await provider.generate(try Self.providerRequest(
                ScribeRequest(intent: .compose, spokenTranscript: "Request"),
                destination: .deepSeek
            ))
            Issue.record("Expected rate limit")
        } catch let failure as ScribeProviderFailure {
            #expect(failure.category == .rateLimited)
            #expect(failure.retryAfterSeconds == 86_400)
        } catch {
            Issue.record("Unexpected error type")
        }
    }

    @Test
    func strictResponseParserRejectsPartialReasoningWrongModelAndMultipleChoices() async {
        let invalidBodies: [Data] = [
            Self.deepSeekResponse(content: "Draft", finishReason: "length").data,
            Self.deepSeekResponse(content: "Draft", reasoning: "hidden").data,
            Self.deepSeekResponse(content: "Draft", model: "unexpected-model").data,
            Self.deepSeekResponse(content: "Draft", model: "deepseek-v4-flash").data,
            Self.response(status: 200, json: [
                "model": "deepseek-flash",
                "choices": [
                    Self.choice(content: "One"),
                    Self.choice(content: "Two")
                ]
            ]).data
        ]

        for body in invalidBodies {
            let transport = StubScribeHTTPTransport(responses: [
                .success(Self.response(status: 200, body: body))
            ])
            let provider = DeepSeekScribeProvider(
                credentialLoader: { "key" },
                transport: transport
            )
            do {
                _ = try await provider.generate(try Self.providerRequest(
                    ScribeRequest(intent: .compose, spokenTranscript: "Request"),
                    destination: .deepSeek
                ))
                Issue.record("Expected invalid response")
            } catch let failure as ScribeProviderFailure {
                #expect(failure.category == .invalidResponse)
            } catch {
                Issue.record("Unexpected error type")
            }
        }
    }

    @Test(arguments: [
        (ScribeHTTPTransportError.redirected, ScribeProviderFailureCategory.unsafeConnection),
        (.bodyTooLarge, .invalidResponse),
        (.timedOut, .timedOut),
        (.url(.notConnectedToInternet), .transportUnavailable),
        (.url(.secureConnectionFailed), .unsafeConnection),
        (.cancelled, .cancelled)
    ])
    func transportFailuresMapToClosedSafeCategories(
        transportError: ScribeHTTPTransportError,
        expected: ScribeProviderFailureCategory
    ) async {
        let transport = StubScribeHTTPTransport(responses: [.failure(transportError)])
        let provider = OpenAICompatibleScribeProvider(
            endpoint: try! AdvancedScribeEndpoint("https://provider.example/v1"),
            model: try! ScribeModelIdentifier("model"),
            credentialLoader: { "key" },
            transport: transport
        )

        do {
            let destination = ScribeEgressDestination.advanced(
                origin: "https://provider.example",
                disclosureVersion: ScribeProviderDisclosure.version(for: .advanced)
            )
            _ = try await provider.generate(try Self.providerRequest(
                ScribeRequest(intent: .compose, spokenTranscript: "Request"),
                destination: destination
            ))
            Issue.record("Expected provider failure")
        } catch let failure as ScribeProviderFailure {
            #expect(failure.category == expected)
        } catch {
            Issue.record("Unexpected error type")
        }
    }

    private static func json(_ data: Data?) throws -> [String: Any] {
        let data = try #require(data)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func providerRequest(
        _ request: ScribeRequest,
        destination: ScribeEgressDestination
    ) throws -> ScribeProviderRequest {
        ScribeProviderRequest(
            id: request.id,
            input: try ScribeRequestPolicy.providerSafeInput(
                for: request,
                destination: destination
            )
        )
    }

    private static func deepSeekResponse(
        content: String,
        finishReason: String = "stop",
        reasoning: String? = nil,
        model: String = "deepseek-flash"
    ) -> ScribeHTTPResponse {
        var message: [String: Any] = [
            "role": "assistant",
            "content": content
        ]
        if let reasoning { message["reasoning_content"] = reasoning }
        return response(status: 200, json: [
            "model": model,
            "choices": [[
                "index": 0,
                "finish_reason": finishReason,
                "message": message
            ]]
        ])
    }

    private static func advancedResponse(content: String) -> ScribeHTTPResponse {
        response(status: 200, json: ["choices": [choice(content: content)]])
    }

    private static func choice(content: String) -> [String: Any] {
        [
            "index": 0,
            "finish_reason": "stop",
            "message": ["role": "assistant", "content": content]
        ]
    }

    private static func response(status: Int, json: [String: Any]) -> ScribeHTTPResponse {
        response(status: status, body: try! JSONSerialization.data(withJSONObject: json))
    }

    private static func response(
        status: Int,
        body: Data,
        headers: [String: String] = ["Content-Type": "application/json"]
    ) -> ScribeHTTPResponse {
        ScribeHTTPResponse(
            data: body,
            response: HTTPURLResponse(
                url: URL(string: "https://provider.example/chat/completions")!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            )!
        )
    }
}

private actor StubScribeHTTPTransport: ScribeHTTPTransporting {
    private var responses: [Result<ScribeHTTPResponse, ScribeHTTPTransportError>]
    private(set) var requests: [URLRequest] = []
    private(set) var deadlines: [Duration] = []

    init(responses: [Result<ScribeHTTPResponse, ScribeHTTPTransportError>]) {
        self.responses = responses
    }

    func send(_ request: URLRequest, deadline: Duration) async throws -> ScribeHTTPResponse {
        requests.append(request)
        deadlines.append(deadline)
        return try responses.removeFirst().get()
    }
}
