import Foundation

// The polisher reads only this setting. Both bodies are extracted from source.
struct TranscriptionConfiguration {
    let appAwarePolishingEnabled: Bool
}

@main
enum PolishProbe {
    @inline(never)
    static func time(_ work: () -> AppAwarePolishResult) -> (AppAwarePolishResult, Double) {
        let start = DispatchTime.now().uptimeNanoseconds
        let result = work()
        return (result, Double(DispatchTime.now().uptimeNanoseconds - start) / 1000)
    }

    static func summary(_ times: [Double]) -> String {
        let sorted = times.sorted()
        return String(format: "median %.2f µs, p95 %.2f µs", (sorted[49] + sorted[50]) / 2, sorted[94])
    }

    static func main() {
        let short = "Please ask Nila whether the pilot is still tentative for Friday"
        let samples = [
            ("short", short),
            ("long", Array(repeating: short, count: 24).joined(separator: ". ")),
            ("multilingual", "Zoë, ¿puedes confirmar la reunión del viernes? 予定を教えてください。"),
            ("literal", "Keep “a  b” and https://example.test untouched.\nNext\tline")
        ]
        let writing = DictationTargetApplication(bundleIdentifier: "com.apple.mail", displayName: "Mail")
        let settings = TranscriptionConfiguration(appAwarePolishingEnabled: true)
        for (name, text) in samples {
            let old = { Baseline.apply(to: text, configuration: settings, targetApplication: writing) }
            let new = { AppAwareTextPolisher.apply(to: text, configuration: settings, targetApplication: writing) }
            var before = [Double](), after = [Double]()
            for i in 0...100 {
                let even = i.isMultiple(of: 2)
                let a = time(even ? old : new)
                let b = time(even ? new : old)
                precondition(a.0 == b.0 && a.0.insertionText.utf8.elementsEqual(b.0.insertionText.utf8))
                if i == 0 { continue }
                before.append(even ? a.1 : b.1)
                after.append(even ? b.1 : a.1)
            }
            print(name, "100 paired calls, identical UTF-8", summary(before), "→", summary(after))
        }
    }
}
