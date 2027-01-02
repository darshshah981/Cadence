# Cadence speech vocabulary

Dictation and Compose use the same selected speech model. In **Settings → Dictation → Dictionary**, **Built-in vocabulary** turns recognition hints and spelling corrections on or off together. It starts on. Your saved spellings and application-specific rules remain in place either way.

## What's included

The [bundled dictionary](../Cadence/Supporting/CurrentSpeechVocabulary.txt) contains 2,511 preferred spellings and 603 alternatives. It covers widely used newer language alongside established names that a speech recognizer can easily get wrong.

| Section | Entries | Examples |
| --- | ---: | --- |
| AI labs and models | 318 | OpenAI, Claude Code, ChatGPT, Codex, Google Antigravity, Gemini Notebook |
| AI and computing terms | 266 | AI, MCP, prompt injection, vibe coding, context window |
| Developer tools and products | 622 | Lumen, Nanite, Unreal Engine, Cursor, GitHub Copilot, Apple Intelligence |
| Companies and startups | 374 | Mercor, NVIDIA, CoreWeave, eBay, Stripe, Waymo |
| Investors and institutions | 140 | Y Combinator, a16z, Sequoia Capital, Stanford HAI |
| People | 369 | Fei-Fei Li, Jensen Huang, Sam Altman, Andrej Karpathy, Brendan Foody |
| Bay Area | 104 | Palo Alto, San Francisco, Sand Hill Road, Sunnyvale |
| Everyday vocabulary | 318 | doomscrolling, brain rot, parasocial, rage bait, quiet quitting |

OpenAI [released the original Whisper models on September 21, 2022](https://openai.com/index/whisper/). The [model card](https://github.com/openai/whisper/blob/main/model-card.md) and [training paper](https://cdn.openai.com/papers/whisper.pdf) describe the data without giving an exact cutoff for the audio used to train [Base English](https://huggingface.co/openai/whisper-base.en). September 2022 is the reference date for this collection. A word's inclusion says nothing about whether it appeared in training. Some names predate the release, and some older words acquired a new meaning later.

The language review drew on [Oxford University Press](https://corp.oup.com/word-of-the-year/), [Cambridge](https://www.cam.ac.uk/news/cambridge-dictionary-reveals-word-of-the-year-2025) and [Collins](https://www.collinsdictionary.com/hi/woty). The technology review used [YC companies](https://www.ycombinator.com/companies), [YC people](https://www.ycombinator.com/people), [Sequoia's portfolio](https://www.sequoiacap.com/our-companies/), [a16z's consumer AI survey](https://a16z.com/100-gen-ai-apps-7/) and product material from [OpenAI](https://openai.com/index/chatgpt-for-your-most-ambitious-work/), [Anthropic](https://www.anthropic.com/news/product) and [Google](https://blog.google/innovation-and-ai/technology/developers-tools/google-io-2026-developer-highlights/). This is a curated snapshot. Older names remain useful in speech, even when a product changes its branding.

## How it works

1. **During recognition**, Base English and Large v3 Turbo can favor a familiar continuation after the decoder has already produced part of the spelling. Each uses its own tokenizer. The model, vocabulary size, stop token and silence token must match before Cadence can apply a hint. A name alone cannot seed the first token. A person's first name cannot fill in a surname. Stronger stop and no-speech signals take precedence over a suggested continuation. The original training weights and tokenizer vocabulary stay intact.
2. **Before delivery**, Cadence checks the words it actually heard. It matches whole words, tries longer names first and uses up to six words on either side in the same sentence for ambiguous forms. The formatter skips protected text such as code, links and literal spans. Personal matches take priority, including conflicts that Cadence leaves unresolved. Dictation considers the destination's rules, while Compose uses global spellings for spoken instructions and refinements.
3. **The boundaries matter.** A spelling change cannot retroactively trigger a shortcut expansion or a request to press Return. Spellings apply to what is delivered. The original recognition can differ from a corrected spelling. The public recognition index never reads history, private dictionary entries, the destination app or screen contents. Meeting transcription stays separate. These additions make no network requests and leave any existing Compose provider choice unchanged.

| Spoken or recognized text | Intended result |
| --- | --- |
| Ask codecs to review the repository | Ask Codex to review the repository |
| Use codecs and cloud code in the same repository | Use Codex and Claude Code in the same repository |
| Update the video codecs | Keep “video codecs” |
| I have an interview with Merkur | Use “Mercor” |
| Open lumen and enable nanite in Unreal Engine | Use “Lumen” and “Nanite” |
| A 900 lumen bulb | Keep “lumen” |
| Git Hub co-pilot | Use “GitHub Copilot” |
| The co-pilot flew the aircraft | Keep “co-pilot” |
| My linked in profile | Use “LinkedIn” |
| The docs are linked in the app | Keep “linked in” |

## Maintaining the list

Each section heading uses square brackets. Each line starts with the preferred spelling. Additional forms are separated by `|`. A leading `?` means the particular form needs a context check. For example, `Mercor|?Merkor` allows capitalization of the exact name and requires a hiring or company cue for the alternate spelling. `?Lumen` requires context even for the preferred spelling, with a separate allowance for the name alone.

Keep each form unique after case folding. Full names belong in the People section. Avoid mapping isolated first names, company competitors, broad homophones or ordinary words to a particular person or product. Use explicit rules for ambiguous contexts in [CurrentSpeechVocabulary.swift](../Cadence/Models/CurrentSpeechVocabulary.swift). Add a positive example and an ordinary-language counterexample to [the vocabulary checks](../CadenceTests/CurrentSpeechVocabularyTests.swift). The [decoder hints](../Cadence/Services/SpeechVocabularyHints.swift) take only preferred spellings.

Use the [offline comparison instructions](../tools/DictationPauseProbe/README.md#public-ai-terms-comparison) to check real recordings. Count exact spelling separately from whole-transcript word errors. Keep new audio out of the repository and record misses as well as improvements in [the evidence log](cadence-development-evidence.md).
