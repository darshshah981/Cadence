import Foundation
import os
@preconcurrency import WhisperKit

/// One complete WhisperKit speech window, private to a single spoken turn.
/// WhisperKit still chunks the entire final recording. Its child tasks can
/// borrow a prediction only if they ask for precisely the same input.
final class PreparedSpeechWindow: Sendable {
    @TaskLocal static var available: [PreparedSpeechWindow] = []

    static let windowSize = 30 * 16_000
    // Bound speculative work and extra PCM to at most 6 × 30 seconds.
    static let limit = 6

    private let input: [Float]
    private let result: OSAllocatedUnfairLock<[TranscriptionResult]?>

    init?(input: [Float], results: [TranscriptionResult]) {
        guard !input.isEmpty, input.count <= Self.windowSize, input.allSatisfy(\.isFinite),
              !results.isEmpty, results.allSatisfy({
                  $0.timings.totalDecodingFallbacks == 0 &&
                  !WhisperKitTranscriptionEngine.spokenText($0.text).isEmpty
              }) else { return nil }
        self.input = input
        result = OSAllocatedUnfairLock(initialState: results)
    }

    var wasUsed: Bool { result.withLock { $0 == nil } }

    private func matches(_ audio: [Float]) -> Bool {
        input.count == audio.count && input.withUnsafeBytes { expected in
            audio.withUnsafeBytes { expected.elementsEqual($0) }
        }
    }

    static func take(matching audio: [Float]) -> [TranscriptionResult]? {
        // No text matching, overlap estimates or gain tolerances. An equal
        // segment can occur twice, and WhisperKit adjusts seek offsets on
        // result objects. Transfer each set of results at most once.
        for window in available where window.matches(audio) {
            if let match = window.result.withLock({ slot in
                defer { slot = nil }
                return slot
            }) { return match }
        }
        return nil
    }

    struct Plan: Sendable {
        let index: Int
        let offset: Int
        let input: [Float]
        let nextCheck: Int

        // Release can stop a prediction made obsolete by a late volume
        // change, even before the final chunker asks for any sections.
        func stillPossible(in audio: [Float]) -> Bool {
            guard offset >= 0, audio.count - offset >= input.count else { return false }
            return input.withUnsafeBytes { expected in
                audio[offset..<(offset + input.count)].withUnsafeBytes { expected.elementsEqual($0) }
            }
        }
    }

    /// A slot records one closed section, including an unsuccessful attempt.
    /// At most two of the six predictions can refresh work invalidated by
    /// later speech. No retry loop for empty, uncertain or failed results.
    struct Schedule: Sendable {
        private var slots = [PreparedSpeechWindow?]()
        private(set) var refreshes = 0
        private var nextCheck = windowSize
        private var levels = TranscriptionAudioPreprocessor.GainTracker()
        var predictions: [PreparedSpeechWindow] { slots.compactMap { $0 } }

        mutating func shouldPrepare(_ samples: [Float], normalize: Bool) -> Bool {
            guard samples.count > windowSize, samples.count <= limit * windowSize,
                  slots.count + refreshes < limit else { return false }
            let closing = samples.count > nextCheck
            let louder = normalize && refreshes < 2 && levels.changed(in: samples, closingWindow: closing)
            guard closing || (louder && !slots.isEmpty) else { return false }
            if closing { nextCheck = samples.count + 16_000 }
            return true
        }

        func plan(in samples: [Float], settings: TranscriptionConfiguration) async throws -> Plan? {
            try await PreparedSpeechWindow.next(in: samples, after: slots, settings: settings,
                                                allowRefresh: refreshes < 2)
        }

        mutating func reserve(_ plan: Plan, sampleCount: Int) {
            if plan.index == slots.count {
                slots.append(nil)
            } else {
                slots[plan.index] = nil
                refreshes += 1
            }
            nextCheck = max(sampleCount + 16_000, plan.nextCheck)
        }

        mutating func store(_ window: PreparedSpeechWindow, for plan: Plan) {
            guard slots.indices.contains(plan.index) else { return }
            slots[plan.index] = window
        }
    }

    /// Re-evaluate boundaries using the current gain. A louder word can
    /// move a silence boundary, so a previously observed offset can disappear.
    static func next(
        in samples: [Float], after prior: [PreparedSpeechWindow?], settings: TranscriptionConfiguration,
        allowRefresh: Bool = true
    ) async throws -> Plan? {
        try Task.checkCancellation()
        let prepared = TranscriptionAudioPreprocessor.preprocessWithOffset(
            samples, configuration: settings, preserveOpening: true
        )
        let audio = prepared.samples
        guard audio.count > windowSize else { return nil }
        let options = WhisperKitTranscriptionEngine.decodeOptions(for: settings, sampleCount: audio.count)
        let chunks = try await VADAudioChunker().chunkAll(
            audioArray: audio, maxChunkLength: windowSize, decodeOptions: options
        )
        try Task.checkCancellation()
        for (index, chunk) in chunks.enumerated() {
            let offset = chunk.seekOffsetIndex
            guard offset >= 0, audio.count - offset > windowSize,
                  !chunk.audioSamples.isEmpty, chunk.audioSamples.count <= windowSize else { break }
            if index < prior.count {
                guard allowRefresh, let previous = prior[index], !previous.matches(chunk.audioSamples) else { continue }
            }
            return Plan(index: index, offset: offset, input: chunk.audioSamples,
                        nextCheck: prepared.leadingFrames + offset + chunk.audioSamples.count + windowSize)
        }
        return nil
    }
}
