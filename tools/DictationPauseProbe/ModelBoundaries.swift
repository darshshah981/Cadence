import Foundation
@preconcurrency import WhisperKit
@preconcurrency import Tokenizers
@testable import Cadence

private struct BoundaryFailure: Error, CustomStringConvertible {
    let description: String
    init(_ name: String) { description = name }
}

/// Intercept before the connection. Retain the destination host only. The
/// shell also denies IP egress, including sessions that ignore URLProtocol.
private final class ModelTraffic: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var destinations = [String]()
    private static var stops = 0

    static var hosts: [String] { lock.withLock { destinations } }
    static var stopped: Int { lock.withLock { stops } }
    override class func canInit(with request: URLRequest) -> Bool {
        ["http", "https"].contains(request.url?.scheme?.lowercased() ?? "")
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.withLock { Self.destinations.append(request.url?.host ?? "unknown") }
        // Stay pending until the owner's cancellation reaches the task.
    }
    override func stopLoading() { Self.lock.withLock { Self.stops += 1 } }
}

@main
private struct ModelBoundaries {
    static func require(_ test: Bool, _ stage: String) throws {
        guard test else { throw BoundaryFailure(stage) }
    }

    static func main() async {
        setbuf(stdout, nil)
        do { try await run() }
        catch {
            // Suppress paths, headers, model responses and configuration values.
            print("model_boundaries=failed reason=\((error as? BoundaryFailure)?.description ?? String(describing: type(of: error)))")
            exit(1)
        }
    }

    static func run() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 2, arguments[1].hasPrefix("/") else { throw BoundaryFailure("fixture-root") }
        let work = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let cache = work.appendingPathComponent("cache", isDirectory: true)
        let blank = work.appendingPathComponent("blank", isDirectory: true)
        let fm = FileManager.default
        guard fm.fileExists(atPath: work.appendingPathComponent(".cadence-disposable-model-probe").path),
              !fm.fileExists(atPath: blank.path) else { throw BoundaryFailure("disposable-root") }
        try fm.createDirectory(at: blank, withIntermediateDirectories: false)
        try require(URLProtocol.registerClass(ModelTraffic.self), "interceptor")
        defer { URLProtocol.unregisterClass(ModelTraffic.self) }
        let fresh = WhisperKitTranscriptionEngine(modelStoreOverride: blank)
        try await fresh.updateConfiguration(.init(model: .baseEnglish))
        do { try await fresh.startSession(); throw BoundaryFailure("fresh-capture") }
        catch is SpeechModelSetupError {}
        do { try await fresh.prepare(); throw BoundaryFailure("fresh-prepare") }
        catch is SpeechModelSetupError {}
        try require(ModelTraffic.hosts.isEmpty, "unexpected-fresh-request")
        print("fresh=setup-required automatic_requests=0")

        let local = WhisperKitTranscriptionEngine(modelStoreOverride: cache)
        for choice in [WhisperModelOption.baseEnglish, .tinyEnglish, .baseEnglish] {
            try await local.updateConfiguration(.init(model: choice))
            let start = DispatchTime.now().uptimeNanoseconds
            try await local.prepare()
            let elapsed = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            try require(await local.isPrepared(), "missing-loaded-model")
            try await local.startSession()
            await local.cancelSession()
            try require(ModelTraffic.hosts.isEmpty, "quality-switch")
            print("prepared=\(choice.shortLabel) elapsed_ms=\(elapsed) automatic_requests=0")
        }

        for (choice, variant) in [(WhisperModelOption.baseEnglish, ModelVariant.baseEn),
                                  (.tinyEnglish, .tinyEn), (.smallEnglish, .smallEn), (.largeV3, .largev3)] {
            let folder = cache.appendingPathComponent("models/openai/whisper-\(choice.shortLabel)")
            let local = try await LocalSpeechTokenizer.load(folder: folder, model: choice)
            let reference = try await ModelUtilities.loadTokenizer(for: variant, tokenizerFolder: cache)
            let a = local.specialTokens
            let b = reference.specialTokens
            try require(a.englishToken == b.englishToken && a.endToken == b.endToken &&
                        a.noTimestampsToken == b.noTimestampsToken && a.startOfTranscriptToken == b.startOfTranscriptToken &&
                        a.startOfPreviousToken == b.startOfPreviousToken && local.decode(tokens: [a.whitespaceToken]) == " " &&
                        a.timeTokenBegin == b.timeTokenBegin && a.transcribeToken == b.transcribeToken &&
                        a.translateToken == b.translateToken && a.specialTokenBegin == b.specialTokenBegin &&
                        local.allLanguageTokens == reference.allLanguageTokens, "decoder-metadata")
            let silence = choice == .largeV3 ? "<|nospeech|>" : "<|nocaptions|>"
            try require(local.convertIdToToken(a.noSpeechToken) == silence, "silence-token")
            for text in ["SYNTHETIC alpha 314.", "café, 東京 🌿 and नमस्ते", "a\u{301}b 😀\nWritten text."] {
                let ids = local.encode(text: text)
                let aligned = local.splitToWordTokens(tokenIds: ids)
                try require(ids == reference.encode(text: text) &&
                            local.decode(tokens: ids) == reference.decode(tokens: ids) &&
                            aligned.wordTokens.flatMap { $0 } == ids &&
                            aligned.words.joined() == local.decode(tokens: ids), "token-round-trip")
            }
            print("tokenizer=\(choice.shortLabel) parity=passed")
        }

        let folder = cache.appendingPathComponent("models/openai/whisper-base.en")
        let owner = work.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        try require(folder.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(owner), "outside-cache")
        let modelFile = folder.appendingPathComponent("tokenizer.json")
        let backup = try Data(contentsOf: modelFile)
        func reject(_ name: String) async throws {
            let engine = WhisperKitTranscriptionEngine(modelStoreOverride: cache)
            try await engine.updateConfiguration(.init(model: .baseEnglish))
            do { try await engine.prepare(); throw BoundaryFailure("accepted-" + name) }
            catch is SpeechModelSetupError {}
            try require(!(await engine.isPrepared()) && ModelTraffic.hosts.isEmpty, "fallback-" + name)
            print("invalid=\(name) publish=false automatic_requests=0")
        }
        try fm.removeItem(at: modelFile)
        try await reject("missing")
        try Data("{broken json".utf8).write(to: modelFile, options: .atomic)
        try await reject("corrupt")
        try backup.write(to: modelFile, options: .atomic)
        let config = folder.appendingPathComponent("tokenizer_config.json")
        let configBytes = try Data(contentsOf: config)
        try fm.removeItem(at: config)
        try await reject("missing-config")
        try configBytes.write(to: config, options: .atomic)
        do {
            _ = try await LocalSpeechTokenizer.load(folder: folder, model: .baseEnglish) {
                // Even an otherwise valid replacement must not be mistaken for
                // the revision observed when this parse began.
                try backup.write(to: modelFile, options: .atomic)
            }
            throw BoundaryFailure("accepted-replacement")
        } catch is SpeechModelSetupError {}
        try require(ModelTraffic.hosts.isEmpty, "automatic-hub-fallback")
        print("replacement=refused automatic_requests=0")

        let download = Task { try await fresh.installSpeechModel(.baseEnglish) }
        for _ in 0..<300 where ModelTraffic.hosts.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        download.cancel()
        do { try await download.value; throw BoundaryFailure("cancelled-install") }
        catch let failure as BoundaryFailure { throw failure }
        catch {}
        for _ in 0..<100 where ModelTraffic.stopped == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(350))
        try require(ModelTraffic.hosts == ["huggingface.co"] && ModelTraffic.stopped == 1,
                    "unobserved-request-or-cancellation")
        try require(!(await fresh.isPrepared()) &&
                    WhisperKitTranscriptionEngine.cachedModelFolder(for: .baseEnglish, in: blank) == nil,
                    "partial-publication")
        print("explicit_download=huggingface.co requests=1 cancellation_observed=true installed=false")
        print("model_boundaries=passed")
    }
}
