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
        var processed = samples
        var leadingFrames = 0

        if configuration.trimSilence {
            processed = trimSilence(in: processed, leadingFrames: &leadingFrames)
        }

        if configuration.normalizeAudio {
            processed = normalizeAudio(processed)
        }

        return (processed, leadingFrames)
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

    private static func trimSilence(in samples: [Float], leadingFrames: inout Int) -> [Float] {
        guard samples.count > silenceWindowSize else { return samples }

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
            return samples
        }

        let endIndex = paddedEnd(in: samples, minimumWindow: 0)
        guard endIndex > startIndex else {
            return samples
        }

        leadingFrames = startIndex
        return Array(samples[startIndex..<endIndex])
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

    private static func normalizeAudio(_ samples: [Float]) -> [Float] {
        let peak = samples.reduce(Float.zero) { max($0, abs($1)) }
        guard peak > 0.0001 else {
            return samples
        }

        let targetPeak: Float = 0.85
        let gain = min(targetPeak / peak, 8)
        guard gain > 1.05 else { return samples }

        return samples.map { sample in
            max(-1, min(1, sample * gain))
        }
    }
}
