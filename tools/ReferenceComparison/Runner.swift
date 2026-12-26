import AppKit
import CryptoKit
import Darwin
import Foundation
import MachO
@testable import Cadence

private enum Refusal: Error {
    case inputs, library, home, preparation, unavailable, malformedPayload, changedBoundary, unbalancedPair
}

private let fields = ["ordinary", "correction", "long"]

private func digest(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

private func send(_ payload: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    FileHandle.standardOutput.write(Data("@@ref ".utf8) + data + Data([10]))
}

private func usage() throws -> [String: UInt64] {
    let u = referenceUsage()
    guard u.valid == 1 else { throw Refusal.unavailable }
    return ["cpu_ns": u.cpu_ns, "footprint": u.footprint, "peak_footprint": u.peak_footprint,
            "bytes_read": u.bytes_read, "bytes_written": u.bytes_written, "energy_nj": u.energy_nj]
}

private struct Sample {
    let chunks: [AudioChunk]
    let metrics: AudioCaptureSessionMetrics
    let reference: [String]
    let hash: String

    init(root: URL, name: String) throws {
        let pcm = try Data(contentsOf: root.appendingPathComponent(name + ".pcm"))
        guard pcm.count % 2 == 0, (32_000...960_000).contains(pcm.count) else { throw Refusal.inputs }
        let samples = pcm.withUnsafeBytes { data in
            data.bindMemory(to: Int16.self).map { Float($0) / 32_768 }
        }
        let words = try String(contentsOf: root.appendingPathComponent(name + ".txt"), encoding: .utf8)
        reference = Self.words(words)
        guard !reference.isEmpty else { throw Refusal.inputs }
        hash = digest(pcm)
        chunks = stride(from: 0, to: samples.count, by: 1024).map { offset in
            let buffer = Array(samples[offset..<min(offset + 1024, samples.count)])
            return AudioChunk(samples: buffer, frameCount: buffer.count, sampleRate: 16_000)
        }
        metrics = .init(duration: Double(samples.count) / 16_000, frameCount: samples.count,
                        sampleRate: 16_000, speechDetected: true, speechFrameCount: samples.count,
                        peakLevel: Double(samples.lazy.map { abs($0) }.max() ?? 0))
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

// The sink gets only generated CoreGraphics event objects. It cannot see the
// intended transcript. Neither side posts to the HID stream or the clipboard.
@MainActor
private final class Editor {
    let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
    var down: [UInt16]?
    var pairs = 0
    var checkpoints = 0

    init() {
        view.isRichText = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.allowsUndo = false
    }

    func reset() {
        view.string = ""
        down = nil
        pairs = 0
        checkpoints = 0
    }

    func receive(_ event: CGEvent) throws {
        var units = [UInt16](repeating: 0, count: 32)
        var count = 0
        units.withUnsafeMutableBufferPointer { buffer in
            event.keyboardGetUnicodeString(maxStringLength: buffer.count,
                                           actualStringLength: &count, unicodeString: buffer.baseAddress!)
        }
        guard (1...16).contains(count) else { throw Refusal.malformedPayload }
        let actual = Array(units.prefix(count))
        switch event.type {
        case .keyDown:
            let text = String(decoding: actual, as: UTF16.self)
            guard down == nil, text.utf16.elementsEqual(actual) else { throw Refusal.malformedPayload }
            down = actual
            view.insertText(text, replacementRange: NSRange(location: view.string.utf16.count, length: 0))
        case .keyUp:
            guard down == actual else { throw Refusal.unbalancedPair }
            down = nil
            pairs += 1
        default:
            throw Refusal.malformedPayload
        }
    }

    func checkpoint(_ count: Int) throws {
        guard view.string.utf16.count == count, down == nil else { throw Refusal.changedBoundary }
        checkpoints += 1
    }
}

#if REFERENCE_BASELINE
private struct LocalPoster: UnicodeScalarEventPosting {
    let generator: SystemUnicodeScalarEventPoster
    let sink: (CGEvent) throws -> Void

    func post(_ scalar: Unicode.Scalar) throws {
        try autoreleasepool {
            for event in try generator.events(for: scalar) { try sink(event) }
        }
    }
}
#endif

@main
private enum ReferenceRunner {
    private static func since(_ start: UInt64) -> UInt64 {
        DispatchTime.now().uptimeNanoseconds - start
    }

    @MainActor
    static func main() async {
        do { try await run() }
        catch let failure as Refusal {
            try? send(["outcome": "refused", "stage": String(describing: failure)])
            exit(1)
        } catch {
            try? send(["outcome": "refused", "stage": "setup", "code": (error as NSError).code])
            exit(1)
        }
    }

    @MainActor
    private static func run() async throws {
        let args = CommandLine.arguments
        guard args.count == 4 else { throw Refusal.inputs }
        let loaded = (0..<_dyld_image_count()).compactMap { index -> String? in
            guard let name = _dyld_get_image_name(index) else { return nil }
            let url = URL(fileURLWithPath: String(cString: name)).resolvingSymlinksInPath()
            return url.lastPathComponent == "Cadence Debug.debug.dylib" ? url.path : nil
        }
        guard loaded == [URL(fileURLWithPath: args[1]).resolvingSymlinksInPath().path] else {
            throw Refusal.library
        }
        let root = URL(fileURLWithPath: args[2], isDirectory: true)
        let home = URL(fileURLWithPath: args[3], isDirectory: true).resolvingSymlinksInPath()
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: false)
        let scratch = URL(fileURLWithPath: "/private/tmp", isDirectory: true).resolvingSymlinksInPath()
        let owner = home.deletingLastPathComponent()
        guard support.resolvingSymlinksInPath().path == home.appendingPathComponent("Library/Application Support").path,
              home.lastPathComponent == "home", home.path.hasPrefix(scratch.path + "/"),
              owner.path == URL(fileURLWithPath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath().path,
              owner.deletingLastPathComponent().path == root.resolvingSymlinksInPath().deletingLastPathComponent().path
        else { throw Refusal.home }
        let samples = try Dictionary(uniqueKeysWithValues: fields.map { name in
            (name, try Sample(root: root, name: name))
        })
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let editor = Editor()
        #if REFERENCE_BASELINE
        let service = TextInsertionService(isAccessibilityTrusted: { true }, unicodePosterFactory: {
            LocalPoster(generator: try SystemUnicodeScalarEventPoster(), sink: { try editor.receive($0) })
        })
        let side = "baseline"
        #else
        let service = TextInsertionService(isAccessibilityTrusted: { true }, postEvent: { try editor.receive($0) })
        let side = "candidate"
        #endif
        let config = TranscriptionConfiguration()
        guard config.model == .baseEnglish, config.decodingMode == .greedy,
              config.trimSilence, config.normalizeAudio, !config.livePreviewEnabled else { throw Refusal.inputs }
        let engine = WhisperKitTranscriptionEngine()
        guard await !engine.isPrepared() else { throw Refusal.preparation }
        try send(["outcome": "ready", "side": side, "pcm": samples.mapValues(\.hash), "usage": try usage()])
        guard readLine() == "prepare" else { throw Refusal.inputs }
        let prepare = DispatchTime.now().uptimeNanoseconds
        try await engine.prepare()
        let prepareTime = since(prepare)
        guard await engine.isPrepared() else { throw Refusal.preparation }
        try send(["outcome": "prepared", "prepare_ns": prepareTime, "usage": try usage()])
        while let command = readLine() {
            if command == "stop" { return }
            if command == "usage" {
                try send(["outcome": "usage", "usage": try usage()])
                continue
            }
            guard let sample = samples[command] else { throw Refusal.inputs }
            editor.reset()
            var stage = "load"
            do {
                try await engine.startSession()
                await engine.appendQueuedAudio(sample.chunks)
                stage = "recognition"
                let start = DispatchTime.now().uptimeNanoseconds
                let result = try await engine.finishSession(metrics: sample.metrics)
                let recognized = since(start)
                let text = result.cleanedText
                guard !text.isEmpty else {
                    try send(["outcome": "abstained", "stage": stage, "usage": try usage()])
                    continue
                }
                stage = "delivery"
                #if REFERENCE_BASELINE
                try await service.insert(text) { try editor.checkpoint($0) }
                #else
                let mode = DictationTargetCapabilityAssessment.editable(.standardTextRole).unicodeDeliveryMode
                try await service.insert(text, mode: mode) { try editor.checkpoint($0) }
                #endif
                let readback = editor.view.string
                let verified = editor.down == nil && editor.pairs > 0 && readback.utf8.elementsEqual(text.utf8)
                let elapsed = since(start)
                try send(["outcome": verified ? "verified" : "mismatch",
                          "recognized_ns": recognized, "elapsed_ns": elapsed,
                          "pairs": editor.pairs, "checkpoints": editor.checkpoints,
                          "words_match": Sample.words(readback) == sample.reference,
                          "digest": digest(Data(readback.utf8)), "usage": try usage()])
            } catch {
                await engine.cancelSession()
                try send(["outcome": "failed", "stage": stage, "code": (error as NSError).code, "usage": try usage()])
            }
        }
    }
}
