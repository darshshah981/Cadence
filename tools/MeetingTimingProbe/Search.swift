import Foundation
@testable import Cadence

/// Synthetic meeting only. Measure indexing, each query and export separately.
@main
struct MeetingSearchProbe {
    static func main() {
        let n = 1_500
        let simple = "The garden team reviewed the layout and recorded that the fence needs repainting."
        let money = "Decision: Start the pilot on 12 May 2027.\nOnly if the cap remains $12.50.\nOtherwise the trial is deferred."
        let segment = TranscriptSegment(text: money, startTime: 12.5, endTime: 16.2, origin: .liveDraft)
        let note = MeetingNote(userNotes: (0..<n).map { _ in simple }.joined(separator: "\n"), transcriptSegments: [segment])
        func measure<T>(_ f: () -> T) -> (T, Double) {
            let start = DispatchTime.now().uptimeNanoseconds
            let result = f()
            return (result, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        var inputs = [Double](), plain = [Double](), amounts = [Double](), dates = [Double](), exports = [Double]()
        for _ in 0..<9 {
            let (result, elapsed) = measure { MeetingEvidence.forSearch(in: note) }
            guard let evidence = result else { exit(2) }
            inputs.append(elapsed)
            let (text, a) = measure { evidence.matches(.init("pilot")) }
            let (amount, b) = measure { evidence.matches(.init("pilot $12.50")) }
            let (date, c) = measure { evidence.matches(.init("pilot 12 May 2027")) }
            let (markdown, d) = measure { MeetingMarkdownFormatter.markdown(for: note) }
            let exact = [text, amount, date].allSatisfy { hits in
                hits.count == 1 && hits.first?.entry.segmentID == segment.id
                    && hits.first?.entry.sourceLines.map(String.init) == money
            }
            if !exact || !markdown.contains("12.50") {
                print("mismatch", text.count, amount.count, date.count, markdown.contains("12.50"))
                exit(3)
            }
            plain.append(a)
            amounts.append(b)
            dates.append(c)
            exports.append(d)
        }
        print("lines", n + 3, "input UTF-8", note.userNotes.utf8.count + money.utf8.count)
        for (kind, values) in [("collect", inputs), ("subject", plain), ("amount", amounts), ("date", dates), ("markdown", exports)] {
            print(kind, "n", values.count, "median_ms", median(values), "max_ms", values.max()!)
        }
    }
}
