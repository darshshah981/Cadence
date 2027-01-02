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
    override func runTranscribeTask(
        audioArray: [Float], decodeOptions: DecodingOptions? = nil,
        callback: TranscriptionCallback = nil, segmentCallback: SegmentDiscoveryCallback? = nil
    ) async throws -> [TranscriptionResult] {
        try Task.checkCancellation()
        if decodeOptions?.wordTimestamps == false,
           let ready = PreparedSpeechWindow.take(matching: audioArray) {
            return ready
        }
        return try await super.runTranscribeTask(
            audioArray: audioArray, decodeOptions: decodeOptions,
            callback: callback, segmentCallback: segmentCallback
        )
    }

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

// Only the loaded model crosses between Dictation and Compose. Audio queues,
// partial text, trim decisions and cancellation belong to the recording engine.
// An actor alone can re-enter during a prediction. Serialize calls even when
// a cancelled preview is draining while the other shortcut starts.
private actor PreparedSpeechModel {
    private enum Backend {
        case local(WhisperKit)
        case fixture(@Sendable ([Float]) async throws -> String)
    }
    private let backend: Backend
    private let vocabulary: SpeechVocabularyHints?
    private var predicting = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    nonisolated let state: String
    enum Layout: Sendable { case original, compactDecoder, tiledEncoder }
    nonisolated let layout: Layout
    nonisolated var usesCompactDecoder: Bool { layout == .compactDecoder }
    nonisolated var usesTiledEncoder: Bool { layout == .tiledEncoder }
    nonisolated let hasRecognitionHints: Bool

    init(_ pipeline: WhisperKit, layout: Layout = .original, spokenModel: WhisperModelOption?) {
        backend = .local(pipeline)
        // Compile the public spellings as part of background model setup,
        // never in the audio callback or after the user releases a shortcut.
        if let spokenModel, let tokenizer = pipeline.tokenizer, let size = pipeline.textDecoder.logitsSize {
            vocabulary = SpeechVocabularyHints.forSpokenModel(spokenModel, tokenizer: tokenizer, logits: size)
        } else {
            vocabulary = nil
        }
        hasRecognitionHints = vocabulary != nil
        self.layout = layout
        state = pipeline.modelState.description.lowercased()
    }

    init(decode: @escaping @Sendable ([Float]) async throws -> String) {
        backend = .fixture(decode)
        vocabulary = nil
        hasRecognitionHints = false
        layout = .original
        state = "loaded"
    }

    func transcribe(
        _ audio: [Float], options: DecodingOptions, useVocabulary: Bool,
        stillCurrent: @Sendable () async -> Bool
    ) async throws -> [TranscriptionResult] {
        if predicting {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            predicting = true
        }
        defer {
            if waiting.isEmpty { predicting = false }
            else { waiting.removeFirst().resume() }
        }
        try Task.checkCancellation()
        guard await stillCurrent() else { throw CancellationError() }
        try Task.checkCancellation()
        switch backend {
        case let .local(pipeline):
            guard useVocabulary, let vocabulary else {
                return try await pipeline.transcribe(audioArray: audio, decodeOptions: options)
            }
            // The same pipeline can serve consecutive sessions with different
            // preferences. Restore the decoder even on cancellation or failure.
            let previous = pipeline.textDecoder.logitsFilters
            pipeline.textDecoder.logitsFilters = (previous ?? []) + [vocabulary]
            defer { pipeline.textDecoder.logitsFilters = previous }
            return try await pipeline.transcribe(audioArray: audio, decodeOptions: options)
        case let .fixture(decode):
            return [TranscriptionResult(text: try await decode(audio), segments: [],
                                        language: "en", timings: TranscriptionTimings())]
        }
    }
}

final actor WhisperKitTranscriptionEngine: TranscriptionEngine {
    private static let modelStoreDirectoryName = "WhisperKit"
    private static let fastTokenLimit = 192

    private var configuration = TranscriptionConfiguration()
    private var pipeline: PreparedSpeechModel?
    private let dictationSource: WhisperKitTranscriptionEngine?
    private var loadedModelName: String?
    private var captureLoad: Task<Void, Never>?
    private var prepareTask: Task<PreparedSpeechModel, Error>?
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
    private var pendingAcceleration: PreparedSpeechModel?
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
    private var windowSchedule = PreparedSpeechWindow.Schedule()
    private var windowBeingRecognized: PreparedSpeechWindow.Plan?
    private var windowTask: Task<Void, Never>?
    private var pendingDecodes = 0
    private var decoderBusy: Bool { pendingDecodes > 0 }
    private let injectedModel: PreparedSpeechModel?

    // The coordinator owns visible captions. Work done here is local and
    // is never a request to insert words or send partial Compose instructions.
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
         modelStoreOverride: URL? = nil, dictationSource: WhisperKitTranscriptionEngine? = nil,
         decode: (@Sendable ([Float]) async throws -> String)? = nil) {
        self.isComposeEngine = isComposeEngine
        self.startup = startup
        self.includeAudioWindows = includeAudioWindows || startup == .liveMeeting || startup == .savedMeeting
        self.modelStoreOverride = modelStoreOverride
        let canShare = isComposeEngine && startup == .standard && !includeAudioWindows
            && modelStoreOverride == nil && decode == nil
        self.dictationSource = canShare ? dictationSource : nil
        injectedModel = decode.map { PreparedSpeechModel(decode: $0) }
    }

    deinit {
        windowTask?.cancel()
        earlyDecode?.task.cancel()
        accelerationTask?.cancel()
        captureLoad?.cancel()
        prepareTask?.cancel()
    }

    #if DEBUG
    // Offline probes compare identity and lifecycle without reading audio or model data.
    var hasDeferredAcceleration: Bool { pendingAcceleration != nil }
    var preparedModelID: ObjectIdentifier? { (injectedModel ?? pipeline).map(ObjectIdentifier.init) }
    var hasPendingPrediction: Bool { decoderBusy }
    var usesCompactDecoder: Bool { pipeline?.usesCompactDecoder == true }
    var usesTiledEncoder: Bool { pipeline?.usesTiledEncoder == true }
    var hasRecognitionHints: Bool { pipeline?.hasRecognitionHints == true }
    private(set) var lastReusedWindowCount = 0
    private(set) var lastRefreshCount = 0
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
        let speechSettings = TranscriptionConfiguration(
            model: configuration.model,
            decodingMode: configuration.decodingMode,
            trimSilence: configuration.trimSilence,
            normalizeAudio: configuration.normalizeAudio,
            livePreviewEnabled: configuration.livePreviewEnabled,
            prepareLargeSpeechDuringPauses: spokenInput && configuration.model == .largeV3
                && configuration.prepareLargeSpeechDuringPauses,
            currentVocabularyEnabled: spokenInput ? configuration.currentVocabularyEnabled : true
        )
        if speechSettings != self.configuration {
            // Keep the task reachable so finish/cancel can still drain it.
            earlyDecode?.task.cancel()
            discardWindows()
            lastPauseAttempt = nil
            pauses = .init()
        }
        self.configuration = speechSettings
    }

    func isPrepared() async -> Bool {
        injectedModel != nil || (pipeline != nil && loadedModelName == Self.modelName(for: configuration.model))
    }

    private static func load(_ modelName: String, base downloadBase: URL, folder: URL?,
                             compute: ModelComputeOptions, spokenModel: WhisperModelOption?,
                             layout: PreparedSpeechModel.Layout = .original,
                             encoder: (any AudioEncoding)? = nil) async throws -> PreparedSpeechModel {
        try Task.checkCancellation()
        let config = WhisperKitConfig(
            model: modelName,
            downloadBase: downloadBase,
            modelFolder: folder?.path,
            computeOptions: compute,
            audioEncoder: encoder,
            verbose: false,
            logLevel: .error,
            prewarm: false,
            load: true,
            download: folder == nil,
            useBackgroundDownloadSession: false
        )
        if folder != nil {
            let pipeline = try await CachedSpeechPipeline(config)
            try Task.checkCancellation()
            return PreparedSpeechModel(pipeline, layout: layout, spokenModel: spokenModel)
        }
        return PreparedSpeechModel(try await WhisperKit(config), spokenModel: spokenModel)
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

    // On Apple silicon the small Base English mel transform is faster on
    // CPU. The encoder and decoder still use Core ML's Neural Engine path.
    nonisolated static func warmCompute(for model: WhisperModelOption, spoken: Bool) -> ModelComputeOptions {
        #if arch(arm64)
        if spoken, model == .baseEnglish { return ModelComputeOptions(melCompute: .cpuOnly) }
        #endif
        return ModelComputeOptions()
    }

    private func optimizeWhenUseful(_ name: String, owner: UUID, base: URL, folder: URL) {
        #if arch(arm64)
        guard let delay = startup.optimizationDelay, accelerationTask == nil else { return }
        // A failed optimization leaves the working recognizer intact. No
        // second copy is retained after the next recording boundary.
        let compute = Self.warmCompute(for: configuration.model, spoken: spokenInput)
        let spokenModel = spokenInput ? configuration.model : nil
        accelerationTask = Task.detached(priority: .utility) { [weak self] in
            do {
                try await Task.sleep(for: delay)
                let model = try await Self.loadAccelerated(
                    name, base: base, original: folder, compute: compute, spokenModel: spokenModel
                )
                try Task.checkCancellation()
                await self?.acceptOptimization(model, owner: owner, name: name)
            } catch {
                // No model download or background retry.
            }
        }
        #endif
    }

    private static func loadAccelerated(
        _ name: String, base: URL, original: URL, compute: ModelComputeOptions, spokenModel: WhisperModelOption?
    ) async throws -> PreparedSpeechModel {
        let cached: (folder: URL, layout: PreparedSpeechModel.Layout)?
        switch spokenModel {
        case .baseEnglish:
            cached = BaseEnglishDecoderCache.verifiedFolder(in: base, original: original).map { ($0, .compactDecoder) }
        case .largeV3:
            cached = TurboEncoderCache.verifiedFolder(in: base, original: original).map { ($0, .tiledEncoder) }
        default:
            cached = nil
        }
        if let cached {
            do {
                if cached.layout == .tiledEncoder {
                    // Supply only a fully assembled encoder. The original
                    // folder still owns the decoder, tokenizer and metadata.
                    let encoder = try await StagedTurboEncoder(
                        verifiedFolder: cached.folder, compute: compute.audioEncoderCompute
                    )
                    return try await load(name, base: base, folder: original, compute: compute,
                                          spokenModel: spokenModel, layout: cached.layout, encoder: encoder)
                }
                return try await load(name, base: base, folder: cached.folder, compute: compute,
                                      spokenModel: spokenModel, layout: cached.layout)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A Core ML or OS incompatibility must not take away the
                // installed model. No audio has been submitted at this point.
                try Task.checkCancellation()
            }
        }
        return try await load(name, base: base, folder: original, compute: compute, spokenModel: spokenModel)
    }

    private func acceptOptimization(_ model: PreparedSpeechModel, owner: UUID, name: String) {
        guard preparationID == owner, loadedModelName == name else { return }
        accelerationTask = nil
        pendingAcceleration = model
        adoptOptimizationIfIdle()
    }

    private func adoptOptimizationIfIdle() {
        guard let pendingAcceleration, !acceptingAudio, !decoderBusy, samples.isEmpty else { return }
        pipeline = pendingAcceleration
        self.pendingAcceleration = nil
        if spokenInput {
            let terms = pendingAcceleration.hasRecognitionHints && configuration.currentVocabularyEnabled
                ? CurrentSpeechVocabulary.shared.terms.count : 0
            whisperKitLogger.info("Speech acceleration active compactDecoder=\(pendingAcceleration.usesCompactDecoder, privacy: .public) builtIns=\(terms, privacy: .public) tiledEncoder=\(pendingAcceleration.usesTiledEncoder, privacy: .public)")
        }
    }

    /// Only the explicit Download action passes a nil folder to WhisperKit.
    /// This operation owns no samples and never changes the selected model.
    func installSpeechModel(_ model: WhisperModelOption) async throws {
        try Task.checkCancellation()
        let base = try Self.modelStoreDirectory(override: modelStoreOverride)
        let name = Self.modelName(for: model)
        let installed = try await Self.load(name, base: base, folder: nil,
                                           compute: Self.warmCompute(for: model, spoken: spokenInput),
                                           spokenModel: spokenInput ? model : nil)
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

    // Never change a selection to satisfy a borrower. A new recording
    // pins its model until finish/cancel, even if acceleration completes.
    private func modelForCompose(_ model: WhisperModelOption, warm: Bool) async throws -> PreparedSpeechModel? {
        guard startup == .dictation, !includeAudioWindows,
              configuration.model == model else { return nil }
        if warm { try await prepare() }
        try Task.checkCancellation()
        guard configuration.model == model else { throw CancellationError() }
        if let injectedModel { return injectedModel }
        return loadedModelName == Self.modelName(for: model) ? pipeline : nil
    }

    private func borrowForCompose(warm: Bool) async throws -> Bool {
        guard let dictationSource else { return false }
        try Task.checkCancellation()
        let owner = sessionID
        let model = configuration.model
        let prepared = try await dictationSource.modelForCompose(model, warm: warm)
        try Task.checkCancellation()
        guard owner == sessionID, model == configuration.model else { throw CancellationError() }
        if pipeline != nil { return true }
        guard let prepared else { return false }
        pipeline = prepared
        loadedModelName = Self.modelName(for: model)
        return true
    }

    private func releaseComposeModel() {
        // A model change can briefly leave Compose with an independent
        // load. Never pin it across recordings once Dictation catches up.
        guard dictationSource != nil else { return }
        if prepareTask != nil {
            preparationID = UUID()
            prepareTask?.cancel()
            prepareTask = nil
            preparingModelName = nil
        }
        pipeline = nil
        loadedModelName = nil
    }

    /// Capture can only warm an existing local model.
    private func beginCaptureLoad() {
        guard isComposeEngine, !includeAudioWindows, injectedModel == nil,
              pipeline == nil, prepareTask == nil, captureLoad == nil else { return }
        let model = configuration.model
        let owner = sessionID
        let compute = Self.warmCompute(for: model, spoken: spokenInput)
        captureLoad = Task.detached(priority: .utility) { [weak self, modelStoreOverride] in
            do {
                try Task.checkCancellation()
                if try await self?.borrowForCompose(warm: true) == true { return }
            } catch { return }
            guard !Task.isCancelled, let base = try? Self.modelStoreDirectory(create: false, override: modelStoreOverride),
                  let folder = Self.localSpeechFolder(for: model, in: base),
                  let loaded = try? await Self.load(Self.modelName(for: model), base: base, folder: folder,
                                                    compute: compute, spokenModel: model),
                  !Task.isCancelled else { return }
            await self?.acceptCaptureLoad(loaded, model: model, owner: owner)
        }
    }

    private func acceptCaptureLoad(_ loaded: PreparedSpeechModel, model: WhisperModelOption, owner: UUID) {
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
        guard injectedModel == nil else { return }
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

        if dictationSource != nil, try await borrowForCompose(warm: true) { return }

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
        let compute = startup == .standard
            ? Self.warmCompute(for: model, spoken: spokenInput) : Self.initialCompute(for: model)
        let spokenModel = spokenInput ? model : nil
        let task = Task {
            do {
                return try await Self.load(modelName, base: downloadBase, folder: local,
                                           compute: compute, spokenModel: spokenModel)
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
        #if DEBUG
        lastReusedWindowCount = 0
        lastRefreshCount = 0
        #endif
        await previous.drain()
        try Task.checkCancellation()
        guard owner == sessionID else { throw CancellationError() }
        if dictationSource != nil, pipeline == nil { _ = try await borrowForCompose(warm: false) }
        if injectedModel == nil, pipeline == nil {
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
        let prepareLarge = spokenInput && configuration.canPrepareLargeSpeech
        guard prepareLarge || (isComposeEngine && configuration.livePreviewEnabled),
              configuration.trimSilence, !includeAudioWindows,
              injectedModel != nil || pipeline != nil else { return }
        guard samples.count <= rate * 30 else {
            if prepareLarge {
                if let prior = earlyDecode, !prior.task.isCancelled { prior.task.cancel() }
                if !configuration.livePreviewEnabled { considerCompletedWindow() }
            }
            return
        }
        pauses.advance(in: samples)
        if prepareLarge {
            // A resumed word invalidates the speculative pass. Stop spending
            // decoder time on it immediately, even if the shortcut is held.
            if let prior = earlyDecode, !prior.task.isCancelled,
               let end = pauses.voicedEnd, end > prior.inputCount {
                prior.task.cancel()
            }
            guard pauses.canPrepareTrimmedSpeech, let end = pauses.voicedEnd else { return }
            // Never start twice in one gap. Quiet preparation can rearm
            // sooner after a correction than a visible preview refresh.
            let interval = configuration.livePreviewEnabled
                ? (samples.count > rate * 12 ? rate * 5 : rate * 2)
                : (samples.count > rate * 12 ? rate * 3 : rate * 3 / 2)
            if let last = lastPauseAttempt, end <= last || samples.count - last < interval {
                return
            }
            if beginEarlyDecode() != nil { lastPauseAttempt = samples.count }
            return
        }
        // Schedule at most once per captured pause and keep the five-second
        // work budget. A backlog may already contain resumed speech.
        guard let gap = pauses.trailingPause, samples.count >= rate / 2,
              lastPauseAttempt.map({ gap.lowerBound >= $0 && samples.count - $0 >= rate * 5 }) ?? true
        else { return }
        if beginEarlyDecode() != nil { lastPauseAttempt = samples.count }
    }

    // For long instructions, let WhisperKit choose a complete window while
    // the user keeps speaking. Re-run its ordinary segmentation at release.
    private func considerCompletedWindow() {
        guard windowTask == nil,
              windowSchedule.shouldPrepare(samples, normalize: configuration.normalizeAudio) else { return }
        pauses.advance(in: samples)
        guard pauses.voicedEnd != nil else { return }
        let owner = sessionID
        let settings = configuration
        windowTask = Task(priority: .utility) { [weak self] in
            await self?.prepareCompletedWindow(owner: owner, settings: settings)
        }
    }

    private func prepareCompletedWindow(owner: UUID, settings: TranscriptionConfiguration) async {
        defer {
            if sessionID == owner {
                windowTask = nil
                windowBeingRecognized = nil
            }
        }
        guard acceptingAudio, ownsDecode(owner, settings: settings), !Task.isCancelled,
              let model = injectedModel ?? pipeline,
              let window = try? await windowSchedule.plan(in: samples, settings: settings),
              acceptingAudio, ownsDecode(owner, settings: settings), !Task.isCancelled else { return }

        // Count the attempt before prediction. A failed result is a cache
        // miss when the full recording is submitted at release.
        windowSchedule.reserve(window, sampleCount: samples.count)
        windowBeingRecognized = window
        var options = Self.decodeOptions(for: settings, sampleCount: window.input.count)
        options.clipTimestamps = []
        pendingDecodes += 1
        defer {
            pendingDecodes -= 1
            adoptOptimizationIfIdle()
        }
        let results = try? await model.transcribe(
            window.input, options: options, useVocabulary: settings.currentVocabularyEnabled,
            stillCurrent: { [weak self] in await self?.ownsDecode(owner, settings: settings) == true }
        )
        guard ownsDecode(owner, settings: settings), !Task.isCancelled, let results,
              let prepared = PreparedSpeechWindow(input: window.input, results: results) else { return }
        windowSchedule.store(prepared, for: window)
    }

    private func discardWindows() {
        windowTask?.cancel()
        windowBeingRecognized = nil
        windowSchedule = .init()
    }

    func previewTranscript() async -> PreviewTranscript? {
        guard acceptingAudio, configuration.livePreviewEnabled else { return nil }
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
              !decoderBusy, !Task.isCancelled, injectedModel != nil || pipeline != nil else { return nil }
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
        guard configuration.livePreviewEnabled || (spokenInput && configuration.canPrepareLargeSpeech),
              !includeAudioWindows, (rate / 2...rate * 30).contains(samples.count),
              injectedModel != nil || pipeline != nil, !Task.isCancelled else { return nil }
        if let existing = earlyDecode, !existing.task.isCancelled,
           existing.covers(samples, settings: configuration) { return existing }
        // Visible captions can also be requested by the coordinator.
        // Keep them on the existing five-second budget after twelve seconds.
        if configuration.livePreviewEnabled, samples.count > rate * 12, let existing = earlyDecode,
           existing.configuration == configuration, samples.count != existing.inputCount,
           samples.count - existing.inputCount < rate * 5 { return nil }
        let (audio, leadingFrames) = TranscriptionAudioPreprocessor.preprocessWithOffset(
            samples, configuration: configuration, preserveOpening: spokenInput
        )
        guard !audio.isEmpty else { return nil }
        // The 10 ms scheduling windows can miss a sound that crosses a
        // window boundary. Until the rolling trim has actual room past
        // its padding, another silent buffer can still change the input.
        if !configuration.livePreviewEnabled && configuration.canPrepareLargeSpeech,
           leadingFrames + audio.count == samples.count { return nil }
        let candidate: EarlyDecode
        if let existing = earlyDecode, !existing.task.isCancelled,
           existing.configuration == configuration, existing.audio == audio {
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

    private func ownsDecode(_ owner: UUID, settings: TranscriptionConfiguration) -> Bool {
        sessionID == owner && settings == configuration
    }

    private func decode(
        _ audio: [Float], settings: TranscriptionConfiguration, savedMeeting: Bool = false
    ) async throws -> DecodeResult {
        // Prediction serialization lives with the model. Hold the local
        // acceleration boundary until all of this engine's calls drain.
        let owner = sessionID
        pendingDecodes += 1
        defer {
            pendingDecodes -= 1
            adoptOptimizationIfIdle()
        }
        try Task.checkCancellation()
        guard owner == sessionID, settings == configuration else { throw CancellationError() }
        guard let pipeline = injectedModel ?? pipeline,
              injectedModel != nil || loadedModelName == Self.modelName(for: settings.model) else {
            throw WhisperEngineError.contextInitializationFailed
        }
        var options = Self.decodeOptions(for: settings, sampleCount: audio.count)
        // Keep the original token sequence. Alignment is optional metadata
        // for the saved CAF only. Live rolling windows never pay this cost.
        options.wordTimestamps = savedMeeting && includeAudioWindows && audio.count >= 8 * WhisperKit.sampleRate
        let stillCurrent: @Sendable () async -> Bool = { [weak self] in
            await self?.ownsDecode(owner, settings: settings) == true
        }
        let baseSpeech = spokenInput && settings.model == .baseEnglish
        let useVocabulary = spokenInput && !savedMeeting && settings.currentVocabularyEnabled
        // Meeting timestamps and preview identity always use the original
        // clip. Only a normalized spoken turn may need decoder lead-in.
        let input = baseSpeech && !savedMeeting && settings.normalizeAudio
            ? SpokenNoiseReduction.decoderInput(audio) : audio
        let results: [TranscriptionResult]
        do {
            results = try await pipeline.transcribe(
                input, options: options, useVocabulary: useVocabulary, stillCurrent: stillCurrent
            )
        } catch WhisperError.segmentingFailed where options.wordTimestamps {
            try Task.checkCancellation()
            guard owner == sessionID, settings == configuration else { throw CancellationError() }
            options.wordTimestamps = false
            results = try await pipeline.transcribe(
                input, options: options, useVocabulary: useVocabulary, stillCurrent: stillCurrent
            )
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
        let pendingWindow = windowTask
        lastExcerptEnd = nil
        // Keep the task reachable from cancelSession while awaiting it.
        defer {
            if sessionID == owner {
                cancelCaptureLoad()
                earlyDecode?.task.cancel()
                earlyDecode = nil
                discardWindows()
                samples.removeAll(keepingCapacity: true)
                releaseComposeModel()
                adoptOptimizationIfIdle()
            }
        }
        try Task.checkCancellation()
        guard !samples.isEmpty, metrics.speechDetected else {
            cancelCaptureLoad()
            candidate?.task.cancel()
            pendingWindow?.cancel()
            _ = await candidate?.task.result
            await pendingWindow?.value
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
        if let candidate, !candidate.task.isCancelled, candidate.configuration == settings,
           settings.livePreviewEnabled || (spokenInput && settings.canPrepareLargeSpeech && !savedMeeting),
           unchangedInput || candidate.audio == processedSamples,
           let result = try? await candidate.task.value, !result.isEmpty {
            decoded = DecodeResult(text: result)
            reused = true
        } else {
            candidate?.task.cancel()
            _ = await candidate?.task.result
            let eligible = spokenInput && !savedMeeting && settings.canPrepareLargeSpeech
                && !settings.livePreviewEnabled && processedSamples.count > PreparedSpeechWindow.windowSize
            guard sessionID == owner else { throw CancellationError() }
            if !eligible || windowBeingRecognized?.stillPossible(in: processedSamples) == false {
                pendingWindow?.cancel()
            }
            await pendingWindow?.value
            try Task.checkCancellation()
            guard ownsDecode(owner, settings: settings) else { throw CancellationError() }
            let windows = eligible ? windowSchedule.predictions : []
            decoded = try await PreparedSpeechWindow.$available.withValue(windows) {
                try await decode(processedSamples, settings: settings, savedMeeting: savedMeeting)
            }
            #if DEBUG
            if sessionID == owner {
                lastReusedWindowCount = windows.filter(\.wasUsed).count
                lastRefreshCount = windowSchedule.refreshes
            }
            #endif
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
        await retireSession().drain()
    }

    private struct RetiredWork {
        let early: Task<String, Error>?
        let window: Task<Void, Never>?

        func drain() async {
            _ = await early?.result
            await window?.value
        }
    }

    private func retireSession() -> RetiredWork {
        acceptingAudio = false
        sessionID = UUID()
        cancelCaptureLoad()
        pauses = .init()
        lastPauseAttempt = nil
        lastExcerptEnd = nil
        let previous = RetiredWork(early: earlyDecode?.task, window: windowTask)
        earlyDecode = nil
        previous.early?.cancel()
        discardWindows()
        windowTask = nil
        samples.removeAll(keepingCapacity: true)
        releaseComposeModel()
        adoptOptimizationIfIdle()
        return previous
    }

    func statusSummary() async -> String {
        let modelName = Self.modelName(for: configuration.model)
        if let pipeline {
            return "WhisperKit \(Self.displayModelName(for: configuration.model)) \(pipeline.state)"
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
            return "large-v3 Turbo"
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
