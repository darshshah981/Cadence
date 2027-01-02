import Accelerate
import Foundation

enum TranscriptionAudioPreprocessor {
    private static let silenceWindowSize = 160
    private static let silenceThreshold: Float = 0.008
    private static let trimPaddingSamples = 2_400
    private static let shortSpokenCapture = 24_000 // 1.5 seconds at the 16 kHz input rate.

    /// Incremental scheduling hints for append-only 16 kHz PCM. Fixed
    /// 10 ms windows span callbacks. Only offsets survive this scan.
    /// A quiet gap is never permission to discard or splice live audio.
    struct PauseTracker {
        private var scanned = 0
        private(set) var voicedEnd: Int?
        private(set) var longestInternalPause: Range<Int>?

        // Silence must cover every sample the final trim would retain plus
        // one analysis window. Short spoken clips deliberately bypass trimming.
        // This is a scheduling hint only. The rolling trim proves reuse later.
        var canPrepareTrimmedSpeech: Bool {
            guard let voicedEnd, scanned > shortSpokenCapture else { return false }
            return scanned - voicedEnd >= trimPaddingSamples + silenceWindowSize
        }

        var trailingPause: Range<Int>? {
            guard let voicedEnd, scanned - voicedEnd >= 32 * silenceWindowSize else { return nil }
            return voicedEnd..<scanned
        }

        mutating func advance(in samples: [Float]) {
            if samples.count < scanned { self = Self() }
            while samples.count - scanned >= silenceWindowSize {
                let end = scanned + silenceWindowSize
                let magnitude = vDSP.sumOfMagnitudes(samples[scanned..<end])
                if !magnitude.isFinite {
                    // Corrupt input cannot establish a boundary.
                    voicedEnd = nil
                    longestInternalPause = nil
                } else if magnitude >= silenceThreshold * Float(silenceWindowSize) {
                    if let gap = trailingPause, gap.count > (longestInternalPause?.count ?? 0) {
                        longestInternalPause = gap
                    }
                    voicedEnd = end
                }
                scanned = end
            }
        }
    }

    /// A new peak can change the gain of every preceding sample. Scan only
    /// appended PCM and debounce updates. This estimate can schedule a check,
    /// but only a fresh trim and exact byte comparison can approve a result.
    struct GainTracker {
        private var scanned = 0
        private var peak: Float = 0

        mutating func changed(in samples: [Float], closingWindow: Bool) -> Bool {
            guard samples.count > scanned, closingWindow || samples.count - scanned >= 5 * 16_000 else {
                return false
            }
            let previous = amplification(for: peak)
            let newPeak = vDSP.maximumMagnitude(samples[scanned...])
            scanned = samples.count
            guard newPeak.isFinite, newPeak > peak else { return false }
            peak = newPeak
            return previous != amplification(for: peak)
        }
    }

    static func preprocess(_ samples: [Float], configuration: TranscriptionConfiguration) -> [Float] {
        preprocessWithOffset(samples, configuration: configuration).samples
    }

    static func preprocessWithOffset(
        _ samples: [Float], configuration: TranscriptionConfiguration, preserveOpening: Bool = false
    ) -> (samples: [Float], leadingFrames: Int) {
        // The first stressed syllable can be much louder than an opening word.
        // Keep the same leading context as the live microphone, without adding
        // trailing latency or changing alignment in saved meetings.
        let padding = preserveOpening ? 12_800 : trimPaddingSamples
        // A key strike can be the only sound above the trim threshold.
        // On a short utterance, trimming its tail can remove the entire word
        // before normalization. Keep these already speech-gated clips intact.
        let trim = configuration.trimSilence && !(preserveOpening && samples.count <= shortSpokenCapture)
        let range = trim ? retainedRange(in: samples, leadingPadding: padding) : samples.indices
        let retained = samples[range]
        if configuration.normalizeAudio, let amplified = amplifiedAudio(retained) {
            return (amplified, range.lowerBound)
        }
        // Keep the original storage when no trimming or gain is required.
        return (range == samples.indices ? samples : Array(retained), range.lowerBound)
    }

    /// Within an append-only capture the first voiced window cannot move once
    /// trimming succeeded. An identical padded end therefore proves that all
    /// retained samples, including the peak used for normalization, are identical.
    static func preservesTrimmedInput(
        _ samples: [Float], originalCount: Int, retainedEnd: Int
    ) -> Bool {
        if samples.count == originalCount { return true }
        guard originalCount >= silenceWindowSize, originalCount < samples.count,
              retainedEnd >= trimPaddingSamples + silenceWindowSize,
              retainedEnd < originalCount else { return false }
        if samples[(originalCount - silenceWindowSize)...].allSatisfy({ $0 == 0 }) { return true }
        // Use the exact same rolling sum as a full pass. Quiet samples can
        // shift its threshold crossing, so never infer equality from volume.
        let priorWindow = retainedEnd - trimPaddingSamples - silenceWindowSize
        return paddedEnd(in: samples, minimumWindow: priorWindow) == retainedEnd
    }

    private static func retainedRange(in samples: [Float], leadingPadding: Int) -> Range<Int> {
        guard samples.count > silenceWindowSize else { return samples.indices }

        var startIndex = 0

        var leadingWindowSum: Float = samples.prefix(silenceWindowSize).reduce(0) { $0 + abs($1) }
        var index = 0
        while index + silenceWindowSize <= samples.count {
            let average = leadingWindowSum / Float(silenceWindowSize)
            if average >= silenceThreshold {
                startIndex = max(0, index - leadingPadding)
                break
            }

            let outgoing = abs(samples[index])
            let incomingIndex = index + silenceWindowSize
            if incomingIndex < samples.count {
                leadingWindowSum += abs(samples[incomingIndex]) - outgoing
            }
            index += 1
            startIndex = samples.count
        }

        guard startIndex < samples.count else {
            return samples.indices
        }

        let endIndex = paddedEnd(in: samples, minimumWindow: 0)
        guard endIndex > startIndex else {
            return samples.indices
        }

        return startIndex..<endIndex
    }

    private static func paddedEnd(in samples: [Float], minimumWindow: Int) -> Int {
        var trailingWindowSum: Float = samples.suffix(silenceWindowSize).reduce(0) { $0 + abs($1) }
        var index = samples.count - silenceWindowSize
        while index >= minimumWindow {
            let average = trailingWindowSum / Float(silenceWindowSize)
            if average >= silenceThreshold {
                return min(samples.count, index + silenceWindowSize + trimPaddingSamples)
            }

            if index > 0 {
                trailingWindowSum += abs(samples[index - 1]) - abs(samples[index + silenceWindowSize - 1])
            }
            index -= 1
        }

        return 0
    }

    private static func amplifiedAudio(_ samples: ArraySlice<Float>) -> [Float]? {
        guard !samples.isEmpty else { return nil }
        // Preserve the scalar path for malformed input. A vector maximum can
        // handle NaNs differently depending on their position in the buffer.
        guard vDSP.sumOfMagnitudes(samples).isFinite else {
            let peak = samples.reduce(Float.zero) { max($0, abs($1)) }
            guard let gain = amplification(for: peak) else { return nil }
            return samples.map { max(-1, min(1, $0 * gain)) }
        }
        guard let gain = amplification(for: vDSP.maximumMagnitude(samples)) else { return nil }
        // The finite peak after gain is at most 0.85, safely below clipping.
        return vDSP.multiply(gain, samples)
    }

    private static func amplification(for peak: Float) -> Float? {
        guard peak > 0.0001 else { return nil }
        let gain = min(0.85 / peak, 8)
        return gain > 1.05 ? gain : nil
    }
}
