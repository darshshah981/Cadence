# Offline privacy boundary check

Use an arm64 Debug build with testability enabled and the Debug dylib. Run from a private checkout with a disposable directory under `/private/tmp`.

```sh
scratch=$(mktemp -d /private/tmp/cadence-boundary.XXXXXXXX)
python3 -B tools/PrivacyBoundaryProbe/run.py "$DERIVED_DATA" "$scratch"
```

The probe loads the requested Debug library and uses the production analytics sink, logging sink, Compose HTTP transport, diagnostic storage and export, and meeting store. A private URL protocol intercepts every request. The process also runs under an outbound IP denial with a redirected home, no original-home writes and no read access to the original Cadence support folder. It needs the macOS sandbox and a working process-scoped log stream. It fails if a control is missing.

Three analytics bodies exercise the allowlist, opt-out cancellation, and identifier rotation. The separate Compose round trip uses a synthetic host. Both clients receive deliberately cacheable responses with a cookie. The harness checks the exact destination, request method and body, suppresses unrelated fields and looks for all twelve synthetic content markers, the identifier prefix and the project key prefix in private outputs. It checks UTF-8, both UTF-16 orders and percent-decoded data. Unified logging can include the name of a preferences key. Its value must remain absent.

Keep the scratch directory private. It contains process-scoped logs and synthetic fixtures. The check does not inspect other apps, send a real provider request, cause a crash, or cover OS crash reports.
