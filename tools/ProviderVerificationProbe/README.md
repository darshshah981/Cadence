# Provider lifecycle verification

Run `CADENCE_INTEGRATION_DERIVED_DATA=/absolute/path/to/derived-data bash tools/ProviderVerificationProbe/run.sh --run` on macOS with a matching, testable Debug app. The opt-in runner links the built Cadence module. It does not launch the app, install anything, read an existing account, or require a provider key.

The runner creates a private directory under `Build/ComposeRoadmap/provider-verification`, a new defaults suite and an empty, password-protected file keychain. The adapter checks the production service name, item class, device-only accessibility, non-synchronizing flag and UUID account. It rewrites the service to a per-run namespace, constrains writes and searches to the private file, and deletes that file after the lifecycle. The legacy file-keychain APIs are confined to this fixture. No default-keychain change is required.

- The production setup and connection paths build the requests. The interceptor rejects an unexpected origin, path, method, message, model or options before copying the approved synthetic body to loopback. A constant fixture header replaces the bearer token. A sandbox restricts IP access to the fixture ports.
- The server independently checks request order, methods, authorization and synthetic message count. The probe injects a timeout and withholds a successful reply until dismissal. A successful replacement must validate, add a new item, save the new configuration, then retire the old item in that order.
- A second provider stays intact during disable, re-enable and removal. A separate pair of loopback servers exercises five redirect codes with the production HTTP transport. Even an unauthenticated request to the second origin fails the run.
- Reported durations cover individual loopback HTTP round trips, successful library saves and keychain writes or deletes. They exclude the deliberate wait and do not estimate provider latency.
- Settings, the serialized provider library, diagnostics, the diagnostics export and redacted logs are scanned for privacy markers. The test source and binary deliberately contain synthetic markers. Keep them outside runtime evidence.

A missing app, unrecognized response, unexpected request, failed cleanup or privacy match fails the command. Inspect the private run directory on failure. A positive result covers the controlled setup paths only. Production network availability, cloud generation, accessibility and release signing have separate checks.
