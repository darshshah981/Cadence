# Offline privacy boundary check

Use an arm64 Debug build with testability enabled and the Debug dylib. Run from a private checkout with a disposable directory under `/private/tmp`.

```sh
scratch=$(mktemp -d /private/tmp/cadence-boundary.XXXXXXXX)
python3 -B tools/PrivacyBoundaryProbe/run.py "$DERIVED_DATA" "$scratch"
```

The probe loads the requested Debug library and uses the production analytics sink, logging sink, Compose HTTP transport, diagnostic storage and export, and meeting store. A private URL protocol intercepts every request. The process also runs under an outbound IP denial with a redirected home, no original-home writes and no read access to the original Cadence support folder. It needs the macOS sandbox and a working process-scoped log stream. It fails if a control is missing.

Three analytics bodies exercise the allowlist, opt-out cancellation, and identifier rotation. The separate Compose round trip uses a synthetic host. Both clients receive deliberately cacheable responses with a cookie. The harness checks the exact destination, request method and body, suppresses unrelated fields and looks for all twelve synthetic content markers, the identifier prefix and the project key prefix in private outputs. It checks UTF-8, both UTF-16 orders and percent-decoded data. Unified logging can include the name of a preferences key. Its value must remain absent.

Keep the scratch directory private. It contains process-scoped logs and synthetic fixtures. The default run exits normally and inspects no OS crash reports.

## Optional local crash report

The separate `--crash-report` option compiles only the disposable helper with an intentional abort. Use it on a test Mac with local diagnostics, automatic sharing off and core dumps disabled. It leaves the one OS report in the usual diagnostic folder. It does not change sharing preferences or touch other reports.

```sh
(ulimit -c 0 && python3 -B tools/PrivacyBoundaryProbe/run.py "$DERIVED_DATA" "$scratch" --crash-report)
python3 -B -m unittest discover -s tools/PrivacyBoundaryProbe -p 'test_*.py'
```

The helper first completes the offline request, retention and export controls. It flushes only fixed outcomes and keeps the synthetic markers and rotating identifiers live during the abort. The parent requires the expected signal and checks the new report's unique process name, PID and both loaded arm64 image UUIDs against the actual binaries. Missing evidence fails the run. A successful check reports only a file digest, byte count, loaded-image count and identity checks.

The reader checks the report bytes and JSON-decoded content for all 12 markers plus the analytics identifier and project-key prefixes. Coverage includes UTF-8, both UTF-16 orders, percent escaping and standalone Base64 encodings. This exercise covers one controlled termination point and the local macOS report. It does not certify every failure location or an external crash service.
