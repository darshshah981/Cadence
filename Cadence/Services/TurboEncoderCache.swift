import CoreML
import CryptoKit
import Foundation
@preconcurrency import WhisperKit

/// Optional local graph for the installed Turbo revision. Only the background
/// warmup looks here. The original model remains the startup and fallback path.
enum TurboEncoderCache {
    static let relativePath = "Optimizations/large-v3-turbo-q256-s8-v1"
    static let sections = ["AudioEncoder.mlmodelc"] + (1..<8).map { "Section\($0).mlmodelc" }
    private static let encoder = "AudioEncoder.mlmodelc"
    private static let weights = "weights/weight.bin"
    private static let graphDigest = "23c1d613f2087fa39dabd55f115e649f6b159a9ca0673a85c900476cda21dd53"
    private static let originalFiles: [(String, Int, String)] = [
        ("metadata.json", 1_922, "a87a3375afe79e88e27af30247e234e706b98679dedfd1b021a74f7ee108c669"),
        ("model.mil", 934_263, "3cec2580fb07b12a88087f0e1586c6ba2982980eb36499561e1ffca2b0950442"),
        ("coremldata.bin", 348, "ffa9eb76e8e9d9be75a4d527e5249e61d67fd43081c5aa110fd24efa6c8c5ea3"),
        (weights, 421_968_768, "e4740fa28ed65907af754af893dfce98473fafb84dd8d718ad346985fe7678c1")
    ]

    static func verifiedFolder(in root: URL, original: URL) -> URL? {
        let candidate = root.appendingPathComponent(relativePath, isDirectory: true)
        let source = original.appendingPathComponent(encoder)
        guard !Task.isCancelled, original.lastPathComponent == "openai_whisper-large-v3-v20240930_626MB",
              contents(candidate, equal: sections) else { return nil }

        // Match the builder's ordered digest of individual file hashes. A
        // valid subset, a reordered pair or a directed weight swap must fail.
        var digest = SHA256()
        let files = ["coremldata.bin", "model.mil", "metadata.json"]
        for name in sections {
            let part = candidate.appendingPathComponent(name)
            let link = part.appendingPathComponent(weights)
            guard contents(part, equal: files + ["analytics", "weights"]),
                  contents(part.appendingPathComponent("weights"), equal: ["weight.bin"]),
                  contents(part.appendingPathComponent("analytics"), equal: ["coremldata.bin"]),
                  regular(part.appendingPathComponent("analytics/coremldata.bin"), size: 243),
                  let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path),
                  target == source.appendingPathComponent(weights).path else { return nil }
            for file in files {
                guard !Task.isCancelled,
                      let bytes = read(part.appendingPathComponent(file), maximum: 256 * 1_024) else { return nil }
                digest.update(data: Data(SHA256.hash(data: bytes)))
            }
        }
        guard hex(digest.finalize()) == graphDigest else { return nil }
        for (name, size, expected) in originalFiles {
            guard !Task.isCancelled, let data = read(source.appendingPathComponent(name), maximum: size),
                  data.count == size, hex(SHA256.hash(data: data)) == expected else { return nil }
        }
        return candidate
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func contents(_ directory: URL, equal expected: [String]) -> Bool {
        guard directory.resolvingSymlinksInPath().path == directory.standardizedFileURL.path,
              let entries = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return false }
        return Set(entries) == Set(expected)
    }

    private static func regular(_ url: URL, size: Int) -> Bool {
        guard url.resolvingSymlinksInPath().path == url.standardizedFileURL.path,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        else { return false }
        return values.isRegularFile == true && values.fileSize == size
    }

    private static func read(_ url: URL, maximum: Int) -> Data? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (1...maximum).contains(size), regular(url, size: size),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count == size else { return nil }
        return data
    }
}

/// One Turbo encoder split at residual connections. A finished transcript
/// always goes through all 32 layers. A stale turn can stop after each four.
struct StagedTurboEncoder: AudioEncoding {
    private let sections: [AudioEncoder]
    var embedSize: Int? { sections.last?.embedSize }

    init(verifiedFolder: URL, compute: MLComputeUnits) async throws {
        var loaded = [AudioEncoder]()
        for name in TurboEncoderCache.sections {
            try Task.checkCancellation()
            let section = AudioEncoder()
            try await section.loadModel(at: verifiedFolder.appendingPathComponent(name), computeUnits: compute)
            guard section.embedSize == 1_280, section.sequenceLength == 1_500 else {
                throw WhisperEngineError.contextInitializationFailed
            }
            loaded.append(section)
        }
        sections = loaded
    }

    func encodeFeatures(_ features: any FeatureExtractorOutputType) async throws -> (any AudioEncoderOutputType)? {
        guard var input = features as? MLMultiArray else { throw WhisperEngineError.contextInitializationFailed }
        for section in sections {
            try Task.checkCancellation()
            guard let output = try await section.encodeFeatures(input) else { throw WhisperError.modelsUnavailable() }
            input = output
        }
        try Task.checkCancellation()
        return input
    }
}
