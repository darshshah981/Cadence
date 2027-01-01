import Foundation
import OSLog
@preconcurrency import WhisperKit

private let whisperKitLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Cadence",
    category: "WhisperKit"
)

struct SpeechModelSetupError: LocalizedError {
    let model: WhisperModelOption
    var errorDescription: String? {
        "Set up \(model.recognitionModel.displayName) in Settings → Dictation → Writing Style before recording. Check the local files or choose Download."
    }
}

// WhisperKit 0.18 can ask the Hub for a tokenizer even with download=false.
// Match its local lookup order, then retain the one verified local parse.
// A corrupt higher-priority file must block fallback.
private final class CachedSpeechPipeline: WhisperKit {
    static func tokenizerDirectory(_ variant: String, base: URL, folder: URL) -> URL? {
        let relative = "models/openai/whisper-\(variant)"
        let locations = [base.appendingPathComponent(relative), base, folder, folder.appendingPathComponent(relative)]
        return locations.first {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("tokenizer.json").path)
        }
    }

    override func loadTokenizerIfNeeded() async throws {
        guard tokenizer == nil else { return }
        guard let base = tokenizerFolder, let folder = modelFolder,
              let vocabulary = textDecoder.logitsSize, let width = audioEncoder.embedSize else {
            throw WhisperEngineError.contextInitializationFailed
        }
        let model: WhisperModelOption
        switch (vocabulary, width) {
        case (51864, 384): model = .tinyEnglish
        case (51864, 512): model = .baseEnglish
        case (51864, 768): model = .smallEnglish
        case (51866, _): model = .largeV3
        default: throw WhisperEngineError.contextInitializationFailed
        }
        guard let local = Self.tokenizerDirectory(model.shortLabel, base: base, folder: folder) else {
            throw SpeechModelSetupError(model: model)
        }
        try Task.checkCancellation()
        let localTokenizer = try await LocalSpeechTokenizer.load(folder: local, model: model)
        try Task.checkCancellation()
        textDecoder.isModelMultilingual = vocabulary != 51864
        // WhisperKit synchronizes the decoder in the tokenizer setter.
        tokenizer = localTokenizer
    }
}

final actor WhisperKitTranscriptionEngine: TranscriptionEngine {
    private static let modelStoreDirectoryName = "WhisperKit"
    private static let fastTokenLimit = 192

    private var configuration = TranscriptionConfiguration()
    private var pipeline: WhisperKit?
    private var loadedModelName: String?
    private var captureLoad: Task<Void, Never>?
    private var prepareTask: Task<WhisperKit, Error>?
    private var preparationID = UUID()
    private var preparingModelName: String?
    enum Startup: Sendable {
        case standard, dictation, liveMeeting, savedMeeting

        var optimizationDelay: Duration? {
            switch self {
            case .dictation: return .seconds(2)
            // A short take should finish without scheduling new compiler work.
            case .liveMeeting: return .seconds(15)
            case .standard, .savedMeeting: return nil
            }
        }
    }
    private let startup: Startup
    nonisolated var supportsMeetingHandoff: Bool { startup == .liveMeeting }
    private var accelerationTask: Task<Void, Never>?
    private var pendingAcceleration: WhisperKit?
    private var samples = [Float]()
    private var sessionID = UUID()
    // Close input before the first suspension of finish or cancellation.
    // sessionID distinguishes a retired owner from its replacement.
    private var acceptingAudio = false
    private struct EarlyDecode {
        let id = UUID()
        let audio: [Float]
        let inputCount: Int
        let leadingFrames: Int
        let configuration: TranscriptionConfiguration
        let task: Task<String, Error>

        func covers(_ samples: [Float], settings: TranscriptionConfiguration) -> Bool {
            configuration == settings && TranscriptionAudioPreprocessor.preservesTrimmedInput(
                samples, originalCount: inputCount, retainedEnd: leadingFrames + audio.count
            )
        }
    }
    private var earlyDecode: EarlyDecode?
    private var decoderBusy = false
    private var decoderWaiters: [CheckedContinuation<Void, Never>] = []
    private let injectedDecode: (@Sendable ([Float]) async throws -> String)?

    // Dictation schedules its own visible previews. Compose can start the
    // same decode without publishing partial instructions or provider input.
    private let isComposeEngine: Bool
    private var spokenInput: Bool { !includeAudioWindows && (startup == .dictation || isComposeEngine) }
    private var pauses = TranscriptionAudioPreprocessor.PauseTracker()
    private var lastPauseAttempt: Int?
    private var lastExcerptEnd: Int?
    private let includeAudioWindows: Bool
    private let modelStoreOverride: URL?
    private struct DecodeResult: Sendable {
        let text: String
        var chunks: [(text: String, seek: Double?)] = []
    }

    init(includeAudioWindows: Bool = false, isComposeEngine: Bool = false, startup: Startup = .standard,
         modelStoreOverride: URL? = nil,
         decode: (@Sendable ([Float]) async throws -> String)? = nil) {
        self.isComposeEngine = isComposeEngine
        self.startup = startup
        self.includeAudioWindows = includeAudioWindows || startup == .liveMeeting || startup == .savedMeeting
        self.modelStoreOverride = modelStoreOverride
        injectedDecode = decode
    }

    deinit {
        accelerationTask?.cancel()
        captureLoad?.cancel()
        prepareTask?.cancel()
    }

    #if DEBUG
    // The offline first-use probe holds a recording across compilation. It
    // observes the swap boundary without exposing a model or captured audio.
    var hasDeferredAcceleration: Bool { pendingAcceleration != nil }
    #endif

    func updateConfiguration(_ configuration: TranscriptionConfiguration) async throws {
        let nextModelName = Self.modelName(for: configuration.model)
        if Self.modelName(for: self.configuration.model) != nextModelName {
            cancelCaptureLoad()
            accelerationTask?.cancel()
            accelerationTask = nil
            pendingAcceleration = nil
            preparationID = UUID()
        }
        if loadedModelName != nil, loadedModelName != nextModelName {
            pipeline = nil
            loadedModelName = nil
        }

        if let preparingModelName, preparingModelName != nextModelName {
            prepareTask?.cancel()
            prepareTask = nil
            self.preparingModelName = nil
        }

        // Only retain settings used by audio preparation, recognition and
        // preview scheduling. A text edit must neither invalidate an exact
        // audio match nor cancel an in-flight final decode. Personal words
        // and command phrases stay with the caller that applies them.
        self.configuration = TranscriptionConfiguration(
            model: configuration.model,
            decodingMode: configuration.decodingMode,
            trimSilence: configuration.trimSilence,
            normalizeAudio: configuration.normalizeAudio,
            livePreviewEnabled: configuration.livePreviewEnabled
        )
    }

    func isPrepared() async -> Bool {
        injectedDecode != nil || (pipeline != nil && loadedModelName == Self.modelName(for: configuration.model))
    }

    private static func load(_ modelName: String, base downloadBase: URL, folder: URL?,
                             compute: ModelComputeOptions = ModelComputeOptions()) async throws -> WhisperKit {
        try Task.checkCancellation()
        let config = WhisperKitConfig(
            model: modelName,
            downloadBase: downloadBase,
            modelFolder: folder?.path,
            computeOptions: compute,
            verbose: false,
            logLevel: .error,
            prewarm: false,
            load: true,
            download: folder == nil,
            useBackgroundDownloadSession: false
        )
        if folder != nil { return try await CachedSpeechPipeline(config) }
        return try await WhisperKit(config)
    }

    // Core ML serializes specialization inside the process. Racing another
    // device against an already compiling Neural Engine program still waits
    // for that program. Load a usable local pipeline first, then optimize it.
    private static func initialCompute(for model: WhisperModelOption) -> ModelComputeOptions {
        #if arch(arm64)
        if model.recognitionModel == .largeV3 {
            return ModelComputeOptions(audioEncoderCompute: .cpuAndGPU, textDecoderCompute: .cpuAndGPU)
        }
        return ModelComputeOptions(melCompute: .cpuOnly, audioEncoderCompute: .cpuOnly,
                                   textDecoderCompute: .cpuOnly)
        #else
        return ModelComputeOptions()
        #endif
    }

    private func optimizeWhenUseful(_ name: String, owner: UUID, base: URL, folder: URL) {
        #if arch(arm64)
        guard let delay = startup.optimizationDelay, accelerationTask == nil else { return }
        // A failed optimization leaves the working recognizer intact. No
        // second copy is retained after the next recording boundary.
        accelerationTask = Task.detached(priority: .utility) { [weak self] in
            do {
                try await Task.sleep(for: delay)
                let model = try await Self.load(name, base: base, folder: folder)
                try Task.checkCancellation()
                await self?.acceptOptimization(model, owner: owner, name: name)
            } catch {
                // No model download or background retry.
            }
        }
        #endif
    }

    private func acceptOptimization(_ model: WhisperKit, owner: UUID, name: String) {
        guard preparationID == owner, loadedModelName == name else { return }
        accelerationTask = nil
        pendingAcceleration = model
        adoptOptimizationIfIdle()
    }

    private func adoptOptimizationIfIdle() {
        guard let pendingAcceleration, !acceptingAudio, !decoderBusy, samples.isEmpty else { return }
        pipeline = pendingAcceleration
        self.pendingAcceleration = nil
    }

    /// Only the explicit Download action passes a nil folder to WhisperKit.
    /// This operation owns no samples and never changes the selected model.
    func installSpeechModel(_ model: WhisperModelOption) async throws {
        try Task.checkCancellation()
        let base = try Self.modelStoreDirectory(override: modelStoreOverride)
        let name = Self.modelName(for: model)
        let installed = try await Self.load(name, base: base, folder: nil)
        try Task.checkCancellation()
        guard Self.localSpeechFolder(for: model, in: base) != nil else {
            throw SpeechModelSetupError(model: model)
        }
        if Self.modelName(for: configuration.model) == name, pipeline == nil, prepareTask == nil {
            pipeline = installed
            loadedModelName = name
        }
    }

    static func hasLocalFiles(for model: WhisperModelOption) async -> Bool {
        guard let base = try? modelStoreDirectory(create: false) else { return false }
        return localSpeechFolder(for: model, in: base) != nil
    }

    /// Capture can only warm an existing local model.
    private func beginCaptureLoad() {
        guard isComposeEngine, !includeAudioWindows, injectedDecode == nil,
              pipeline == nil, prepareTask == nil, captureLoad == nil else { return }
        let model = configuration.model
        let owner = sessionID
        captureLoad = Task.detached(priority: .utility) { [weak self, modelStoreOverride] in
            guard !Task.isCancelled, let base = try? Self.modelStoreDirectory(create: false, override: modelStoreOverride),
                  let folder = Self.localSpeechFolder(for: model, in: base),
                  let loaded = try? await Self.load(Self.modelName(for: model), base: base, folder: folder),
                  !Task.isCancelled else { return }
            await self?.acceptCaptureLoad(loaded, model: model, owner: owner)
        }
    }

    private func acceptCaptureLoad(_ loaded: WhisperKit, model: WhisperModelOption, owner: UUID) {
        guard !Task.isCancelled, sessionID == owner, pipeline == nil,
              Self.modelName(for: model) == Self.modelName(for: configuration.model) else { return }
        pipeline = loaded
        loadedModelName = Self.modelName(for: model)
    }

    private func cancelCaptureLoad() {
        captureLoad?.cancel()
        captureLoad = nil
    }

    func prepare() async throws {
        guard injectedDecode == nil else { return }
        if let captureLoad {
            let owner = sessionID
            let model = configuration.model
            await captureLoad.value
            guard owner == sessionID, configuration.model == model else { throw CancellationError() }
        }
        let modelName = Self.modelName(for: configuration.model)
        if pipeline != nil, loadedModelName == modelName {
            return
        }

        if let prepareTask, preparingModelName == modelName {
            let owner = preparationID
            let prepared = try await prepareTask.value
            guard owner == preparationID else { throw CancellationError() }
            if pipeline == nil {
                pipeline = prepared
                loadedModelName = modelName
            }
            return
        }

        let startedAt = Date()
        let model = configuration.model
        let downloadBase = try Self.modelStoreDirectory(create: false, override: modelStoreOverride)
        guard let local = Self.localSpeechFolder(for: model, in: downloadBase) else {
            throw SpeechModelSetupError(model: model)
        }
        let owner = UUID()
        preparationID = owner
        let compute = startup == .standard ? ModelComputeOptions() : Self.initialCompute(for: model)
        let task = Task {
            do {
                return try await Self.load(modelName, base: downloadBase, folder: local, compute: compute)
            } catch is CancellationError { throw CancellationError() }
            catch { throw SpeechModelSetupError(model: model) }
        }
        prepareTask = task
        preparingModelName = modelName
        defer {
            if preparationID == owner {
                prepareTask = nil
                preparingModelName = nil
            }
        }
        let prepared = try await task.value
        guard owner == preparationID else { throw CancellationError() }
        pipeline = prepared
        loadedModelName = modelName
        optimizeWhenUseful(modelName, owner: owner, base: downloadBase, folder: local)
        whisperKitLogger.info(
            "Cadence timing whisperKitPrepare model=\(modelName, privacy: .public) elapsed=\(Self.formatSeconds(Date().timeIntervalSince(startedAt)), privacy: .public)s"
        )
    }

    private static func localSpeechFolder(for model: WhisperModelOption, in root: URL) -> URL? {
        guard let folder = cachedModelFolder(for: model, in: root),
              CachedSpeechPipeline.tokenizerDirectory(model.recognitionModel.shortLabel,
                                                      base: root, folder: folder) != nil else { return nil }
        return folder
    }

    static func cachedModelFolder(for model: WhisperModelOption, in root: URL) -> URL? {
        let folder = root.appendingPathComponent("models/argmaxinc/whisperkit-coreml")
            .appendingPathComponent(modelName(for: model))
        let files = ["config.json", "generation_config.json"] +
            ["AudioEncoder", "TextDecoder", "MelSpectrogram"].flatMap {
                ["\($0).mlmodelc/coremldata.bin", "\($0).mlmodelc/weights/weight.bin"]
            }
        for file in files {
            let url = folder.appendingPathComponent(file)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isReadableKey]),
                  values.isRegularFile == true, values.isReadable == true, (values.fileSize ?? 0) > 0 else { return nil }
        }
        return folder
    }

    func startSession() async throws {
        let previous = retireSession()
        let owner = sessionID
        _ = await previous?.result
        try Task.checkCancellation()
        guard owner == sessionID else { throw CancellationError() }
        if injectedDecode == nil, pipeline == nil {
            let base = try Self.modelStoreDirectory(create: false, override: modelStoreOverride)
            guard Self.localSpeechFolder(for: configuration.model, in: base) != nil else {
                throw SpeechModelSetupError(model: configuration.model)
            }
        }
        acceptingAudio = true
    }

    func appendAudio(_ chunk: AudioChunk) async {
        guard acceptingAudio, !Task.isCancelled, !chunk.samples.isEmpty else { return }
        appendSamples(chunk)
        considerPause()
    }

    // The batch is already available. A pause in its middle is obsolete
    // when a later queued callback contains the speaker's correction.
    func appendQueuedAudio(_ chunks: [AudioChunk]) async {
        guard acceptingAudio else { return }
        let originalCount = samples.count
        for chunk in chunks where !chunk.samples.isEmpty {
            guard !Task.isCancelled else { return }
            appendSamples(chunk)
        }
        if samples.count > originalCount { considerPause() }
    }

    private func appendSamples(_ chunk: AudioChunk) {
        if samples.isEmpty { beginCaptureLoad() }
        samples.append(contentsOf: chunk.samples)
    }

    private func considerPause() {
        let rate = Int(WhisperKit.sampleRate)
        guard isComposeEngine, configuration.livePreviewEnabled, configuration.trimSilence,
              !includeAudioWindows, samples.count <= rate * 30,
              injectedDecode != nil || pipeline != nil else { return }
        pauses.advance(in: samples)
        // Schedule at most once per captured pause and keep the five-second
        // work budget. A backlog may already contain resumed speech.
        guard let gap = pauses.trailingPause, samples.count >= rate / 2,
              lastPauseAttempt.map({ gap.lowerBound >= $0 && samples.count - $0 >= rate * 5 }) ?? true
        else { return }
        if beginEarlyDecode() != nil { lastPauseAttempt = samples.count }
    }

    func previewTranscript() async -> PreviewTranscript? {
        guard acceptingAudio else { return nil }
        if samples.count > Int(WhisperKit.sampleRate) * 30 {
            return await previewRecentSpeech()
        }
        let owner = sessionID
        guard let candidate = beginEarlyDecode(),
              let text = try? await candidate.task.value, !text.isEmpty,
              !Task.isCancelled, acceptingAudio, sessionID == owner, earlyDecode?.id == candidate.id,
              configuration == candidate.configuration else { return nil }
        return PreviewTranscript(confirmedText: "", unconfirmedText: Self.normalizeWhitespace(in: text),
                                 hypothesisID: candidate.id)
    }

    /// Display only. Excerpts are never placed in earlyDecode, even if all
    /// preceding audio was quiet. Finalization always has the full buffer.
    private func previewRecentSpeech() async -> PreviewTranscript? {
        guard configuration.livePreviewEnabled, !isComposeEngine, !includeAudioWindows,
              !decoderBusy, !Task.isCancelled, injectedDecode != nil || pipeline != nil else { return nil }
        let rate = Int(WhisperKit.sampleRate)
        let end = samples.count
        if let prior = lastExcerptEnd ?? earlyDecode?.inputCount, end - prior < rate * 5 { return nil }
        lastExcerptEnd = end
        earlyDecode?.task.cancel()
        earlyDecode = nil
        let owner = sessionID
        let settings = configuration
        // A bounded copy avoids retaining the growing capture buffer while
        // the decoder is suspended. Never splice a partial word into the draft.
        let recent = Array(samples.suffix(rate * 12))
        let audio = TranscriptionAudioPreprocessor.preprocess(recent, configuration: settings)
        guard !audio.isEmpty, let result = try? await decode(audio, settings: settings),
              !Task.isCancelled, acceptingAudio, sessionID == owner, lastExcerptEnd == end,
              configuration == settings else { return nil }
        let text = Self.normalizeWhitespace(in: result.text)
        guard !text.isEmpty else { return nil }
        return PreviewTranscript(confirmedText: "", unconfirmedText: text, isExcerpt: true)
    }

    private func beginEarlyDecode() -> EarlyDecode? {
        // Never start a model download or repeatedly decode an unbounded
        // recording for an optional preview. Decode only on a warm pipeline.
        let rate = Int(WhisperKit.sampleRate)
        guard configuration.livePreviewEnabled, !includeAudioWindows,
              (rate / 2...rate * 30).contains(samples.count),
              injectedDecode != nil || pipeline != nil, !Task.isCancelled else { return nil }
        // Beyond twelve seconds, allow at most one pass per five seconds
        // of new audio. Never substitute a tail-only decode for the full clip.
        if samples.count > rate * 12, let existing = earlyDecode,
           existing.configuration == configuration, samples.count != existing.inputCount,
           samples.count - existing.inputCount < rate * 5 { return nil }
        if let existing = earlyDecode, existing.covers(samples, settings: configuration) { return existing }
        let (audio, leadingFrames) = TranscriptionAudioPreprocessor.preprocessWithOffset(
            samples, configuration: configuration, preserveOpening: spokenInput
        )
        guard !audio.isEmpty else { return nil }
        let candidate: EarlyDecode
        if let existing = earlyDecode, existing.configuration == configuration, existing.audio == audio {
            candidate = existing
        } else {
            let settings = configuration
            let previous = earlyDecode?.task
            previous?.cancel()
            let task = Task { [weak self] () throws -> String in
                // WhisperKit owns mutable decode state. Never overlap passes.
                _ = await previous?.result
                try Task.checkCancellation()
                guard let self else { throw CancellationError() }
                return try await self.decode(audio, settings: settings).text
            }
            candidate = EarlyDecode(audio: audio, inputCount: samples.count, leadingFrames: leadingFrames,
                                    configuration: settings, task: task)
            earlyDecode = candidate
        }
        return candidate
    }

    /// Drop only complete decoder annotations. Preserve actual words like
    /// "you", "music" and "silence", and any literal embedded in a sentence.
    static func spokenText(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, "[(♪♫".contains(first) else { return trimmed }
        let marker = #"(?:blank[_ ]audio|no[_ ]speech|silence|inaudible|music(?: playing)?|background noise|noise|static|buzzing|humming|chimes?|chiming|sighs?|applause|laughter|water (?:splashing|running))"#
        let pattern = #"^(?:(?:\["# + marker + #"\]|\("# + marker + #"\)|[♪♫])[\s.!]*)+$"#
        return trimmed.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil ? "" : trimmed
    }

    private func decode(
        _ audio: [Float], settings: TranscriptionConfiguration, savedMeeting: Bool = false
    ) async throws -> DecodeResult {
        // Actors can accept a new session while the previous model call is
        // suspended. Only one pass may touch the mutable decoder at a time.
        let owner = sessionID
        if decoderBusy {
            await withCheckedContinuation { decoderWaiters.append($0) }
        } else {
            decoderBusy = true
        }
        defer {
            if decoderWaiters.isEmpty {
                decoderBusy = false
                adoptOptimizationIfIdle()
            } else {
                decoderWaiters.removeFirst().resume()
            }
        }
        try Task.checkCancellation()
        guard owner == sessionID, settings == configuration else { throw CancellationError() }
        if let injectedDecode {
            let text = try await injectedDecode(audio)
            return DecodeResult(text: spokenInput ? Self.spokenText(text) : text)
        }
        guard let pipeline, loadedModelName == Self.modelName(for: settings.model) else {
            throw WhisperEngineError.contextInitializationFailed
        }
        var options = Self.decodeOptions(for: settings, sampleCount: audio.count)
        // Keep the original token sequence. Alignment is optional metadata
        // for the saved CAF only. Live rolling windows never pay this cost.
        options.wordTimestamps = savedMeeting && includeAudioWindows && audio.count >= 8 * WhisperKit.sampleRate
        let results: [TranscriptionResult]
        do {
            results = try await pipeline.transcribe(audioArray: audio, decodeOptions: options)
        } catch WhisperError.segmentingFailed where options.wordTimestamps {
            try Task.checkCancellation()
            guard owner == sessionID, settings == configuration else { throw CancellationError() }
            options.wordTimestamps = false
            results = try await pipeline.transcribe(audioArray: audio, decodeOptions: options)
        }
        try Task.checkCancellation()
        guard owner == sessionID, settings == configuration else { throw CancellationError() }
        let decodedText = results.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let text = spokenInput ? Self.spokenText(decodedText) : decodedText
        guard includeAudioWindows, results.count > 1 || options.wordTimestamps else { return DecodeResult(text: text) }
        var chunks = [(text: String, seek: Double?)]()
        for (index, result) in results.enumerated() {
            try Task.checkCancellation()
            let seek = result.seekTime.map(Double.init) ?? (results.count == 1 ? 0 : nil)
            let next = index + 1
            let limit = next < results.count ? results[next].seekTime.map(Double.init)
                : Double(audio.count) / Double(WhisperKit.sampleRate)
            guard options.wordTimestamps, let seek, let limit else {
                chunks.append((result.text, seek))
                continue
            }
            chunks += TranscriptAudioWindow.separatedByPauses(
                text: result.text, start: seek, end: limit,
                words: result.allWords.map {
                    .init(text: $0.word, start: Double($0.start), end: Double($0.end), probability: $0.probability)
                }, audio: audio)
        }
        return DecodeResult(text: text, chunks: chunks)
    }

    func finishSession(metrics: AudioCaptureSessionMetrics) async throws -> FinalTranscript {
        try await finishSession(metrics: metrics, savedMeeting: false)
    }

    func finishSession(metrics: AudioCaptureSessionMetrics, savedMeeting: Bool) async throws -> FinalTranscript {
        guard acceptingAudio else { throw WhisperEngineError.emptyAudio }
        acceptingAudio = false
        let owner = sessionID
        let settings = configuration
        let candidate = earlyDecode
        lastExcerptEnd = nil
        // Keep the task reachable from cancelSession while awaiting it.
        defer {
            if sessionID == owner {
                earlyDecode?.task.cancel()
                earlyDecode = nil
                samples.removeAll(keepingCapacity: true)
                adoptOptimizationIfIdle()
            }
        }
        try Task.checkCancellation()
        guard !samples.isEmpty, metrics.speechDetected else {
            cancelCaptureLoad()
            candidate?.task.cancel()
            _ = await candidate?.task.result
            throw WhisperEngineError.emptyAudio
        }
        if !(await isPrepared()) {
            guard sessionID == owner, configuration == settings else { throw CancellationError() }
            try await prepare()
        }
        try Task.checkCancellation()
        guard sessionID == owner, configuration == settings else { throw CancellationError() }
        let finishStartedAt = Date()
        let inputSampleCount = samples.count
        let speechDuration = metrics.sampleRate > 0
            ? Double(metrics.speechFrameCount) / metrics.sampleRate
            : metrics.duration

        let preprocessStartedAt = Date()
        let processedSamples: [Float]
        let leadingFrames: Int
        let unchangedInput: Bool
        if let candidate, candidate.covers(samples, settings: configuration) {
            unchangedInput = true
            processedSamples = candidate.audio
            leadingFrames = candidate.leadingFrames
        } else {
            unchangedInput = false
            (processedSamples, leadingFrames) = TranscriptionAudioPreprocessor.preprocessWithOffset(
                samples, configuration: configuration, preserveOpening: spokenInput
            )
        }
        let preprocessElapsed = Date().timeIntervalSince(preprocessStartedAt)
        guard !processedSamples.isEmpty else {
            throw WhisperEngineError.emptyAudio
        }

        let decodeStartedAt = Date()
        // Reuse requires equality of the complete decoder input, including
        // normalization and trim padding. Even one extra spoken frame forces
        // a fresh pass. A failed preview never prevents the normal final pass.
        let decoded: DecodeResult
        let reused: Bool
        if let candidate, candidate.configuration == settings, settings.livePreviewEnabled,
           unchangedInput || candidate.audio == processedSamples,
           let result = try? await candidate.task.value, !result.isEmpty {
            decoded = DecodeResult(text: result)
            reused = true
        } else {
            candidate?.task.cancel()
            _ = await candidate?.task.result
            guard sessionID == owner else { throw CancellationError() }
            decoded = try await decode(processedSamples, settings: settings, savedMeeting: savedMeeting)
            reused = false
        }
        try Task.checkCancellation()
        guard sessionID == owner, configuration == settings else { throw CancellationError() }
        let text = decoded.text
        let decodeElapsed = Date().timeIntervalSince(decodeStartedAt)

        guard !text.isEmpty else {
            whisperKitLogger.error(
                "Cadence timing whisperKitFinal failed audio=\(Self.formatSeconds(metrics.duration), privacy: .public)s speech=\(Self.formatSeconds(speechDuration), privacy: .public)s samples=\(inputSampleCount, privacy: .public) processed=\(processedSamples.count, privacy: .public) preprocess=\(Self.formatSeconds(preprocessElapsed), privacy: .public)s decode=\(Self.formatSeconds(decodeElapsed), privacy: .public)s"
            )
            throw WhisperEngineError.noTranscript
        }

        let cleaned = Self.normalizeWhitespace(in: text)
        whisperKitLogger.info(
            "Cadence timing whisperKitFinal audio=\(Self.formatSeconds(metrics.duration), privacy: .public)s speech=\(Self.formatSeconds(speechDuration), privacy: .public)s samples=\(inputSampleCount, privacy: .public) processed=\(processedSamples.count, privacy: .public) preprocess=\(Self.formatSeconds(preprocessElapsed), privacy: .public)s decode=\(Self.formatSeconds(decodeElapsed), privacy: .public)s total=\(Self.formatSeconds(Date().timeIntervalSince(finishStartedAt)), privacy: .public)s model=\(Self.modelName(for: self.configuration.model), privacy: .public) mode=\(self.configuration.decodingMode.rawValue, privacy: .public)"
        )

        let windows = includeAudioWindows && metrics.sampleRate == Double(WhisperKit.sampleRate)
            ? TranscriptAudioWindow.index(chunks: decoded.chunks, cleaned: cleaned, leadingFrames: leadingFrames,
                                          processedFrames: processedSamples.count, sampleRate: metrics.sampleRate)
            : nil
        return FinalTranscript(rawText: text, cleanedText: cleaned, duration: metrics.duration,
                               reusedPreview: reused, audioWindows: windows)
    }

    func cancelSession() async {
        let previous = retireSession()
        _ = await previous?.result
    }

    private func retireSession() -> Task<String, Error>? {
        acceptingAudio = false
        sessionID = UUID()
        cancelCaptureLoad()
        pauses = .init()
        lastPauseAttempt = nil
        lastExcerptEnd = nil
        let previous = earlyDecode?.task
        earlyDecode = nil
        previous?.cancel()
        samples.removeAll(keepingCapacity: true)
        adoptOptimizationIfIdle()
        return previous
    }

    func statusSummary() async -> String {
        let modelName = Self.modelName(for: configuration.model)
        if let pipeline {
            return "WhisperKit \(Self.displayModelName(for: configuration.model)) \(pipeline.modelState.description.lowercased())"
        }

        if let base = try? Self.modelStoreDirectory(create: false, override: modelStoreOverride),
           Self.localSpeechFolder(for: configuration.model, in: base) == nil {
            return "Speech model unavailable · Set up \(configuration.model.recognitionModel.displayName) in Settings"
        }
        return "WhisperKit \(Self.displayModelName(for: configuration.model)) ready to load (\(modelName))"
    }

    nonisolated static func decodeOptions(
        for configuration: TranscriptionConfiguration,
        sampleCount: Int
    ) -> DecodingOptions {
        DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: "en",
            temperature: 0,
            temperatureIncrementOnFallback: configuration.decodingMode == .beamSearch ? 0.2 : 0,
            temperatureFallbackCount: configuration.decodingMode == .beamSearch ? 2 : 0,
            sampleLength: Self.fastTokenLimit,
            topK: configuration.decodingMode == .beamSearch ? 5 : 1,
            usePrefillPrompt: true,
            usePrefillCache: true,
            skipSpecialTokens: true,
            withoutTimestamps: true,
            wordTimestamps: false,
            // WhisperKit skips decoding when the entire clip fits within its
            // trailing-window cutoff (1 second by default). A captured word can
            // be shorter than that, especially after silence trimming. Keep the
            // normal trailing guard for longer clips, but decode short input.
            windowClipTime: sampleCount <= Int(WhisperKit.sampleRate) ? 0 : 1,
            suppressBlank: true,
            compressionRatioThreshold: 2.4,
            logProbThreshold: -1.0,
            firstTokenLogProbThreshold: -1.5,
            noSpeechThreshold: 0.6,
            concurrentWorkerCount: 2,
            chunkingStrategy: .vad
        )
    }

    private static func modelName(for model: WhisperModelOption) -> String {
        switch model {
        case .tinyEnglish:
            return "openai_whisper-tiny.en"
        case .baseEnglish:
            return "openai_whisper-base.en"
        case .smallEnglish:
            return "openai_whisper-small.en"
        case .mediumEnglish:
            return "openai_whisper-small.en"
        case .largeV3:
            return "openai_whisper-large-v3-v20240930_626MB"
        }
    }

    private static func displayModelName(for model: WhisperModelOption) -> String {
        switch model {
        case .mediumEnglish:
            return "small.en"
        case .largeV3:
            return "large-v3"
        default:
            return model.shortLabel
        }
    }

    private static func modelStoreDirectory(create: Bool = true, override: URL? = nil) throws -> URL {
        if let override {
            if create { try FileManager.default.createDirectory(at: override, withIntermediateDirectories: true) }
            return override
        }
        let applicationSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: create
        )
        let directory = applicationSupport
            .appendingPathComponent("Cadence", isDirectory: true)
            .appendingPathComponent(modelStoreDirectoryName, isDirectory: true)

        if create { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        return directory
    }

    private static func normalizeWhitespace(in text: String) -> String {
        text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func formatSeconds(_ seconds: TimeInterval) -> String {
        String(format: "%.3f", seconds)
    }
}
