import CoreML
import Foundation
import Testing
@testable import Cadence

struct CurrentSpeechVocabularyTests {
    private func write(_ words: String, settings: TranscriptionConfiguration = .init()) -> String {
        VocabularyPostProcessor.apply(to: words, configuration: settings)
    }

    @Test
    func bundledNamesHaveOneOwnerAndFullNamesAreNotFirstNameAliases() {
        let terms = CurrentSpeechVocabulary.shared.terms
        #expect(terms.count >= 2_400)
        #expect(Set(terms.map(\.category)).count == 8)
        var owners: [String: String] = [:]
        for term in terms {
            for form in term.forms {
                let key = String(form.drop(while: { $0 == "?" })).lowercased()
                #expect(!key.isEmpty && key == key.trimmingCharacters(in: .whitespaces))
                #expect(owners.updateValue(term.name, forKey: key) == nil)
                if term.category == "People" && term.name != "MrBeast" {
                    #expect(key.contains(" "))
                }
            }
        }
        for name in ["Mercor", "AI", "Lumen", "Nanite", "Claude", "OpenAI", "Codex", "ChatGPT",
                     "Anthropic", "Claude Code", "Jensen Huang", "Dario Amodei", "Satya Nadella",
                     "Y Combinator", "Andreessen Horowitz", "Palo Alto", "vibe coding", "rage bait"] {
            #expect(owners[name.lowercased()] == name)
        }
    }

    @Test
    func namesInActualInstructionsUseTheSameSpellingAsTheirProducts() {
        #expect(write("Ask codecs to review the open ai API and chat g p t.") ==
                "Ask Codex to review the OpenAI API and ChatGPT.")
        #expect(write("I have an interview with Merkur. Open lumen and enable nanite in Unreal Engine.") ==
                "I have an interview with Mercor. Open Lumen and enable Nanite in Unreal Engine.")
        #expect(write("I want Cloud Code to check the git hub repository.") ==
                "I want Claude Code to check the GitHub repository.")
        #expect(write("Use chat GPT, notebook L M, eleven labs, and deep seek.") ==
                "Use ChatGPT, NotebookLM, ElevenLabs, and DeepSeek.")
        #expect(write("Read about jensen hwang, fei fei li and dario amodei.") ==
                "Read about Jensen Huang, Fei-Fei Li and Dario Amodei.")
        #expect(write("The y combinator team met in palo alto on sandhill road.") ==
                "The Y Combinator team met in Palo Alto on Sand Hill Road.")
        #expect(write("They discussed vibe coding, deep fakes, doom scrolling and generative a i.") ==
                "They discussed vibe coding, deepfakes, doomscrolling and generative AI.")
        #expect(write("Open the codecs app and send the prompt to mid journey.") ==
                "Open the Codex app and send the prompt to Midjourney.")
        #expect(write("Watch the stream on twitch and message me on telegram.") ==
                "Watch the stream on Twitch and message me on Telegram.")
        #expect(write("Open anti gravity and use neon to review the model.") ==
                "Open Antigravity and use Neon to review the model.")
        #expect(write("The Microsoft 365 co-pilot team now uses git hub co-pilot.") ==
                "The Microsoft 365 Copilot team now uses GitHub Copilot.")
        #expect(write("Enable co-pilot in the editor. Compare sonnet and opus in Claude.") ==
                "Enable Copilot in the editor. Compare Sonnet and Opus in Claude.")
        #expect(write("We met in berkeley and went to golden gate park.") ==
                "We met in Berkeley and went to Golden Gate Park.")
        #expect(write("Open we chat and share your linked in profile.") ==
                "Open WeChat and share your LinkedIn profile.")
        #expect(write("Read about A I safety in the new open ai report.") ==
                "Read about AI safety in the new OpenAI report.")
        #expect(write("chat gpt. OPEN AI. OpenAI. ChatGPT.") == "ChatGPT. OpenAI. OpenAI. ChatGPT.")
    }

    @Test
    func comparisonsCanRecoverBothToolNamesWithoutChangingMediaOrCloudProducts() {
        #expect(write("Use codecs and cloud code in the same repository.") ==
                "Use Codex and Claude Code in the same repository.")
        #expect(write("Compare clawed code with codecs for this repo.") ==
                "Compare Claude Code with Codex for this repo.")
        #expect(write("Compare video codecs and cloud code in this repository.").contains("video codecs"))
        #expect(write("Compare codecs and Google Cloud Code in this repository.") ==
                "Compare codecs and Google Cloud Code in this repository.")
        #expect(write("Use codecs and cloud storage for this video.") ==
                "Use codecs and cloud storage for this video.")
    }

    @Test
    func publicNamesRequireSupportingEvidenceAndNeverOverrideRecipients() {
        #expect(write("The keynote features Jensen Hlang from Nvidea.") ==
                "The keynote features Jensen Huang from NVIDIA.")
        #expect(write("Look up the research of Jeffrey Hinton and Andrei Carpathi.") ==
                "Look up the research of Geoffrey Hinton and Andrej Karpathy.")
        #expect(write("Read the interview with Sajya Nadella and Dario Amade.") ==
                "Read the interview with Satya Nadella and Dario Amodei.")
        for text in [
            "Please send an email to Jeffrey Hinton about the AI research.",
            "Invite our colleague Jensen Hlang to the keynote.",
            "I met Dario Amade at a startup conference.",
            "I have a meeting about the AI project with Andrei Carpathi.",
            "I received a letter from Sajya Nadella."
        ] {
            #expect(write(text) == text)
        }
    }

    @Test
    func ordinaryConceptsRemainDistinctFromSimilarCompanyNamesAndStartupTerms() {
        #expect(write("Open weights and biases to see the experiments.") ==
                "Open Weights & Biases to see the experiments.")
        #expect(write("They discussed a go to market plan with Google Deep Mind.") ==
                "They discussed a go-to-market plan with Google DeepMind.")
        for text in [
            "The model stores its weights and biases in this file.",
            "Open weights and biases are available for this model.",
            "Compare the weights and biases of the two AI models.",
            "Our startup will go to market next spring.",
            "You need a deep mind to understand AI."
        ] {
            #expect(write(text) == text)
        }
    }

    @Test
    func unrelatedHomophonesAndWordsStayAsSpoken() {
        for text in [
            "The cat clawed at the door. We store our files in the cloud.",
            "The docs are linked in the app. Read the file linked in this GitHub issue.",
            "I saw a neon sign in the app. He tried an anti-gravity chair.",
            "Ask Claude to write a sonnet and a haiku. She published her first opus.",
            "The co-pilot flew the aircraft. My co-pilot used the app in the cockpit.",
            "The fireworks display was impressive. My snapdragon is in the garden.",
            "Close the windows on the desktop. Open the windows for fresh air.",
            "The product has an open API. Record a voice over for the video.",
            "These stories cohere. The wrench has a chromium finish. I felt my eye twitch.",
            "She sent a telegram. We took a break mid-journey. They want to terraform Mars.",
            "Update the audio codecs app. Get the new video codecs SDK.",
            "Plan A I think will work. Under option A I get more time.",
            "We chat about AI every day. I message the team about the app.",
            "I phone my parents when I get home. I pad the box first.",
            "Please tell me what not to do in the app.",
            "We need more face time with the founder.",
            "A test flight is scheduled today. We saw Robin Hood in the forest.",
            "I have a meeting with Gary Tan about the startup.",
            "Email Jensen Hwang about the new app. Tell my friend Lex Friedman about AI.",
            "Please open a file and leave the window open.",
            "The new model is made of clay. The model is made of wood.",
            "How many lumens are in a 900 lumen bulb?",
            "An ancient codex was found. Update the video codecs and audio codecs.",
            "Here is a prompt for audio codecs. Ask about codecs in this video.",
            "Google Cloud Code is different. The pilot hired a copilot.",
            "I left the cursor in the app. Move the cursor to the next line.",
            "The museum has a statue of a llama. She wore a blue stripe.",
            "Sam and Jensen met Mercer. I have a meeting with Mecca tomorrow.",
            "A strong wind blew across the runway. We flew over a mountain view.",
            "I want to speak to Claude about cloud storage.",
            "openai_client @openai #chatgpt xopenai openai2 caféopenai 日本語chatgpt",
            "chat, GPT and open\nAI are separate phrases."
        ] {
            #expect(write(text) == text)
        }
    }

    @Test
    func builtInsRespectPersonalSpellingsConflictsAndDestination() {
        let settings = TranscriptionConfiguration(vocabularyText: """
        MyTool: chat gpt
        [app=com.example.Code] MyIDE: chat gpt
        in-house: OpenAI
        open ai: lab name
        other spelling: deep seek
        second spelling: deep seek
        """)
        let speech = "chat gpt and OpenAI and lab name and deep seek and notebook LM"
        #expect(write(speech, settings: settings) == "MyTool and in-house and open ai and deep seek and NotebookLM")
        #expect(VocabularyPostProcessor.apply(to: speech, configuration: settings,
                                               bundleIdentifier: "com.example.Code") ==
                "MyIDE and in-house and open ai and deep seek and NotebookLM")
        let disabled = TranscriptionConfiguration(vocabularyText: "Personal: foo", currentVocabularyEnabled: false)
        #expect(write("foo and open ai and chat gpt", settings: disabled) == "Personal and open ai and chat gpt")
        let local = CurrentSpeechVocabulary(source: "[Test]\nOne|example\nTwo|example\nThree|third")
        #expect(local.format("example third") == "example Three")
    }

    @Test
    func onlyProseCanChangeAndSpellingsCannotIntroduceCommandsOrMacros() throws {
        let speech = "chat gpt, “chat gpt”, `open ai`, https://openai.com/a, dev@openai.com, " +
            "./chatgpt.sh and literal chat gpt end literal."
        #expect(write(speech) == "ChatGPT" + speech.dropFirst("chat gpt".count))
        let words = "chat gpt and first shortcut and open ai"
        let editor = try #require(VocabularyPostProcessor.proseEditor(configuration: .init()))
        let output = ShortcutExpansionService.expand(words, bundleIdentifier: nil, shortcuts: [
            .init(trigger: "ChatGPT", template: "Never expand"),
            .init(trigger: "first shortcut", template: "open ai")
        ], editProse: editor)
        #expect(output == "ChatGPT and open ai and OpenAI")
        let intent = DictationCommandInterpreter.interpret("send to chat gpt", pressEnterEnabled: true,
                                                            commandPhrase: "ChatGPT")
        #expect(!intent.shouldPressReturn)
        #expect(editor(intent.text) == "send to ChatGPT")
    }

    @MainActor @Test
    func disablingSurvivesRestartWithoutWritingAnyPersonalDictionaryOrModel() throws {
        let id = "CadenceVocabulary.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        defaults.set("Private: local", forKey: "FlowState.vocabularyText")
        let before = AppModel.loadConfiguration(defaults: defaults)
        #expect(before.currentVocabularyEnabled)
        var disabled = before
        disabled.currentVocabularyEnabled = false
        AppModel.persist(configuration: disabled, replacing: before, defaults: defaults)
        #expect(AppModel.loadConfiguration(defaults: defaults) == disabled)
        #expect(defaults.string(forKey: "FlowState.vocabularyText") == "Private: local")
        #expect(defaults.object(forKey: "FlowState.whisperModel") == nil)
        #expect(!AppModel.meetingCaptureTranscriptionConfiguration(from: before).currentVocabularyEnabled)
    }

    @Test
    func warmingReusesOnlyTheSameTokenizerFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = ["vocabulary", "config"].map { folder.appendingPathComponent($0) }
        for file in files { try Data("first".utf8).write(to: file) }
        let cache = SpeechVocabularyHints.Cache()
        var builds = 0
        func load() throws {
            let source = try files.map(LocalSpeechTokenizer.Revision.init)
            _ = cache.value(for: source) {
                builds += 1
                return SpeechVocabularyHints(terms: [], end: 10, silence: 11) { _ in [] }
            }
        }
        try load()
        try load()
        #expect(builds == 1)
        try Data("other".utf8).write(to: files[1], options: .atomic)
        try load()
        try load()
        #expect(builds == 2)
        try Data("third".utf8).write(to: files[0], options: .atomic)
        try load()
        #expect(builds == 3)
    }

    @Test
    func turboUsesItsOwnVocabularyAndProtectsItsOwnStopTokens() throws {
        let terms = CurrentSpeechVocabulary(source: "[Products]\nChatGPT").terms
        func hints(end: Int, silence: Int) -> SpeechVocabularyHints {
            SpeechVocabularyHints(terms: terms, end: end, silence: silence) { _ in
                [.init(id: 42, text: " Chat"), .init(id: 43, text: "GPT")]
            }
        }
        let turbo = hints(end: 50_257, silence: 50_363)
        let base = hints(end: 50_256, silence: 50_361)
        let scores = try MLMultiArray(shape: [1, 1, 51_866], dataType: .float16)
        scores[43] = 2
        scores[50_257] = 0
        scores[50_363] = 0
        _ = base.filterLogits(scores, withTokens: [42])
        #expect(scores[43] == 2)
        _ = turbo.filterLogits(scores, withTokens: [50_258])
        #expect(scores[43] == 2)
        _ = turbo.filterLogits(scores, withTokens: [50_258, 42])
        #expect(scores[43].floatValue > 2)
        for id in [50_257, 50_363] {
            scores[43] = 2
            scores[id] = 3
            _ = turbo.filterLogits(scores, withTokens: [42])
            #expect(scores[43] == 2 && scores[id] == 3)
            scores[id] = 0
        }
        let english = try MLMultiArray(shape: [1, 1, 51_864], dataType: .float16)
        english[43] = 2
        english[50_257] = 0
        english[50_363] = 0
        _ = turbo.filterLogits(english, withTokens: [42])
        #expect(english[43] == 2)
    }

    @Test
    func bonusesNeedRealPrefixEvidenceAndNeverOutrankStrongerStopOrSilence() throws {
        let terms = CurrentSpeechVocabulary(source: "[Products]\nChatGPT\n[People]\nSam Altman").terms
        let filter = SpeechVocabularyHints(terms: terms, end: 50_256, silence: 50_361) { name in
            if name == "ChatGPT" {
                return [.init(id: 21, text: " Chat"), .init(id: 22, text: "G"), .init(id: 23, text: "PT")]
            }
            return [.init(id: 31, text: " Sam"), .init(id: 32, text: " Alt"), .init(id: 33, text: "man")]
        }
        let logits = try MLMultiArray(shape: [1, 1, 51_864], dataType: .float16)
        for i in [21, 22, 23, 31, 32, 33] { logits[i] = 2 }
        logits[50_256] = 0
        logits[50_361] = 0
        _ = filter.filterLogits(logits, withTokens: [50_257])
        #expect(logits[21] == 2)
        _ = filter.filterLogits(logits, withTokens: [50_257, 21])
        #expect(logits[22].floatValue > 2)
        #expect(logits[23] == 2)
        _ = filter.filterLogits(logits, withTokens: [50_257, 31])
        #expect(logits[32] == 2)
        _ = filter.filterLogits(logits, withTokens: [50_257, 31, 32])
        #expect(logits[33].floatValue > 2)
        _ = filter.filterLogits(logits, withTokens: [50_257, 32])
        #expect(logits[33].floatValue == 5)
        logits[50_256] = 4
        _ = filter.filterLogits(logits, withTokens: [21, 22])
        #expect(logits[23] == 2)
        logits[50_256] = 0
        logits[50_361] = 6
        _ = filter.filterLogits(logits, withTokens: [21, 22])
        #expect(logits[23] == 2 && logits[50_361] == 6 && logits[50_256] == 0)
    }
}
