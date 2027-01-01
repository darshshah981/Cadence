import Accelerate
import Foundation

/// Attenuate a persistent background on short 16 kHz spoken clips. No
/// microphone access, extra model, learned noise profile or cross-clip state.
/// Noise reduction and decoder-only leading context are mutually exclusive.
enum SpokenNoiseReduction {
    private static let hop = 160
    private static let length = 400
    private static let size = 512
    private static let half = size / 2
    private static let window: [Float] = (0..<length).map { i in
        0.5 * (1 - cos(2 * Float.pi * Float(i) / Float(length - 1)))
    }

    /// Only the decoder sees this array. Keep the original frames for the
    /// speech gate, preview matching, durations and any recording metadata.
    static func decoderInput(_ input: [Float]) -> [Float] {
        if let filtered = reduced(input) { return filtered }
        guard (16_001...32_000).contains(input.count), !Task.isCancelled,
              vDSP.sumOfMagnitudes(input).isFinite, vDSP.maximumMagnitude(input) <= 1 else { return input }

        // A quick key-down can leave almost no lead-in to a first syllable.
        // Estimate a quiet floor and a typical speech level in 10 ms windows.
        // Exclude the last window at the release boundary.
        let levels = stride(from: 0, to: input.count - hop, by: hop).map { start in
            vDSP.rootMeanSquare(input[start..<(start + hop)])
        }
        let ranked = levels.sorted()
        let quietCount = ranked.count * 15 / 100
        let floor = ranked.prefix(quietCount).reduce(0, +) / Float(quietCount)
        let speech = ranked[(ranked.count - 1) * 9 / 10]
        guard speech >= 0.01, speech > 4 * floor,
              levels.prefix(17).contains(where: { $0 > max(2 * floor, 0.2 * speech) }) else { return input }

        // The onset is within 160 ms of the start. Supply 320 ms of quiet
        // context immediately, with no extra capture time or second prediction.
        return [Float](repeating: 0, count: 32 * hop) + input
    }

    static func reduced(_ input: [Float]) -> [Float]? {
        guard (24_001...480_000).contains(input.count), !Task.isCancelled,
              vDSP.sumOfMagnitudes(input).isFinite, vDSP.maximumMagnitude(input) <= 1,
              let frame = Frame(), noiseFrames(in: input, frame: frame) != nil,
              let filtered = highPass(input), !Task.isCancelled,
              let quiet = noiseFrames(in: filtered, frame: frame) else { return nil }

        var background = [Float](repeating: 0, count: half + 1)
        for offset in quiet {
            frame.analyze(filtered, startingAt: offset)
            for k in 0...half { background[k] += frame.power(k) }
        }
        let average = 1 / Float(quiet.count)
        for k in 0...half { background[k] = max(background[k] * average, 1e-12) }

        // A 6 dB floor retains weak consonants. Overlap both ends so the
        // opening syllable and last partial frame never fade to zero.
        var previous = [Float](repeating: 0, count: half + 1)
        var output = [Float](repeating: 0, count: filtered.count + 2 * hop + length)
        var normalization = [Float](repeating: 0, count: output.count)
        let last = (filtered.count + 2 * hop - length + hop - 1) / hop
        // Each hop is 10 ms. On brief replies give the current frame 32%
        // of the estimate so a consonant after a pause can open the filter
        // quickly. Longer speech keeps the smoother 8% update.
        let alpha: Float = input.count <= 4 * 16_000 ? 0.68 : 0.92
        for index in 0...last {
            guard !Task.isCancelled else { return nil }
            let start = index * hop
            frame.analyze(filtered, startingAt: start - hop)
            for k in 0...half {
                let power = frame.power(k)
                let ratio = power / background[k]
                let estimate = alpha * (previous[k] / background[k]) + (1 - alpha) * max(ratio - 1, 0)
                let gain = max(0.5, min(1, estimate / (1 + estimate)))
                previous[k] = gain * gain * power
                frame.attenuate(k, gain: gain)
            }
            frame.synthesize()
            for n in 0..<length {
                let weight = window[n]
                output[start + n] += frame.time[n] * weight
                normalization[start + n] += weight * weight
            }
        }
        var result = [Float](repeating: 0, count: input.count)
        for n in result.indices {
            let position = n + hop
            let scale = normalization[position]
            guard scale > 1e-6 else { return nil }
            result[n] = min(0.98, max(-0.98, output[position] / scale))
        }
        return result
    }

    /// Estimate from the quietest 15% of complete windows, never just the
    /// opening. Require a measurable floor and speech-band variation both
    /// before and after rejecting rumble. Flat sound and quiet rooms bypass.
    private static func noiseFrames(in samples: [Float], frame: Frame) -> [Int]? {
        let count = (samples.count - length) / hop + 1
        let quietCount = max(3, count * 15 / 100)
        var levels = [Float]()
        levels.reserveCapacity(count)
        for i in 0..<count {
            let start = i * hop
            levels.append(vDSP.rootMeanSquare(samples[start..<(start + length)]))
        }
        let quietLevels = levels.sorted().prefix(quietCount)
        let floor = quietLevels.reduce(0, +) / Float(quietCount)
        // A drop of more than about 4.4 dB below the estimated floor
        // suggests gaps between words or intermittent sounds. A persistent
        // fan or hum remains measurable even in the quietest window.
        guard floor >= 0.003, let minimum = quietLevels.first, minimum >= 0.6 * floor,
              !Task.isCancelled else { return nil }
        var energies: [(start: Int, power: Float)] = []
        energies.reserveCapacity(count)
        for i in 0..<count {
            let start = i * hop
            frame.analyze(samples, startingAt: start)
            var energy: Float = 0
            for k in 5..<128 { energy += frame.power(k) }
            energies.append((start, energy))
        }
        energies.sort { $0.power < $1.power }
        let quiet = energies.prefix(quietCount)
        let noise = quiet.reduce(Float.zero) { $0 + $1.power } / Float(quietCount)
        let loud = energies[(count - 1) * 9 / 10].power
        let snr = 10 * log10(loud / max(noise, 1e-12))
        guard (3.5...22).contains(snr) else { return nil }
        return quiet.map(\.start)
    }

    private static func highPass(_ input: [Float]) -> [Float]? {
        // 80 Hz second-order Butterworth at a fixed 16 kHz sample rate.
        let angle = 2 * Double.pi * 80 / 16_000
        let alpha = sin(angle) / sqrt(2)
        let a0 = 1 + alpha
        let b = (1 + cos(angle)) * 0.5 / a0
        var coefficients = [b, -2 * b, b, -2 * cos(angle) / a0, (1 - alpha) / a0]
        guard let setup = vDSP_biquad_CreateSetup(&coefficients, 1) else { return nil }
        defer { vDSP_biquad_DestroySetup(setup) }
        var delay = [Float](repeating: 0, count: 4)
        var result = [Float](repeating: 0, count: input.count)
        vDSP_biquad(setup, &delay, input, 1, &result, 1, vDSP_Length(input.count))
        return result
    }

    /// Reuse one spectrum for the entire clip. The packed real FFT places
    /// DC and Nyquist in the real and imaginary parts of index zero.
    private final class Frame {
        private let plan: FFTSetup
        private var samples = [Float](repeating: 0, count: size)
        private var real = [Float](repeating: 0, count: half)
        private var imaginary = [Float](repeating: 0, count: half)
        private(set) var time = [Float](repeating: 0, count: size)

        init?() {
            guard let plan = vDSP_create_fftsetup(9, FFTRadix(kFFTRadix2)) else { return nil }
            self.plan = plan
        }

        deinit { vDSP_destroy_fftsetup(plan) }

        func analyze(_ input: [Float], startingAt start: Int) {
            if start >= 0 && start + length <= input.count {
                input.withUnsafeBufferPointer { source in
                    vDSP_vmul(source.baseAddress! + start, 1, window, 1, &samples, 1, vDSP_Length(length))
                }
            } else {
                for i in 0..<length {
                    let index = start + i
                    samples[i] = input.indices.contains(index) ? input[index] * window[i] : 0
                }
            }
            samples.withUnsafeBufferPointer { source in
                real.withUnsafeMutableBufferPointer { r in
                    imaginary.withUnsafeMutableBufferPointer { im in
                        var split = DSPSplitComplex(realp: r.baseAddress!, imagp: im.baseAddress!)
                        source.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                        }
                        vDSP_fft_zrip(plan, &split, 1, 9, FFTDirection(FFT_FORWARD))
                    }
                }
            }
        }

        @inline(__always) func power(_ k: Int) -> Float {
            if k == 0 { return real[0] * real[0] }
            if k == half { return imaginary[0] * imaginary[0] }
            return real[k] * real[k] + imaginary[k] * imaginary[k]
        }

        @inline(__always) func attenuate(_ k: Int, gain: Float) {
            if k < half { real[k] *= gain }
            if k > 0 { imaginary[k == half ? 0 : k] *= gain }
        }

        func synthesize() {
            real.withUnsafeMutableBufferPointer { r in
                imaginary.withUnsafeMutableBufferPointer { im in
                    time.withUnsafeMutableBufferPointer { output in
                        var split = DSPSplitComplex(realp: r.baseAddress!, imagp: im.baseAddress!)
                        vDSP_fft_zrip(plan, &split, 1, 9, FFTDirection(FFT_INVERSE))
                        output.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                            vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(half))
                        }
                        var scale = 1 / Float(2 * size)
                        vDSP_vsmul(output.baseAddress!, 1, &scale, output.baseAddress!, 1, vDSP_Length(size))
                    }
                }
            }
        }
    }
}
