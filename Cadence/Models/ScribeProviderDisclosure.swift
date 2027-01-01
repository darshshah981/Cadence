import Foundation

enum ScribeProviderDisclosure {
    /// Version 2 removed the selection/intent contract. Version 3 clarifies
    /// provider-specific retention and downstream API terms. Only affected
    /// connections require review, including after a process restart.
    static func version(for kind: ScribeProviderKind) -> Int {
        switch kind {
        case .deepSeek, .openRouter: return 3
        case .openAIDirect, .advanced, .legacyLocal: return 2
        }
    }

    static let deepSeekTitle = "Use DeepSeek for Compose"
    static let deepSeekPrivacyPolicyURL = URL(
        string: "https://cdn.deepseek.com/policies/en-US/deepseek-privacy-policy.html"
    )!
    static let deepSeekPlatformTermsURL = URL(
        string: "https://cdn.deepseek.com/policies/en-US/deepseek-open-platform-terms-of-service.html"
    )!
    static let openAIDataControlsURL = URL(string: "https://developers.openai.com/api/docs/guides/your-data")!
    static let openRouterRetentionURL = URL(string: "https://openrouter.ai/docs/guides/features/zdr")!
    static let deepSeekPolicyReviewedOn = "2026-12-26"
    static let openAIPolicyReviewedOn = "2026-12-26"
    static let openRouterPolicyReviewedOn = "2026-12-26"

    static let openAIDirect = """
    Cadence transcribes your voice on this Mac. For a new Compose draft, Cadence sends only Processed dictation, the compiled preset, optional normalized Custom guidance, and literal metadata directly to OpenAI at https://api.openai.com using one exact model. Literal metadata means the exact protected terms and positions Cadence needs the provider to preserve.

    Cadence does not send app identity, selected text, clipboard contents, window titles, screen content, files, prior turns, ambient context, audio, transcript history, meetings, or your Cadence analytics ID.

    Refine asks separately each time. Only if you choose Send to OpenAI will Cadence send the displayed draft, your new instruction and the editing instructions to the same model. You can keep the draft without sending anything.

    Cadence sets store to false and does not use server-side conversation state. OpenAI's approved API data controls say API data is not used for model training by default, while limited abuse-monitoring data may be retained under OpenAI's policy and account controls. OpenAI controls processing and retention; review its current API data-usage policy before continuing.
    """

    static let openRouter = """
    Cadence transcribes your voice on this Mac. When you use Compose, Cadence sends only Processed dictation, the compiled preset, optional normalized Custom guidance, and literal metadata directly to OpenRouter at https://openrouter.ai using one exact model. Literal metadata means the exact protected terms and positions Cadence needs the provider to preserve.

    Cadence does not send app identity, selected text, clipboard contents, window titles, screen content, files, prior turns, ambient context, audio, transcript history, meetings, or your Cadence analytics ID.

    Cadence requests Zero Data Retention routing and sets data collection to deny. OpenRouter may still retain limited router metadata. Your account can allow Safety Retention or prompt logging. OpenRouter and downstream providers may keep content for safety review or legal requirements. Check your account settings and the selected provider’s policy before continuing.
    """

    static let deepSeek = """
    Cadence transcribes your voice on this Mac. When you use Compose, Cadence sends only Processed dictation, the compiled preset, optional normalized Custom guidance, and literal metadata directly to DeepSeek at api.deepseek.com using one exact model. Literal metadata means the exact protected terms and positions Cadence needs the provider to preserve.

    Cadence does not send app identity, selected text, clipboard contents, window titles, screen content, files, prior turns, ambient context, audio, transcript history, meetings, or your Cadence analytics ID.

    DeepSeek controls how it processes and retains requests. Its general privacy policy describes possible training use, processing in China, and opt-out and deletion rights. The Open Platform Terms distinguish personal data you provide directly from data collected through downstream apps. The general policy excludes those downstream processing rules. Cadence cannot guarantee API retention periods, training opt-out or deletion. Removing DeepSeek from Cadence does not delete data already sent.

    Only send content you are allowed to share. Review both documents before continuing.
    """

    static func advanced(origin: String) -> String {
        """
        Cadence transcribes your voice on this Mac. When you use Compose, Cadence sends only Processed dictation, the compiled preset, optional normalized Custom guidance, and literal metadata directly to \(origin) using one exact model. Literal metadata means the exact protected terms and positions Cadence needs the provider to preserve.

        Cadence does not send app identity, selected text, clipboard contents, window titles, screen content, files, prior turns, ambient context, audio, transcript history, meetings, or your Cadence analytics ID.

        “OpenAI-compatible” describes the request format only. It does not mean OpenAI operates this service or that OpenAI's privacy rules apply. Cadence cannot verify this endpoint's operator, training use, retention, security, or deletion practices. Review the endpoint operator's policy and continue only if you trust it. Removing this provider from Cadence does not delete data already sent.
        """
    }

    static let directDictationSummary = "Cadence sends only Processed dictation, the compiled preset, optional normalized Custom guidance, and literal metadata. It does not send app identity, selected text, clipboard contents, window titles, screen content, files, prior turns, ambient context, audio, transcript history, meetings, or the analytics ID."

    static func removal(provider: String) -> String {
        "This removes the API key and provider settings from this Mac and stops new Compose requests. It does not revoke the key at \(provider), delete data the provider already received, or delete your local transcripts, meetings, or writing profiles."
    }
}
