# Single-window capture and recognition

Run `CADENCE_INTEGRATION_DERIVED_DATA=/absolute/path/to/derived-data bash tools/ScreenBoundaryProbe/run.sh --run` with a matching testable Debug build. This opt-in check briefly shows a synthetic label in an accessory window. It requires existing Screen Recording access and never asks for it.

The fixture launches through macOS Launch Services so the production adapter can check its real launch time. A second process runs with outgoing IP traffic denied. It accepts only the fresh probe bundle, exact process, launch date, window number and frame. It cannot fall back to a display. The adapter refuses an attempt before the grant, captures one image, then refuses another attempt after withdrawal. The Vision adapter must read the three words in order without clipping.

The runner writes a small app, ownership token, completion flag and redacted log to a new private temporary directory. It does not save a screenshot or the recognition result. The probe checks its defaults before and after, and the companion exits even if the client fails. It tests capture and recognition. Separate provider and history checks cover downstream use.
