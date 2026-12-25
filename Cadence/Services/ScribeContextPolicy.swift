import Foundation

/// Pure, deny-by-default checks. Production adapters remain disabled until
/// their owners enforce this policy at capture, use, storage, and final egress.
/// Provider availability, existing consent verification, and capability checks
/// remain independently required; an authorization here never replaces them.
enum ScribeContextPolicy {
    static func authorize(
        _ request: ScribeContextPolicyRequest,
        using policy: ScribeContextPolicySnapshot,
        permissions: ScribeContextPlatformPermissions,
        at now: Date
    ) throws -> ScribeContextAccessAuthorization {
        guard now.timeIntervalSinceReferenceDate.isFinite else {
            throw ScribeContextPolicyRejection.invalidRequest
        }
        guard policy.isEnabled else { throw ScribeContextPolicyRejection.disabled }
        guard request.action.eligibility == .eligible else {
            throw ScribeContextPolicyRejection.ineligibleSurface
        }
        guard let bundleID = request.action.target.bundleIdentifier,
              !bundleID.isEmpty, bundleID == bundleID.trimmingCharacters(in: .whitespacesAndNewlines),
              request.action.target.processIdentifier > 0 else {
            throw ScribeContextPolicyRejection.unknownApplication
        }
        guard !policy.excludedScopes.contains(where: {
            matches($0, action: request.action) || exclusionCouldMatchUnresolvedSurface($0, action: request.action)
        }) else {
            throw ScribeContextPolicyRejection.excludedScope
        }
        if let surface = request.action.opaqueSurfaceID,
           surface.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ScribeContextPolicyRejection.ineligibleSurface
        }

        // Each ID must name one receipt. A combined grant may legitimately
        // cover several categories, but distinct receipts never share an ID.
        var receipts = Set<UUID>()
        guard policy.captureGrants.allSatisfy({ receipts.insert($0.id).inserted }),
              policy.retentionGrants.allSatisfy({ receipts.insert($0.id).inserted }),
              policy.transmissionGrants.allSatisfy({ receipts.insert($0.id).inserted }) else {
            throw ScribeContextPolicyRejection.invalidRequest
        }
        var grantIDs: Set<UUID> = []
        switch request.operation {
        case .capture(let category):
            grantIDs.insert(try captureGrant(
                category, action: request.action, policy: policy, permissions: permissions, now: now
            ).id)

        case .retain(let categories, let destination, let until):
            guard !categories.isEmpty, until.timeIntervalSinceReferenceDate.isFinite, until > now else {
                throw ScribeContextPolicyRejection.invalidRequest
            }
            // Persistence needs an identified surface. App-wide consent is a
            // permission scope, never a key under which to combine conversations.
            if destination == .persistentMemory {
                guard let surfaceID = request.action.opaqueSurfaceID, !surfaceID.isEmpty else {
                    throw ScribeContextPolicyRejection.invalidRequest
                }
            }
            for category in categories.sorted(by: { $0.rawValue < $1.rawValue }) {
                try checkExclusion(category, policy: policy)
                grantIDs.insert(try captureGrant(
                    category.captureCategory, action: request.action, policy: policy,
                    permissions: permissions, now: now
                ).id)
                guard let grant = policy.retentionGrants.first(where: {
                    !policy.revokedGrantIDs.contains($0.id)
                        && matches($0.scope, action: request.action)
                        && $0.categories.contains(category)
                        && $0.destination == destination
                        && isCurrent($0.window, at: now)
                        && $0.maximumRetentionInterval.isFinite
                        && $0.maximumRetentionInterval > 0
                        && until.timeIntervalSince(now) <= $0.maximumRetentionInterval
                        && until <= $0.window.expiresAt
                }) else { throw ScribeContextPolicyRejection.missingRetentionGrant }
                grantIDs.insert(grant.id)
            }

        case .transmit(let categories, let provider):
            guard !categories.isEmpty, !provider.recipientOrigin.isEmpty,
                  provider.providerDisclosureRevision > 0 else {
                throw ScribeContextPolicyRejection.invalidRequest
            }
            for category in categories.sorted(by: { $0.rawValue < $1.rawValue }) {
                try checkExclusion(category, policy: policy)
                grantIDs.insert(try captureGrant(
                    category.captureCategory, action: request.action, policy: policy,
                    permissions: permissions, now: now
                ).id)
                guard let grant = policy.transmissionGrants.first(where: {
                    !policy.revokedGrantIDs.contains($0.id)
                        && matches($0.scope, action: request.action)
                        && $0.provider == provider
                        && $0.categories.contains(category)
                        && $0.contextDisclosureRevision
                            == ScribeContextTransmissionGrant.currentContextDisclosureRevision
                        && isCurrent($0.window, at: now)
                }) else { throw ScribeContextPolicyRejection.missingTransmissionGrant }
                grantIDs.insert(grant.id)
            }
        }
        return ScribeContextAccessAuthorization(
            request: request, using: policy, grantIDs: grantIDs
        )
    }

    static func revalidate(
        _ authorization: ScribeContextAccessAuthorization,
        for currentRequest: ScribeContextPolicyRequest,
        using currentPolicy: ScribeContextPolicySnapshot,
        permissions: ScribeContextPlatformPermissions,
        at now: Date
    ) throws {
        guard authorization.request == currentRequest else {
            throw ScribeContextPolicyRejection.actionOrOperationChanged
        }
        guard authorization.policyRevision == currentPolicy.revision else {
            throw ScribeContextPolicyRejection.policyChanged
        }
        // Re-run even if the owner forgot to advance its revision. Revocation,
        // exclusions, expiry, and OS permission loss must still deny new work.
        let current = try authorize(currentRequest, using: currentPolicy, permissions: permissions, at: now)
        guard current == authorization else {
            throw ScribeContextPolicyRejection.policyChanged
        }
    }

    private static func captureGrant(
        _ category: ScribeContextCaptureCategory,
        action: ScribeContextActionBinding,
        policy: ScribeContextPolicySnapshot,
        permissions: ScribeContextPlatformPermissions,
        now: Date
    ) throws -> ScribeContextCaptureGrant {
        guard !policy.excludedCaptureCategories.contains(category),
              !policy.excludedCategories.contains(where: { $0.captureCategory == category }) else {
            throw ScribeContextPolicyRejection.excludedCategory
        }
        let needsSurface: Bool
        switch category {
        case .surroundingText, .fileNames, .codeIdentifiers, .documentIdentity, .fieldVocabulary:
            needsSurface = true
        default:
            needsSurface = false
        }
        if needsSurface {
            guard let surface = action.opaqueSurfaceID,
                  !surface.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ScribeContextPolicyRejection.ineligibleSurface
            }
        }
        switch category {
        case .selectedText, .surroundingText, .applicationMetadata, .fileNames, .codeIdentifiers,
             .documentIdentity, .fieldVocabulary:
            guard permissions.accessibility else {
                throw ScribeContextPolicyRejection.missingPlatformPermission
            }
        case .screenText:
            // OCR always depends on a current image grant for the same action.
            // Require both on the same receipt so neither can be spliced in.
            guard !policy.excludedCategories.contains(.screenshot),
                  !policy.excludedCaptureCategories.contains(.screenshot) else {
                throw ScribeContextPolicyRejection.excludedCategory
            }
            fallthrough
        case .screenshot:
            guard !policy.excludedCategories.contains(.screenText),
                  !policy.excludedCaptureCategories.contains(.screenText) else {
                throw ScribeContextPolicyRejection.excludedCategory
            }
            guard permissions.screenRecording else {
                throw ScribeContextPolicyRejection.missingPlatformPermission
            }
        case .sessionMemory, .persistentMemory, .priorDraft:
            break
        }
        guard let grant = policy.captureGrants.first(where: { grant in
            if let approved = grant.invocation, approved != action { return false }
            if needsSurface || category == .screenText {
                guard grant.invocation == action, action.target.processIdentifier > 0 else { return false }
            }
            if needsSurface, case .application = grant.scope { return false }
            if category == .screenText, !grant.categories.contains(.screenshot) { return false }
            return !policy.revokedGrantIDs.contains(grant.id)
                && matches(grant.scope, action: action)
                && grant.categories.contains(category)
                && isCurrent(grant.window, at: now)
        }) else { throw ScribeContextPolicyRejection.missingCaptureGrant }
        return grant
    }

    private static func checkExclusion(
        _ category: ScribeContextDataCategory, policy: ScribeContextPolicySnapshot
    ) throws {
        guard !policy.excludedCategories.contains(category) else {
            throw ScribeContextPolicyRejection.excludedCategory
        }
    }

    private static func matches(
        _ scope: ScribeContextAccessScope, action: ScribeContextActionBinding
    ) -> Bool {
        switch scope {
        case .application(let bundleID):
            return !bundleID.isEmpty && action.target.bundleIdentifier == bundleID
        case .surface(let bundleID, let surfaceID):
            return !bundleID.isEmpty && !surfaceID.isEmpty
                && action.target.bundleIdentifier == bundleID
                && action.opaqueSurfaceID == surfaceID
        }
    }

    private static func exclusionCouldMatchUnresolvedSurface(
        _ scope: ScribeContextAccessScope, action: ScribeContextActionBinding
    ) -> Bool {
        guard case .surface(let bundleID, _) = scope,
              !bundleID.isEmpty, action.target.bundleIdentifier == bundleID else { return false }
        // An app-wide grant cannot bypass a narrower exclusion merely because
        // its adapter failed to identify which conversation is now visible.
        return action.opaqueSurfaceID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
    }

    private static func isCurrent(_ window: ScribeContextGrantWindow, at now: Date) -> Bool {
        window.acceptedAt.timeIntervalSinceReferenceDate.isFinite
            && window.expiresAt.timeIntervalSinceReferenceDate.isFinite
            && window.acceptedAt <= now && now < window.expiresAt
    }
}

/// A single field hint derived from nearby text needs both permissions.
/// This grants no permission to persist the term or send it to a provider.
struct ScribeFieldHintApproval: Sendable {
    private let source: ScribeContextAccessAuthorization
    private let use: ScribeContextAccessAuthorization

    init(action: ScribeContextActionBinding, policy: ScribeContextPolicySnapshot,
         permissions: ScribeContextPlatformPermissions, at now: Date) throws {
        func receipt(_ category: ScribeContextCaptureCategory) throws -> ScribeContextAccessAuthorization {
            let result = try ScribeContextPolicy.authorize(
                .init(action: action, operation: .capture(category)),
                using: policy, permissions: permissions, at: now
            )
            let grants = policy.captureGrants.filter { result.grantIDs.contains($0.id) }
            guard grants.count == 1, let grant = grants.first,
                  case .surface = grant.scope, grant.invocation == action,
                  grant.categories == [category] else {
                throw ScribeContextPolicyRejection.missingCaptureGrant
            }
            return result
        }
        source = try receipt(.surroundingText)
        use = try receipt(.fieldVocabulary)
        guard source.grantIDs.isDisjoint(with: use.grantIDs) else {
            throw ScribeContextPolicyRejection.invalidRequest
        }
    }

    func revalidate(action: ScribeContextActionBinding, policy: ScribeContextPolicySnapshot,
                    permissions: ScribeContextPlatformPermissions, at now: Date) throws {
        let current = try Self(action: action, policy: policy, permissions: permissions, at: now)
        guard source == current.source, use == current.use else {
            throw ScribeContextPolicyRejection.policyChanged
        }
    }

    /// No live reader is registered. The comparison must still account for
    /// all sampled bytes and prove the exact hint came from the supplied field.
    func hint(_ term: String, from sample: String, action: ScribeContextActionBinding,
              policy: ScribeContextPolicySnapshot, permissions: ScribeContextPlatformPermissions,
              at now: Date) throws -> String {
        try revalidate(action: action, policy: policy, permissions: permissions, at: now)
        let token = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-'’"))
        guard (1...256).contains(sample.utf8.count),
              (1...48).contains(term.utf8.count), term.first?.isLetter == true,
              term.unicodeScalars.allSatisfy({ token.contains($0) }),
              sample.components(separatedBy: token.inverted).contains(where: {
                  $0.utf8.elementsEqual(term.utf8)
              }) else { throw ScribeContextPolicyRejection.invalidRequest }
        return term
    }
}
