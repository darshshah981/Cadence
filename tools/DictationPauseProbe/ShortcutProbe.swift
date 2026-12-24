import Foundation

@main
enum ShortcutProbe {
    @inline(never)
    static func measure(_ operation: () -> String) -> (String, Double) {
        let start = DispatchTime.now().uptimeNanoseconds
        let output = operation()
        return (output, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000)
    }

    static func summary(_ times: [Double]) -> String {
        let sorted = times.sorted()
        return String(format: "median %.1f µs, p95 %.1f µs", (sorted[49] + sorted[50]) / 2, sorted[94])
    }

    static func main() {
        let bundle = "test.synthetic.editor"
        var shortcuts = (1...49).map { PersonalShortcut(trigger: "project \($0)", template: "Team \($0)") }
        shortcuts.append(.init(trigger: "project 42", template: "Atlas", scope: .application(bundle)))
        let text = "Send project 42 to project 8. Keep \"project 9\" and /project 7 unchanged."
        let matcher = ShortcutExpansionService.Matcher(shortcuts: shortcuts, bundleIdentifier: bundle)
        let before = { Baseline.expand(text, bundleIdentifier: bundle, shortcuts: shortcuts) }
        let after = { ShortcutExpansionService.expand(text, matcher: matcher) }
        precondition(before() == after() && after().hasPrefix("Send Atlas to Team 8."))
        var old: [Double] = [], prepared: [Double] = []
        for i in 0..<100 {
            let first = measure(i.isMultiple(of: 2) ? before : after)
            let second = measure(i.isMultiple(of: 2) ? after : before)
            precondition(first.0.utf8.elementsEqual(second.0.utf8))
            old.append(i.isMultiple(of: 2) ? first.1 : second.1)
            prepared.append(i.isMultiple(of: 2) ? second.1 : first.1)
        }
        print("100 paired expansions, 50 shortcuts, equal UTF-8")
        print("Recompile", summary(old))
        print("Prepared", summary(prepared))
    }
}
