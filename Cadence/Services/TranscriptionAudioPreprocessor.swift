import Accelerate
import Foundation

enum TranscriptionAudioPreprocessor {
    private static let silenceWindowSize = 160
    private static let silenceThreshold: Float = 0.008
    private static let trimPaddingSamples = 2_400

    /// A hint for scheduling optional work only. Never use it to discard audio.
    static func isQuiet(_ samples: [Float]) -> Bool {
        samples.reduce(Float.zero) { $0 + abs($1) } < silenceThreshold * Float(samples.count)
    }

    static func preprocess(_ samples: [Float], configuration: TranscriptionConfiguration) -> [Float] {
        preprocessWithOffset(samples, configuration: configuration).samples
    }

    static func preprocessWithOffset(
        _ samples: [Float], configuration: TranscriptionConfiguration
    ) -> (samples: [Float], leadingFrames: Int) {
        let range = configuration.trimSilence ? retainedRange(in: samples) : samples.indices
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

    private static func retainedRange(in samples: [Float]) -> Range<Int> {
        guard samples.count > silenceWindowSize else { return samples.indices }

        var startIndex = 0

        var leadingWindowSum: Float = samples.prefix(silenceWindowSize).reduce(0) { $0 + abs($1) }
        var index = 0
        while index + silenceWindowSize <= samples.count {
            let average = leadingWindowSum / Float(silenceWindowSize)
            if average >= silenceThreshold {
                startIndex = max(0, index - trimPaddingSamples)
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
