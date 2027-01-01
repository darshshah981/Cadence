import CryptoKit
import Foundation

/// Optional, locally prepared representation of the installed Base English
/// decoder. The app never builds or downloads a cache. All large reads happen
/// on the background specialization task, never when a shortcut is pressed.
enum BaseEnglishDecoderCache {
    static let relativePath = "Optimizations/base.en-int8-v1"

    private static let sourceFiles: [(String, Int, String)] = [
        ("model.mlmodel", 160_348, "72f1214f7c8b26e467dd8233572eaa5cbe200f30a36b918d4c289f9fc8c4f401"),
        ("weights/weight.bin", 104_121_136, "4649599bd2d97f87ffc716e6da2f61a06c06ac5a9424dd23edc3d4bf66fb6221")
    ]
    private static let compactFiles: [(String, Int, String)] = [
        ("model.mil", 210_579, "de0dbc0b3a930812ddbcdb714ff955dac329cb91037355f89a9e831211b40022"),
        ("weights/weight.bin", 52_415_216, "95082c5e7f49c8dcee48431ab44033bc77e04c22207a84fb09f37ef0c02e96c1")
    ]

    static func verifiedFolder(in root: URL, original: URL) -> URL? {
        let candidate = root.appendingPathComponent(relativePath, isDirectory: true)
        let decoder = "TextDecoder.mlmodelc"
        let links = ["AudioEncoder.mlmodelc", "MelSpectrogram.mlmodelc", "config.json", "generation_config.json"]
        guard !Task.isCancelled, original.lastPathComponent == "openai_whisper-base.en",
              let entries = try? FileManager.default.contentsOfDirectory(atPath: candidate.path),
              Set(entries) == Set(links + [decoder]),
              candidate.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath()
                .appendingPathComponent(relativePath).path else { return nil }
        // The encoder, mel transform and metadata must be the selected
        // download's own files. No other models or prefill caches are allowed.
        for name in links {
            guard candidate.appendingPathComponent(name).resolvingSymlinksInPath().path ==
                    original.appendingPathComponent(name).resolvingSymlinksInPath().path else { return nil }
        }
        let compact = candidate.appendingPathComponent(decoder)
        guard let descriptor = try? compact.appendingPathComponent("coremldata.bin")
            .resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]),
              descriptor.isRegularFile == true, descriptor.isSymbolicLink != true,
              (descriptor.fileSize ?? 0) > 0,
              matches(compact, files: compactFiles),
              matches(original.appendingPathComponent(decoder), files: sourceFiles) else { return nil }
        return candidate
    }

    private static func matches(_ directory: URL, files: [(String, Int, String)]) -> Bool {
        for (name, size, expected) in files {
            let url = directory.appendingPathComponent(name)
            guard !Task.isCancelled, url.resolvingSymlinksInPath().path == url.standardizedFileURL.path,
                  let metadata = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  metadata.isRegularFile == true, metadata.fileSize == size,
                  let bytes = try? Data(contentsOf: url, options: .mappedIfSafe), bytes.count == size,
                  SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == expected
            else { return false }
        }
        return true
    }
}
