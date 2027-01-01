import Foundation

/// Public spellings only. The recognition index never sees personal dictionary
/// entries, previous utterances, screen contents or words in other applications.
struct CurrentSpeechVocabulary: Sendable {
    private final class Resource {}

    static let shared: Self = {
        let bundle = Bundle(for: Resource.self)
        let file = bundle.url(forResource: "CurrentSpeechVocabulary", withExtension: "txt")
        return Self(source: file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "")
    }()

    struct Term: Sendable {
        let name: String
        let category: String
        let forms: [String]
    }

    private struct Match: Sendable {
        let words: [String]
        let name: String
        let category: String
        let needsContext: Bool
    }

    let terms: [Term]
    private let index: [String: [Match]]

    /// One entry per line, with a preferred spelling followed by optional
    /// alternatives. A question mark guards that particular form. Ambiguous
    /// rows are not a reason to guess or to discard the rest of the file.
    init(source: String) {
        var section = ""
        var entries: [Term] = []
        var owners: [String: Set<String>] = [:]
        for row in source.split(whereSeparator: \.isNewline) {
            if row.first == "[", row.last == "]" {
                section = String(row.dropFirst().dropLast())
                continue
            }
            let forms = row.split(separator: "|").map(String.init)
            guard !section.isEmpty, let first = forms.first else { continue }
            let name = Self.spelling(first)
            guard !name.isEmpty else { continue }
            entries.append(Term(name: name, category: section, forms: forms))
            for form in forms {
                owners[Self.spelling(form).lowercased(), default: []].insert(name)
            }
        }
        var index: [String: [Match]] = [:]
        for entry in entries {
            for form in entry.forms {
                let key = Self.spelling(form).lowercased()
                let parts = key.split(separator: " ").map(String.init)
                guard let first = parts.first, owners[key]?.count == 1 else { continue }
                index[first, default: []].append(Match(
                    words: parts, name: entry.name, category: entry.category,
                    needsContext: form.first == "?"
                ))
            }
        }
        self.terms = entries
        self.index = index.mapValues { $0.sorted { $0.words.count > $1.words.count } }
    }

    private static func spelling(_ form: String) -> String {
        form.first == "?" ? String(form.dropFirst()) : form
    }

    // Keep compounds and identifiers intact. App-scoped aliases, quotes,
    // snippets, paths and other protected spans are removed by the caller.
    private static let token = try! NSRegularExpression(
        pattern: #"[\p{L}\p{M}\p{N}_]+(?:[.\-·][\p{L}\p{M}\p{N}_]+)*\+?"#
    )

    private struct Word {
        let key: String
        let range: Range<String.Index>
        let adjacent: Bool
        let sentence: Int
    }

    func format(_ text: String) -> String {
        guard !text.isEmpty, !index.isEmpty else { return text }
        var words: [Word] = []
        var previous = text.startIndex
        var sentence = 0
        for match in Self.token.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let gap = text[previous..<range.lowerBound]
            if gap.contains(where: { $0.isNewline || ".!?;".contains($0) }) { sentence += 1 }
            words.append(Word(
                key: text[range].lowercased(), range: range,
                adjacent: gap.allSatisfy({ $0.isWhitespace && !$0.isNewline }), sentence: sentence
            ))
            previous = range.upperBound
        }
        var output = ""
        var start = text.startIndex
        var i = 0
        while i < words.count {
            defer { i += 1 }
            guard let matches = index[words[i].key] else { continue }
            let lower = words[i].range.lowerBound
            if lower != text.startIndex, "@#$/\\-".contains(text[text.index(before: lower)]) { continue }
            for match in matches {
                let end = i + match.words.count
                guard end <= words.count, (1..<match.words.count).allSatisfy({
                    words[i + $0].adjacent && words[i + $0].key == match.words[$0]
                }) else { continue }
                let upper = words[end - 1].range.upperBound
                if upper != text.endIndex, "@/\\-".contains(text[upper]) { continue }
                let spoken = text[lower..<upper]
                guard !match.needsContext || Self.supported(match, at: i..<end, in: words) else {
                    // A protected multi-word name must not fall through to
                    // a shorter rewrite of one part of the same phrase.
                    i = end - 1
                    break
                }
                // An unchanged common phrase can end where a longer product
                // begins, as in “open weights” and “Weights and Biases”.
                // Reconsider the last word without rewriting the phrase.
                if !match.needsContext, match.words.count > 1,
                   match.name == match.name.lowercased(), spoken.lowercased() == match.name {
                    i = end - 2
                    break
                }
                i = end - 1
                if spoken == match.name { break }
                var preferred = match.name
                // Common phrases provide recognition hints. Preserve existing
                // capitalization, especially at the start of a sentence.
                if preferred == preferred.lowercased() {
                    if spoken.lowercased() == preferred { break }
                    if spoken.first?.isUppercase == true {
                        preferred = preferred.prefix(1).uppercased() + preferred.dropFirst()
                    }
                }
                output += text[start..<lower]
                output += preferred
                start = upper
                break
            }
        }
        guard start != text.startIndex else { return text }
        output += text[start...]
        return output
    }

    private static let technology: Set<String> = [
        "ai", "agent", "agents", "agentic", "model", "models", "llm", "gpt", "chatgpt", "openai",
        "anthropic", "claude", "codex", "gemini", "api", "sdk", "cli", "app", "apps", "plugin",
        "plugins", "software", "coding", "developer", "developers", "repository", "repo", "github",
        "framework", "database", "backend", "frontend", "server", "cloud", "platform", "deployment",
        "deploy", "deployed", "hosting", "authentication", "package", "packages", "tokenization",
        "compiler", "xcode", "swiftui", "figma", "unreal", "nvidia", "startup", "startups", "founder",
        "founders", "ceo", "funding", "valuation", "investor", "investors", "accelerator", "ipo",
        "prompt", "prompts", "workspace", "dashboard", "macos", "ios", "iphone", "android", "adobe",
        "antigravity", "gpu", "gpus", "tokenizer", "inference", "latency", "benchmark", "benchmarks",
        "ide", "microsoft", "google", "apple", "chipset", "chips",
        "copilot", "chatbot", "saas", "postgres", "aws", "azure", "open-source", "python"
    ]
    private static let toolVerbs: Set<String> = [
        "open", "launch", "install", "installed", "uninstall", "update", "upgrade", "enable", "disable",
        "download", "downloaded", "deploy", "configure", "integrate", "compare", "using", "try"
    ]

    /// Context comes from the same short stretch of spoken prose. Never
    /// promote an isolated homophone just because an app happens to be open.
    private static func supported(_ match: Match, at span: Range<Int>, in words: [Word]) -> Bool {
        let i = span.lowerBound
        let end = span.upperBound
        let sentence = words[i].sentence
        let left = words[max(0, i - 6)..<i].filter { $0.sentence == sentence }.map(\.key)
        let right = words[end..<min(words.count, end + 6)].filter { $0.sentence == sentence }.map(\.key)
        let previous = left.last ?? ""
        let next = right.first ?? ""
        let context = Set(left + right)
        let technical = !technology.isDisjoint(with: context)
        let direct = toolVerbs.contains(previous)
        if match.category == "Bay Area" {
            guard !["a", "the", "another", "my", "our", "that", "beautiful"].contains(previous) else {
                return false
            }
            return ["in", "to", "from", "near", "at", "via", "around", "towards", "toward"].contains(previous)
                || !context.isDisjoint(with: ["california", "sf", "francisco", "oakland", "caltrain", "airport"])
        }
        if match.category == "People" {
            // A personal introduction, contact or recipient is not evidence
            // for substituting a public figure with a similar full name.
            guard !left.contains(where: { [
                "dear", "hi", "hey", "call", "email", "text", "invite", "meet", "met", "message", "contact",
                "cc", "ping", "meeting", "colleague", "coworker"
            ].contains($0) }), !context.contains("friend") else { return false }
            let research = left.suffix(2).elementsEqual(["read", "about"])
                || left.suffix(2).elementsEqual(["look", "up"])
                || left.suffix(3).elementsEqual(["the", "work", "of"])
            return research || technical || !context.isDisjoint(with: [
                "essay", "lecture", "research", "paper", "keynote", "conference", "interview",
                "podcast", "talk", "investor", "talks", "founder", "researcher", "professor",
                "article", "nvidia", "profile", "authored", "investment", "cofounder", "published"
            ])
        }
        switch match.name {
        case "AI":
            guard !["plan", "option", "grade", "answer", "part", "section", "point", "version"].contains(previous)
                else { return false }
            return technical || words.count == 2 || !context.isDisjoint(with: [
                "artificial", "intelligence", "generative", "research", "safety", "powered", "generated",
                "field", "lab", "labs", "tools", "workflows", "industry", "automation", "machine", "learning"
            ]) || ["use", "using", "about", "with", "in", "on", "of", "for"].contains(previous)
        case "LinkedIn":
            guard !["is", "was", "were", "are", "be", "been", "get", "got", "being"].contains(previous),
                  !["the", "a", "an", "my", "our", "your", "these", "that", "this", "their", "his", "her"].contains(next)
            else { return false }
            return direct || ["on", "via", "from", "to", "my", "your"].contains(previous)
                || ["profile", "post", "jobs", "messages", "recruiter", "account", "page"].contains(next)
        case "WeChat", "FaceTime", "iMessage", "iPad", "iPhone", "iCloud", "AirPlay":
            return ["on", "via", "over", "in", "using", "from", "my", "your", "his", "her", "an",
                    "open", "launch", "install", "enable", "disable", "update"].contains(previous)
                || ["app", "account", "settings", "backup", "pro", "plus", "mini"].contains(next)
        case "Whatnot", "ServiceNow", "OpenSea", "Robinhood", "OneNote", "OneDrive", "Glean", "Abridge",
             "Salesforce", "Snowplow", "PitchBook", "OpenRouter", "TestFlight", "Dropbox", "PowerPoint",
             "Bandcamp", "GarageBand", "FigJam", "Photoshop", "Headspace", "BigQuery", "Mixpanel":
            let brand = !context.isDisjoint(with: [
                "microsoft", "apple", "office", "beta", "investor", "valuation", "acquisition", "startup",
                "vendor", "subscription", "account", "company", "download", "installed", "dashboard", "api", "sdk"
            ])
            return brand || ["in", "into", "on", "via", "using", "from", "open", "launch", "install"].contains(previous)
                || ["app", "account", "link", "profile", "deck", "presentation"].contains(next)
        case "Antigravity":
            guard !["a", "an", "the", "this", "that"].contains(previous),
                  context.isDisjoint(with: ["chair", "chairs", "boots", "physics", "treadmill"]) else { return false }
            return direct || technical || context.contains("editor")
        case "Neon", "Neon Medium":
            guard !["a", "an", "the", "this", "that"].contains(previous),
                  context.isDisjoint(with: ["lamp", "lights", "light", "glow", "neon-lit", "green",
                                            "pink", "blue", "sign", "signs", "color", "paint"]) else { return false }
            return direct || technical || context.contains("postgresql")
                || (previous == "use" && match.name == "Neon Medium")
        case "Haiku", "Sonnet", "Opus":
            guard !["a", "the", "an", "his", "her", "my", "their"].contains(previous),
                  context.isDisjoint(with: ["poem", "poetry", "syllables", "composer", "music"]) else {
                return false
            }
            return !context.isDisjoint(with: ["anthropic", "claude", "copilot", "llm", "haiku", "sonnet", "opus"])
        case "Fireworks":
            return !context.isDisjoint(with: ["model", "models", "provider", "inference", "hosting", "together"])
                && context.isDisjoint(with: ["show", "display", "firework", "summer", "festival", "sky"])
        case "VoiceOver":
            return !context.isDisjoint(with: ["accessibility", "mac", "apple", "macos", "ios", "iphone", "ipad",
                                              "rotor", "screenreader", "enable", "disable"])
                && !["a", "the", "my", "your", "his", "her"].contains(previous)
        case "Meta":
            return !context.isDisjoint(with: ["facebook", "instagram", "ray-ban", "whatsapp", "snapdragon", "quest",
                                              "zuckerberg", "llama", "glasses", "platforms", "nvidia", "alphabet",
                                              "amazon", "apple", "microsoft", "google", "openai", "valuation"])
                || (["at", "from", "by", "with"].contains(previous) && technical)
        case "Snapdragon":
            return !context.isDisjoint(with: ["qualcomm", "chip", "chips", "chipset", "samsung", "android",
                                              "processor", "mobile", "platform", "elite", "gen", "smartphone"])
        case "Windows":
            return !context.isDisjoint(with: ["microsoft", "linux", "mac", "macos", "laptop", "pc", "os",
                                              "desktop", "update", "installer"]) && previous != "the"
        case "OpenAPI":
            return ["spec", "docs", "specification", "schema", "document", "generator", "definition"].contains(next)
        case "Midjourney":
            return direct || technical || !context.isDisjoint(with: [
                "image", "images", "art", "generator", "generate", "generated", "prompt", "discord"
            ])
        case "Chromium":
            return !context.isDisjoint(with: ["browser", "browsers", "chrome", "engine", "edge", "electron", "web"])
        case "Terraform":
            return direct || technical || !context.isDisjoint(with: ["hashicorp", "infrastructure", "kubernetes"])
        case "Weights & Biases":
            if ["are", "were", "can", "may", "of", "for", "from", "in"].contains(next) { return false }
            return ["open", "launch", "install"].contains(previous)
                || ["dashboard", "integration", "workspace", "account", "platform"].contains(next)
                || (["in", "on", "into", "to", "via"].contains(previous)
                    && !context.isDisjoint(with: ["logged", "runs", "experiments", "tracking", "wandb"]))
        case "go-to-market":
            return ["plan", "playbook", "motion", "strategy", "team", "approach", "budget"].contains(next)
        case "NVIDIA":
            return technical || !context.isDisjoint(with: [
                "geforce", "cuda", "rtx", "blackwell", "jensen", "huang", "semiconductor", "graphics"
            ])
        case "Cohere":
            return !context.isDisjoint(with: ["anthropic", "openai", "nvidia", "llm", "inference", "amazon",
                                              "bedrock", "mistral", "startup", "founder", "ai", "embeddings"])
        case "Telegram", "Twitch":
            guard !["eye", "eyes", "muscle", "a", "the", "my"].contains(previous) else { return false }
            return direct || ["via", "on", "in", "from", "using", "through"].contains(previous)
                || ["stream", "streams", "channel", "app", "chat", "handle", "account"].contains(next)
        case "Codex CLI", "Codex SDK", "Codex app", "OpenAI Codex":
            return context.isDisjoint(with: ["audio", "video", "media", "compression", "encoding", "encoder",
                                              "encode", "playback", "formats", "container"])
        case "Codex":
            if !context.isDisjoint(with: ["audio", "video", "media", "compression", "encoding",
                                          "ancient", "medieval", "manuscript", "aztec"]) { return false }
            let request = previous == "ask" || previous == "asked" || previous == "asking"
                || previous == "openai" || left.suffix(2).elementsEqual(["prompt", "for"])
            if match.words.first != "codex" {
                // Both tool names may be misheard in a comparison. Check the
                // adjacent product against the original words, without a
                // second pass over already corrected or personal spellings.
                let pairedCode = technical && context.isDisjoint(with: ["google", "gcp"])
                    && ["cloud", "clawed"].contains { sound in
                        let product = [sound, "code"]
                        let joins = ["and", "with", "or", "versus", "vs"]
                        return (joins.contains(next) && right.dropFirst().prefix(2).elementsEqual(product))
                            || (joins.contains(previous) && left.dropLast().suffix(2).elementsEqual(product))
                    }
                let peer = pairedCode || !context.isDisjoint(with: ["claude", "chatgpt", "openai", "copilot", "gemini"])
                return request || (peer && ["use", "using", "compare", "try", "and", "with", "or", "versus", "vs"].contains(previous))
            }
            return request || direct || technical || words.count == 1
        case "ChatGPT":
            return technical || ["ask", "asked", "into", "open", "to", "with", "in", "using"].contains(previous)
        case "Claude":
            return ["ask", "asked", "asking"].contains(previous) && next == "to"
        case "Claude Design":
            return !context.isDisjoint(with: ["anthropic", "claude", "figma"]) && !context.contains("google")
        case "Claude Code", "Claude Desktop", "Claude Cowork", "Claude Opus", "Claude Sonnet", "Claude Haiku":
            guard previous != "google", !context.contains("gcp") else { return false }
            return direct || ["ask", "asked", "using", "want", "in", "with"].contains(previous)
                || technical
        case "Mercor":
            return !context.isDisjoint(with: ["team", "hiring", "job", "jobs", "role", "roles", "recruiter",
                                              "recruiting", "candidate", "interview", "position", "application",
                                              "founder", "company", "startup", "valuation", "funding", "platform"])
        case "Lumen":
            guard previous.first?.isNumber != true,
                  context.isDisjoint(with: ["bulb", "light", "lights", "brightness", "watts",
                                            "watt", "output", "hours", "artery", "intestinal"]) else { return false }
            return direct || technical || words.count == 1
        case "Nanite":
            return direct || technical || context.contains("geometry") || words.count == 1
        case "Clay", "Figure", "Block", "Square", "Matter", "Bun", "Box", "Bolt", "Loop", "Cruise",
             "Scale", "Flow", "Warp", "Render", "Linear", "Signal", "Modal", "Wise", "Rust", "Swift",
             "Oracle", "Stripe", "Sage", "Ramp", "Blender", "Unity", "Terminal", "Playwright", "Bench":
            let company = !context.isDisjoint(with: ["company", "startup", "ceo", "valuation", "founder"])
            let software = !context.isDisjoint(with: ["api", "sdk", "plugin", "app", "figma", "repository"])
            return !["the", "a", "an", "of", "some", "made"].contains(previous)
                && (company || software || ["open", "install", "launch"].contains(previous))
        case "Vercel", "Supabase":
            return !context.isDisjoint(with: ["deploy", "deployment", "hosting", "website", "authentication",
                                              "database", "postgres", "vercel", "supabase", "backend", "api"])
        case "Hugging Face":
            return technical || !context.isDisjoint(with: ["weights", "datasets", "download", "checkpoint"])
        case "Cadence":
            return direct || !context.isDisjoint(with: ["dictation", "compose", "transcription", "microphone",
                                                        "whisper", "wispr", "shortcut", "app"])
        case "Runway":
            return !context.isDisjoint(with: ["video", "sora", "generate", "generative", "ai"])
                && !["a", "the", "our", "airport"].contains(previous)
        case "Copilot":
            guard context.isDisjoint(with: ["flight", "flights", "aircraft", "plane", "pilot", "crew",
                                            "captain", "airline", "flying", "flew", "cockpit", "runway"]) else {
                return false
            }
            if !context.isDisjoint(with: ["microsoft", "github", "365", "azure", "windows", "office",
                                          "seats", "license", "licenses", "subscriptions", "chat", "enterprise"]) {
                return true
            }
            return !["a", "the", "our", "my", "his", "her"].contains(previous) && (direct || technical)
        case "Cursor":
            return !["the", "a", "my", "your", "this", "its", "text", "mouse"].contains(previous)
                && (direct || technical || ["in", "into", "with"].contains(previous))
        case "Apple":
            return !["a", "an", "the"].contains(previous) && (technical
                || !context.isDisjoint(with: ["mac", "macbook", "watch", "ipad", "airpods", "wwdc"]))
        case "Slack", "Zoom", "Teams", "Discord", "Threads":
            return direct || ["on", "via", "using", "into"].contains(previous)
                || (technical && !["a", "the", "some"].contains(previous))
        default:
            guard !["a", "an", "my", "some", "our", "that", "this", "their"].contains(previous) else {
                return false
            }
            return direct || technical
        }
    }
}
