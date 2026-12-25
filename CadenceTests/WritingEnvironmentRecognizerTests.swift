import AppKit
import Foundation
import Testing
@testable import Cadence

struct WritingEnvironmentRecognizerTests {
    private let codePrompt = TargetRecognitionSignature(
        role: "AXTextArea",
        subrole: "AXStandardTextArea",
        identifierAncestry: ["claude-code-prompt", "claude-code-session"]
    )

    @Test
    func livePathsKeepNodePositionsWithoutRetainingRawIdentifiers() throws {
        func observation(_ path: [String?]) throws -> TargetRecognitionSignature {
            try #require(TargetRecognitionSignature(
                observedRole: codePrompt.role, subrole: codePrompt.subrole, identifierPath: path
            ))
        }
        let path = try observation(["claude-code-prompt", "claude-code-session"])
        #expect(path.identifierAncestry.isEmpty)
        #expect(path.matchesCertifiedEditor(in: [codePrompt]))
        #expect(!path.matchesCertifiedEditor(in: [codePrompt, codePrompt]))
        #expect(!path.matchesCertifiedEditor(in: WritingEnvironmentRecognitionCatalog.releaseOne.certifiedClaudeCodeSignatures))
        let missing = try observation(["claude-code-prompt", nil, "claude-code-session"])
        #expect(missing != path)
        #expect(!missing.matchesCertifiedEditor(in: [codePrompt]))
        let shifted = try observation([nil, "claude-code-prompt", "claude-code-session"])
        #expect(shifted != missing)
        #expect(TargetRecognitionSignature(
            observedRole: codePrompt.role, subrole: nil, identifierPath: [String(repeating: "x", count: 1_025)]
        ) == nil)
    }

    @Test
    func slackUsesExactBundledIdentity() {
        let recognizer = WritingEnvironmentRecognizer(catalog: .init(
            slackBundleIdentifiers: ["com.tinyspeck.slackmacgap"],
            claudeDesktopBundleIdentifier: "com.anthropic.Claude",
            certifiedClaudeCodeSignatures: []
        ))

        #expect(recognizer.recognize(
            target: .init(processIdentifier: 1, bundleIdentifier: "com.tinyspeck.slackmacgap"),
            signature: nil
        ) == .slack)
        #expect(recognizer.recognize(
            target: .init(processIdentifier: 1, bundleIdentifier: "com.tinyspeck.slackmacgap.helper"),
            signature: nil
        ) == .global)
    }

    @Test
    func claudeCodeRequiresOneExactCertifiedNonContentSignature() {
        let recognizer = WritingEnvironmentRecognizer(catalog: .init(
            slackBundleIdentifiers: [],
            claudeDesktopBundleIdentifier: "com.anthropic.Claude",
            certifiedClaudeCodeSignatures: [codePrompt]
        ))
        let target = ScribeTargetIdentity(
            processIdentifier: 2,
            bundleIdentifier: "com.anthropic.Claude"
        )

        #expect(recognizer.recognize(target: target, signature: codePrompt) == .claudeCode)
        #expect(recognizer.recognize(target: target, signature: nil) == .global)
        #expect(recognizer.recognize(
            target: target,
            signature: .init(
                role: codePrompt.role,
                subrole: codePrompt.subrole,
                identifierAncestry: ["claude-chat-prompt", "claude-chat"]
            )
        ) == .global)
    }

    @Test @MainActor
    func unrelatedFieldsStayNeutralInBothProductionResolvers() throws {
        // Use the installed bundle when present, with no launch or window reads.
        // Missing apps still exercise their exact identity using a descriptor.
        let hosts = [
            "com.anthropic.Claude", "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable",
            "com.microsoft.VSCode", "com.jetbrains.intellij", "com.jetbrains.pycharm", "com.jetbrains.WebStorm",
            "com.apple.Safari", "com.google.Chrome", "com.google.Chrome.beta", "org.mozilla.firefox",
            "company.thebrowser.Browser", "com.microsoft.edgemac", "com.brave.Browser", "com.operasoftware.Opera"
        ]
        let fields = [
            ("AXTextArea", "chat-input"), ("AXTextArea", "cowork-input"),
            ("AXTextArea", "terminal"), ("AXTextArea", "editor"), ("AXTextArea", "diff"),
            ("AXTextField", "search"), ("AXTextField", "settings"), ("AXTextField", "generic-field")
        ]
        let observed = try fields.map { role, component in
            try #require(TargetRecognitionSignature(
                observedRole: role, subrole: nil, identifierPath: [component, "claude-code-session"]
            ))
        }
        let signatures: [TargetRecognitionSignature?] = observed.map(Optional.some) + [nil, codePrompt]
        let recognizer = WritingEnvironmentRecognizer()
        var pairs = 0
        for host in hosts {
            let location = NSWorkspace.shared.urlForApplication(withBundleIdentifier: host)
            let bundle = location.flatMap(Bundle.init(url:))
            if let bundle { #expect(bundle.bundleIdentifier == host) }
            let app = InstalledApplicationDescriptor(
                bundleURL: location ?? URL(fileURLWithPath: "/Applications/Synthetic.app"),
                bundleIdentifier: host, displayName: "Claude Code",
                version: bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                build: bundle?.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                isInstalled: true, isRunning: true
            )
            for signature in signatures {
                let environment = recognizer.recognize(
                    target: .init(processIdentifier: 42, bundleIdentifier: host), signature: signature
                )
                let guidance = ScribeGuidanceResolver.resolve(
                    application: .exact(app), adaptationEnabled: true,
                    configurationLoadResult: .absent, presetState: .valid(.generalNeutral),
                    targetSignature: signature
                )
                #expect(environment == .global)
                #expect(guidance.familyID == .general)
                pairs += 1
            }
        }
        #expect(pairs == 160)
    }

    @Test
    func duplicateRulesAndGenericHostsFailClosed() {
        let duplicateCatalog = WritingEnvironmentRecognitionCatalog(
            slackBundleIdentifiers: [],
            claudeDesktopBundleIdentifier: "com.anthropic.Claude",
            certifiedClaudeCodeSignatures: [codePrompt, codePrompt]
        )
        #expect(WritingEnvironmentRecognizer(catalog: duplicateCatalog).recognize(
            target: .init(processIdentifier: 2, bundleIdentifier: "com.anthropic.Claude"),
            signature: codePrompt
        ) == .global)

        for bundleID in [
            "com.apple.Terminal",
            "com.googlecode.iterm2",
            "dev.warp.Warp-Stable",
            "com.microsoft.VSCode",
            "com.jetbrains.intellij",
            "com.apple.Safari",
            "com.google.Chrome"
        ] {
            #expect(WritingEnvironmentRecognizer(catalog: .releaseOne).recognize(
                target: .init(processIdentifier: 3, bundleIdentifier: bundleID),
                signature: codePrompt
            ) == .global)
        }
    }
}
