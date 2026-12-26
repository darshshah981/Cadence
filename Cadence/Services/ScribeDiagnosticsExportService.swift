import Foundation

enum ScribeDiagnosticsExportService {
    // Bundle metadata must not become an arbitrary text field in a support file.
    private static func version(_ value: String) -> String {
        guard value.utf8.count <= 32 else { return "unknown" }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count), parts.allSatisfy({ part in
            !part.isEmpty && part.utf8.allSatisfy { (48...57).contains($0) }
        }) else { return "unknown" }
        return value
    }

    static func makeExport(
        events: [ScribeDiagnosticEvent],
        generatedAt: Date,
        appVersion: String,
        build: String,
        macOSMajorVersion: Int,
        readiness: ScribeDiagnosticReadiness,
        permissions: ScribeDiagnosticPermissionSnapshot,
        provider: ScribeDiagnosticProvider,
        appAdaptationEnabled: Bool
    ) async throws -> Data {
        let export = ScribeDiagnosticsExport(
            schemaVersion: ScribeDiagnosticsExport.currentSchemaVersion,
            generatedAt: ScribeDiagnosticsService.roundedToMinute(generatedAt),
            appVersion: version(appVersion),
            build: version(build),
            macOSMajorVersion: macOSMajorVersion,
            readiness: readiness,
            permissions: permissions,
            provider: provider,
            appAdaptationEnabled: appAdaptationEnabled,
            events: ScribeDiagnosticsService.retained(events, at: generatedAt)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(export)
    }
}
