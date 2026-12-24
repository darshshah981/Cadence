import Foundation

// Only the two switches read by the production audio preprocessor.
struct TranscriptionConfiguration {
    var trimSilence = true
    var normalizeAudio = true
}

@main
enum PreprocessProbe {
    typealias Output = (samples: [Float], leadingFrames: Int)
    typealias Pass = ([Float], TranscriptionConfiguration) -> Output

    @inline(never)
    static func measure(_ pass: Pass, _ input: [Float], _ settings: TranscriptionConfiguration) -> (Output, Double) {
        let start = DispatchTime.now().uptimeNanoseconds
        let output = pass(input, settings)
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        return (output, Double(elapsed) / 1_000)
    }

    static func compare(_ lhs: Output, _ rhs: Output) {
        precondition(lhs.leadingFrames == rhs.leadingFrames && lhs.samples.count == rhs.samples.count)
        let equal = lhs.samples.withUnsafeBytes { a in rhs.samples.withUnsafeBytes { b in a.elementsEqual(b) } }
        precondition(equal, "Changed decoder input")
    }

    static func summary(_ times: [Double]) -> String {
        let sorted = times.sorted()
        let median = (sorted[49] + sorted[50]) / 2
        return String(format: "%.2f / %.2f µs", median, sorted[94])
    }

    static func main() {
        let old = Baseline.preprocessWithOffset
        let new = TranscriptionAudioPreprocessor.preprocessWithOffset
        let settings = TranscriptionConfiguration()
        for seconds in [3, 10, 30] {
            let frames = seconds * 16_000
            var input = [Float](repeating: 0, count: frames)
            for index in 4_800..<(frames - 6_400) {
                input[index] = 0.22 * sin(Float(index) * 0.075)
            }
            for trim in [false, true] {
                for normalize in [false, true] {
                    let config = TranscriptionConfiguration(trimSilence: trim, normalizeAudio: normalize)
                    compare(old(input, config), new(input, config))
                }
            }
            var baseline = [Double](), current = [Double]()
            for i in 0..<100 {
                let first = measure(i.isMultiple(of: 2) ? old : new, input, settings)
                let second = measure(i.isMultiple(of: 2) ? new : old, input, settings)
                compare(first.0, second.0)
                baseline.append(i.isMultiple(of: 2) ? first.1 : second.1)
                current.append(i.isMultiple(of: 2) ? second.1 : first.1)
            }
            print("\(seconds)s • 100 pairs • median / p95 • baseline \(summary(baseline)) • current \(summary(current))")
        }
        for signal: [Float] in [[], [0], [-0.0, 0.98], [.nan, 0.2, -.infinity], [0.1, .nan, -0.2]] {
            compare(old(signal, settings), new(signal, settings))
        }
    }
}
