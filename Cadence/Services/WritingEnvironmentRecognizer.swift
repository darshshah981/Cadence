import Foundation

extension TargetRecognitionSignature {
    /// A role alone also matches ordinary chat. Both automatic resolvers must
    /// require one unambiguous, explicitly certified editor path.
    func matchesCertifiedEditor(in signatures: [Self]) -> Bool {
        guard role == "AXTextArea" || role == "AXTextField",
              subrole != "AXSecureTextField" else { return false }
        return signatures.filter { entry in
            !entry.identifierAncestry.isEmpty && entry.identifierAncestry.count <= Self.maximumDepth
                && entry.identifierAncestry.allSatisfy {
                    $0.utf8.count <= 128 && $0.range(of: #"\A[A-Za-z_][A-Za-z0-9_.:-]*\z"#,
                                                    options: .regularExpression) != nil
                }
                && agrees(withCatalogEntry: entry)
        }.count == 1
    }
}

struct WritingEnvironmentRecognitionCatalog: Equatable, Sendable {
    let slackBundleIdentifiers: Set<String>
    let claudeDesktopBundleIdentifier: String
    let certifiedClaudeCodeSignatures: [TargetRecognitionSignature]

    init(
        slackBundleIdentifiers: Set<String>,
        claudeDesktopBundleIdentifier: String,
        certifiedClaudeCodeSignatures: [TargetRecognitionSignature]
    ) {
        self.slackBundleIdentifiers = slackBundleIdentifiers
        self.claudeDesktopBundleIdentifier = claudeDesktopBundleIdentifier
        self.certifiedClaudeCodeSignatures = certifiedClaudeCodeSignatures
    }

    static let releaseOne = WritingEnvironmentRecognitionCatalog(
        slackBundleIdentifiers: ["com.tinyspeck.slackmacgap"],
        claudeDesktopBundleIdentifier: "com.anthropic.Claude",
        certifiedClaudeCodeSignatures: []
    )
}

struct WritingEnvironmentRecognizer: Sendable {
    private let catalog: WritingEnvironmentRecognitionCatalog

    init(catalog: WritingEnvironmentRecognitionCatalog = .releaseOne) {
        self.catalog = catalog
    }

    func recognize(
        target: ScribeTargetIdentity,
        signature: TargetRecognitionSignature?
    ) -> WritingEnvironmentID {
        guard let bundleIdentifier = target.bundleIdentifier else { return .global }
        var matches: [WritingEnvironmentID] = []

        if catalog.slackBundleIdentifiers.contains(bundleIdentifier) {
            matches.append(.slack)
        }
        if bundleIdentifier == catalog.claudeDesktopBundleIdentifier {
            guard matches.isEmpty,
                  signature?.matchesCertifiedEditor(in: catalog.certifiedClaudeCodeSignatures) == true
            else { return .global }
            return .claudeCode
        }
        return matches.count == 1 ? matches[0] : .global
    }
}
