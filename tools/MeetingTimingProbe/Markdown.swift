import AppKit
import Foundation
@testable import Cadence

/// No general clipboard or network. Markup is inspected as data, never opened.
@main @MainActor
struct MeetingMarkdownProbe {
    static func fail(_ reason: String) -> Never {
        print("Markdown check failed: \(reason)")
        exit(1)
    }

    static func main() throws {
        guard CommandLine.arguments.count == 2 else { fail("A private work directory is required") }
        let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let title = "Synthetic title\r\n# alternate heading\n![image](https://image.invalid/title)"
        let link = "[draft](https://example.invalid/quote)"
        let image = "![alternate](https://image.invalid/path)"
        let html = "<img src=\"https://image.invalid/html\" alt=\"example\">"
        let unicode = "Zoe\u{308} 🧑🏾‍💻 你好 مرحبا"
        let content = [link, image, html, unicode, "<https://example.invalid/automatic>"].joined(separator: " ")
        let mixed = content + "\r\n" + "```md\n" + content + "\r~~~~~~~~\r\n`````````\n" + content
        let original = "Original: " + mixed + "\n~~~~~~~~~~~~~~~"
        let note = MeetingNote(title: title, userNotes: mixed, transcriptSegments: [
            .init(text: original, startTime: 0, endTime: 2, origin: .final)
        ])
        let item = TranscriptHistoryItem(text: mixed, analyticsSessionID: "DO-NOT-EXPORT", composeOriginalText: original)
        let meeting = MeetingMarkdownFormatter.markdown(for: note)
        let history = TranscriptHistoryMarkdownFormatter.markdown(for: [item])
        let resultOnly = TranscriptHistoryMarkdownFormatter.markdown(for: [item], includeOriginals: false)
        let inline = "- " + LiteralMarkdown.inline("Notes · line 1") + " — " +
            LiteralMarkdown.inline("````````` " + content + " ~~~~~~~~") + "\n"
        guard meeting.contains(title), meeting.contains("Transcript block 1"),
              history.contains("**Original dictation**"), resultOnly.contains("## "),
              !resultOnly.contains("Original:"), !history.contains("DO-NOT-EXPORT") else { fail("Report fields") }
        let files = [("meeting", meeting), ("history", history), ("result", resultOnly), ("inline", inline)]
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let writer = SystemTextPasteboardWriter(pasteboard: board)
        for (name, text) in files {
            let url = work.appendingPathComponent(name + ".md")
            try text.write(to: url, atomically: true, encoding: .utf8)
            guard try Data(contentsOf: url) == Data(text.utf8),
                  name == "inline" || Data(text.utf8).range(of: Data(mixed.utf8)) != nil else { fail(name + " raw text") }
            let reader = try AttributedString(markdown: text, options: .init(interpretedSyntax: .full))
            guard reader.runs.allSatisfy({ $0.link == nil && $0.imageURL == nil }) else { fail(name + " active content") }
            let visible = String(reader.characters)
            for literal in [link, image, html, unicode, "`````````"] {
                guard visible.contains(literal) else { fail(name + " omitted " + literal) }
            }
            guard TranscriptCopyCommit.copyCurrent(text, using: writer, authorized: { true }),
                  let copied = NSPasteboard(name: board.name).string(forType: .string),
                  copied.utf8.elementsEqual(text.utf8) else { fail(name + " private pasteboard") }
            print("Foundation and private pasteboard passed: \(name) (\(text.utf8.count) bytes)")
        }
        let long = Array(repeating: mixed, count: 320).joined(separator: "\n")
        let longNote = MeetingNote(title: title, userNotes: long)
        let longItem = TranscriptHistoryItem(text: long, composeOriginalText: original)
        for name in ["meeting", "history"] {
            var milliseconds: [Double] = []
            for _ in 0..<9 {
                let start = DispatchTime.now().uptimeNanoseconds
                let text = name == "meeting" ? MeetingMarkdownFormatter.markdown(for: longNote)
                    : TranscriptHistoryMarkdownFormatter.markdown(for: [longItem])
                let url = work.appendingPathComponent("long-" + name + ".md")
                try text.write(to: url, atomically: true, encoding: .utf8)
                milliseconds.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                guard text.contains(long), try Data(contentsOf: url) == Data(text.utf8) else { fail(name + " long export") }
            }
            print(String(format: "%@ %@-byte input, nine format + atomic writes, median %.2f ms, maximum %.2f ms.",
                         name, String(long.utf8.count), milliseconds.sorted()[4], milliseconds.max()!))
        }
    }
}
